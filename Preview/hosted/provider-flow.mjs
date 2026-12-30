import { randomUUID } from 'node:crypto'
import { readFile } from 'node:fs/promises'
import { check, sha, uuid } from '../common.mjs'
import { tree } from '../seal.mjs'
import { deployments } from './provider-inventory.mjs'

export const entry = 'src/app/release-notes/index.ts'
const firstTree = '6b49dd1e25769714cd6a496d6cbde12da43d89e0e6f5e72b63d5d0ecf64c98aa'
const firstStage = '55efba9d5d8718ce547bde4f475fc97fd5fed557edf3357fc966f328b7dbe832'

// Interrupt only the first read after a successful PATCH. The real writer
// has persisted the revision by this point and can recover by observation.
export function interruptedRead(send) {
  let published = false
  let interrupted = false
  return {
    didInterrupt: () => interrupted,
    async send(url, options) {
      const response = await send(url, options)
      if (url.startsWith(deployments + '/') && response.ok) {
        if (published && !interrupted && options.method === 'GET') {
          interrupted = true
          await response.body?.cancel()
          throw Error('Interrupted observation')
        }
        if (options.method === 'PATCH') published = true
      }
      return response
    },
  }
}

async function edit(hub, report, baseGeneration) {
  const original = await readFile(new URL('../example/project/' + entry, import.meta.url), 'utf8')
  const bytes = Buffer.from(original.replace('from the changes.', 'for team ' + baseGeneration + '.'))
  const sha256 = sha(bytes)
  const all = report.files.map((f) => f.path === entry ? { ...f, size: bytes.length, sha256 } : f)
  const files = all.filter((f) => !f.path.startsWith('.b4/') && f.path !== 'langgraph.json')
  const manifest = {
    requestId: randomUUID(), baseGeneration, preview: true, files, treeSha256: tree(files),
  }
  const { missing } = await hub('plan', manifest)
  check(missing.length === 1 && missing[0] === sha256)
  const commit = { ...manifest, blobs: { [sha256]: bytes.toString('base64') } }
  for (let i = 0; i < 2; i++) {
    const receipt = await hub('commit', commit)
    check(receipt.generation === baseGeneration + 1 && receipt.previewState === 'queued')
    check(receipt.treeSha256 === manifest.treeSha256)
  }
  return { digest: manifest.treeSha256, stage: tree(all) }
}

function verified(row, generation, digest, stage) {
  check(row.generation === generation && row.state === 'ready' && row.assistants === 3)
  check(uuid.test(row.server) && uuid.test(row.revision) && row.tree === digest && row.stage === stage)
}

export async function exercise({ invoke, hub, report, didInterrupt, phase }) {
  phase('queued')
  const start = await hub('status')
  check(start.generation === 2 && start.previewState === 'queued' && start.treeSha256 === firstTree)
  const before = await invoke('budget')
  check(!before.outstandingServers && !before.submissions && !before.expired)
  phase('submit')
  check((await invoke('work')) === 'unconfirmed' && didInterrupt())
  const [pending] = await invoke('status')
  check(pending.state === 'unconfirmed' && pending.stage === firstStage)
  phase('reconcile')
  check((await invoke('reconcile')) === 'ready')
  const [first] = await invoke('status')
  verified(first, '2', firstTree, firstStage)
  check(first.server === pending.server && first.revision === pending.revision)
  check((await hub('status')).previewState === 'ready')

  phase('coalesce')
  await edit(hub, report, 2)
  const latest = await edit(hub, report, 3)
  const { revisions } = await hub('history')
  check(revisions[1].generation === 3 && revisions[1].previewState === 'superseded')
  phase('replace')
  check((await invoke('work')) === 'ready')
  const [replacement, prior] = await invoke('status')
  verified(replacement, '4', latest.digest, latest.stage)
  check(prior.server === first.server && prior.state === 'removed')
  check((await hub('status')).previewState === 'ready')

  phase('rollback')
  const target = { head: '4', sourceGeneration: '2', tree: firstTree, requestId: randomUUID() }
  check((await invoke('rollback', target)) === 'ready')
  check((await invoke('rollback', target)) === 'ready')
  const [rollback, retired] = await invoke('status')
  verified(rollback, '4', firstTree, firstStage)
  check(rollback.requestId === target.requestId && rollback.sourceGeneration === '2')
  check(retired.server === replacement.server && retired.state === 'removed')
  check(new Set([first.server, replacement.server, rollback.server]).size === 3)
  const head = await hub('status')
  check(head.generation === 4 && head.treeSha256 === latest.digest && head.treeSha256 !== rollback.tree)

  phase('budget')
  const usage = await invoke('budget')
  check(usage.submissions === 3 && usage.submissionsRemaining === 1 && usage.outstandingServers === 1)
  check(usage.spend.reservedCents === 30 && usage.spend.remainingCents === 0)
  const result = await invoke('rollback', { ...target, requestId: randomUUID() })
  check(result === 'budget-reached' && (await invoke('status')).length === 3)
  phase('pause')
  const pause = { requestId: randomUUID() }
  for (let i = 0; i < 2; i++) check((await hub('pause', pause)).generation === 5)
  check((await hub('status')).previewState === 'disabled')
}
