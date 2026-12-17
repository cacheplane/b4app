import assert from 'node:assert/strict';
import test from 'node:test';
import { parseEvents } from './sse.mjs';

test('SSE parsing preserves UTF-8 and CRLF frames across arbitrary byte boundaries', async () => {
  const delta = {
    type: 'event', method: 'messages',
    params: { data: { event: 'content-block-delta', index: 0, delta: { type: 'text-delta', text: 'café' } } },
  };
  const completed = { type: 'event', method: 'lifecycle', params: { data: { event: 'completed' } } };
  const bytes = new TextEncoder().encode(
    ': ping\r\n\r\n' + [delta, completed].map((data, index) =>
      `id: ${index + 1}\r\nevent: message\r\ndata: ${JSON.stringify(data)}\r\n\r\n`
    ).join(''),
  );
  async function* fragments() {
    for (const byte of bytes) yield Uint8Array.of(byte);
  }
  assert.deepEqual(await Array.fromAsync(parseEvents(fragments())), [
    { event: 'message', data: delta }, { event: 'message', data: completed },
  ]);
});
