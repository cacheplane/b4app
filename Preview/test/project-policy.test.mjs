import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { checkBinding, checkOffer, projectPolicy, projectTerms } from '../hosted/project-policy.mjs'
import { inventory } from '../hosted/provider-inventory.mjs'
import { approve, isSource, seal, tree, verifySource } from '../seal.mjs'

const team = JSON.parse(await readFile(new URL('../example/package/report.json', import.meta.url)))
const path = 'src/app/ops/triage_today/index.ts'
const wrong = 'f'.repeat(64)
function changed(fn) {
  const report = structuredClone(team)
  fn(report)
  report.treeSha256 = tree(report.files.filter(isSource))
  report.stageSha256 = tree(report.files)
  return report
}

test('Derive only discovered static entries, including groups, nested routes and root', () => {
  const report = changed(({ files, graphs }) => {
    files.find((f) => f.path === path).path = 'src/app/(Support)/billing/draft_reply/index.ts'
    files.find((f) => f.path === '.b4/build/ops-triage_today.ts').path = '.b4/build/billing-draft_reply.ts'
    delete graphs['/ops/triage_today#agent']
    graphs['/billing/draft_reply#agent'] = './.b4/build/billing-draft_reply.ts:graph'
    files.push({ ...files[0], path: 'src/app/index.ts' }, { ...files[0], path: '.b4/build/index.ts' },
      { ...files[0], path: 'src/app/hello/tools/index.ts' })
    graphs['/#agent'] = './.b4/build/index.ts:graph'
  })
  const policy = projectPolicy(report)
  assert.deepEqual(policy.editable, [
    'src/app/(Support)/billing/draft_reply/index.ts', 'src/app/hello/index.ts',
    'src/app/index.ts', 'src/app/release-notes/index.ts',
  ])
  const approval = approve(report, policy.editable)
  assert.equal(approval.graphs.billing_sdraft_ureply, './.b4/build/billing-draft_reply.ts:graph')
  assert.equal(approval.graphs._r, './.b4/build/index.ts:graph')
  for (const file of report.files.filter(isSource)) {
    const files = report.files.filter(isSource).map((f) => f === file ? { ...f, sha256: wrong } : f)
    const verify = () => verifySource(approval, { files, tree_sha256: tree(files) })
    if (policy.editable.includes(file.path)) verify()
    else assert.throws(verify)
  }
})

test('Reject ambiguous files, unsafe inputs and graph aliases even with recomputed hashes', () => {
  for (const extra of ['src/app/(Other)/ops/triage_today/index.ts', 'src/auth.js', 'src/middleware.ts',
    'src/app/hello/index.JS', 'src/secret.ts', 'src/npm-shrinkwrap.json', '.b4/build/extra.ts']) {
    assert.throws(() => projectPolicy(changed(({ files }) => files.push({ ...files[0], path: extra }))))
  }
  for (const mutate of [
    ({ files }) => { files.find((f) => f.path === path).path = 'src/app/other/index.ts' },
    ({ files }) => { files.find((f) => f.path === 'src/auth.ts').sha256 = wrong },
    (r) => { r.files = r.files.filter((f) => f.path !== 'package-lock.json') },
    (r) => { r.graphs['/hello#agent'] = './.b4/build/auth.ts:graph' },
    (r) => { r.graphs['/hello#agent'] = './.b4/build/release-notes.ts:graph' },
    (r) => { r.auth = false },
    (r) => { r.nodeVersion = '25' },
  ]) assert.throws(() => projectPolicy(changed(mutate)))
})

test('Bind each revision to one project, exact reviewed policy and fixed 1 or 2 submission allowance', () => {
  const grant = {
    ...projectPolicy(team), id: randomUUID(), project: randomUUID(), workspace: randomUUID(),
    image: 'sha256:' + wrong, expiresAt: new Date(Date.now() + 600000).toISOString(),
    maxSubmissions: 1, maxActiveServers: 2,
    spend: { maxCents: 15, submissionCents: 5, hourlyCents: 10, maxMinutes: 30 },
  }
  checkOffer(grant, team)
  checkOffer({ ...grant, maxSubmissions: 2, spend: { ...grant.spend, maxCents: 30 } }, team)
  for (const change of [{ project: grant.id }, { offer: 'b4run-us-release-notes-v1' },
    { maxSubmissions: 2 }, { maxSubmissions: 3 }, { maxActiveServers: 3 }, { recipe: wrong },
    { editable: [...grant.editable, 'src/auth.ts'] }, { editable: [path] },
    { spend: { ...grant.spend, maxMinutes: 31 } }, { expiresAt: '2099-01-01' }]) {
    assert.throws(() => checkOffer({ ...grant, ...change }, team))
  }
  const binding = {
    terms: projectTerms, approved_project_id: grant.project, project_id: null,
    tree_sha256: grant.tree, stage_sha256: grant.baseline, recipe_sha256: grant.recipe,
    expires_at: new Date(grant.expiresAt), workspace: grant.workspace, image: grant.image,
    editable: grant.editable, max_submissions: grant.maxSubmissions,
  }
  checkBinding(grant, binding)
  checkBinding(grant, { ...binding, project_id: grant.project })
  for (const change of [{ project_id: randomUUID() }, { approved_project_id: randomUUID() },
    { terms: 'b4run-us-release-notes-v1' }, { max_submissions: 2 }, { workspace: randomUUID() },
    { image: 'sha256:' + 'a'.repeat(64) }, { stage_sha256: wrong }, { recipe_sha256: wrong },
    { tree_sha256: wrong }, { editable: [path] }, { expires_at: new Date() }]) {
    assert.throws(() => checkBinding(grant, { ...binding, ...change }))
  }
})

test('Reject builder recipe drift even when every staged byte matches', async (t) => {
  const root = await mkdtemp(join(tmpdir(), 'preview-recipe-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  await cp(new URL('../../Tests/Fixtures/deployments/hello-v2/', import.meta.url), root, { recursive: true })
  const report = JSON.parse(await readFile(join(root, 'report.json')))
  const approval = approve(report, [])
  const revision = { files: report.files.filter(isSource), tree_sha256: report.treeSha256 }
  await seal(root, approval, revision)
  await writeFile(join(root, 'report.json'), JSON.stringify({ ...report, recipeSha256: wrong }))
  await assert.rejects(seal(root, approval, revision))
})

test('A sibling is excluded only by confirmed receipt. Unknown or partial inventory blocks cleanup', async () => {
  const workspace = randomUUID()
  const sibling = {
    id: randomUUID(), revision: randomUUID(), name: 'b4-preview-' + '5'.repeat(24),
    reservation: { reservedAt: '2020-01-01', retireAt: '2030-01-01' },
  }
  const server = {
    tenant_id: workspace, id: sibling.id, name: sibling.name, source: 'internal_source',
    shareable: false, deployment_tier: 'SERVERLESS_S',
    latest_revision_id: sibling.revision, active_revision_id: sibling.revision,
  }
  for (const page of [{ resources: [server, server] }, { resources: [server], has_more: true },
    { resources: [server], total: 2 }, ...[{ tenant_id: randomUUID() }, { id: randomUUID() },
      { name: 'demo' }, { shareable: true }, { latest_revision_id: randomUUID() },
    ].map((change) => ({ resources: [{ ...server, ...change }] }))]) {
    let writes = 0
    const key = { apiKey: () => 'test-only', current: () => true }
    const catalog = inventory(workspace, key, async (url, { method }) => {
      if (method !== 'GET') writes++
      if (url.endsWith('workspaces'))
        return Response.json([{ id: workspace, is_deleted: false, display_name: 'b4run' }])
      return Response.json(url.includes('deployments') ? page : [])
    }, async () => {})
    await assert.rejects(catalog.empty([sibling]))
    await assert.rejects(catalog.cleanup([], [sibling]))
    assert.equal(writes, 0)
  }
})

test('Inventory enumerates bounded trace pages and rejects unknown or repeated second pages', async () => {
  const workspace = randomUUID()
  const siblings = Array.from({ length: 34 }, (_, index) => ({
    id: randomUUID(), removed: true, name: 'b4-preview-' + index.toString(16).padStart(24, '0'),
    reservation: { reservedAt: '2020-01-01', retireAt: '2030-01-01' },
  }))
  const traces = siblings.flatMap(({ name }) => ['staging', 'development', 'local'].map((label) => ({
    id: randomUUID(), name: name + '-' + label, tenant_id: workspace, start_time: '2025-01-01',
  })))
  const key = { apiKey: () => 'test-only', current: () => true }
  const offsets = []
  let writes = 0
  let second = traces.slice(100)
  const catalog = inventory(workspace, key, async (url, { method }) => {
    if (method !== 'GET') writes++
    if (url.endsWith('workspaces'))
      return Response.json([{ id: workspace, is_deleted: false, display_name: 'b4run' }])
    if (url.includes('deployments')) return Response.json({ resources: [] })
    const query = new URL(url).searchParams
    assert.equal(query.get('limit'), '100')
    const offset = query.get('offset')
    offsets.push(offset)
    return Response.json(offset === '0' ? traces.slice(0, 100) : second)
  }, async () => {})
  await catalog.empty(siblings)
  assert.deepEqual(offsets, ['0', '100'])
  assert.equal(await catalog.cleanup([], siblings), 0)
  second = [{ ...traces[101], name: 'unrelated' }]
  await assert.rejects(catalog.cleanup([], siblings))
  second = [traces[0]]
  await assert.rejects(catalog.empty(siblings))
  second = traces.slice(0, 100)
  await assert.rejects(catalog.empty(siblings))
  assert.equal(writes, 0)
})
