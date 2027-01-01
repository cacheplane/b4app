import { constants } from 'node:fs'
import { lstat, open, realpath } from 'node:fs/promises'
import { check, required } from './common.mjs'

// The operator mounts a private file outside the watched source. Open without
// following a link or blocking on a FIFO, and validate the actual descriptor.
export async function privateText(path, maxBytes = 4097) {
  check((await realpath(path)) === path)
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    const stat = await file.stat({ bigint: true })
    const mode = stat.mode & 0o7777n
    check(
      stat.isFile() &&
        stat.nlink === 1n &&
        stat.uid === BigInt(process.geteuid()) &&
        (mode === 0o400n || mode === 0o600n) &&
        stat.size >= 20n &&
        stat.size <= BigInt(maxBytes),
    )
    const data = Buffer.alloc(Number(stat.size) + 1)
    const { bytesRead } = await file.read(data)
    // Reject a concurrent rewrite or atomic replacement during the read.
    const after = await lstat(path, { bigint: true })
    check(
      bytesRead === Number(stat.size) &&
        stat.dev === after.dev &&
        stat.ino === after.ino &&
        stat.ctimeNs === after.ctimeNs &&
        stat.mtimeNs === after.mtimeNs &&
        stat.size === after.size &&
        (await realpath(path)) === path,
    )
    return data.toString('latin1', 0, bytesRead).replace(/\n$/, '')
  } finally {
    await file.close()
  }
}

async function readKey({ LANGSMITH_API_KEY: direct, B4_PREVIEW_LANGSMITH_KEY_FILE: path }) {
  try {
    check((direct === undefined) !== (path === undefined))
    const key = path === undefined ? required(direct) : await privateText(required(path))
    check(/^[!-~]{20,4096}$/.test(key))
    return key
  } catch {
    // Never propagate filesystem errors containing an operator's path.
    return null
  }
}

// Pin one key for this pass. Never switch identities within a provider operation.
export async function controlCredential(env) {
  const key = required(await readKey(env))
  return {
    apiKey: () => key,
    current: async () => (await readKey(env)) === key,
  }
}
