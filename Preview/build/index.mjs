import { execFile } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { chmod, mkdir, mkdtemp, realpath, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, isAbsolute, join, resolve } from 'node:path'
import { promisify } from 'node:util'
import { capture, decode } from './envelope.mjs'
import { dockerEnv, imageId } from './io.mjs'

const execute = promisify(execFile)

async function writeTree(dir, files, shared) {
  const visited = new Set([dir])
  for (const [path, bytes] of files) {
    const file = join(dir, path)
    await mkdir(dirname(file), { recursive: true, mode: shared ? 0o755 : 0o700 })
    await writeFile(file, bytes, { flag: 'wx', mode: shared ? 0o444 : 0o600 })
    // Even a worker with a restrictive umask must be readable by the
    // unprivileged container user. The parent directory stays private.
    if (shared) {
      await chmod(file, 0o444)
      for (let parent = dirname(file); !visited.has(parent); parent = dirname(parent)) {
        visited.add(parent)
        await chmod(parent, 0o755)
      }
    }
  }
}

export function containerArgs(input, image, name) {
  if (!imageId.test(image) || /[,"\r\n]/.test(input)) throw new Error('Invalid build configuration')
  return [
    'run', '--name', name, '--pull=never', '--rm', '--init',
    '--network=none', '--read-only', '--cap-drop=ALL', '--security-opt=no-new-privileges',
    '--user=1000:1000', '--log-driver=none', '--pids-limit=128', '--cpus=1',
    '--memory=1g', '--memory-swap=1g', '--ulimit=nofile=1024:1024', '--ulimit=core=0:0',
    '--tmpfs', '/tmp:rw,noexec,nosuid,nodev,mode=1777,size=256m',
    '--mount', 'type=bind,source=' + input + ',target=/input,readonly,bind-recursive=disabled',
    image,
  ]
}

// source and output are separate paths owned by the trusted caller, never a
// user-supplied bind mount or an existing project. No local fallback.
export async function buildProject({ source, output, image = process.env.B4_PREVIEW_BUILD_IMAGE }) {
  if (!imageId.test(image) || !isAbsolute(source) || !isAbsolute(output) ||
      resolve(output).startsWith(resolve(source) + '/') || resolve(output) === resolve(source)) {
    throw new Error('Invalid preview builder settings')
  }
  const scratch = await mkdtemp(join(await realpath(tmpdir()), 'b4-preview-'))
  const name = 'b4-preview-' + randomUUID()
  let created = false
  try {
    const files = await capture(source)
    const input = join(scratch, 'input')
    await mkdir(input)
    await chmod(input, 0o755)
    await writeTree(input, files, true)
    // Resolved inside the container against its immutable offline install.
    await symlink('/deps/node_modules', join(input, 'node_modules'))
    const env = dockerEnv(scratch)
    const args = containerArgs(input, image, name)
    let result
    try {
      result = await execute('docker', args, {
        env, timeout: 120_000, killSignal: 'SIGKILL', maxBuffer: 24 * 1024 ** 2, encoding: 'buffer',
      })
    } catch {
      // Killing a timed-out Docker client need not stop the remote process.
      // Only our random name is eligible. Never print untrusted diagnostics.
      await execute('docker', ['rm', '--force', name], { env, timeout: 10_000 }).catch(() => {})
      throw new Error('Container failed')
    }
    const { files: stage, report } = decode(result.stdout, files)
    await mkdir(output, { mode: 0o700 })
    created = true
    await writeTree(join(output, 'stage'), stage, false)
    await writeFile(join(output, 'report.json'), JSON.stringify(report) + '\n', {
      flag: 'wx', mode: 0o600,
    })
  } catch {
    if (created) await rm(output, { force: true, recursive: true })
    throw new Error('Could not produce a validated preview package')
  } finally {
    await rm(scratch, { recursive: true, force: true })
  }
}
