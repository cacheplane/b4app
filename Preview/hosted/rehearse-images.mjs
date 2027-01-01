// Local images only. Never connect to a Hub, registry, cloud API or provider.
// Use the shared-web.id and images files from separate package.sh invocations.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { randomUUID } from 'node:crypto'
import { fileURLToPath } from 'node:url'
import { buildProject } from '../build/index.mjs'
import { capture, tree } from '../build/envelope.mjs'
import { dockerEnv, imageId, readRegular } from '../build/io.mjs'
import { approve, isSource, seal } from '../seal.mjs'
import { projectPolicy } from './project-policy.mjs'

const nested = 'src/app/ops/triage_today/index.ts'
const trial = 'src/app/ops/review_queue/index.ts'

export async function syntheticProject(dir) {
  const files = await capture(fileURLToPath(new URL('../example/project/', import.meta.url)))
  assert.ok(files.has(nested) && !files.has(trial))
  files.set(trial, files.get(nested))
  files.delete(nested)
  await mkdir(dir, { mode: 0o700 })
  for (const [name, content] of files) {
    const path = join(dir, name)
    await mkdir(dirname(path), { recursive: true, mode: 0o700 })
    await writeFile(path, content, { flag: 'wx', mode: 0o600 })
  }
  return tree(files)
}

export function ids(web, worker) {
  const images = [web.trim(), ...worker.trim().split(' ')]
  assert.ok(images.length === 3 && new Set(images).size === 3 && images.every(id => imageId.test(id)))
  return images
}

function probe(image, scratch, script) {
  const name = 'b4-rehearsal-' + randomUUID()
  const env = dockerEnv(scratch)
  try {
    execFileSync('docker', ['run', '--pull=never', '--rm', '--name', name, '--network=none',
      '--read-only', '--cap-drop=ALL', '--security-opt=no-new-privileges', '--log-driver=none',
      '--tmpfs', '/tmp:rw,noexec,nosuid,nodev,mode=1777,size=32m', '--entrypoint', 'bash',
      image, '-euc', script], { env, timeout: 30000, stdio: 'ignore' })
  } catch {
    try {
      execFileSync('docker', ['rm', '--force', name], { env, timeout: 10000, stdio: 'ignore' })
    } catch { /* The --rm container may already have exited. */ }
    throw Error('Image refused its offline startup checks')
  }
}

async function rehearsal(webPath, workerPath) {
  const [web, worker, image] = ids((await readRegular(webPath)).toString(), (await readRegular(workerPath)).toString())
  const scratch = await mkdtemp(join(await realpath(tmpdir()), 'b4-images-'))
  let step = 'web'
  try {
    probe(web, scratch, `
      test "$(id -u)" = 10001
      test -s /etc/ssl/certs/rds-global-bundle.pem
      test -x /usr/local/bin/b4-project-hub
      test -x /usr/bin/sleep
      if bash hosted/shared-web.sh; then exit 1; fi
      source hosted/shared-web.sh
      isolate
      # Run config discovery as the actual task UID. Importing storage
      # alone skips the SDK's home lookup. No credentials or requests.
      node --input-type=module <<'JS'
        import assert from 'node:assert/strict'
        import { stat } from 'node:fs/promises'
        import { S3Client } from '@aws-sdk/client-s3'
        import './storage.mjs'
        const home = await stat(process.env.HOME)
        assert.ok(home.isDirectory())
        assert.equal(home.uid, process.getuid())
        assert.equal(home.mode & 0o777, 0o700)
        const s3 = new S3Client({ region: 'us-east-2', ignoreConfiguredEndpointUrls: true })
        assert.equal(await s3.config.useFipsEndpoint(), false)
        s3.destroy()
JS
      proxy &
      proxy_pid=$!
      trap 'kill "$proxy_pid" || true' EXIT
      test "$(curl --silent --fail --retry 6 --retry-connrefused --retry-delay 1 http://127.0.0.1:8080/hosted-beta)" = b4-isolated-preview-v1
      test "$(curl --silent -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/readyz)" = 404
    `)
    step = 'worker'
    probe(worker, scratch, `
      test ! -e /var/run/docker.sock
      node -e "import('./hosted/supervisor.mjs')"
      if node hosted/supervisor.mjs status; then exit 1; fi
    `)
    step = 'initial pack'
    const source = join(scratch, 'source')
    const baseline = await syntheticProject(source)
    async function pack(name) {
      const output = join(scratch, name)
      await buildProject({ source, output, image })
      const report = JSON.parse(await readFile(join(output, 'report.json')))
      const revision = { files: report.files.filter(isSource), tree_sha256: tree(await capture(source)) }
      return { output, report, revision }
    }
    const first = await pack('first')
    const policy = projectPolicy(first.report)
    assert.equal(policy.tree, baseline)
    assert.equal(policy.editable.length, 3)
    assert.ok(policy.editable.includes(trial))
    const approval = approve(first.report, policy.editable)
    const before = await seal(first.output, approval, first.revision)
    step = 'edited pack'
    const entry = join(source, trial)
    const original = await readFile(entry, 'utf8')
    await writeFile(entry, original.replace('Group the supplied release issues', 'Review the synthetic issues'))
    const second = await pack('second')
    const after = await seal(second.output, approval, second.revision)
    assert.notEqual(baseline, second.revision.tree_sha256)
    assert.notEqual(before.stage, after.stage)
    assert.deepEqual(before.graphs, after.graphs)
    assert.equal(before.recipe, after.recipe)
    assert.equal(before.graphs.length, 3)
    return { network: 'none', graphs: before.graphs.length, builds: 2, sourceChanged: true, stageChanged: true }
  } catch {
    // No arbitrary output from containers, paths or project code.
    throw Error('Local rehearsal failed during ' + step)
  } finally {
    await rm(scratch, { force: true, recursive: true })
  }
}

if (import.meta.main) {
  try {
    assert.equal(process.argv.length, 4)
    console.log(JSON.stringify(await rehearsal(...process.argv.slice(2))))
  } catch (error) {
    console.error(error.message.startsWith('Local rehearsal failed during ') ? error.message : 'Check the two local image ID files.')
    process.exitCode = 1
  }
}
