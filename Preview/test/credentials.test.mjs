import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import {
  chmod,
  link,
  mkdtemp,
  readFile,
  realpath,
  rename,
  rm,
  symlink,
  unlink,
  writeFile,
} from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import pg from 'pg'
import { controlCredential } from '../credentials.mjs'
import { run } from '../worker.mjs'

const first = 'first-fake-key-'.repeat(2)
const second = 'second-fake-key-'.repeat(2)

async function mount(t) {
  const dir = await mkdtemp(join(await realpath(tmpdir()), 'private-test-'))
  t.after(() => rm(dir, { recursive: true, force: true }))
  const path = join(dir, 'control')
  await writeFile(path, first + '\n', { mode: 0o400 })
  return { dir, path, env: { B4_PREVIEW_LANGSMITH_KEY_FILE: path } }
}

test('Rotation or revocation during preflight blocks DELETE until a fresh worker tick', async (t) => {
  const { dir, path, env } = await mount(t)
  const report = new URL('../../Tests/Fixtures/deployments/hello-v2/report.json', import.meta.url)
  const grant = {
    org: randomUUID(),
    owner: randomUUID(),
    project: randomUUID(),
    id: randomUUID(),
    workspace: randomUUID(),
    image: 'sha256:' + 'a'.repeat(64),
    expiresAt: '2099-01-01T00:00:00Z',
    maxSubmissions: 1,
    editable: ['src/app/hello/index.ts'],
    baseline: JSON.parse(await readFile(report)).stageSha256,
  }
  Object.assign(env, {
    B4_PREVIEW_GRANT: join(dir, 'grant.json'),
    B4_PREVIEW_REPORT: fileURLToPath(report),
    B4_PREVIEW_BUILD_IMAGE: grant.image,
    B4_PREVIEW_DATABASE_URL: 'postgresql://unused.local/fixture',
    B4_PREVIEW_SEED: 'test-seed-'.repeat(3),
  })
  await writeFile(env.B4_PREVIEW_GRANT, JSON.stringify(grant))
  const receipt = {
    grant: grant.id,
    workspace: grant.workspace,
    id: randomUUID(),
    revision: randomUUID(),
    name: 'b4-preview-' + 'a'.repeat(24),
  }
  const writes = []
  t.mock.method(pg.Client.prototype, 'connect', async () => {})
  t.mock.method(pg.Client.prototype, 'end', async () => {})
  t.mock.method(pg.Client.prototype, 'query', async (sql, values) => {
    if (sql.startsWith('SELECT pg_try_advisory_lock')) return { rows: [{ acquired: true }] }
    if (sql.startsWith('SELECT generation,state'))
      return { rows: [{ generation: '1', state: 'ready', receipt }] }
    if (sql.startsWith('UPDATE')) writes.push(values)
    return { rows: [], rowCount: 1 }
  })
  let deleted = false
  const calls = []
  t.mock.method(globalThis, 'fetch', async (target, { method, headers }) => {
    calls.push([method, headers['X-Api-Key']])
    if (calls.length === 1) {
      await writeFile(path + '.new', second, { mode: 0o600 })
      await rename(path + '.new', path)
    }
    if (calls.length === 2) await unlink(path)
    if (method === 'DELETE') {
      deleted = true
      return new Response(null, { status: 204 })
    }
    if (target.includes('?name=')) return Response.json({ resources: [] })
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
  await assert.rejects(run('remove', '1', env), /Preview check refused/)
  assert.deepEqual(calls, [['GET', first]])
  await assert.rejects(run('remove', '1', env), /Preview check refused/)
  assert.deepEqual(calls.slice(1), [['GET', second]])
  assert.deepEqual(writes, [])
  await writeFile(path, second, { mode: 0o600 })
  assert.equal(await run('remove', '1', env), 'removed')
  assert.deepEqual(calls.slice(2), [
    ['GET', second],
    ['DELETE', second],
    ['GET', second],
    ['GET', second],
  ])
  assert.ok(writes.length > 0)
  for (const secret of [path, first, second]) assert.ok(!JSON.stringify(writes).includes(secret))
})

test('Use exactly one source, including the original environment binding', async (t) => {
  const { env } = await mount(t)
  const direct = { LANGSMITH_API_KEY: first }
  const credential = await controlCredential(direct)
  assert.equal(credential.apiKey(), first)
  assert.equal(await credential.current(), true)
  direct.LANGSMITH_API_KEY = second
  assert.equal(await credential.current(), false)
  for (const config of [
    {},
    { ...env, ...direct },
    { ...env, LANGSMITH_API_KEY: '' },
    { ...direct, B4_PREVIEW_LANGSMITH_KEY_FILE: '' },
    { LANGSMITH_API_KEY: first + '\n' },
  ])
    await assert.rejects(controlCredential(config), /Preview check refused/)
})

test('Only visible ASCII and one optional final LF fit a bounded key file', async (t) => {
  const { path, env } = await mount(t)
  await chmod(path, 0o600)
  for (const key of ['!'.repeat(20), '~'.repeat(4096)]) {
    await writeFile(path, key + '\n')
    const credential = await controlCredential(env)
    assert.equal(credential.apiKey(), key)
    assert.equal(await credential.current(), true)
    assert.equal(JSON.stringify(credential), '{}')
  }
  for (const bad of [
    '',
    'a'.repeat(19),
    'a'.repeat(4097),
    'a'.repeat(65536),
    first + ' ',
    first + '\r\n',
    first + '\n\n',
    first + '\u0000',
    first + '\u00e9',
    Buffer.alloc(32, 0xc1),
  ]) {
    await writeFile(path, bad)
    await assert.rejects(controlCredential(env), /Preview check refused/)
  }
})

test('Revoked permissions and a missing key invalidate the tick and hide the path', async (t) => {
  const { path, env } = await mount(t)
  const credential = await controlCredential(env)
  for (const mode of [0o644, 0o700, 0o1600, 0o000]) {
    await chmod(path, mode)
    assert.equal(await credential.current(), false)
    await assert.rejects(controlCredential(env), /Preview check refused/)
  }
  await unlink(path)
  assert.equal(await credential.current(), false)
  await assert.rejects(controlCredential(env), (error) => {
    assert.equal(error.message, 'Preview check refused')
    assert.ok(!error.stack.includes(path))
    assert.equal(error.cause, undefined)
    return true
  })
})

test('Refuse links, directories and a file owned by another user', async (t) => {
  const { dir, path, env } = await mount(t)
  await symlink(path, path + '.link')
  await symlink(dir, join(dir, 'alias'))
  for (const file of [path + '.link', join(dir, 'alias', 'control'), dir])
    await assert.rejects(
      controlCredential({ B4_PREVIEW_LANGSMITH_KEY_FILE: file }),
      /Preview check refused/,
    )
  await link(path, path + '.hard')
  await assert.rejects(controlCredential(env), /Preview check refused/)
  await unlink(path + '.hard')
  const other = process.geteuid() + 1
  t.mock.method(process, 'geteuid', () => other)
  await assert.rejects(controlCredential(env), /Preview check refused/)
})
