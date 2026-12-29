// Optional integration test. Run after ProjectSyncAcceptanceTests in a
// disposable DB. Use only loopback object storage and an in-memory provider.
import test from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { readFile, stat } from 'node:fs/promises'
import { connectObjects } from '../storage.mjs'
import { withLedger } from '../db.mjs'
import { tick, validateGrant } from '../control.mjs'
import { buildProject } from '../build/index.mjs'
import { tree } from '../seal.mjs'
import { sha, uuid } from '../common.mjs'

const env = process.env
const options = { skip: env.B4_PROJECT_TEST_MODE !== 'local-only' || !!env.CI }
test('Mac edits, Hub, isolated build, replacement and rollback', options, async () => {
  const path = env.B4_PROJECT_TEST_FIXTURE
  assert.equal((await stat(path)).mode & 0o777, 0o600)
  const { org, owner, workerUrl, hubUrl, token } = JSON.parse(await readFile(path))
  const project = env.B4_PROJECT_TEST_ID
  assert.ok([org, owner, project].every((id) => uuid.test(id)))
  assert.match(hubUrl, /^http:\/\/127\.0\.0\.1:\d+$/)
  assert.match(
    workerUrl,
    /^postgres:\/\/b4p_[a-f0-9]{32}_worker@127\.0\.0\.1:\d{5}\/b4p_[a-f0-9]{32}$/,
  )
  assert.match(env.B4_PREVIEW_LOCAL_S3, /^http:\/\/127\.0\.0\.1:\d+$/)
  const store = await connectObjects()
  const report = JSON.parse(
    await readFile(new URL('../example/package/report.json', import.meta.url)),
  )
  const entry = 'src/app/release-notes/index.ts'
  const grant = {
    id: randomUUID(),
    org,
    owner,
    project,
    workspace: randomUUID(),
    editable: [entry],
    image: env.B4_PREVIEW_BUILD_IMAGE,
    expiresAt: new Date(Date.now() + 600000).toISOString(),
    maxSubmissions: 4,
    spend: { maxCents: 30, submissionCents: 2, hourlyCents: 8, maxMinutes: 15 },
    baseline: report.stageSha256,
  }
  const approval = validateGrant(grant, report, grant.image)
  const calls = []
  let first = true
  const provider = {
    async create(r, before) {
      await before('create')
      calls.push('create')
      return randomUUID()
    },
    async publish(r, archive, before) {
      assert.equal(archive[0], 31)
      for (const intent of ['upload-url', 'upload', 'publish']) await before(intent)
      calls.push('publish')
      return randomUUID()
    },
    async verify(r, auth) {
      await auth()
      assert.ok(r.revision && r.id && r.graphs.length === 3)
      calls.push('verify')
      if (first) {
        first = false
        throw Error('interrupted')
      }
      return r.graphs.map(() => randomUUID())
    },
    async remove(r, retry, before) {
      assert.ok(r.id && !retry)
      await before('remove')
      calls.push('remove')
    },
  }
  const ids = [org, owner, project]
  const invoke = (mode, gen) =>
    withLedger(workerUrl, ids, (db) =>
      tick(
        db,
        { grant, store, approval, provider, build: buildProject, stillApproved: () => true },
        mode,
        gen,
      ),
    )
  const request = async (operation, body) => {
    const response = await fetch(hubUrl + '/v1/projects/' + project + '/' + operation, {
      redirect: 'error',
      method: body ? 'POST' : 'GET',
      headers: {
        Authorization: 'Bearer ' + token,
        'B4-Protocol': '3',
        'content-type': 'application/json',
      },
      body: JSON.stringify(body),
    })
    assert.equal(response.status, 200)
    return response.json()
  }
  assert.equal((await request('status')).previewState, 'queued')
  await withLedger(workerUrl, ids, async () => assert.equal(await invoke('work'), 'busy'))
  assert.equal(await invoke('work'), 'unconfirmed')
  const [prior] = await invoke('status')
  assert.equal(prior.stage, '55efba9d5d8718ce547bde4f475fc97fd5fed557edf3357fc966f328b7dbe832')
  assert.equal(await invoke('reconcile'), 'ready')
  const [ready] = await invoke('status')
  assert.equal(ready.assistants, 3)
  assert.ok(ready.server === prior.server && ready.revision === prior.revision)

  assert.equal((await request('status')).previewState, 'ready')
  const original = await readFile(new URL('../example/project/' + entry, import.meta.url), 'utf8')
  for (const baseGeneration of [2, 3]) {
    const body = Buffer.from(
      original.replace('from the changes.', 'for team ' + baseGeneration + '.'),
    )
    const sha256 = sha(body)
    const files = report.files
      .filter((f) => !f.path.startsWith('.b4/') && f.path !== 'langgraph.json')
      .map((f) => (f.path === entry ? { ...f, size: body.length, sha256 } : f))
    const manifest = {
      requestId: randomUUID(),
      baseGeneration,
      preview: true,
      files,
      treeSha256: tree(files),
    }
    assert.deepEqual(await request('plan', manifest), { missing: [sha256] })
    const commit = { ...manifest, blobs: { [sha256]: body.toString('base64') } }
    const receipt = await request('commit', commit)
    assert.equal(receipt.generation, baseGeneration + 1)
    assert.deepEqual(await request('commit', commit), receipt)
  }
  const states = () =>
    withLedger(workerUrl, ids, async (db) => (await db.list()).map((row) => row.state))
  assert.deepEqual(await states(), ['queued', 'superseded', 'ready'])
  assert.equal(await invoke('work'), 'ready')
  assert.deepEqual(await states(), ['ready', 'superseded', 'removed'])
  assert.equal(await invoke('work'), 'idle')
  const [replacement] = await invoke('status')
  const target = { head: '4', sourceGeneration: '2', tree: prior.tree, requestId: randomUUID() }
  assert.equal(await invoke('rollback', target), 'ready')
  assert.equal(await invoke('rollback', target), 'ready')
  const [rollback, replaced] = await invoke('status')
  assert.equal(rollback.requestId, target.requestId)
  assert.equal(rollback.sourceGeneration, '2')
  assert.equal(rollback.stage, prior.stage)
  assert.equal(rollback.assistants, 3)
  assert.equal(replaced.state, 'removed')
  assert.equal(replaced.server, replacement.server)
  assert.notEqual(rollback.server, prior.server)
  assert.notEqual(rollback.server, replaced.server)
  assert.deepEqual(await states(), ['removed', 'superseded', 'removed'])
  const current = await request('status')
  assert.equal(current.generation, 4)
  assert.equal(current.treeSha256, replacement.tree)
  assert.notEqual(current.treeSha256, rollback.tree)
  const usage = await invoke('budget')
  assert.equal(usage.spend.reservedCents, 30)
  assert.equal(usage.spend.remainingCents, 0)
  assert.equal(usage.outstandingServers, 1)
  assert.equal(await invoke('rollback', { ...target, requestId: randomUUID() }), 'budget-reached')
  const pause = { requestId: randomUUID() }
  assert.equal((await request('pause', pause)).generation, 5)
  assert.equal((await request('pause', pause)).generation, 5)
  assert.equal(await invoke('remove', target.requestId), 'removed')
  assert.equal((await invoke('budget')).outstandingServers, 0)
  assert.equal((await request('status')).previewState, 'disabled')
  assert.deepEqual(calls, [
    'create',
    'publish',
    'verify',
    'verify',
    'create',
    'publish',
    'verify',
    'remove',
    'create',
    'publish',
    'verify',
    'remove',
    'remove',
  ])
})
