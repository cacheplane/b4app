import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { join } from 'node:path';
import { startRuntimeFixture } from './runtime-fixture.mjs';

// Run explicitly from the repository root after building the test bundle. No provider
// credential, persistent PostgreSQL directory or live-test setting crosses into Swift.
const name = 'coordinatorAgainstPublishedB4';
const fixture = await startRuntimeFixture({ interactive: true });
try {
  const { HOME, LANG, PATH, TMPDIR, USER } = process.env;
  const child = spawn('swift', ['test', '--skip-build', '--filter', name], {
    env: {
      HOME, LANG, PATH, TMPDIR, USER,
      B4APP_COORDINATOR_CHECK: 'fixture',
      B4APP_COORDINATOR_URL: fixture.url,
      B4APP_COORDINATOR_TOOL_LOG: join(fixture.root, 'tool-calls.jsonl'),
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let output = '';
  for (const stream of [child.stdout, child.stderr]) {
    stream.on('data', (chunk) => { output += chunk; });
  }
  const [code] = await once(child, 'close');
  process.stdout.write(output);
  assert.equal(code, 0);
  assert.ok(output.includes('Test ' + name + '() passed'), 'the coordinator test did not run');
  assert.deepEqual(await fixture.toolCalls(), [
    { query: 'hold-for-stop' }, { guarded: { query: 'approved' } },
  ]);
  assert.equal(fixture.assertProviderRequests().length, 6, 'unexpected send, permission retry or step after Stop');
} finally {
  await fixture.close();
}
