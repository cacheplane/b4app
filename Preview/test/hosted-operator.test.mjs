// Exercise operator guardrails in the existing offline Hub CI job. These
// fixtures import no cloud SDK, start no services and open no tunnel.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { test } from 'node:test'

const cwd = new URL('../hosted/', import.meta.url)
const env = { PATH: process.env.PATH, LANG: 'C' }

for (const [label, command, args, tools] of [
  ['test stack ownership and teardown', 'python3', ['-B', '-m', 'unittest', 'discover', '-p', 'test_*.py'], ['python3']],
  ['hosted Mac listener and enrollment', 'bash', ['test-mac.sh'], ['bash', 'jq']],
]) {
  test(label, (t) => {
    if (!process.env.CI && tools.some((tool) => spawnSync(tool, ['--version'], { env }).error?.code === 'ENOENT')) {
      return t.skip('Missing local operator tools')
    }
    const result = spawnSync(command, args, { cwd, env, encoding: 'utf8', timeout: 60000 })
    assert.ifError(result.error)
    assert.equal(result.status, 0, result.stdout + result.stderr)
  })
}
