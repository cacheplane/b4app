// Only the hosted drill calls this sequence. It has no arbitrary project
// deletion mode. Check the fixture identities and provider evidence first.
import { isDeepStrictEqual } from 'node:util'
import {
  DeleteObjectCommand,
  GetBucketLocationCommand,
  ListObjectVersionsCommand,
} from '@aws-sdk/client-s3'
import { check, hex, sha, uuid } from '../common.mjs'
import { recovery } from '../recovery.mjs'
import { verified } from '../rollback.mjs'

const where = 'org_id=$1 AND owner_id=$2 AND project_id=$3'
const same = (left, right) => check(isDeepStrictEqual(left, right))

export function confirmCleanup(jobs, grant) {
  same(jobs.map((job) => job.generation), ['2', '3', '4'])
  const [first, skipped, latest] = jobs
  check(skipped.state === 'superseded')
  same(skipped.receipt, {})
  const attempts = latest.receipt.rollbacks
  check(!first.receipt.rollbacks && Array.isArray(attempts) && attempts.length === 1)
  const [rollback] = attempts
  check(rollback.sourceGeneration === '2' && !rollback.receipt.rollbacks)
  const servers = new Set()
  for (const { state, receipt } of [first, latest, rollback]) {
    check(state === 'removed' && receipt.intent === 'remove' && verified(receipt))
    check(receipt.grant === grant && receipt.workspace === first.receipt.workspace)
    check(uuid.test(receipt.workspace) && !servers.has(receipt.id))
    servers.add(receipt.id)
    check(Number.isSafeInteger(receipt.reservation?.cents) && receipt.reservation.cents > 0)
  }
}

// One small immutable object per digest and one version per checkpoint.
// Unexpected versions, markers, pagination or stale receipts require review.
export async function checkedVersions(client, Bucket, ids, expected) {
  check(ids.length === 3 && ids.every((id) => uuid.test(id)))
  const Prefix = ids.join('/') + '/'
  const list = await client.send(new ListObjectVersionsCommand({ Bucket, Prefix }))
  check(list.IsTruncated === false && !list.DeleteMarkers?.length)
  const versions = new Map()
  for (const { Key, VersionId, IsLatest } of list.Versions ?? []) {
    const key = Key.slice(Prefix.length)
    check(Key.startsWith(Prefix) && (hex.test(key) || uuid.test(key)))
    check(IsLatest && typeof VersionId === 'string' && VersionId && VersionId !== 'null')
    check(expected.has(key) && !versions.has(key))
    check(expected.get(key) === null || expected.get(key) === VersionId)
    versions.set(key, VersionId)
  }
  check(versions.size === expected.size)
  return versions
}

export async function eraseVersions(client, Bucket, ids, versions) {
  const pinned = await checkedVersions(client, Bucket, ids, versions)
  for (const [key, VersionId] of pinned) {
    const Key = ids.join('/') + '/' + key
    await client.send(new DeleteObjectCommand({ Bucket, Key, VersionId }))
  }
  await checkedVersions(client, Bucket, ids, new Map())
}

async function assertFixture(db, ids, fixture, released) {
  // These are the two Mac sessions and seed values of hub/examples/fixture.rs.
  const found = await db.query(
    "SELECT 1 FROM public.orgs o JOIN public.users u ON u.org_id=o.id " +
      "WHERE o.id=$1 AND u.id=$2 AND o.slug='local' AND o.name='Fixture' AND NOT o.personal " +
      "AND u.username='tester' AND u.email='test@example.test' AND u.deleted_at IS NULL " +
      'AND (SELECT count(*) FROM public.orgs)=1 AND (SELECT count(*) FROM public.users)=1 ' +
      'AND (SELECT count(*) FROM public.devices)=2 AND (SELECT count(*) FROM b4projects.projects)=1 ' +
      "AND (SELECT count(*) FROM public.devices WHERE org_id=$1 AND user_id=$2 AND platform='macos' " +
      "AND revoked_at IS NULL AND ((id=$4 AND name='Test Mac') OR (id=$5 AND name='Reader Mac')))=2 " +
      'AND EXISTS (SELECT 1 FROM b4projects.projects WHERE ' + where +
      " AND writer_id=$5 AND writer_generation=7 AND generation=$6 AND writer_released=$7 " +
      "AND paused AND NOT preview AND preview_state='disabled')",
    [...ids, fixture.device, fixture.readerDevice, released ? 10 : 9, released],
  )
  check(found.rowCount === 1)
}

async function absent(db, ids) {
  for (const table of ['projects', 'revisions', 'receipts', 'jobs']) {
    const result = await db.query('SELECT 1 FROM b4projects.' + table + ' WHERE ' + where, ids)
    check(result.rowCount === 0)
  }
}

export async function removeFixture(db, ids, fixture) {
  const [org, owner] = ids
  const devices = [fixture.device, fixture.readerDevice]
  async function remove(sql, args, count) {
    check((await db.query('DELETE FROM public.' + sql, args)).rowCount === count)
  }
  await db.query('BEGIN')
  try {
    // No new project can acquire a cascading device FK during this check.
    await db.query('LOCK TABLE b4projects.projects IN SHARE ROW EXCLUSIVE MODE NOWAIT')
    await assertFixture(db, ids, fixture, true)
    await remove('enrollment_codes WHERE org_id=$1 AND user_id=$2 AND used_at IS NOT NULL', [org, owner], 2)
    await remove('device_tokens WHERE org_id=$1 AND device_id=ANY($2::uuid[])', [org, devices], 2)
    await remove('devices WHERE org_id=$1 AND user_id=$2 AND id=ANY($3::uuid[])', [org, owner, devices], 2)
    await absent(db, ids) // Requires actual device -> project -> receipts and jobs cascades.
    await remove("users WHERE org_id=$1 AND id=$2 AND username='tester'", [org, owner], 1)
    await remove("orgs WHERE id=$1 AND slug='local' AND NOT personal", [org], 1)
    await db.query('COMMIT')
  } catch (error) {
    await db.query('ROLLBACK')
    throw error
  }
}

async function refused(operation) {
  try {
    await operation()
  } catch (error) {
    check(error.message === 'Preview check refused')
    return
  }
  throw Error('Unexpected success')
}

export async function drill({ db, client, ids, source, vault, fixture, grant, read }) {
  const options = { db, client, ids, source, vault }
  const service = recovery(options)
  const ledger = async () =>
    (await db.query('SELECT generation,state,receipt FROM b4projects.jobs WHERE ' + where + ' ORDER BY generation', ids)).rows
  const head = await read('writer')
  check(head.state === 'current' && head.generation === 9 && head.savedGeneration === 8)
  // Hold the worker and writer session locks until the connection closes.
  // History and downloads do not take the companion's exclusive writer lock.
  for (const key of [ids.join('/'), 'b4projects:' + ids.join(':')]) {
    const lock = await db.query('SELECT pg_try_advisory_lock(hashtextextended($1,0)) AS ok', [key])
    check(lock.rows[0].ok)
  }
  await assertFixture(db, ids, fixture, false)
  const jobs = await ledger()
  confirmCleanup(jobs, grant)
  for (const Bucket of [source, vault]) {
    const result = await client.send(new GetBucketLocationCommand({ Bucket }))
    check(result.LocationConstraint === 'us-east-2')
  }
  await service.audit()
  await checkedVersions(client, vault, ids, new Map())
  const history = await read('history')
  same(history.revisions.map(({ generation }) => generation), [8, 4, 3, 2, 1])
  check(history.nextBefore === null)
  const copies = new Map()
  const digests = new Map()
  for (const { generation } of history.revisions) {
    const path = 'revisions/' + generation
    const copy = await read(path)
    check(copy.generation === generation && Object.keys(copy.blobs).length > 0)
    copies.set(path, copy)
    for (const digest of Object.keys(copy.blobs)) {
      check(hex.test(digest))
      digests.set(digest, null)
    }
  }
  const originals = await checkedVersions(client, source, ids, digests)
  const proof = await service.snapshot()
  check((await service.verify(proof)).generation === 9)
  await refused(() => service.recover(proof)) // Existing project cannot be overwritten.
  await checkedVersions(client, vault, ids, new Map([[proof.id, proof.version]]))
  same(await ledger(), jobs)
  const lost = await db.query(
    'DELETE FROM b4projects.projects WHERE ' + where +
      " AND generation=9 AND writer_id=$4 AND NOT writer_released AND paused AND NOT preview AND preview_state='disabled'",
    [...ids, fixture.readerDevice],
  )
  check(lost.rowCount === 1)
  await absent(db, ids)
  await eraseVersions(client, source, ids, originals)
  await read('history', 404)
  await refused(() => service.recover({ ...proof, digest: sha('invalid archive') }))

  // Interrupt a real restore after writing the objects, before publishing
  // any SQL rows. Retry must find identical bytes and one version per file.
  const interrupt = new Error('Interrupted before commit')
  const interrupted = recovery({
    ...options,
    db: {
      query(sql, args) {
        if (sql.startsWith('INSERT INTO b4projects.jobs ')) throw interrupt
        return db.query(sql, args)
      },
    },
  })
  await interrupted.recover(proof).then(
    () => { throw Error('Expected an interrupted restore') },
    (error) => check(error === interrupt),
  )
  await absent(db, ids)
  const rewritten = await checkedVersions(client, source, ids, digests)
  const restored = await service.recover(proof)
  check(restored.generation === 10 && restored.objects === digests.size && restored.state === 'released')
  await assertFixture(db, ids, fixture, true)
  same(await ledger(), jobs)
  same(await read('history'), history)
  for (const [path, original] of copies) same(await read(path), original)

  const newer = await service.snapshot()
  check((await service.verify(newer)).generation === 10)
  await refused(() => service.expire(proof, newer)) // 30-day retention still applies.
  const archives = new Map([[proof.id, proof.version], [newer.id, newer.version]])
  await checkedVersions(client, source, ids, rewritten)
  await checkedVersions(client, vault, ids, archives)

  // The synthetic account's explicit erasure supersedes routine retention.
  await removeFixture(db, ids, fixture)
  for (const token of [fixture.token, fixture.readerToken]) await read('history', 401, token)
  await refused(() => service.recover(newer)) // A trusted checkpoint cannot revive a deleted account.
  await absent(db, ids)
  await eraseVersions(client, source, ids, rewritten)
  await eraseVersions(client, vault, ids, archives)
  return {
    restoredObjects: restored.objects,
    savedRevisions: copies.size,
    deploymentsRemoved: 3,
    writerReleased: true,
    interruptedRestoreRetried: true,
    earlyExpiryRefused: true,
    deletedAccount: true,
    remainingVersions: 0,
  }
}
