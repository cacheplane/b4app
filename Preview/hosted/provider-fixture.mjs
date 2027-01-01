// Synthetic transport for the isolated AWS rehearsal. There is deliberately no
// fallback to fetch, including for the signed upload and assistant discovery.
import { randomUUID } from 'node:crypto'
import { check, uuid } from '../common.mjs'

export function fixtureProvider(workspace, key, graphs = ['hello', 'ops_striage_utoday', 'release-notes']) {
  const servers = new Map()
  const traces = new Map()
  const content = new Map()
  const json = Response.json
  const empty = (status) => new Response(null, { status })

  return async (target, { method, headers, body, redirect }) => {
    const { origin, pathname, searchParams } = new URL(target)
    check(redirect === 'error')
    if (origin === 'https://storage.googleapis.com') {
      check(!headers['X-Api-Key'] && method === 'PUT' && body[0] === 31 && body[1] === 139)
      const id = pathname.split('/')[2]
      check(servers.has(id) && !content.has(id))
      content.set(id, {})
      return empty(200)
    }
    const runtime = [...servers.values()].find((s) => s.url === origin)
    if (runtime) {
      check(!headers['X-Api-Key'] && method === 'POST' && pathname === '/assistants/search')
      const { tokens, assistants } = content.get(runtime.id)
      if (!tokens.includes(headers.Authorization)) return empty(401)
      const { graph_id } = JSON.parse(body)
      check(graphs.includes(graph_id))
      if (!assistants.has(graph_id)) assistants.set(graph_id, randomUUID())
      return json([{ graph_id, assistant_id: assistants.get(graph_id) }])
    }

    check(headers['X-Api-Key'] === key)
    if (origin === 'https://api.smith.langchain.com') {
      if (pathname === '/api/v1/workspaces' && method === 'GET')
        return json([{ id: workspace, display_name: 'b4run', is_deleted: false }])
      check(headers['X-Tenant-Id'] === workspace)
      if (pathname === '/api/v1/sessions' && method === 'GET') {
        const offset = Number(searchParams.get('offset'))
        const limit = Number(searchParams.get('limit'))
        check(offset >= 0 && Number.isInteger(offset) && limit === 100)
        return json([...traces.values()].slice(offset, offset + limit))
      }
      const id = pathname.slice('/api/v1/sessions/'.length)
      check(pathname === '/api/v1/sessions/' + id && uuid.test(id))
      if (!traces.has(id)) return empty(404)
      if (method === 'GET') return json(traces.get(id))
      check(method === 'DELETE')
      traces.delete(id)
      return empty(204)
    }

    check(origin === 'https://api.host.langchain.com' && headers['X-Tenant-Id'] === workspace)
    const [, version, resource, id, part, revision] = pathname.split('/')
    check(version === 'v2' && resource === 'deployments')
    if (!id && method === 'GET') {
      const name = searchParams.get('name')
      return json({ resources: [...servers.values()].filter((s) => !name || s.name === name) })
    }
    if (!id && method === 'POST') {
      const { name, source, shareable, source_config } = JSON.parse(body)
      check(source_config.deployment_type === 'dev_zero' && servers.size < 2)
      const server = {
        id: randomUUID(), tenant_id: workspace, name, source, shareable,
        deployment_tier: 'SERVERLESS_S', latest_revision_id: null, active_revision_id: null,
        url: 'https://' + name.slice(0, 27) + '-' + randomUUID().replaceAll('-', '') + '.us.langgraph.app',
      }
      servers.set(server.id, server)
      for (const label of ['staging', 'development', 'local']) {
        const trace = {
          id: randomUUID(), tenant_id: workspace, name: name + '-' + label,
          start_time: new Date().toISOString(),
        }
        traces.set(trace.id, trace)
      }
      return json(server, { status: 201 })
    }
    const server = servers.get(id)
    if (!server) return empty(404)
    if (method === 'GET' && part === 'revisions') {
      check(revision === server.active_revision_id)
      return json({ id: revision, status: 'DEPLOYED', source: 'internal_source' })
    }
    if (method === 'GET' && !part) return json(server)
    const object = id + '/source.tar.gz'
    if (method === 'POST' && part === 'upload-url')
      return json({
        object_path: object,
        upload_url: 'https://storage.googleapis.com/fixture/' + object + '?X-Goog-Signature=test',
        upload_headers: { 'Content-Type': 'application/gzip' },
      })
    if (method === 'PATCH') {
      const { secrets, source_revision_config } = JSON.parse(body)
      check(source_revision_config.source_tarball_path === object && !server.latest_revision_id)
      check(secrets.map((s) => s.name).join() === 'B4_TRIAL_TOKEN,B4_TRIAL_PEER_TOKEN')
      check(secrets[0].value !== secrets[1].value && secrets.every((s) => s.build === false))
      Object.assign(content.get(id), {
        tokens: secrets.map((s) => 'Bearer ' + s.value),
        assistants: new Map(),
      })
      server.active_revision_id = server.latest_revision_id = randomUUID()
      server.status = 'READY'
      return json(server)
    }
    check(method === 'DELETE' && searchParams.get('delete_tracing_project') === 'true')
    servers.delete(id)
    content.delete(id)
    return empty(204)
  }
}
