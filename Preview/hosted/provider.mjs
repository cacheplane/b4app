// Opt-in only. Run beside the disposable Hub fixture on its private host.
import { randomBytes, randomUUID } from 'node:crypto'
import { constants } from 'node:fs'
import { open, readFile, realpath, stat, writeFile } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { isDeepStrictEqual } from 'node:util'
import { bounded, check, hex, required, uuid } from '../common.mjs'
import { validateGrant } from '../control.mjs'
import { controlCredential } from '../credentials.mjs'
import { withLedger } from '../db.mjs'
import { attempts } from '../rollback.mjs'
import { run } from '../worker.mjs'
import { configuration, instanceCredentials } from './instance.mjs'
import { confirmCleanup } from './recovery.mjs'
import { fixtureProvider } from './provider-fixture.mjs'
import { entry, exercise, interruptedRead } from './provider-flow.mjs'
import { inventory } from './provider-inventory.mjs'

const live = 'private-b4run-us-with-cleanup'
const baseline = '5ce3972a2ac6cf78192165f5a0d02de45ab0f32b908c08f0ecf4c0f228cf2c80'
const reportPath = fileURLToPath(new URL('../example/package/report.json', import.meta.url))
const exclusive = { flag: 'wx', mode: 0o600 }
const secret = () => randomBytes(32).toString('hex')

async function privateFile(path) {
  check((await realpath(path)) === path)
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  try {
    const info = await file.stat()
    check(info.isFile() && info.nlink === 1 && info.uid === process.geteuid())
    check((info.mode & 0o7777) === 0o600 && info.size < 8192)
    return await file.readFile('utf8')
  } finally {
    await file.close()
  }
}

export function gate(command, env) {
  const mode = env.B4_HOSTED_PROVIDER
  const { B4_PREVIEW_LANGSMITH_KEY_FILE: path, ...host } = env
  const instance = configuration(host)
  check(env.B4_PROJECT_TEST_FIXTURE === '/pilot/fixture.json')
  check(command === 'run' || (command === 'cleanup' && mode === live))
  if (mode === live) {
    required(path)
    check(uuid.test(env.B4_HOSTED_WORKSPACE))
  } else {
    check(mode === 'fixture-only' && env.B4_HOSTED_WORKSPACE === undefined)
    check(path === undefined)
  }
  return { mode, instance }
}

export function validateFixture({ org, owner, device, token, readerDevice, readerToken, workerUrl, hubUrl }) {
  const ids = [org, owner, device, readerDevice]
  check(ids.every((s) => uuid.test(required(s))) && new Set(ids).size === ids.length)
  check(token !== readerToken && [token, readerToken].every((s) => /^[!-~]{20,4096}$/.test(required(s))))
  check(/^http:\/\/127\.0\.0\.1:[1-9]\d{0,4}$/.test(hubUrl) && new URL(hubUrl).port)
  check(/^postgres:\/\/(b4p_[a-f0-9]{32})_worker@127\.0\.0\.1:54512\/\1$/.test(workerUrl))
}

function hubClient({ hubUrl, token }, project, expiresAt) {
  return async (operation, body, waitingUntil) => {
    const remaining = Math.min(Date.parse(expiresAt), waitingUntil ?? Infinity) - Date.now()
    check(remaining > 0)
    const response = await fetch(hubUrl + '/v1/projects/' + project + '/' + operation, {
      method: body ? 'POST' : 'GET',
      redirect: 'error',
      signal: AbortSignal.timeout(Math.min(30000, remaining)),
      headers: {
        Authorization: 'Bearer ' + token, 'B4-Protocol': '3', 'Content-Type': 'application/json',
      },
      body: JSON.stringify(body),
    })
    if (waitingUntil && operation === 'status' && response.status === 404) {
      await response.body?.cancel()
      return undefined
    }
    check(response.status === 200)
    return JSON.parse((await bounded(response.body, 256 * 1024)).toString())
  }
}

// Only the initial authenticated read may see an absent project. Require two
// stable observations, then let exercise recheck the exact approved digest.
export async function waitForMac(fixture, grant, phase, delay = sleep) {
  phase('waiting')
  const hub = hubClient(fixture, grant.project, grant.expiresAt)
  const until = Math.min(Date.now() + 6 * 60000, Date.parse(grant.expiresAt))
  let queued
  while (Date.now() < until) {
    const head = await hub('status', undefined, until)
    const remaining = until - Date.now()
    check(remaining > 0)
    if (head?.generation === 2) {
      check(head.previewState === 'queued' && hex.test(required(head.treeSha256)))
      if (queued) {
        check(queued === head.treeSha256)
        return hub
      }
      queued = head.treeSha256
    } else {
      check(!queued && (head === undefined || (head?.generation === 1 && head.previewState === 'disabled')))
    }
    await delay(Math.min(2000, remaining))
  }
  throw Error('Mac edit timeout')
}

// Retire every known target even if another attempt has an ambiguous write.
// The worker checks the exact grant, private identity and revision at removal.
export async function cleanup(invoke, jobs, catalog) {
  const status = await invoke('status')
  let complete = true
  for (const row of status) {
    if (!row.server || row.state === 'removed') continue
    try {
      check((await invoke('remove', row.requestId ?? row.generation)) === 'removed')
    } catch {
      complete = false
    }
  }
  const after = await invoke('budget')
  check(complete && after.outstandingServers === 0 && after.unconfirmed === 0)
  const removed = (await jobs()).filter((j) => j.state === 'removed').map((j) => j.receipt)
  const companions = await catalog.cleanup(removed)
  return { servers: removed.length, companions }
}

// A failed final inventory can be resolved after the operator checks the
// remaining projects. A cleanup alone must never certify a partial exercise.
export async function confirmTrial(dir, stamp, history) {
  let marker
  try {
    marker = await privateFile(join(dir, 'provider-exercised.json'))
  } catch (error) {
    if (error.code === 'ENOENT') return false
    throw error
  }
  check(isDeepStrictEqual(JSON.parse(marker), stamp))
  confirmCleanup((await history()).reverse(), stamp.grant)
  const path = join(dir, 'provider-complete.json')
  try {
    await writeFile(path, JSON.stringify({ ...stamp, confirmedAt: new Date().toISOString() }), exclusive)
  } catch (error) {
    if (error.code !== 'EEXIST') throw error
    const { confirmedAt, ...old } = JSON.parse(await privateFile(path))
    check(Number.isFinite(Date.parse(confirmedAt)) && isDeepStrictEqual(old, stamp))
  }
  return true
}

export async function main(command, env, phase) {
  const deadline = new Date(Date.now() + 45 * 60000).toISOString()
  const { mode, instance } = gate(command, env)
  const fixturePath = required(env.B4_PROJECT_TEST_FIXTURE)
  const dir = dirname(fixturePath)
  const info = await stat(dir)
  check((info.mode & 0o7777) === 0o700 && info.uid === process.geteuid())
  const fixture = JSON.parse(await privateFile(fixturePath))
  validateFixture(fixture)
  const { org, owner, workerUrl } = fixture
  const project = instance.project
  const workspace = mode === live ? env.B4_HOSTED_WORKSPACE : randomUUID()
  const grantPath = join(dir, 'provider-grant.json')
  const seedPath = join(dir, 'provider-seed')
  const cleanupOnly = command === 'cleanup'
  const saved = cleanupOnly ? JSON.parse(await privateFile(grantPath)) : null
  const grant = {
    id: saved?.id ?? randomUUID(),
    org, owner, project, workspace, baseline,
    image: env.B4_PREVIEW_BUILD_IMAGE,
    editable: [entry],
    expiresAt: saved?.expiresAt ?? deadline,
    maxActiveServers: 2,
    // Leave one submission slot free so only the spend policy refuses the fourth.
    maxSubmissions: 4,
    spend: { maxCents: 30, submissionCents: 2, hourlyCents: 8, maxMinutes: 45 },
  }
  if (cleanupOnly) check(isDeepStrictEqual(saved, grant))
  const report = JSON.parse(await readFile(reportPath))
  validateGrant(grant, report, grant.image)
  const config = {
    B4_PREVIEW_GRANT: grantPath,
    B4_PREVIEW_REPORT: reportPath,
    B4_PREVIEW_DATABASE_URL: workerUrl,
    B4_PREVIEW_BUILD_IMAGE: grant.image,
    B4_PREVIEW_BUCKET: env.B4_PREVIEW_BUCKET,
    AWS_REGION: env.AWS_REGION,
    B4_PREVIEW_SEED: cleanupOnly ? await privateFile(seedPath) : secret(),
    ...(mode === live
      ? { B4_PREVIEW_LANGSMITH_KEY_FILE: env.B4_PREVIEW_LANGSMITH_KEY_FILE }
      : { LANGSMITH_API_KEY: secret() }),
  }
  phase('instance')
  if (!cleanupOnly) await instanceCredentials(instance)
  const key = await controlCredential(config)
  const send = mode === live ? fetch : fixtureProvider(workspace, key.apiKey())
  const catalog = inventory(workspace, key, send)
  phase('workspace')
  await catalog.identify()
  if (!cleanupOnly) {
    phase('baseline')
    await catalog.empty()
    await writeFile(grantPath, JSON.stringify(grant), exclusive)
    await writeFile(seedPath, config.B4_PREVIEW_SEED, exclusive)
  }
  const wire = interruptedRead(send)
  const invoke = async (action, argument) => {
    check(isDeepStrictEqual(JSON.parse(await privateFile(grantPath)), grant) && (await key.current()))
    return run(action, argument, config, {
      send: wire.send,
      credentials: () => instanceCredentials(instance),
    })
  }
  const stamp = { project, mode, grant: grant.id }
  const history = () => withLedger(workerUrl, [org, owner, project], (db) => db.list())
  const jobs = async () => attempts(await history()).filter((j) =>
    j.receipt.grant === grant.id && j.receipt.workspace === workspace,
  )
  let result
  try {
    if (!cleanupOnly) {
      const hub = await waitForMac(fixture, grant, phase)
      // The workspace may have changed during the wait.
      await catalog.identify()
      await catalog.empty()
      await exercise({ invoke, hub, report, didInterrupt: wire.didInterrupt, phase })
      await writeFile(join(dir, 'provider-exercised.json'), JSON.stringify(stamp), exclusive)
    }
  } finally {
    phase('cleanup')
    result = await cleanup(invoke, jobs, catalog)
    phase('empty')
  }
  const confirmed = result.servers === 3 && await confirmTrial(dir, stamp, history)
  check(cleanupOnly || confirmed)
  return { mode, command, ...result, confirmed }
}

if (import.meta.main) {
  try {
    check(process.argv.length === 3)
    const result = await main(process.argv[2], process.env, (phase) => console.log('provider', phase))
    console.log(JSON.stringify(result))
  } catch (error) {
    const line = error.stack?.match(/provider(?:-(?:flow|inventory|fixture))?\.mjs:\d+:\d+/)?.[0]
    console.error('Provider check incomplete at ' + (line ?? 'preflight') +
      '. Retain private fixture, grant and ledger until cleanup is confirmed.')
    process.exitCode = 1
  }
}
