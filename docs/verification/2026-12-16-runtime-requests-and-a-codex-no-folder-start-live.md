## 2026-12-16: Runtime requests and a Codex no-folder start, live

Four paths that were fixture-tested but had never run against the real runtimes, checked live on this Mac with Codex 0.166.0 (`codex-cli 0.166.0`, `/opt/homebrew/bin/codex`) and Claude Code 2.1.282, on the owner's logins. Branch `blove/live-runtime-checks`, from `origin/main` at c4d20157. B4 was not run.

### New opt-in live tests

- `Tests/CodexAdapterTests/CodexRequestsLiveTests.swift` (`B4APP_LIVE_CODEX=1`): a file-change approval approved and then declined, and a question to the owner answered, through `CodexAdapter`.
- `Tests/ClaudeAdapterTests/ClaudeQuestionLiveTests.swift` (`B4APP_LIVE_CLAUDE=1`): `AskUserQuestion` answered through `ClaudeAdapter`.
- `Tests/CoordinatorTests/NoFolderLiveTests.swift` (`B4APP_LIVE_CODEX=1`): a Codex `thread.start` with no folder through a signed-in test coordinator (the `Harness`, its own scratch PostgreSQL, runtime and data directories under `$TMPDIR`) and the real `codex`.

The Codex tests pass the model on every start and turn: `B4APP_LIVE_CODEX_MODEL`, default `gpt-6.2-sol` (the model `CodexBackgroundTaskLiveTests` uses), because the owner's configured default model is refused for a ChatGPT account. Claude ran on `sonnet`. None of them touch the owner's Codex or Claude configuration, the installed apps or the real data directories.

### Results

- **Codex file-change approval: passed** (`aFileChangeApprovalIsApprovedThenDeclined`, 32 s). The thread ran on the "Read only" preset (`on-request`, read-only sandbox). Codex sent `item/fileChange/requestApproval` for an edit in the thread's own folder; the adapter opened it as `file_change_approval`, answerable, with `allowScope: session`. Allow once: the turn completed, `approved.txt` holds `ok`, and the answer was "done". Deny: the turn completed with "The patch was declined, so `declined.txt` wasn't created.", and no `declined.txt` exists. Each turn asked exactly one request.
- **Codex question to the owner: passed only with a feature Codex keeps under development** (`aQuestionToTheOwnerIsAnswered`, 13 s on the second run). On the first run, with the installed `codex` as it is, Codex asked nothing: the turn completed after 80 s with an empty answer and no `item/tool/requestUserInput`. `codex features list` shows `default_mode_request_user_input` as "under development", false: in 0.166.0 the `request_user_input` tool is offered only in Plan collaboration mode, and the app never sets a collaboration mode (`collaborationMode` is an experimental `turn/start` field the adapter does not send). The second run started the app-server through a shim adding `-c features.default_mode_request_user_input=true` to that process alone. Codex then sent `item/tool/requestUserInput` with one question (`id: colour`, header "Colour", options Red and Blue, `isOther: true`); the adapter opened it as `user_question`, answerable; the answer `{colour: [Blue]}` went back, and the turn completed with "Blue". So the adapter's question path works against the real runtime, and the app's Codex threads cannot reach it today.
- **Claude Code `AskUserQuestion`: passed** (`anAskUserQuestionIsAnswered`, 7 s). The `can_use_tool` for `AskUserQuestion` opened as `user_question`, answerable, in the owner's turn, with one question under the synthetic id `q0` (header "Colour", options Red and Blue, `multiSelect: false`). The answer `{q0: [Blue]}` went back as the tool's answers and the turn completed with "Blue". The adapter emits no `runtime_request.resolved` for an answered request; the coordinator publishes that event itself after `respond` (`SessionService`), so this is as designed.
- **Codex thread with no folder: passed** (`aCodexThreadWithNoFolderRunsInTheFolderTheAppMade`, 19 s). `thread.start` with no folder and no environment made `<dataDir>/projects/2026-12-16-642718b7`, recorded in `appFolders`; the thread has no environment and no environment was made. The real app-server started the thread there: asked to run `pwd`, Codex answered `/private/var/folders/…/data/projects/2026-12-16-642718b7` (the same folder through `/private`), and the turn completed.

### Gates

- `swift build --build-tests`: `Build complete!`.
- The four live tests above, each run on its own with `swift test --skip-build --filter …`; the final runs of each passed.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift`: clean.
- `Scripts/docs-index.sh --check`: well formed.
- The full `swift test` was not run: this change adds only opt-in live suites, which are skipped without their variables.

### Not run, and why

- B4: its live checks are not authorized.
- The Codex question with the installed configuration as it is: Codex offers no question tool outside Plan mode, so there is nothing to answer; recorded above as the first run.
- The cards on screen (the Mac's or the phone's) for a file-change approval or a question: these were adapter and coordinator checks, not driven through the app. A coordinator started outside the app has no account, so the CLI path was not used; the no-folder check used the test harness's signed-in coordinator instead.

### Seen, not changed

- Codex's file-change approval carries only `itemId` (no `reason`, no `grantRoot`) here, so the card shows its title, "The agent wants to change files", and no file names; the changes are on the `fileChange` item the turn shows before the request.
- The existing `CodexLiveTests` pass no model, so on this Mac they run on the owner's configured default, which is refused for this account.
- Whether the app should set Plan mode, or turn on Codex's question feature, so a Codex thread can ask the owner a question is a product decision left to the owner.
