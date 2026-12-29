// Destructive only inside the synthetic EC2 pilot. Keep the loopback rehearsal
// independent. This entry point has no switch for targeting an existing Hub.
import { constants } from 'node:fs'
import { lstat, open } from 'node:fs/promises'
import { S3Client } from '@aws-sdk/client-s3'
import pg from 'pg'
import { bounded, check, required, uuid } from '../common.mjs'
import { configuration, instanceCredentials } from './instance.mjs'
import { drill } from './recovery.mjs'

const region = 'us-east-2'
const port = 54512

async function privateFile(name) {
  const dir = await lstat('/pilot')
  check(dir.isDirectory() && (dir.mode & 0o7777) === 0o700)
  const file = await open('/pilot/' + name, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    const stat = await file.stat()
    check(stat.isFile() && stat.nlink === 1 && (stat.mode & 0o7777) === 0o600)
    check(stat.uid === dir.uid && stat.size > 0 && stat.size <= 16384)
    return JSON.parse(await bounded(file.createReadStream({ autoClose: false }), 16384))
  } finally {
    await file.close()
  }
}

export function target({ project }, fixture, proof) {
  const { org, owner, device, readerDevice, readerToken, token, workerUrl, hubUrl } = fixture
  const ids = [org, owner, project]
  const all = [...ids, device, readerDevice]
  check(all.every((id) => uuid.test(required(id))) && new Set(all).size === all.length)
  check(token !== readerToken && [token, readerToken].every((s) => /^[!-~]{20,4096}$/.test(required(s))))
  check(/^http:\/\/127\.0\.0\.1:[1-9]\d{0,4}$/.test(hubUrl) && new URL(hubUrl).port)
  const match = /^postgres:\/\/(b4p_[a-f0-9]{32})_worker@127\.0\.0\.1:54512\/\1$/.exec(workerUrl)
  check(match && proof.project === project && uuid.test(required(proof.grant)))
  check(['fixture-only', 'private-b4run-us-with-cleanup'].includes(proof.mode))
  const age = Date.now() - Date.parse(proof.confirmedAt)
  check(age >= 0 && age < 3600000)
  return { ids, database: match[1], grant: proof.grant }
}

async function run() {
  check(process.argv.length === 2)
  const config = configuration(process.env)
  const fixture = await privateFile('fixture.json')
  const scope = target(config, fixture, await privateFile('provider-complete.json'))
  const db = new pg.Client({
    host: '127.0.0.1',
    user: 'postgres',
    port,
    database: scope.database,
    ssl: false,
    connectionTimeoutMillis: 5000,
    statement_timeout: 10000,
  })
  db.on('error', () => {}) // Surface failed queries without printing connection details.
  let s3
  try {
    await db.connect()
    const { rows: [cluster] } = await db.query(
      "SELECT current_database() AS name, current_setting('data_directory') AS dir, " +
      "host(inet_server_addr()) AS host, inet_server_port() AS port, current_setting('listen_addresses') AS listen",
    )
    check(cluster.name === scope.database && cluster.dir === '/var/lib/postgresql/b4hub-test-54512/data')
    check(cluster.host === '127.0.0.1' && cluster.listen === '127.0.0.1' && cluster.port === port)
    const marker = await db.query("SELECT pg_read_file('/var/lib/postgresql/b4hub-test-54512/port',0,8) AS port")
    check(marker.rows[0].port.trim() === String(port))
    s3 = new S3Client({
      region,
      credentials: await instanceCredentials(config),
      ignoreConfiguredEndpointUrls: true,
      followRegionRedirects: false,
    })
    const client = {
      send(command) {
        check([config.source, config.vault].includes(command.input.Bucket))
        command.input.ExpectedBucketOwner = config.account
        return s3.send(command, { abortSignal: AbortSignal.timeout(30000) })
      },
    }
    const read = async (path, status = 200, token = fixture.readerToken) => {
      const response = await fetch(fixture.hubUrl + '/v1/projects/' + config.project + '/' + path, {
        redirect: 'error',
        signal: AbortSignal.timeout(65000),
        headers: { 'B4-Protocol': '3', authorization: 'Bearer ' + token },
      })
      check(response.status === status)
      const body = await bounded(response.body, 15 * 1024 * 1024)
      if (status === 200) return JSON.parse(body)
    }
    return await drill({ ...config, ...scope, db, client, fixture, read })
  } finally {
    s3?.destroy()
    await db.end()
  }
}

if (import.meta.main) {
  try {
    console.log(JSON.stringify(await run()))
  } catch (error) {
    const line = error.stack?.match(/recovery(?:-drill)?\.mjs:\d+:\d+/)?.[0]
    console.error('Hosted recovery failed at ' + (line ?? 'preflight') + '. Check both inventories before teardown.')
    process.exitCode = 1
  }
}
