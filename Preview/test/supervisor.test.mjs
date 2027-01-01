import assert from 'node:assert/strict'
import { execFile, spawn, spawnSync } from 'node:child_process'
import { promisify } from 'node:util'
import { randomBytes, randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { access, cp, mkdir, mkdtemp, readFile, realpath, rm, unlink, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import test from 'node:test'
import { setTimeout as sleep } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import pg from 'pg'
import { S3Client } from '@aws-sdk/client-s3'
import { buildProject } from '../build/index.mjs'
import { imageId } from '../build/io.mjs'
import { bounded, sha } from '../common.mjs'
import { isSource, tree } from '../seal.mjs'
import { withLedger } from '../db.mjs'
import { connectObjects, storageServer } from '../storage.mjs'
import { ACCOUNT } from '../hosted/instance.mjs'
import { fixtureProvider } from '../hosted/provider-fixture.mjs'
import { interruptedRead } from '../hosted/provider-flow.mjs'
import { projectPolicy } from '../hosted/project-policy.mjs'
import { deployments } from '../hosted/provider-inventory.mjs'
import { gate, step, supervise, verifyReplacement } from '../hosted/supervisor.mjs'

const sample = fileURLToPath(new URL('../../Tests/Fixtures/deployments/hello-v2/', import.meta.url))
const report = JSON.parse(await readFile(join(sample, 'report.json')))
const files = report.files.filter((f) => !f.path.startsWith('.b4/') && f.path !== 'langgraph.json')
const key = 'test-only-'.repeat(4)
const build = ({ output }) => cp(sample, output, { recursive: true })
const project = randomUUID()
const workspace = randomUUID()
const fixture = 'b4p_' + 'a'.repeat(32)
const trial = {
  org: randomUUID(), owner: randomUUID(),
  workerUrl: 'postgres://' + fixture + '_worker@127.0.0.1:54512/' + fixture,
}

async function setup(t, { org, owner, workerUrl } = trial, image = 'sha256:' + 'a'.repeat(64)) {
  const dir = await realpath(await mkdtemp(join(tmpdir(), 'b4-supervisor-')))
  t.after(() => rm(dir, { recursive: true, force: true }))
  const grant = {
    org, owner, project, workspace, id: randomUUID(), baseline: report.stageSha256, editable: [],
    image, maxSubmissions: 2, maxActiveServers: 2,
    expiresAt: new Date(Date.now() + 600_000).toISOString(),
    spend: { maxCents: 10, submissionCents: 2, hourlyCents: 8, maxMinutes: 5 },
  }
  const env = {
    B4_PREVIEW_SUPERVISOR: 'fixture-only',
    B4_PREVIEW_GRANT: join(dir, 'grant.json'), B4_PREVIEW_REPORT: join(sample, 'report.json'),
    B4_PREVIEW_DATABASE_URL: workerUrl, B4_PREVIEW_BUILD_IMAGE: grant.image,
    B4_PREVIEW_SEED: 'test-seed-only-'.repeat(3), B4_PREVIEW_LANGSMITH_KEY_FILE: join(dir, 'key'),
    AWS_REGION: 'us-east-1', B4_PREVIEW_BUCKET: 'b4-test', B4_PREVIEW_LOCAL_S3: 'http://127.0.0.1:1',
  }
  const save = (fields) =>
    writeFile(env.B4_PREVIEW_GRANT, JSON.stringify({ ...grant, ...fields }), { mode: 0o600 })
  const restore = () => writeFile(env.B4_PREVIEW_LANGSMITH_KEY_FILE, key, { mode: 0o600 })
  await save()
  await restore()
  const transport = fixtureProvider(workspace, key)
  const writes = []
  const send = async (url, options) => {
    if (url.startsWith(deployments) && options.method !== 'GET') writes.push(options.method)
    return transport(url, options)
  }
  return { grant, env, send, save, restore, writes }
}

test('Dedicated live gate rejects ambient credentials, unverified DB TLS, fixture adapters and model access', async (t) => {
  const { grant, env, send } = await setup(t)
  const { B4_PREVIEW_LOCAL_S3, ...clean } = env
  const live = {
    ...clean, B4_PREVIEW_SUPERVISOR: 'private-b4run-us', B4_HOSTED_WORKSPACE: grant.workspace,
    B4_HOSTED_ACCOUNT_ID: ACCOUNT, AWS_REGION: 'us-east-2',
    B4_PREVIEW_BUCKET: 'b4-preview-aaaaaaaaaaaa-data',
    B4_PREVIEW_DATABASE_URL: 'postgres://b4preview_worker:test@db.test.us-east-2.rds.amazonaws.com:5432/b4preview?sslmode=verify-full',
  }
  assert.equal(gate(live, grant).send, fetch)
  const offer = { ...grant, offer: 'b4run-us-release-notes-v1' }
  const shared = { ...live, B4_PREVIEW_DATABASE_URL:
    'postgres://b4preview_worker:test@b4hub-test.example.us-east-2.rds.amazonaws.com:5432/b4hub?sslmode=verify-full' }
  assert.equal(gate(shared, offer).send, fetch)
  assert.throws(() => gate(shared, grant))
  assert.throws(() => gate(live, offer))
  assert.throws(() => gate({ ...shared, B4_PREVIEW_DATABASE_URL:
    shared.B4_PREVIEW_DATABASE_URL.replace('b4hub-test', 'b4hub-prod') }, offer))
  for (const change of [
    { B4_PREVIEW_SUPERVISOR: undefined }, { B4_HOSTED_WORKSPACE: randomUUID() }, { B4_PREVIEW_LOCAL_S3 },
    { B4_PREVIEW_DATABASE_URL: live.B4_PREVIEW_DATABASE_URL.replace('verify-full', 'disable') },
    { B4_PREVIEW_DATABASE_URL: live.B4_PREVIEW_DATABASE_URL.replace('b4preview_worker', 'postgres') },
    { B4_PREVIEW_LANGSMITH_KEY_FILE: undefined }, { LANGSMITH_API_KEY: key }, { OPENAI_API_KEY: key },
    { AWS_REGION: 'us-east-1' }, { AWS_PROFILE: 'default' }, { HTTPS_PROXY: 'https://other' }, { CI: '1' },
  ]) assert.throws(() => gate({ ...live, ...change }, grant))
  for (const options of [{ send }, { build }, { command: 'work' }, { credentials: () => ({}) }])
    assert.throws(() => gate(live, grant, options))
  assert.throws(() => gate(live, { ...grant, modelTree: report.treeSha256 }))
  assert.throws(() => gate(env, grant))
  assert.throws(() => gate(env, grant, { send: fetch }))
  assert.throws(() => gate(clean, grant, { send }))
})

async function memory(t) {
  const f = await setup(t)
  const job = { generation: '1', receipt: {}, state: 'queued' }
  const head = { preview: true, authorized: true }
  const binding = {}
  t.mock.method(globalThis, 'fetch', () => assert.fail('Unexpected network'))
  t.mock.method(pg.Client.prototype, 'connect', async () => {})
  t.mock.method(pg.Client.prototype, 'end', async () => {})
  t.mock.method(pg.Client.prototype, 'query', async (sql, args) => {
    if (sql.startsWith('SELECT pg_try_advisory_lock')) return { rows: [{ acquired: true }] }
    if (sql.startsWith('SELECT preview,')) return { rows: [{ ...head, preview_state: job.state }] }
    if (sql.startsWith('SELECT project_id,tree_sha256')) return { rows: [{ ...binding }] }
    if (sql.startsWith('SELECT b.grant_id')) return { rows: [] }
    if (sql.startsWith('SELECT generation,state')) return { rows: [structuredClone(job)] }
    if (sql.startsWith('SELECT generation FROM')) return { rows: [{ generation: job.generation }] }
    if (sql.startsWith('SELECT tree_sha256')) return { rows: [{ tree_sha256: report.treeSha256, files }] }
    if (sql.startsWith('SELECT 1 FROM b4projects.projects')) return { rowCount: head.superseded ? 1 : 0 }
    if (sql.startsWith('SELECT 1 FROM b4projects.authorized_jobs')) return { rowCount: +head.authorized }
    if (sql.startsWith('UPDATE b4projects.jobs')) {
      assert.equal(args[6], job.state)
      Object.assign(job, { state: args[4], receipt: structuredClone(args[5]) })
    }
    return { rowCount: 1 }
  })
  t.mock.method(S3Client.prototype, 'send', async ({ input }) => {
    if (!input.Key) return { Status: 'Enabled' }
    const file = files.find((f) => input.Key.endsWith('/' + f.sha256))
    return { VersionId: 'one', Body: [await readFile(join(sample, 'stage', file.path))] }
  })
  const run = (overrides) => step(f.env, { send: f.send, build, ...overrides })
  return { ...f, head, job, binding, run }
}

function interruptedBuild(f) {
  f.job.state = 'building'
  f.job.receipt = { grant: f.grant.id, workspace, tree: report.treeSha256 }
}

test('A closed project settles an interrupted build before reporting an empty drain', async (t) => {
  const f = await memory(t)
  const policy = projectPolicy(report)
  await f.save({
    ...policy, spend: { maxCents: 30, submissionCents: 5, hourlyCents: 10, maxMinutes: 30 },
  })
  Object.assign(f.binding, {
    project_id: project, approved_project_id: project, workspace, terms: policy.offer,
    expires_at: new Date(f.grant.expiresAt), image: f.grant.image, editable: policy.editable,
    tree_sha256: policy.tree, stage_sha256: policy.baseline, recipe_sha256: policy.recipe,
    max_submissions: 2, closed: true,
  })
  interruptedBuild(f)
  f.head.authorized = false
  assert.equal((await f.run({ command: 'status' })).state, 'unauthorized')
  assert.equal(f.job.state, 'building')
  assert.equal((await f.run()).state, 'unauthorized')
  assert.equal(f.job.state, 'failed')
  assert.equal((await f.run({ command: 'drain' })).state, 'drained')
  assert.equal((await f.run({ command: 'receipts' })).receipts[0].state, 'failed')
  assert.deepEqual(f.writes, [])
})

test('Only scoped pre-intent builds can be settled after expiry or supersession', async (t) => {
  const f = await memory(t)
  t.mock.method(Date, 'now', () => Date.parse(f.grant.expiresAt) + 1)
  interruptedBuild(f)
  assert.equal((await f.run()).state, 'expired')
  assert.equal(f.job.state, 'failed')
  f.head.superseded = true
  interruptedBuild(f)
  await f.run()
  assert.equal(f.job.state, 'superseded')
  for (const change of [{ grant: randomUUID() }, { workspace: randomUUID() },
    { intent: 'create' }, { rollbacks: [] }, { reservation: {} }, { name: 'unknown' }]) {
    interruptedBuild(f)
    Object.assign(f.job.receipt, change)
    await f.run()
    assert.equal(f.job.state, 'building')
  }
  assert.deepEqual(f.writes, [])
})

test('An operator pause preserves a retryable current build without charging twice', async (t) => {
  const f = await memory(t)
  interruptedBuild(f)
  await f.save({ paused: true })
  assert.equal((await f.run()).state, 'paused')
  assert.equal(f.job.state, 'building')
  await f.save()
  assert.equal((await f.run()).state, 'ready')
  assert.equal((await f.run()).submissions, 1)
  assert.deepEqual(f.writes, ['POST', 'POST', 'PATCH'])
})

test('Pause never claims a queued head. A lost DELETE only observes. Missing credentials cannot authorize cleanup', async (t) => {
  const f = await memory(t)
  await f.save({ paused: true })
  assert.equal((await f.run()).state, 'paused')
  assert.equal(f.job.state, 'queued')
  assert.deepEqual(f.writes, [])
  await f.save()
  const ready = await f.run()
  assert.equal(ready.state, 'ready')
  assert.equal(ready.remainingCents, 0)
  assert.equal((await f.run()).state, 'ready')
  await f.save({ paused: true })
  await unlink(f.env.B4_PREVIEW_LANGSMITH_KEY_FILE)
  assert.equal((await f.run()).state, 'preflight-unavailable')
  assert.equal((await f.run({ command: 'status' })).outstandingServers, 1)
  assert.deepEqual(f.writes, ['POST', 'POST', 'PATCH'])
  await f.restore()
  const lost = await f.run({ send: async (url, options) => {
    const response = await f.send(url, options)
    if (options.method === 'DELETE') throw Error('lost response')
    return response
  } })
  assert.equal(lost.state, 'unconfirmed')
  assert.equal(f.job.state, 'removing')
  const final = await f.run()
  assert.equal(final.state, 'paused')
  assert.equal(final.outstandingServers, 0)
  assert.equal(final.reservedCents, 10)
  assert.deepEqual(f.writes, ['POST', 'POST', 'PATCH', 'DELETE'])
})

test('A watch pins its scope, retries a revoked credential and observes a restart without repeating writes', async (t) => {
  const f = await memory(t)
  const wire = interruptedRead(f.send)
  await unlink(f.env.B4_PREVIEW_LANGSMITH_KEY_FILE)
  const stop = new AbortController()
  const states = []
  let loops = 0
  await supervise(f.env, {
    send: wire.send, build, signal: stop.signal,
    report: (summary) => states.push(summary.state),
    delay: async () => {
      assert.ok(++loops <= 3)
      if (states.length === 1) {
        await f.restore()
        await f.save({ project: randomUUID() })
      } else if (states.length === 2) await f.save()
      else stop.abort()
    },
  })
  assert.deepEqual(states, ['preflight-unavailable', 'unavailable', 'unconfirmed'])
  const { id, revision } = f.job.receipt
  const ready = await f.run({ build: () => assert.fail('no rebuild') })
  assert.equal(ready.state, 'ready')
  assert.equal(f.job.receipt.id, id)
  assert.equal(f.job.receipt.revision, revision)
  for (const secret of [project, workspace, f.grant.id, id, revision, f.env.B4_PREVIEW_SEED, key])
    assert.ok(!JSON.stringify(ready).includes(secret))
  f.job.receipt.private = 'must-stay-private'
  const audit = await f.run({ command: 'receipts' })
  assert.equal(audit.receipts[0].server, id)
  assert.equal(audit.receipts[0].revision, revision)
  assert.equal(audit.receipts[0].assistants, 1)
  assert.ok(!JSON.stringify(audit).includes('must-stay-private'))
  f.head.authorized = false
  assert.equal((await f.run()).state, 'unauthorized')
  assert.deepEqual(f.writes, ['POST', 'POST', 'PATCH', 'DELETE'])
})

test('Expiry drains known receipts even if no worker ran at the recorded deadline', async (t) => {
  const f = await memory(t)
  assert.equal((await f.run()).state, 'ready')
  t.mock.method(Date, 'now', () => Date.parse(f.grant.expiresAt) + 1)
  const final = await supervise(f.env, { send: f.send, build })
  assert.equal(final.state, 'expired')
  assert.equal(final.outstandingServers, 0)
  assert.deepEqual(f.writes, ['POST', 'POST', 'PATCH', 'DELETE'])
})

test('A grant paused while a build runs cannot submit', async (t) => {
  const f = await memory(t)
  const result = await f.run({ build: async (input) => {
    await build(input)
    await f.save({ paused: true })
  } })
  assert.equal(result.submissions, 0)
  assert.equal((await f.run()).state, 'paused')
  assert.deepEqual(f.writes, [])
})

test('Lease expiry retires the server without a queue entry or another submission', async (t) => {
  const f = await memory(t)
  assert.equal((await f.run()).state, 'ready')
  const end = Date.parse(f.job.receipt.reservation.retireAt)
  t.mock.method(Date, 'now', () => end)
  assert.equal((await f.run()).state, 'removed')
  assert.deepEqual(f.writes, ['POST', 'POST', 'PATCH', 'DELETE'])
})

test('A lost publication response remains fenced even after grant expiry and explicit drain', async (t) => {
  const f = await memory(t)
  const result = await f.run({ send: async (url, options) => {
    const response = await f.send(url, options)
    if (options.method === 'PATCH') throw Error('lost')
    return response
  } })
  assert.equal(result.state, 'unconfirmed')
  t.mock.method(Date, 'now', () => Date.parse(f.grant.expiresAt))
  assert.equal((await f.run()).state, 'unconfirmed')
  assert.equal((await f.run({ command: 'drain' })).state, 'unconfirmed')
  assert.deepEqual(f.writes, ['POST', 'POST', 'PATCH'])
})

async function loopback(t, server) {
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => new Promise((resolve) => {
    server.close(resolve)
    server.closeAllConnections()
  }))
  return 'http://127.0.0.1:' + server.address().port
}

const checkReady = (storage, hub) => promisify(execFile)('/bin/bash', [
  '-c', 'source "$1"; ready "$2" "$3"', 'probe',
  fileURLToPath(new URL('../hosted/shared-web.sh', import.meta.url)), storage, hub,
], { env: { PATH: process.env.PATH }, timeout: 10000 })

test('Shared web startup requires the actual storage rejection and authenticated project routes', async (t) => {
  const storage = await loopback(t, storageServer({}, key, 'restore-only-'.repeat(4)))
  let status = 401
  const hub = await loopback(t, createServer((req, res) => {
    res.writeHead(req.url === '/v1/projects/backups' ? status : 404).end()
  }))
  await checkReady(storage, hub)
  status = 200
  await assert.rejects(checkReady(storage, hub))
  await assert.rejects(checkReady(hub, storage))
})

test('Shared web isolation gives the SDK a private home without forwarding ambient settings', async () => {
  // A numeric container UID may have no passwd entry. Check the exported
  // environment in a child, since unexported values remain in the shell.
  await promisify(execFile)('/bin/bash', [
    '-c', `
      source hosted/shared-web.sh
      isolate
      [[ "$HOME" == /tmp/b4-web.???????? ]]
      trap 'rmdir "$HOME"' EXIT
      [[ "$DATABASE_URL" == synthetic ]]
      "$1" --input-type=module -e "$2"
    `, 'probe', process.execPath, `
      import assert from 'node:assert/strict'
      import { stat, access, constants } from 'node:fs/promises'
      import { S3Client } from '@aws-sdk/client-s3'
      const home = process.env.HOME
      const dir = await stat(home)
      assert.ok(dir.isDirectory())
      assert.equal(dir.uid, process.getuid())
      assert.equal(dir.mode & 0o777, 0o700)
      await access(home, constants.W_OK | constants.X_OK)
      for (const name of ['DATABASE_URL', 'AWS_PROFILE', 'AWS_CONFIG_FILE', 'XDG_CONFIG_HOME'])
        assert.equal(process.env[name], undefined)
      const s3 = new S3Client({ region: 'us-east-2', ignoreConfiguredEndpointUrls: true })
      assert.equal(await s3.config.useFipsEndpoint(), false)
      s3.destroy()
    `,
  ], {
    cwd: fileURLToPath(new URL('../', import.meta.url)),
    env: { PATH: process.env.PATH, HOME: '/unused', DATABASE_URL: 'synthetic', AWS_PROFILE: 'unused',
      AWS_CONFIG_FILE: '/unused', XDG_CONFIG_HOME: '/unused' },
    timeout: 10000,
  })
})

// Run through the real SDK, version checks, write-only HTTP gateway, Hub
// transaction, restricted worker role and server-side request authentication.
async function companion(t, offer = false, restore = false) {
  const database = process.env.DATABASE_URL
  assert.match(database, /^postgres:\/\/postgres@127\.0\.0\.1:5[45]\d{3}\/postgres$/)
  const objects = new Map()
  const endpoint = await loopback(t, createServer(async (req, res) => {
    const { pathname, searchParams } = new URL(req.url, 'http://127.0.0.1')
    if (searchParams.has('versioning'))
      return res.end('<VersioningConfiguration><Status>Enabled</Status></VersioningConfiguration>')
    res.setHeader('x-amz-version-id', 'one')
    if (req.method === 'PUT' && !objects.has(pathname)) {
      objects.set(pathname, await bounded(req, 2 * 1024 * 1024))
      return res.end()
    }
    if (req.method === 'GET' && objects.has(pathname)) return res.end(objects.get(pathname))
    res.writeHead(404).end()
  }))
  const store = await connectObjects({
    B4_PREVIEW_BUCKET: 'b4-test', AWS_REGION: 'us-east-1', B4_PREVIEW_LOCAL_S3: endpoint,
  })
  const secret = randomBytes(32).toString('hex')
  const recovery = restore ? randomBytes(32).toString('hex') : undefined
  const origin = await loopback(t, storageServer(store, secret, recovery))
  const dir = await realpath(await mkdtemp(join(tmpdir(), 'b4-test-')))
  const child = spawn('Hub/target/debug/examples/fixture', [], {
    stdio: 'ignore',
    env: {
      DATABASE_URL: database, TEST_DIRECTORY: dir, B4HUB_PROJECT_PORT: '0',
      ...(offer ? { B4_TEST_OFFER: 'local-only' } : {}),
      ...(recovery ? { B4HUB_PROJECT_RESTORE_TOKEN: recovery } : {}),
      B4HUB_PROJECT_STORAGE_URL: origin, B4HUB_PROJECT_STORAGE_TOKEN: secret,
    },
  })
  const exited = once(child, 'exit')
  t.after(async () => {
    if (child.exitCode === null) child.kill('SIGTERM')
    assert.deepEqual(await exited, [0, null])
    await rm(dir, { recursive: true, force: true })
  })
  for (let i = 0; i < 200; i++) {
    assert.equal(child.exitCode, null, 'Build the disposable fixture and start the test database')
    const data = await readFile(join(dir, 'fixture.json')).catch(() => null)
    if (data) {
      const fixture = JSON.parse(data)
      await checkReady(origin, fixture.hubUrl)
      return { ...fixture, endpoint, path: join(dir, 'fixture.json') }
    }
    await sleep(100)
  }
  assert.fail('Fixture did not start')
}

const pack = fileURLToPath(new URL('../example/package/', import.meta.url))
const reviewed = join(pack, 'report.json')
async function buildTeam({ source, output }) {
  // Only the generated CLI files are fixtures. All source comes from S3.
  await cp(pack, output, { recursive: true })
  await cp(source, join(output, 'stage'), { recursive: true })
  await cp(new URL('./fixtures/release-team/', import.meta.url), join(output, 'stage'), { recursive: true })
  const current = JSON.parse(await readFile(reviewed))
  const files = current.files.filter(x => !x.path.startsWith('.b4/') && x.path !== 'langgraph.json')
  for (const item of files) {
    const bytes = await readFile(join(source, item.path))
    item.sha256 = sha(bytes)
    item.size = bytes.length
  }
  current.stageSha256 = tree(current.files)
  current.treeSha256 = tree(files)
  await writeFile(join(output, 'report.json'), JSON.stringify(current))
}

test('One approved starter flows from an invited Mac through the restricted worker and drains on pause', {
  skip: process.env.B4_SUPERVISOR_TEST !== 'local-only' || !!process.env.CI, timeout: 120000,
}, async (t) => {
  const fixture = await companion(t, true)
  const f = await setup(t, fixture)
  const { files, treeSha256, stageSha256 } = JSON.parse(await readFile(reviewed))
  const source = files.filter((file) => !file.path.startsWith('.b4/') && file.path !== 'langgraph.json')
  const terms = 'b4run-us-release-notes-v1'
  const offer = {
    project: f.grant.id, offer: terms, baseline: stageSha256, tree: treeSha256,
    editable: ['src/app/release-notes/index.ts'],
    spend: { maxCents: 30, submissionCents: 5, hourlyCents: 10, maxMinutes: 30 },
  }
  f.env.B4_PREVIEW_LOCAL_S3 = fixture.endpoint
  f.env.B4_PREVIEW_REPORT = reviewed
  const run = (command, send = f.send) => step(f.env, { send, command, build: buildTeam })
  const dbURL = new URL(process.env.DATABASE_URL)
  dbURL.pathname = new URL(fixture.workerUrl).pathname
  assert.match(dbURL.pathname, /^\/b4p_[a-f0-9]{32}$/)
  const admin = new pg.Client({ connectionString: dbURL.href })
  await admin.connect()
  try {
    await admin.query('INSERT INTO b4beta.offer (grant_id,org_id,owner_id,terms,tree_sha256,expires_at) ' +
      'VALUES ($1,$2,$3,$4,$5,$6)', [f.grant.id, fixture.org, fixture.owner, terms, treeSha256, f.grant.expiresAt])
  } finally { await admin.end() }
  await f.save({ ...offer, maxSubmissions: 3 })
  await assert.rejects(run())
  await f.save(offer)
  await verifyReplacement(f.env, { send: f.send })
  await assert.rejects(verifyReplacement(f.env, { send: fixtureProvider(randomUUID(), key) }))
  await unlink(f.env.B4_PREVIEW_LANGSMITH_KEY_FILE)
  assert.equal((await run()).state, 'awaiting-consent')
  assert.equal((await run('drain')).state, 'close-required')
  const request = async (operation, body) => {
    const res = await fetch(fixture.hubUrl + '/v1/projects/' + project + '/' + operation, {
      headers: { Authorization: 'Bearer ' + fixture.token, 'B4-Protocol': '3', 'Content-Type': 'application/json' },
      method: body ? 'POST' : 'GET', body: JSON.stringify(body), redirect: 'error',
    })
    assert.equal(res.status, 200)
    return res.json()
  }
  const blobs = {}
  for (const file of source)
    blobs[file.sha256] = (await readFile(join(pack, '../project', file.path))).toString('base64')
  const commit = (baseGeneration) => request('commit', {
    requestId: randomUUID(), baseGeneration, preview: baseGeneration > 0,
    files: source, treeSha256: tree(source), blobs: baseGeneration ? {} : blobs,
  })
  assert.equal((await commit(0)).previewState, 'disabled')
  assert.equal((await run()).state, 'awaiting-consent')
  assert.equal((await request('preview-consent', { terms, treeSha256 })).projectId, project)
  assert.equal((await run()).state, 'paused')
  assert.deepEqual(f.writes, [])
  await f.restore()
  assert.equal((await commit(1)).previewState, 'queued')
  const wire = interruptedRead(f.send)
  const interrupted = await run('step', wire.send)
  assert.equal(interrupted.state, 'unconfirmed')
  const replacement = 'replacement-only-'.repeat(3)
  await writeFile(f.env.B4_PREVIEW_LANGSMITH_KEY_FILE, replacement, { mode: 0o600 })
  // Both test keys represent the same workspace. Translate only at the synthetic transport.
  const initial = f.send
  f.send = async (url, options) => {
    if (options.headers['X-Api-Key']) {
      assert.equal(options.headers['X-Api-Key'], replacement)
      options.headers['X-Api-Key'] = key
    }
    return initial(url, options)
  }
  await verifyReplacement(f.env, { send: f.send })
  const ready = await run()
  assert.equal(ready.state, 'ready')
  assert.equal(ready.remainingCents, 15)
  assert.equal((await run('receipts')).project, project)
  const edit = async (baseGeneration) => {
    const item = source.find(x => x.path === offer.editable[0])
    const bytes = Buffer.from('// edited ' + baseGeneration + '\n' + await readFile(join(pack, '../project', item.path)))
    item.sha256 = sha(bytes)
    item.size = bytes.length
    return request('commit', {
      requestId: randomUUID(), baseGeneration, preview: true, files: source,
      treeSha256: tree(source), blobs: { [item.sha256]: bytes.toString('base64') },
    })
  }
  assert.equal((await edit(2)).previewState, 'queued')
  assert.equal((await run()).state, 'ready')
  assert.equal((await run('status')).remainingCents, 0)
  assert.equal((await edit(3)).previewState, 'queued')
  await run()
  assert.equal((await request('status')).previewState, 'failed')
  assert.equal((await request('pause', { requestId: randomUUID() })).generation, 5)
  assert.equal((await run()).outstandingServers, 0)
  assert.equal((await commit(5)).previewState, 'failed')
  assert.equal((await run('drain')).state, 'close-required')
  const operator = new pg.Client({ connectionString: dbURL.href })
  await operator.connect()
  try {
    await operator.query('UPDATE b4beta.offer SET closed=true WHERE grant_id=$1', [f.grant.id])
  } finally { await operator.end() }
  assert.equal((await run('drain')).state, 'drained')
  assert.equal(f.writes.filter(x => x === 'PATCH').length, 2)
})

function fixtureAdmin(fixture) {
  const dbURL = new URL(process.env.DATABASE_URL)
  dbURL.pathname = new URL(fixture.workerUrl).pathname
  assert.match(dbURL.pathname, /^\/b4p_[a-f0-9]{32}$/)
  return async (sql, values) => {
    const db = new pg.Client({ connectionString: dbURL.href })
    await db.connect()
    try { return await db.query(sql, values) } finally { await db.end() }
  }
}

async function openProjectOffer(admin, fixture, f, project, policy, maxSubmissions) {
  const grant = { ...policy, project, maxSubmissions,
    spend: { maxCents: 15 * maxSubmissions, submissionCents: 5, hourlyCents: 10, maxMinutes: 30 } }
  await f.save(grant)
  await admin('INSERT INTO b4beta.offer (grant_id,org_id,owner_id,terms,tree_sha256,expires_at,' +
    'approved_project_id,workspace,stage_sha256,recipe_sha256,image,editable,max_submissions) ' +
    'VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)', [
    f.grant.id, fixture.org, fixture.owner, policy.offer, policy.tree, f.grant.expiresAt,
    project, workspace, policy.baseline, policy.recipe, f.grant.image, policy.editable, maxSubmissions,
  ])
}

async function reviewMacSample(path, image) {
  // Review the pinned edited sample independently of the Mac. The unmodified
  // starter would take the fixed first-save offer in the app.
  const baseline = JSON.parse(await readFile(reviewed))
  const entry = baseline.files.find(x => x.path === 'src/app/release-notes/index.ts')
  const text = await readFile(join(pack, '../project', entry.path), 'utf8')
  const bytes = Buffer.from(text.replace('from the changes.', 'as a bullet list.'))
  assert.notEqual(entry.sha256, sha(bytes))
  Object.assign(entry, { sha256: sha(bytes), size: bytes.length })
  baseline.treeSha256 = tree(baseline.files.filter(isSource))
  baseline.stageSha256 = tree(baseline.files)
  if (!image) return baseline

  // Obtain the recipe and stage from the same local dependency image the
  // worker will use. The operator copy is independent of the uploaded blobs.
  const source = path + '.source'
  const output = path + '.pack'
  for (const file of baseline.files.filter(isSource)) {
    const data = file === entry ? bytes : await readFile(join(pack, '../project', file.path))
    assert.equal(sha(data), file.sha256)
    const target = join(source, file.path)
    await mkdir(dirname(target), { recursive: true, mode: 0o700 })
    await writeFile(target, data, { flag: 'wx', mode: 0o600 })
  }
  await buildProject({ source, output, image })
  const actual = JSON.parse(await readFile(join(output, 'report.json')))
  assert.equal(actual.treeSha256, baseline.treeSha256)
  assert.deepEqual(actual.graphs, baseline.graphs)
  return actual
}

test('Swift Mac accepts a reviewed project, previews an edit, restores and pauses on loopback', {
  skip: !('B4_MAC_TEST' in process.env),
  timeout: 540000,
}, async (t) => {
  assert.ok(process.env.B4_MAC_TEST === 'shared-loopback', 'Expected B4_MAC_TEST=shared-loopback')
  assert.ok(process.env.B4_SUPERVISOR_TEST === 'local-only', 'Expected B4_SUPERVISOR_TEST=local-only')
  assert.ok(process.platform === 'darwin' && !('CI' in process.env || 'GITHUB_ACTIONS' in process.env),
    'Run this test only on a local Mac outside CI')
  const image = process.env.B4_MAC_BUILDER
  if (image !== undefined) assert.ok(imageId.test(image), 'Provide a local builder image ID')
  // SwiftPM can spend the offer's lifetime replanning a build even with
  // --skip-build. Use Xcode's runner on the already compiled debug bundle.
  const { stdout } = await promisify(execFile)('/usr/bin/xcode-select', ['--print-path'])
  const developer = stdout.trim()
  const platform = join(developer, 'Platforms/MacOSX.platform/Developer')
  const runner = join(developer, 'Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper')
  const bundle = join(process.cwd(), '.build/debug/b4appPackageTests.xctest/Contents/MacOS/b4appPackageTests')
  await access(runner)
  await access(bundle)
  t.diagnostic(image ? 'Offline Docker builder, simulated provider' : 'Fixture build, simulated provider')
  const fixture = await companion(t, true, true)
  const admin = fixtureAdmin(fixture)
  const f = await setup(t, fixture, image)
  const baseline = await reviewMacSample(f.env.B4_PREVIEW_GRANT, image)
  const policy = projectPolicy(baseline)
  const env = { ...f.env, B4_PREVIEW_WINDOW: f.grant.id, B4_PREVIEW_LOCAL_S3: fixture.endpoint,
    B4_PREVIEW_REPORT: f.env.B4_PREVIEW_GRANT + '.report' }
  await writeFile(env.B4_PREVIEW_REPORT, JSON.stringify(baseline), { mode: 0o600 })
  const run = command => step(env, { send: f.send, command, build: image ? buildProject : buildTeam })

  const child = spawn(runner, [
    '--test-bundle-path', bundle, '--testing-library', 'swift-testing', '--filter',
    '^CoordinatorTests[.]ProjectSyncAcceptanceTests/sharedBetaLoopback',
  ], {
    stdio: ['ignore', 'inherit', 'inherit'],
    env: {
      PATH: process.env.PATH, HOME: process.env.HOME, USER: process.env.USER, TMPDIR: process.env.TMPDIR,
      DYLD_FRAMEWORK_PATH: join(platform, 'Library/Frameworks'), DYLD_LIBRARY_PATH: join(platform, 'usr/lib'),
      B4_PROJECT_TEST_MODE: 'shared-loopback', B4_PROJECT_TEST_FIXTURE: fixture.path,
    },
    timeout: 400000,
  })
  const exited = once(child, 'exit')
  const head = async (generation, state) => {
    const deadline = Date.now() + 150000
    while (Date.now() < deadline) {
      const { rows } = await admin(
        'SELECT project_id,generation::int,preview_state,tree_sha256 FROM b4projects.projects')
      if (rows.length) {
        assert.equal(rows.length, 1)
        if (rows[0].generation === generation) {
          assert.equal(rows[0].preview_state, state)
          return rows[0]
        }
        assert.ok(rows[0].generation < generation)
      }
      assert.ok(child.exitCode === null && child.signalCode === null, 'Build and run the Swift loopback test')
      await sleep(300)
    }
    assert.fail('No matching local project generation ' + generation)
  }
  try {
    const first = await head(1, 'disabled')
    assert.equal(first.tree_sha256, policy.tree)
    await openProjectOffer(admin, fixture, f, first.project_id, policy, 2)
    assert.equal((await head(2, 'queued')).tree_sha256, policy.tree)
    assert.equal((await run()).state, 'ready')
    const edit = await head(3, 'queued')
    assert.notEqual(edit.tree_sha256, policy.tree)
    const replacement = await run()
    assert.equal(replacement.state, 'ready')
    assert.equal(replacement.submissions, 2)
    assert.equal(replacement.remainingCents, 0)
    assert.deepEqual(await exited, [0, null])
    assert.equal((await head(4, 'disabled')).tree_sha256, edit.tree_sha256)
    await admin('UPDATE b4beta.offer SET closed=true WHERE grant_id=$1', [f.grant.id])
    const drained = await run('drain')
    assert.equal(drained.state, 'drained')
    assert.equal(drained.outstandingServers, 0)
    assert.equal(drained.companions, 6)
    const audit = await run('receipts')
    assert.equal(audit.project, first.project_id)
    assert.deepEqual(audit.receipts.map(r => r.tree).sort(), [policy.tree, edit.tree_sha256].sort())
    assert.ok(audit.receipts.every(r => r.state === 'removed' && r.reservedCents === 15))
    assert.equal(f.writes.filter(x => x === 'PATCH').length, 2)
  } finally {
    if (child.exitCode === null && child.signalCode === null) child.kill('SIGTERM')
    await exited
  }
})

test('Two approved projects share only verified inventory. Recover a read, roll back, drain each separately', {
  skip: process.env.B4_SUPERVISOR_TEST !== 'local-only' || !!process.env.CI, timeout: 120000,
}, async (t) => {
  const fixture = await companion(t, true)
  const transport = fixtureProvider(workspace, key)
  const admin = fixtureAdmin(fixture)
  const baseline = JSON.parse(await readFile(reviewed))
  const policy = projectPolicy(baseline)
  async function enroll(maxSubmissions) {
    const f = await setup(t, fixture)
    const project = randomUUID()
    await openProjectOffer(admin, fixture, f, project, policy, maxSubmissions)
    const request = async (name, body) => {
      const res = await fetch(fixture.hubUrl + '/v1/projects/' + project + '/' + name, {
        headers: { Authorization: 'Bearer ' + fixture.token, 'B4-Protocol': '3', 'Content-Type': 'application/json' },
        method: body ? 'POST' : 'GET', body: JSON.stringify(body), redirect: 'error',
      })
      assert.equal(res.status, 200, name)
      return res.json()
    }
    const env = { ...f.env, B4_PREVIEW_LOCAL_S3: fixture.endpoint, B4_PREVIEW_REPORT: reviewed,
      B4_PREVIEW_WINDOW: f.grant.id, B4_PREVIEW_ROLLBACK: f.env.B4_PREVIEW_GRANT + '.rollback' }
    const run = (command, send = transport) => step(env, { send, command, build: buildTeam })
    const source = structuredClone(baseline.files.filter(isSource))
    const commit = async (baseGeneration, edit) => {
      const blobs = {}
      for (const file of source) {
        if (baseGeneration && file.path !== edit) continue
        const original = await readFile(join(pack, '../project', file.path))
        const data = edit ? Buffer.concat([Buffer.from('// revision ' + baseGeneration + '\n'), original]) : original
        file.sha256 = sha(data)
        file.size = data.length
        blobs[file.sha256] = data.toString('base64')
      }
      return request('commit', { requestId: randomUUID(), baseGeneration, preview: !!baseGeneration,
        files: source, treeSha256: tree(source), blobs })
    }
    assert.equal((await commit(0)).previewState, 'disabled')
    assert.equal((await run()).state, 'awaiting-consent')
    const { editable, expiresAt, ...consent } = await request('preview-offer')
    assert.deepEqual(editable, policy.editable)
    assert.equal(expiresAt, f.grant.expiresAt)
    assert.deepEqual(consent, { grantId: f.grant.id, terms: policy.offer, treeSha256: policy.tree, maxSubmissions })
    assert.equal((await request('preview-consent', consent)).projectId, project)
    assert.equal((await commit(1, policy.editable[1])).previewState, 'queued')
    const close = () => admin('UPDATE b4beta.offer SET closed=true WHERE grant_id=$1', [f.grant.id])
    return { env, commit, run, close, request, project }
  }
  const a = await enroll(2)
  const b = await enroll(1)
  const wire = interruptedRead(transport)
  assert.equal((await a.run('step', wire.send)).state, 'unconfirmed')
  assert.equal((await a.run()).state, 'ready')
  const [original] = (await a.run('receipts')).receipts
  assert.equal(original.assistants, 3)
  assert.equal((await a.commit(2, 'src/auth.ts')).previewState, 'failed')
  assert.equal((await a.run()).state, 'failed')
  assert.equal((await a.run('status')).remainingCents, 15)
  const requestId = randomUUID()
  await writeFile(a.env.B4_PREVIEW_ROLLBACK, JSON.stringify({
    head: '3', sourceGeneration: '2', requestId, tree: original.tree,
  }), { mode: 0o600 })
  assert.equal((await a.run('rollback')).state, 'ready')
  assert.equal((await a.run('rollback')).submissions, 2)
  const [rolled] = (await a.run('receipts')).receipts
  assert.equal(rolled.requestId, requestId)
  assert.equal(rolled.stage, original.stage)
  assert.notEqual(rolled.server, original.server)
  assert.equal((await a.request('status')).generation, 3)
  assert.equal((await b.run()).state, 'ready')
  assert.equal((await b.run('status')).remainingCents, 0)
  assert.equal((await b.commit(2, policy.editable[0])).previewState, 'queued')
  await b.run()
  assert.equal((await b.request('status')).previewState, 'failed')
  assert.equal((await b.run('status')).submissions, 1)
  await b.close()
  assert.equal((await b.run('drain')).companions, 3)
  assert.equal((await a.run('status')).outstandingServers, 1)
  await a.close()
  // The automated retirement and the explicit tracing cleanup are separate.
  // A cascading source deletion between them must preserve both receipts.
  assert.equal((await a.run()).outstandingServers, 0)
  const deleted = await admin(
    'DELETE FROM b4projects.projects WHERE org_id=$1 AND owner_id=$2 AND project_id=$3',
    [fixture.org, fixture.owner, a.project],
  )
  assert.equal(deleted.rowCount, 1)
  assert.equal((await a.run('receipts')).receipts.filter((r) => r.state === 'removed').length, 2)
  const drained = await a.run('drain')
  assert.equal(drained.state, 'drained')
  assert.equal(drained.companions, 6)
})

test('Disposable Hub commits, serializes workers, reconciles, caps spend and drains tracing after pause', {
  skip: process.env.B4_SUPERVISOR_TEST !== 'local-only' || !!process.env.CI, timeout: 60000,
}, async (t) => {
  const fixture = await companion(t)
  const f = await setup(t, fixture)
  f.env.B4_PREVIEW_LOCAL_S3 = fixture.endpoint
  const request = async (operation, body) => {
    const res = await fetch(fixture.hubUrl + '/v1/projects/' + project + '/' + operation, {
      headers: {
        Authorization: 'Bearer ' + fixture.token, 'B4-Protocol': '3', 'Content-Type': 'application/json',
      },
      method: body ? 'POST' : 'GET', body: JSON.stringify(body), redirect: 'error',
    })
    assert.equal(res.status, 200)
    return res.json()
  }
  const commit = async (baseGeneration, preview) => {
    const plan = { requestId: randomUUID(), baseGeneration, preview, files, treeSha256: report.treeSha256 }
    const { missing } = await request('plan', plan)
    const blobs = {}
    for (const digest of missing) {
      const file = files.find((f) => f.sha256 === digest)
      blobs[digest] = (await readFile(join(sample, 'stage', file.path))).toString('base64')
    }
    return request('commit', { ...plan, blobs })
  }
  const run = (extra) => step(f.env, { send: f.send, build, ...extra })
  assert.equal((await commit(0, false)).previewState, 'disabled')
  assert.equal((await run()).state, 'paused')
  assert.deepEqual(f.writes, [])
  assert.equal((await commit(1, true)).previewState, 'queued')
  await withLedger(fixture.workerUrl, [fixture.org, fixture.owner, project], async () => {
    assert.deepEqual(await run(), { state: 'busy' })
  })
  const wire = interruptedRead(f.send)
  assert.equal((await run({ send: wire.send })).state, 'unconfirmed')
  assert.equal((await request('status')).previewState, 'unconfirmed')
  assert.ok(wire.didInterrupt())
  assert.equal((await run()).state, 'ready')
  assert.equal((await request('status')).previewState, 'ready')
  assert.equal((await request('pause', { requestId: randomUUID() })).generation, 3)
  assert.equal((await run()).outstandingServers, 0)
  assert.equal((await commit(3, true)).previewState, 'queued')
  assert.equal((await run()).state, 'budget-reached')
  assert.equal((await request('status')).previewState, 'queued')
  const final = await run({ command: 'drain' })
  assert.equal(final.state, 'drained')
  assert.equal(final.companions, 3)
  assert.equal(final.remainingCents, 0)
  assert.deepEqual(f.writes, ['POST', 'POST', 'PATCH', 'DELETE'])
})

test('Operator launcher binds reviewed image IDs and passes private files to Node without shell evaluation', async (t) => {
  const dir = await realpath(await mkdtemp(join(tmpdir(), 'b4-launch-')))
  t.after(() => rm(dir, { recursive: true, force: true }))
  for (const file of ['env', 'grant.json', 'key', 'ca.pem'])
    await writeFile(join(dir, file), '', { mode: 0o600 })
  const script = fileURLToPath(new URL('../hosted/beta-worker.sh', import.meta.url))
  const launch = (text, window = '') => spawnSync('bash', ['-c', `
    source "$1"
    dir=$2
    if [[ -n "$4" ]]; then select_window "$4"; fi
    stat() { if [[ -d "$3" ]]; then echo 0:700; else echo 0:600:1; fi; }
    docker() {
      if [[ "$1" == run ]]; then printf '%s\\n' "$@"
      elif [[ "$5" == b4-preview:builder* ]]; then echo 'sha256:${'b'.repeat(64)}'
      else echo 'sha256:${'a'.repeat(64)}'
      fi
    }
    printf '%s\\n' "$3" > "$dir/env"
    inputs start
    run_worker watch
  `, 'beta-worker-test', script, dir, text, window], { encoding: 'utf8' })
  const values = [
    'B4_PREVIEW_SUPERVISOR=private-b4run-us', 'AWS_REGION=us-east-2', 'B4_HOSTED_ACCOUNT_ID=' + ACCOUNT,
    'B4_PREVIEW_BUCKET=b4-preview-aaaaaaaaaaaa-data', 'B4_HOSTED_WORKSPACE=' + workspace,
    'B4_PREVIEW_SEED=' + key,
    'B4_PREVIEW_DATABASE_URL=postgres://b4preview_worker:test@beta.db.us-east-2.rds.amazonaws.com:5432/b4preview?sslmode=verify-full',
  ]
  const ok = launch(values.join('\n'))
  assert.equal(ok.status, 0, ok.stderr)
  assert.ok(!ok.stdout.includes(key) && !ok.stdout.includes('postgres://'))
  assert.ok(ok.stdout.includes('B4_PREVIEW_BUILD_IMAGE=sha256:' + 'b'.repeat(64)))
  assert.ok(ok.stdout.includes('sha256:' + 'a'.repeat(64) + '\n--env-file=' + dir + '/env'))
  assert.ok(ok.stdout.includes('--read-only') && ok.stdout.includes('readonly'))
  assert.notEqual(launch('NODE_OPTIONS=unsafe').status, 0)
  assert.notEqual(launch('B4_PREVIEW_SEED=$(invalid)').status, 0)
  assert.notEqual(launch([...values, values[0]].join('\n')).status, 0)
  assert.notEqual(launch(values.join('\n'), '../other').status, 0)
  const id = randomUUID()
  await mkdir(join(dir, id), { mode: 0o700 })
  for (const file of ['grant.json', 'key', 'ca.pem'])
    await writeFile(join(dir, id, file), '', { mode: 0o600 })
  assert.notEqual(launch(values.join('\n'), id).status, 0)
  await writeFile(join(dir, id, 'report.json'), '{}', { mode: 0o600 })
  const scoped = launch(values.join('\n'), id)
  assert.equal(scoped.status, 0, scoped.stderr)
  assert.ok(scoped.stdout.includes('B4_PREVIEW_WINDOW=' + id))
  assert.ok(scoped.stdout.includes('B4_PREVIEW_REPORT=' + join(dir, id, 'report.json')))
  assert.ok(!scoped.stdout.includes(key) && !scoped.stdout.includes('postgres://'))
})
