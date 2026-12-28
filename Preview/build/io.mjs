import { constants } from 'node:fs'
import { open } from 'node:fs/promises'

export const imageId = /^sha256:[a-f0-9]{64}$/
export const fileLimit = 2 * 1024 ** 2
export const stageLimit = 16 * 1024 ** 2

export async function readRegular(path) {
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    const stat = await file.stat()
    if (!stat.isFile() || stat.nlink !== 1 || (stat.mode & 0o111) || stat.size > fileLimit) {
      throw new Error('Unsupported input')
    }
    const data = Buffer.alloc(stat.size + 1)
    let count = 0
    while (count < data.length) {
      const { bytesRead } = await file.read(data, count, data.length - count, count)
      if (bytesRead === 0) break
      count += bytesRead
    }
    if (count !== stat.size) throw new Error('Unstable file')
    const bytes = data.subarray(0, count)
    if (bytes.includes(0) || /-----BEGIN [A-Z ]*PRIVATE KEY-----|_authToken\b|:\/\/[^\s/@]+@|\b(?:sk-|lsv2_|gh[pousr]_|github_pat_|npm_|AKIA)[A-Za-z0-9_-]{16,}|(?:api[_-]?key|access[_-]?token|password|client[_-]?secret)["']?\s*[:=]\s*["'][^"']+["']/i.test(bytes.toString())) {
      throw new Error('Unsafe input')
    }
    return bytes
  } finally {
    await file.close()
  }
}

// No ambient DOCKER_HOST, client plugins, proxy config, tokens or account home.
export function dockerEnv(scratch) {
  const socket = process.env.B4_PREVIEW_DOCKER_SOCKET ?? '/var/run/docker.sock'
  if (!socket.startsWith('/') || /[?#\s]/.test(socket)) throw new Error('Expected a local Docker socket')
  return {
    DOCKER_HOST: 'unix://' + socket, PATH: '/usr/local/bin:/usr/bin:/bin',
    HOME: scratch, DOCKER_CONFIG: scratch + '/.docker',
  }
}
