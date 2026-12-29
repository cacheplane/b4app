import pg from 'pg'
import { check, required } from './common.mjs'

const scope = 'org_id=$1 AND owner_id=$2 AND project_id=$3'
const exact = scope + ' AND generation=$4'

// One session owns one project lock. Never keep a SQL transaction open while
// building or waiting on LangSmith. A dead session cannot advance a receipt.
export async function withLedger(database, ids, run) {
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
    const active = async (generation) =>
      (await db.query('SELECT 1 FROM b4projects.authorized_jobs WHERE ' + exact, [...ids, generation]))
        .rowCount === 1
    return await run({
      // Read both decisions at one snapshot. Checking a previously listed job
      // can mistake a newer authorized head for a pause and tear down its fallback.
      authority: () =>
        transaction(async () =>
          (await db.query(
            'SELECT preview,preview_state,EXISTS(SELECT 1 FROM b4projects.authorized_jobs WHERE ' +
              scope + ') AS authorized FROM b4projects.projects WHERE ' + scope,
            ids,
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
