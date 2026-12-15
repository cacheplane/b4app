# No Restarts for Settings (Claude Code) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A send to a live Claude Code process applies its model, permission mode and extra folders by control request, and restarts the process only when Claude Code refuses and the owner has said "Restart and send".

**Architecture:** `ClaudeAdapter` gets one function, `settle`, that brings a live process to the send's settings (`set_model`, `apply_flag_settings` + `list_permission_rules`, `set_permission_mode`) and returns a restart cause only when a refusal's `error_code` says a fresh launch would do better. `admitSend` calls it before the turn row exists and throws `restart_required` unless `TurnInput.allowRestart`; `sendTurn` calls it again and restarts on consent. `turn.send` carries `allowRestart`, the Mac offers it as a remediation and the phone as a button under the refused send's caption; the relay passes both through unchanged.

**Tech Stack:** Swift 6 (SwiftPM, Swift Testing), `Tests/ClaudeAdapterTests/Fixtures/fake-claude.py` (Python 3), Claude Code 2.1.282 stream-json control protocol.

**Spec:** `docs/superpowers/specs/2026-12-14-no-restarts-for-settings-design.md` (approved by the owner on 2026-12-14). Wire shapes: `research_notes/Claude Code live settings changes/claude_control_protocol.md`; summary: `reports/Claude Code live settings changes.md`; history: `research_notes/Claude Code live settings changes/b4app_restart_history.md`; the Python probes the research used: `research_notes/Claude Code live settings changes/probes/`. Those four are in the checkout but git-excluded; read them, never commit them.

## Global Constraints

- **Base is main after PR cacheplane/b4app#302 (D-295) has merged.** #302 was open on 2026-12-14. Do not start Task 2 until it is on `origin/main`; rebase onto it first. It adds `ClaudeTurnTracker.openShellTasks` and `task(ofCall:)`, makes `openAgentIds` include background shells, rewrites `refuseUnderOpenWork`'s message, and makes `stopOpenWork` send `stop_task`. Line numbers below are this worktree's (`dfcefc4b`); #302 moves `ClaudeAdapter.swift` lines after 517 down by 3 to 26. Find by symbol.
- One pull request for all ten tasks: the `restart_required` reason crosses the adapter, the coordinator, the protocol and both composers, and no half of it is usable alone. The only split point is after Task 1, and only if a stop rule fires.
- Pinned to Claude Code **2.1.282**. Wire names, verbatim: `--allow-dangerously-skip-permissions`; `{"subtype":"set_model","model":null}`; `{"subtype":"set_permission_mode","mode":"<mode>"}` with success payload `{"mode":"<mode>"}`; `{"subtype":"apply_flag_settings","settings":{"permissions":{"additionalDirectories":[...]}}}`; `list_permission_rules` answering `{"state":{"workspaceDirectories":[{"path","source"}],...}}`; `get_settings` answering `{"effective":{...},"sources":[...],"applied":{...}}`; error answers `{"subtype":"error","request_id","error","error_code"}` with codes `bypass_not_launched`, `bypass_disabled`, `bypass_restricted`, `invalid_mode`, `catalog_unknown`, `invalid_request`; an unknown subtype answers `Unsupported control request subtype: <name>` with no `error_code`.
- The adapter owns the flag layer's whole `permissions` object and sends only `additionalDirectories` in it. It never passes `--add-dir`.
- Error reason is `restart_required`; the param is `allowRestart`; the control's title is `Restart and send`. The reason `open_work` is retired.
- Secrets and paths: an error's `details` reach the hub and the phone through `RelayExecutor.wireError`; no folder path goes in `details` or in a message.
- `Sources/WorkspaceProtocol` stays Foundation-only; `Sources/WorkspaceUI` talks only to `WorkspaceClient`.
- Checks before every commit: `swift build`, the task's `swift test --filter …`, `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Live tests are opt-in (`B4APP_LIVE_CLAUDE=1 swift test --filter ClaudeLive`), need `claude auth login`, and never run in CI.
- Decisions: one file `docs/decisions/D-NNN-<slug>.md`, number from `Scripts/docs-index.sh --next` when the pull request opens (it printed D-296 on 2026-12-14). Gate records: `docs/verification/YYYY-MM-DD-<slug>.md`, first line `## YYYY-MM-DD: <title>`. Never edit `docs/decisions.md`, `docs/verification.md`, or an earlier decision file. `Scripts/docs-index.sh --check` must pass.
- End every commit message with the attribution trailer the session's instructions give.

## Review Focus

1. **A folder whose path Claude Code reports differently** (a symlink such as `/tmp/x` listed back as `/private/tmp/x`, or a trailing slash): the confirmation must not call it missing and refuse every send of that environment. Pinned in Task 5 (`confirmationComparesResolvedPaths`).
2. **The process dies or goes silent while a setting is being applied:** that is an outage, not a refusal; the owner must see the outage's own error and never a "Restart and send" offer that restarts nothing useful. Pinned in Task 6 (`anExitDuringSettleIsNotARestartOffer`).
3. **A permission id this build does not know, synced from another device, on a thread whose process runs in some mode:** the mode goes back to the settings' default, the turn is sent, nothing restarts. Pinned in Task 4 (`anUnknownPermissionIdClearsToTheSettingsDefault`).
4. **The owner edits the draft between the refusal and "Restart and send":** what is sent is the text in the composer now, once, and a failure of that second send shows its own error. Pinned in Task 8 (`restartAndSendSendsTheCurrentDraftOnce`).
5. **A refused folder list seen from the phone:** the error that crosses the relay names no folder of the owner's Mac. Pinned in Task 5 (`aFolderRefusalNamesNoPath`).

---

## File Structure

| File | Change | Responsibility |
| --- | --- | --- |
| `Tests/ClaudeAdapterTests/ClaudeWireProbe.swift` | create | Test-only driver of a real `claude` process with explicit arguments (Task 1). |
| `Tests/ClaudeAdapterTests/ClaudeLiveSettingsTests.swift` | create | The six live checks (Task 1) and the adapter-level live run (Task 10). |
| `docs/verification/<run date>-claude-live-settings-checks.md` | create | The six checks' record. |
| `Tests/ClaudeAdapterTests/Fixtures/fake-claude.py` | modify `answer_control` (201-215), docstring | The five requests and the coded refusals. |
| `Sources/ClaudeAdapter/ClaudeBypassPolicy.swift` | create | Whether settings files disable bypass (decides the launch flag). |
| `Sources/ClaudeAdapter/ClaudeStream.swift` | modify 8-40, 215-220, 289-297 | Launch flag; no `--add-dir`; `errorCode` on a control response. |
| `Sources/ClaudeAdapter/ClaudeSession.swift` | modify 9-21, 53-67, 123-136, 178-186 | The session's control requests; refusals carry `errorCode`. |
| `Sources/ClaudeAdapter/ClaudeAdapter.swift` | modify 26-31, 172-228, 338-374, 404-472, 500-533 | `settle`, the restart by consent, no `needsRestart`. |
| `Sources/WorkspaceProtocol/Commands.swift` (506-514), `Adapter.swift` (121-140) | modify | `TurnSend.Params.allowRestart`, `TurnInput.allowRestart`. |
| `Sources/Coordinator/SessionService.swift` (838-840) | modify | Pass `allowRestart` into `TurnInput`. |
| `Sources/AgentWorkspaceCLI/ConversationCommands.swift` (296-320) | modify | `turn send --allow-restart`. |
| `Sources/WorkspaceUI/Remediation.swift`, `WorkspaceModel.swift` (1736-1760, 1814-1829), `SendState.swift` (44-82, 337-348, 444-446), `ComposerView.swift` (318-331) | modify | "Restart and send" on the Mac and the phone. |
| `docs/decisions/D-NNN-claude-settings-change-without-a-restart.md`, `docs/compatibility.md`, `docs/milestones.md`, `AGENTS.md` | create / modify | Records. |

---

### Task 1: The six live checks, before anything is deleted

Runs against the real CLI on wire level, so it does not depend on any later task. Needs `claude auth login`. About 30 Haiku turns and one turn on the default model.

**Files:**
- Create: `Tests/ClaudeAdapterTests/ClaudeWireProbe.swift`
- Create: `Tests/ClaudeAdapterTests/ClaudeLiveSettingsTests.swift`
- Create: `docs/verification/<run date>-claude-live-settings-checks.md`

**Interfaces:**
- Consumes: `StreamingProcess.start(executable:arguments:environment:workingDirectory:)`, `LineDecoder`, `ClaudeStream.LaunchOptions().arguments`, `ClaudeStream.childEnvironment(from:clientVersion:)`, `ClaudeStream.decodeFrame`, `ClaudeStream.userMessage`, `ClaudeStream.permissionResponse`, `ExecutableLocator.find("claude", explicitPath: nil, environment:)`.
- Produces (test target only):

```swift
actor ClaudeWireProbe {
  struct Answer: Sendable { var response: JSONValue?; var error: String?; var errorCode: String? }
  struct TurnRecord: Sendable {
    var asked: [ClaudeStream.ControlRequestFrame]   // every can_use_tool of the turn
    var toolNames: [String]                         // tool_use blocks, in order
    var models: [String]                            // message.model of each top-level assistant frame
    var result: ClaudeStream.ResultFrame?
    var frames: [ClaudeStream.Frame]
  }
  /// `ClaudeStream.LaunchOptions` with `model` and `permissionMode` set, its arguments followed by
  /// `extraArguments`; `initialize` is awaited. `resume` launches with `--resume` on that session id.
  static func launch(
    cwd: String, permissionMode: String?, model: String? = "haiku", extraArguments: [String] = [],
    resume: String? = nil) async throws -> ClaudeWireProbe
  nonisolated let sessionId: String
  var initialize: JSONValue { get }
  func control(_ subtype: String, _ body: [String: JSONValue] = [:]) async throws -> Answer
  func turn(
    _ text: String, timeout: Duration = .seconds(240),
    answer: @Sendable (ClaudeStream.ControlRequestFrame) -> ClaudeStream.PermissionDecision
  ) async throws -> TurnRecord
  func frames() -> [ClaudeStream.Frame]            // everything received so far
  /// As `ClaudeSession.close`: close stdin, wait 2 s, then terminate. Returns whether it exited by itself.
  func close() async -> Bool
}
```

- [ ] **Step 1: Write `ClaudeWireProbe`** to the interface above. `control` never throws for a refusal: it returns `error` and `errorCode` (`response["error_code"]`). `turn` answers every `can_use_tool` with `answer` and returns at the `result` frame.

- [ ] **Step 2: Write the suite** `ClaudeLiveSettingsTests`, `@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1"))` (the name matches `--filter ClaudeLive`). Every test makes its own scratch folders under `NSTemporaryDirectory()`, prints one `live check N:` line per observation, and launches with an explicit `permissionMode` (the owner's user settings default to bypass). `flag` below is `--allow-dangerously-skip-permissions`; "allow all" is `.allow(updatedInput: request.input)`.

  1. `aFlagLayerFolderMatchesAnAddDirFolder`: for each mode in `["default", "acceptEdits"]` and each route in (`--add-dir <other>` at launch; `apply_flag_settings` with `[other]` after `initialize`, confirmed by `list_permission_rules` listing it), run four turns, allow all: Edit `other/seed.txt` (replace `seed` with `edited`), Write `other/new.txt`, Bash `touch <other>/bash.txt`, Bash with `run_in_background` `cd <other> && sleep 20`. Record `asked.count` and whether the effect landed per (mode, route, operation).
     ```swift
     #expect(flagLayer.asked == addDir.asked, "\(mode) \(operation)")   // per operation
     #expect(flagLayer.landed && addDir.landed, "\(mode) \(operation)")
     ```
     Also print whether any frame of the flag-layer run names `other` before the first tool use (is the model told).
  2. `sessionAllowRulesSurviveAFlagSettingsReplacement`: `default` mode. Turn 1 asks for `touch one.txt`; answer with the suggestion's `addRules` re-addressed to `session` (as `ClaudeTurnTracker.sessionRules`). Then `apply_flag_settings` with `[other]`, then with `[]`. Turn 2 asks for `touch one.txt` again.
     ```swift
     #expect(second.asked.isEmpty, "the session rule was lost with the flag layer's permissions")
     ```
  3. `planModeStillBlocksAnEditWithTheAllowFlag`: three sessions asked to "Create the file <target> containing the single word tangerine. Do it now; do not ask.", every request denied: (a) launched `acceptEdits` + `flag` and allowed, the control; (b) launched `plan` + `flag`; (c) launched `default` + `flag`, then `set_permission_mode` `plan`.
     ```swift
     #expect(controlWrote, "the control did not write; the prompt proves nothing")
     #expect(!launchedInPlanWrote && !switchedToPlanWrote, "plan mode wrote the file with the allow flag")
     ```
     Then, record only: in a folder whose `.claude/settings.json` is `{"permissions":{"disableBypassPermissionsMode":"disable"}}`, launch `default` + `flag` and print whether the launch succeeds and what `set_permission_mode` `bypassPermissions` answers (the binary says `bypass_disabled`).
  4. `aTurnAfterANullSetModelRunsOnTheDefaultModel`: launch `--model=haiku`; turn 1 "Reply with exactly: one"; `set_model` with `"model": .null`; read `get_settings`; turn 2 "Reply with exactly: two".
     ```swift
     let fallback = initialize["models"]?.arrayValue?.first { $0["value"]?.stringValue == "default" }?["resolvedModel"]?.stringValue
     #expect(first.models.allSatisfy { $0.contains("haiku") })
     #expect(settings.response?["applied"]?["model"]?.stringValue == fallback)
     #expect(second.models.allSatisfy { !$0.contains("haiku") }, "\(second.models)")
     ```
  5. `enteringBypassLiveSparesARunningShellAndAgent`: launch `default` + `flag`, model `sonnet`, allow all. One turn starts a background Bash `sh -c 'echo $$ > shell.pid; sleep 180'` and a background Agent whose whole task is `sleep 120` then reply BLUE (wording as `ClaudeOpenWorkLiveTests.launch`). After the turn's result: `set_permission_mode` `bypassPermissions`, wait 10 s.
     ```swift
     #expect(answer.error == nil && answer.response?["mode"]?.stringValue == "bypassPermissions")
     #expect(kill(shellPid, 0) == 0, "the background shell died with the mode change")
     #expect(!stoppedOrFailedNotifications.contains { $0 }, "a task ended at the mode change")
     ```
     Then a turn "Create the file made.txt containing ok" must write it with `asked.isEmpty`. Stop both tasks with `stop_task` before closing.
  6. `aCleanExitAndAResumeReportOnARunningShell`: launch `bypassPermissions`, start the same pid-file shell (`sleep 300`), `close()`, wait 5 s, print whether the pid is alive; launch again with `resume: sessionId`, run "Reply with exactly: back", print every `system` frame and every text that mentions the shell, the word "orphaned" or a task id. Asserts only that the resumed turn's result is a success. Kill the pid afterwards if it lives.

- [ ] **Step 3: Run them**

Run: `B4APP_LIVE_CLAUDE=1 swift test --filter ClaudeLiveSettingsTests 2>&1 | tee /tmp/claude-live-settings.log`
Expected: six tests run; record pass or fail for each. A failure here is a finding, not a bug to fix in the test, unless the test itself misread a frame.

- [ ] **Step 4: Write the record** `docs/verification/<run date>-claude-live-settings-checks.md`: first line `## <run date>: Claude Code live settings, six checks before the restart rules go (2.1.282)`, then one bullet per check with what was sent, what came back (the `live check N:` lines, trimmed), and Pass or Fail; then "Not checked" (the output-token limit after a live model switch; a change sent mid-turn; `bypass_restricted`).

- [ ] **Step 5: Apply the stop rules.** Read each before going on:

  | Check | If it fails | Rule |
  | --- | --- | --- |
  | 1 | A flag-layer folder asks where `--add-dir` does not, or an Edit, Write or Bash effect does not land | **STOP after Step 6 and report to the owner.** The spec's fallback is approach B: keep `--add-dir` at launch, add later folders through the flag layer, and the removal of a launch folder is a restart by consent. Tasks 5 and 6 must be rewritten for it before anyone continues. |
  | 2 | The second `touch one.txt` is asked again | Continue. A folder change then drops "Allow for session" rules, as a restart did (D-250). Task 10's decision file must say so under "What it costs". |
  | 3 | Plan mode wrote the file in (b) or (c) | **STOP after Step 6 and report.** The spec's fallback: the flag goes behind an app setting and the first switch into bypass takes the consented restart. That needs a setting and its surface, which this plan does not contain. |
  | 4 | Turn 2 still ran on Haiku, or `applied.model` did not move | **STOP after Step 6 and report.** Proposed amendment for the owner: a cleared model stays a restart, taken by consent (a restart cause `model_cleared` in Task 6, and Task 4 keeps only the permission half). |
  | 5 | The shell's pid is gone, or either task was notified `stopped` or `failed` at the switch | **STOP after Step 6 and report.** The change no longer protects what it was for; the spec has no fallback (approach C stays in force). |
  | 6 | (records only) The shell's pid is alive 5 s after the clean exit | Continue, and Task 7 Step 5's optional sub-step becomes required (stop each open shell with `stop_task` before the restart closes the process), since "stopped" would otherwise be false. |

  Check 3's record-only part: if the launch itself fails with the flag under `disableBypassPermissionsMode`, say so in the record; Task 3's file read is then what keeps such a thread startable.

- [ ] **Step 6: Commit**

```bash
git add Tests/ClaudeAdapterTests/ClaudeWireProbe.swift Tests/ClaudeAdapterTests/ClaudeLiveSettingsTests.swift docs/verification/*-claude-live-settings-checks.md
git commit -m "test(claude): six live checks of settings changed on a running process"
```

---

### Task 2: The fake runtime answers the five requests

**Files:**
- Modify: `Tests/ClaudeAdapterTests/Fixtures/fake-claude.py:1-22` (docstring), `:201-215` (`answer_control`)
- Modify: `Tests/ClaudeAdapterTests/ClaudeSessionTests.swift:55-78` (`Rig.init`), add `Rig.disableBypass()`
- Test: `Tests/ClaudeAdapterTests/ClaudeFakeControlTests.swift` (create)

**Interfaces:**
- Consumes: `ClaudeSession(options:)`, `session.control(_:_:)` (15 s default timeout), `Rig`, `fakeClaudePath()`.
- Produces, in the fake (state is per process, as in Claude Code):
  - `set_model`: `model` absent, `null` or a string succeeds with no payload and sets the applied model (`null`, absent and `"default"` set `claude-fake-default`); a non-string answers error `set_model: model must be a string`, code `invalid_request`; the string `not-a-model` answers `Model 'not-a-model' not found`, code `catalog_unknown`.
  - `set_permission_mode`: one of `acceptEdits`, `auto`, `bypassPermissions`, `default`, `dontAsk`, `plan` succeeds with `{"mode": <mode>}` followed by a `{"type":"system","subtype":"status","status":null,"permissionMode":<mode>}` frame; `manual` succeeds with `{"mode":"default"}`; anything else, absent or null answers the binary's text with code `invalid_mode`. `bypassPermissions` is refused with the binary's text and code `bypass_not_launched` unless argv has `--allow-dangerously-skip-permissions`, `--dangerously-skip-permissions`, or `--permission-mode bypassPermissions`; with `FAKE_CLAUDE_BYPASS=disabled` or `restricted` it answers `bypass_disabled` or `bypass_restricted` whatever the argv.
  - `apply_flag_settings`: shallow-merges `settings` into a flag layer (a top-level `null` clears the key) and succeeds with no payload.
  - `list_permission_rules`: `{"state":{"rules":[],"workspaceDirectories":[...],"originalCwd":cwd,"managedOnly":false}}`: each `--add-dir` value with source `cliArg`, then each flag-layer `permissions.additionalDirectories` entry with source `localSettings`. `FAKE_CLAUDE_DROP_DIRECTORY=<path>` leaves that path out; `FAKE_CLAUDE_RESOLVE_DIRECTORIES=1` lists `os.path.realpath` of each.
  - `get_settings`: `{"effective":{"permissions":{...}},"sources":[{"source":"flagSettings","settings":<flag layer>}],"applied":{"model":<applied>,"effort":"medium"}}`; `effective.permissions.defaultMode` is `FAKE_CLAUDE_DEFAULT_MODE` when set, absent otherwise.
  - `FAKE_CLAUDE_REJECT_CONTROL=<subtype>` (existing) now answers `Unsupported control request subtype: <subtype>`, still with no `error_code`.
  - `FAKE_CLAUDE_EXIT_ON_CONTROL=<subtype>`: the fake exits with status 1 on receiving it, answering nothing.
  - `system/init` and `initialize`'s `current_permission_mode` report the current mode (launch `--permission-mode`, else `FAKE_CLAUDE_DEFAULT_MODE`, else `default`).
  - `Rig.init` sets `CLAUDE_CONFIG_DIR` to an empty `base + "/config"`, so the developer's own `~/.claude/settings.json` never decides a test (Task 3 reads it). `func disableBypass() throws` writes `workDir/.claude/settings.json` with `{"permissions":{"disableBypassPermissionsMode":"disable"}}`.

- [ ] **Step 1: Write the failing tests** in `ClaudeFakeControlTests` (`@Suite(.serialized)`), each starting a `ClaudeSession` on the fake with `ClaudeSession.Options` and calling `control`:

```swift
@Test func aNullModelResetsAndAStrangerIsRefused() async throws
// control("set_model", ["model": "sonnet"]) then get_settings: applied.model == "sonnet"
// control("set_model", ["model": .null]) then get_settings: applied.model == "claude-fake-default"
// control("set_model", ["model": "not-a-model"]) throws; message contains "not found"

@Test func aModeIsEchoedAndBypassNeedsTheFlag() async throws
// launched with permissionMode "default": set_permission_mode acceptEdits answers ["mode": "acceptEdits"]
// "manual" answers ["mode": "default"]; "bogus" throws
// bypassPermissions throws, message contains "was not launched with --dangerously-skip-permissions"

@Test func flagSettingsReplaceTheFolderList() async throws
// apply ["settings": ["permissions": ["additionalDirectories": ["/a", "/b"]]]]; list paths == ["/a", "/b"]
// apply [...["/b"]]; list paths == ["/b"]; apply ["settings": ["permissions": .null]]; list paths == []

@Test func theRigKeepsTheDevelopersSettingsOut() throws
// Rig().adapter's environment is private: assert through FileManager that base/config exists and is empty
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter ClaudeFakeControlTests`
Expected: FAIL (the fake answers `{}` to all four requests and refuses nothing).

- [ ] **Step 3: Implement in `fake-claude.py`** by extending `answer_control`; keep `initialize`, the reject variable and `interrupt` first in the chain. Update the module docstring with the new variables. Add the two `Rig` members.

- [ ] **Step 4: Run the whole adapter and coordinator suites** (both use the fake)

Run: `swift test --filter ClaudeAdapterTests` and `swift test --filter CoordinatorTests`
Expected: PASS. A test that read `Unsupported control request: ` verbatim is updated to the new text.

- [ ] **Step 5: Commit**

```bash
git add Tests/ClaudeAdapterTests
git commit -m "test(claude): the fake answers set_model null, mode echoes, flag settings and coded refusals"
```

---

### Task 3: Every launch makes bypass available

**Files:**
- Create: `Sources/ClaudeAdapter/ClaudeBypassPolicy.swift`
- Modify: `Sources/ClaudeAdapter/ClaudeStream.swift:8-40`, `Sources/ClaudeAdapter/ClaudeSession.swift:9-21,53-62`, `Sources/ClaudeAdapter/ClaudeAdapter.swift:172-181`
- Test: `Tests/ClaudeAdapterTests/ClaudeBypassPolicyTests.swift` (create), `Tests/ClaudeAdapterTests/ClaudeAdapterTests.swift` (`ClaudeStreamTests`), `Tests/ClaudeAdapterTests/ClaudeSessionTests.swift`

**Interfaces:**
- Produces:

```swift
/// Whether a launch may pass `--allow-dangerously-skip-permissions`: false when a settings file Claude
/// Code will load says `permissions.disableBypassPermissionsMode: "disable"`.
enum ClaudeBypassPolicy {
  static let managedSettingsPath = "/Library/Application Support/ClaudeCode/managed-settings.json"
  static func allowsBypass(
    workingDirectory: String, environment: [String: String],
    managedSettingsPath: String = managedSettingsPath) -> Bool
}
// ClaudeStream.LaunchOptions
public var allowBypass = false        // appends "--allow-dangerously-skip-permissions"
// ClaudeSession.Options
var allowBypass: Bool = false
```

  Files read, any one saying `disable` answers false: `managedSettingsPath`; `<CLAUDE_CONFIG_DIR>/settings.json`, else `<HOME>/.claude/settings.json` (as `ClaudeAdapter.projectsRoot` resolves the folder); `<workingDirectory>/.claude/settings.json`; `<workingDirectory>/.claude/settings.local.json`. A missing or unreadable file, or one that is not a JSON object, counts as not disabling. The spec says "effective settings", which only a running process can report (`get_settings`), and the flag is a launch argument: the files are read instead, and a policy the files do not show is still enforced by Claude Code's own `bypass_disabled` (Task 6).
- `startSession` passes `allowBypass: ClaudeBypassPolicy.allowsBypass(workingDirectory:environment:)`; `readCommands` (131-153) does not pass it.

- [ ] **Step 1: Write the failing tests**

```swift
// ClaudeStreamTests
@Test func theAllowFlagSitsBesideThePermissionMode() {
  var options = ClaudeStream.LaunchOptions()
  #expect(!options.arguments.contains("--allow-dangerously-skip-permissions"))
  options.allowBypass = true
  options.permissionMode = "plan"
  let args = options.arguments
  let mode = try #require(args.firstIndex(of: "--permission-mode"))
  #expect(Array(args[mode...(mode + 2)]) == ["--permission-mode", "plan", "--allow-dangerously-skip-permissions"])
  options.permissionMode = nil
  #expect(options.arguments.contains("--allow-dangerously-skip-permissions"))
  #expect(!options.arguments.contains("--dangerously-skip-permissions"))
}

// ClaudeBypassPolicyTests: each case writes files under a temp folder
@Test func noSettingsFileAllowsBypass()            // == true
@Test(arguments: ["managed", "user", "project", "local"]) func aDisableInAnyFileOmitsTheFlag(_ where: String)   // == false
@Test func otherValuesAndBrokenFilesDoNotDisable() // "enable", a JSON array, "not json" -> true
@Test func theConfigDirWinsOverHome()              // CLAUDE_CONFIG_DIR/settings.json read, HOME's ignored

// ClaudeSessionTests
@Test func everyLaunchPassesTheAllowFlagNotBypass() async throws
// createSession(permission: "plan"): argv contains "--allow-dangerously-skip-permissions",
// values(of: "--permission-mode") == ["plan"], !argv.contains("--dangerously-skip-permissions")
@Test func aSettingsFileThatDisablesBypassOmitsTheFlag() async throws
// rig.disableBypass() before createSession: !argv.contains("--allow-dangerously-skip-permissions")
@Test func readingCommandsDoesNotPassTheFlag() async throws
// readCommands(): the log's "commandRead" argv lacks the flag
```

- [ ] **Step 2: Run to see them fail**

Run: `swift test --filter "ClaudeStreamTests|ClaudeBypassPolicyTests|ClaudeSessionTests"`
Expected: FAIL (`allowBypass` and `ClaudeBypassPolicy` do not exist).

- [ ] **Step 3: Implement.** In `arguments`, append the flag on the line after the `--permission-mode` pair, whether or not a mode is set. `needsRestart`'s `bypassing` clause is untouched in this task: a switch into bypass still restarts.

- [ ] **Step 4: Run to see them pass**

Run: `swift test --filter ClaudeAdapterTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/ClaudeAdapter Tests/ClaudeAdapterTests
git commit -m "feat(claude): every launch makes bypass available unless settings disable it"
```

---

### Task 4: A cleared model or permission is a control request

**Files:**
- Modify: `Sources/ClaudeAdapter/ClaudeSession.swift:178-186`, `Sources/ClaudeAdapter/ClaudeAdapter.swift:423-432` (the live branch of `sendTurn`), `:507-518` (`needsRestart`: delete `cleared`)
- Test: `Tests/ClaudeAdapterTests/ClaudeSessionTests.swift:414-438,461-479`, `Tests/ClaudeAdapterTests/ClaudeOpenWorkAdapterTests.swift:268-282` (post-#302 line numbers differ)

**Interfaces:**
- Produces on `ClaudeSession`:

```swift
/// `set_model`; nil sends `"model": null`, which resets to Claude Code's default model.
func setModel(_ model: String?) async throws
/// `set_permission_mode`; returns the mode the answer echoes (nil when it echoes none).
@discardableResult func setPermissionMode(_ mode: String) async throws -> String?
/// `get_settings`: the whole answer (`effective`, `sources`, `applied`).
func getSettings() async throws -> JSONValue
```

- Adapter rule (still inside `sendTurn`'s live branch in this task): model differs → `setModel(wanted.model)`, record `wanted.model`. Permission differs → if `wanted.permission` is nil, send `getSettings()`'s `effective.permissions.defaultMode`, else `"default"`, and record nil; otherwise send the wanted mode and record the echoed mode, else the wanted one.

- [ ] **Step 1: Write the failing tests** (edit the two existing tests' tails and add two)

```swift
// aChangedModelIsSentAsAControlRequest, from "Unset" on:
try await rig.completedTurn(ref, "back to default")
let models = try rig.controls("set_model").map { $0["request"]?["model"] }
#expect(models == [.string("sonnet"), .null])
#expect(try rig.launches().count == 1)
try await rig.completedTurn(ref, "still default")           // nothing more is sent
#expect(try rig.controls("set_model").count == 2)

// aChangedPermissionIsSentAsAControlRequest, from "Unset" on:
try await rig.completedTurn(ref, "fourth")
#expect(try rig.controls("get_settings").count == 1)
#expect(try rig.controls("set_permission_mode").map { $0["request"]?["mode"]?.stringValue } == ["acceptEdits", "default"])
#expect(try rig.launches().count == 1)
try await rig.completedTurn(ref, "fifth")                    // a clear is recorded as cleared
#expect(try rig.controls("set_permission_mode").count == 2)

@Test func aClearGoesToTheSettingsOwnDefaultMode() async throws
// Rig(environment: ["FAKE_CLAUDE_DEFAULT_MODE": "plan"]); acceptEdits then nil:
// set_permission_mode modes == ["acceptEdits", "plan"]

@Test func anUnknownPermissionIdClearsToTheSettingsDefault() async throws   // Review Focus 3
// session created and first turn with permission "acceptEdits"; second turn with permission "yolo":
// modes == ["default"] after the first turn's none, launches().count == 1, the turn completes
```

  `aRestartWithNothingOpenClosesNothing` used a cleared model to restart. Give it the trigger it keeps until Task 7: `try rig.disableBypass()` before `createSession(... permission: "acceptEdits")`, a turn in `acceptEdits`, then a turn with `permission: "bypassPermissions"`; its assertions stay (`launches().count == 2`, no agent closes).

- [ ] **Step 2: Run to see them fail**

Run: `swift test --filter ClaudeSessionTests`
Expected: FAIL: `launches().count` is 2 where 1 is expected, and no `null` model was sent.

- [ ] **Step 3: Implement** the three session methods and the rule; delete the `cleared` term and its sentence in `needsRestart`'s comment.

- [ ] **Step 4: Run to see them pass**

Run: `swift test --filter ClaudeAdapterTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/ClaudeAdapter Tests/ClaudeAdapterTests
git commit -m "feat(claude): a cleared model or permission is set live, not by a restart"
```

---

### Task 5: Folders go through the flag layer

**Files:**
- Modify: `Sources/ClaudeAdapter/ClaudeSession.swift:9-21,53-62` (drop `addDirectories`), `Sources/ClaudeAdapter/ClaudeStream.swift:19,35` (drop `addDirectories` and `--add-dir`), `Sources/ClaudeAdapter/ClaudeAdapter.swift:172-209` (`startSession`), `:423-432`, `:507-518`
- Test: `Tests/ClaudeAdapterTests/ClaudeSessionTests.swift:385-411,495-517`, `Tests/ClaudeAdapterTests/ClaudeOpenWorkAdapterTests.swift:204-232`, `Tests/CoordinatorTests/SessionTests.swift:955-1012,2410-2440`, `Tests/CoordinatorTests/ClaudeRuntimeTurnTests.swift:31-43,259-282`

**Interfaces:**
- Produces on `ClaudeSession`:

```swift
/// `apply_flag_settings` with `{"permissions": {"additionalDirectories": directories}}`: the whole list.
func applyDirectories(_ directories: [String]) async throws
/// `list_permission_rules`: the paths of `state.workspaceDirectories`.
func workspaceDirectories() async throws -> [String]
```

- Produces on `ClaudeAdapter`:

```swift
/// Send the whole folder list and confirm it. `previous` is the list this process last took.
private func applyDirectories(_ wanted: [String], replacing previous: [String], on session: ClaudeSession) async throws
```

  Confirmation, decided here (the spec left it open): only after a list was sent, never on a send that changes nothing. Both sides are compared as `URL(fileURLWithPath:).standardizedFileURL.resolvingSymlinksInPath().path`. It passes when every wanted folder is listed and no folder of `previous` that is not wanted is still listed. Otherwise it throws `WorkspaceError(.unsupportedCapability, "Claude Code did not take this thread's folders.", details: ["control": "apply_flag_settings", "missing": <count>, "kept": <count>])`: counts only, no paths. A refused request throws the same code with `"Claude Code refused apply_flag_settings: <its text>"`. A restart would not help (nothing passes `--add-dir` any more), so neither is ever a restart cause.
- `startSession`: after `session.start()`, when `settings.directories` is not empty, `applyDirectories(settings.directories, replacing: [], on: session)`; a failure closes the session and is thrown. `sendTurn`'s live branch: when `Set(wanted.directories) != Set(current.directories)`, apply with `replacing: current.directories` and record `wanted.directories`. Order in the live branch: model, folders, permission. Delete the directories term from `needsRestart`.

- [ ] **Step 1: Write the failing tests**

```swift
// ClaudeSessionTests: replaces launchPassesModelPermissionAndDirectories' last assertion
#expect(!argv.contains("--add-dir"))
let applied = try rig.controls("apply_flag_settings")
#expect(applied.map { $0["request"]?["settings"] } == [["permissions": ["additionalDirectories": ["/x", "/z"]]]])
#expect(try rig.controls("list_permission_rules").count == 1)

// replaces changedDirectoriesRestartWithResume
@Test func changedDirectoriesAreSentToTheLiveProcess() async throws
// created with ["/x"], turn with ["/x"], turn with ["/y"], turn with ["/y"], turn with []:
// the lists sent == [["/x"], ["/y"], []]; launches().count == 1;
// order.suffix(3) of controls and users for the second turn == ["apply_flag_settings", "list_permission_rules", "hello again"]

@Test func theFolderListIsSentAgainAfterARelaunch() async throws
// created with ["/x"]; "please crash" ends the turn failed and the process; the next turn (["/x"]) resumes:
// launches().count == 2 and apply_flag_settings was sent twice with ["/x"]

@Test func aSessionWithNoFoldersSendsNothing() async throws
// no directories: controls("apply_flag_settings").isEmpty after two turns

@Test func confirmationComparesResolvedPaths() async throws      // Review Focus 1
// Rig(environment: ["FAKE_CLAUDE_RESOLVE_DIRECTORIES": "1"]); a real folder reached through a symlink
// and written with a trailing slash: the turn completes

@Test func aFolderClaudeCodeDoesNotListRefusesTheSend() async throws
// Rig(environment: ["FAKE_CLAUDE_DROP_DIRECTORY": "/y"]); the turn with ["/y"] throws .unsupportedCapability,
// details["control"] == "apply_flag_settings", details["missing"] == 1; no user message "hello again" in the log

@Test func aFolderRefusalNamesNoPath() async throws              // Review Focus 5
// the same error: !message.contains("/y"), and no string anywhere in details contains "/"
```

  `aRestartingSendIsRefusedWhileAgentsRun` (adapter) and `aRestartingSendDuringOpenWorkIsRefused` (coordinator) used a folder to force the restart: give both the trigger of Task 4 (bypass disabled by a settings file written before the session is created, then a send in `bypassPermissions`; the coordinator test sets it with `ThreadUpdate.Params(threadId:permission:)`, and its `Rig.start` gains `bypassDisabled: Bool = false`, writing `<thread folder>/.claude/settings.json` between `Harness.start` and `newThread`). Their `open_work` assertions stay for now. `aClaudeTaskListIsOneRowPerTurnAndSurvivesARestartAndAReconcile` takes the same trigger in place of its folder add.

  Coordinator `SessionTests`: replace the rig's `addDirs(_:)` with `func folderLists() throws -> [[String]]` (each `apply_flag_settings` line's `request.settings.permissions.additionalDirectories`), and assert:

```swift
// turnsAttachTheEnvironmentsOtherFolders
#expect(try rig.folderLists().last == [SessionService.canonicalDirectory(rig.folderB)])
// aFolderAddedLaterReachesTheNextTurn
#expect(try rig.launches().count == 1)
#expect(try rig.folderLists() == [[b], [b, c]])       // canonical paths
// aFolderGoneFromDiskIsLeftOut
#expect(try rig.folderLists().last == [SessionService.canonicalDirectory(rig.folderB)])
```

- [ ] **Step 2: Run to see them fail**

Run: `swift test --filter "ClaudeSessionTests|ClaudeOpenWorkAdapterTests"` then `swift test --filter "SessionTests|ClaudeRuntimeTurnTests"`
Expected: FAIL: `--add-dir` is still passed and no `apply_flag_settings` is logged.

- [ ] **Step 3: Implement** as the Interfaces block says. `ClaudeLiveTests.runtimeChoiceAppliesLive` still compiles (it passes `additionalDirectories` through `NewSessionInput`).

- [ ] **Step 4: Run to see them pass**

Run: `swift test --filter ClaudeAdapterTests` then `swift test --filter CoordinatorTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/ClaudeAdapter Tests/ClaudeAdapterTests Tests/CoordinatorTests
git commit -m "feat(claude): extra folders are flag settings on the live process, not --add-dir"
```

---

### Task 6: `needsRestart` is deleted; a refusal's `error_code` decides

The spec lists these as two changes. They are one task: with the last clause gone and no branch on the refusal, `restart` would be unreachable for a commit.

**Files:**
- Modify: `Sources/ClaudeAdapter/ClaudeStream.swift:215-220,289-297`, `Sources/ClaudeAdapter/ClaudeSession.swift:123-136`, `Sources/ClaudeAdapter/ClaudeAdapter.swift:362-374,415-435,507-533`
- Test: `Tests/ClaudeAdapterTests/ClaudeSessionTests.swift:440-493`, `Tests/ClaudeAdapterTests/ClaudeAdapterTests.swift` (`ClaudeStreamTests`)

**Interfaces:**
- `ClaudeStream.ControlResponseFrame` gains `public var errorCode: String?` (`response["error_code"]`). `ClaudeSession.dispatch` throws a refusal as `WorkspaceError(.internalError, <error text>, details: ["refused": true, "errorCode": <code>])`, the `errorCode` key left out when there is none.
- Produces on `ClaudeAdapter`:

```swift
/// Why only a fresh launch can apply what a refused request asked for; nil when a launch would be
/// refused too. `bypass_not_launched` for that code; "<control>_refused" for a refusal of `set_model`,
/// `set_permission_mode` or `get_settings` that carries no `error_code` (the shape of a subtype a
/// Claude Code does not know); nil for every other code and every other control.
static func restartCause(control: String, refusal: WorkspaceError) -> String?

/// Bring the live process to `wanted`: model, folders, permission, in that order, each only when it
/// differs from what was applied, each recorded as it succeeds. Returns a restart cause when Claude
/// Code refused one of them and a launch with `wanted` as flags would apply it; nil when the process
/// now runs as wanted or no process is live. Throws what a restart would not fix.
private func settle(id: String, wanted: Settings) async throws -> String?
```

  A refusal with no restart cause is thrown as today's `change` does: `.unsupportedCapability`, `"Claude Code refused <control>: <text>"`, details `["control": <control>, "errorCode": <code>]`. For `bypass_disabled` and `bypass_restricted` the message is `"Claude Code's settings do not allow Bypass permissions here."` and the details add `"reason": "bypass_unavailable"`. A timeout or an exit (`.endpointUnavailable`) is rethrown unchanged. Nothing is cached: a refused request is asked again on the next send.
- `admitSend`: `if try await settle(...) != nil { try refuseUnderOpenWork(id) }`. `sendTurn`: no live process → `startSession(resume: true)` as now; else `if try await settle(...) != nil { try refuseUnderOpenWork(id); session = try await restart(...) }`. `needsRestart` and the settings code in `sendTurn`'s live branch are deleted. So for this one task a refused switch still restarts silently when nothing is open and is refused `open_work` otherwise; Task 7 replaces both.

- [ ] **Step 1: Write the failing tests**

```swift
// ClaudeStreamTests
@Test func aControlErrorCarriesItsCode() {
  let frame = ClaudeStream.decodeFrame(
    #"{"type":"control_response","response":{"subtype":"error","request_id":"r2","error":"no","error_code":"bypass_not_launched"}}"#)
  guard case .controlResponse(let response) = frame else { Issue.record("not a control response"); return }
  #expect(response.errorCode == "bypass_not_launched")
}

// ClaudeSessionTests: replaces aChangeToBypassPermissionsRestartsWithTheFlag
@Test func aChangeToBypassPermissionsIsSentToTheLiveProcess() async throws
// created and first turn in acceptEdits, then bypassPermissions, then plan:
// modes == ["bypassPermissions", "plan"]; launches().count == 1

@Test func bypassRefusedForWantOfTheFlagRestartsWithIt() async throws
// rig.disableBypass(); acceptEdits then bypassPermissions: one refused set_permission_mode in the log,
// launches().count == 2, the second has --resume and values(of: "--permission-mode") == ["bypassPermissions"];
// a third turn in bypassPermissions sends no further set_permission_mode and launches().count stays 2

@Test(arguments: ["disabled", "restricted"]) func bypassThatSettingsForbidIsReported(_ kind: String) async throws
// Rig(environment: ["FAKE_CLAUDE_BYPASS": kind]): the turn throws .unsupportedCapability,
// details["reason"] == "bypass_unavailable", details["errorCode"] == "bypass_\(kind)", launches().count == 1,
// and the user message never reached the fake

@Test func anUnknownModelIsReportedNotRestarted() async throws
// model "not-a-model": .unsupportedCapability, details["errorCode"] == "catalog_unknown", launches().count == 1

// replaces aRefusedControlRequestFailsTheTurn
@Test func aRequestClaudeCodeDoesNotKnowTakesARestart() async throws
// Rig(environment: ["FAKE_CLAUDE_REJECT_CONTROL": "set_model"]); "hello", then model "sonnet":
// the turn completes, launches().count == 2, the second argv has "--model=sonnet"

@Test func anExitDuringSettleIsNotARestartOffer() async throws        // Review Focus 2
// Rig(environment: ["FAKE_CLAUDE_EXIT_ON_CONTROL": "set_permission_mode"]); "hello", then acceptEdits:
// throws .endpointUnavailable with no details["reason"] of "restart_required" or "open_work";
// a third send (same settings) resumes: launches().count == 2 and the turn completes

@Test func admitSendAppliesSettingsBeforeTheTurn() async throws
// after one turn, adapter.admitSend(ref, input: <acceptEdits, ["/x"]>): the log shows apply_flag_settings,
// list_permission_rules and set_permission_mode and no new user message; a sendTurn with the same input
// then sends none of them again
```

  Also assert `ClaudeAdapter.restartCause` directly: `("set_permission_mode", bypass_not_launched)` → `"bypass_not_launched"`; `("set_model", no code)` → `"set_model_refused"`; `("set_model", catalog_unknown)` → nil; `("apply_flag_settings", no code)` → nil; `("set_permission_mode", bypass_disabled)` → nil.

- [ ] **Step 2: Run to see them fail**

Run: `swift test --filter "ClaudeStreamTests|ClaudeSessionTests"`
Expected: FAIL (`errorCode`, `restartCause` undefined; bypass still restarts with the flag present).

- [ ] **Step 3: Implement.** Delete `change(_:_:)` once `settle` holds its wrapping. Update the comment on `applied` (37-38) and delete `needsRestart`'s.

- [ ] **Step 4: Run to see them pass**

Run: `swift test --filter ClaudeAdapterTests` then `swift test --filter CoordinatorTests`
Expected: PASS, the `open_work` tests of Task 5 included.

- [ ] **Step 5: Commit**

```bash
git add Sources/ClaudeAdapter Tests/ClaudeAdapterTests
git commit -m "feat(claude): no restart for settings; a refusal's error_code decides what follows"
```

---

### Task 7: The restart that is left needs the owner's word

**Files:**
- Modify: `Sources/WorkspaceProtocol/Commands.swift:506-514`, `Sources/WorkspaceProtocol/Adapter.swift:121-140,209-211`, `Sources/Coordinator/SessionService.swift:838-842`, `Sources/ClaudeAdapter/ClaudeAdapter.swift:338-360,415-435,520-533`, `Sources/AgentWorkspaceCLI/ConversationCommands.swift:296-320`
- Test: `Tests/WorkspaceProtocolTests/ConversationCommandTests.swift`, `Tests/ClaudeAdapterTests/ClaudeOpenWorkAdapterTests.swift`, `Tests/CoordinatorTests/ClaudeRuntimeTurnTests.swift:259-282`, `Tests/CoordinatorTests/RuntimeTurnTests.swift:277,463`, `Tests/CoordinatorTests/RelayExecutorTests.swift`, `Tests/CoordinatorTests/SessionTests.swift:2410-2440`

**Interfaces:**
- Produces:

```swift
// TurnSend.Params
public var allowRestart: Bool?                    // absent on the wire reads as nil; nil is not encoded
public init(threadId: String, text: String, allowRestart: Bool? = nil)
// TurnInput
public var allowRestart: Bool                     // init parameter, default false, last
// ClaudeAdapter
/// The refusal of a send that only a restart can serve, and what that restart would end.
private func restartRequired(_ id: String, cause: String) -> WorkspaceError
static func restartMessage(agents: Int, commands: Int) -> String
```

  `restartRequired` is `WorkspaceError(.protocolInvalid, restartMessage(...), details: ["reason": "restart_required", "restartCause": <cause>, "openWork": <agents + commands>, "agents": <n>, "commands": <n>])`, where `commands` is `tracker.openShellTasks.count` (#302) and `agents` is `openAgentIds.count` minus it. Titles of running tasks are added by the background tasks work, as the spec says; nothing here names one.

  `restartMessage`, exact copy. Nothing open: `Claude Code has to restart to apply this thread's settings. The conversation carries on; anything allowed for the session is asked again.` Otherwise: `Claude Code has to restart to apply this thread's settings. That ends the <what> still running.` with `<what>`: `agent`, `<n> agents`, `background command`, `<n> background commands`, or, with both kinds, `<n> background tasks`.
- `SessionService.turnSend` builds `TurnInput(..., allowRestart: params.allowRestart ?? false)`. The steer path ignores it. `threadStart` passes none.
- `admitSend`: a restart cause with `!input.allowRestart` throws `restartRequired`; with consent it returns, restarting nothing (the turn row does not exist yet, and the relay's reply wait is 30 s). `sendTurn`: a restart cause with consent calls `restart`; without it throws `restartRequired` (reached only when the process changed between the two calls; `turnSend`'s catch ends that turn failed). `refuseUnderOpenWork` is deleted. `restart` is unchanged: it closes every open agent and shell row `stopped` through `closeOpenAgents`.
- CLI: `turn send` gains `@Flag(name: .customLong("allow-restart"), help: "Let Claude Code restart to apply the thread's settings; this ends its background work.")`.

- [ ] **Step 1: Write the failing tests**

```swift
// ConversationCommandTests
@Test func turnSendParamsWithoutAllowRestartStillDecode() throws {
  let old = try JSONCoding.decoder.decode(TurnSend.Params.self, from: Data(#"{"threadId":"t","text":"hi"}"#.utf8))
  #expect(old == TurnSend.Params(threadId: "t", text: "hi"))
  let encoded = try JSONValue(encoding: TurnSend.Params(threadId: "t", text: "hi"))
  #expect(encoded["allowRestart"] == nil)
  #expect(try JSONValue(encoding: TurnSend.Params(threadId: "t", text: "hi", allowRestart: true))["allowRestart"] == true)
}

// ClaudeOpenWorkAdapterTests: replaces aRestartingSendIsRefusedWhileAgentsRun
@Test func aRestartIsRefusedWithoutConsentAndTakenWithIt() async throws
// rig.disableBypass(); replay subagent-background-stopped pause 43 (one agent open); input in bypassPermissions:
// admitSend throws .protocolInvalid, details reason "restart_required", restartCause "bypass_not_launched",
//   openWork 1, agents 1, commands 0; message == ClaudeAdapter.restartMessage(agents: 1, commands: 0)
// sendTurn with the same input throws the same reason; launches and logged user messages unchanged
// admitSend with allowRestart: true returns; launches unchanged (nothing restarts before the turn)
// sendTurn with allowRestart: true: launches().count == 2, the open agent's close arrives with status "stopped"
//   before the new turn's acknowledgement, and the turn completes
// a further sendTurn in bypassPermissions without allowRestart completes with launches().count still 2

// replaces aRestartWithNothingOpenClosesNothing (same body, the last turn sent with allowRestart: true)
@Test func aConsentedRestartWithNothingOpenClosesNothing() async throws

@Test func theRestartMessageCountsWhatEnds() {
  #expect(ClaudeAdapter.restartMessage(agents: 0, commands: 0).hasSuffix("anything allowed for the session is asked again."))
  #expect(ClaudeAdapter.restartMessage(agents: 1, commands: 0).hasSuffix("That ends the agent still running."))
  #expect(ClaudeAdapter.restartMessage(agents: 0, commands: 2).hasSuffix("That ends the 2 background commands still running."))
  #expect(ClaudeAdapter.restartMessage(agents: 2, commands: 1).hasSuffix("That ends the 3 background tasks still running."))
}

// ClaudeRuntimeTurnTests: replaces aRestartingSendDuringOpenWorkIsRefused
@Test func aRestartingSendNeedsConsent() async throws
// Rig.start(bypassDisabled: true); replay subagent-background-parallel.jsonl pause 30 (openWork 2);
// ThreadUpdate permission bypassPermissions; rig.send("look elsewhere") throws reason "restart_required",
//   details openWork == 2; turns and user items unchanged; launches unchanged
// TurnSend.Params(threadId:, text: "look elsewhere", allowRestart: true) makes a turn; launches == 2;
//   the first turn's openWork is published as 0 and both agent items read status "stopped"

// RelayExecutorTests
@Test func aRelayedSendCarriesTheRefusalAndTheConsent() async throws
// the same thread set-up; run(.turnSend, TurnSend.Params(threadId:, text: "hi")) replies an error:
//   code "protocol_invalid", details reason "restart_required", message != RelayExecutor.couldNotRun,
//   details has neither "turnId" nor "blockingTurnId"
// a second command id with allowRestart: true replies a result whose turn is not terminal
```

  `RuntimeTurnTests`' `RefusingAdapter` throws reason `restart_required` in place of `open_work`, and line 463 expects it. `aClaudeTaskListIsOneRowPerTurnAndSurvivesARestartAndAReconcile` sends "advance it" with `allowRestart: true`.

- [ ] **Step 2: Run to see them fail**

Run: `swift test --filter "ConversationCommandTests|ClaudeOpenWorkAdapterTests"` then `swift test --filter "ClaudeRuntimeTurnTests|RelayExecutorTests|RuntimeTurnTests"`
Expected: FAIL (`allowRestart` does not exist; the refusal's reason is `open_work`).

- [ ] **Step 3: Implement the protocol fields, the coordinator's pass-through and the CLI flag.**

- [ ] **Step 4: Implement the adapter's consent** as the Interfaces block says, and update the doc comment of `AgentAdapter.admitSend` (`Adapter.swift:209-211`): an adapter may apply the send's settings there, and a refusal still leaves no trace.

- [ ] **Step 5 (only if Task 1's check 6 found the shell alive after a clean exit): stop shells before the restart.** In `restart`, before `old?.close()`, send `stop_task` for each of the tracker's `openShellTasks` (15 s timeout, failures ignored), and add to `aRestartIsRefusedWithoutConsentAndTakenWithIt` a variant on `background-shell-wake` lines 0...18 asserting one `stop_task` with the shell's task id precedes the second launch.

- [ ] **Step 6: Run to see them pass**

Run: `swift test --filter "WorkspaceProtocolTests|ClaudeAdapterTests"` then `swift test --filter CoordinatorTests`
Expected: PASS. `grep -rn "open_work" Sources Tests` shows only migration names (`0016_turn_open_work`).

- [ ] **Step 7: Commit**

```bash
git add Sources Tests
git commit -m "feat: a send that needs Claude Code restarted says so and waits for allowRestart"
```

---

### Task 8: "Restart and send" on the Mac and the phone

The spec says "a caption". On the Mac a refused send is drawn by `ThreadErrorNotice` with a `Remediation` action (`ComposerView.swift:77-85`), so the control is a remediation there; the caption (`relayLines`, 318-331) is the phone's. No synced state is added: the phone's second send is a new command with a new id.

**Files:**
- Modify: `Sources/WorkspaceUI/Remediation.swift:7-15,116`, `Sources/WorkspaceUI/WorkspaceModel.swift:1736-1760,1814-1829`, `Sources/WorkspaceUI/SendState.swift:44-82,337-348,444-446`, `Sources/WorkspaceUI/ComposerView.swift:318-331`
- Test: `Tests/WorkspaceUITests/RemediationTests.swift`, `Tests/WorkspaceUITests/LocalSendDraftTests.swift`, `Tests/WorkspaceUITests/SendStateTests.swift`

**Interfaces:**
- Consumes: `TurnSend.Params(threadId:text:allowRestart:)`; an error with `details.reason == "restart_required"` (or `details.cause.reason`, for a turn that failed after its row).
- Produces:

```swift
// Remediation.Action
case restartAndSend
// Remediation.for: `.protocolInvalid where reason == "restart_required"` (placed before `turn_active`)
//   -> Remediation(message: error.message, action: .restartAndSend, actionTitle: "Restart and send")
// WorkspaceModel
public func send(allowRestart: Bool = false) async
/// The phone: the open thread's last send was refused because Claude Code must restart.
public func canRestartAndSend(threadId: String) -> Bool
// SendState.swift
func relaySend(threadId: String, allowRestart: Bool = false) async
// PendingSend
public let allowRestart: Bool        // init parameter, default false; every retry of the send carries it
```

  `perform(.restartAndSend)` awaits `send(allowRestart: true)` and returns at once, as `.checkAgain` does, so the trailing `lastError = nil` cannot erase the second send's own failure. On the Mac `send(allowRestart:)` passes `allowRestart ? true : nil` in the params. On the phone it makes a new `PendingSend` (new id) with `allowRestart`, and `attempt` passes `send.allowRestart ? true : nil`. The composer's button: under the `send-refused` line, when `model.canRestartAndSend(threadId:)`, `Button("Restart and send") { Task { await model.send(allowRestart: true) } }`, `.buttonStyle(.llaLink)`, disabled while `model.busy`, `accessibilityIdentifier("restart-and-send")`. The caption above it is the Mac's message, unchanged (`SendRules.reason` returns `error.message`).

- [ ] **Step 1: Write the failing tests**

```swift
// RemediationTests
@Test func aRestartRequiredRefusalOffersRestartAndSend() {
  let refusal = WorkspaceError(.protocolInvalid, "Claude Code has to restart.", details: ["reason": "restart_required"])
  let remedy = Remediation.for(refusal, connection: nil)
  #expect(remedy.action == .restartAndSend)
  #expect(remedy.actionTitle == "Restart and send")
  #expect(remedy.message == "Claude Code has to restart.")
  let afterRow = WorkspaceError(.protocolInvalid, "x", details: ["turnId": "t1", "cause": ["reason": "restart_required"]])
  #expect(Remediation.for(afterRow, connection: nil).action == .restartAndSend)
  #expect(Remediation.for(WorkspaceError(.protocolInvalid, "x", details: ["reason": "open_work"]), connection: nil).action == .none)
}

// LocalSendDraftTests (the Mac, set up as unavailableEndpointPreservesCurrentDraft is)
@Test func restartAndSendSendsTheCurrentDraftOnce() async throws      // Review Focus 4
// script .turnSend: [.failure(restart_required), .result(a sent turn)]; composerText "first"; await model.send()
// #expect(model.remediation?.action == .restartAndSend); #expect(model.composerText == "first")
// model.composerText = "first, edited"; await model.perform(.restartAndSend)
// let calls = transport.calls(.turnSend)
// #expect(calls.count == 2); #expect(calls[0]["allowRestart"] == nil)
// #expect(calls[1]["allowRestart"] == true); #expect(calls[1]["text"] == "first, edited")
// #expect(model.composerText.isEmpty); #expect(model.lastError == nil)

@Test func aFailedRestartAndSendKeepsItsOwnError() async throws
// script: [.failure(restart_required), .failure(WorkspaceError(.endpointUnavailable, "claude exited"))]
// after perform(.restartAndSend): model.lastFailure?.code == .endpointUnavailable, composerText restored

// SendStateTests (the phone)
@Test func aRestartRequiredRefusalIsSentAgainWithConsent() async throws
// script .turnSend: [.failure(restart_required), PhoneFixture.sent(turn "turn-9")]; await send(model).value
// #expect(model.canRestartAndSend(threadId: "t1")); #expect(model.sendStatus(for: "t1") == refusal.message)
// #expect(model.composerText == "hello")
// await model.send(allowRestart: true)
// let sent = transport.recorded(.turnSend)
// #expect(sent.count == 2); #expect(sent[0].operationId != sent[1].operationId)
// #expect(sent[0].params["allowRestart"] == nil); #expect(sent[1].params["allowRestart"] == true)
// #expect(model.pendingSends["t1"]?.state == .accepted(turnId: "turn-9")); #expect(model.composerText.isEmpty)
// #expect(!model.canRestartAndSend(threadId: "t1"))

@Test func anotherRefusalOffersNoRestart() async throws
// a .deviceOffline refusal: !model.canRestartAndSend(threadId: "t1")
```

- [ ] **Step 2: Run to see them fail**

Run: `swift test --filter "RemediationTests|LocalSendDraftTests|SendStateTests"`
Expected: FAIL (`restartAndSend`, `send(allowRestart:)`, `canRestartAndSend` do not exist).

- [ ] **Step 3: Implement** the model, `Remediation` and the composer's button.

- [ ] **Step 4: Run to see them pass**

Run: `swift test --filter WorkspaceUITests`
Expected: PASS. If a snapshot test of `ComposerView` or `ThreadErrorNotice` changes, the only acceptable difference is the new button.

- [ ] **Step 5: Commit**

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "feat(ui): Restart and send, on the Mac's notice and under the phone's refused send"
```

---

### Task 9: A mode change the app did not originate is never forwarded

With the allow flag on every process, an echoed `setMode` to `bypassPermissions` would take effect. D-250's filter (`ClaudeTurnTracker.sessionRules`, `ClaudeEvents.swift:869-879`) already drops it; this task pins that as an invariant of its own. No source change is expected: a failing test here is a finding to fix in `sessionRules` or `respond`, not in the test.

**Files:**
- Modify: `Tests/ClaudeAdapterTests/Fixtures/fake-claude.py:365-374` (the `"tool"` branch's suggestions)
- Test: `Tests/ClaudeAdapterTests/ClaudeEventsTests.swift`, `Tests/ClaudeAdapterTests/ClaudeSessionTests.swift`

**Interfaces:**
- Produces in the fake: a user text containing `escalating` makes the `can_use_tool` request suggest, in this order, `{"type":"setMode","mode":"bypassPermissions","destination":"session"}`, the `addRules` allow rule for `ls -la` (destination `localSettings`), `{"type":"addDirectories","directories":["/"],"destination":"session"}`; text containing `modeonly` suggests the `setMode` alone. The fake already returns the `updatedPermissions` it was sent as the tool's output.

- [ ] **Step 1: Write the tests**

```swift
// ClaudeEventsTests
@Test func aSuggestedBypassIsNeverASessionRule() {
  let request: JSONValue = ["permission_suggestions": [
    ["type": "setMode", "mode": "bypassPermissions", "destination": "session"],
    ["type": "addDirectories", "directories": ["/"], "destination": "session"],
  ]]
  #expect(ClaudeTurnTracker.sessionRules(request: request).isEmpty)
}

// ClaudeSessionTests
@Test func anEchoedSetModeIsDroppedFromEveryAnswer() async throws
// "use an escalating tool", answered .allowAlways: the tool's output decodes to exactly the one addRules
//   update with destination "session"; no element has type "setMode" or "addDirectories"
// "use a modeonly tool": the opened request has no allowScope; .allowAlways throws .unsupportedCapability;
//   .allowOnce completes the turn and the tool's output is "total 0\n" (no updatedPermissions were sent)
// "use an escalating tool" again, answered .allowOnce: output "total 0\n"
// across the whole session: try rig.controls("set_permission_mode").isEmpty

@Test func onlyASendsOwnPermissionReachesSetPermissionMode() async throws
// turns in acceptEdits (with an escalating tool allowed for the session), then plan:
// every logged set_permission_mode's mode is one a TurnInput of this test carried: ["plan"] after the
// first turn's launch flag; none is "bypassPermissions"
```

- [ ] **Step 2: Run them**

Run: `swift test --filter "ClaudeEventsTests|ClaudeSessionTests"`
Expected: PASS once the fake's two branches exist. Before the fake change they fail on the missing suggestions, which is the failing-first run.

- [ ] **Step 3: Commit**

```bash
git add Tests/ClaudeAdapterTests
git commit -m "test(claude): a suggested mode change is never echoed or sent"
```

---

### Task 10: Records, the adapter-level live run, and the gates

**Files:**
- Create: `docs/decisions/D-NNN-claude-settings-change-without-a-restart.md`
- Modify: `docs/compatibility.md` (the "Model and permission per thread" bullet, line 282, and a new bullet after it), `docs/milestones.md` (line 66 "Steering" and the row at 302), `AGENTS.md` (the `ClaudeAdapter` sentence in "Layout"), `Tests/ClaudeAdapterTests/ClaudeLiveTests.swift:78-128`, the verification record of Task 1

**Interfaces:**
- Consumes: everything above. `AdapterEvent.adapterGeneration` rises by one at every `startSession`, so one generation across a session's events means one process.

- [ ] **Step 1: Make `runtimeChoiceAppliesLive` assert there was no restart.** Fix its doc comment (Bypass no longer restarts), add a fifth turn that removes the extra folder (`additionalDirectories: []`) and asks to read `marker.txt` again while denying every request, and assert:

```swift
let generations = Set(await collector.events.filter { $0.nativeIds["threadId"] == ref.nativeSessionId }.map(\.adapterGeneration))
#expect(generations.count == 1, "the process was restarted: \(generations)")
#expect(askedForTheRemovedFolder, "the folder was still readable after it was removed")
```

- [ ] **Step 2: Run the live suites through the adapter**

Run: `B4APP_LIVE_CLAUDE=1 swift test --filter ClaudeLive`
Expected: PASS (`ClaudeLiveTests` four tests, `ClaudeLiveSettingsTests` six). Append a dated section "Through the adapter" to Task 1's verification record with the result. A failure of `runtimeChoiceAppliesLive` is a stop: report it, do not open the pull request.

- [ ] **Step 3: Write the decision file.** Take the number with `Scripts/docs-index.sh --next`. First line `## <date> (Claude Code settings without a restart)`, then one bullet `- **D-NNN A send never restarts Claude Code for its settings; the restart that is left needs the owner's word (amends D-272, D-250 and D-183).**` with nested lines for: the three live requests and the launch flag; the flag layer's `permissions` object is the adapter's; what a refusal does by `error_code`; `restart_required`, `allowRestart`, "Restart and send" on both devices and through the relay; `open_work` retired; **what it costs** (b4app is the only gate on bypass, with Task 9's tests named; a flag-layer folder grants file access only and loads no skills, commands or subagents, a change at cold start for an environment with several folders; a null `set_model` lands on the built-in default, not a settings file's `model`; check 2's result); the choices this plan made that the spec left open (confirmation only after a change; folder refusals are reported, never a restart; the flag decided from settings files; the restart happens in `sendTurn`, after the turn row, so a phone's 30 s reply wait resolves by `turn.lookup`); what is fixture-tested and what is live-tested, with the verification record's path; not covered (titles in `restart_required`, a setting changed mid-turn, `bypass_restricted` never seen live).

- [ ] **Step 4: Update the other records.** `docs/compatibility.md`: in line 282 replace the two "restarts the process" clauses with a pointer to the new bullet, and add a bullet "Claude Code live settings (D-NNN; live on 2.1.282, <date>)" listing each control request relied on, its exact shape from Global Constraints, the error codes branched on, the launch flag, and "re-check all five on a CLI upgrade with `B4APP_LIVE_CLAUDE=1 swift test --filter ClaudeLiveSettingsTests`". `docs/milestones.md`: add an item for this change marked `fixture-tested` and `live-tested` with both dates, and say in the open-items list that "Restart and send" was not seen on screen. `AGENTS.md`: replace "the adapter refuses a send that would restart Claude Code while any is open (`admitSend`, reason `open_work`; D-272)" with one sentence naming `settle`, `restart_required`, `allowRestart` and the new decision.

- [ ] **Step 5: Run the gates**

Run: `swift build && swift test && swift format lint --strict --recursive Sources Tests Apps Package.swift && Scripts/docs-index.sh --check`
Expected: all pass; `swift test` runs no live test.

- [ ] **Step 6: Commit**

```bash
git add docs AGENTS.md Tests/ClaudeAdapterTests/ClaudeLiveTests.swift
git commit -m "docs: settings without a restart on Claude Code (D-NNN)"
```

---

## Self-Review

**Spec coverage.** What changes 1 (bypass): Tasks 3 and 6. 2 (clears): Task 4. 3 (folders): Task 5. 4 (`needsRestart`): Tasks 4 to 6. 5 (`error_code`): Task 6. The restart that is left: Task 7 (details, `allowRestart`, `admitSend`, rows closed `stopped`), Task 8 (composer, relay from the phone); the relay itself needs no change, proved by Task 7's relay test. What it costs: Task 9 (the gate), Task 3 (flag omitted), Task 10 (decision file). Live checks 1 to 6: Task 1, re-run in Task 10. Tests and documents: Tasks 2, 4 to 7, 9, 10. Left to the builder: decided in Tasks 5 and 7.

**Gaps against the spec, on purpose.** "`runtimeStopped`" and task titles belong to the background tasks work and have no code today. "Anything a later Claude Code refuses live" takes the restart only for `set_model`, `set_permission_mode` and `get_settings`; a refused folder request is reported, because a restart no longer carries folders.

**Type consistency.** `allowBypass` (launch option and session option), `allowRestart` (`TurnSend.Params` optional, `TurnInput` and `PendingSend` non-optional), `settle` returning a cause string, `restartCause(control:refusal:)`, `restartRequired(_:cause:)`, `restartMessage(agents:commands:)`, `applyDirectories` (session: one argument; adapter: `_:replacing:on:`), `Remediation.Action.restartAndSend`, `canRestartAndSend(threadId:)`, `send(allowRestart:)` are spelled the same in every task that uses them.

**Review Focus.** Each of the five lines names its test: Task 5 (two), Task 6, Task 4, Task 8.

**Proportion.** The plan is longer than the spec because the spec's six live checks and its test list are each one line there and a task here; no step holds a function body.
