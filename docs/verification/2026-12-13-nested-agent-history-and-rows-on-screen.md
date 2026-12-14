## 2026-12-13: A nested Claude Code agent read from history, and agent rows drawn on the Mac and the iPhone Simulator (D-284, D-289)

Two of the cells `docs/verification/2026-12-13-r11-1-rescored.md` left uncovered: a nested agent live, and the rebuilt rows drawn on screen. The third, a live thread with no cached rows, stays uncovered: the CLI still has no import of an existing session. Nothing here changes code; R11.1 stays Pass.

### A nested agent, live, at the adapter

- Claude Code 2.1.282, real inference, `claude -p` in a scratch folder of two text files, asked to start one sub-agent that itself starts one sub-agent to read both files with Read. It did: the first agent's only tool call was `Agent`, and the second read both files.
- On disk both agents sit flat in `<session>/subagents/`: `agent-<a>.jsonl` and `.meta.json` (`toolUseId` the main transcript's `Agent` call, `spawnDepth` 1), and `agent-<b>` (`toolUseId` the `Agent` call inside the first agent's file, `parentAgentId` the first agent, `spawnDepth` 2).
- Read through the adapter's own history path (`ClaudeAdapter.agentTranscripts(beside:sessionId:)` and `ClaudeTurnTracker.snapshotItems`, from a scratch test that was not committed), the session gave 12 rows: the message; the outer `Agent` call at the top level; the inner `Agent` call under it; both `Read` steps under the inner call; each agent's thinking and final text under its own call; and the answer at the top level. No native id appeared twice.
- Not covered: the same session through the coordinator's reconcile and on screen, live. The rows below are those rows, seeded.

### The rows on screen

- That session's rows (the nested agent's, with ids and parents as the adapter gave them) and a second turn whose agent has nothing under it were seeded into the repository's UI harnesses: `./Scripts/test-macos-smoke.sh` (the Mac's real views over a real coordinator) and `./Scripts/test-ios-layout.sh` (the phone's real views on an iPhone 17 Pro Simulator, from mirror changes). Scratch UI tests opened each turn's activity line and both agents, and captured light and dark. Neither the seed nor the tests were committed.
- Mac, both modes: "1 step · 40s"; under it "Agent: Spawn nested file reader · 1 step", under that "Agent: Read two text files · 2 steps" with its two Read rows and a Thought, then each agent's final text and its call's output, one level in per agent. The second turn read "Agent: Count Swift files in src · No steps recorded" (D-289).
- iPhone, both modes (the seed without the two thinking rows): the same nesting, each agent one level further in, the rows' Hide at the right edge, and nothing clipped on the narrow screen. The second turn's agent was below the fold and not captured.
- **Finding.** An opened agent from history draws its result twice: its final message (D-284 adds it) and then the call's output (the agent's result, which Claude Code's `tool_result` holds), with the same words. A thread seen only live draws the output once, since the stream never sends the agent's final text. S3; not fixed here.
- Not covered: a live thread reconciled with no cached rows, the rows on a device, and VoiceOver.
