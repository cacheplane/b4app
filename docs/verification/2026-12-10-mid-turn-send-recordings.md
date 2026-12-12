## 2026-12-10: Live recordings of a message sent during a running turn, Claude Code and Codex

What the runtimes do with a second message sent while a turn runs, recorded before change 6 of the runtime turns design ("Sending during a turn") is built. Six runs were made with the owner's logins, outside the test suite (which stays fixture-only), from small scripts in a scratch folder. Claude Code 2.1.282 was driven with the adapter's launch arguments except `--setting-sources project` and with `ENABLE_CLAUDEAI_MCP_SERVERS=false`; codex-cli 0.166.0 through `codex app-server` with the adapter's `initialize` and `thread/start`, and `turn/start` with the app's Auto preset. Nothing in the app was changed.

### Recorded

- `Tests/ClaudeAdapterTests/Fixtures/steer-mid-turn.jsonl` (43 frames): the second message written after the first tool use (`sleep 6`, line 11).
- `Tests/ClaudeAdapterTests/Fixtures/steer-turn-ends-first.jsonl` (22 frames): the second message written at the first text delta of a reply with no tools (line 6), about 30 ms before the `result`.
- `Tests/CodexAdapterTests/Fixtures/steer-mid-turn.jsonl` (18 lines): `turn/steer` sent as `sleep 6` started.
- `Tests/CodexAdapterTests/Fixtures/steer-after-turn.jsonl` (23 lines): `turn/steer` after `turn/completed`, and with a wrong `expectedTurnId` while a turn ran.
- `Tests/CodexAdapterTests/Fixtures/steer-near-end.jsonl` (14 lines): `turn/steer` right after the final answer's `item/completed`.
- `Tests/CodexAdapterTests/Fixtures/steer-first-delta.jsonl` (36 lines): `turn/steer` at a reply's first delta.

The scrub followed the 2026-11-19 recordings (the folder as `/work/proj`, the session id as `session-1`, `init` cut, signatures, thinking text, usage, rate-limit and lifecycle frames dropped), except that each Claude `result` keeps `user_message_uuids`. Each Codex steer is one line where its answer arrived: `{"request":"turn/steer","params":…,"result"|"error":…,"sentAtMs":…,"answeredAtMs":…}`. A search for the owner's name, home paths, email addresses, organisation and account fields found none.

### What Claude Code sends

- Written while a tool runs, the message is replayed (`isReplay: true`, its own uuid) right after that tool's result, with nothing else marking it, and is taken into the turn: one `result` (`num_turns` 3), whose `user_message_uuid` names the first message and whose `user_message_uuids` lists both in order. The answer honoured both, and the first message's remaining step (`ls`) still ran.
- Written while the final reply streams, it is not taken: the running turn's `result` comes first, then an `init`, the replayed frame and a second `result` whose `user_message_uuid` names it. A turn of its own, before the first turn had sent its result.
- So whether a message joins the running turn depends on whether the turn makes another model request, not on whether it has ended; the writer cannot know which. The raw stream also has `command_lifecycle` frames (queued, started, completed per uuid), dropped by the scrub as before.

### What Codex sends

- `turn/steer` mid-turn answers `{"turnId": <the running turn>}` within milliseconds and emits no `turn/started`. The message comes back at once as a `userMessage` item of the same turn, while `sleep` still ran; its `clientId` carries the request's optional `clientUserMessageId`. Both messages' steps ran and one turn ended with an answer to both. (A second `turn/start`, recorded 2026-11-19, joined the turn too but dropped the first message's command.)
- After the turn has ended: error `-32600` "no active turn to steer", nothing after it. The idle status and `turn/completed` arrive together, so steering at the idle status fails the same way.
- A wrong `expectedTurnId` while a turn runs: a different `-32600`, "expected active turn id … but found …"; the running turn is unaffected.
- Right after the final answer's `item/completed`, a steer still joins: the turn then has two final answers, and `turn/completed`'s item list keeps only the second.
- At a reply's first delta, a steer abandons that reply: it has `item/started` and deltas but never `item/completed`, and a new reply follows under a new id.

### Not checked

- A message sent while a turn waits for an approval, or while a background agent runs; Stop after a steer.
- Any of it through the app or on screen.
