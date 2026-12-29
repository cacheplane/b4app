// All amounts are whole USD cents. This limits new admissions against the
// operator's estimates. There is no provider billing or shutdown guarantee.
import { check } from './common.mjs'

const fields = ['maxCents', 'submissionCents', 'hourlyCents', 'maxMinutes']
const minute = 60_000

export function price(spend) {
  check(spend && fields.every((k) => Number.isSafeInteger(spend[k]) && spend[k] > 0))
  // Charge each started hour in full, even if grant expiry shortens the lease.
  const cents = spend.submissionCents + Math.ceil(spend.maxMinutes / 60) * spend.hourlyCents
  check(Number.isSafeInteger(cents) && Number.isSafeInteger(spend.maxMinutes * minute))
  return cents
}

// Persist this alongside create intent. Lost replies, failures and early
// teardown all consume the full reservation. Never reprice historical usage.
export function reserve({ spend, expiresAt }) {
  const cents = price(spend)
  const now = Date.now()
  const end = Math.min(now + spend.maxMinutes * minute, Date.parse(expiresAt))
  check(end > now)
  return {
    ...Object.fromEntries(fields.map((k) => [k, spend[k]])),
    cents,
    reservedAt: new Date(now).toISOString(),
    retireAt: new Date(end).toISOString(),
  }
}

function valid(r) {
  if (!r) return false
  try {
    const start = Date.parse(r.reservedAt)
    const end = Date.parse(r.retireAt)
    return end > start && end <= start + r.maxMinutes * minute && r.cents === price(r)
  } catch {
    return false
  }
}

export function due({ state, receipt: r }) {
  return (
    state !== 'removed' && valid(r.reservation) && Date.now() >= Date.parse(r.reservation.retireAt)
  )
}

const submitted = ({ receipt: r }) => r.name || r.id || r.reservation

export function budget(grant, jobs, scoped) {
  const attempts = scoped.filter(submitted)
  const submissions = attempts.length
  const reservations = attempts.map((job) => job.receipt.reservation).filter(valid)
  const reservedCents = reservations.reduce((total, r) => total + r.cents, 0)
  check(Number.isSafeInteger(reservedCents))
  // A legacy receipt has no known price. Keep it available for inspection
  // and removal, but require a new grant for any more paid work.
  const unpriced = submissions - reservations.length
  const policy = grant.spend
  const nextCents = policy ? price(policy) : null
  const changed =
    jobs.some((j) => j.receipt.grant === grant.id && j.receipt.workspace !== grant.workspace) ||
    reservations.some((r) => fields.some((k) => r[k] !== policy?.[k]))
  const remainingCents =
    policy && !unpriced && !changed ? Math.max(0, policy.maxCents - reservedCents) : null
  return {
    expired: Date.now() >= Date.parse(grant.expiresAt),
    submissions,
    maxSubmissions: grant.maxSubmissions,
    submissionsRemaining: Math.max(0, grant.maxSubmissions - submissions),
    outstandingServers: jobs.filter((job) => job.state !== 'removed' && submitted(job)).length,
    maxActiveServers: grant.maxActiveServers ?? 2,
    unconfirmed: jobs.filter(({ state }) =>
      ['unconfirmed', 'submitting', 'removing'].includes(state),
    ).length,
    spend: {
      currency: 'USD',
      basis: 'operator-estimate',
      maxCents: policy?.maxCents ?? null,
      reservedCents,
      remainingCents,
      nextCents,
      unpriced,
      overdue: scoped.filter(due).length,
    },
  }
}
