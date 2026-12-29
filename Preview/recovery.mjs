// Offline, operator-only project recovery. Neither the companion nor the worker
// needs access to this vault or to the disaster-recovery database role.
import { randomUUID } from 'node:crypto'
import { isDeepStrictEqual } from 'node:util'
import {
  DeleteObjectCommand,
  GetBucketVersioningCommand,
  GetObjectCommand,
  GetPublicAccessBlockCommand,
  PutObjectCommand,
} from '@aws-sdk/client-s3'
import { bounded, check, hex, objectKey, sha, uuid } from './common.mjs'
import { tree } from './seal.mjs'
import { objectStore } from './storage.mjs'

const tables = ['projects', 'revisions', 'receipts', 'jobs']
const where = 'org_id=$1 AND owner_id=$2 AND project_id=$3'
const MiB = 1024 * 1024
const limit = 64 * MiB
const versioned = (id) => typeof id === 'string' && id.length > 0 && id !== 'null'

export async function checkStorage(client, Bucket) {
  const state = await client.send(new GetBucketVersioningCommand({ Bucket }))
  check(state.Status === 'Enabled')
  const { PublicAccessBlockConfiguration: flags } = await client.send(
    new GetPublicAccessBlockCommand({ Bucket }),
  )
  for (const flag of [
    'BlockPublicAcls',
    'IgnorePublicAcls',
    'BlockPublicPolicy',
    'RestrictPublicBuckets',
  ])
    check(flags?.[flag] === true)
}

function scope(ids) {
  check(ids.length === 3 && ids.every((id) => typeof id === 'string' && uuid.test(id)))
  return ids.join('/')
}

export function inspectSnapshot(ids, { format, tables: rows, objects }) {
  const prefix = scope(ids)
  check(format === 1 && rows.projects.length === 1 && rows.revisions.length > 0)
  const [project] = rows.projects
  check(uuid.test(project.writer_id))
  for (const table of tables) {
    check(Array.isArray(rows[table]) && rows[table].length <= 10000)
    for (const row of rows[table]) {
      check(scope([row.org_id, row.owner_id, row.project_id]) === prefix)
      check(
        Number.isSafeInteger(row.generation) &&
          row.generation >= 1 &&
          row.generation < Number.MAX_SAFE_INTEGER,
      )
    }
  }
  const receipts = new Map(rows.receipts.map((row) => [row.request_id, row]))
  const jobs = new Map(rows.jobs.map((row) => [row.generation, row]))
  check(receipts.size === rows.receipts.length && jobs.size === rows.jobs.length)
  // A save of identical content can issue another receipt without advancing
  // the head. Only the creating request has the previous generation as base.
  for (const receipt of rows.receipts) {
    const row = rows.revisions[receipt.generation - 1]
    check(uuid.test(receipt.request_id) && row && receipt.tree_sha256 === row.tree_sha256)
    if (row.request_id === receipt.request_id) {
      check(receipt.base_generation === receipt.generation - 1)
    } else {
      check(receipt.base_generation === receipt.generation && typeof receipt.preview === 'boolean')
      check(receipt.preview === receipts.get(row.request_id)?.preview)
    }
  }

  const sizes = new Map()
  const empty = sha('b4-project-tree-v1\n')
  let saved = empty
  for (const [index, row] of rows.revisions.entries()) {
    const receipt = receipts.get(row.request_id)
    check(row.generation === index + 1 && receipt?.generation === row.generation)
    check(Array.isArray(row.files) && row.files.length <= 1000)
    check((row.files.length ? tree(row.files) : empty) === row.tree_sha256)
    if (receipt.preview === null) {
      // Pauses and handoffs copy the previous save. Only a pause before
      // the first upload may have an empty inventory.
      check(row.tree_sha256 === saved && (saved !== empty || !receipt.handoff))
    } else {
      check(typeof receipt.preview === 'boolean' && row.files.length > 0)
      saved = row.tree_sha256
    }
    check(jobs.has(row.generation) === (receipt.preview === true))
    check(row.files.reduce((n, f) => n + f.size, 0) <= 8 * MiB)
    for (const file of row.files) {
      if (!sizes.has(file.sha256)) {
        const entry = objects[file.sha256]
        check(entry && versioned(entry.version))
        const bytes = Buffer.from(entry.bytes, 'base64')
        check(sha(bytes) === file.sha256)
        sizes.set(file.sha256, bytes.length)
      }
      check(sizes.get(file.sha256) === file.size)
    }
  }
  const last = rows.revisions.at(-1)
  const head = receipts.get(last.request_id)
  check(last.generation === project.generation && saved === project.tree_sha256)
  check(project.paused === (head.preview === null) && project.preview === (head.preview === true))
  check(sizes.size > 0 && sizes.size === Object.keys(objects).length)
  const requests = new Set()
  for (const job of rows.jobs) {
    check(job.generation <= project.generation)
    const rollbacks = job.receipt.rollbacks ?? []
    check(Array.isArray(rollbacks))
    for (const attempt of rollbacks) {
      const source = Number(attempt.sourceGeneration)
      check(uuid.test(attempt.requestId) && !requests.has(attempt.requestId))
      requests.add(attempt.requestId)
      check(
        String(source) === attempt.sourceGeneration && source < job.generation && jobs.has(source),
      )
      check(attempt.receipt.tree === rows.revisions[source - 1].tree_sha256)
    }
  }
  return project
}

export function canExpire(old, keep, now) {
  return (
    old.date + 30 * 86400000 <= now &&
    old.date < keep.date &&
    keep.date <= now &&
    old.generation <= keep.generation
  )
}

// Revisions and request receipts are immutable. Provider operations can
// progress, but a replacement must retain every recorded target and charge.
function requireHistory(old, keep) {
  const receipts = new Map(keep.receipts.map((row) => [row.request_id, row]))
  for (const row of old.receipts) check(isDeepStrictEqual(receipts.get(row.request_id), row))
  for (const row of old.revisions) {
    const copy = keep.revisions[row.generation - 1]
    check(copy.request_id === row.request_id && copy.tree_sha256 === row.tree_sha256)
  }
  const jobs = new Map(keep.jobs.map((job) => [job.generation, job]))
  for (const job of old.jobs) {
    const copy = jobs.get(job.generation)
    requireAttempt(job, copy)
    const attempts = new Map((copy.receipt.rollbacks ?? []).map((r) => [r.requestId, r]))
    for (const attempt of job.receipt.rollbacks ?? []) {
      const next = attempts.get(attempt.requestId)
      check(next?.sourceGeneration === attempt.sourceGeneration)
      requireAttempt(attempt, next)
    }
  }
}

function requireAttempt(prior, next) {
  check(next && (prior.state !== 'removed' || next.state === 'removed'))
  for (const [key, value] of Object.entries(prior.receipt)) {
    if (key === 'rollbacks') continue
    if (key === 'intent') check(next.receipt.intent)
    else check(isDeepStrictEqual(next.receipt[key], value))
  }
}

async function transaction(db, ids, action) {
  await db.query('BEGIN ISOLATION LEVEL REPEATABLE READ')
  try {
    await db.query("SELECT set_config('b4hub.org_id',$1,true)", [ids[0]])
    const result = await action()
    await db.query('COMMIT')
    return result
  } catch (error) {
    await db.query('ROLLBACK')
    throw error
  }
}

// Checkpoint the four tables together. Object bytes are independently versioned,
// digest-checked and included so the source bucket itself can be lost.
export function recovery({ db, client, source, vault, ids }) {
  const prefix = scope(ids)
  check(source && vault && source !== vault)
  const audit = async () => {
    await checkStorage(client, source)
    await checkStorage(client, vault)
  }
  async function read(receipt) {
    const { id, version, digest } = receipt
    check(uuid.test(id) && versioned(version) && hex.test(digest))
    const key = prefix + '/' + id
    const record = await client.send(
      new GetObjectCommand({ Bucket: vault, Key: key, VersionId: version }),
    )
    const raw = await bounded(record.Body, limit)
    check(record.VersionId === version && sha(raw) === digest)
    const snapshot = JSON.parse(raw)
    const project = inspectSnapshot(ids, snapshot)
    return { key, date: record.LastModified.getTime(), generation: project.generation, snapshot }
  }
  async function snapshot() {
    await audit()
    const rows = await transaction(db, ids, async () => {
      const result = {}
      let bytes = 0
      for (const table of tables) {
        // pg buffers the entire result. Measure it inside the same snapshot
        // before transferring even one potentially large table.
        const query =
          'SELECT to_jsonb(t)::text AS row FROM b4projects.' +
          table +
          ' t WHERE ' +
          where +
          ' ORDER BY generation LIMIT 10001'
        const size = await db.query(
          'SELECT count(*) AS n, sum(octet_length(batch.row)) AS bytes FROM (' +
            query +
            ') AS batch',
          ids,
        )
        bytes += Number(size.rows[0].bytes)
        check(Number(size.rows[0].n) <= 10000 && bytes < 16 * MiB)
        const data = await db.query(query, ids)
        result[table] = data.rows.map(({ row }) => JSON.parse(row))
      }
      return result
    })
    const objects = Object.create(null)
    let total = 0
    for (const revision of rows.revisions) {
      for (const { sha256: digest, size } of revision.files) {
        if (objects[digest]) continue
        const Key = objectKey(...ids, digest)
        const record = await client.send(new GetObjectCommand({ Bucket: source, Key }))
        const bytes = await bounded(record.Body, 2 * MiB)
        total += bytes.length
        check(
          total <= 32 * MiB &&
            versioned(record.VersionId) &&
            sha(bytes) === digest &&
            size === bytes.length,
        )
        objects[digest] = { version: record.VersionId, bytes: bytes.toString('base64') }
      }
    }
    const backup = { format: 1, tables: rows, objects }
    inspectSnapshot(ids, backup)
    const Body = Buffer.from(JSON.stringify(backup))
    check(Body.length <= limit)
    const id = randomUUID()
    const saved = await client.send(
      new PutObjectCommand({
        Bucket: vault,
        Key: prefix + '/' + id,
        Body,
        ServerSideEncryption: 'AES256',
        IfNoneMatch: '*',
        ChecksumSHA256: Buffer.from(sha(Body), 'hex').toString('base64'),
      }),
    )
    const receipt = { id, version: saved.VersionId, digest: sha(Body) }
    await read(receipt)
    return receipt
  }

  async function recover(receipt) {
    await audit()
    const {
      snapshot: { tables: rows, objects },
      generation,
    } = await read(receipt)
    const [project] = rows.projects
    const store = objectStore(client, source)
    const assertMissing = async () => {
      const found = await db.query('SELECT 1 FROM b4projects.projects WHERE ' + where, ids)
      check(!found.rowCount)
      const account = await db.query(
        "SELECT 1 FROM public.devices WHERE org_id=$1 AND user_id=$2 AND id=$3 AND platform='macos' FOR KEY SHARE",
        [ids[0], ids[1], project.writer_id],
      )
      check(account.rowCount === 1)
    }
    await transaction(db, ids, assertMissing)
    for (const [digest, value] of Object.entries(objects)) {
      const key = objectKey(...ids, digest)
      await store.put(key, Buffer.from(value.bytes, 'base64'))
      check(sha(await store.get(key)) === digest)
    }
    // Publish metadata only after all objects are present. Never revive a
    // writer or a deployment. Retain all cost reservations and cleanup IDs.
    await transaction(db, ids, async () => {
      for (const key of [prefix, 'b4projects:' + ids.join(':')]) {
        const {
          rows: [lock],
        } = await db.query('SELECT pg_try_advisory_xact_lock(hashtextextended($1,0)) AS ok', [key])
        check(lock.ok)
      }
      await assertMissing()
      const request = randomUUID()
      const fence = generation + 1
      Object.assign(project, {
        generation: fence,
        paused: true,
        writer_released: true,
        preview: false,
        preview_state: 'disabled',
      })
      const created_at = new Date().toISOString()
      const latest = rows.revisions.at(-1)
      rows.revisions.push({ ...latest, generation: fence, request_id: request, created_at })
      rows.receipts.push({
        org_id: ids[0],
        owner_id: ids[1],
        project_id: ids[2],
        request_id: request,
        generation: fence,
        base_generation: generation,
        tree_sha256: project.tree_sha256,
        preview: null,
        preview_state: 'disabled',
      })
      for (const job of rows.jobs) {
        for (const attempt of [job, ...(job.receipt.rollbacks ?? [])]) {
          if (['building', 'queued'].includes(attempt.state)) attempt.state = 'superseded'
          if (attempt.state === 'submitting') attempt.state = 'unconfirmed'
        }
      }
      for (const table of tables) {
        const relation = 'b4projects.' + table
        await db.query(
          'INSERT INTO ' +
            relation +
            ' SELECT * FROM jsonb_populate_recordset(NULL::' +
            relation +
            ',$1::jsonb)',
          [JSON.stringify(rows[table])],
        )
      }
    })
    return { generation: generation + 1, objects: Object.keys(objects).length, state: 'released' }
  }

  async function verify(receipt) {
    await checkStorage(client, vault)
    const { generation, date } = await read(receipt)
    return { generation, date }
  }

  async function expire(old, keep) {
    await checkStorage(client, vault)
    const a = await read(old)
    const b = await read(keep)
    check(a.key !== b.key && canExpire(a, b, Date.now()))
    // A new backup from a divergent timeline cannot retire the original.
    requireHistory(a.snapshot.tables, b.snapshot.tables)
    await client.send(
      new DeleteObjectCommand({ Bucket: vault, Key: a.key, VersionId: old.version }),
    )
  }
  return { snapshot, verify, recover, expire, audit }
}
