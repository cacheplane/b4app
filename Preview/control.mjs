import { randomBytes } from 'node:crypto'
import { mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { check, hex, uuid } from './common.mjs'
import { CheckFailed } from './langsmith.mjs'
import { approve, restore, seal } from './seal.mjs'

export function validateGrant(grant, report, image) {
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

async function authorized(db, { grant, stillApproved }, generation) {
  return (
    (await db.active(generation)) && (await stillApproved()) && Date.now() < Date.parse(grant.expiresAt)
  )
}

// Manual removal uses the operator's explicit instruction and original
// receipt. Automatic retirement needs a verified successor and a currently authorized project head.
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
      check(head ? await authorized(db, services, head.generation) : await stillApproved())
    const previous = job.state
    await approve()
    await db.save(job, 'removing', { ...r, intent }, head?.generation)
    // The ledger transaction may have waited for a lock during key rotation.
    // Only undo an intent while still inside this preflight, before any DELETE.
    try {
      await approve()
    } catch (error) {
      await db.save(job, previous, r)
      throw error
    }
  })
  await db.save(job, 'removed', job.receipt)
}

async function retireOlder(db, services, scoped, ready, head = ready) {
  for (const old of scoped) {
    if (
      !['ready', 'superseded', 'failed'].includes(old.state) ||
      !knownTarget(old.receipt) ||
      old.receipt.id === ready.receipt.id ||
      BigInt(old.generation) >= BigInt(ready.generation)
    )
      continue
    if (!(await authorized(db, services, head.generation))) return
    await retire(db, services, old, head)
  }
}

async function candidate(db, services, job, pending, limits) {
  const { grant, provider } = services
  const authorize = async () => check(await authorized(db, services, job.generation))
  const save = (state, extra = {}, current = false) =>
    db.save(job, state, { ...job.receipt, ...extra }, current ? job.generation : undefined)
  try {
    if (!pending) {
      await authorize()
      check(limits.submissionsRemaining > 0)
      const revision = await db.revision(job.generation)
      if (grant.modelTree) check(grant.modelTree === revision.tree_sha256)
      await save(
        'building',
        { grant: grant.id, workspace: grant.workspace, tree: revision.tree_sha256 },
        true,
      )
      if (job.state === 'superseded') return job.state
      const { archive, stage, recipe, graphs } = await packageRevision(services, revision)
      await authorize()
      const name = 'b4-preview-' + randomBytes(12).toString('hex')
      // Provider calls this after preflight, immediately before each write.
      // A restart may observe the result, never repeat a mutation.
      const before = async (intent) => {
        await authorize()
        const previous = { state: job.state, receipt: job.receipt }
        await save('submitting', { name, stage, recipe, graphs, intent }, true)
        try {
          await authorize()
        } catch (error) {
          // Nothing has been sent yet. Preserve prior known targets and don't
          // consume a submission for a create stopped by this final check.
          await db.save(job, previous.state, previous.receipt)
          throw error
        }
      }
      const id = await provider.create({ name }, before)
      await save('submitting', { id })
      const revisionId = await provider.publish(job.receipt, archive, before)
      await save('submitting', { revision: revisionId })
    }
    check(job.receipt.revision)
    await authorize()
    const assistants = await provider.verify(job.receipt, authorize)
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

// Count create intents conservatively until a receipt proves removal. Changing
// grants never frees a server slot. Removal never refunds a submission.
function budget(grant, jobs, scoped) {
  const submissions = scoped.filter(({ receipt }) => receipt.name || receipt.id).length
  return {
    expired: Date.now() >= Date.parse(grant.expiresAt),
    submissions,
    maxSubmissions: grant.maxSubmissions,
    submissionsRemaining: Math.max(0, grant.maxSubmissions - submissions),
    outstandingServers: jobs.filter(
      ({ state, receipt }) => state !== 'removed' && (receipt.name || receipt.id),
    ).length,
    maxActiveServers: grant.maxActiveServers ?? 2,
    unconfirmed: jobs.filter(({ state }) => ['unconfirmed', 'submitting', 'removing'].includes(state))
      .length,
  }
}

export async function tick(db, services, mode = 'work', generation) {
  const { grant } = services
  const jobs = await db.list()
  const scoped = jobs.filter(
    (j) => j.receipt.grant === grant.id && j.receipt.workspace === grant.workspace,
  )
  const limits = budget(grant, jobs, scoped)
  if (mode === 'budget') return limits
  if (mode === 'remove') {
    const match = scoped.find((j) => String(j.generation) === generation)
    check(match)
    await retire(db, services, match)
    return 'removed'
  }
  if (mode === 'status')
    return scoped.map(({ generation, state, receipt: r }) => ({
      generation,
      state,
      tree: r.tree,
      stage: r.stage,
      server: r.id,
      revision: r.revision,
      assistants: r.assistants?.length,
    }))
  const pending = jobs.find((j) => ['unconfirmed', 'submitting', 'removing'].includes(j.state))
  if (pending && !scoped.includes(pending)) return 'other-grant-pending'
  if (pending?.state === 'removing') {
    try {
      await retire(db, services, pending)
      return 'removed'
    } catch {
      return 'unconfirmed'
    }
  }
  if (!pending && mode === 'reconcile') return 'idle'
  const job = pending ?? jobs.find((j) => j.state === 'queued' || j.state === 'building')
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
      uuid.test(ready.receipt.id) &&
      uuid.test(ready.receipt.revision) &&
      BigInt(ready.generation) < BigInt(job.generation)
    ) {
      try {
        await retireOlder(db, services, scoped, ready, job)
      } catch {
        return 'unconfirmed'
      }
      // Re-read the ledger on the next tick before admitting a submission.
      if (budget(grant, jobs, scoped).outstandingServers < limits.outstandingServers) return 'removed'
    }
    return 'capacity-reached'
  }
  const status = job ? await candidate(db, services, job, pending, limits) : 'idle'
  // Reconciliation is observational. A later work tick can also finish
  // retiring older servers if we restarted just after recording readiness.
  const ready = job ?? scoped.find((j) => j.state === 'ready')
  if (mode === 'work' && ready?.state === 'ready') {
    try {
      await retireOlder(db, services, scoped, ready)
    } catch {
      return 'unconfirmed'
    }
  }
  return status
}
