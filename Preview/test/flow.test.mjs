import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import pg from 'pg'
import { S3Client } from '@aws-sdk/client-s3'
import { run } from '../worker.mjs'
import { withLedger } from '../db.mjs'
import { tick, validateGrant } from '../control.mjs'
import { verifySource, tree } from '../seal.mjs'
import { CheckFailed } from '../langsmith.mjs'
import { reserve } from '../spend.mjs'

const sample = fileURLToPath(new URL('../../Tests/Fixtures/deployments/hello-v2/', import.meta.url))
const report = JSON.parse(await readFile(join(sample, 'report.json')))
const revision = {
  tree_sha256: report.treeSha256,
  files: report.files.filter((f) => !f.path.startsWith('.b4/') && f.path !== 'langgraph.json'),
}
const grant = {
  org: randomUUID(),
  owner: randomUUID(),
  project: randomUUID(),
  workspace: randomUUID(),
  id: randomUUID(),
  image: 'sha256:' + 'a'.repeat(64),
  expiresAt: '2099-01-01T00:00:00Z',
  maxSubmissions: 2,
  spend: { maxCents: 100, submissionCents: 2, hourlyCents: 8, maxMinutes: 30 },
  baseline: report.stageSha256,
  editable: ['src/app/hello/index.ts'],
}
const approval = validateGrant(grant, report, grant.image)
function fixture(rotateOnIntent) {
  const job = { generation: '4', state: 'queued', receipt: {} }
  const jobs = [job]
  const actions = []
  let active = true
  let currentKey = true
  const superseded = (generation) => jobs.some((row) => BigInt(row.generation) > BigInt(generation))
  const db = {
    list: async () => jobs,
    active: (generation) => active && !superseded(generation),
    superseded,
    revision: () => revision,
    save: async (row, state, receipt, current) => {
      if (current !== undefined) assert.ok(db.active(current))
      row.state = state
      row.receipt = receipt
      if (rotateOnIntent && receipt.intent === rotateOnIntent) currentKey = false
    },
  }
  const services = {
    grant,
    approval,
    stillApproved: () => currentKey,
    store: {
      get: (key) => {
        const file = revision.files.find((f) => key.endsWith('/' + f.sha256))
        return readFile(join(sample, 'stage', file.path))
      },
    },
    build: async ({ output }) => cp(sample, output, { recursive: true }),
    provider: {
      create: async (r, before) => {
        await before('create')
        actions.push('create')
        assert.ok(
          jobs
            .flatMap((j) => [j, ...(j.receipt.rollbacks ?? [])])
            .some(
              (j) =>
                j.state === 'submitting' &&
                j.receipt.name === r.name &&
                j.receipt.intent === 'create' &&
                j.receipt.reservation.cents > 0,
            ),
        )
        return randomUUID()
      },
      publish: async (r, archive, before) => {
        await before('publish')
        actions.push('publish')
        assert.ok(r.id)
        assert.equal(archive[0], 31)
        return randomUUID()
      },
      verify: (r) => {
        actions.push('verify')
        assert.ok(r.revision)
        return [randomUUID()]
      },
      remove: async (r, retry, before) => {
        if (!retry) await before('remove')
        actions.push(retry ? 'lookup' : 'remove')
      },
    },
  }
  return {
    jobs,
    job,
    db,
    services,
    actions,
    revoke: () => {
      active = false
    },
    run: (...args) => tick(db, services, ...args),
  }
}
test('One approved candidate, duplicate polling and confirmed teardown', async () => {
  const f = fixture()
  assert.equal(await f.run(), 'ready')
  assert.equal(f.job.receipt.stage, report.stageSha256)
  assert.equal(await f.run(), 'idle')
  assert.equal(await f.run('remove', '4'), 'removed')
  assert.equal(await f.run('remove', '4'), 'removed')
  assert.deepEqual(f.actions, ['create', 'publish', 'verify', 'remove'])
})
test('Lost publish reply never repeats a mutation or guesses a revision', async () => {
  const f = fixture()
  f.services.provider.publish = async (r, archive, before) => {
    await before('publish')
    throw Error('lost')
  }
  assert.equal(await f.run(), 'unconfirmed')
  assert.equal(await f.run('reconcile'), 'unconfirmed')
  await assert.rejects(f.run('remove', '4'))
  assert.equal(f.job.state, 'unconfirmed')
  assert.deepEqual(f.actions, ['create'])
})
test('Observation resumes against the pinned IDs without a second build', async () => {
  const f = fixture(),
    verify = f.services.provider.verify
  f.services.provider.verify = () => {
    throw Error('unavailable')
  }
  assert.equal(await f.run(), 'unconfirmed')
  const before = f.job.receipt
  f.services.provider.verify = verify
  assert.equal(await f.run('reconcile'), 'ready')
  assert.equal(f.job.receipt.id, before.id)
  assert.equal(f.job.receipt.revision, before.revision)
  assert.deepEqual(f.actions, ['create', 'publish', 'verify'])
})
test('Failed candidate preserves the last ready deployment', async () => {
  const f = fixture()
  f.jobs.push({
    generation: '2',
    state: 'ready',
    receipt: {
      grant: grant.id,
      id: randomUUID(),
      workspace: grant.workspace,
      reservation: reserve(grant),
    },
  })
  f.services.provider.verify = () => {
    throw new CheckFailed()
  }
  assert.equal(await f.run(), 'failed')
  assert.equal(f.jobs[1].state, 'ready')
  assert.deepEqual(f.actions, ['create', 'publish'])
})
test('Reject expired consent, altered binding, cap exhaustion, staged extras and revocation', async () => {
  for (const reason of ['expired', 'cap', 'wrongTree', 'changed', 'stale', 'extra', 'revoke']) {
    const f = fixture(),
      build = f.services.build
    if (reason === 'expired') f.services.grant = { ...grant, expiresAt: '2000-01-01T00:00:00Z' }
    if (reason === 'wrongTree') f.services.grant = { ...grant, modelTree: 'c'.repeat(64) }
    if (reason === 'cap') f.services.grant = { ...grant, maxSubmissions: 0 }
    if (reason === 'stale') f.revoke()
    f.services.build = async (input) => {
      await build(input)
      if (reason === 'changed') await writeFile(join(input.output, 'stage/src/auth.ts'), 'altered')
      if (reason === 'extra') await writeFile(join(input.output, 'stage/.env'), 'forbidden')
      if (reason === 'revoke') f.revoke()
    }
    assert.ok(['failed', 'superseded', 'budget-reached'].includes(await f.run()), reason)
    assert.deepEqual(f.actions, [])
  }
})
test('Only scoped agent source may change, even with a matching new digest', () => {
  for (const path of ['src/app/hello/index.ts', 'package.json', 'src/auth.ts']) {
    const files = revision.files.map((f) =>
      f.path === path ? { ...f, sha256: '1'.repeat(64) } : f,
    )
    const run = () => verifySource(approval, { files, tree_sha256: tree(files) })
    if (path === grant.editable[0]) run()
    else assert.throws(run)
  }
  assert.throws(() => validateGrant({ ...grant, editable: ['src/auth.ts'] }, report, grant.image))
  assert.throws(() => validateGrant(grant, report, 'latest'))
  // JSON arrays stringify like their only element in a regex test but will not
  // match the deserialized receipt on the next poll.
  for (const field of ['org', 'owner', 'project', 'workspace', 'id', 'expiresAt']) {
    assert.throws(() => validateGrant({ ...grant, [field]: [grant[field]] }, report, grant.image))
  }
  assert.throws(() =>
    validateGrant({ ...grant, modelTree: [report.treeSha256] }, report, grant.image),
  )
})
test('An interrupted cleanup only observes the original server', async () => {
  const f = fixture()
  await f.run()
  const remove = f.services.provider.remove
  f.services.provider.remove = async (r, retry, before) => {
    await before('remove')
    throw Error('timeout')
  }
  await assert.rejects(f.run('remove', '4'))
  f.services.provider.remove = remove
  assert.equal(await f.run(), 'removed')
  assert.equal(f.actions.at(-1), 'lookup')
})
function enqueue(f) {
  f.jobs.unshift({ generation: '5', state: 'queued', receipt: {} })
}
test('Only the approved image reaches the builder', async () => {
  const f = fixture(),
    build = f.services.build
  let image
  f.services.build = async (input) => {
    image = input.image
    await build(input)
  }
  await f.run()
  assert.equal(image, grant.image)
})
test('Failed vacancy check leaves no submission intent and consumes no budget', async () => {
  const f = fixture(),
    create = f.services.provider.create
  f.services.grant = { ...grant, maxSubmissions: 1 }
  f.services.provider.create = () => {
    throw Error('query failed')
  }
  assert.equal(await f.run(), 'failed')
  assert.equal(f.job.receipt.name, undefined)
  enqueue(f)
  f.services.provider.create = create
  assert.equal(await f.run(), 'ready')
})
test('Rotation while saving create intent leaves the original receipt and budget intact', async () => {
  const f = fixture('create')
  await f.run()
  assert.deepEqual(f.actions, [])
  assert.deepEqual(f.job.receipt, {
    grant: grant.id,
    workspace: grant.workspace,
    tree: revision.tree_sha256,
  })
  const budget = await f.run('budget')
  assert.equal(budget.submissions, 0)
  assert.equal(budget.outstandingServers, 0)
  assert.equal(budget.unconfirmed, 0)
  f.services.stillApproved = () => true
  enqueue(f)
  assert.equal(await f.run(), 'ready')
})

test('Rotation while saving publish intent leaves a known empty server for removal', async () => {
  const f = fixture('publish')
  await f.run()
  assert.deepEqual(f.actions, ['create'])
  assert.equal(f.job.receipt.intent, 'create')
  assert.ok(f.job.receipt.id)
  assert.equal((await f.run('budget')).outstandingServers, 1)
  f.services.stillApproved = () => true
  assert.equal(await f.run('remove', '4'), 'removed')
  assert.deepEqual(f.actions, ['create', 'remove'])
})

test('Rotation while saving remove intent preserves readiness until an approved DELETE', async () => {
  const f = fixture('remove')
  assert.equal(await f.run(), 'ready')
  const previous = structuredClone(f.job.receipt)
  await assert.rejects(f.run('remove', '4'))
  assert.deepEqual(f.actions, ['create', 'publish', 'verify'])
  assert.equal(f.job.state, 'ready')
  assert.deepEqual(f.job.receipt, previous)
  assert.equal((await f.run('budget')).outstandingServers, 1)
  f.services.stillApproved = () => true
  assert.equal(await f.run('remove', '4'), 'removed')
  assert.deepEqual(f.actions, ['create', 'publish', 'verify', 'remove'])
  const budget = await f.run('budget')
  assert.equal(budget.outstandingServers, 0)
  assert.equal(budget.submissions, 1)
})

test('Lost create receipt fences the project without guessing a server ID', async () => {
  const f = fixture()
  f.services.provider.create = async (r, before) => {
    await before('create')
    throw Error('lost')
  }
  assert.equal(await f.run(), 'unconfirmed')
  assert.equal(f.job.receipt.intent, 'create')
  enqueue(f)
  assert.equal(await f.run(), 'unconfirmed')
  assert.deepEqual(f.actions, [])
})
test('A newer edit before POST or PATCH can build. Only a ready successor may retire a known empty server', async () => {
  for (const stage of ['create', 'publish']) {
    const f = fixture(),
      provider = f.services.provider,
      original = provider[stage]
    provider[stage] = async (...args) => {
      enqueue(f)
      return original(...args)
    }
    assert.equal(await f.run(), 'superseded')
    assert.deepEqual(f.actions, stage === 'create' ? [] : ['create'])
    provider[stage] = original
    assert.equal(await f.run(), 'ready')
    assert.deepEqual(
      f.actions,
      stage === 'create'
        ? ['create', 'publish', 'verify']
        : ['create', 'create', 'publish', 'verify', 'remove'],
    )
  }
})
test('A crash after upload intent cannot be mistaken for an ambiguous PATCH', async () => {
  const f = fixture()
  f.job.state = 'submitting'
  f.job.receipt = {
    grant: grant.id,
    workspace: grant.workspace,
    id: randomUUID(),
    name: 'b4-preview-' + 'a'.repeat(24),
    intent: 'upload',
    reservation: reserve(grant),
  }
  enqueue(f)
  assert.equal(await f.run('reconcile'), 'superseded')
  assert.deepEqual(f.actions, [])
  assert.equal(await f.run(), 'ready')
  assert.equal(f.job.state, 'removed')
})
test('Reconciliation observes the active revision and leaves old resources for authorized work', async () => {
  const f = fixture(),
    verify = f.services.provider.verify
  const prior = {
    generation: '3',
    state: 'ready',
    receipt: {
      grant: grant.id,
      workspace: grant.workspace,
      id: randomUUID(),
      revision: randomUUID(),
      reservation: reserve(grant),
    },
  }
  f.jobs.push(prior)
  f.services.provider.verify = () => {
    throw Error('unavailable')
  }
  assert.equal(await f.run(), 'unconfirmed')
  f.services.provider.verify = verify
  assert.equal(await f.run('reconcile'), 'ready')
  assert.equal(prior.state, 'ready')
  assert.deepEqual(f.actions, ['create', 'publish', 'verify'])
  await f.run()
  assert.equal(prior.state, 'removed')
  assert.equal(f.actions.at(-1), 'remove')
})
test('Maintenance or revocation cannot delete a submitted preview', async () => {
  const f = fixture()
  f.services.provider.verify = () => {
    f.revoke()
    throw Error('unavailable')
  }
  assert.equal(await f.run(), 'unconfirmed')
  assert.equal(await f.run('reconcile'), 'unconfirmed')
  assert.deepEqual(f.actions, ['create', 'publish'])
})
test('An authorization change during cleanup preflight preserves both previews', async () => {
  const f = fixture(),
    remove = f.services.provider.remove
  const prior = {
    generation: '3',
    state: 'ready',
    receipt: {
      grant: grant.id,
      workspace: grant.workspace,
      id: randomUUID(),
      revision: randomUUID(),
      reservation: reserve(grant),
    },
  }
  f.jobs.push(prior)
  f.services.provider.remove = (...args) => {
    f.revoke()
    return remove(...args)
  }
  await f.run()
  assert.equal(prior.state, 'ready')
  assert.equal(f.job.state, 'ready')
  assert.deepEqual(f.actions, ['create', 'publish', 'verify'])
})
test('Budget inspects local receipts without control or model credentials, even after expiry', async (t) => {
  const dir = await mkdtemp(join(tmpdir(), 'preview-budget-'))
  t.after(() => rm(dir, { recursive: true, force: true }))
  const env = {
    B4_PREVIEW_GRANT: join(dir, 'grant.json'),
    B4_PREVIEW_REPORT: join(sample, 'report.json'),
    B4_PREVIEW_BUILD_IMAGE: grant.image,
    B4_PREVIEW_DATABASE_URL: 'postgresql://unused.local/fixture',
  }
  await writeFile(
    env.B4_PREVIEW_GRANT,
    JSON.stringify({ ...grant, expiresAt: '2001-01-01T00:00:00Z' }),
  )
  const r = { grant: grant.id, workspace: grant.workspace, name: 'private', id: randomUUID() }
  fakeDatabase(t, () => ({
    rows: [
      { generation: '2', state: 'removed', receipt: r },
      { generation: '3', state: 'ready', receipt: { ...r, grant: randomUUID() } },
      { generation: '4', state: 'failed', receipt: r },
      { generation: '5', state: 'queued', receipt: {} },
    ],
  }))
  assert.deepEqual(await run('budget', undefined, env), {
    expired: true,
    submissions: 2,
    maxSubmissions: 2,
    submissionsRemaining: 0,
    outstandingServers: 2,
    maxActiveServers: 2,
    unconfirmed: 0,
    spend: {
      currency: 'USD',
      basis: 'operator-estimate',
      maxCents: 100,
      reservedCents: 0,
      remainingCents: null,
      nextCents: 10,
      unpriced: 2,
      overdue: 0,
    },
  })
  assert.equal((await run('status', undefined, env)).length, 2)
})
test('Capacity counts older grants and failed servers until receipt-backed removal', async () => {
  const f = fixture()
  f.services.grant = { ...grant, maxActiveServers: 1 }
  const prior = {
    generation: '3',
    state: 'failed',
    receipt: {
      grant: randomUUID(),
      workspace: grant.workspace,
      name: 'prior',
      id: randomUUID(),
      revision: randomUUID(),
    },
  }
  f.jobs.push(prior)
  assert.equal(await f.run(), 'capacity-reached')
  assert.equal(f.job.state, 'queued')
  assert.deepEqual(f.actions, [])
  prior.state = 'removed'
  assert.equal(await f.run(), 'ready')
  assert.equal((await f.run('budget')).submissionsRemaining, 1)
  for (const n of [null, 0, 1.5, 3, '1'])
    assert.throws(() => validateGrant({ ...grant, maxActiveServers: n }, report, grant.image))
})
test('Capacity never blocks resolving an uncertain submission or explicit removal', async () => {
  const f = fixture()
  f.services.grant = { ...grant, maxActiveServers: 1 }
  const verify = f.services.provider.verify
  f.services.provider.verify = () => {
    throw Error('lost')
  }
  assert.equal(await f.run(), 'unconfirmed')
  assert.equal((await f.run('budget')).unconfirmed, 1)
  f.services.provider.verify = verify
  assert.equal(await f.run('reconcile'), 'ready')
  assert.equal(await f.run('remove', '4'), 'removed')
  assert.equal((await f.run('budget')).outstandingServers, 0)
})

function fakeDatabase(t, query) {
  t.mock.method(pg.Client.prototype, 'connect', async () => {})
  t.mock.method(pg.Client.prototype, 'end', async () => {})
  t.mock.method(pg.Client.prototype, 'query', async (sql) => {
    if (sql.startsWith('SELECT pg_try_advisory_lock')) return { rows: [{ acquired: true }] }
    if (sql.startsWith('SELECT set_config') || ['BEGIN', 'COMMIT', 'ROLLBACK'].includes(sql))
      return {}
    return query(sql)
  })
}
test('Hub may supersede the queue between list and claim without a stale write or failed tick', async (t) => {
  const f = fixture(),
    writes = []
  fakeDatabase(t, (sql) => {
    if (sql.startsWith('SELECT generation,state')) return { rows: [f.job] }
    if (sql.includes('FROM b4projects.authorized_jobs')) return { rowCount: 1 }
    if (sql.includes('FROM b4projects.revisions')) return { rows: [revision] }
    if (sql.includes('FROM b4projects.projects'))
      return { rows: [{ generation: '5' }], rowCount: 1 }
    writes.push(sql)
    return { rowCount: 0 }
  })
  const status = await withLedger(
    'postgresql://unused.local/fixture',
    [grant.org, grant.owner, grant.project],
    (db) => tick(db, f.services),
  )
  assert.equal(status, 'superseded')
  assert.deepEqual(writes, [])
  assert.deepEqual(f.actions, [])
})
test('No model secret needed to inspect or confirm removal of a tree-bound preview', async (t) => {
  const dir = await mkdtemp(join(tmpdir(), 'preview-test-'))
  t.after(() => rm(dir, { recursive: true, force: true }))
  const env = {
    B4_PREVIEW_GRANT: join(dir, 'grant.json'),
    B4_PREVIEW_REPORT: join(sample, 'report.json'),
    B4_PREVIEW_BUILD_IMAGE: grant.image,
    B4_PREVIEW_DATABASE_URL: 'postgresql://unused.local/fixture',
    B4_PREVIEW_SEED: 'seed-'.repeat(8),
    LANGSMITH_API_KEY: 'control-'.repeat(6),
  }
  await writeFile(
    env.B4_PREVIEW_GRANT,
    JSON.stringify({ ...grant, modelTree: revision.tree_sha256 }),
  )
  fakeDatabase(t, () => ({
    rows: [
      {
        generation: '4',
        state: 'removed',
        receipt: { grant: grant.id, workspace: grant.workspace, id: randomUUID() },
      },
    ],
  }))
  assert.equal((await run('status', undefined, env))[0].state, 'removed')
  assert.equal(await run('remove', '4', env), 'removed')
})

for (const unavailable of ['model key', 'bucket versioning check']) {
  test(`An unavailable ${unavailable} leaves the same generation queued for retry`, async (t) => {
    const f = fixture()
    const dir = await mkdtemp(join(tmpdir(), 'preview-preflight-'))
    t.after(() => rm(dir, { recursive: true, force: true }))
    const env = {
      B4_PREVIEW_GRANT: join(dir, 'grant.json'),
      B4_PREVIEW_REPORT: join(sample, 'report.json'),
      B4_PREVIEW_BUILD_IMAGE: grant.image,
      B4_PREVIEW_DATABASE_URL: 'postgresql://unused.local/fixture',
      B4_PREVIEW_SEED: 'seed-'.repeat(8),
      LANGSMITH_API_KEY: 'control-'.repeat(6),
      B4_PREVIEW_BUCKET: 'fixture',
      B4_PREVIEW_LOCAL_S3: 'http://127.0.0.1:5000',
      AWS_REGION: 'us-east-1',
    }
    if (unavailable !== 'model key') env.OPENAI_API_KEY = 'model-'.repeat(6)
    f.services.grant = { ...grant, modelTree: revision.tree_sha256 }
    await writeFile(env.B4_PREVIEW_GRANT, JSON.stringify(f.services.grant))
    fakeDatabase(t, (sql) => {
      if (sql.startsWith('SELECT generation,state')) return { rows: f.jobs }
      if (sql.includes('FROM b4projects.revisions')) return { rows: [revision] }
      if (sql.includes('generation>$4')) return { rowCount: 0 }
      return { rowCount: 1, rows: [{ generation: f.job.generation }] }
    })
    const storage = t.mock.method(S3Client.prototype, 'send', async () => {
      throw Error('storage unavailable')
    })
    assert.equal(await run('work', undefined, env), 'dependencies-unavailable')
    assert.equal(storage.mock.callCount(), unavailable === 'model key' ? 0 : 1)
    assert.deepEqual(f.job, { generation: '4', state: 'queued', receipt: {} })
    assert.equal((await f.run('budget')).submissions, 0)
    assert.equal(await f.run(), 'ready')
    assert.deepEqual(f.actions, ['create', 'publish', 'verify'])
  })
}

test('At capacity a newer save does not strand an older server after a ready replacement', async () => {
  for (const blocked of ['revoked', 'other grant', 'unknown revision', 'same server', 'none']) {
    const f = fixture()
    f.services.grant = { ...grant, maxSubmissions: 3 }
    assert.equal(await f.run(), 'ready')
    const older = {
      generation: '3',
      state: 'ready',
      receipt: {
        grant: grant.id,
        workspace: grant.workspace,
        id: randomUUID(),
        revision: randomUUID(),
        reservation: reserve(grant),
      },
    }
    f.jobs.push(older)
    enqueue(f)
    if (blocked === 'revoked') f.revoke()
    if (blocked === 'same server') older.receipt.id = f.job.receipt.id
    if (blocked === 'other grant') f.job.receipt.grant = randomUUID()
    if (blocked === 'unknown revision') delete f.job.receipt.revision
    assert.equal(await f.run('reconcile'), 'idle')
    assert.equal(await f.run(), blocked === 'none' ? 'removed' : 'capacity-reached')
    assert.equal(f.jobs[0].state, 'queued')
    assert.equal(f.job.state, 'ready')
    assert.equal(older.state, blocked === 'none' ? 'removed' : 'ready')
    if (blocked === 'none') {
      assert.deepEqual(f.actions, ['create', 'publish', 'verify', 'remove'])
      assert.equal(await f.run(), 'ready')
    } else {
      assert.deepEqual(f.actions, ['create', 'publish', 'verify'])
    }
  }
})

test('New work requires explicit whole-cent pricing. Legacy grants can still inspect and remove', async (t) => {
  for (const key of Object.keys(grant.spend)) {
    for (const value of [undefined, null, '5', 0, -1, 1.5, Number.MAX_SAFE_INTEGER + 1]) {
      const spend = { ...grant.spend, [key]: value }
      assert.throws(() => validateGrant({ ...grant, spend }, report, grant.image))
    }
  }
  const spend = { ...grant.spend, hourlyCents: Number.MAX_SAFE_INTEGER }
  assert.throws(() => validateGrant({ ...grant, spend }, report, grant.image))
  const dir = await mkdtemp(join(tmpdir(), 'preview-legacy-'))
  t.after(() => rm(dir, { recursive: true, force: true }))
  const env = {
    B4_PREVIEW_GRANT: join(dir, 'grant.json'),
    B4_PREVIEW_REPORT: join(sample, 'report.json'),
    B4_PREVIEW_BUILD_IMAGE: grant.image,
    B4_PREVIEW_DATABASE_URL: 'postgresql://unused.local/fixture',
    B4_PREVIEW_SEED: 'seed-'.repeat(8),
    LANGSMITH_API_KEY: 'control-'.repeat(6),
  }
  const legacy = { ...grant, spend: undefined }
  await writeFile(env.B4_PREVIEW_GRANT, JSON.stringify(legacy))
  const receipt = { grant: grant.id, workspace: grant.workspace, id: randomUUID() }
  fakeDatabase(t, () => ({ rows: [{ generation: '4', state: 'removed', receipt }] }))
  await assert.rejects(run('work', undefined, env))
  await assert.rejects(run('rollback', rollbackRequest(), env))
  assert.equal((await run('budget', undefined, env)).spend.remainingCents, null)
  assert.equal(await run('remove', '4', env), 'removed')
  const f = fixture()
  f.services.grant = legacy
  assert.equal(await f.run(), 'spend-unavailable')
  assert.equal(f.job.state, 'queued')
  assert.deepEqual(f.actions, [])
})

test('Each attempted server reserves whole started hours in the first durable intent without refunds', async () => {
  const f = fixture()
  const spend = { maxCents: 35, hourlyCents: 8, submissionCents: 2, maxMinutes: 61 }
  f.services.grant = { ...grant, spend }
  const create = f.services.provider.create
  let beforePost
  f.services.provider.create = (r, before) =>
    create(r, async (intent) => {
      await before(intent)
      beforePost = structuredClone(f.job.receipt)
    })
  assert.equal(await f.run(), 'ready')
  assert.equal(beforePost.intent, 'create')
  assert.equal(beforePost.reservation.cents, 18)
  assert.deepEqual(beforePost.reservation, f.job.receipt.reservation)
  assert.equal(await f.run('remove', '4'), 'removed')
  assert.equal((await f.run('budget')).spend.remainingCents, 17)
  enqueue(f)
  let builds = 0
  f.services.build = () => builds++
  assert.equal(await f.run(), 'budget-reached')
  assert.equal(f.jobs[0].state, 'queued')
  assert.equal(builds, 0)
  assert.deepEqual(f.actions, ['create', 'publish', 'verify', 'remove'])
  f.services.grant = { ...grant, spend, workspace: randomUUID() }
  assert.equal(await f.run(), 'spend-unavailable')
  f.services.grant = { ...grant, spend: { ...spend, hourlyCents: 1 } }
  assert.equal(await f.run(), 'spend-unavailable')
  assert.equal((await f.run('budget')).spend.reservedCents, 18)
  delete f.job.receipt.reservation
  assert.equal(await f.run(), 'spend-unavailable')
  assert.equal((await f.run('budget')).spend.unpriced, 1)
})

test('A known server retires at the earlier deadline, even after pause. Lost DELETE only observes', async (t) => {
  let now = Date.now()
  t.mock.method(Date, 'now', () => now)
  for (const duration of [60_000, 3_600_000]) {
    const f = fixture()
    f.services.grant = { ...grant, expiresAt: new Date(now + duration).toISOString() }
    assert.equal(await f.run(), 'ready')
    const end = now + Math.min(duration, grant.spend.maxMinutes * 60_000)
    assert.equal((await f.run('status'))[0].retireAt, new Date(end).toISOString())
    f.revoke()
    now = end - 1
    assert.equal(await f.run(), 'idle')
    now++
    assert.equal((await f.run('budget')).spend.overdue, 1)
    assert.equal(await f.run('reconcile'), 'idle')
    const remove = f.services.provider.remove
    f.services.provider.remove = async (...args) => {
      await remove(...args)
      throw Error('lost')
    }
    assert.equal(await f.run(), 'unconfirmed')
    assert.equal(f.job.state, 'removing')
    f.services.provider.remove = remove
    assert.equal(await f.run(), 'removed')
    assert.equal((await f.run('budget')).spend.overdue, 0)
    assert.deepEqual(f.actions, ['create', 'publish', 'verify', 'remove', 'lookup'])
  }
})

test('Deadline during upload permits exact cleanup, never a late publication', async (t) => {
  const f = fixture()
  let now = Date.now()
  t.mock.method(Date, 'now', () => now)
  f.services.provider.publish = async (r, archive, before) => {
    await before('upload')
    now = Date.parse(r.reservation.retireAt)
    await before('publish')
    f.actions.push('publish')
    return randomUUID()
  }
  assert.equal(await f.run(), 'removed')
  assert.deepEqual(f.actions, ['create', 'remove'])
  assert.equal((await f.run('budget')).spend.reservedCents, 10)
})

test('Overdue ambiguous creates and patches consume budget and never trigger a guessed deletion', async (t) => {
  let now = Date.now()
  t.mock.method(Date, 'now', () => now)
  for (const method of ['create', 'publish']) {
    const f = fixture()
    f.services.provider[method] = async (...args) => {
      await args.at(-1)(method)
      f.actions.push(method)
      throw Error('lost')
    }
    assert.equal(await f.run(), 'unconfirmed')
    now = Date.parse(f.job.receipt.reservation.retireAt)
    enqueue(f)
    assert.equal(await f.run(), 'unconfirmed')
    const { spend } = await f.run('budget')
    assert.equal(spend.reservedCents, 10)
    assert.equal(spend.overdue, 1)
    assert.deepEqual(f.actions, method === 'create' ? ['create'] : ['create', 'publish'])
  }
})

function rollbackRequest() {
  return { head: '5', sourceGeneration: '4', tree: revision.tree_sha256, requestId: randomUUID() }
}

async function rollbackFixture() {
  const f = fixture()
  f.services.grant = { ...grant, maxSubmissions: 8 }
  assert.equal(await f.run(), 'ready')
  enqueue(f)
  assert.equal(await f.run(), 'ready')
  assert.equal(f.job.state, 'removed')
  f.actions.length = 0
  f.db.revision = (generation) => {
    assert.equal(generation, '4')
    return revision
  }
  f.request = rollbackRequest()
  f.head = f.jobs[0]
  return f
}

test('Explicit rollback rebuilds the named revision, verifies a fresh server and preserves source history', async () => {
  const f = await rollbackFixture()
  const original = structuredClone(f.job)
  const replaced = f.head.receipt.id
  const remove = f.services.provider.remove
  const removed = []
  f.services.provider.remove = async (...args) => {
    removed.push(args[0].id)
    await remove(...args)
  }
  assert.equal(await f.run('rollback', f.request), 'ready')
  const [current, head] = await f.run('status')
  assert.equal(current.requestId, f.request.requestId)
  assert.equal(current.sourceGeneration, '4')
  assert.equal(current.generation, '5')
  assert.equal(current.stage, original.receipt.stage)
  assert.equal(current.reservedCents, 10)
  assert.notEqual(current.server, original.receipt.id)
  assert.notEqual(current.server, replaced)
  assert.equal(current.assistants, 1)
  assert.equal(head.server, replaced)
  assert.equal(head.state, 'removed')
  assert.deepEqual(removed, [replaced])
  assert.deepEqual(f.job, original)
  assert.equal(await f.run('rollback', f.request), 'ready')
  assert.equal(await f.run('remove', '5'), 'removed')
  assert.equal(await f.run(), 'idle')
  assert.deepEqual(f.actions, ['create', 'publish', 'verify', 'remove'])
  assert.equal((await f.run('budget')).spend.reservedCents, 30)
  assert.equal(await f.run('remove', current.requestId), 'removed')
  assert.equal(await f.run('rollback', f.request), 'removed')
  assert.equal((await f.run('budget')).outstandingServers, 0)
  assert.deepEqual(removed, [replaced, current.server])
})

test('An unavailable dependency leaves the rollback request retryable', async () => {
  const f = await rollbackFixture()
  f.services.prepare = async () => {
    throw Error('storage unavailable')
  }
  assert.equal(await f.run('rollback', f.request), 'dependencies-unavailable')
  assert.equal(f.head.receipt.rollbacks, undefined)
  assert.deepEqual(f.actions, [])
  f.services.prepare = async () => ({ publisher: f.services.provider, store: f.services.store })
  assert.equal(await f.run('rollback', f.request), 'ready')
  assert.deepEqual(f.actions, ['create', 'publish', 'verify', 'remove'])
})

test('Rollback rejects unverified backups, substituted requests and stale authority before submission', async () => {
  const f = await rollbackFixture()
  for (const mutation of [
    { head: '05' },
    { head: '6' },
    { head: '9223372036854775808' },
    { sourceGeneration: '5' },
    { sourceGeneration: '3' },
    { sourceGeneration: 4 },
    { tree: [f.request.tree] },
    { tree: 'a'.repeat(64) },
    { requestId: 'not-a-uuid' },
  ])
    await assert.rejects(f.run('rollback', { ...f.request, ...mutation }))
  const prior = f.job.receipt
  for (const extra of [{ workspace: randomUUID() }, { assistants: [] }, { revision: undefined }]) {
    f.job.receipt = { ...prior, ...extra }
    await assert.rejects(f.run('rollback', f.request))
  }
  f.job.receipt = prior
  f.services.grant = { ...f.services.grant, maxActiveServers: 1 }
  assert.equal(await f.run('rollback', f.request), 'capacity-reached')
  f.services.grant = { ...f.services.grant, maxActiveServers: 2, maxSubmissions: 2 }
  assert.equal(await f.run('rollback', f.request), 'budget-reached')
  f.revoke()
  assert.equal(await f.run('rollback', f.request), 'failed')
  assert.equal(f.head.state, 'ready')
  assert.deepEqual(f.actions, [])
})

test('Rollback checks source, stage, model binding and head again before any provider write', async () => {
  for (const failure of ['tree', 'stage', 'model', 'handoff']) {
    const f = await rollbackFixture()
    if (failure === 'tree') f.db.revision = () => ({ ...revision, tree_sha256: 'a'.repeat(64) })
    if (failure === 'stage') f.job.receipt.stage = 'a'.repeat(64)
    if (failure === 'model') f.services.grant = { ...f.services.grant, modelTree: 'a'.repeat(64) }
    if (failure === 'handoff') {
      const build = f.services.build
      f.services.build = async (args) => {
        await build(args)
        f.revoke()
      }
    }
    assert.equal(await f.run('rollback', f.request), 'failed')
    assert.equal(f.head.state, 'ready')
    assert.equal((await f.run('budget')).spend.reservedCents, 20)
    assert.deepEqual(f.actions, [])
  }
})

test('Failed rollback keeps the good preview. Cleanup by request cannot remove its parent', async () => {
  const f = await rollbackFixture()
  f.services.provider.verify = () => {
    f.actions.push('verify')
    throw new CheckFailed()
  }
  assert.equal(await f.run('rollback', f.request), 'failed')
  assert.equal(await f.run('rollback', f.request), 'failed')
  assert.equal(await f.run(), 'idle')
  assert.deepEqual(f.actions, ['create', 'publish', 'verify'])
  const [failed, ready] = await f.run('status')
  assert.equal(failed.state, 'failed')
  assert.equal(ready.state, 'ready')
  assert.equal(await f.run('remove', f.request.requestId), 'removed')
  assert.equal(f.head.state, 'ready')
  assert.equal((await f.run('budget')).spend.reservedCents, 30)
})

test('A lost rollback mutation fences future work and cannot be replayed under another request', async () => {
  const f = await rollbackFixture()
  f.services.provider.publish = async (r, archive, before) => {
    await before('publish')
    f.actions.push('publish')
    throw Error('lost response')
  }
  assert.equal(await f.run('rollback', f.request), 'unconfirmed')
  assert.equal(await f.run('rollback', f.request), 'unconfirmed')
  await assert.rejects(f.run('rollback', { ...f.request, tree: 'a'.repeat(64) }))
  assert.equal(await f.run('rollback', rollbackRequest()), 'unconfirmed')
  assert.equal(await f.run('reconcile'), 'unconfirmed')
  assert.equal(await f.run(), 'unconfirmed')
  assert.deepEqual(f.actions, ['create', 'publish'])
  assert.equal(f.head.state, 'ready')
  assert.equal((await f.run('budget')).outstandingServers, 2)
})

test('Rollback verification resumes by observation. A later work tick completes only the old teardown', async () => {
  const f = await rollbackFixture()
  const verify = f.services.provider.verify
  f.services.provider.verify = () => {
    throw Error('lost observation')
  }
  assert.equal(await f.run('rollback', f.request), 'unconfirmed')
  f.services.provider.verify = verify
  assert.equal(await f.run('reconcile'), 'ready')
  assert.equal(f.head.state, 'ready')
  assert.deepEqual(f.actions, ['create', 'publish', 'verify'])
  assert.equal(await f.run(), 'idle')
  assert.equal(f.head.state, 'removed')
  assert.equal(await f.run('rollback', f.request), 'ready')
  assert.deepEqual(f.actions, ['create', 'publish', 'verify', 'remove'])
  f.jobs.unshift({ generation: '6', state: 'queued', receipt: {} })
  f.db.revision = () => revision
  assert.equal(await f.run(), 'ready')
  assert.equal((await f.run('budget')).outstandingServers, 1)
  assert.equal(await f.run('rollback', f.request), 'removed')
})

test('A partial assistant check cannot authorize retirement during rollback', async () => {
  const f = await rollbackFixture()
  f.services.provider.verify = () => []
  assert.equal(await f.run('rollback', f.request), 'unconfirmed')
  assert.equal(f.head.state, 'ready')
  assert.deepEqual(f.actions, ['create', 'publish'])
})

test('Expired rollback and parent both get cleanup even when one delete is uncertain', async (t) => {
  let now = Date.now()
  t.mock.method(Date, 'now', () => now)
  const f = await rollbackFixture()
  f.services.provider.verify = () => {
    throw new CheckFailed()
  }
  assert.equal(await f.run('rollback', f.request), 'failed')
  const [failed, ready] = await f.run('status')
  const remove = f.services.provider.remove
  const deletions = []
  f.services.provider.remove = async (r, retry, before) => {
    await remove(r, retry, before)
    if (!retry) deletions.push(r.id)
    if (r.id === failed.server) throw Error('unknown')
  }
  now = Date.parse(failed.retireAt)
  assert.equal(await f.run(), 'unconfirmed')
  assert.equal(await f.run(), 'unconfirmed')
  assert.equal((await f.run('budget')).spend.overdue, 1)
  assert.deepEqual(deletions, [failed.server, ready.server])
  assert.equal(f.actions.at(-1), 'lookup')
})

test('Work retires an expired model-bound grant without storage or model credentials', async (t) => {
  const dir = await mkdtemp(join(tmpdir(), 'preview-expiry-'))
  t.after(() => rm(dir, { recursive: true, force: true }))
  const env = {
    B4_PREVIEW_GRANT: join(dir, 'grant.json'),
    B4_PREVIEW_REPORT: join(sample, 'report.json'),
    B4_PREVIEW_BUILD_IMAGE: grant.image,
    B4_PREVIEW_DATABASE_URL: 'postgresql://unused.local/fixture',
    B4_PREVIEW_SEED: 'seed-'.repeat(8),
    LANGSMITH_API_KEY: 'control-'.repeat(6),
  }
  let now = Date.now()
  t.mock.method(Date, 'now', () => now)
  const bound = {
    ...grant,
    modelTree: revision.tree_sha256,
    expiresAt: new Date(now + 1).toISOString(),
  }
  await writeFile(env.B4_PREVIEW_GRANT, JSON.stringify(bound))
  const receipt = {
    grant: grant.id,
    workspace: grant.workspace,
    id: randomUUID(),
    revision: randomUUID(),
    name: 'b4-preview-' + 'a'.repeat(24),
    reservation: reserve(bound),
  }
  now++
  fakeDatabase(t, () => ({ rows: [{ generation: '4', state: 'ready', receipt }], rowCount: 1 }))
  const calls = []
  let deleted = false
  t.mock.method(globalThis, 'fetch', async (target, { method }) => {
    calls.push(method)
    if (target.includes('?name=')) return Response.json({ resources: [] })
    assert.equal(
      target.split('?')[0],
      'https://api.host.langchain.com/v2/deployments/' + receipt.id,
    )
    if (method === 'DELETE') {
      deleted = true
      return new Response(null, { status: 204 })
    }
    if (deleted) return new Response(null, { status: 404 })
    return Response.json({
      id: receipt.id,
      name: receipt.name,
      tenant_id: grant.workspace,
      shareable: false,
      source: 'internal_source',
      deployment_tier: 'SERVERLESS_S',
      latest_revision_id: receipt.revision,
      active_revision_id: receipt.revision,
    })
  })
  assert.equal(await run('work', undefined, env), 'removed')
  assert.deepEqual(calls, ['GET', 'DELETE', 'GET', 'GET'])
})
