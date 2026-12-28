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
