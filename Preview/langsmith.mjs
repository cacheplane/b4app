// Mirrors Coordinator/LangSmithCloud.swift. The client is bound to one
// operator workspace. Never log a provider response or signed URL.
import { createHmac } from 'node:crypto'
import { setTimeout as sleep } from 'node:timers/promises'
import { bounded, check, required, uuid } from './common.mjs'
const host = 'https://api.host.langchain.com/v2/deployments'
export class CheckFailed extends Error {}
export function langsmith({ workspace, apiKey, modelKey, seed, send = fetch, delay = sleep, poll = true }) {
  check(uuid.test(workspace))
  const keys = [apiKey, seed, ...(modelKey ? [modelKey] : [])]
  check(keys.every((k) => /^[!-~]{20,4096}$/.test(required(k))) && new Set(keys).size === keys.length)
  // Recoverable per-attempt identities. Never store bearers in the database.
  const token = (name, who) =>
    createHmac('sha256', seed)
      .update(workspace + '/' + name + '/' + who)
      .digest('hex')
  async function call(url, method, headers, body, allowed = [200, 201, 202, 204]) {
    const response = await send(url, {
      method,
      headers,
      body,
      redirect: 'error',
      signal: AbortSignal.timeout(60000),
    })
    check(allowed.includes(response.status))
    const bytes = response.body ? await bounded(response.body, 2 * 1024 * 1024) : null
    if (response.status === 404 || response.status === 401 || method === 'DELETE' || method === 'PUT')
      return null
    const value = JSON.parse(bytes.toString())
    check(value !== null && typeof value === 'object')
    return value
  }
  function control(method, path, body, allowed) {
    return call(
      host + path,
      method,
      { 'X-Api-Key': apiKey, 'X-Tenant-Id': workspace, 'Content-Type': 'application/json' },
      JSON.stringify(body),
      allowed,
    )
  }
  function validate(server, { id, name }) {
    check(
      /^b4-preview-[a-f0-9]{24}$/.test(name) &&
        uuid.test(server.id) &&
        (!id || server.id === id) &&
        server.name === name &&
        server.tenant_id === workspace &&
        server.shareable === false &&
        server.source === 'internal_source' &&
        server.deployment_tier === 'SERVERLESS_S' &&
        [undefined, null, 'dev_zero'].includes(server.source_config?.deployment_type) &&
        ['compute_tier', 'database_tier'].every(
          (k) => server[k] === undefined || server[k] === 'SERVERLESS_S',
        ) &&
        [server.latest_revision_id, server.active_revision_id].every((v) => v === null || uuid.test(v)),
    )
    // The US service shortens the deployment label before its 32-hex host suffix.
    // The control response must still match the complete name, workspace and ID.
    if (server.url != null)
      check(
        new RegExp('^https://' + name.slice(0, 27) + '-[a-f0-9]{32}\\.us\\.langgraph\\.app/?$').test(
          server.url,
        ),
      )
    return server
  }
  async function inspect(r) {
    check(uuid.test(r.id))
    const server = await control('GET', '/' + r.id, undefined, [200, 404])
    return server && validate(server, r)
  }
  async function vacant(r) {
    check(/^b4-preview-[a-f0-9]{24}$/.test(r.name))
    const list = await control('GET', '?name=' + r.name + '&limit=2')
    return Array.isArray(list.resources) && list.resources.length === 0
  }
  async function empty(r) {
    const server = await inspect(r)
    check(server?.latest_revision_id === null && server.active_revision_id === null)
  }
  async function upload(r, archive, authorize) {
    await empty(r)
    await authorize('upload-url')
    const grant = await control('POST', '/' + r.id + '/upload-url', { supports_upload_headers: true })
    const { object_path: object, upload_url: raw, upload_headers: headers } = grant
    const url = new URL(raw)
    check(
      object.split('/').every((part) => part && part !== '.' && part !== '..') &&
        /^(?:[a-z0-9_-]+\.)*storage\.googleapis\.com$/.test(url.host) &&
        raw.startsWith('https://' + url.host + '/') &&
        !url.hash &&
        url.searchParams.get('X-Goog-Signature'),
    )
    const parts = decodeURIComponent(url.pathname.slice(1)).split('/')
    if (url.host === 'storage.googleapis.com') check(parts.shift())
    check(parts.join('/') === object)
    const putHeaders = { 'Content-Type': 'application/gzip' }
    const seen = new Set()
    for (const [key, value] of Object.entries(headers)) {
      const field = key.toLowerCase()
      check(!seen.has(field) && typeof value === 'string')
      seen.add(field)
      if (field === 'content-type') check(value === 'application/gzip')
      else if (field === 'host') check(value === url.host)
      else {
        check(field === 'x-goog-content-length-range' && /^\d+,\d+$/.test(value))
        const [low, high] = value.split(',').map(Number)
        check(low <= archive.length && archive.length <= high)
        putHeaders[field] = value
      }
    }
    await authorize('upload')
    await call(url.href, 'PUT', putHeaders, archive)
    return object
  }
  async function serving(r) {
    check(uuid.test(r.revision))
    const server = await inspect(r)
    check(
      server?.latest_revision_id === r.revision &&
        (!server.active_revision_id || server.active_revision_id === r.revision),
    )
    const build = await control('GET', '/' + r.id + '/revisions/' + r.revision)
    check(build.id === r.revision && build.source === 'internal_source')
    if (
      ['CREATE_FAILED', 'BUILD_FAILED', 'DEPLOY_FAILED', 'SKIPPED', 'INTERRUPTED'].includes(
        build.status,
      )
    )
      throw new CheckFailed()
    if (
      server.active_revision_id === r.revision &&
      server.status === 'READY' &&
      build.status === 'DEPLOYED' &&
      server.url
    )
      return new URL(server.url).origin
    return null
  }
  return {
    async create(r, authorize) {
      check(await vacant(r))
      await authorize('create')
      const server = validate(
        await control('POST', '', {
          name: r.name,
          source: 'internal_source',
          source_config: { deployment_type: 'dev_zero' },
          source_revision_config: {},
          secrets: [],
          shareable: false,
        }),
        r,
      )
      check(!server.latest_revision_id && !server.active_revision_id)
      return server.id
    },
    async publish(r, archive, authorize) {
      const path = await upload(r, archive, authorize)
      const secret = (name, value) => ({ name, value, build: false, type: 'secret' })
      const secrets = [
        secret('B4_TRIAL_TOKEN', token(r.name, 'owner')),
        secret('B4_TRIAL_PEER_TOKEN', token(r.name, 'peer')),
      ]
      if (modelKey) secrets.push(secret('OPENAI_API_KEY', modelKey))
      await empty(r)
      await authorize('publish')
      const server = validate(
        await control('PATCH', '/' + r.id, {
          revision_source: 'internal_source',
          source_revision_config: {
            source_tarball_path: path,
            langgraph_config_path: 'langgraph.json',
          },
          source_config: { install_command: 'npm ci --ignore-scripts' },
          secrets,
        }),
        r,
      )
      check(
        server.latest_revision_id &&
          (!server.active_revision_id || server.active_revision_id === server.latest_revision_id) &&
          (server.source_revision_config?.source_tarball_path ?? path) === path,
      )
      return server.latest_revision_id
    },
    async verify(r, authorize) {
      for (let i = 0; i < 90; i++) {
        await authorize()
        const url = await serving(r)
        if (!url) {
          if (!poll) break
          await delay(8000)
          continue
        }
        const ids = []
        for (const graph of r.graphs) {
          await authorize()
          const search = async (who) => {
            const body = JSON.stringify({ graph_id: graph, limit: 2 })
            const headers = { 'Content-Type': 'application/json' }
            if (who) headers.Authorization = 'Bearer ' + token(r.name, who)
            const result = await call(
              url + '/assistants/search',
              'POST',
              headers,
              body,
              who ? [200] : [401],
            )
            if (!who) return
            if (
              !Array.isArray(result) ||
              result.length !== 1 ||
              result[0].graph_id !== graph ||
              !uuid.test(result[0].assistant_id)
            )
              throw new CheckFailed()
            return result[0].assistant_id
          }
          const id = await search('owner')
          if ((await search('peer')) !== id || ids.includes(id)) throw new CheckFailed()
          await search(null)
          ids.push(id)
        }
        check(ids.length && (await serving(r)) === url)
        return ids
      }
      throw new Error('Pending')
    },
    async remove(r, alreadySent, authorize) {
      check(typeof alreadySent === 'boolean')
      const server = await inspect(r)
      if (server) {
        check(
          server.latest_revision_id === (r.revision ?? null) &&
            (!server.active_revision_id || server.active_revision_id === r.revision),
        )
        if (!alreadySent) {
          await authorize('remove')
          await control('DELETE', '/' + r.id + '?delete_tracing_project=true')
        }
      }
      for (let i = 0; i < 30; i++) {
        if (!(await inspect(r)) && (await vacant(r))) return
        if (!poll) break
        await delay(3000)
      }
      throw new Error('Removal unconfirmed')
    },
  }
}
