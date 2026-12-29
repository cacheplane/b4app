import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { langsmith } from '../langsmith.mjs'

function fixture() {
  const workspace = randomUUID(),
    id = randomUUID(),
    revision = randomUUID(),
    assistant = randomUUID()
  const name = 'b4-preview-' + 'a'.repeat(24)
  const apiKey = 'control-'.repeat(5)
  const url = 'https://' + name.slice(0, 27) + '-' + 'b'.repeat(32) + '.us.langgraph.app'
  const server = {
    name,
    id,
    tenant_id: workspace,
    shareable: false,
    source: 'internal_source',
    deployment_tier: 'SERVERLESS_S',
    latest_revision_id: null,
    active_revision_id: null,
    url,
  }
  const object = 'some/path.tar.gz'
  const upload = {
    object_path: object,
    upload_url: 'https://storage.googleapis.com/bucket/' + object + '?X-Goog-Signature=example',
    upload_headers: { 'Content-Type': 'application/gzip', 'X-Goog-Content-Length-Range': '0,8888' },
  }
  const calls = []
  let deleted = false
  const search = { id: assistant }
  const respond = (x, code = 200) =>
    new Response(x === null ? null : JSON.stringify(x), { status: code })
  async function send(target, { method, headers, body, redirect }) {
    assert.equal(redirect, 'error')
    const u = new URL(target)
    calls.push(method + ' ' + u.pathname)
    if (method === 'PUT') {
      assert.equal(u.host, 'storage.googleapis.com')
      assert.ok(!JSON.stringify(headers).includes(apiKey))
      return respond(null)
    }
    if (target.startsWith(url)) {
      assert.equal(u.pathname, '/assistants/search')
      assert.ok(!JSON.stringify(headers).includes(apiKey))
      return headers.Authorization
        ? respond([{ assistant_id: search.id, graph_id: JSON.parse(body).graph_id }])
        : respond(null, 401)
    }
    assert.equal(u.host, 'api.host.langchain.com')
    assert.equal(headers['X-Tenant-Id'], workspace)
    assert.equal(headers['X-Api-Key'], apiKey)
    if (u.searchParams.has('name')) return respond({ resources: [] })
    if (deleted) return respond(null, 404)
    if (u.pathname.endsWith('/upload-url')) return respond(upload)
    if (method === 'DELETE') {
      deleted = true
      return respond(null, 204)
    }
    if (method === 'PATCH') {
      const req = JSON.parse(body)
      assert.equal(req.source_revision_config.source_tarball_path, object)
      assert.ok(req.secrets.every((s) => !s.build && s.value !== apiKey))
      assert.equal(req.secrets.length, 2)
      server.latest_revision_id = revision
      server.active_revision_id = revision
      server.status = 'READY'
    }
    if (u.pathname.includes('/revisions/'))
      return respond({ source: 'internal_source', id: revision, status: 'DEPLOYED' })
    return respond(server)
  }
  const client = langsmith({ workspace, apiKey, seed: 'test-only-'.repeat(5), send })
  return { client, r: { name, graphs: ['hello'] }, server, calls, upload, assistant }
}
const authorize = async () => {}
test('Fresh private preview, no runtime key required for discovery, exact cleanup', async () => {
  const { client, r, calls, assistant } = fixture()
  r.id = await client.create(r, authorize)
  r.revision = await client.publish(r, Buffer.from('pack'), authorize)
  assert.deepEqual(await client.verify(r, authorize), [assistant])
  assert.equal(calls.filter((c) => c.includes('/assistants/search')).length, 3)
  r.graphs.push('duplicate')
  await assert.rejects(client.verify(r, authorize))
  await client.remove(r, false, authorize)
  assert.equal(calls.filter((c) => c.startsWith('DELETE')).length, 1)
})
test('Reject substituted URLs, unsupported headers and revoked consent before upload', async () => {
  for (const failure of ['origin', 'path', 'headers', 'consent']) {
    const { client, r, upload, calls } = fixture()
    r.id = await client.create(r, authorize)
    if (failure === 'origin')
      upload.upload_url = upload.upload_url.replace('storage.googleapis.com', 'untrusted.invalid')
    if (failure === 'path') upload.object_path = 'different'
    if (failure === 'headers') upload.upload_headers.Authorization = 'private'
    const authorizeUpload = () => {
      if (failure === 'consent') throw Error('denied')
    }
    await assert.rejects(client.publish(r, Buffer.from('pack'), authorizeUpload))
    assert.ok(!calls.some((c) => c.startsWith('PUT') || c.startsWith('PATCH')))
  }
})
test('Mismatched server, workspace or new revision cannot authorize deletion', async () => {
  for (const key of ['id', 'tenant_id', 'latest_revision_id', 'name', 'url']) {
    const { client, r, server, calls } = fixture()
    r.id = await client.create(r, authorize)
    server[key] = randomUUID()
    await assert.rejects(client.remove(r, false, authorize))
    assert.ok(!calls.some((c) => c.startsWith('DELETE')))
  }
})
test('Each provider mutation waits for its own durable intent after preflight', async () => {
  const { client, r, calls } = fixture()
  const before = async (intent) => calls.push('intent ' + intent)
  r.id = await client.create(r, before)
  r.revision = await client.publish(r, Buffer.from('pack'), before)
  await client.remove(r, false, before)
  assert.deepEqual(
    calls
      .filter((c) => !c.startsWith('GET'))
      .map((c) => (c.startsWith('intent') ? c : c.split(' ')[0])),
    [
      'intent create',
      'POST',
      'intent upload-url',
      'POST',
      'intent upload',
      'PUT',
      'intent publish',
      'PATCH',
      'intent remove',
      'DELETE',
    ],
  )
})
test('A lost delete response only confirms absence. A missing removal flag cannot trigger a DELETE', async () => {
  const { client, r, calls } = fixture()
  r.id = await client.create(r, authorize)
  await assert.rejects(client.remove(r, undefined, authorize))
  await assert.rejects(
    client.remove(r, false, () => {
      throw Error('denied')
    }),
  )
  assert.ok(!calls.some((c) => c.startsWith('DELETE')))
  await client.remove(r, false, authorize)
  await client.remove(r, true, () => assert.fail('no new deletion'))
  assert.equal(calls.filter((c) => c.startsWith('DELETE')).length, 1)
})
test('Confirmation requires a real not-found response as well as a vacant name', async () => {
  const { r } = fixture()
  r.id = randomUUID()
  for (const bad of [false, null]) {
    const client = langsmith({
      workspace: randomUUID(),
      apiKey: 'control-'.repeat(5),
      seed: 'test-only-'.repeat(5),
      send: async (target, { method }) => {
        assert.equal(method, 'GET')
        return Response.json(target.includes('?name=') ? { resources: [] } : bad)
      },
      delay: async () => {},
    })
    await assert.rejects(client.remove(r, true))
  }
})

test('Private preview cleanup refuses a changed tier, deployment mode or sharing policy', async () => {
  for (const drift of [
    { shareable: true },
    { source: 'github' },
    { deployment_tier: 'PRODUCTION' },
    { source_config: { deployment_type: 'production' } },
    { compute_tier: 'STANDARD' },
  ]) {
    const { client, r, server, calls } = fixture()
    r.id = await client.create(r, authorize)
    r.revision = await client.publish(r, Buffer.from('pack'), authorize)
    Object.assign(server, drift)
    await assert.rejects(client.verify(r, authorize))
    await assert.rejects(client.remove(r, false, authorize))
    assert.ok(!calls.some((c) => c.startsWith('DELETE')))
  }
})
