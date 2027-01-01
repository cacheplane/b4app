import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import {
  chmod, link, lstat, mkdir, mkdtemp, readdir, realpath, rename, rm, symlink, writeFile,
} from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { controlCredential } from '../credentials.mjs'
import { fixtureProvider } from '../hosted/provider-fixture.mjs'
import { trialKey } from '../hosted/trial-key.mjs'

const value = 'lsv2_pt_' + 'fake-only-'.repeat(4)
const input = [
  '# LANGSMITH_API_KEY=ignored',
  'OPENAI_API_KEY=unrelated',
  'LANGSMITH_ENDPOINT=https://untrusted.invalid',
  'B4_TRIAL_UNUSED=$(false)',
  'export LANGSMITH_API_KEY = "' + value + '" # dedicated control key',
  '',
].join('\r\n')

async function fixture(t) {
  t.mock.method(globalThis, 'fetch', () => assert.fail('No network'))
  const root = await mkdtemp(join(await realpath(tmpdir()), 'b4-trial-key-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const source = join(root, 'checkout', '.env')
  const dir = join(root, 'staging')
  await mkdir(join(root, 'checkout'), { mode: 0o700 })
  await mkdir(dir, { mode: 0o700 })
  await writeFile(source, input, { mode: 0o600 })
  const workspace = randomUUID()
  const local = ['check', source]
  const stage = ['stage', source, workspace, dir, '--approved-initial-handoff']
  const calls = []
  const provider = fixtureProvider(workspace, value)
  const send = async (url, options) => {
    calls.push([options.method, url])
    return provider(url, options)
  }
  return { root, source, dir, workspace, local, stage, calls, send }
}

function refuses(args, send, env = {}) {
  return assert.rejects(trialKey(args, env, send), (error) => {
    assert.equal(error.message, 'Trial credential check refused.')
    assert.equal(error.cause, undefined)
    assert.ok(!error.stack.includes(value))
    return true
  })
}

test('Local check returns no credential or identity and performs no requests or staging', async (t) => {
  const { source, dir, workspace, local, stage, calls, send } = await fixture(t)
  await chmod(source, 0o400)
  const env = {}
  assert.equal(await trialKey(local, env, send), 'Local input checked. Workspace and inventory unverified.')
  assert.deepEqual(env, {})
  for (const args of [
    [], ['check'], [...local, workspace], [...local, dir],
    stage.slice(0, -1), [...stage, 'extra'], stage.with(2, 'b4run'),
    stage.with(2, '00000000-0000-0000-0000-000000000000'),
  ])
    await refuses(args, send)
  for (const name of ['LANGSMITH_API_KEY', 'LANGCHAIN_API_KEY', 'B4_PREVIEW_LANGSMITH_KEY_FILE',
    'CI', 'GITHUB_ACTIONS', 'NODE_OPTIONS', 'NODE_TLS_REJECT_UNAUTHORIZED', 'HTTPS_PROXY'])
    await refuses(stage, send, { [name]: 'untrusted' })
  assert.deepEqual(calls, [])
  assert.deepEqual(await readdir(dir), [])
})

test('The local CLI redacts paths and values on success and failure', async (t) => {
  const { source, local } = await fixture(t)
  const script = join(import.meta.dirname, '../hosted/trial-key.mjs')
  // No access to provider modules, unrelated files, writes or child processes.
  const files = [script, source, join(import.meta.dirname, '../common.mjs'), join(import.meta.dirname, '../credentials.mjs')]
  const run = () => spawnSync(process.execPath, [
    '--permission', ...files.map((file) => '--allow-fs-read=' + file), script, ...local,
  ], { encoding: 'utf8', env: {} })
  const success = run()
  assert.equal(success.status, 0)
  assert.equal(success.stdout, 'Local input checked. Workspace and inventory unverified.\n')
  assert.equal(success.stderr, '')
  await chmod(source, 0o644)
  const failure = run()
  assert.equal(failure.status, 1)
  assert.equal(failure.stdout, '')
  assert.equal(failure.stderr, 'Trial credential check refused.\n')
})

test('A fresh handoff stages exactly one private key only after three scoped GETs', async (t) => {
  const { dir, stage, calls, send } = await fixture(t)
  const result = await trialKey(stage, {}, async (...args) => {
    assert.deepEqual(await readdir(dir), [])
    return send(...args)
  })
  assert.equal(result, 'Initial handoff staged. Remove the temporary key after transfer.')
  assert.deepEqual(calls, [
    ['GET', 'https://api.smith.langchain.com/api/v1/workspaces'],
    ['GET', 'https://api.host.langchain.com/v2/deployments?limit=1'],
    ['GET', 'https://api.smith.langchain.com/api/v1/sessions?limit=100&offset=0'],
  ])
  const path = join(dir, 'key')
  assert.deepEqual(await readdir(dir), ['key'])
  assert.equal((await lstat(path)).mode & 0o7777, 0o400)
  const worker = await controlCredential({ B4_PREVIEW_LANGSMITH_KEY_FILE: path })
  assert.equal(worker.apiKey(), value)
  await refuses(stage, send)
  assert.equal(await worker.current(), true)
  assert.equal(calls.length, 3)
})

test('Ambiguous, non-LangSmith or oversized inputs fail before any provider call', async (t) => {
  const { source, stage, calls, send } = await fixture(t)
  for (const text of [
    'LANGCHAIN_API_KEY=' + value,
    input + 'LANGCHAIN_API_KEY=' + value,
    input + 'LANGSMITH_API_KEY=' + value,
    input + 'export LANGSMITH_API_KEY=' + value,
    input + 'B4_PREVIEW_LANGSMITH_KEY_FILE=/other',
    input + '\0ignored',
    input + '#'.repeat(65536),
    'LANGSMITH_API_KEY=sk-' + 'x'.repeat(32),
    'LANGSMITH_API_KEY=lsv2_short',
    'LANGSMITH_API_KEY=lsv2_' + 'x'.repeat(4081),
    'LANGSMITH_API_KEY="' + value + '\nmore"',
    'LANGSMITH_API_KEY="' + value + ' space"',
    'LANGSMITH_API_KEY=' + value + 'é',
  ]) {
    await writeFile(source, text)
    await refuses(stage, send)
  }
  assert.deepEqual(calls, [])
})

test('Refuse aliases, hard links, shared inputs and unsafe destinations', async (t) => {
  const { root, source, dir, stage, calls, send } = await fixture(t)
  await chmod(source, 0o644)
  await refuses(stage, send)
  await chmod(source, 0o600)
  await symlink(source, join(root, 'alias'))
  await refuses(stage.with(1, join(root, 'alias')), send)
  await link(source, join(root, 'other'))
  await refuses(stage, send)
  await rm(join(root, 'other'))
  await symlink(dir, join(root, 'redirect'))
  await refuses(stage.with(3, join(root, 'redirect')), send)
  const inside = join(root, 'checkout', 'staging')
  await mkdir(inside, { mode: 0o700 })
  await refuses(stage.with(3, inside), send)
  await chmod(dir, 0o755)
  await refuses(stage, send)
  await chmod(dir, 0o700)
  await symlink(join(root, 'absent'), join(dir, 'key'))
  await refuses(stage, send)
  assert.deepEqual(calls, [])
  assert.deepEqual(await readdir(dir), ['key'])
})

test('Refuse a wrong identity, deployment, trace, pagination or provider error without staging', async (t) => {
  const { workspace, dir, stage, send } = await fixture(t)
  for (const [match, reply] of [
    ['/workspaces', [{ id: workspace, display_name: 'production', is_deleted: false }]],
    ['/workspaces', [{ id: randomUUID(), display_name: 'b4run', is_deleted: false }]],
    ['/deployments', { resources: [{}] }],
    ['/deployments', { resources: [], has_more: true }],
    ['/sessions', [{ name: 'unrelated', id: randomUUID() }]],
    ['/sessions', null],
  ]) {
    await refuses(stage, async (url, options) => {
      if (!url.includes(match)) return send(url, options)
      if (reply === null) throw Error(value)
      return Response.json(reply)
    })
    assert.deepEqual(await readdir(dir), [])
  }
})

test('A key or staging directory change during the last inventory read blocks handoff', async (t) => {
  const { source, dir, stage, send } = await fixture(t)
  for (const change of [
    async () => {
      await rename(dir, dir + '-before')
      await mkdir(dir, { mode: 0o700 })
    },
    () => writeFile(source, input.replace(value, value + 'new')),
  ]) {
    await refuses(stage, async (url, options) => {
      const response = await send(url, options)
      if (url.includes('/sessions')) await change()
      return response
    })
    assert.deepEqual(await readdir(dir), [])
  }
})
