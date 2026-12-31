import pg from 'pg'
import { check, required } from './common.mjs'

const scope = 'org_id=$1 AND owner_id=$2 AND project_id=$3'
const exact = scope + ' AND generation=$4'

// One session owns one project lock. Never keep a SQL transaction open while
// building or waiting on LangSmith. A dead session cannot advance a receipt.
export async function withLedger(database, ids, run, offerID) {
  const db = new pg.Client({
    connectionString: required(database),
    connectionTimeoutMillis: 10000,
    statement_timeout: 10000,
    application_name: 'b4-preview',
  })
  db.on('error', () => {}) // queries fail closed, never print driver connection details
  await db.connect()
  async function transaction(fn) {
    await db.query('BEGIN')
    try {
      await db.query("SELECT set_config('b4hub.org_id',$1,true)", [ids[0]])
      const result = await fn()
      await db.query('COMMIT')
      return result
    } catch (error) {
      await db.query('ROLLBACK')
      throw error
    }
  }
  try {
    const locked = await db.query('SELECT pg_try_advisory_lock(hashtextextended($1,0)) AS acquired', [
      ids.join('/'),
    ])
    if (!locked.rows[0].acquired) return 'busy'
    const consent = (slot) => offerID
      ? ' AND EXISTS(SELECT 1 FROM b4beta.binding WHERE ' + scope + ' AND active AND grant_id=$' + slot + ')'
      : ''
    const active = async (generation) =>
      (await db.query('SELECT 1 FROM b4projects.authorized_jobs WHERE ' + exact + consent(5),
        offerID ? [...ids, generation, offerID] : [...ids, generation]))
        .rowCount === 1
    return await run({
      // Before binding, ids[2] is the unique window ID, never a client-supplied project.
      binding: (projectOffer = false) => transaction(async () => {
        const { rows } = await db.query(
          'SELECT project_id,tree_sha256,terms,expires_at,closed' +
          (projectOffer ? ',approved_project_id,workspace,stage_sha256,recipe_sha256,image,editable,max_submissions' : '') +
          ' FROM b4beta.binding WHERE org_id=$1 AND owner_id=$2 AND grant_id=$3',
          ids,
        )
        check(rows.length === 1)
        return rows[0]
      }),
      // A sibling receipt can explain inventory, never supply this project's
      // authority, spend, replacement target or rollback source.
      siblings: (grant) => transaction(async () => (
        await db.query(
          'SELECT b.grant_id,j.generation,j.state,j.receipt FROM b4beta.binding b ' +
          'JOIN b4projects.jobs j USING (org_id,owner_id,project_id) ' +
          'WHERE b.org_id=$1 AND b.owner_id=$2 AND b.grant_id<>$3 AND b.workspace=$4 ' +
          "AND b.terms=$5 AND b.approved_project_id=b.project_id AND (j.receipt ? 'id' OR j.receipt ? 'rollbacks')",
          [ids[0], ids[1], grant.id, grant.workspace, grant.offer],
        )
      ).rows),
      // Read both decisions at one snapshot. Checking a previously listed job
      // can mistake a newer authorized head for a pause and tear down its fallback.
      authority: () =>
        transaction(async () =>
          (await db.query(
            'SELECT preview,preview_state,EXISTS(SELECT 1 FROM b4projects.authorized_jobs WHERE ' +
              scope + consent(4) + ') AS authorized FROM b4projects.projects WHERE ' + scope,
            offerID ? [...ids, offerID] : ids,
          )).rows[0],
        ),
      list: () =>
        transaction(
          async () =>
            (
              await db.query(
                'SELECT generation,state,receipt FROM b4projects.jobs WHERE ' +
                  scope +
                  ' ORDER BY generation DESC',
                ids,
              )
            ).rows,
        ),
      revision: (generation) =>
        transaction(
          async () =>
            (
              await db.query('SELECT tree_sha256,files FROM b4projects.revisions WHERE ' + exact, [
                ...ids,
                generation,
              ])
            ).rows[0],
        ),
      active: (generation) => transaction(() => active(generation)),
      superseded: (generation) =>
        transaction(
          async () =>
            (
              await db.query(
                'SELECT 1 FROM b4projects.projects WHERE ' + scope + ' AND generation>$4',
                [...ids, generation],
              )
            ).rowCount === 1,
        ),
      save: async (job, state, receipt, activeGeneration) => {
        const saved = await transaction(async () => {
          // Lock the head first, in the same order as commit and pause.
          const args = [...ids, job.generation]
          const {
            rows: [head],
          } = await db.query(
            'SELECT generation FROM b4projects.projects WHERE ' + scope + ' FOR UPDATE',
            ids,
          )
          // Hub advances the head and supersedes queued rows atomically.
          // A stale list must never overwrite that transition or abort watch.
          if (job.state === 'queued' && head && BigInt(head.generation) > BigInt(job.generation))
            return false
          if (activeGeneration !== undefined) check(await active(activeGeneration))
          const result = await db.query(
            'UPDATE b4projects.jobs SET state=$5,receipt=$6,updated_at=now() WHERE ' +
              exact +
              ' AND state=$7',
            [...args, state, receipt, job.state],
          )
          check(result.rowCount === 1)
          await db.query(
            'UPDATE b4projects.projects SET preview_state=$5 WHERE ' + exact + ' AND preview',
            [...args, state],
          )
          return true
        })
        job.state = saved ? state : 'superseded'
        if (saved) job.receipt = receipt
      },
    })
  } finally {
    await db.end()
  }
}
