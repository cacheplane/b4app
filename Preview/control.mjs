import { randomBytes } from 'node:crypto'
import { mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { approvedLock } from './build/image.mjs'
import { readRegular } from './build/io.mjs'
import { check, hex, uuid } from './common.mjs'
import { CheckFailed } from './langsmith.mjs'
import { attempts, rollback, save as saveAttempt, verified } from './rollback.mjs'
import { approve, restore, seal } from './seal.mjs'
import { budget, due, price, reserve } from './spend.mjs'

export function validateGrant(grant, report, image, { allowLegacy = false } = {}) {
  check(grant.paused === undefined || typeof grant.paused === 'boolean')
  if (!allowLegacy || grant.spend !== undefined) price(grant.spend)
  const { org, owner, project, workspace, id, expiresAt, maxSubmissions } = grant
  check([org, owner, project, workspace, id].every((x) => typeof x === 'string' && uuid.test(x)))
  check(grant.maxActiveServers === undefined || [1, 2].includes(grant.maxActiveServers))
  check(Number.isSafeInteger(maxSubmissions) && maxSubmissions >= 1 && maxSubmissions <= 100)
  check(
    typeof expiresAt === 'string' &&
      Number.isFinite(Date.parse(expiresAt)) &&
      image === grant.image &&
      /^sha256:[a-f0-9]{64}$/.test(image),
  )
  check(Array.isArray(grant.editable) && grant.baseline === report.stageSha256)
  if (grant.modelTree !== undefined)
    check(typeof grant.modelTree === 'string' && hex.test(grant.modelTree))
  return approve(report, grant.editable)
}

export async function packageRevision({ grant, store, approval, build }, revision) {
  const dir = await mkdtemp(join(tmpdir(), 'b4-preview-'))
  try {
    const source = join(dir, 'source'),
      output = join(dir, 'output')
    await restore(source, store, [grant.org, grant.owner, grant.project], approval, revision)
    if (grant.recipe !== undefined) {
      check(grant.recipe === approval.report.recipeSha256)
      check(approvedLock(
        JSON.parse(await readRegular(join(source, 'package.json'))),
        JSON.parse(await readRegular(join(source, 'package-lock.json'))),
      ))
    }
    await build({ source, output, image: grant.image })
    return await seal(output, approval, revision)
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
}

// Uploading bytes cannot create a revision. An unknown create or PATCH
// result, including receipts from before intent tracking, remains fenced.
const beforePublish = (r) =>
  uuid.test(r.id) && !r.revision && ['create', 'upload-url', 'upload'].includes(r.intent)
const knownTarget = (r) => uuid.test(r.id) && (uuid.test(r.revision) || beforePublish(r))

async function authorized(db, { grant, stillApproved }, job) {
  return (
    !grant.paused &&
    (await db.active(job.generation)) &&
    (await stillApproved()) &&
    Date.now() < Date.parse(grant.expiresAt) &&
    !due(job)
  )
}

// Explicit removal and the preauthorized deadline both use the original
// receipt. Replacing a server early needs a currently authorized project head.
// After a lost response only confirm absence, never repeat DELETE.
async function retire(db, services, job, head) {
  const { grant, provider, stillApproved } = services
  const r = job.receipt
  check(r.grant === grant.id && r.workspace === grant.workspace && uuid.test(r.id))
  if (job.state === 'removed') return
  const sent = job.state === 'removing'
  await provider.remove(r, sent, async (intent) => {
    check(!sent && intent === 'remove' && knownTarget(r))
    const approve = async () =>
      check(head ? await authorized(db, services, head) : await stillApproved())
    const previous = job.state
    await approve()
    await saveAttempt(db, job, 'removing', { ...r, intent }, head?.generation)
    // The ledger transaction may have waited for a lock during key rotation.
    // Only undo an intent while still inside this preflight, before any DELETE.
    try {
      await approve()
    } catch (error) {
      await saveAttempt(db, job, previous, r)
      throw error
    }
  })
  await saveAttempt(db, job, 'removed', job.receipt)
}

async function retireOlder(db, services, jobs, ready, head = ready) {
  // Attempts are newest first. A rollback can replace the original preview
  // or a previous rollback under the same generation.
  const index = jobs.indexOf(ready)
  check(index >= 0 && verified(ready.receipt))
  for (const old of jobs.slice(index + 1)) {
    if (
      old.receipt.grant !== ready.receipt.grant ||
      old.receipt.workspace !== ready.receipt.workspace ||
      !['ready', 'superseded', 'failed'].includes(old.state) ||
      !knownTarget(old.receipt) ||
      old.receipt.id === ready.receipt.id
    )
      continue
    if (!(await authorized(db, services, head))) return
    await retire(db, services, old, head)
  }
}

async function candidate(db, services, job, pending) {
  const { grant, provider } = services
  const authorize = async () => check(await authorized(db, services, job))
  const save = (state, extra = {}, current = false) =>
    saveAttempt(db, job, state, { ...job.receipt, ...extra }, current ? job.generation : undefined)
  try {
    if (!pending) {
      await authorize()
      const revision = await db.revision(job.sourceGeneration ?? job.generation)
      if (job.parent) check(job.receipt.tree === revision.tree_sha256)
      if (grant.modelTree) check(grant.modelTree === revision.tree_sha256)
      // A worker missing its credentials or bucket cannot judge this source.
      // Leave the queue and any explicit rollback request untouched for retry.
      let inputs = services
      if (services.prepare) {
        try {
          inputs = await services.prepare()
        } catch {
          return 'dependencies-unavailable'
        }
        await authorize()
      }
      const publisher = inputs.publisher ?? provider
      await save(
        'building',
        { grant: grant.id, workspace: grant.workspace, tree: revision.tree_sha256 },
        true,
      )
      if (job.state === 'superseded') return job.state
      const { archive, stage, recipe, graphs } = await packageRevision(
        { ...services, store: inputs.store },
        revision,
      )
      if (job.parent) check(stage === job.expectedStage)
      await authorize()
      const name = 'b4-preview-' + randomBytes(12).toString('hex')
      // Provider calls this after preflight, immediately before each write.
      // A restart may observe the result, never repeat a mutation.
      const before = async (intent) => {
        await authorize()
        const previous = { state: job.state, receipt: job.receipt }
        const charge = intent === 'create' ? { reservation: reserve(grant) } : {}
        await save('submitting', { name, stage, recipe, graphs, intent, ...charge }, true)
        try {
          await authorize()
        } catch (error) {
          // Nothing has been sent yet. Preserve prior known targets and don't
          // consume a submission for a create stopped by this final check.
          await saveAttempt(db, job, previous.state, previous.receipt)
          throw error
        }
      }
      const id = await publisher.create({ name }, before)
      await save('submitting', { id })
      const revisionId = await publisher.publish(job.receipt, archive, before)
      await save('submitting', { revision: revisionId })
    }
    check(job.receipt.revision)
    await authorize()
    const assistants = await provider.verify(job.receipt, authorize)
    check(verified({ ...job.receipt, assistants }))
    await authorize()
    await save('ready', { assistants }, true)
  } catch (error) {
    // Device revocation and maintenance can make even the current job
    // inactive. Only a newer project head proves supersession.
    const r = job.receipt
    let state = 'failed'
    if (r.name && !r.revision && !beforePublish(r)) state = 'unconfirmed'
    else if (await db.superseded(job.generation)) state = 'superseded'
    else if (r.revision && !(error instanceof CheckFailed)) state = 'unconfirmed'
    if (state !== job.state) await save(state)
  }
  return job.state
}

// Expiry authorizes cleanup of known private targets only. Unknown create
// and publish outcomes stay fenced, even when their reservations are due.
async function cleanup(db, services, job) {
  try {
    await retire(db, services, job)
    return 'removed'
  } catch {
    return 'unconfirmed'
  }
}

export async function tick(db, services, mode = 'work', argument) {
  check(['work', 'rollback', 'reconcile', 'status', 'budget', 'remove', 'drain'].includes(mode))
  const { grant } = services
  const jobs = attempts(await db.list())
  const scoped = jobs.filter(
    (j) => j.receipt.grant === grant.id && j.receipt.workspace === grant.workspace,
  )
  const limits = budget(grant, jobs, scoped)
  if (mode === 'budget') return limits
  if (mode === 'remove') {
    const match = scoped.find((j) => (j.requestId ?? String(j.generation)) === argument)
    check(match)
    await retire(db, services, match)
    return 'removed'
  }
  if (mode === 'status')
    return scoped.map(({ generation, requestId, sourceGeneration, state, receipt: r }) => ({
      generation,
      requestId,
      sourceGeneration,
      state,
      tree: r.tree,
      stage: r.stage,
      server: r.id,
      revision: r.revision,
      assistants: r.assistants?.length,
      reservedCents: r.reservation?.cents,
      retireAt: r.reservation?.retireAt,
    }))

  // Only the supervisor opts into immediate teardown. A missing or ambiguous
  // create / publish receipt is still fenced, even with explicit consent.
  if (mode === 'drain') {
    let result = 'drained'
    for (const target of scoped) {
      if (target.state === 'removed') continue
      if (knownTarget(target.receipt)) {
        if ((await cleanup(db, services, target)) !== 'removed') result = 'unconfirmed'
      } else if (target.receipt.name || target.receipt.id || target.receipt.reservation) {
        result = 'unconfirmed'
      }
    }
    return result
  }
  if (grant.paused && (mode === 'work' || mode === 'rollback')) return 'paused'
  const request = mode === 'rollback' ? rollback(jobs, scoped, grant, argument) : null
  if (request?.result) return request.result
  if (mode === 'work') {
    // A stuck deletion must not strand another expired server.
    const expired = scoped.filter((j) => knownTarget(j.receipt) && (
      due(j) || (services.supervised && ['failed', 'superseded'].includes(j.state))
    ))
    if (expired.length) {
      let result = 'removed'
      for (const target of expired)
        if ((await cleanup(db, services, target)) !== 'removed') result = 'unconfirmed'
      return result
    }
  }
  const pending = jobs.find((j) => ['unconfirmed', 'submitting', 'removing'].includes(j.state))
  if (pending && !scoped.includes(pending)) return 'other-grant-pending'
  if (pending && request) return 'unconfirmed'
  if (pending?.state === 'removing') return cleanup(db, services, pending)
  if (!pending && mode === 'reconcile') return 'idle'
  if (request) {
    if (!(await authorized(db, services, request.job))) return 'failed'
    jobs.unshift(request.job)
  }
  const job = pending ?? jobs.find((j) => j.state === 'queued' || j.state === 'building')
  if (job?.state === 'building' && !scoped.includes(job)) return 'other-grant-pending'
  // Retain the latest queue entry when a failed deployment or an older grant
  // still holds capacity. Status, cleanup and reconciliation remain usable.
  if (job && !pending && limits.outstandingServers >= limits.maxActiveServers) {
    // A crash after saving readiness can leave both servers live. Only the
    // current head can authorize cleanup, but only a verified replacement
    // under this grant sets the cutoff. Never retire that replacement.
    const ready = scoped.find((j) => j.state === 'ready')
    if (
      mode === 'work' &&
      ready &&
      verified(ready.receipt) &&
      BigInt(ready.generation) < BigInt(job.generation)
    ) {
      try {
        await retireOlder(db, services, jobs, ready, job)
      } catch {
        return 'unconfirmed'
      }
      // Re-read the ledger on the next tick before admitting a submission.
      if (budget(grant, jobs, scoped).outstandingServers < limits.outstandingServers)
        return 'removed'
    }
    return 'capacity-reached'
  }
  if (job && !pending) {
    if (limits.spend.remainingCents === null) return 'spend-unavailable'
    if (!limits.submissionsRemaining || limits.spend.remainingCents < limits.spend.nextCents)
      return 'budget-reached'
  }
  const status = job ? await candidate(db, services, job, pending) : 'idle'
  // Reconciliation is observational. A later work tick can also finish
  // retiring older servers if we restarted just after recording readiness.
  const ready = job ?? scoped.find((j) => j.state === 'ready')
  if (mode !== 'reconcile' && ready) {
    if (due(ready) && knownTarget(ready.receipt)) return cleanup(db, services, ready)
    if (ready.state === 'ready') {
      try {
        await retireOlder(db, services, jobs, ready)
      } catch {
        return 'unconfirmed'
      }
    }
  }
  return status
}
