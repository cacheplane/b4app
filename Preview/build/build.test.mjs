import assert from 'node:assert/strict'
import { appendFile, cp, link, mkdtemp, readdir, readFile, rm, stat, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { capture, decode, tree } from './envelope.mjs'
import { approvedLock, stageContext } from './image.mjs'
import { buildProject, containerArgs } from './index.mjs'
import { dockerEnv } from './io.mjs'

const fixture = new URL('../../Tests/Fixtures/deployments/hello-v2/', import.meta.url)
const report = JSON.parse(await readFile(new URL('report.json', fixture)))
const source = new Map()
const content = []
for (const { path } of report.files) {
  const data = await readFile(new URL('stage/' + path, fixture))
  if (!path.startsWith('.b4/') && path !== 'langgraph.json') source.set(path, data)
  content.push(data.toString('base64'))
}

async function scratch(t) {
  const path = await mkdtemp(join(tmpdir(), 'preview-test-'))
  t.after(() => rm(path, { force: true, recursive: true }))
  return path
}

test('fixed container profile and clean Docker configuration', () => {
  const id = 'sha256:' + '1'.repeat(64)
  const args = containerArgs('/private/project', id, 'worker-id')
  assert.equal(args.at(-1), id)
  for (const required of ['--read-only', '--pull=never', '--network=none', '--cap-drop=ALL',
    '--security-opt=no-new-privileges', '--user=1000:1000', '--log-driver=none', '--pids-limit=128',
    '--memory=1g', '--cpus=1', '--rm']) assert.ok(args.includes(required))
  assert.equal(args.filter(x => x === '--mount').length, 1)
  assert.equal(args[args.indexOf('--mount') + 1], 'type=bind,source=/private/project,target=/input,readonly,bind-recursive=disabled')
  assert.equal(args.some(x => /docker\.sock|--volume|--env/.test(x)), false)
  assert.deepEqual(Object.keys(dockerEnv('/scratch')).sort(), ['DOCKER_CONFIG', 'DOCKER_HOST', 'HOME', 'PATH'])
  assert.throws(() => containerArgs('/input,volume', id, 'worker-id'))
  assert.throws(() => containerArgs('/input', 'node:latest', 'worker-id'))
})

test('only approved pinned public registry locks qualify for image preparation', () => {
  const manifest = JSON.parse(source.get('package.json'))
  const lock = JSON.parse(source.get('package-lock.json'))
  assert.equal(approvedLock(manifest, lock), false) // superseded CLI
  const cli = lock.packages['node_modules/@b4run/cli']
  for (const version of ['0.15.18', '0.15.19', '0.15.20']) {
    cli.resolved = cli.resolved.replace(cli.version, version)
    manifest.dependencies['@b4run/cli'] = lock.packages[''].dependencies['@b4run/cli'] = cli.version = version
    assert.equal(approvedLock(manifest, lock), true, version)
  }
  for (const changes of [{ resolved: 'https://registry.npmjs.org.invalid/package.tgz' },
    { link: true }, { integrity: 'bad' }, { name: 'other' }, { dependencies: { bad: 'file:../local' } }]) {
    const changed = structuredClone(lock)
    Object.assign(changed.packages['node_modules/@b4run/cli'], changes)
    assert.equal(approvedLock(manifest, changed), false)
  }
  manifest.scripts.postinstall = 'should not run'
  assert.equal(approvedLock(manifest, lock), false)
})

test('only approved descriptors and worker files enter a nonroot-readable image context', async t => {
  const root = await scratch(t)
  const project = fileURLToPath(new URL('../example/project/', import.meta.url))
  const previous = process.umask(0o077)
  try {
    const dir = await stageContext(project, root)
    const files = (await readdir(dir)).sort()
    assert.deepEqual(files, ['Dockerfile', 'LICENSE', 'package-lock.json', 'package.json', 'run.mjs'])
    assert.equal((await stat(root)).mode & 0o077, 0)
    for (const file of files) assert.equal((await stat(join(dir, file))).mode & 0o777, 0o644)
  } finally {
    process.umask(previous)
  }
})

test('recompute CLI fingerprints independently and reject forged outputs before unpacking', () => {
  assert.equal(tree(source), report.treeSha256)
  const output = decode(JSON.stringify({ report, content }), source)
  assert.deepEqual(output.report, report)
  assert.equal(output.files.size, report.files.length)
  for (const change of [
    r => { r.files[0].path = '../escape' },
    r => { r.files[0].path = '.b4/routes/../../escape/tools.json' },
    r => { r.files[0].path = '/outside' },
    r => { r.files[0].path = '.env' },
    r => { r.files[0].path = r.files[1].path },
    r => { r.files[0].executable = true },
    r => { r.treeSha256 = 'unknown' },
    r => { r.stageSha256 = 'unknown' },
    r => { r.auth = false },
    r => { r.files.pop() },
  ]) {
    const changed = structuredClone(report)
    change(changed)
    assert.throws(() => decode(JSON.stringify({ report: changed, content }), source))
  }
  assert.throws(() => decode(JSON.stringify({ report, content: content.toReversed() }), source))
  const altered = new Map(source).set('src/auth.ts', Buffer.from('changed'))
  assert.throws(() => decode(JSON.stringify({ report: { ...report, treeSha256: tree(altered) }, content }), altered))
})

test('reject unsafe source entries before starting the container', async t => {
  const path = await scratch(t)
  for (const key of ['package.json', 'package-lock.json', 'b4.config.ts']) {
    await writeFile(join(path, key), source.get(key))
  }
  assert.equal((await capture(path)).size, 3)
  const extra = join(path, 'AGENTS.md')
  for (const add of [
    () => link(join(path, 'package.json'), extra),
    () => symlink('package.json', extra),
    () => writeFile(extra, 'secret', { mode: 0o755 }),
    () => writeFile(extra, Buffer.alloc(2 * 1024 ** 2 + 1, 65)),
    () => writeFile(extra, 'api_key = "fixture-value"'),
  ]) {
    await add()
    await assert.rejects(capture(path))
    await rm(extra)
  }
  await writeFile(join(path, '.env'), 'never transferred')
  await assert.rejects(capture(path))
})

// The opt-in fixture is the trusted Release Team export, with project/ and
// package/ siblings. No keys or external services are involved.
const sample = process.env.B4_PREVIEW_BUILD_FIXTURE
test('isolated Release Team pack, edited prompt and dependency drift', { skip: !sample }, async t => {
  const root = await scratch(t)
  const copy = join(root, 'project')
  await cp(join(sample, 'project'), copy, { recursive: true })
  const pack = async label => {
    const output = join(root, label)
    await buildProject({ source: copy, output })
    return JSON.parse(await readFile(join(output, 'report.json')))
  }
  const baseline = await pack('baseline')
  const reference = JSON.parse(await readFile(join(sample, 'package/report.json')))
  assert.deepEqual(baseline.files, reference.files)
  assert.equal(baseline.stageSha256, reference.stageSha256)
  await appendFile(join(copy, 'b4.config.ts'), [
    "import { accessSync, constants, existsSync } from 'node:fs'",
    "import { networkInterfaces } from 'node:os'",
    "if (!process.getuid() || existsSync('/var/run/docker.sock') || process.env.B4_CONTAINER_CANARY) throw Error()",
    "if (Object.values(networkInterfaces()).flat().some(i => !i.internal)) throw Error()",
    "let writable = true",
    "try { accessSync('/input/b4.config.ts', constants.W_OK) } catch { writable = false }",
    "if (writable) throw Error()",
  ].join('\n'))
  const file = join(copy, 'src/app/release-notes/index.ts')
  const before = await readFile(file, 'utf8')
  await writeFile(file, before.replace('from the changes', 'as a bullet list'))
  const changed = await pack('changed')
  assert.equal(changed.treeSha256, tree(await capture(copy)))
  assert.notEqual(changed.stageSha256, baseline.stageSha256)
  assert.deepEqual(changed.graphs, baseline.graphs)
  await appendFile(join(copy, 'package-lock.json'), ' ')
  await assert.rejects(pack('lock-change'), /Could not produce a validated preview package/)
})
