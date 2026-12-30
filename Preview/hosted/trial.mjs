// The operator supplies a private dotenv file and the previously verified
// b4run workspace UUID file. Forward only the deployment key over SSH stdin.
import { spawnSync } from 'node:child_process'
import { constants, openSync, fstatSync, readFileSync, realpathSync, closeSync } from 'node:fs'
import { parseEnv } from 'node:util'
import { fileURLToPath } from 'node:url'
import { check, uuid } from '../common.mjs'

function read(path) {
  check(realpathSync(path) === path)
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    const stat = fstatSync(fd)
    check(stat.isFile() && stat.uid === process.getuid() && stat.nlink === 1)
    check((stat.mode & 0o077) === 0 && stat.size > 0 && stat.size <= 65536)
    return readFileSync(fd, 'utf8')
  } finally {
    closeSync(fd)
  }
}

try {
  const [, , dir, mode, workspaceFile, controlFile] = process.argv
  check(process.argv.length === 6 && ['provider', 'cleanup'].includes(mode))
  const workspace = read(workspaceFile).trim()
  const { LANGSMITH_API_KEY: key } = parseEnv(read(controlFile))
  check(uuid.test(workspace) && /^lsv2_[!-~]{20,4080}$/.test(key))
  const script = fileURLToPath(new URL('pilot.py', import.meta.url))
  const result = spawnSync('python3', ['-B', script, dir, mode], {
    input: workspace + '\n' + key + '\n',
    stdio: ['pipe', 'inherit', 'inherit'],
    env: { PATH: process.env.PATH, HOME: process.env.HOME },
  })
  check(result.status === 0)
} catch {
  console.error('Trial incomplete. Check private inputs, original receipts and workspace inventory.')
  process.exitCode = 1
}
