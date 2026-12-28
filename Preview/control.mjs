import { randomBytes } from 'node:crypto'
import { mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { check, hex, uuid } from './common.mjs'
import { CheckFailed } from './langsmith.mjs'
import { approve, restore, seal } from './seal.mjs'

export function validateGrant(grant, report, image) {
  const { org, owner, project, workspace, id, expiresAt, maxSubmissions } = grant
  check([org, owner, project, workspace, id].every((x) => uuid.test(x)))
  check(Number.isSafeInteger(maxSubmissions) && maxSubmissions >= 1 && maxSubmissions <= 100)
  check(
    Number.isFinite(Date.parse(expiresAt)) &&
      image === grant.image &&
      /^sha256:[a-f0-9]{64}$/.test(image),
  )
  check(Array.isArray(grant.editable) && grant.baseline === report.stageSha256)
  if (grant.modelTree) check(hex.test(grant.modelTree))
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
    Date.now() < Date.parse(grant.expiresAt) && (await stillApproved()) && (await db.active(generation))
  )
}

// Manual removal uses the operator's explicit instruction and original
// receipt. Automatic retirement also needs a currently authorized successor.
// After a lost response only confirm absence, never repeat DELETE.
async function retire(db, services, job, successor) {
  const { grant, provider, stillApproved } = services
  const r = job.receipt
  check(r.grant === grant.id && r.workspace === grant.workspace && uuid.test(r.id))
  if (job.state === 'removed') return
  const sent = job.state === 'removing'
  await provider.remove(r, sent, async (intent) => {
    check(!sent && intent === 'remove' && knownTarget(r))
    check(successor ? await authorized(db, services, successor.generation) : await stillApproved())
    await db.save(job, 'removing', { ...r, intent }, successor?.generation)
  })
  await db.save(job, 'removed', job.receipt)
}

async function retireOlder(db, services, scoped, ready) {
  for (const old of scoped) {
    if (
      !['ready', 'superseded', 'failed'].includes(old.state) ||
      !knownTarget(old.receipt) ||
      BigInt(old.generation) >= BigInt(ready.generation)
    )
      continue
    if (!(await authorized(db, services, ready.generation))) return
    await retire(db, services, old, ready)
  }
}

async function candidate(db, services, scoped, job, pending) {
  const { grant, provider } = services
  const authorize = async () => check(await authorized(db, services, job.generation))
  const save = (state, extra = {}, current = false) =>
    db.save(job, state, { ...job.receipt, ...extra }, current ? job.generation : undefined)
  try {
    if (!pending) {
      await authorize()
      check(scoped.filter((j) => j.receipt.name).length < grant.maxSubmissions)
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
        await save('submitting', { name, stage, recipe, graphs, intent }, true)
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

export async function tick(db, services, mode = 'work', generation) {
  const { grant } = services
  const jobs = await db.list()
  const scoped = jobs.filter(
    (j) => j.receipt.grant === grant.id && j.receipt.workspace === grant.workspace,
  )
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
  const status = job ? await candidate(db, services, scoped, job, pending) : 'idle'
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
