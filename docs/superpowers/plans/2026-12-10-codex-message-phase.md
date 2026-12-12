# Codex Message Phase Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An ended Codex turn folds its commentary behind the activity line and keeps its partial answers visible above the final answer, by reading the `phase` Codex already sends on each `agentMessage`.

**Architecture:** Codex's app-server item is already stored whole as a message's payload (live and from history), so only the projection changes: `DenseTranscript.layout` picks an ended turn's visible messages by phase when the turn has a `final_answer` with text, and by today's position rule otherwise. One helper is the only reader of the field.

**Tech Stack:** Swift 6, Swift Testing, the Python fake Codex app-server.

**Spec:** `docs/superpowers/specs/2026-12-10-codex-message-phase-design.md`

## Global Constraints

- Only `DenseTranscript.phase(of:)` reads `payload.phase`; it accepts exactly `commentary`, `partial_answer`, `final_answer`, and only on an `agentMessage`. Any other value (B4's `"settled"`, other cases, future values) is no phase.
- No change to `Sources/CodexAdapter`, the coordinator, the hub, sync fixtures or the mirror schema.
- Running, waiting and stopping turns draw exactly as today.
- Claude Code and B4 turns (no phase) draw exactly as today: every existing `DenseTranscriptTests` expectation stays as it is.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` passes before each commit.
- Never commit `agent-chat-ui-hill-climb-prompt.md`, `research_notes/` or `reports/`.

## Review Focus

- A `final_answer` whose text is whitespace only: not an answer, so the turn falls back to position (test in Task 2: `aBlankFinalAnswerFallsBackToPosition`).
- A phase spelled differently (`"FINAL_ANSWER"`, `"final"`, `"settled"`): no phase, today's rule (Task 2: `onlyCodexsThreePhasesCount`).
- Opening the line of a phased turn: partial answers and the answer are drawn once, as messages, where they stand (Task 2: `anOpenedPhasedTurnDrawsEachMessageOnce`).
- A sub-agent's `final_answer` (has `parentNativeItemId`): never the turn's answer (Task 2: `aSubAgentsFinalAnswerIsNotTheTurns`).
- A streamed message whose completion carries `phase` keeps it after the coordinator joins the streamed text (Task 3: `aCodexMessageKeepsItsPhase`).

---

### Task 1: Confirm where `phase` lands (gate)

**Files:**
- Modify: `Tests/CodexAdapterTests/CodexLiveTests.swift` (`handshakeAccountThreadTurnInterruptAndReopen`)

**Interfaces:**
- Produces: the recorded fact that a live `messageCompleted` event's `payload["item"]["phase"]` and a reopened snapshot message's `payload["phase"]` hold `final_answer` for a one-word reply. Tasks 2 to 4 assume it.

- [ ] **Step 1: Add expectations after the `live reply:` print and after the `live reopen items:` print**

```swift
let phase = reply?.payload["item"]?["phase"]?.stringValue
print("live reply phase:", phase ?? "-")
#expect(phase == "final_answer")
// after the reopen:
let reopenedPhases = snapshot.items.filter { $0.type == "agentMessage" }.map { $0.payload["phase"]?.stringValue ?? "-" }
print("live reopen phases:", reopenedPhases)
#expect(reopenedPhases.contains("final_answer"))
```

- [ ] **Step 2: Run it live once (real inference on the owner's `codex login`; opt-in, never in CI)**

Run: `B4APP_LIVE_CODEX=1 swift test --filter CodexLive/handshakeAccountThreadTurnInterruptAndReopen`
Expected: PASS, with `live reply phase: final_answer`. Record the Codex version it prints in `docs/compatibility.md` if it is newer than the one listed.

- [ ] **Step 3: Gate.** If either expectation fails (no `phase`, or it lands elsewhere), stop and report to the owner with the printed payload; do not start Task 2.

- [ ] **Step 4: Commit**

```bash
git add Tests/CodexAdapterTests/CodexLiveTests.swift docs/compatibility.md
git commit -m "test(codex): the live check records a message's phase"
```

### Task 2: The projection reads phase

**Files:**
- Modify: `Sources/WorkspaceUI/DenseTranscript.swift` (`layout`, around lines 318-331; new helper beside `isOwnMessage`)
- Test: `Tests/WorkspaceUITests/DenseTranscriptTests.swift` (new `// MARK: message phase` section)

**Interfaces:**
- Produces: `enum DenseTranscript.MessagePhase: String, Equatable, Sendable { case commentary, partialAnswer = "partial_answer", finalAnswer = "final_answer" }` and `static func phase(of item: DisplayItem) -> MessagePhase?` (nil unless `item.type == "agentMessage"` and `payload.phase` is one of the three raw values exactly).

- [ ] **Step 1: Add a test helper beside `message(_:turn:text:)`**

```swift
private func phased(_ id: String, _ phase: String, turn: String? = "t1", text: String? = nil) -> DisplayItem {
  item(id, turn: turn, role: .assistant, type: "agentMessage",
    payload: ["text": .string(text ?? "Reply \(id)."), "phase": .string(phase)])
}
```

- [ ] **Step 2: Write the failing tests** (ended turns use `turns: [turn()]`; `ids` and `line` are the file's helpers)

```swift
@Test func partialAnswersStandAboveTheFinalAnswer() throws {
  let result = entries([user("u1"), phased("m1", "commentary"), command("c1"), phased("p1", "partial_answer"),
    phased("m2", "commentary"), command("c2"), phased("f1", "final_answer")], turns: [turn()])
  #expect(ids(result) == ["u1", "steps-t1", "p1", "f1"])
  let steps = try #require(line(result))
  #expect(steps.messages == 2)
  #expect(steps.folded.map(\.id) == ["m1", "c1", "m2", "c2"])
}
@Test func aFinalAnswerFollowedByStepsIsStillTheAnswer() {
  let result = entries([user("u1"), phased("f1", "final_answer"), command("c1"), phased("m1", "commentary")],
    turns: [turn()])
  #expect(ids(result) == ["u1", "steps-t1", "f1"])
}
@Test func anEarlierFinalAnswerStaysVisible() {
  let result = entries([user("u1"), phased("f1", "final_answer"), command("c1"), phased("f2", "final_answer")],
    turns: [turn()])
  #expect(ids(result) == ["u1", "steps-t1", "f1", "f2"])
}
@Test func aBlankFinalAnswerFallsBackToPosition() {
  let result = entries([user("u1"), command("c1"), phased("m1", "commentary"), phased("f1", "final_answer", text: "  \n")],
    turns: [turn()])
  #expect(ids(result) == ["u1", "steps-t1", "m1"])
}
@Test func aStoppedTurnEndingOnCommentaryShowsItsLastWords() {
  let result = entries([user("u1"), phased("p1", "partial_answer"), command("c1"), phased("m1", "commentary")],
    turns: [turn("t1", .terminal, .cancelled)])
  #expect(ids(result) == ["u1", "steps-t1", "p1", "m1", "note-t1"])
}
@Test func partialAnswersShowWhenTheLastStepHidesTheAnswer() {
  let result = entries([user("u1"), phased("p1", "partial_answer"), phased("m1", "commentary"), command("c1")],
    turns: [turn()])
  #expect(ids(result) == ["u1", "steps-t1", "p1"])
}
@Test func anUnphasedMessageInAPhasedTurnFolds() throws {
  let result = entries([user("u1"), message("a1"), command("c1"), phased("f1", "final_answer")], turns: [turn()])
  #expect(ids(result) == ["u1", "steps-t1", "f1"])
  #expect(try #require(line(result)).messages == 1)
}
@Test func onlyCodexsThreePhasesCount() {
  for value in ["settled", "FINAL_ANSWER", "final"] {
    let result = entries([user("u1"), phased("a1", value), command("c1"), phased("a2", value)], turns: [turn()])
    #expect(ids(result) == ["u1", "steps-t1", "a2"])
    #expect(DenseTranscript.phase(of: phased("a1", value)) == nil)
  }
}
@Test func aSubAgentsFinalAnswerIsNotTheTurns() {
  var child = phased("s1", "final_answer")
  child.payload = .object((child.payload.objectValue ?? [:]).merging(["parentNativeItemId": "missing"]) { $1 })
  let result = entries([user("u1"), command("c1"), child, phased("m1", "commentary")], turns: [turn()])
  #expect(ids(result) == ["u1", "steps-t1", "m1"])
}
@Test func aRunningPhasedTurnDrawsEveryMessage() {
  let result = entries([user("u1"), phased("m1", "commentary"), command("c1"), phased("p1", "partial_answer")],
    turns: [turn("t1", .running, nil)])
  #expect(ids(result) == ["u1", "steps-t1", "m1", "p1"])
}
@Test func anOpenedPhasedTurnDrawsEachMessageOnce() {
  let result = entries([user("u1"), phased("m1", "commentary"), command("c1"), phased("p1", "partial_answer"),
    phased("f1", "final_answer")], turns: [turn()], open: ["t1"])
  #expect(ids(result) == ["u1", "steps-t1", "m1", "c1", "p1", "f1"])
}
```

(Opened, a folded message is a `.step` row whose id is the item id, so `m1` and `c1` are rows and `p1`, `f1` are messages, each once.)

- [ ] **Step 3: Run them to verify they fail**

Run: `swift test --filter DenseTranscriptTests`
Expected: FAIL: `phase(of:)` is not defined.

- [ ] **Step 4: Implement `MessagePhase` and `phase(of:)`, then replace the `else if / else` branches that set `visible` for an ended turn in `layout`**

The running branch is unchanged. For an ended turn (`isMessage` and `hasText` are the closures already in `layout`):

```swift
let worded = rest.filter { isMessage($0) && hasText($0) }
let answer: DisplayItem?
if let final = worded.last(where: { phase(of: $0) == .finalAnswer }) {
  answer = final
} else if let last = worded.last, !rest.drop(while: { $0.id != last.id }).contains(where: isCountedStep) {
  answer = last
} else {
  answer = nil
}
let above = worded.filter { $0.id != answer?.id && [.partialAnswer, .finalAnswer].contains(phase(of: $0)) }
visible = above + (answer.map { [$0] } ?? [])
```

Update the doc comment on `layout`'s `visible` and on `ActivityLine.messages` to say partial answers are drawn, not folded (D-NNN from Task 4).

- [ ] **Step 5: Run the whole UI suite**

Run: `swift test --filter WorkspaceUITests`
Expected: PASS, with no existing expectation changed.

- [ ] **Step 6: Lint and commit**

```bash
swift format lint --strict --recursive Sources Tests Apps Package.swift
git add Sources/WorkspaceUI/DenseTranscript.swift Tests/WorkspaceUITests/DenseTranscriptTests.swift
git commit -m "feat(ui): an ended Codex turn folds commentary and keeps its partial answers"
```

### Task 3: The fake sends phase, and the coordinator keeps it

**Files:**
- Modify: `Tests/CodexAdapterTests/Fixtures/fake-codex.py` (`stream_message`, the `turn/start` branch, the `thread/turns/list` history item `a_h1`)
- Test: `Tests/CoordinatorTests/SessionTests.swift` (new test after `runsAWholeConversationOverTheSocket`)

**Interfaces:**
- Consumes: nothing from Task 2 (the coordinator does not link `WorkspaceUI`).
- Produces: `stream_message(thread_id, turn_id, text, phase=None, item_id=None)`; a message containing `phased` makes the fake send a `commentary` message (`"Looking around."`, id `item_<turn>_c`) and then the reply as a `final_answer`.

- [ ] **Step 1: Write the failing test**

```swift
@Test func aCodexMessageKeepsItsPhase() async throws {
  let h = try await Harness.start()
  let connection = try await h.addCodex()
  let thread = try await h.newThread(connection)
  let turn = try await h.send(thread, "phased hello")
  _ = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
  let messages = try await h.read(thread).items.filter { $0.type == "agentMessage" }
  #expect(messages.map { $0.payload["phase"]?.stringValue } == ["commentary", "final_answer"])
  #expect(messages.map { $0.payload["text"]?.stringValue } == ["Looking around.", "Hello from fake Codex."])
  await h.stop()
}
```

- [ ] **Step 2: Run it to verify it fails**

Run: `swift test --filter SessionTests/aCodexMessageKeepsItsPhase`
Expected: FAIL: one message, no phase.

- [ ] **Step 3: In `fake-codex.py`,** give `stream_message` the `phase` and `item_id` parameters (when `phase` is set, put `"phase": phase` in both the `item/started` and `item/completed` items, as the app-server does); in `turn/start`, when `"phased" in text`, stream the commentary first and the reply with `phase="final_answer"`; add `"phase": "final_answer"` to history item `a_h1`.

- [ ] **Step 4: Run the Codex and coordinator suites**

Run: `swift test --filter "CodexAdapterTests|SessionTests"`
Expected: PASS.

- [ ] **Step 5: Lint and commit**

```bash
git add Tests/CodexAdapterTests/Fixtures/fake-codex.py Tests/CoordinatorTests/SessionTests.swift
git commit -m "test(coordinator): a Codex message keeps its phase"
```

### Task 4: Decision and gate records

**Files:**
- Create: `docs/decisions/D-NNN-codex-message-phase.md` (number from `Scripts/docs-index.sh --next` when the pull request opens)
- Create: `docs/verification/2026-12-10-codex-message-phase.md` (use the actual date)
- Modify: `docs/milestones.md` only if it lists transcript work this belongs to

- [ ] **Step 1: Write the decision** in the log's style (read `docs/decisions/D-261-the-line-counts-the-messages-it-folds.md` first): first line `## <date> (Codex message phase)`, then one `- **D-NNN An ended Codex turn folds its commentary and keeps its partial answers above the answer (amends D-255 and D-261).**` bullet. It names the spec, the owner's choices (partial answers after the line, in order, above the final; the position fallback; running turns unchanged; approach A "for now"), the rule's seven points in brief, the writer's three calls from the spec, the tests by name, and what Task 1 observed live (version, phase values).

- [ ] **Step 2: Write the gate record** (`## <date>: Codex message phase`): the commands run in Tasks 1 to 3 and their results; fixture-tested and live-checked on one reply; not checked: a real `partial_answer` (none seen in the owner's data), the phone in hand.

- [ ] **Step 3: Check the indexes**

Run: `Scripts/docs-index.sh --check`
Expected: exit 0.

- [ ] **Step 4: Commit**

```bash
git add docs/decisions/D-*-codex-message-phase.md docs/verification/*-codex-message-phase.md
git commit -m "docs: D-NNN Codex message phase"
```
