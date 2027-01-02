import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { writeFile } from 'node:fs/promises';
import test from 'node:test';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { RuntimeClient, startRuntimeFixture } from './runtime-fixture.mjs';

async function setup(t) {
  const fixture = await startRuntimeFixture();
  t.after(() => fixture.close());
  const client = new RuntimeClient(fixture.url);
  const thread = await client.createThread();
  return { fixture, client, thread };
}

function isTextDelta({ method, params }) {
  return method === 'messages' && params.data.event === 'content-block-delta' && params.data.delta.type === 'text-delta';
}

function text(events) {
  return events.filter(isTextDelta).map((e) => e.params.data.delta.text).join('');
}

function toolResult(events, name, id) {
  const tools = events.filter((e) => e.method === 'tools');
  assert.deepEqual(tools.map((e) => e.params.data.event), ['tool-started', 'tool-finished']);
  for (const { params } of tools) {
    assert.equal(params.data.toolName, name);
    assert.equal(params.data.toolCallId, id);
  }
  assert.ok(events.indexOf(tools[1]) < events.findIndex(isTextDelta));
  return tools[1].params.data;
}

test('real B4 routes to aimock and streams before the turn finishes', { timeout: 60_000 }, async (t) => {
  const { fixture, client, thread } = await setup(t);
  const events = [];
  let sawBusyPartialReply = false;
  for await (const event of client.send(thread.thread_id, 'smoke-stream')) {
    events.push(event);
    if (isTextDelta(event) && !sawBusyPartialReply) {
      assert.ok(event.params.data.delta.text.length > 0);
      const current = await client.request(`/threads/${thread.thread_id}`);
      assert.equal(current.status, 'busy', 'first text must arrive while B4 is still working');
      assert.equal(current.metadata.b4.run.runId, event.b4.runId);
      assert.notEqual(text(events), 'Streaming fixture reply arrives in several pieces.');
      sawBusyPartialReply = true;
    }
  }
  assert.ok(sawBusyPartialReply, 'a completed/buffered answer cannot prove live streaming');
  assert.ok(events.filter(isTextDelta).length > 1);
  assert.equal(text(events), 'Streaming fixture reply arrives in several pieces.');
  const requests = fixture.assertProviderRequests();
  assert.equal(requests.length, 1);
  assert.equal(requests[0].path, '/v1/chat/completions');
  assert.equal(requests[0].body.model, 'gpt-4.1-mini');
  assert.equal(requests[0].body.stream, true);
});

test('real B4 executes a tool and sends its actual result to the next model round', { timeout: 60_000 }, async (t) => {
  const { fixture, client, thread } = await setup(t);
  const events = await Array.fromAsync(client.send(thread.thread_id, 'smoke-tool'));
  const result = toolResult(events, 'fixture_lookup', 'call_fixture_lookup');
  assert.match(JSON.stringify(result.output), /fixture-value/);
  assert.deepEqual(await fixture.toolCalls(), [{ query: 'fixture-proof' }]);
  assert.equal(text(events), 'The real fixture lookup returned fixture-value.');
  const requests = fixture.assertProviderRequests();
  assert.equal(requests.length, 2);
  for (const name of ['fixture_lookup', 'fixture_guarded']) {
    const schema = requests[0].body.tools.find((tool) => tool.function.name === name)?.function.parameters;
    assert.deepEqual(schema?.required, ['query'], name);
    assert.equal(schema.properties.query.type, 'string');
    assert.equal(schema.additionalProperties, false);
  }
  const returned = requests[1].body.messages.find((m) => m.role === 'tool');
  assert.ok(returned, 'the runtime must return the tool result to the provider');
  assert.equal(returned.tool_call_id, result.toolCallId);
  assert.match(returned.content, /fixture-value/);
});

test('real B4 settles a tool its permissions refuse as denied, on the stream and in history', { timeout: 60_000 }, async (t) => {
  const { fixture, client, thread } = await setup(t);
  const events = await Array.fromAsync(client.send(thread.thread_id, 'smoke-denied'));
  assert.equal(events.some((e) => e.method === 'input.requested'), false, 'a denied tool must not prompt');
  const result = toolResult(events, 'fixture_guarded', 'call_fixture_guarded');
  assert.equal(result.output, '[B4_E3001] Permission denied by user: tool fixture_guarded');
  assert.deepEqual(await fixture.toolCalls(), [], 'the refused tool must not run');
  assert.equal(text(events), 'The guarded tool was refused.');
  // The tools channel carries the reason. Public message updates also record the disposition.
  const updates = events.filter((e) => e.method === 'updates').flatMap((e) => e.params.data.values.messages ?? []);
  const [state] = await client.request(`/threads/${thread.thread_id}/history`);
  for (const messages of [updates, state.messages]) {
    const message = messages.find((m) => m.role === 'tool' && m.tool_call_id === result.toolCallId);
    assert.ok(message, JSON.stringify(messages));
    assert.equal(message.content, result.output);
    assert.equal(message.additional_kwargs.b4_step.status, 'denied');
    assert.equal(message.status, 'success');
  }
  fixture.assertProviderRequests();
});

async function interrupt(client, runId) {
  const accepted = await fetch(`${client.url}/runs/${runId}/cancel?action=interrupt&wait=false`, {
    method: 'POST', signal: AbortSignal.timeout(10_000),
  });
  assert.equal(accepted.status, 204);
}

test('Stop interrupts streaming text before the full reply arrives', { timeout: 60_000 }, async (t) => {
  const { fixture, client, thread } = await setup(t);
  let partial = '';
  // The slower UI fixture leaves the model streaming after its first delta.
  for await (const event of client.send(thread.thread_id, 'smoke-ui-stream', 'interrupted')) {
    if (!isTextDelta(event) || !event.params.data.delta.text) continue;
    if (!partial) await interrupt(client, event.b4.runId);
    partial += event.params.data.delta.text;
  }
  const full = 'Streaming fixture reply arrives in several pieces.';
  assert.ok(partial.length > 0 && partial.length < full.length && full.startsWith(partial));
  assert.equal(fixture.assertProviderRequests().length, 1);
});

test('Stop drains the tool and a fresh turn after restart does not repeat it', { timeout: 90_000 }, async (t) => {
  const { fixture, client, thread } = await setup(t);
  const path = `/threads/${thread.thread_id}`;
  const ledger = join(fixture.root, 'tool-calls.jsonl');
  const events = Array.fromAsync(client.send(thread.thread_id, 'smoke-stop', 'interrupted'));
  // Wait for the tool itself, independent of when its journal events reach the client.
  async function stopDuringLookup() {
    const deadline = Date.now() + 15_000;
    while (!existsSync(ledger)) {
      assert.ok(Date.now() < deadline, 'the lookup tool never entered');
      await delay(25);
    }
    const active = await client.request(path);
    assert.equal(active.status, 'busy');
    const runId = active.metadata.b4.run.runId;
    await interrupt(client, runId);
    assert.equal((await client.request(path)).status, 'busy');
    return runId;
  }
  const [journal, runId] = await Promise.all([
    events,
    stopDuringLookup().finally(() => writeFile(ledger + '.release', '')),
  ]);
  assert.equal(journal.at(-1).b4.runId, runId);
  await fixture.stop();
  await fixture.start();
  const reopened = (await client.request(path)).metadata.b4;
  assert.equal(reopened.generation, thread.metadata.b4.generation);
  assert.equal(reopened.turn.state, 'stopped');
  assert.equal(reopened.run.runId, runId);
  assert.equal(reopened.run.phase, 'settled');
  assert.equal(reopened.run.reason, 'user_stop');
  assert.equal(reopened.run.effectsUncertain, false);
  assert.equal((await client.request(`/runs/${runId}`)).status, 'interrupted');
  assert.deepEqual(await fixture.toolCalls(), [{ query: 'hold-for-stop' }]);
  assert.equal(fixture.assertProviderRequests().length, 1);

  const followUp = await Array.fromAsync(client.send(thread.thread_id, 'smoke-after-restart'));
  assert.notEqual(followUp.at(-1).b4.runId, runId);
  assert.equal(text(followUp), 'The same conversation continued after restart.');
  assert.deepEqual(await fixture.toolCalls(), [{ query: 'hold-for-stop' }]);
  assert.equal(fixture.assertProviderRequests().length, 2);
});

test('real B4 restart retains the same thread and continues without replaying a turn', { timeout: 90_000 }, async (t) => {
  const { fixture, client, thread } = await setup(t);
  const first = await Array.fromAsync(client.send(thread.thread_id, 'smoke-tool'));
  assert.equal(text(first), 'The real fixture lookup returned fixture-value.');
  assert.deepEqual(await fixture.toolCalls(), [{ query: 'fixture-proof' }]);
  const endpoint = fixture.url;
  await fixture.stop();
  await assert.rejects(fetch(`${endpoint}/healthz`, { signal: AbortSignal.timeout(1_000) }));
  await fixture.start();
  assert.equal(fixture.url, endpoint);
  const previous = await client.request(`/threads/${thread.thread_id}`);
  assert.equal(previous.thread_id, thread.thread_id);
  assert.equal(previous.metadata.b4.generation, thread.metadata.b4.generation);
  assert.equal(previous.metadata.b4.run.runId, first.at(-1).b4.runId);
  assert.equal(previous.metadata.b4.run.phase, 'settled');
  const [state] = await client.request(`/threads/${thread.thread_id}/history`);
  assert.ok(state.messages.some((m) => m.role === 'assistant' && m.content === text(first)));
  assert.deepEqual(await fixture.toolCalls(), [{ query: 'fixture-proof' }]);
  const followUp = await Array.fromAsync(client.send(thread.thread_id, 'smoke-after-restart'));
  assert.equal(text(followUp), 'The same conversation continued after restart.');
  assert.notEqual(followUp.at(-1).b4.runId, first.at(-1).b4.runId);
  const requests = fixture.assertProviderRequests();
  assert.equal(requests.length, 3, 'one tool round and one follow-up must not be replayed');
  assert.equal(requests[2].body.messages.filter((m) => m.role === 'user' && m.content === 'smoke-tool').length, 1);
  assert.ok(requests[2].body.messages.some((m) => m.role === 'assistant' && m.content === text(first)));
  assert.deepEqual(await fixture.toolCalls(), [{ query: 'fixture-proof' }]);
});

test('an unmatched model request fails explicitly and is rejected by the fixture assertions', { timeout: 60_000 }, async (t) => {
  const { fixture, client, thread } = await setup(t);
  const events = await Array.fromAsync(client.send(thread.thread_id, 'no-such-fixture', 'failed'));
  assert.equal(text(events), '');
  assert.equal(fixture.mock.getRequests().length, 1, 'fixture failures must not be retried');
  assert.equal(fixture.mock.getRequests()[0].response.status, 503);
  assert.throws(() => fixture.assertProviderRequests(), /Unmatched provider request/);
});
