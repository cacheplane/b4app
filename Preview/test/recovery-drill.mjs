// Disposable, local fixture only. Never run against an operator database.
import { strict as assert } from 'node:assert'
import { readFile, realpath, stat } from 'node:fs/promises'
import { basename, dirname } from 'node:path'
import { DeleteObjectCommand, ListObjectVersionsCommand, S3Client } from '@aws-sdk/client-s3'
import pg from 'pg'
import { sha, uuid } from '../common.mjs'
import { operate } from '../local-services.mjs'

async function drill(env) {
  assert.ok(!env.CI && !env.GITHUB_ACTIONS && env.B4_PROJECT_TEST_MODE === 'local-only')
  const dir = await realpath(env.TEST_DIRECTORY)
  assert.ok(basename(dir).startsWith('b4-project-') && ((await stat(dir)).mode & 0o777) === 0o700)
  const file = dir + '/fixture.json'
  assert.equal(env.B4_PROJECT_TEST_FIXTURE, file)
  assert.equal((await stat(file)).mode & 0o777, 0o600)
  const { org, owner, readerToken, readerDevice, workerUrl, hubUrl } = JSON.parse(
    await readFile(file),
  )
  const ids = [org, owner, env.B4_PROJECT_TEST_ID]
  assert.ok(ids.every((id) => uuid.test(id)))
  assert.match(hubUrl, /^http:\/\/127\.0\.0\.1:\d+$/)
  const endpoint = env.B4_PREVIEW_LOCAL_S3
  assert.match(endpoint, /^http:\/\/127\.0\.0\.1:\d+$/)
  const target = /^postgres:\/\/(b4p_[a-f0-9]{32})_worker@127\.0\.0\.1:(\d{5})\/\1$/.exec(workerUrl)
  assert.ok(target && Number(target[2]) >= 54400 && Number(target[2]) < 55400)
  const source = 'b4-local-preview'
  assert.equal(env.B4_PREVIEW_BUCKET, source)
  const client = new S3Client({
    endpoint,
    forcePathStyle: true,
    region: 'us-east-1',
    ignoreConfiguredEndpointUrls: true,
    credentials: { accessKeyId: 'local-test', secretAccessKey: 'local-test' },
  })
  const db = new pg.Client({
    connectionString: 'postgres://postgres@127.0.0.1:' + target[2] + '/' + target[1],
  })
  const options = {
    B4_RECOVERY_PORT: target[2],
    B4_RECOVERY_DB: target[1],
    B4_RECOVERY_USER: 'postgres',
    B4_PREVIEW_LOCAL_S3: endpoint,
    B4_PREVIEW_BUCKET: source,
  }
  const use = (mode, receipt) =>
    operate(mode, ids, options, [Buffer.from(JSON.stringify(receipt ?? {}))])
  const service = {
    snapshot: () => use('snapshot'),
    verify: (proof) => use('verify', proof),
    recover: (proof) => use('recover', proof),
    expire: (old, keep) => use('expire', { old, keep }),
  }
  const get = async (path, status = 200) => {
    const response = await fetch(hubUrl + '/v1/projects/' + ids[2] + '/' + path, {
      redirect: 'error',
      headers: { 'B4-Protocol': '3', authorization: 'Bearer ' + readerToken },
    })
    assert.equal(response.status, status)
    return response.json()
  }
  await db.connect()
  try {
    const cluster = (await db.query('SHOW data_directory')).rows[0].data_directory
    assert.match(basename(dirname(await realpath(cluster))), /^b4hub-test-\d+$/)
    assert.equal((await readFile(dirname(cluster) + '/port', 'utf8')).trim(), target[2])
    const head = await get('writer')
    assert.equal(head.state, 'current')
    assert.equal(head.generation, 9)
    const before = await get('history')
    const latest = await get('revisions/8')
    const oldest = await get('revisions/1')
    assert.equal(Object.keys(latest.blobs).length > 0, true)
    const ledger = () =>
      db.query(
        'SELECT generation, state, receipt FROM b4projects.jobs WHERE org_id=$1 AND owner_id=$2 AND project_id=$3 ORDER BY generation',
        ids,
      )
    const jobs = (await ledger()).rows
    assert.ok(
      jobs.length > 0 && jobs.every(({ state }) => ['removed', 'superseded'].includes(state)),
    )
    const attempts = jobs.flatMap(({ receipt }) => receipt.rollbacks ?? [])
    assert.equal(attempts.length, 1)
    assert.equal(attempts[0].sourceGeneration, '2')
    assert.equal(attempts[0].state, 'removed')
    const proof = await service.snapshot()
    assert.equal((await service.verify(proof)).generation, head.generation)
    await assert.rejects(service.recover(proof)) // no overwrite
    await assert.rejects(service.expire(proof, proof))
    const prefix = ids.join('/') + '/'
    const versions = async () =>
      client.send(new ListObjectVersionsCommand({ Bucket: source, Prefix: prefix }))
    const list = await versions()
    assert.ok(!list.IsTruncated && list.Versions.length >= Object.keys(latest.blobs).length)
    assert.ok(
      list.Versions.every(
        ({ Key }) => Key.startsWith(prefix) && /^[0-9a-f]{64}$/.test(Key.slice(prefix.length)),
      ),
    )
    // A deliberately lost project, including every object version in this fixture's source prefix.
    const lost = await db.query(
      'DELETE FROM b4projects.projects WHERE org_id=$1 AND owner_id=$2 AND project_id=$3 ' +
        'AND writer_id=$4 AND generation=9 AND paused AND NOT preview RETURNING generation',
      [...ids, readerDevice],
    )
    assert.equal(lost.rowCount, 1)
    for (const { Key, VersionId } of list.Versions)
      await client.send(new DeleteObjectCommand({ Bucket: source, Key, VersionId }))
    assert.equal((await versions()).Versions?.length ?? 0, 0)
    await get('writer', 404)
    await assert.rejects(service.recover({ ...proof, digest: sha('wrong archive') }))
    assert.equal((await ledger()).rowCount, 0)
    const restored = await service.recover(proof)
    assert.equal(restored.generation, head.generation + 1)
    assert.equal((await get('writer')).state, 'released')
    assert.deepEqual(await get('history'), before)
    assert.deepEqual(await get('revisions/8'), latest)
    assert.deepEqual(await get('revisions/1'), oldest)
    assert.deepEqual((await ledger()).rows, jobs)
    const second = await service.snapshot()
    await assert.rejects(service.expire(proof, second)) // too recent
    assert.equal((await service.verify(second)).generation, restored.generation)
    console.log(
      'Disaster recovery passed. Restored %d objects, %d saves and %d deployment receipts. Writer released.',
      restored.objects,
      before.revisions.length,
      jobs.length,
    )
  } finally {
    await db.end()
    client.destroy()
  }
}

try {
  await drill(process.env)
} catch (error) {
  // Print only a source line, never a failed assertion containing project data.
  const line = error.stack?.match(/recovery(?:-drill)?\.mjs:\d+:\d+/)?.[0]
  console.error('Local disaster recovery failed at ' + (line ?? 'fixture initialization'))
  process.exitCode = 1
}
