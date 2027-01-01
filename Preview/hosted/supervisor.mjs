// A process supervises one reviewed grant. No project scan or provider default.
import { setTimeout as sleep } from 'node:timers/promises'
import { isDeepStrictEqual } from 'node:util'
import { readRegular } from '../build/io.mjs'
import { check, hex, required, uuid } from '../common.mjs'
import { tick, validateGrant } from '../control.mjs'
import { controlCredential, privateText } from '../credentials.mjs'
import { withLedger } from '../db.mjs'
import { attempts, validateRollback } from '../rollback.mjs'
import { budget } from '../spend.mjs'
import { workerServices } from '../worker.mjs'
import { ACCOUNT, instanceCredentials } from './instance.mjs'
import { inventory } from './provider-inventory.mjs'
import { checkBinding, checkOffer, projectTerms } from './project-policy.mjs'

const readOnly = (command) => command === 'status' || command === 'receipts'
const local = 'fixture-only'
const live = 'private-b4run-us'

export function gate(env, grant, { send, build, credentials, command = 'step' } = {}) {
  check(readOnly(command) || ['step', 'drain'].includes(command) ||
    (command === 'rollback' && grant.offer === projectTerms))
  if (env.B4_PREVIEW_WINDOW !== undefined || (env.B4_PREVIEW_SUPERVISOR === live && grant.offer === projectTerms))
    check(grant.offer === projectTerms && grant.id === env.B4_PREVIEW_WINDOW)
  check(grant.modelTree === undefined && env.OPENAI_API_KEY === undefined)
  // A dedicated workspace supports the inventory verifier's nine trace companions.
  check(grant.maxSubmissions <= 3 || command !== 'step')
  const url = required(env.B4_PREVIEW_DATABASE_URL)
  if (env.B4_PREVIEW_SUPERVISOR === local) {
    check(/^postgres:\/\/(b4p_[a-f0-9]{32})_worker@127\.0\.0\.1:\d{5}\/\1$/.test(url))
    check(/^http:\/\/127\.0\.0\.1:\d+$/.test(required(env.B4_PREVIEW_LOCAL_S3)))
    check(credentials === undefined && env.B4_HOSTED_WORKSPACE === undefined)
    check(readOnly(command) || (typeof send === 'function' && send !== fetch))
    return { send, build }
  }
  check(env.B4_PREVIEW_SUPERVISOR === live && env.B4_HOSTED_WORKSPACE === grant.workspace)
  check(send === undefined && credentials === undefined && build === undefined)
  check(env.AWS_REGION === 'us-east-2' && (env.AWS_DEFAULT_REGION ?? 'us-east-2') === 'us-east-2')
  check(env.B4_HOSTED_ACCOUNT_ID === ACCOUNT && (env.AWS_EC2_METADATA_V1_DISABLED ?? 'true') === 'true')
  for (const name of Object.keys(env)) {
    if (['AWS_REGION', 'AWS_DEFAULT_REGION', 'AWS_EC2_METADATA_V1_DISABLED'].includes(name)) continue
    check(!/^(AWS_|PG|LANGSMITH_|OPENAI_|B4HUB_|DATABASE_URL|CI$|GITHUB_ACTIONS$)/i.test(name))
    check(!/^(B4_PREVIEW_LOCAL_S3|B4_PROJECT_TEST_|B4_HOSTED_PROVIDER)/i.test(name))
    check(!/^NODE_(OPTIONS|DEBUG|USE_ENV_PROXY|TLS_REJECT_UNAUTHORIZED)/i.test(name))
    check(!/^(HTTPS?|ALL)_PROXY$/i.test(name))
  }
  if (grant.offer !== undefined) {
    check(/^postgres:\/\/b4preview_worker:[^@\/?#\s]+@b4hub-test\.[a-z0-9]+\.us-east-2\.rds\.amazonaws\.com:5432\/b4hub\?sslmode=verify-full$/.test(url))
  } else {
    check(/^postgres:\/\/b4preview_worker:[^@\/?#\s]+@[a-z0-9.-]+\.us-east-2\.rds\.amazonaws\.com:5432\/b4preview\?sslmode=verify-full$/.test(url))
  }
  const bucket = /^(b4-preview-[a-f0-9]{12})-data$/.exec(required(env.B4_PREVIEW_BUCKET))
  check(bucket)
  if (!readOnly(command)) required(env.B4_PREVIEW_LANGSMITH_KEY_FILE)
  const role = bucket[1] + '-worker'
  return { send: fetch, credentials: () => instanceCredentials({ account: ACCOUNT, role }) }
}

async function bind(env, options) {
  const path = required(env.B4_PREVIEW_GRANT)
  const { paused, ...scope } = JSON.parse(await privateText(path, 65536))
  const report = JSON.parse(await readRegular(required(env.B4_PREVIEW_REPORT)))
  const approval = validateGrant({ ...scope, paused }, report, env.B4_PREVIEW_BUILD_IMAGE)
  const optionsForWorker = gate(env, scope, options)
  if (scope.offer !== undefined) checkOffer(scope, report)
  let request
  if (options.command === 'rollback') {
    request = JSON.parse(await privateText(required(env.B4_PREVIEW_ROLLBACK)))
    validateRollback(request)
  }
  return { path, scope, approval, optionsForWorker, request }
}

// Confirm only exact sibling receipts from this owner's reviewed offers.
// Keep these out of the project ledger passed to tick, including on drain.
async function siblings(db, scope) {
  if (scope.offer !== projectTerms) return []
  const rows = await db.siblings(scope)
  return rows.flatMap((row) => targets(attempts([row]), row.grant_id, scope.workspace))
}

function targets(jobs, grant, workspace) {
  return jobs.filter(({ receipt: r }) => r.grant === grant && r.workspace === workspace &&
      uuid.test(r.id) && /^b4-preview-[a-f0-9]{24}$/.test(r.name) && r.reservation)
    .map(({ receipt, state }) => ({
      id: receipt.id, name: receipt.name, revision: receipt.revision,
      reservation: receipt.reservation, removed: state === 'removed',
    }))
}

async function ledger(db, grant) {
  const jobs = attempts(await db.list())
  const scoped = jobs.filter(({ receipt }) =>
    receipt.grant === grant.id && receipt.workspace === grant.workspace,
  )
  return { scoped, usage: budget(grant, jobs, scoped) }
}

function summary(state, { usage }, companions) {
  const { expired, submissions, submissionsRemaining, outstandingServers, unconfirmed, spend } = usage
  return {
    state, expired, submissions, submissionsRemaining, outstandingServers, unconfirmed,
    reservedCents: spend.reservedCents, remainingCents: spend.remainingCents,
    nextCents: spend.nextCents, overdue: spend.overdue,
    ...(companions === undefined ? {} : { companions }),
  }
}

// Only the explicit private export includes identifiers. Never serialize a
// raw receipt, source archive, seed, signed URL or provider response.
function audit(grant, scoped) {
  return {
    grant: grant.id, project: grant.project, workspace: grant.workspace,
    receipts: scoped.map(({ generation, state, requestId, sourceGeneration, receipt: r }) => ({
      generation, state, requestId, sourceGeneration, name: r.name, server: r.id, revision: r.revision,
      intent: r.intent, stage: r.stage, tree: r.tree, assistants: r.assistants?.length,
      reservedAt: r.reservation?.reservedAt, retireAt: r.reservation?.retireAt,
      reservedCents: r.reservation?.cents,
    })),
  }
}

function inactive({ usage, scoped }, head) {
  if (usage.unconfirmed || usage.spend.overdue || usage.outstandingServers >= 2) return false
  if (scoped.some((j) => j.receipt.id && ['failed', 'superseded'].includes(j.state))) return false
  return !['queued', 'building'].includes(head)
}

export async function verifyReplacement(env, options = {}) {
  const { scope, optionsForWorker } = await bind(env, { ...options, command: 'status' })
  check(scope.offer !== undefined)
  const key = await controlCredential(env)
  await inventory(scope.workspace, key, optionsForWorker.send).identify()
  check(await key.current())
}

async function failQueue(db) {
  const job = (await db.list()).find((j) => j.state === 'queued')
  if (job) await db.save(job, 'failed', job.receipt)
}

// The project lock excludes a live builder. A crash before create intent
// leaves just these three fields. Keep the current authorized build retryable
// and never turn a provider mutation or rollback into a local build failure.
async function settleBuilds(db, scoped, terminal) {
  for (const job of scoped) {
    if (job.state !== 'building' || job.parent || !hex.test(job.receipt.tree) ||
        Object.keys(job.receipt).some((key) => !['grant', 'workspace', 'tree'].includes(key))) continue
    if (await db.superseded(job.generation)) await db.save(job, 'superseded', job.receipt)
    else if (terminal) await db.save(job, 'failed', job.receipt)
  }
}

async function pass(env, { path, scope, approval, optionsForWorker, request }, command = 'step') {
  const raw = await privateText(path, 65536)
  const { paused, ...current } = JSON.parse(raw)
  // A watch may only toggle the pause bit. A new identity, budget, expiry,
  // workspace or source policy requires a separately reviewed restart.
  check(isDeepStrictEqual(current, scope) && (paused === undefined || typeof paused === 'boolean'))
  const grant = { ...scope, paused }
  if (scope.offer) {
    const binding = await withLedger(env.B4_PREVIEW_DATABASE_URL,
      [scope.org, scope.owner, scope.id], async (db) => {
        const row = await db.binding(scope.offer === projectTerms)
        checkBinding(scope, row)
        if (command === 'drain' && row.closed && row.project_id === null)
          row.siblings = await siblings(db, scope)
        return row
      })
    if (binding === 'busy') return { state: 'busy' }
    if (binding.project_id === null) {
      const empty = { scoped: [], usage: budget(grant, [], []) }
      if (command === 'receipts') return audit(grant, [])
      if (command === 'drain') {
        // Close before the inventory check so a concurrent Mac cannot bind the grant.
        if (!binding.closed) return summary('close-required', empty)
        try {
          const key = await controlCredential(env)
          const catalog = inventory(scope.workspace, key, optionsForWorker.send)
          return summary('drained', empty, await catalog.cleanup([], binding.siblings))
        } catch {
          return summary('inventory-unconfirmed', empty)
        }
      }
      return summary(empty.usage.expired ? 'expired' :
        paused || binding.closed ? 'paused' : 'awaiting-consent', empty)
    }
    if (command === 'drain' && !binding.closed) return { state: 'close-required' }
    check(uuid.test(binding.project_id))
    grant.project = binding.project_id
  }
  const ids = [grant.org, grant.owner, grant.project]
  const result = await withLedger(env.B4_PREVIEW_DATABASE_URL, ids, async (db) => {
    const before = await ledger(db, grant)
    if (command === 'receipts') return audit(grant, before.scoped)
    const { usage } = before
    const head = await db.authority()
    let stop
    if (usage.expired) stop = 'expired'
    else if (paused || !head?.preview) stop = 'paused'
    else if (!head.authorized) stop = 'unauthorized'
    const idle = head?.preview_state ?? 'idle'
    if (command === 'status') return summary(stop ?? idle, before)
    if (request && stop) return summary(stop, before)
    const explicit = command === 'drain'
    const removing = explicit || !!stop
    const terminal = explicit || usage.expired || !head?.authorized ||
      (!usage.submissionsRemaining && !usage.unconfirmed)
    if (scope.offer && idle === 'queued' && terminal) await failQueue(db)
    if (!request) await settleBuilds(db, before.scoped, terminal)
    // No provider activity while idle. The next claim rechecks authorization
    // in SQL even when a new head arrives between these observations.
    if (!explicit && stop && !usage.outstandingServers && !usage.unconfirmed)
      return summary(stop, before)
    if (!request && !removing && inactive(before, idle)) return summary(idle, before)
    if (!request && !removing && !usage.outstandingServers && !usage.unconfirmed) {
      if (usage.spend.remainingCents === null) return summary('spend-unavailable', before)
      if (!usage.submissionsRemaining || usage.spend.remainingCents < usage.spend.nextCents)
        return summary('budget-reached', before)
    }

    let key, catalog
    const stillApproved = async () => raw === await privateText(path, 65536) && await key.current() &&
      (!request || isDeepStrictEqual(request, JSON.parse(await privateText(env.B4_PREVIEW_ROLLBACK))))
    try {
      key = await controlCredential(env)
      catalog = inventory(grant.workspace, { apiKey: key.apiKey, current: stillApproved }, optionsForWorker.send)
      await catalog.identify()
      if (!removing && !usage.submissions) await catalog.empty(await siblings(db, scope))
      else if (!removing && scope.offer === projectTerms && !usage.unconfirmed &&
        usage.submissionsRemaining && (request || ['queued', 'building'].includes(idle))) {
        await catalog.empty([
          ...targets(before.scoped, scope.id, scope.workspace), ...await siblings(db, scope),
        ])
      }
    } catch {
      return summary('preflight-unavailable', before)
    }
    check(await stillApproved())
    const services = workerServices(env, grant, approval, key, stillApproved, {
      ...optionsForWorker, supervised: !explicit, creating: !removing,
    })
    const state = await tick(db, services, request ? 'rollback' : removing ? 'drain' : 'work', request)
    const after = await ledger(db, grant)
    if (!removing) return summary(state, after)
    if (state !== 'drained' || after.usage.outstandingServers || after.usage.unconfirmed)
      return summary('unconfirmed', after)
    // Final trace cleanup is a separate operator action. Never automatically
    // replay a trace DELETE after a lost acknowledgement or assume a trial empty.
    if (!explicit) return summary(stop, after)
    const removed = after.scoped.filter((j) => j.state === 'removed').map((j) => j.receipt)
    try {
      check(await stillApproved())
      return summary(state, after, await catalog.cleanup(removed, await siblings(db, scope)))
    } catch {
      return summary('inventory-unconfirmed', after)
    }
  }, scope.offer ? scope.id : undefined)
  return result === 'busy' ? { state: 'busy' } : result
}

export async function step(env, options = {}) {
  return pass(env, await bind(env, options), options.command)
}

export async function supervise(env, options = {}) {
  env = { ...env }
  const { signal, report = () => {}, delay = sleep } = options
  check(options.command === undefined)
  const bound = await bind(env, options)
  const deadline = Date.parse(bound.scope.expiresAt)
  let previous, last, backoff = 5000
  while (!signal?.aborted) {
    try {
      last = await pass(env, bound)
    } catch {
      last = { state: 'unavailable' }
    }
    const next = JSON.stringify(last)
    if (next !== previous) report(last)
    previous = next
    if (last.state === 'expired' || Date.now() >= deadline + 120000 || signal?.aborted) break
    const retry = ['unavailable', 'preflight-unavailable', 'dependencies-unavailable'].includes(last.state)
    const wait = deadline > Date.now() ? Math.min(backoff, deadline - Date.now()) : backoff
    try {
      await delay(Math.max(1, wait), undefined, { signal })
    } catch (error) {
      if (!signal?.aborted) throw error
    }
    backoff = retry ? Math.min(30000, backoff * 2) : 5000
  }
  return last
}

if (import.meta.main) {
  try {
    const [, , command] = process.argv
    check(process.argv.length === 3 && process.env.B4_PREVIEW_SUPERVISOR === live)
    const report = (value) => console.log(JSON.stringify(value))
    const stop = new AbortController()
    process.once('SIGTERM', () => stop.abort())
    process.once('SIGINT', () => stop.abort())
    const result = command === 'verify-key'
      ? await verifyReplacement(process.env).then(() => ({ state: 'verified' }))
      : command === 'watch'
      ? await supervise(process.env, { report, signal: stop.signal })
      : await step(process.env, { command })
    if (command === 'receipts' && result.state === 'busy') process.exitCode = 2
    else if (command !== 'watch') report(result)
    if (command === 'rollback' && result.state !== 'ready') process.exitCode = 2
    if (
      !readOnly(command) && !stop.signal.aborted &&
      !['ready', 'idle', 'paused', 'expired', 'drained', 'verified'].includes(result.state)
    ) process.exitCode = 2
  } catch {
    console.error('Supervisor unavailable. Keep the grant, seed and ledger for recovery.')
    process.exitCode = 1
  }
}
