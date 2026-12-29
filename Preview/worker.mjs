import { readFile } from 'node:fs/promises'
import { setTimeout as sleep } from 'node:timers/promises'
import { buildProject } from './build/index.mjs'
import { check, required, sha } from './common.mjs'
import { tick, validateGrant } from './control.mjs'
import { controlCredential } from './credentials.mjs'
import { withLedger } from './db.mjs'
import { langsmith } from './langsmith.mjs'
import { connectObjects } from './storage.mjs'

export async function run(mode, generation, env = process.env) {
  check(['work', 'reconcile', 'status', 'budget', 'remove'].includes(mode))
  const path = required(env.B4_PREVIEW_GRANT)
  const raw = await readFile(path)
  const grant = JSON.parse(raw)
  const ids = [grant.org, grant.owner, grant.project]
  const report = JSON.parse(await readFile(required(env.B4_PREVIEW_REPORT)))
  const approval = validateGrant(grant, report, env.B4_PREVIEW_BUILD_IMAGE)
  if (mode === 'status' || mode === 'budget') {
    return withLedger(env.B4_PREVIEW_DATABASE_URL, ids, (db) => tick(db, { grant }, mode))
  }
  const credential = await controlCredential(env)
  const stillApproved = async () =>
    sha(await readFile(path)) === sha(raw) && (await credential.current())
  const provider = langsmith({
    workspace: grant.workspace,
    apiKey: credential.apiKey(),
    seed: env.B4_PREVIEW_SEED,
    modelKey: mode === 'work' && grant.modelTree ? required(env.OPENAI_API_KEY) : undefined,
  })
  const store = mode === 'work' ? await connectObjects(env) : null
  return withLedger(env.B4_PREVIEW_DATABASE_URL, ids, (db) =>
    tick(
      db,
      {
        grant,
        provider,
        approval,
        stillApproved,
        store,
        build: buildProject,
      },
      mode,
      generation,
    ),
  )
}
if (import.meta.main) {
  try {
    const [, , command = 'watch', generation] = process.argv
    const watch = command === 'watch'
    let prior
    do {
      const status = await run(watch ? 'work' : command, generation)
      if (status !== prior) console.log(JSON.stringify(status))
      prior = status
      if (watch) await sleep(5000)
    } while (watch)
    if (['failed', 'unconfirmed', 'other-grant-pending', 'capacity-reached'].includes(prior))
      process.exitCode = 2
  } catch {
    console.error(
      'Preview unavailable. Check grant, bindings, storage, ledger and current provider receipt.',
    )
    process.exitCode = 1
  }
}
