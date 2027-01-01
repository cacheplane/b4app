import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { capture, tree } from '../build/envelope.mjs'
import { ids, syntheticProject } from '../hosted/rehearse-images.mjs'

test('rehearsal requires three distinct image IDs, no pullable tags or extra words', () => {
  const [web, runtime, builder] = ['a', 'b', 'c'].map(n => 'sha256:' + n.repeat(64))
  assert.deepEqual(ids(web, runtime + ' ' + builder + '\n'), [web, runtime, builder])
  for (const bad of ['latest', builder, web, '--help', runtime + ' x'])
    assert.throws(() => ids(web, bad + ' ' + builder))
})

test('private trial copy qualifies as a different project with identical dependency descriptors', async t => {
  const root = await mkdtemp(join(tmpdir(), 'trial-images-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const source = join(root, 'copy')
  const snapshot = await syntheticProject(source)
  const trial = await capture(source)
  const starter = await capture(fileURLToPath(new URL('../example/project/', import.meta.url)))
  assert.notEqual(snapshot, tree(starter))
  assert.equal(snapshot, tree(trial))
  assert.equal(starter.size, trial.size)
  assert.ok(!starter.has('src/app/ops/review_queue/index.ts'))
  assert.ok(trial.has('src/app/ops/review_queue/index.ts'))
  for (const file of ['package.json', 'package-lock.json']) assert.deepEqual(starter.get(file), trial.get(file))
  await assert.rejects(syntheticProject(source))
})
