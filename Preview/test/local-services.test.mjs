import { once } from 'node:events'
import { randomUUID } from 'node:crypto'
import { strict as assert } from 'node:assert'
import { test } from 'node:test'
import { localClient, operate, provision } from '../local-services.mjs'
import { storageServer } from '../storage.mjs'
import { objectKey, sha } from '../common.mjs'

test('Local service operations require explicit loopback settings', async () => {
  for (const endpoint of [
    undefined,
    '',
    'http://example.test:5000',
    'http://127.0.0.1:8080@elsewhere',
    'http://127.0.0.1:0',
  ]) {
    assert.throws(() => localClient(endpoint))
  }
  const settings = {
    B4_PREVIEW_LOCAL_S3: 'http://127.0.0.1:5000',
    B4_PREVIEW_BUCKET: 'b4-local-test',
  }
  const ids = [randomUUID(), randomUUID(), randomUUID()]
  await assert.rejects(operate('snapshot', ids, { ...settings, B4_RECOVERY_DB: 'hosted' }))
  await assert.rejects(
    operate('recover', ids, {
      ...settings,
      B4_RECOVERY_DB: 'b4local',
      B4_RECOVERY_PORT: 'https://outside',
    }),
  )
  await assert.rejects(operate('init', [], { ...settings, B4_PREVIEW_BUCKET: 'production' }))
})

test('Provisioning never adopts an existing source or vault bucket', async () => {
  const client = {
    send: async (request) => {
      assert.equal(request.constructor.name, 'ListBucketsCommand')
      return { Buckets: [{ Name: 'old' }] }
    },
  }
  await assert.rejects(provision(client, ['new', 'old']), /Preview check refused/)
})

test('Storage reports only anonymous aggregate access counts', async (t) => {
  const write = randomUUID(),
    read = randomUUID()
  const data = Buffer.from('private')
  const reports = []
  const server = storageServer(
    { get: async () => data, put: async () => {} },
    write,
    read,
    (totals) => reports.push(totals),
  ).listen(0, '127.0.0.1')
  t.after(() => server.close())
  await once(server, 'listening')
  const url =
    'http://127.0.0.1:' +
    server.address().port +
    '/v1/objects/' +
    objectKey(randomUUID(), randomUUID(), randomUUID(), sha(data))
  for (const [method, key, status] of [
    ['GET', write, 400],
    ['GET', read, 200],
    ['PUT', write, 204],
  ]) {
    const response = await fetch(url, {
      method,
      headers: { authorization: 'Bearer ' + key },
      body: method === 'PUT' ? data : undefined,
    })
    await response.arrayBuffer()
    assert.equal(response.status, status)
  }
  assert.deepEqual(reports, [
    { read: 0, write: 0, refused: 1, busy: 0 },
    { read: 1, write: 0, refused: 1, busy: 0 },
    { read: 1, write: 1, refused: 1, busy: 0 },
  ])
})
