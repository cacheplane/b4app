import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { objectKey, sha } from '../common.mjs'
import { storageServer, objectStore } from '../storage.mjs'

test('Storage requires the internal header and a scoped, matching digest', async (t) => {
  const writes = []
  const secret = 'fixture-only'.repeat(4)
  const server = storageServer({ put: (key) => writes.push(key) }, secret).listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  const key = objectKey(randomUUID(), randomUUID(), randomUUID(), sha('edit'))
  const url = 'http://127.0.0.1:' + server.address().port + '/v1/objects/' + key
  const request = (body, token = secret, target = url) =>
    fetch(target, { method: 'PUT', headers: { authorization: 'Bearer ' + token }, body })
  assert.equal((await request('edit', 'wrong')).status, 400)
  assert.equal((await request('other')).status, 400)
  assert.equal((await request('edit', secret, url + '/more')).status, 400)
  assert.equal((await request('edit')).status, 204)
  assert.deepEqual(writes, [key])
})
test('An existing object is usable only after verifying the stored version and bytes', async () => {
  const key = objectKey(randomUUID(), randomUUID(), randomUUID(), sha('edit'))
  const obj = { VersionId: 'original', Body: [Buffer.from('edit')] }
  const s = objectStore(
    {
      async send(command) {
        if (command.input.Body) {
          assert.equal(command.input.IfNoneMatch, '*')
          throw { $metadata: { httpStatusCode: 412 } }
        }
        return obj
      },
    },
    'local',
  )
  await s.put(key, Buffer.from('edit'))
  obj.Body = [Buffer.from('drift')]
  await assert.rejects(s.put(key, Buffer.from('edit')))
  obj.Body = [Buffer.from('edit')]
  obj.VersionId = 'null'
  await assert.rejects(s.get(key))
})

test('Only a distinct restore token can read a versioned object using its exact scoped key', async (t) => {
  const write = 'synthetic-write'.repeat(3)
  const read = 'synthetic-read'.repeat(3)
  const content = Buffer.from('private agent')
  const key = objectKey(randomUUID(), randomUUID(), randomUUID(), sha(content))
  const calls = []
  const objects = {
    get: async (path) => {
      calls.push(path)
      return content
    },
    put: () => calls.push('wrong access'),
  }
  assert.throws(() => storageServer(objects, write, write))
  assert.throws(() => storageServer(objects, write, 'short'))
  for (const token of [undefined, read]) {
    const server = storageServer(objects, write, token).listen(0, '127.0.0.1')
    await once(server, 'listening')
    t.after(() => server.close())
    const url = 'http://127.0.0.1:' + server.address().port + '/v1/objects/' + key
    const request = (value, suffix = '', method = 'GET') =>
      fetch(url + suffix, {
        method,
        headers: { authorization: 'Bearer ' + value },
        body: method === 'PUT' ? content : undefined,
      })
    for (const args of [[write], [read, '', 'PUT'], [read, '?version=2'], [read, '/more']]) {
      assert.equal((await request(...args)).status, 400)
    }
    const response = await request(read)
    if (!token) {
      assert.equal(response.status, 400)
      assert.deepEqual(calls, [])
      continue
    }
    assert.equal(response.status, 200)
    assert.equal(response.headers.get('cache-control'), 'no-store')
    assert.equal(response.headers.get('content-type'), 'application/octet-stream')
    assert.deepEqual(Buffer.from(await response.arrayBuffer()), content)
    assert.deepEqual(calls, [key])
    objects.get = async () => Buffer.from('wrong file')
    const damaged = await request(read)
    assert.equal(damaged.status, 400)
    assert.equal(await damaged.text(), '')
  }
})
