import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { createServer, request } from 'node:http';
import { join } from 'node:path';
import { startRuntimeFixture } from './runtime-fixture.mjs';

// Run explicitly from the repository root after building the test bundle. No provider
// credential, persistent PostgreSQL directory or live-test setting crosses into Swift.
const name = 'coordinatorAgainstPublishedB4';
const fixture = await startRuntimeFixture({ interactive: true });
// Keep the published server unchanged. Reject both Thread stream methods and
// commands, including a WebSocket handshake (no upgrade handler is installed).
const blocked = [];
const paths = [];
let interruptedStream;
let lostAnswer = false;
const proxy = createServer((req, res) => {
  const path = req.url.split('?')[0];
  if (/^\/threads\/[^/]+\/(stream|commands)$/.test(path)) {
    blocked.push(req.method + ' ' + path);
    res.writeHead(404).end();
    return;
  }
  paths.push(req.method + ' ' + path);
  // A passive outage must cause a re-read and reattach, never a second submission.
  if (!interruptedStream && req.method === 'GET' && /^\/runs\/[^/]+\/stream$/.test(path)) {
    interruptedStream = path;
    res.writeHead(503, { 'Retry-After': '0' }).end();
    return;
  }
  const upstream = request(fixture.url + req.url, {
    method: req.method, headers: { ...req.headers, host: new URL(fixture.url).host },
  }, (response) => {
    // Lose the first answer after the server accepts it. The client must
    // recover the receipt without dispatching another tool or decision.
    if (req.method === 'POST' && path === '/runs' && response.statusCode === 200
        && paths.filter(entry => entry === 'POST /runs').length === 4) {
      lostAnswer = true;
      response.resume();
      res.writeHead(503).end();
      return;
    }
    res.writeHead(response.statusCode, response.headers);
    response.on('error', () => res.destroy());
    response.pipe(res);
  });
  upstream.on('error', () => res.destroy());
  res.on('close', () => upstream.destroy());
  req.pipe(upstream);
});
try {
  proxy.listen(0, '127.0.0.1');
  await once(proxy, 'listening');
  const { HOME, LANG, PATH, TMPDIR, USER } = process.env;
  const child = spawn('swift', ['test', '--skip-build', '--filter', name], {
    env: {
      HOME, LANG, PATH, TMPDIR, USER,
      B4APP_COORDINATOR_CHECK: 'fixture',
      B4APP_COORDINATOR_URL: 'http://127.0.0.1:' + proxy.address().port,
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
  assert.deepEqual(blocked, [], 'the coordinator attempted a deprecated Thread operation');
  assert.equal(code, 0);
  assert.equal(paths.filter(path => path === 'POST /runs').length, 6);
  assert.ok(lostAnswer);
  assert.ok(interruptedStream);
  assert.ok(paths.filter(path => path === 'GET ' + interruptedStream).length >= 2);
  assert.ok(paths.includes('POST /runs/search'));
  assert.ok(paths.some(path => /^POST \/runs\/[^/]+\/cancel$/.test(path)));
  assert.ok(output.includes('Test ' + name + '() passed'), 'the coordinator test did not run');
  assert.deepEqual(await fixture.toolCalls(), [
    { query: 'hold-for-stop' }, { guarded: { query: 'approved' } },
  ]);
  assert.equal(fixture.assertProviderRequests().length, 6, 'unexpected send, permission retry or step after Stop');
} finally {
  proxy.closeAllConnections();
  await proxy[Symbol.asyncDispose]();
  await fixture.close();
}
