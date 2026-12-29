// Provision and monitor isolated loopback services. This entry point never
// inherits an AWS profile or follows an arbitrary database connection URL.
import {
  CreateBucketCommand,
  ListBucketsCommand,
  PutBucketVersioningCommand,
  PutPublicAccessBlockCommand,
  S3Client,
} from '@aws-sdk/client-s3'
import pg from 'pg'
import { bounded, check, uuid } from './common.mjs'
import { checkStorage, recovery } from './recovery.mjs'

export function localClient(endpoint) {
  check(typeof endpoint === 'string' && /^http:\/\/127\.0\.0\.1:[0-9]{1,5}$/.test(endpoint))
  check(Number(new URL(endpoint).port) > 0)
  return new S3Client({
    region: 'us-east-1',
    endpoint,
    forcePathStyle: true,
    ignoreConfiguredEndpointUrls: true,
    credentials: { accessKeyId: 'local-test', secretAccessKey: 'local-test' },
  })
}

export async function provision(client, buckets) {
  const existing = await client.send(new ListBucketsCommand({}))
  check(!existing.Buckets?.some(({ Name }) => buckets.includes(Name)))
  for (const Bucket of buckets) {
    await client.send(new CreateBucketCommand({ Bucket }))
    await client.send(
      new PutPublicAccessBlockCommand({
        Bucket,
        PublicAccessBlockConfiguration: {
          BlockPublicAcls: true,
          IgnorePublicAcls: true,
          BlockPublicPolicy: true,
          RestrictPublicBuckets: true,
        },
      }),
    )
    await client.send(
      new PutBucketVersioningCommand({ Bucket, VersioningConfiguration: { Status: 'Enabled' } }),
    )
    await checkStorage(client, Bucket)
  }
}

export async function operate(operation, ids, env, input) {
  const source = env.B4_PREVIEW_BUCKET
  check(typeof source === 'string' && /^b4-local-[a-z0-9-]{1,42}[a-z0-9]$/.test(source))
  const vault = source + '-vault'
  const client = localClient(env.B4_PREVIEW_LOCAL_S3)
  try {
    if (operation === 'init' || operation === 'audit') {
      check(!ids.length)
      if (operation === 'init') await provision(client, [source, vault])
      await checkStorage(client, source)
      await checkStorage(client, vault)
      return { versioning: true, publicAccessBlocked: true, buckets: 2 }
    }
    check(ids.length === 3 && ids.every((id) => uuid.test(id)))
    check(['snapshot', 'verify', 'recover', 'expire'].includes(operation))
    const dbRequired = operation === 'snapshot' || operation === 'recover'
    let db
    if (dbRequired) {
      check(/^b4[a-z0-9_]{1,60}$/.test(env.B4_RECOVERY_DB ?? ''))
      check(/^[a-z_][a-z_0-9]{0,62}$/.test(env.B4_RECOVERY_USER ?? ''))
      const port = Number(env.B4_RECOVERY_PORT)
      check(Number.isInteger(port) && port > 0 && port < 65536)
      db = new pg.Client({
        host: '127.0.0.1',
        port,
        user: env.B4_RECOVERY_USER,
        database: env.B4_RECOVERY_DB,
        password: env.B4_RECOVERY_PASSWORD || '',
        ssl: false,
        connectionTimeoutMillis: 5000,
        statement_timeout: 15000,
      })
      await db.connect()
    }
    try {
      const service = recovery({ db, client, source, vault, ids })
      if (operation === 'snapshot') return await service.snapshot()
      const receipt = JSON.parse(await bounded(input, 4096))
      if (operation === 'expire') {
        await service.expire(receipt.old, receipt.keep)
        return { expired: true }
      }
      return await service[operation](receipt)
    } finally {
      if (db) await db.end()
    }
  } finally {
    client.destroy()
  }
}

if (import.meta.main) {
  try {
    const [, , operation, ...ids] = process.argv
    const result = await operate(operation, ids, process.env, process.stdin)
    console.log(JSON.stringify(result))
  } catch {
    console.error(
      'Local service check refused. Check loopback settings, database, private buckets and receipt.',
    )
    process.exitCode = 1
  }
}
