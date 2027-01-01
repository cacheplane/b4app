// Offline operator input only. A synchronized file or CLI stdout from an
// unreviewed revision must never be able to grant itself new editable paths.
import { isDeepStrictEqual } from 'node:util'
import { checkSourcePath } from '../build/envelope.mjs'
import { readRegular } from '../build/io.mjs'
import { check } from '../common.mjs'
import { approve, isSource, verifySource } from '../seal.mjs'

export const projectTerms = 'b4run-us-project-v2'
const entry = /^src\/app\/((?:(?:[a-zA-Z0-9_-]+|\([a-zA-Z0-9_ -]+\))\/)*)index\.ts$/

export function projectPolicy(report) {
  const approval = approve(report, [])
  const files = report.files.filter(isSource)
  verifySource(approval, { files, tree_sha256: report.treeSha256 })
  for (const path of ['package.json', 'package-lock.json', 'b4.config.ts', 'langgraph.json']) {
    check(approval.inventory.has(path))
  }
  const candidates = new Map()
  for (const { path } of files) {
    checkSourcePath(path)
    check(!/^src\/(?:(?:auth|thread-access)\.js|middleware\.[jt]s)$/i.test(path))
    const match = entry.exec(path)
    if (!match) continue
    const route = '/' + match[1].split('/').filter((p) => p && !p.startsWith('(')).join('/') + '#agent'
    if (!Object.hasOwn(report.graphs, route)) continue
    check(!candidates.has(route) && !files.some((file) => file.path.toLowerCase() === path.toLowerCase().slice(0, -2) + 'js'))
    candidates.set(route, path)
  }
  // A pack v2 graph uses the route as its logical key and a flattened
  // filename as its generated entry. Never infer access from a glob alone.
  const generated = new Set(['langgraph.json', '.b4/build/auth.ts'])
  const editable = []
  for (const [route, ref] of Object.entries(report.graphs)) {
    check(candidates.has(route))
    const slug = route.slice(1, -6).replaceAll('/', '-') || 'index'
    check(slug.toLowerCase() !== 'auth' && ref === './.b4/build/' + slug + '.ts:graph')
    generated.add(ref.slice(2, -6))
    editable.push(candidates.get(route))
  }
  for (const file of report.files) {
    if (!isSource(file)) check(generated.has(file.path) || /^\.b4\/routes\/.+\/tools\.json$/.test(file.path))
  }
  return {
    offer: projectTerms, tree: report.treeSha256, baseline: report.stageSha256,
    recipe: report.recipeSha256, editable: editable.sort(),
  }
}

export function checkOffer(grant, report) {
  if (grant.offer === projectTerms) {
    const { offer, tree, baseline, recipe, editable } = grant
    check(isDeepStrictEqual({ offer, tree, baseline, recipe, editable }, projectPolicy(report)))
    check(grant.project !== grant.id && [1, 2].includes(grant.maxSubmissions))
  } else {
    check(grant.offer === 'b4run-us-release-notes-v1' && grant.project === grant.id)
    check(grant.maxSubmissions === 2 && grant.tree === report.treeSha256)
    check(isDeepStrictEqual(grant.editable, ['src/app/release-notes/index.ts']))
  }
  check(grant.maxActiveServers === 2 && Date.parse(grant.expiresAt) <= Date.now() + 45 * 60000)
  check(isDeepStrictEqual(grant.spend, {
    maxCents: 15 * grant.maxSubmissions, submissionCents: 5, hourlyCents: 10, maxMinutes: 30,
  }))
}

export function checkBinding(grant, binding) {
  check(binding.terms === grant.offer && binding.tree_sha256 === grant.tree &&
    binding.expires_at.getTime() === Date.parse(grant.expiresAt))
  if (grant.offer === projectTerms) {
    check(binding.approved_project_id === grant.project &&
      (binding.project_id === null || binding.project_id === grant.project) &&
      binding.workspace === grant.workspace && binding.image === grant.image &&
      binding.stage_sha256 === grant.baseline && binding.recipe_sha256 === grant.recipe &&
      binding.max_submissions === grant.maxSubmissions &&
      isDeepStrictEqual(binding.editable, grant.editable))
  }
}

if (import.meta.main) {
  try {
    check(process.argv.length === 3)
    console.log(JSON.stringify(projectPolicy(JSON.parse(await readRegular(process.argv[2])))))
  } catch {
    console.error('Review a supported private B4 npm project and its pack v2 report.')
    process.exitCode = 1
  }
}
