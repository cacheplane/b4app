// Operator only. Never load dotenv into the environment or print a credential.
import { lstat, open, readdir, realpath, unlink } from 'node:fs/promises'
import { dirname, join, resolve, sep } from 'node:path'
import { parseEnv } from 'node:util'
import { check, uuid } from '../common.mjs'
import { controlCredential, privateText } from '../credentials.mjs'

const credentialName = /^(?:LANG(?:SMITH|CHAIN)_API_KEY|B4_PREVIEW_LANGSMITH_KEY_FILE)$/i
const refused = 'Trial credential check refused.'

async function selected(path) {
  const text = await privateText(path, 65536)
  check(!/\0|\r(?!\n|$)/.test(text))
  // parseEnv takes the last duplicate. Require an unambiguous, single-line
  // definition both in isolation and in the context of the complete file.
  const entries = text.split(/\r?\n/).filter((line) =>
    /^[ \t]*(?:export[ \t]+)?LANGSMITH_API_KEY[ \t]*=/.test(line),
  )
  check(entries.length === 1)
  const parsed = parseEnv(text)
  check(Object.keys(parsed).filter((name) => credentialName.test(name)).length === 1)
  const key = parsed.LANGSMITH_API_KEY
  check(key === parseEnv(entries[0]).LANGSMITH_API_KEY && /^lsv2_[!-~]{20,4080}$/.test(key))
  return controlCredential({ LANGSMITH_API_KEY: key })
}

async function destination(dir, source) {
  check((await realpath(dir)) === dir)
  for (const root of [resolve(import.meta.dirname, '../..'), dirname(source)])
    check(dir !== root && !dir.startsWith(root + sep))
  const stat = await lstat(dir)
  check(stat.isDirectory() && stat.uid === process.geteuid() && (stat.mode & 0o7777) === 0o700)
  check((await readdir(dir)).length === 0)
  return stat
}

async function stage(dir, source, before, key) {
  const now = await destination(dir, source)
  check(before.dev === now.dev && before.ino === now.ino)
  const path = join(dir, 'key')
  // Exclusive creation also refuses a dangling link at the destination.
  const file = await open(path, 'wx', 0o400)
  try {
    const created = await file.stat()
    try {
      await file.writeFile(key.apiKey())
      check(await privateText(path) === key.apiKey() && await key.current())
    } catch {
      const current = await lstat(path)
      if (current.dev === created.dev && current.ino === created.ino) await unlink(path)
      throw Error(refused)
    }
  } finally {
    await file.close()
  }
}

export async function trialKey(args, env, send) {
  try {
    const [mode, source, workspace, dir, confirmation] = args
    if (mode === 'check') check(args.length === 2)
    else {
      check(mode === 'stage' && args.length === 5 && confirmation === '--approved-initial-handoff')
      check(uuid.test(workspace) && /[1-9a-f]/.test(workspace))
    }
    check(!Object.keys(env).some((name) => credentialName.test(name)))
    for (const name of Object.keys(env)) {
      check(!/^NODE_(?:DEBUG|OPTIONS|EXTRA_CA_CERTS|TLS_REJECT_UNAUTHORIZED|USE_ENV_PROXY)/i.test(name))
      if (mode === 'stage')
        check(!/^(CI|GITHUB_ACTIONS|(?:HTTPS?|ALL)_PROXY|SSL_CERT_(?:FILE|DIR))$/i.test(name))
    }
    const credential = await selected(source)
    if (mode === 'check') return 'Local input checked. Workspace and inventory unverified.'
    const before = await destination(dir, source)
    const key = {
      apiKey: credential.apiKey,
      current: async () => (await selected(source)).apiKey() === credential.apiKey(),
    }
    // Keep provider code outside the local check and the handoff read-only.
    const { inventory } = await import('./provider-inventory.mjs')
    const catalog = inventory(workspace, key, (url, options) => {
      check(options.method === 'GET' && options.redirect === 'error')
      return send(url, options)
    })
    await catalog.identify()
    await catalog.empty()
    check(await key.current())
    await stage(dir, source, before, key)
    return 'Initial handoff staged. Remove the temporary key after transfer.'
  } catch {
    // Filesystem and provider errors can contain paths, credentials or tenant data.
    throw Error(refused)
  }
}

if (import.meta.main) {
  try {
    const args = process.argv.slice(2)
    console.log(await trialKey(args, process.env, args[0] === 'stage' ? fetch : undefined))
  } catch {
    console.error(refused)
    process.exitCode = 1
  }
}
