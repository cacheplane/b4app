// The only worker code inside the disposable container. Treat every byte it
// sends back as untrusted, including in the case of a successful CLI exit.
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'

try {
  for (const file of ['package.json', 'package-lock.json']) {
    if (!readFileSync('/input/' + file).equals(readFileSync('/deps/' + file))) {
      throw new Error('Dependency approval required')
    }
  }
  const result = execFileSync(process.execPath, [
    '/deps/node_modules/@b4run/cli/dist/index.js', 'pack', '--target', 'langsmith',
    '--json', '--cwd', '/input', '--output', '/tmp/stage',
  ], { timeout: 100_000, maxBuffer: 16 * 1024 ** 2, stdio: ['ignore', 'pipe', 'ignore'] })
  const report = JSON.parse(result)
  const content = report.files.map(file => readFileSync('/tmp/stage/' + file.path, 'base64'))
  process.stdout.write(JSON.stringify({ report, content }))
} catch {
  process.exitCode = 1
}
