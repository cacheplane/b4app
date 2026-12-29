import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes, randomUUID } from 'node:crypto'
import { mkdtemp, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import pg from 'pg'
import { S3Client } from '@aws-sdk/client-s3'
import { connectObjects } from '../storage.mjs'
import { run } from '../worker.mjs'
import { sha } from '../common.mjs'
import { langsmith } from '../langsmith.mjs'
import { tree } from '../seal.mjs'
import { ACCOUNT } from '../hosted/instance.mjs'
import { cleanup, confirmTrial, gate, validateFixture, waitForMac } from '../hosted/provider.mjs'
import { fixtureProvider } from '../hosted/provider-fixture.mjs'
import { exercise, interruptedRead } from '../hosted/provider-flow.mjs'
import { inventory } from '../hosted/provider-inventory.mjs'

const direct = 'private-b4run-us-with-cleanup'
const workspace = randomUUID()
const key = { apiKey: () => 'fixture-'.repeat(5), current: () => true }
const host = {
  AWS_REGION: 'us-east-2',
  TEST_DIRECTORY: '/pilot',
  B4_PROJECT_TEST_FIXTURE: '/pilot/fixture.json',
  B4_HOSTED_ACCOUNT_ID: ACCOUNT,
  B4_HOSTED_PILOT: 'isolated',
  B4_PREVIEW_BUCKET: 'b4-preview-abcdefabcdef-data',
  B4_PROJECT_TEST_ID: randomUUID(),
  B4_HOSTED_PROVIDER: 'fixture-only',
}
const live = {
  ...host, B4_HOSTED_PROVIDER: direct, B4_HOSTED_WORKSPACE: workspace,
  B4_PREVIEW_LANGSMITH_KEY_FILE: '/pilot/fixture-only',
}

test('Live and fixture modes require disjoint explicit inputs outside CI', () => {
  assert.equal(gate('run', host).mode, 'fixture-only')
  assert.equal(gate('run', live).mode, direct)
  assert.equal(gate('cleanup', live).mode, direct)
  for (const change of [
    { B4_HOSTED_PILOT: undefined }, { B4_PROJECT_TEST_FIXTURE: '/other/fixture.json' },
    { AWS_ACCESS_KEY_ID: 'unwanted' }, { PGHOST: 'other' }, { NODE_TLS_REJECT_UNAUTHORIZED: '0' },
    { CI: '' }, { GITHUB_ACTIONS: 'false' }, { AWS_REGION: 'us-east-1' },
    { B4_HOSTED_PROVIDER: undefined }, { B4_HOSTED_PROVIDER: 'fixture-only' },
    { B4_PREVIEW_LOCAL_S3: 'http://127.0.0.1:8000' },
    { B4_PREVIEW_BUCKET: 'b4-preview-abcdefabcdef-vault' }, { B4_PREVIEW_BUCKET: 'production' },
    { B4_HOSTED_WORKSPACE: undefined }, { B4_PREVIEW_LANGSMITH_KEY_FILE: undefined },
    { LANGSMITH_API_KEY: 'unwanted' }, { OPENAI_API_KEY: 'unwanted' },
  ]) assert.throws(() => gate('run', { ...live, ...change }))
  assert.throws(() => gate('cleanup', host))
  assert.throws(() => gate('watch', live))
})

test('Restrict the Hub and matching worker role/database to the ephemeral loopback fixture', () => {
  const db = 'b4p_' + 'a'.repeat(32)
  const good = {
    org: randomUUID(), owner: randomUUID(), device: randomUUID(), token: 'writer'.repeat(6),
    readerDevice: randomUUID(), readerToken: 'reader'.repeat(6), hubUrl: 'http://127.0.0.1:9010',
    workerUrl: 'postgres://' + db + '_worker@127.0.0.1:54512/' + db,
  }
  validateFixture(good)
  for (const change of [
    { hubUrl: 'https://example.org' }, { readerDevice: good.device }, { readerToken: good.token },
    { workerUrl: good.workerUrl.replace('54512', '5432') },
    { workerUrl: good.workerUrl.slice(0, -1) + 'b' },
    { workerUrl: good.workerUrl.replace('127.0.0.1', 'example.org') },
  ]) assert.throws(() => validateFixture({ ...good, ...change }))
})

test('Explicit UUID and active b4run label are both required before reading scoped inventory', async () => {
  const trial = { id: workspace, is_deleted: false, display_name: 'b4run' }
  for (const rows of [
    [], [trial, trial], [{ ...trial, id: randomUUID() }], [{ ...trial, is_deleted: true }],
    [{ ...trial, display_name: 'demo' }], [{ ...trial, display_name: 'b4run-production' }],
  ]) {
    const catalog = inventory(workspace, key, async (url, { headers, method, redirect }) => {
      assert.equal(url, 'https://api.smith.langchain.com/api/v1/workspaces')
      assert.equal(method, 'GET')
      assert.equal(redirect, 'error')
      assert.equal(headers['X-Tenant-Id'], undefined)
      return Response.json(rows)
    })
    await assert.rejects(catalog.identify())
  }
})

test('Synthetic transport runs the real private provider, loses a read and confirms exact cleanup', async (t) => {
  t.mock.method(globalThis, 'fetch', () => assert.fail('No network'))
  const send = fixtureProvider(workspace, key.apiKey())
  const catalog = inventory(workspace, key, send, async () => {})
  await catalog.identify()
  await catalog.empty()
  const wire = interruptedRead(send)
  const provider = () => langsmith({
    workspace, apiKey: key.apiKey(), seed: 'seed-'.repeat(9), send: wire.send,
  })
  const authorize = () => {}
  const r = {
    name: 'b4-preview-' + randomBytes(12).toString('hex'),
    reservation: {
      reservedAt: new Date().toISOString(),
      retireAt: new Date(Date.now() + 60000).toISOString(),
    },
    graphs: ['hello', 'ops_striage_utoday', 'release-notes'],
  }
  r.id = await provider().create(r, authorize)
  r.revision = await provider().publish(r, Buffer.from([31, 139]), authorize)
  await assert.rejects(provider().verify(r, authorize), /Interrupted observation/)
  assert.ok(wire.didInterrupt())
  await assert.rejects(catalog.empty())
  // Restart through the worker entry point. A fresh database connection sees
  // only the interrupted receipt. The injected transport must cover every read.
  const dir = await mkdtemp(join(tmpdir(), 'b4-provider-'))
  t.after(() => rm(dir, { recursive: true, force: true }))
  const reportPath = new URL('../example/package/report.json', import.meta.url)
  const grant = {
    org: randomUUID(), owner: randomUUID(), project: randomUUID(), workspace, id: randomUUID(),
    baseline: JSON.parse(await readFile(reportPath)).stageSha256,
    image: 'sha256:' + '1'.repeat(64), editable: [], maxSubmissions: 1,
    expiresAt: r.reservation.retireAt,
  }
  const env = {
    B4_PREVIEW_GRANT: join(dir, 'grant.json'), B4_PREVIEW_REPORT: reportPath.pathname,
    B4_PREVIEW_BUILD_IMAGE: grant.image, B4_PREVIEW_DATABASE_URL: 'postgres://unused.invalid/fixture',
    B4_PREVIEW_SEED: 'seed-'.repeat(9), LANGSMITH_API_KEY: key.apiKey(),
  }
  await writeFile(env.B4_PREVIEW_GRANT, JSON.stringify(grant))
  const receipt = { ...r, workspace, grant: grant.id, stage: grant.baseline }
  let saved
  t.mock.method(pg.Client.prototype, 'connect', async () => {})
  t.mock.method(pg.Client.prototype, 'end', async () => {})
  t.mock.method(pg.Client.prototype, 'query', async (sql, values) => {
    if (sql.startsWith('SELECT pg_try_advisory_lock')) return { rows: [{ acquired: true }] }
    if (sql.startsWith('SELECT generation,state'))
      return { rows: [{ generation: '2', receipt, state: 'unconfirmed' }] }
    if (sql.startsWith('UPDATE b4projects.jobs')) saved = values[5]
    return { rows: [{ generation: '2' }], rowCount: 1 }
  })
  assert.equal(await run('reconcile', undefined, env, { send: wire.send }), 'ready')
  assert.equal(saved.revision, r.revision)
  assert.equal(new Set(saved.assistants).size, 3)
  await provider().remove(r, false, authorize)
  await assert.rejects(catalog.cleanup([]))
  await assert.rejects(catalog.cleanup([{ ...r, name: 'b4-preview-' + '0'.repeat(24) }]))
  await assert.rejects(catalog.cleanup([{ ...r, reservation: { reservedAt: '2099-01-01' } }]))
  assert.equal(await catalog.cleanup([r]), 3)
  await catalog.empty()
})

test('The S3 path accepts only the supplied trial role when one is provided', async (t) => {
  let calls = 0
  const credentials = async () => ({ accessKeyId: 'test-access', secretAccessKey: 'test-secret' })
  t.mock.method(S3Client.prototype, 'send', async function (command) {
    calls++
    assert.equal(command.input.Bucket, host.B4_PREVIEW_BUCKET)
    assert.equal((await this.config.credentials()).accessKeyId, 'test-access')
    return { Status: 'Enabled' }
  })
  await connectObjects(host, credentials)
  await assert.rejects(connectObjects({ ...host, B4_PREVIEW_LOCAL_S3: 'http://127.0.0.1:1' }, credentials))
  assert.equal(calls, 1)
})

test('Cleanup stops on workspace drift, substituted trace identity or missing confirmation', async () => {
  const name = 'b4-preview-' + 'a'.repeat(24)
  const removed = [{
    name, id: randomUUID(), reservation: { reservedAt: '2020-01-01', retireAt: '2030-01-01' },
  }]
  const trace = {
    id: randomUUID(), tenant_id: workspace, name: name + '-staging', start_time: '2025-01-01',
  }
  for (const change of [
    { id: randomUUID() }, { tenant_id: randomUUID() }, { name: name + '-staging-copy' },
    { start_time: '2025-01-02' }, { name: 'demo' },
  ]) {
    let deletes = 0
    const catalog = inventory(workspace, key, async (url, { method }) => {
      if (method === 'DELETE') deletes++
      if (url.endsWith('workspaces'))
        return Response.json([{ id: workspace, is_deleted: false, display_name: 'b4run' }])
      if (url.includes('deployments')) return Response.json({ resources: [] })
      if (url.includes('sessions?')) return Response.json([trace])
      return Response.json({ ...trace, ...change })
    })
    await assert.rejects(catalog.cleanup(removed))
    assert.equal(deletes, 0)
  }
  const calls = []
  const rollback = randomUUID()
  const invoke = async (action, target) => {
    if (action === 'status') return [
      { generation: '4', server: randomUUID(), requestId: rollback },
      { generation: '4' }, { generation: '2', server: randomUUID() },
    ]
    if (action === 'budget') return { outstandingServers: 2, unconfirmed: 2 }
    calls.push(target)
    if (target === rollback) throw Error('Lost DELETE')
    return 'removed'
  }
  await assert.rejects(cleanup(invoke, () => assert.fail(), {}), /Preview check refused/)
  assert.deepEqual(calls, [rollback, '2'])
})

test('A later cleanup proves only a completed exercise with all original receipts, once', async (t) => {
  const dir = await realpath(await mkdtemp(join(tmpdir(), 'b4-confirmation-')))
  t.after(() => rm(dir, { recursive: true, force: true }))
  const grant = randomUUID()
  const stamp = { mode: direct, project: randomUUID(), grant }
  const removed = (generation) => ({
    generation, state: 'removed',
    receipt: {
      grant, workspace, id: randomUUID(), revision: randomUUID(), stage: sha('fixture'),
      intent: 'remove', graphs: ['hello'], assistants: [randomUUID()], reservation: { cents: 10 },
    },
  })
  const head = removed('4')
  head.receipt.rollbacks = [{ ...removed('4'), requestId: randomUUID(), sourceGeneration: '2' }]
  const history = async () => [head, { generation: '3', state: 'superseded', receipt: {} }, removed('2')]
  assert.equal(await confirmTrial(dir, stamp, history), false)
  await writeFile(join(dir, 'provider-exercised.json'), JSON.stringify(stamp), { mode: 0o600 })
  await assert.rejects(confirmTrial(dir, { ...stamp, grant: randomUUID() }, history))
  await assert.rejects(confirmTrial(dir, stamp, async () => [head]))
  const proof = join(dir, 'provider-complete.json')
  await assert.rejects(stat(proof), { code: 'ENOENT' })
  assert.equal(await confirmTrial(dir, stamp, history), true)
  assert.equal((await stat(proof)).mode & 0o777, 0o600)
  const saved = await readFile(proof, 'utf8')
  assert.equal(JSON.parse(saved).grant, grant)
  assert.equal(await confirmTrial(dir, stamp, history), true)
  assert.equal(await readFile(proof, 'utf8'), saved)
})

test('Rehearsal verifies coalesced edits, three unique servers, replay, spend refusal and pause', async () => {
  const report = JSON.parse(await readFile(new URL('../example/package/report.json', import.meta.url)))
  const first = {
    generation: '2', server: randomUUID(), revision: randomUUID(), assistants: 3, state: 'ready',
    tree: '6b49dd1e25769714cd6a496d6cbde12da43d89e0e6f5e72b63d5d0ecf64c98aa',
    stage: '55efba9d5d8718ce547bde4f475fc97fd5fed557edf3357fc966f328b7dbe832',
  }
  let head = { generation: 2, treeSha256: first.tree, previewState: 'queued' }
  let rows = []
  let nextStage
  let pauseId
  const hub = async (op, body) => {
    if (op === 'status') return head
    if (op === 'history') return { revisions: [head, { generation: 3, previewState: 'superseded' }] }
    if (op === 'pause') {
      pauseId ??= body.requestId
      assert.equal(body.requestId, pauseId)
      return head = { ...head, generation: 5, previewState: 'disabled' }
    }
    assert.equal(tree(body.files), body.treeSha256)
    const updated = body.files.find((f) => f.path === 'src/app/release-notes/index.ts')
    if (op === 'plan') return { missing: [updated.sha256] }
    assert.equal(sha(Buffer.from(body.blobs[updated.sha256], 'base64')), updated.sha256)
    nextStage = tree(report.files.map((f) => f.path === updated.path ? updated : f))
    return head = { generation: body.baseGeneration + 1, treeSha256: body.treeSha256, previewState: 'queued' }
  }
  const invoke = async (op, arg) => {
    if (op === 'status') return rows
    if (op === 'budget') return rows.length ? {
      submissions: 3, submissionsRemaining: 1, outstandingServers: 1,
      spend: { reservedCents: 30, remainingCents: 0 },
    } : { outstandingServers: 0, submissions: 0, expired: false }
    if (op === 'work' && head.generation === 2) {
      rows = [{ ...first, state: 'unconfirmed' }]
      return 'unconfirmed'
    }
    if (op === 'reconcile') rows = [first]
    if (op === 'work') {
      rows = [{
        ...first, server: randomUUID(), revision: randomUUID(), tree: head.treeSha256,
        stage: nextStage, generation: '4',
      }, { ...first, state: 'removed' }]
    }
    if (op === 'rollback') {
      if (rows.length === 3) return rows[0].requestId === arg.requestId ? 'ready' : 'budget-reached'
      rows[0].state = 'removed'
      rows.unshift({
        ...first, ...arg, generation: '4', server: randomUUID(), revision: randomUUID(),
      })
    }
    head.previewState = 'ready'
    return 'ready'
  }
  await exercise({ hub, invoke, report, didInterrupt: () => true, phase: () => {} })
  assert.equal(head.generation, 5)
  assert.equal(rows.length, 3)
})

const initial = {
  generation: 2, previewState: 'queued',
  treeSha256: '6b49dd1e25769714cd6a496d6cbde12da43d89e0e6f5e72b63d5d0ecf64c98aa',
}

function macStatus(t) {
  const fixture = { token: 'test-only', hubUrl: 'http://127.0.0.1:8081' }
  const project = randomUUID()
  const phases = []
  const delays = []
  let now = Date.now()
  let responses
  t.mock.method(Date, 'now', () => now)
  t.mock.method(globalThis, 'fetch', async (url, { method, redirect, headers }) => {
    assert.equal(url, fixture.hubUrl + '/v1/projects/' + project + '/status')
    assert.equal(method, 'GET')
    assert.equal(redirect, 'error')
    assert.equal(headers.Authorization, 'Bearer ' + fixture.token)
    const next = responses.shift()
    return typeof next === 'number' ? new Response(null, { status: next }) : Response.json(next)
  })
  return {
    phases, delays,
    wait(values, ttl = 450000) {
      responses = [...values]
      const grant = { project, expiresAt: new Date(now + ttl).toISOString() }
      return waitForMac(fixture, grant, (p) => phases.push(p), async (ms) => {
        delays.push(ms)
        now += ms
      })
    },
  }
}

test('Worker can start before the first Mac or after the edit, only polling authenticated status', async (t) => {
  const mac = macStatus(t)
  const backup = { generation: 1, previewState: 'disabled' }
  const hub = await mac.wait([404, backup, initial, initial, 404])
  assert.deepEqual(mac.phases, ['waiting'])
  assert.deepEqual(mac.delays, [2000, 2000, 2000])
  await assert.rejects(hub('status'), /Preview check refused/)
  await mac.wait([initial, initial])
  assert.equal(mac.delays.length, 4)
})

test('Unexpected, unstable or unapproved edits never reach a worker operation', async (t) => {
  const mac = macStatus(t)
  const other = { ...initial, treeSha256: sha('other') }
  for (const statuses of [
    [401], [503], [null], [{ generation: 1, previewState: 'queued' }],
    [{ ...initial, generation: 3 }], [{ ...initial, previewState: 'ready' }],
    [initial, 404], [initial, other],
  ]) await assert.rejects(mac.wait(statuses), /Preview check refused/)
  const hub = await mac.wait([other, other, other])
  let calls = 0
  await assert.rejects(exercise({ hub, invoke: () => calls++, phase: () => {} }), /Preview check refused/)
  assert.equal(calls, 0)
})

test('Wait ends at the earlier of grant expiry and six minutes', async (t) => {
  const mac = macStatus(t)
  await assert.rejects(mac.wait([404, 404], 2500), /Mac edit timeout/)
  assert.deepEqual(mac.delays, [2000, 500])
  mac.delays.length = 0
  await assert.rejects(mac.wait(Array(180).fill(404)), /Mac edit timeout/)
  assert.equal(mac.delays.length, 180)
  assert.ok(mac.delays.every((ms) => ms === 2000))
})

test('Cleanup waits for provider-owned traces and preserves sub-millisecond identity across UTC spellings', async () => {
  const name = 'b4-preview-' + 'b'.repeat(24)
  const removed = [{
    name, id: randomUUID(), reservation: { reservedAt: '2020-01-01', retireAt: '2030-01-01' },
  }]
  const staging = {
    id: randomUUID(), tenant_id: workspace, name: name + '-staging', start_time: '2025-03-04T12:01:02.123456Z',
  }
  const linked = { ...staging, id: randomUUID(), name: name + '-production' }
  for (const scenario of ['slow', 'permanent', 'changed']) {
    let polls = 0
    const deleted = []
    const catalog = inventory(workspace, key, async (url, { method }) => {
      if (url.endsWith('workspaces'))
        return Response.json([{ id: workspace, display_name: 'b4run', is_deleted: false }])
      if (url.includes('deployments')) return Response.json({ resources: [] })
      if (url.includes('sessions?')) {
        if (++polls < 3 || scenario === 'permanent') return Response.json([staging, linked])
        return Response.json(deleted.length ? [] : [staging])
      }
      assert.ok(polls >= 3 && url.endsWith('/' + staging.id))
      if (method === 'DELETE') {
        deleted.push(url)
        return new Response(null, { status: 204 })
      }
      const start = staging.start_time.replace(/Z$/, '+00:00')
      return Response.json({ ...staging, start_time: scenario === 'changed' ? start.replace('456', '457') : start })
    }, async () => {})
    if (scenario === 'slow') {
      assert.equal(await catalog.cleanup(removed), 1)
      assert.equal(deleted.length, 1)
    } else {
      await assert.rejects(catalog.cleanup(removed))
      assert.equal(deleted.length, 0)
    }
    assert.ok(polls <= 13)
  }
})
