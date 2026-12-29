import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { DeleteObjectCommand } from '@aws-sdk/client-s3'
import { sha } from '../common.mjs'
import { tree } from '../seal.mjs'
import { inspectSnapshot, canExpire, checkStorage, recovery } from '../recovery.mjs'

function fixture() {
  const ids = [randomUUID(), randomUUID(), randomUUID()]
  const [org_id, owner_id, project_id] = ids
  const data = Buffer.from('sample')
  const digest = sha(data)
  const files = [{ path: 'package.json', size: data.length, executable: false, sha256: digest }]
  const row = { org_id, owner_id, project_id, generation: 1, tree_sha256: tree(files) }
  const request_id = randomUUID()
  const tables = {
    projects: [{ ...row, writer_id: randomUUID(), paused: false, preview: false }],
    revisions: [{ ...row, request_id, files }],
    receipts: [{ ...row, request_id, base_generation: 0, preview: false }],
    jobs: [],
  }
  return {
    ids,
    snapshot: {
      format: 1,
      tables,
      objects: { [digest]: { version: 'v1', bytes: data.toString('base64') } },
    },
  }
}

test('A project snapshot cannot cross owners, lose files or silently change its head', () => {
  const { ids, snapshot } = fixture()
  const entry = (s) => Object.values(s.objects)[0]
  assert.equal(inspectSnapshot(ids, snapshot).generation, 1)
  for (const edit of [
    (s) => (s.tables.receipts[0].owner_id = randomUUID()),
    (s) => (s.tables.projects[0].generation = 2),
    (s) => (s.tables.revisions[0].files[0].size = 7),
    (s) => (s.tables.revisions[0].files[0].path = '../src'),
    (s) => (s.tables.receipts = []),
    (s) => (entry(s).bytes = 'YQ=='),
    (s) => (entry(s).version = 'null'),
    (s) => (s.objects = {}),
    (s) => (s.objects[sha('extra')] = {}),
  ]) {
    const altered = structuredClone(snapshot)
    edit(altered)
    assert.throws(() => inspectSnapshot(ids, altered))
  }
  assert.throws(() => inspectSnapshot([ids[0], randomUUID(), ids[2]], snapshot))
})

test('Only expire a backup after 30 days with a newer verified snapshot that covers the old head', () => {
  const now = Date.parse('2026-12-28T00:00:00Z')
  const older = { date: now - 30 * 86400000, generation: 3 }
  const keep = { date: now - 86400000, generation: 4 }
  assert.equal(canExpire(older, keep, now), true)
  assert.equal(canExpire({ ...older, date: older.date + 1 }, keep, now), false)
  assert.equal(canExpire(older, older, now), false)
  assert.equal(canExpire(older, { ...keep, generation: 2 }, now), false)
})

test('Storage audit refuses disabled versioning or any missing public access block', async () => {
  const flags = [
    'BlockPublicAcls',
    'IgnorePublicAcls',
    'BlockPublicPolicy',
    'RestrictPublicBuckets',
  ]
  for (const missing of [null, 'versioning', ...flags]) {
    const client = {
      send: async () => ({
        Status: missing === 'versioning' ? 'Suspended' : 'Enabled',
        PublicAccessBlockConfiguration: Object.fromEntries(flags.map((f) => [f, f !== missing])),
      }),
    }
    if (missing) await assert.rejects(checkStorage(client, 'source'))
    else await checkStorage(client, 'source')
  }
})

function previewFixture() {
  const data = fixture()
  const { projects, revisions, receipts, jobs } = data.snapshot.tables
  const [save] = revisions
  const [receipt] = receipts
  const scope = { org_id: save.org_id, owner_id: save.owner_id, project_id: save.project_id }
  const empty = {
    ...scope,
    generation: 1,
    request_id: randomUUID(),
    tree_sha256: sha('b4-project-tree-v1\n'),
  }
  revisions.unshift({ ...empty, files: [] })
  receipts.unshift({ ...empty, base_generation: 0, preview: null })
  const grant = randomUUID(),
    workspace = randomUUID()
  const attempt = () => ({
    grant,
    workspace,
    tree: save.tree_sha256,
    id: randomUUID(),
    revision: randomUUID(),
    reservation: { cents: 20 },
    intent: 'publish',
  })
  for (const generation of [2, 3]) {
    const request_id = randomUUID()
    revisions[generation - 1] = { ...save, generation, request_id }
    receipts[generation - 1] = {
      ...receipt,
      generation,
      request_id,
      preview: true,
      base_generation: generation - 1,
    }
    jobs.push({ ...scope, generation, state: 'ready', receipt: attempt() })
  }
  receipts.push({ ...receipts.at(-1), request_id: randomUUID(), base_generation: 3 })
  jobs[1].receipt.rollbacks = [
    { requestId: randomUUID(), sourceGeneration: '2', state: 'submitting', receipt: attempt() },
  ]
  Object.assign(projects[0], { generation: 3, preview: true })
  return data
}

test('Accept early pauses and no-op saves but refuse missing generations, receipts and jobs', () => {
  const { ids, snapshot } = previewFixture()
  assert.equal(inspectSnapshot(ids, snapshot).generation, 3)
  for (const edit of [
    (t) => {
      t.revisions.splice(1, 1)
      t.receipts.splice(1, 1)
      t.jobs.shift()
    },
    (t) => t.jobs.pop(),
    (t) => t.jobs.push(t.jobs[0]),
    (t) => (t.jobs[0].generation = 1),
    (t) => (t.receipts[0].preview = false),
    (t) => (t.receipts[2].base_generation = 0),
    (t) => (t.receipts.at(-1).generation = 4),
    (t) => (t.receipts.at(-1).preview = false),
    (t) => t.receipts.push(t.receipts[0]),
    (t) => {
      t.jobs.shift()
      t.receipts[1].preview = null // pause changes source
    },
    (t) => (t.jobs[1].receipt.rollbacks[0].sourceGeneration = '3'),
  ]) {
    const altered = structuredClone(snapshot)
    edit(altered.tables)
    assert.throws(() => inspectSnapshot(ids, altered))
  }
})

function vaultFixture(ids) {
  const records = new Map()
  const deleted = []
  const client = {
    async send(command) {
      const { input } = command
      if (command instanceof DeleteObjectCommand) return deleted.push(input)
      if (input.Body) {
        records.set(input.Key, { Body: [input.Body], VersionId: 'v1' })
        return { VersionId: 'v1' }
      }
      if (!input.Key)
        return {
          Status: 'Enabled',
          PublicAccessBlockConfiguration: {
            BlockPublicAcls: true,
            IgnorePublicAcls: true,
            BlockPublicPolicy: true,
            RestrictPublicBuckets: true,
          },
        }
      return records.get(input.Key)
    },
  }
  function archive(snapshot, age) {
    const id = randomUUID()
    const bytes = Buffer.from(JSON.stringify(snapshot))
    records.set(ids.join('/') + '/' + id, {
      Body: [bytes],
      VersionId: 'v1',
      LastModified: new Date(Date.now() - age * 86400000),
    })
    return { id, version: 'v1', digest: sha(bytes) }
  }
  return { client, ids, source: 'source', vault: 'vault', deleted, archive }
}

test('Expiry preserves no-op receipts, rollback targets and reservations even when the head matches', async () => {
  const { ids, snapshot } = previewFixture()
  const vault = vaultFixture(ids)
  const old = vault.archive(snapshot, 31)
  const service = recovery(vault)
  for (const edit of [
    (t) => t.receipts.pop(),
    (t) => (t.jobs[0].receipt.id = randomUUID()),
    (t) => delete t.jobs[0].receipt.reservation,
    (t) => delete t.jobs[1].receipt.rollbacks,
    (t) => (t.jobs[1].receipt.rollbacks[0].receipt.reservation.cents = 0),
    (t) => (t.jobs[1].receipt.rollbacks[0].receipt.revision = randomUUID()),
  ]) {
    const altered = structuredClone(snapshot)
    edit(altered.tables)
    await assert.rejects(service.expire(old, vault.archive(altered, 1)))
  }
  assert.deepEqual(vault.deleted, [])
  snapshot.tables.jobs[0].state = 'removed'
  snapshot.tables.jobs[0].receipt.intent = 'remove'
  await service.expire(old, vault.archive(snapshot, 1))
  assert.deepEqual(vault.deleted, [
    { Bucket: 'vault', Key: ids.join('/') + '/' + old.id, VersionId: old.version },
  ])
})

test('Recovery fences pending rollbacks while preserving their identities and reservations', async () => {
  const { ids, snapshot } = previewFixture()
  const vault = vaultFixture(ids)
  const inserted = {}
  const db = {
    async query(sql, args) {
      if (sql.startsWith('INSERT INTO')) inserted[sql.split(' ')[2]] = JSON.parse(args[0])
      return { rowCount: sql.includes('public.devices') ? 1 : 0, rows: [{ ok: true }] }
    },
  }
  await recovery({ ...vault, db }).recover(vault.archive(snapshot, 1))
  const [attempt] = inserted['b4projects.jobs'][1].receipt.rollbacks
  assert.deepEqual(attempt, {
    ...snapshot.tables.jobs[1].receipt.rollbacks[0],
    state: 'unconfirmed',
  })
  const tables = Object.fromEntries(
    Object.entries(inserted).map(([name, rows]) => [name.split('.')[1], rows]),
  )
  assert.equal(inspectSnapshot(ids, { ...snapshot, tables }).generation, 4)
})

test('Oversized metadata is rejected before the database driver buffers the table', async () => {
  const { ids } = fixture()
  for (const size of [
    { n: '10001', bytes: '1000000' },
    { n: '10', bytes: '16777216' },
  ]) {
    const reads = []
    const db = {
      async query(sql) {
        if (sql.startsWith('SELECT count(')) return { rows: [size] }
        if (sql.includes('FROM b4projects.')) reads.push(sql)
        return { rows: [] }
      },
    }
    await assert.rejects(recovery({ ...vaultFixture(ids), db }).snapshot(), /Preview check refused/)
    assert.deepEqual(reads, [])
  }
})
