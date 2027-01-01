import { createHash } from 'node:crypto'
import { lstat, opendir } from 'node:fs/promises'
import { join } from 'node:path'
import { fileLimit, readRegular, stageLimit } from './io.mjs'

// Match the coordinator's upload limits. Generated output gets its own
// allowance, matching seal.mjs at the independent deployment boundary.
const sourceLimit = 8 * 1024 ** 2
const roots = new Set(['package.json', 'package-lock.json', 'b4.config.ts', 'tsconfig.json', 'AGENTS.md'])
const allowed = /^(?:src|test|tests)\/.+\.(?:[cm]?[jt]s|[jt]sx|json|md|txt)$/
const forbidden = /^(?:\.|(?:node_modules|workspace|dist|build|coverage|logs?|cache|credentials?|secrets?|keys?)(?:\.|$)|(?:package|package-lock|npm-shrinkwrap)\.json$)/i
const generated = /^(?:langgraph\.json|\.b4\/build\/[\w.-]+\.ts|\.b4\/routes\/.+\/tools\.json)$/

function check(valid) {
  if (!valid) throw new Error('Invalid preview inventory')
}

function safe(path) {
  check(typeof path === 'string' && path.length <= 1024 && /^[A-Za-z0-9._ /[\]()-]+$/.test(path))
  for (const part of path.split('/')) {
    check(part.length && part.length <= 255 && part !== '..' && part !== '.' && !/^ |[. ]$/.test(part))
  }
}

// Apply the same path policy at operator review and before sandboxing.
export function checkSourcePath(path) {
  safe(path)
  check(roots.has(path) || (allowed.test(path) &&
    path.split('/').every((part) => !forbidden.test(part))))
}

const hash = data => createHash('sha256').update(data).digest('hex')

// Same format as the framework's b4-project-tree-v1. This pilot refuses
// executable files, so the final bit of every accepted entry is zero.
export function tree(files) {
  const digest = createHash('sha256').update('b4-project-tree-v1\n')
  for (const path of [...files.keys()].sort()) {
    const data = files.get(path)
    digest.update([path, hash(data), data.length, 0].join('\t') + '\n')
  }
  return digest.digest('hex')
}

// Source has already been materialized by the fetcher into its private
// directory. Only the validated in-memory copy can reach the build.
export async function capture(source) {
  check((await lstat(source)).isDirectory())
  const files = new Map()
  let bytes = 0
  let visits = 0
  async function visit(dir) {
    const seen = new Set()
    for await (const entry of await opendir(join(source, dir))) {
      const path = dir + entry.name
      safe(path)
      check(++visits <= 4000 && !seen.has(entry.name.toLowerCase()) && (!dir || !forbidden.test(entry.name)))
      seen.add(entry.name.toLowerCase())
      if (entry.isDirectory()) {
        check(dir || ['src', 'test', 'tests'].includes(path))
        await visit(path + '/')
      } else {
        check(files.size < 1000 && entry.isFile())
        checkSourcePath(path)
        const data = await readRegular(join(source, path))
        bytes += data.length
        check(bytes <= sourceLimit)
        files.set(path, data)
      }
    }
  }
  await visit('')
  for (const path of ['package.json', 'package-lock.json', 'b4.config.ts']) check(files.has(path))
  return files
}

// A hostile container can forge stdout. No archive extraction, peer-chosen
// output root, symlink, or extra field is needed to materialize the result.
// The deployment service separately applies policy to every generated file.
export function decode(stdout, source) {
  const { report, content } = JSON.parse(stdout)
  check(report.schema === 'b4-langsmith-pack-v2' && report.target === 'langsmith' &&
    report.nodeVersion === '24' && report.auth === true && report.verification === 'unverified' &&
    Array.isArray(report.files) && report.files.length <= 2048 && Array.isArray(content) &&
    content.length === report.files.length && report.treeSha256 === tree(source) &&
    Buffer.byteLength(JSON.stringify(report)) <= 1024 ** 2)
  const files = new Map()
  const paths = new Set()
  let bytes = 0
  for (const [i, { path, sha256, size, executable }] of report.files.entries()) {
    safe(path)
    check(!paths.has(path.toLowerCase()) && (source.has(path) || generated.test(path)) &&
      executable === false && Number.isSafeInteger(size) && size >= 0 && size <= fileLimit &&
      typeof content[i] === 'string' && content[i].length === 4 * Math.ceil(size / 3))
    bytes += size
    check(bytes <= stageLimit)
    const data = Buffer.from(content[i], 'base64')
    check(data.length === size && hash(data) === sha256)
    paths.add(path.toLowerCase())
    files.set(path, data)
  }
  for (const [path, data] of source) check(files.get(path)?.equals(data))
  check(files.has('langgraph.json') && files.has('.b4/build/auth.ts') && tree(files) === report.stageSha256)
  return { files, report }
}
