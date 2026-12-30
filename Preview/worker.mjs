import { readFile } from 'node:fs/promises'
import { setTimeout as sleep } from 'node:timers/promises'
import { buildProject } from './build/index.mjs'
import { check, required, sha } from './common.mjs'
import { tick, validateGrant } from './control.mjs'
import { controlCredential } from './credentials.mjs'
import { withLedger } from './db.mjs'
import { langsmith } from './langsmith.mjs'
import { validateRollback } from './rollback.mjs'
import { connectObjects } from './storage.mjs'

export async function run(mode, argument, env = process.env, { send = fetch, credentials } = {}) {
  check(['work', 'rollback', 'reconcile', 'status', 'budget', 'remove'].includes(mode))
  if (mode === 'rollback') validateRollback(argument)
  const creating = mode === 'work' || mode === 'rollback'
  const path = required(env.B4_PREVIEW_GRANT)
  const raw = await readFile(path)
  const grant = JSON.parse(raw)
  check(grant.offer === undefined) // only the supervisor resolves an offer and enforces consent
  const ids = [grant.org, grant.owner, grant.project]
  const report = JSON.parse(await readFile(required(env.B4_PREVIEW_REPORT)))
  const approval = validateGrant(grant, report, env.B4_PREVIEW_BUILD_IMAGE, {
    allowLegacy: !creating,
  })
  if (mode === 'status' || mode === 'budget') {
    return withLedger(env.B4_PREVIEW_DATABASE_URL, ids, (db) => tick(db, { grant }, mode))
  }
  const credential = await controlCredential(env)
  const stillApproved = async () =>
    sha(await readFile(path)) === sha(raw) && (await credential.current())
  const services = workerServices(env, grant, approval, credential, stillApproved, {
    send, credentials, creating,
  })
  return withLedger(env.B4_PREVIEW_DATABASE_URL, ids, (db) => tick(db, services, mode, argument))
}

// Both drivers use the same publisher, storage preflight and isolated builder.
// A supervised pass returns pending observations to the scheduler between polls.
export function workerServices(env, grant, approval, credential, stillApproved, {
  send, credentials, creating, supervised = false, build = buildProject,
}) {
  const config = {
    workspace: grant.workspace,
    send,
    apiKey: credential.apiKey(),
    seed: env.B4_PREVIEW_SEED,
    poll: !supervised,
  }
  const provider = langsmith(config)
  return {
    grant, approval, provider, stillApproved, build, supervised,
    // Replay, capacity checks and retirement need neither model nor storage access.
    async prepare() {
      check(creating)
      const publisher = grant.modelTree
        ? langsmith({ ...config, modelKey: required(env.OPENAI_API_KEY) })
        : provider
      return { publisher, store: await connectObjects(env, credentials) }
    },
  }
}
if (import.meta.main) {
  try {
    const [, , command = 'watch', ...args] = process.argv
    check(args.length === (command === 'rollback' ? 4 : command === 'remove' ? 1 : 0))
    const [head, sourceGeneration, tree, requestId] = args
    const argument = command === 'rollback' ? { head, sourceGeneration, tree, requestId } : args[0]
    const watch = command === 'watch'
    let prior
    do {
      const status = await run(watch ? 'work' : command, argument)
      if (status !== prior) console.log(JSON.stringify(status))
      prior = status
      if (watch) await sleep(5000)
    } while (watch)
    if (
      [
        'failed',
        'unconfirmed',
        'other-grant-pending',
        'capacity-reached',
        'budget-reached',
        'spend-unavailable',
        'dependencies-unavailable',
      ].includes(prior) ||
      (command === 'rollback' && prior !== 'ready')
    )
      process.exitCode = 2
  } catch {
    console.error(
      'Preview unavailable. Check grant, bindings, storage, ledger and current provider receipt.',
    )
    process.exitCode = 1
  }
}
