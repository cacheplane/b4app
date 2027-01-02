// This is an operator command. Never invoke it from the revision queue.
import { execFileSync } from 'node:child_process'
import { chmod, copyFile, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { isDeepStrictEqual } from 'node:util'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { dockerEnv, imageId, readRegular } from './io.mjs'

const namePattern = /^(?:@[\w-][\w.-]*\/)?[\w-][\w.-]*$/
const exact = /^\d+\.\d+\.\d+(?:-[\w.-]+)?(?:\+[\w.-]+)?$/
const runtime = ['@b4run/sdk', '@b4run/langchain', '@b4run/cli', '@langchain/langgraph-sdk']

// Preparation runs online. Require fully pinned public registry archives and
// reject project hooks, links and dependency sources that can fetch other URLs.
export function approvedLock(manifest, lock) {
  const packages = lock?.packages
  const root = packages?.['']
  if (manifest?.private !== true || manifest.type !== 'module' ||
      manifest.workspaces !== undefined || manifest.overrides !== undefined ||
      (manifest.packageManager !== undefined && !/^npm@/.test(manifest.packageManager)) ||
      Object.keys(manifest.scripts ?? {}).some(k => /^(pre|post)?(install|prepare|publish)$/.test(k)) ||
      lock?.lockfileVersion !== 3 || !root || root.workspaces !== undefined || root.hasInstallScript !== undefined ||
      root.name !== manifest.name || root.version !== manifest.version ||
      !['0.15.18', '0.15.19', '0.15.20'].includes(manifest.dependencies?.['@b4run/cli'])) return false
  for (const name of runtime) {
    const entry = packages['node_modules/' + name]
    if (!entry || (entry.name ?? name) !== name || manifest.dependencies[name] !== entry.version) return false
  }
  const groups = ['dependencies', 'devDependencies', 'peerDependencies', 'optionalDependencies']
  for (const group of groups) {
    if (!isDeepStrictEqual(manifest[group] ?? {}, root[group] ?? {})) return false
  }
  for (const [path, pkg] of Object.entries(packages)) {
    if (pkg.link !== undefined || pkg.inBundle) return false
    if (path !== '') {
      const names = path.slice('node_modules/'.length).split('/node_modules/')
      const name = pkg.name ?? names.at(-1)
      if (!path.startsWith('node_modules/') || !names.every(n => namePattern.test(n)) ||
          !namePattern.test(name) || !exact.test(pkg.version) ||
          !/^sha512-[A-Za-z0-9+/]{86}==$/.test(pkg.integrity) ||
          pkg.resolved !== 'https://registry.npmjs.org/' + name + '/-/' +
            name.split('/').at(-1) + '-' + pkg.version + '.tgz') return false
    }
    for (const group of groups) {
      for (const [key, spec] of Object.entries(pkg[group] ?? {})) {
        if (!namePattern.test(key) || typeof spec !== 'string' ||
            !/^(?:npm:(?:@[\w-][\w.-]*\/)?[\w-][\w.-]*@)?[\w.*~^<>=| +-]+$/.test(spec) ||
            spec === '.' || spec === '..') return false
      }
    }
  }
  return true
}

export async function stageContext(directory, root) {
  const manifest = await readRegular(join(directory, 'package.json'))
  const lock = await readRegular(join(directory, 'package-lock.json'))
  if (!approvedLock(JSON.parse(manifest), JSON.parse(lock))) throw new Error('Unsupported dependencies')
  const dir = join(root, 'context')
  await mkdir(dir, { mode: 0o700 })
  await writeFile(join(dir, 'package.json'), manifest)
  await writeFile(join(dir, 'package-lock.json'), lock)
  for (const file of ['Dockerfile', 'run.mjs']) {
    await copyFile(new URL(file, import.meta.url), join(dir, file))
  }
  await copyFile(new URL('../../LICENSE', import.meta.url), join(dir, 'LICENSE'))
  // Docker COPY preserves modes but assigns root ownership. A private
  // operator umask must not leave UID 1000 unable to read the image.
  // Both enclosing directories stay private on the operator's machine.
  for (const file of ['Dockerfile', 'LICENSE', 'run.mjs', 'package.json', 'package-lock.json']) {
    await chmod(join(dir, file), 0o644)
  }
  return dir
}

async function prepare(directory) {
  const root = await mkdtemp(join(tmpdir(), 'b4-image-'))
  try {
    const dir = await stageContext(directory, root)
    execFileSync('docker', ['build', '--iidfile', join(root, 'id'), '--force-rm', dir], {
      env: dockerEnv(root), timeout: 600_000, stdio: 'ignore',
    })
    const id = (await readFile(join(root, 'id'), 'utf8')).trim()
    if (!imageId.test(id)) throw new Error('Image build failed')
    return id
  } finally {
    await rm(root, { recursive: true, force: true })
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.argv.length !== 3) throw new Error('Expected operator-reviewed project directory')
  try {
    console.log(await prepare(process.argv[2]))
  } catch {
    // JSON diagnostics and package-manager output can contain project data.
    console.error('Image preparation failed. Check the approved lock, Docker engine and registry access.')
    process.exitCode = 1
  }
}
