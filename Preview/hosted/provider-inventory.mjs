import { setTimeout as sleep } from 'node:timers/promises'
import { bounded, check, uuid } from '../common.mjs'

const catalog = 'https://api.smith.langchain.com/api/v1/'
export const deployments = 'https://api.host.langchain.com/v2/deployments'
const traces = catalog + 'sessions'
const traceLimit = 32 * 2 * 4 // projects × submissions × possible trace labels

// Ownership comes from a scoped, confirmed creation receipt, never from the
// inventory diff alone. Refuse unrelated or ambiguous tracing projects.
function companion(trace, workspace, removed, labels = ['staging', 'development', 'local']) {
  check(trace.tenant_id === workspace && uuid.test(trace.id) && typeof trace.name === 'string')
  const created = Date.parse(trace.start_time)
  check(created <= Date.now())
  const matches = removed.filter(({ name, id, reservation }) =>
    uuid.test(id) &&
    /^b4-preview-[a-f0-9]{24}$/.test(name) &&
    created >= Date.parse(reservation.reservedAt) &&
    created <= Date.parse(reservation.retireAt) &&
    labels.some((label) => trace.name === name + '-' + label),
  )
  check(matches.length === 1)
}

// List responses use Z, detail responses use +00:00. Preserve every
// fractional digit rather than comparing JS timestamps at millisecond precision.
const utc = (value) => value.replace(/\+00:00$/, 'Z')

export function inventory(workspace, key, send, delay = sleep) {
  check(uuid.test(workspace) && !key.apiKey().startsWith('sk-'))
  async function request(url, method = 'GET') {
    check(await key.current())
    const headers = { 'X-Api-Key': key.apiKey() }
    if (url !== catalog + 'workspaces') headers['X-Tenant-Id'] = workspace
    const response = await send(url, {
      method, headers, redirect: 'error', signal: AbortSignal.timeout(30000),
    })
    if (method === 'DELETE') {
      check([200, 202, 204].includes(response.status))
      await response.body?.cancel()
      return
    }
    check(response.status === 200)
    return JSON.parse((await bounded(response.body, 2 * 1024 * 1024)).toString())
  }
  async function identify() {
    const workspaces = await request(catalog + 'workspaces')
    check(Array.isArray(workspaces))
    const matches = workspaces.filter((w) => w.id === workspace)
    check(matches.length === 1 && matches[0].is_deleted === false && matches[0].display_name === 'b4run')
  }
  async function remaining(siblings) {
    const limit = siblings.length ? 100 : 1
    const page = await request(deployments + '?limit=' + limit)
    const { resources } = page
    check(Array.isArray(resources) && resources.length < limit && !page.has_more && !page.next_page_token)
    check(page.total === undefined || page.total === resources.length)
    check(new Set(resources.map((server) => server.id)).size === resources.length)
    for (const server of resources) {
      check(uuid.test(server.id) && server.tenant_id === workspace &&
        server.shareable === false && server.source === 'internal_source' &&
        server.deployment_tier === 'SERVERLESS_S' && /^b4-preview-[a-f0-9]{24}$/.test(server.name))
      check(siblings.filter((r) => !r.removed && r.name === server.name && r.id === server.id &&
        (r.revision ?? null) === server.latest_revision_id &&
        (server.active_revision_id === null || server.active_revision_id === r.revision)).length === 1)
    }
    // LangSmith listProjects paginates /sessions with limit and offset.
    // Inspect all pages before any delete. Refuse truncation, repeated pages
    // and inventory beyond the entire reviewable workspace.
    const rows = []
    for (;;) {
      const batch = await request(traces + '?limit=100&offset=' + rows.length)
      check(Array.isArray(batch) && batch.length <= 100 && rows.length + batch.length <= traceLimit)
      rows.push(...batch)
      if (batch.length < 100) break
    }
    check(new Set(rows.map((t) => t.id)).size === rows.length)
    check(new Set(rows.map((t) => t.name)).size === rows.length)
    const own = rows.filter((trace) => {
      if (!siblings.some((r) => trace.name?.startsWith(r.name + '-'))) return true
      companion(trace, workspace, siblings, ['staging', 'development', 'local', 'production'])
      return false
    })
    check(own.length <= 12)
    return own
  }
  return {
    identify,
    async empty(siblings = []) {
      check((await remaining(siblings)).length === 0)
    },
    async cleanup(removed, siblings = []) {
      await identify()
      check(!removed.some((r) => siblings.some((s) => r.name === s.name || r.id === s.id)))
      // The linked trace can outlive the server briefly. Only its provider
      // can remove it. Wait without issuing any deletes during that interval.
      let pending
      for (let poll = 0; ; poll++) {
        pending = await remaining(siblings)
        let linked = false
        for (const trace of pending) {
          if (trace.name?.endsWith('-production')) {
            companion(trace, workspace, removed, ['production'])
            linked = true
          } else companion(trace, workspace, removed)
        }
        if (!linked) break
        check(poll < 11)
        await delay(2500)
      }
      check(pending.length <= 9)
      for (const trace of pending) {
        const url = traces + '/' + trace.id
        const current = await request(url)
        companion(current, workspace, removed)
        check(current.id === trace.id && current.name === trace.name && utc(current.start_time) === utc(trace.start_time))
        await request(url, 'DELETE')
      }
      // Poll only reads. A missing DELETE acknowledgement is never retried.
      let empty = 0
      for (let i = 0; i < 12; i++) {
        const rows = await remaining(siblings)
        empty = rows.length ? 0 : empty + 1
        if (empty === 2) return pending.length
        await delay(2500)
      }
      throw Error('Inventory unconfirmed')
    },
  }
}
