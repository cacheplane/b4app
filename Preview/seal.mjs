import { mkdir, lstat, readdir, readFile, writeFile } from 'node:fs/promises'
import { join, dirname } from 'node:path'
import { isDeepStrictEqual } from 'node:util'
import { gzipSync } from 'node:zlib'
import { pack } from 'tar-stream'
import { bounded, check, hex, objectKey, sha } from './common.mjs'

const MiB = 1024 * 1024
const pinned = {
  'src/auth.ts': '44edec0c406fa28e2ee215e2ac01f742586e3b3786b0091623e68e6c49ca9d2f',
  'src/thread-access.ts': '9b77dc5c91e8e57c0a2ff16e8e343d17ad92378926d10eb89c595af9e504f73f',
  '.b4/build/auth.ts': '3145fadd4f71fbf55fdac0cdb83bb78428663dfa6b17410ef61fd7652dae6c38',
}
export function tree(files) {
  const seen = new Set()
  let bytes = 0
  const rows = files.map(({ path, size, executable, sha256 }) => {
    check(
      typeof path === 'string' &&
        /^[a-z0-9_./ ()\[\]-]{1,1024}$/i.test(path) &&
        path
          .split('/')
          .every((part) => part && part !== '.' && part !== '..' && !/^[ ]|[ .]$/.test(part)) &&
        !seen.has(path.toLowerCase()),
    )
    seen.add(path.toLowerCase())
    check(
      executable === false &&
        Number.isSafeInteger(size) &&
        size >= 0 &&
        size <= 2 * MiB &&
        hex.test(sha256),
    )
    bytes += size
    return [path, sha256, size, 0].join('\t') + '\n'
  })
  check(bytes <= 16 * MiB && rows.length > 0 && rows.length <= 2048)
  return sha('b4-project-tree-v1\n' + rows.sort().join(''))
}
export const isSource = (f) => !(f.path.startsWith('.b4/') || f.path === 'langgraph.json')
// The trusted operator pins a reviewed report outside the synchronized tree.
// Only already approved agent entry points may vary between saves.
export function approve(report, editable) {
  check(
    report.schema === 'b4-langsmith-pack-v2' &&
      report.target === 'langsmith' &&
      report.auth === true &&
      report.nodeVersion === '24' &&
      report.verification === 'unverified' &&
      hex.test(report.recipeSha256),
  )
  check(
    tree(report.files) === report.stageSha256 &&
      tree(report.files.filter(isSource)) === report.treeSha256,
  )
  const inventory = new Map(report.files.map((f) => [f.path, f.sha256]))
  for (const [path, digest] of Object.entries(pinned)) check(inventory.get(path) === digest)
  for (const file of editable)
    check(inventory.has(file) && /^src\/app\/(?:[a-z0-9_ ()-]+\/)*index\.ts$/i.test(file))
  const graphs = Object.create(null)
  for (const [route, ref] of Object.entries(report.graphs)) {
    check(
      /^\/[a-z0-9_/-]*#agent$/i.test(route) && /^\.\/\.b4\/build\/[a-z0-9_-]+\.ts:graph$/i.test(ref),
    )
    const host = route.slice(1, -6).replaceAll('_', '_u').replaceAll('/', '_s') || '_r'
    check(!Object.hasOwn(graphs, host) && inventory.has(ref.slice(2, -6)))
    graphs[host] = ref
  }
  const count = Object.keys(graphs).length
  check(count > 0 && count <= 32 && new Set(Object.values(graphs)).size === count)
  return { report, inventory, editable, graphs: { ...graphs } }
}
export function verifySource(approval, revision) {
  const { files, tree_sha256 } = revision
  check(tree(files) === tree_sha256 && files.length === approval.report.files.filter(isSource).length)
  check(files.length <= 1000 && files.reduce((sum, f) => sum + f.size, 0) <= 8 * MiB)
  for (const file of files) {
    check(isSource(file) && approval.inventory.has(file.path))
    if (!approval.editable.includes(file.path)) check(approval.inventory.get(file.path) === file.sha256)
  }
}
export async function restore(dir, store, scope, approval, revision) {
  verifySource(approval, revision)
  await mkdir(dir, { mode: 0o700 })
  for (const file of revision.files) {
    const bytes = await store.get(objectKey(...scope, file.sha256))
    check(bytes.length === file.size && sha(bytes) === file.sha256)
    const dest = join(dir, file.path)
    await mkdir(dirname(dest), { mode: 0o700, recursive: true })
    await writeFile(dest, bytes, { flag: 'wx', mode: 0o600 })
  }
}
async function plain(path, limit) {
  const stat = await lstat(path)
  check(stat.isFile() && stat.nlink === 1 && !(stat.mode & 0o111) && stat.size <= limit)
  return readFile(path)
}
// Read each regular file once after the sandbox has stopped. The upload is
// derived only from those verified bytes, never a tar supplied by the build.
export async function seal(dir, approval, revision) {
  verifySource(approval, revision)
  const result = JSON.parse(await plain(join(dir, 'report.json'), MiB))
  const expected = new Map(approval.report.files.map((f) => [f.path, f]))
  for (const file of revision.files) expected.set(file.path, file)
  check(
    result.treeSha256 === revision.tree_sha256 &&
      result.nodeVersion === '24' &&
      result.schema === approval.report.schema &&
      result.target === 'langsmith' &&
      result.auth === true &&
      result.recipeSha256 === approval.report.recipeSha256 &&
      result.verification === 'unverified' &&
      isDeepStrictEqual(result.graphs, approval.report.graphs) &&
      tree(result.files) === result.stageSha256 &&
      result.stageSha256 === tree([...expected.values()]),
  )
  const files = new Map()
  const root = join(dir, 'stage')
  check((await lstat(root)).isDirectory())
  async function visit(prefix) {
    for (const item of await readdir(join(root, prefix), { withFileTypes: true })) {
      const path = prefix + item.name
      if (item.isDirectory()) {
        check([...expected.keys()].some((k) => k.startsWith(path + '/')))
        await visit(path + '/')
        continue
      }
      const file = expected.get(path)
      check(item.isFile() && file && expected.delete(path))
      const bytes = await plain(join(root, path), file.size)
      check(file.size === bytes.length && file.sha256 === sha(bytes))
      files.set(path, bytes)
    }
  }
  await visit('')
  check(!expected.size)
  const cfg = JSON.parse(files.get('langgraph.json'))
  check(
    isDeepStrictEqual(cfg, {
      graphs: approval.graphs,
      dependencies: ['.'],
      node_version: '24',
      auth: { path: './.b4/build/auth.ts:auth', disable_studio_auth: true },
    }),
  )
  const tar = pack()
  const data = bounded(tar, 24 * MiB)
  for (const [name, bytes] of files) tar.entry({ name, mode: 0o644, mtime: new Date(0) }, bytes)
  tar.finalize()
  return {
    archive: gzipSync(await data),
    stage: result.stageSha256,
    recipe: result.recipeSha256,
    graphs: Object.keys(cfg.graphs),
  }
}
