// The companion gets a separate, optional read credential for restores.
// The worker still uses its own read-only credentials for isolated builds.
import { createServer } from 'node:http'
import { timingSafeEqual } from 'node:crypto'
import {
  GetBucketVersioningCommand,
  GetObjectCommand,
  PutObjectCommand,
  S3Client,
} from '@aws-sdk/client-s3'
import { bounded, check, objectKey, required, sha } from './common.mjs'

const maxBytes = 2 * 1024 * 1024
export function objectStore(client, bucket) {
  async function get(key) {
    const result = await client.send(new GetObjectCommand({ Bucket: bucket, Key: key }))
    const data = await bounded(result.Body, maxBytes)
    check(result.VersionId && result.VersionId !== 'null' && key.endsWith('/' + sha(data)))
    return data
  }
  return {
    get,
    async put(key, data) {
      const digest = sha(data)
      check(data.length <= maxBytes && key.endsWith('/' + digest))
      try {
        const result = await client.send(
          new PutObjectCommand({
            Bucket: bucket,
            Key: key,
            Body: data,
            IfNoneMatch: '*',
            ChecksumSHA256: Buffer.from(digest, 'hex').toString('base64'),
            ServerSideEncryption: 'AES256',
          }),
        )
        check(result.VersionId && result.VersionId !== 'null')
      } catch (error) {
        if (error?.$metadata?.httpStatusCode !== 412) throw error
        // A previous attempt may have uploaded this before a failed DB commit.
        check((await get(key)).equals(data))
      }
    },
  }
}
export async function connectObjects(env = process.env, credentials) {
  const bucket = required(env.B4_PREVIEW_BUCKET)
  const config = { region: required(env.AWS_REGION), ignoreConfiguredEndpointUrls: true }
  if (credentials) config.credentials = credentials
  if (env.B4_PREVIEW_LOCAL_S3) {
    check(!credentials)
    check(/^http:\/\/127\.0\.0\.1:\d+$/.test(env.B4_PREVIEW_LOCAL_S3))
    Object.assign(config, {
      endpoint: env.B4_PREVIEW_LOCAL_S3,
      forcePathStyle: true,
      credentials: { accessKeyId: 'local-test', secretAccessKey: 'local-test' },
    })
  }
  const client = new S3Client(config)
  const versioning = await client.send(new GetBucketVersioningCommand({ Bucket: bucket }))
  check(versioning.Status === 'Enabled')
  return objectStore(client, bucket)
}
function credential(value) {
  check(/^[!-~]{32,4096}$/.test(required(value)))
  return Buffer.from('Bearer ' + value)
}

// Emit only aggregate counts. No object key, source path, credentials or request bodies.
export function storageServer(store, token, restoreToken, audit = () => {}) {
  const totals = { read: 0, write: 0, refused: 0, busy: 0 }
  function record(event) {
    totals[event]++
    audit({ ...totals })
  }
  const write = credential(token)
  const read = restoreToken === undefined ? null : credential(restoreToken)
  check(restoreToken !== token)
  let active = 0
  const server = createServer(async (req, res) => {
    if (active >= 8) {
      record('busy')
      return res.writeHead(503).end()
    }
    active++
    try {
      res.setHeader('Cache-Control', 'no-store')
      const expected = req.method === 'PUT' ? write : req.method === 'GET' ? read : null
      check(expected && req.url.startsWith('/v1/objects/'))
      const given = Buffer.from(req.headers.authorization || '')
      check(given.length === expected.length && timingSafeEqual(given, expected))
      const parts = req.url.slice('/v1/objects/'.length).split('/')
      check(parts.length === 4)
      const key = objectKey(...parts)
      if (req.method === 'GET') {
        const bytes = await store.get(key)
        check(bytes.length <= maxBytes && sha(bytes) === parts[3])
        record('read')
        res.writeHead(200, {
          'Content-Type': 'application/octet-stream',
          'Content-Length': bytes.length,
        })
        res.end(bytes)
        return
      }
      const data = await bounded(req, maxBytes)
      check(parts[3] === sha(data))
      await store.put(key, data)
      record('write')
      res.writeHead(204).end()
    } catch {
      record('refused')
      res.writeHead(400).end()
    } finally {
      active--
    }
  })
  server.requestTimeout = 30000
  return server
}
if (import.meta.main) {
  try {
    const store = await connectObjects()
    storageServer(
      store,
      process.env.B4HUB_PROJECT_STORAGE_TOKEN,
      process.env.B4HUB_PROJECT_RESTORE_TOKEN,
      (counts) => console.log(JSON.stringify({ storage: counts })),
    ).listen(Number(process.env.B4_PREVIEW_STORAGE_PORT || 8082), '127.0.0.1')
  } catch {
    console.error(
      'Cannot start project storage. Check private versioned bucket and credential settings.',
    )
    process.exitCode = 1
  }
}
