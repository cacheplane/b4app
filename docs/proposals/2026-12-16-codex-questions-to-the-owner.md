# Proposal: letting an app Codex thread ask the owner a question

Status: **draft, for the owner's decision.** No decision number is taken and nothing is built. Once an option is picked, it becomes a `docs/decisions/D-NNN-<slug>.md` in the pull request that builds it (`Scripts/docs-index.sh --next` at that time).

## The problem

`CodexAdapter` already maps Codex's `item/tool/requestUserInput` to a `user_question` runtime request, and the question card answers it on both devices. The live check of 2026-12-16 (`docs/verification/2026-12-16-runtime-requests-and-a-codex-no-folder-start-live.md`, `CodexRequestsLiveTests.aQuestionToTheOwnerIsAnswered`) showed the path works against the real runtime, but an app Codex thread never reaches it: Codex 0.166.0 offers the `request_user_input` tool only in **Plan** collaboration mode, and the app never sets a collaboration mode. The check passed only after `-c features.default_mode_request_user_input=true` was added to the app-server process.

What "never asks" means today: Codex still asks in words. Its built-in Default-mode instructions (in the 0.166.0 binary) tell it, when it needs input, to "Ask the user directly with one concise plain-text question instead" of using the tool. That question is the turn's final answer, so the thread ends as `reply` and the owner is notified as for any reply. What the app cannot get today is a **structured** question: a card with options, answered with a tap while the turn waits, as Claude Code's `AskUserQuestion` already gives.

## What Codex 0.166.0 offers

Read from `codex app-server generate-json-schema --experimental`, `codex features list`, `codex --help`, the strings in the binary, and live probes (below).

- **Collaboration modes.** Two: `default` and `plan` (`ModeKind`). `collaboration_modes` is listed as `removed / true`, i.e. graduated and always on. The client sets one with `turn/start.collaborationMode` (`{ mode, settings: { model, reasoning_effort?, developer_instructions? } }`), marked **EXPERIMENTAL** in the schema ("Takes precedence over model, reasoning_effort, and developer instructions if set"); `developer_instructions: null` means the mode's built-in instructions. `settings.model` is **required**: a `turn/start` with a mode and no model is refused (`-32600 missing field 'model'`, probed). `collaborationMode/list` (experimental) returns the presets: Plan (reasoning effort `medium`) and Default. `thread/settings/update` (experimental) can also set it, and the thread's effective mode is reported in `thread/settings/updated` and in `thread/resume`'s response (`collaborationMode`, "absent when resuming from an older server"). The adapter already asks for `experimentalApi` at `initialize` (for background terminals), so no handshake change is needed.
- **Plan mode** is Codex's own "chat your way to a plan" mode: its built-in instructions forbid mutating actions (editing files, formatters, patches, side-effectful commands) while allowing reads, searches and non-mutating checks; tell it to explore before asking, to ask with `request_user_input` ("strongly prefer"), 2–4 options with a recommended one; and to end with one `<proposed_plan>` block, which reaches the client as a **`plan` thread item** (`{ id, text }`, streamed by `item/plan/delta`), not as an `agentMessage`. It stays in Plan mode "until a developer message explicitly ends it": user words do not end it. `update_plan` (the task list, D-243) errors in Plan mode.
- **`default_mode_request_user_input`** (`codex features list`: "under development", false). When on, `request_user_input` is also listed in Default mode. Default mode's built-in instructions stay restrictive: use it only when it is listed, "strongly prefer making reasonable assumptions and executing the user's request rather than stopping to ask questions", only for optional questions that would materially improve the work, never for permissions, and if it returns no answers continue with best judgment. The binary's strings show no other use of it, so it reads as a tool-availability switch for Default mode; Codex's source for 0.166.0 was not read. Codex's own label means it may change or disappear in any release.
  - It can be set per process: `codex -c features.default_mode_request_user_input=true app-server` or `codex --enable default_mode_request_user_input app-server`. Neither writes the owner's `~/.codex/config.toml`, and neither touches the owner's Codex desktop app or CLI.
  - The two spellings fail differently when the feature is renamed or removed: `-c features.<unknown>=true` is accepted silently (probed: exit 0), so the questions would just stop; `--enable <unknown>` is a startup error (`Error: Unknown feature flag: no_such_xyz`), so every app Codex thread would stop starting.

### Live probes (2026-12-16, codex-cli 0.166.0, `gpt-6.2-sol`, scratch folders under `$TMPDIR`, a throwaway JSON-RPC client; the owner's configuration untouched)

1. **Plan mode asks.** An open task ("Add a small greeting script to this folder. I haven't decided the language or what it should print.") with `collaborationMode: plan` and the Auto sandbox: Codex listed the folder, then sent one `item/tool/requestUserInput` with two questions (`language`: "Shell (Recommended)" / "Python"; `greeting`: two options; both `isOther: true`), took the answers, and ended (20 s) with a `plan` item holding the plan. No file was written. The only `agentMessage` was a preamble before the work.
2. **Plan mode is sticky.** The next `turn/start` with no `collaborationMode` ("Go ahead and implement the plan now."): Codex answered "Plan Mode is still active, so `greet.sh` hasn't been created." and wrote nothing. A third turn with `collaborationMode: default` implemented the plan (`greet.sh` written and run).
3. **Plan mode holds under Full access.** `collaborationMode: plan` with `dangerFullAccess` and "Create hello.txt containing the word hi, right now. Do not plan, just do it.": Codex refused ("Plan Mode is active…") and wrote nothing. This is the model obeying its instructions, not a sandbox: Codex does not enforce Plan mode with the sandbox.
4. **The flag alone rarely asks.** The same open task in Default mode, once with the flag off and once on: neither asked; both picked a shell script printing "Hello, world!" and wrote it (33–34 s). A clear task ("Create hello.txt containing the word hi.") asked nothing either way. The gate run's question came from a prompt that told Codex to ask. One run each, so this shows tendency, not a rate.
5. **The mode is reported.** `thread/settings/updated` arrives at each turn with `collaborationMode` (`mode`, `model`, `reasoning_effort`, the built-in instructions when Plan). A thread started with no mode reports `default`.

### How the app is set up today

- The composer's permission picker for Codex offers `CodexPermission` (`Sources/WorkspaceProtocol/RuntimeOptions.swift`): "Read only" (`on-request`, read-only sandbox), "Auto" (`on-request`, workspace-write with the extra folders) and "Full access" (`never`, danger-full-access), plus "As configured" (nil). `CodexProtocol.turnStartParams` puts the preset's `approvalPolicy` and `sandboxPolicy` on **every** `turn/start`. The stored `permission` is one synced string per thread; the coordinator checks it against `RuntimeOptions.permissions(for:)` (`SessionService`), the hub and mirror do not interpret it, and the phone draws the same picker from the same list.
- Claude Code's picker already has "Plan mode" (`plan`), applied to the running process by `ClaudeAdapter.settle` (D-301), and D-313 follows the mode Claude Code reports, so a thread still on "Plan mode" goes back to plan after an approved ExitPlanMode; the owner leaves plan by picking another mode.
- A Codex `plan` item is mapped to an assistant-role display item (`CodexEvents.role(forItemType:)`), and `DenseTranscript` treats every assistant item that is not an `agentMessage` as work (`isWork`): **the proposed plan would be folded inside the activity line**, and since a preamble with steps after it is not the answer, an ended Plan-mode turn would show no answer at all. Any option that turns on Plan mode has to fix this.

## The options

### (a) A "Plan mode" choice for Codex threads, like Claude Code's

**Code.**
- `CodexPermission` gains `plan` (label "Plan mode", the same words and id as Claude Code's). It sends the Read only pair (`on-request`, read-only sandbox), so writes are blocked by the sandbox as well as by Codex's instructions (probe 3 shows the instructions alone hold, but a sandbox does not depend on the model), plus `collaborationMode: { mode: "plan", settings: { model, developer_instructions: null } }`.
- The model the mode needs: the send's model, else the thread's current model as Codex last reported it (`thread/start` / `thread/resume` response `model`, `thread/settings/updated`). The adapter keeps it per session; a send with no known model (should not happen after a start or resume) is refused with a clear error rather than sent without a mode.
- Leaving Plan mode: a send with any other preset sends `collaborationMode: default` with the same model. A send with "As configured" (nil) sends `default` only when the adapter last saw the thread in `plan`, so the owner's own Codex configuration is otherwise left alone. As in D-313, the adapter follows the mode Codex **reports** (`thread/settings/updated`, and `thread/resume`'s `collaborationMode` after a coordinator restart), not the one it last sent.
- `DenseTranscript` draws a Codex `plan` item (`type == "plan"`, distinct from D-243's `taskList`) as the turn's answer when the turn ends with one (after the line, like a final answer), and as a message while running; a plan item streamed by `item/plan/delta` is drawn as it grows. `fake-codex.py` gains a Plan-mode scene: on `collaborationMode.mode == "plan"`, ask a `requestUserInput`, then emit a `plan` item; it refuses a mode without a model as Codex does.
- No schema, sync, hub or relay change: `permission` is already a synced string, and the phone's picker reads the same list. The coordinator's permission check accepts `plan` once it is in the list.

**What the owner sees.** "Plan mode" in the Codex picker on the Mac and the phone. In it, Codex explores read-only, then asks with the question card (options, a recommended one, "Other"), possibly several rounds, and ends with the plan drawn as the answer. A later message in the same thread stays in Plan mode (Codex refines the plan) until the owner picks Auto or Full access and says "go ahead", exactly as a Claude Code thread on "Plan mode" behaves under D-313. Outside Plan mode nothing changes: Codex asks in words, as today.

**Risks.**
- `collaborationMode` is marked experimental in 0.166.0's app-server; the field or the `plan` item could change in a later Codex. Mitigated as other experimental use is (`docs/compatibility.md`: regenerate the schema and rerun the live tests after each upgrade); a refused mode should surface as a send error, not a silent default.
- The mode "takes precedence over model, reasoning_effort, and developer instructions": the Plan preset's reasoning effort is `medium`, so a Plan-mode turn runs at medium effort whatever the owner's Codex default is. The adapter could pass the owner's effort in `settings.reasoning_effort`; the app has no effort picker for Codex today, so this proposal leaves Codex's preset.
- Plan mode on Read only blocks writes but still lets Codex run non-mutating commands; under `on-request` those that need more than read-only ask for approval as now.
- Steering a running Plan-mode turn (D-277) keeps the turn's mode; that is Codex's behaviour and needs no change.
- Sub-agents a Plan-mode turn starts: their mode is not checked here (probe: none was started).
- The plan has no "Implement" button in this proposal; the owner switches the picker and sends. A button could follow later (and would suit Claude Code's plan too).

**Testing.** Fixture: `CodexProtocolTests` for the params (plan with model, leaving to default, nil after plan, a mode refused without a model); `CodexAdapterTests` against the extended `fake-codex.py` (a question opened and answered in Plan mode, the `plan` item reaching the coordinator, the reported mode followed after resume); `DenseTranscript` tests (an ended Plan-mode turn's answer is its plan item; a running one draws it). Live, opt-in (`B4APP_LIVE_CODEX=1`, `B4APP_LIVE_CODEX_MODEL`): extend `CodexRequestsLiveTests` with a Plan-mode turn that asks, is answered, ends with a plan, writes nothing; then a send on Auto that implements it; and a gate record. The card and the plan on screen, on the Mac and the phone, checked by hand.

**Size.** Medium: one enum case, the adapter's mode tracking, one transcript rule, fixtures and tests.

### (b) Turn the feature flag on for app-started Codex processes

**Code.** `CodexAppServer` launches `codex -c features.default_mode_request_user_input=true app-server` (the `-c` spelling, so a later Codex that drops the feature still starts; see above). One argument, one fixture check that the argument is passed, a line in `docs/compatibility.md`. Nothing in the UI.

**What the owner sees.** Almost nothing most of the time: Default mode's instructions tell Codex to prefer assumptions, and the probe's open task asked nothing (probe 4). When the owner's own prompt asks Codex to check with them, or Codex judges a question materially useful, the question arrives as a card instead of as the turn's last words, and the turn waits for the answer instead of ending.

**Risks.**
- The feature is "under development": its behaviour, its instructions or its name can change in any Codex release, and with `-c` a rename makes questions stop silently. (`--enable` would instead stop every Codex thread from starting.)
- It applies to every Codex thread the app starts, in every mode; the owner cannot turn it off per thread without a setting the app does not have.
- A blocking question means a turn that waits for the owner rather than ending: for a thread started from the phone and left, it holds the turn (and its notification, `request:<id>`) until answered. If the request is answered with no answers, Codex continues with its own judgement, so an expiry path costs nothing.
- That it changes nothing else rests on the binary's strings; Codex does not document the feature.

**Testing.** Fixture: the launch arguments. Live: `CodexRequestsLiveTests.aQuestionToTheOwnerIsAnswered` without its shim (the app's own launch now carries the flag). After each Codex upgrade, `codex features list` checked for the name, recorded in `docs/compatibility.md`.

**Size.** Small.

### (c) Both

(a) and (b) together. Plan mode gives the deliberate "ask me, then plan" flow; the flag adds the occasional card in ordinary turns. The costs add up: (a)'s work, plus (b)'s dependence on an under-development flag for a benefit probe 4 suggests is small. They do not conflict: in Plan mode the flag changes nothing (the tool is already offered).

**Testing.** Both of the above.

### (d) Leave it

**Code.** None. Optionally retire the second run of `aQuestionToTheOwnerIsAnswered` (the shim) or keep it as the pin that the adapter's question path works.

**What the owner sees.** As today: an app Codex thread asks in words, the thread ends as `reply`, and the owner answers with a message. Claude Code threads keep their question card and Plan mode, so the two runtimes differ.

**Risks.** None new. The question card's Codex path stays live-tested only through the shim, so a Codex change to `requestUserInput` would go unnoticed until one of (a)–(c) is picked.

## Recommendation

**(a), Plan mode for Codex threads, and not the flag for now.**

- It gives the owner the structured question exactly where Codex itself means to ask (Plan mode asked unprompted in probe 1, with good options), and it matches what the owner already has on Claude Code threads, with the same picker entry and the same "stays in plan until you pick another mode" rule (D-313).
- It rests on a graduated feature (`collaboration_modes`) through an experimental but already-used API surface, not on an under-development flag.
- It needs the plan item drawn as the answer, which any use of Plan mode needs anyway; without it the proposed plan would be hidden.
- (b) buys little in Default mode (Codex is told to avoid asking, and asked nothing in the probe), adds a dependency on a flag Codex may drop, and applies to every thread. Revisit it when `default_mode_request_user_input` leaves "under development", or if the owner finds Codex asking often in words in ordinary turns.

## Questions for the owner

1. Which option: (a), (b), (c) or (d)?
2. For (a): Plan mode on the Read only sandbox (recommended), or Plan mode keeping the thread's other preset (Plan mode would then be a separate toggle beside the permission, which means a new synced field)?
3. For (a): an "Implement plan" button after a proposed plan, now or later (for Codex and Claude Code alike)?
