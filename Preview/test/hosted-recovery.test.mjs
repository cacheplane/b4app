import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { DeleteObjectCommand, ListObjectVersionsCommand } from '@aws-sdk/client-s3'
import { sha } from '../common.mjs'
import { ACCOUNT, configuration, instanceCredentials } from '../hosted/instance.mjs'
import { target } from '../hosted/recovery-drill.mjs'
import { checkedVersions, confirmCleanup, eraseVersions, removeFixture } from '../hosted/recovery.mjs'

const env = {
  AWS_REGION: 'us-east-2',
  B4_HOSTED_PILOT: 'isolated',
  B4_HOSTED_ACCOUNT_ID: ACCOUNT,
  B4_PREVIEW_BUCKET: 'b4-preview-abc012345678-data',
  B4_PROJECT_TEST_ID: randomUUID(),
  TEST_DIRECTORY: '/pilot',
}
const database = 'b4p_' + 'ab'.repeat(16)
const fixture = {
  org: randomUUID(),
  owner: randomUUID(),
  device: randomUUID(),
  readerDevice: randomUUID(),
  readerToken: 'synthetic-reader'.repeat(3),
  token: 'synthetic-writer'.repeat(3),
  workerUrl: 'postgres://' + database + '_worker@127.0.0.1:54512/' + database,
  hubUrl: 'http://127.0.0.1:8081',
}
const config = configuration(env)
const ids = [fixture.org, fixture.owner, env.B4_PROJECT_TEST_ID]
const proof = {
  mode: 'fixture-only',
  project: ids[2],
  grant: randomUUID(),
  confirmedAt: new Date().toISOString(),
}

test('Hosted recovery refuses local gates, ambient credentials, unexpected buckets and endpoints', () => {
  assert.equal(config.vault, 'b4-preview-abc012345678-vault')
  assert.equal(target(config, fixture, proof).database, database)
  for (const override of [
    { AWS_REGION: 'us-east-1' },
    { B4_HOSTED_ACCOUNT_ID: '999999999999' },
    { B4_HOSTED_PILOT: '' },
    { TEST_DIRECTORY: '/tmp' },
    { CI: '' },
    { GITHUB_ACTIONS: 'true' },
    { B4_PROJECT_TEST_MODE: 'local-only' },
    { B4_PREVIEW_LOCAL_S3: 'http://127.0.0.1:5000' },
    { B4_PREVIEW_BUCKET: 'production-data' },
    { B4_PREVIEW_BUCKET: 'b4-preview-abc01234567z-data' },
    { AWS_ENDPOINT_URL_S3: 'http://127.0.0.1:5000' },
    { AWS_PROFILE: 'example' },
    { AWS_ACCESS_KEY_ID: 'dummy' },
    { AWS_EC2_METADATA_SERVICE_ENDPOINT: 'https://example.invalid' },
    { LANGSMITH_API_KEY: 'dummy' },
    { PGHOST: 'db.example.invalid' },
    { HTTPS_PROXY: 'http://localhost:9090' },
  ]) assert.throws(() => configuration({ ...env, ...override }))
  for (const change of [
    { owner: 'bad' },
    { hubUrl: 'http://127.0.0.1:8081@example.invalid' },
    { readerDevice: fixture.device },
    { workerUrl: fixture.workerUrl.replace('54512', '54513') },
    { workerUrl: fixture.workerUrl.replace('127.0.0.1', 'example.invalid') },
    { workerUrl: fixture.workerUrl + '?host=example.invalid' },
    { workerUrl: fixture.workerUrl.replace(database, 'b4p_' + 'ff'.repeat(16)) },
  ]) assert.throws(() => target(config, { ...fixture, ...change }, proof))
  for (const change of [
    { project: randomUUID() },
    { mode: 'failed' },
    { confirmedAt: '2020-01-01' },
    { grant: 'missing' },
  ]) assert.throws(() => target(config, fixture, { ...proof, ...change }))
})

test('Recovery only accepts IMDSv2 credentials for this pilot account, region and role', async () => {
  const identity = { accountId: config.account, region: 'us-east-2' }
  const credential = {
    Code: 'Success',
    AccessKeyId: 'test-only',
    SecretAccessKey: 'test-only',
    Token: 'test-only',
    Expiration: new Date(Date.now() + 3600000).toISOString(),
  }
  function metadata(document, role) {
    return async (url, options) => {
      assert.equal(options.redirect, 'error')
      const base = 'http://169.254.169.254/latest/'
      if (url === base + 'api/token') {
        assert.equal(options.method, 'PUT')
        return new Response('test-imds-token')
      }
      assert.equal(options.headers['X-aws-ec2-metadata-token'], 'test-imds-token')
      if (url === base + 'dynamic/instance-identity/document') return Response.json(document)
      const path = base + 'meta-data/iam/security-credentials/'
      if (url === path) return new Response(role + '\n')
      assert.equal(url, path + config.role)
      return Response.json(credential)
    }
  }
  assert.equal((await instanceCredentials(config, metadata(identity, config.role))).sessionToken, 'test-only')
  await assert.rejects(instanceCredentials(config, metadata(identity, 'outside-pilot')))
  for (const change of [{ accountId: '999999999999' }, { region: 'us-west-2' }])
    await assert.rejects(instanceCredentials(config, metadata({ ...identity, ...change }, config.role)))
})

function settled() {
  const removed = (generation) => ({
    generation,
    state: 'removed',
    receipt: {
      grant: proof.grant,
      workspace: fixture.org,
      id: randomUUID(),
      revision: randomUUID(),
      intent: 'remove',
      reservation: { cents: 20 },
      stage: sha('build'),
      graphs: ['test'],
      assistants: [randomUUID()],
    },
  })
  const latest = removed('4')
  latest.receipt.rollbacks = [
    { ...removed('4'), requestId: randomUUID(), sourceGeneration: '2' },
  ]
  return [removed('2'), { generation: '3', state: 'superseded', receipt: {} }, latest]
}

test('Deployment evidence must include all three confirmed removals before any data loss', () => {
  confirmCleanup(settled(), proof.grant)
  for (const edit of [
    (j) => (j[0].state = 'submitting'),
    (j) => (j[1].receipt = { name: 'uncertain' }),
    (j) => (j[2].state = 'unconfirmed'),
    (j) => (j[2].receipt.grant = randomUUID()),
    (j) => (j[2].receipt.workspace = randomUUID()),
    (j) => (j[2].receipt.rollbacks[0].state = 'removing'),
    (j) => (j[2].receipt.rollbacks[0].receipt.id = j[0].receipt.id),
    (j) => delete j[0].receipt.reservation,
    (j) => delete j[2].receipt.rollbacks,
    (j) => j.push(j[0]),
  ]) {
    const jobs = settled()
    edit(jobs)
    assert.throws(() => confirmCleanup(jobs, proof.grant))
  }
})

test('Erasure is pinned to the complete, preflighted set of versions from this project', async () => {
  const prefix = ids.join('/') + '/'
  const digest = sha('private fixture')
  const version = { Key: prefix + digest, VersionId: 'v1', IsLatest: true }
  const valid = { IsTruncated: false, Versions: [version] }
  const expected = new Map([[digest, 'v1']])
  const deleted = []
  let result = valid
  const client = {
    async send(command) {
      const input = command.input
      assert.equal(input.Bucket, config.source)
      if (command instanceof ListObjectVersionsCommand) {
        assert.equal(input.Prefix, prefix)
        return result
      }
      assert.ok(command instanceof DeleteObjectCommand)
      deleted.push(input)
      result = { IsTruncated: false }
    },
  }
  const list = () => checkedVersions(client, config.source, ids, expected)
  const versions = await list()
  for (const change of [
    { IsTruncated: true },
    { DeleteMarkers: [version] },
    { Versions: [] },
    { Versions: [version, version] },
    { Versions: [{ ...version, Key: prefix + sha('foreign') }] },
    { Versions: [{ ...version, Key: randomUUID() + version.Key.slice(36) }] },
    { Versions: [{ ...version, VersionId: 'v2' }] },
    { Versions: [{ ...version, VersionId: 'null' }] },
    { Versions: [{ ...version, IsLatest: false }] },
  ]) {
    result = { ...valid, ...change }
    await assert.rejects(list())
    await assert.rejects(eraseVersions(client, config.source, ids, versions))
  }
  assert.deepEqual(deleted, [])
  result = valid
  await eraseVersions(client, config.source, ids, versions)
  assert.deepEqual(deleted, [{ Bucket: config.source, Key: version.Key, VersionId: 'v1' }])
})

test('A failed account cascade rolls back and never commits partial device or account deletion', async () => {
  const queries = []
  const db = {
    async query(sql) {
      queries.push(sql)
      if (sql.startsWith('SELECT 1 FROM public.orgs')) return { rowCount: 1 }
      return { rowCount: sql.startsWith('SELECT 1 FROM b4projects.jobs') ? 1 :
        sql.startsWith('SELECT') ? 0 : 2 }
    },
  }
  await assert.rejects(removeFixture(db, ids, fixture))
  assert.equal(queries[0], 'BEGIN')
  assert.ok(queries.some((sql) => sql.startsWith('DELETE FROM public.devices')))
  assert.equal(queries.at(-1), 'ROLLBACK')
  assert.ok(!queries.includes('COMMIT'))
})
