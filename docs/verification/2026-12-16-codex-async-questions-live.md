## 2026-12-16: Codex async questions, live on 0.178.0

D-317's live checks on this Mac, with Codex 0.178.0 (`codex-cli 0.178.0`) and the model `gpt-6.3-astra`. Branch `blove/codex-questions-options-269ad4`.

**Which `codex` ran.** The Mac's system `codex` is still 0.166.0 at `/opt/homebrew/bin/codex`; it was not upgraded, and the owner's `~/.codex/config.toml` was not touched. The tests ran a scratch npm install of `@openai/codex` 0.178.0 from the session's scratchpad. They put its `node_modules/.bin` first on `PATH` and set `CODEX_HOME` to a scratch home. That home holds a symlink to the owner's `auth.json` (no copy, nothing in the repository). The adapter found it through `PATH`, as it finds the installed one.

```bash
PATH="<scratch>/node_modules/.bin:$PATH" CODEX_HOME="<scratch>/home" B4APP_LIVE_CODEX=1 \
  B4APP_LIVE_CODEX_MODEL=gpt-6.3-astra \
  swift test --skip-build --filter 'CodexRequestsLive|AsyncQuestionLive|CodexLive|CodexBackgroundTaskLive'
```

### New opt-in live tests

- `CodexRequestsLiveTests.anAsyncQuestionIsAnsweredBySteer`: Codex is prompted to ask one question with `request_user_input_async`. The adapter opens a `user_question` request and refuses `respond` for it. The answer goes back as a steer, or as a new turn if Codex already went on. Codex must follow it, and the adapter must never end the request itself.
- `CodexRequestsLiveTests.anUnansweredAsyncQuestionStaysPending`: the same question, left unanswered. The turn gets 120 s to end and is then interrupted. In both cases the adapter must never end the request.
- `AsyncQuestionLiveTests.theOwnersAnswerReachesCodex` (`Tests/CoordinatorTests/`): the same through a test coordinator (the `Harness`, a scratch PostgreSQL). The question is stored as a pending async `user_question`, and the turn is not `waiting_for_user`. `request.respond` with the answer resolves it with source `user`, and Codex follows the answer.
- Removed: `aQuestionToTheOwnerIsAnswered`, which turned on 0.166.0's under-development `default_mode_request_user_input` through a shim. The app never sets that flag.

### Results

- **Async question answered by steer: passed** (9.5 s). Codex sent one `agentMessage` with `delivery: "async"` and one question, "Which colour do you prefer?", with the options Red and Blue. The adapter opened it as `user_question`, answerable, with `request.async: true`, and request id = item id. `respond` threw. The turn was still running, so the answer "Which colour do you prefer? Blue" went as `turn/steer`. The turn completed with "Blue". No resolve or expiry came from the adapter.
- **Async question through the coordinator: passed** (10.2 s). The stored request was the async `user_question`, and the turn was not `waiting_for_user`. `request.respond` resolved it with source `user`. The thread had one turn, completed, answering "Blue", and no request was left pending.
- **Async question left unanswered: passed on the second run** (132.8 s). The first run expected the turn to end after Codex's wait, and timed out at 300 s. After asking, Codex had started a `sleep` item and was still in it. The test was changed to allow 120 s and then interrupt. On the second run Codex again sat in a `sleep` item past 120 s. The interrupt ended the turn as `cancelled`, and the adapter never ended the question. So, told not to guess, Codex 0.178.0 can hold a turn open waiting for the answer. In the earlier probes, a question it chose to ask on its own went on after about 30 s.
- **Existing Codex suites on 0.178.0:**
  - `handshakeAccountThreadTurnInterruptAndReopen` passed (10.9 s);
  - `runtimeChoiceAppliesLive` passed (10.0 s);
  - `aFileChangeApprovalIsApprovedThenDeclined` passed (23.1 s);
  - background terminals check 7 passed (18.0 s): a sub-agent's terminal was listed only under the child, before and after the parent's completed activity;
  - check 8 passed (163.9 s): no idle unload;
  - `commandApprovalRoundTrip` was skipped (it needs `B4APP_LIVE_CODEX_APPROVALS=1`; not run here).
- **Background terminals check 9: the exit codes moved.** Every late completion still read `failed`, and closing app-server's stdin still ended its terminals with nothing on the wire and an exit of 0. The codes, over three runs:

  | Ending | 0.166.0 (D-309) | 0.178.0 run 1 | run 2 | run 3 |
  | --- | --- | --- | --- | --- |
  | `terminate` | -1 or 137 | 1 | 137 | 137 |
  | `clean` | -1 | 143 | 1 | 143 |
  | the model's Ctrl-C | 130 or 1 | 1 | 1 | 130 |
  | outside SIGTERM | 143 (1 once) | 1 | 143 | 143 |

  The first two runs failed only on these codes. The expected sets were then widened to what 0.178.0 gives, and run 3 passed (83.3 s). The app's own Stop is unaffected: a pending Stop wins as `userStop` whatever the code, and the app never calls `clean`. An ending the app didn't ask for (the model stopping its own terminal, or an outside kill) reads `failed` more often than on 0.166.0. That is D-309's exit-1 limit, now more common. `CodexTerminals.outcome` is unchanged. -1 was not seen on 0.178.0, but three runs don't show it gone, so its case stays.

### Gates

See the PR's checks and the list in D-317. Locally:

- `swift build --build-tests`;
- the full `swift test` in CI's two processes;
- `swift format lint --strict`;
- `Scripts/docs-index.sh --check`;
- the hub's `cargo test --workspace --locked`, `cargo fmt --check` and `cargo clippy -D warnings`;
- both `xcodebuild` builds;
- the iOS layout `TabStripTests` (5 of 5).

### Not run, and why

- `commandApprovalRoundTrip`: gated on `B4APP_LIVE_CODEX_APPROVALS`, and not part of this change.
- The phone's swipe-to-dismiss on a real APNs notification: the Simulator gets no real push, and the spool's `simctl push` can't swipe. The path is covered by the fixture tests (`QuestionDismissalsTests`) and the app build.
- Dark-mode phone screenshots: the layout tests run in light mode only. The Mac's card and chip are in `docs/screenshots/` in light and dark.
