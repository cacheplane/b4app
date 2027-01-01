import { check, hex, uuid } from './common.mjs'

// One job per immutable source generation. Rollbacks are private deployment
// attempts under that head, newest first. Never replace a source receipt,
// enqueue an older backup as a new head or widen database privileges.
export function attempts(rows) {
  return rows.flatMap((parent) => [
    ...(parent.receipt.rollbacks ?? []).map((item) => ({
      ...item,
      parent,
      generation: parent.generation,
    })),
    parent,
  ])
}

export async function save(db, job, state, receipt, activeGeneration) {
  if (!job.parent) return db.save(job, state, receipt, activeGeneration)
  const { parent, requestId, sourceGeneration } = job
  // A build has no provider effects. The first persisted provider intent
  // atomically binds the request, its reservation and the active head.
  if (state !== 'building') {
    const item = { requestId, sourceGeneration, state, receipt }
    const prior = parent.receipt.rollbacks ?? []
    const index = prior.findIndex((r) => r.requestId === requestId)
    const rollbacks = index === -1 ? [item, ...prior] : prior.with(index, item)
    await db.save(parent, parent.state, { ...parent.receipt, rollbacks }, activeGeneration)
  }
  job.state = state
  job.receipt = receipt
}

function generation(value) {
  return typeof value === 'string' && /^[1-9][0-9]{0,18}$/.test(value) && BigInt(value) < 2n ** 63n
}

export function validateRollback({ head, sourceGeneration, tree, requestId }) {
  check(generation(head) && generation(sourceGeneration) && BigInt(sourceGeneration) < BigInt(head))
  check(
    typeof tree === 'string' &&
      hex.test(tree) &&
      typeof requestId === 'string' &&
      uuid.test(requestId),
  )
}

export function verified(r) {
  return (
    uuid.test(r.id) &&
    uuid.test(r.revision) &&
    hex.test(r.stage) &&
    Array.isArray(r.assistants) &&
    r.assistants.length > 0 &&
    r.assistants.length === r.graphs?.length &&
    new Set(r.assistants).size === r.assistants.length &&
    r.assistants.every((id) => typeof id === 'string' && uuid.test(id))
  )
}

// A saved backup alone is never permission to deploy it. Require evidence
// of previous independent verification in this project's private workspace.
export function rollback(jobs, scoped, grant, request) {
  validateRollback(request)
  const { head, sourceGeneration, tree, requestId } = request
  const replay = jobs.find((j) => j.requestId === requestId)
  if (replay) {
    check(
      scoped.includes(replay) &&
        replay.generation === head &&
        replay.sourceGeneration === sourceGeneration &&
        replay.receipt.tree === tree,
    )
    return {
      result: ['submitting', 'removing'].includes(replay.state) ? 'unconfirmed' : replay.state,
    }
  }
  const parent = jobs.find((j) => !j.parent && j.generation === head)
  check(parent && ['ready', 'failed', 'removed'].includes(parent.state))
  const source = jobs.find((j) => !j.parent && j.generation === sourceGeneration)?.receipt
  check(source?.workspace === grant.workspace && source.tree === tree && verified(source))
  if (grant.offer !== undefined) check(source.grant === grant.id)
  return {
    job: {
      parent,
      generation: head,
      requestId,
      sourceGeneration,
      expectedStage: source.stage,
      state: 'queued',
      receipt: { grant: grant.id, workspace: grant.workspace, tree },
    },
  }
}
