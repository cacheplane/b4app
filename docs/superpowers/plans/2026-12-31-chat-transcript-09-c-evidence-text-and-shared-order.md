# Evidence Text and Shared Order (Order step 9, C 8 and 9) Implementation Plan

Amended again 2027-01-02 for what landed since (D-436 to D-448); builds, tests and timing are CI's while the Mac is held.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A closed step row builds none of the text it would show when opened, and the transcript and the Mac's card read one order of the thread, built once a change.

**Architecture:** `ToolEvidence.hasDetail(of:)` answers "does this row open?" from the payload's shape, through the same field picks as `detail(of:)`. A pure `ThreadOrder` holds the filter, sort, tree, top level and group keys that are written four times today. On the Mac, `ThreadDetailView` owns a `ThreadOrderMemo` that the transcript and the card both ask, so they share one `ThreadOrder`.

**Tech Stack:** Swift 6, SwiftUI, Foundation, Swift Testing. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`: section C items 8 and 9, Order step 9, and "Where the sections disagree, this holds".

**Branch and dependencies:** one branch, one pull request (C says a pull request a heading; the Order table overrides it), with item 8 committed before item 9. It starts from `main` after:

- step 1 (B1): `RenderWork`, `RenderWorkTests`, `TranscriptWorkload`, `WorkloadModel`, `TranscriptWorkTests`, `TranscriptBudget`, `TranscriptGrowthTimingTests`;
- step 4 (A1): `DenseTranscript.reveal` returns `Destination`, and tests read `.row`;
- step 8 (B2): the `project` and `card` signposts stay around the same two calls.

It needs nothing from steps 5 to 7. Step 8 is pull request 564. This branch, `blove/chat-transcript-09-c-evidence`, was cut from its head, `f2621e3f`: once 564 has landed, merge `main` in, before this merges. Pull requests 558 (D-442) and 562 (step 7, D-446) are not needed: they meet this one in `AGENTS.md`, `docs/milestones.md` and, for 562, another part of `TranscriptView.swift` (`TranscriptRow.note`). Pull request 556 trims or edits tests in `DenseTranscriptTests`, `DenseTranscriptViewTests`, `StepRowTests`, `TurnLineTests` and `ThreadCardViewTests` and edits `Scripts/test-swift.sh`; it removes none named here. Whichever lands second merges `main` again.

D-441 and D-444 change none of this. `LiveRows` decides which items the thread has; `ThreadOrder` only sorts what it is handed, by sequence and then place, and gets no rule by id. An event that a read already covers writes no row, so the array keeps its storage and the memo hits. A read or a page that is taken makes a new array, so the order is built again once, even when the rows are equal. "Once a change" means once for each new items array or new set of superseded sends.

`UI/` is `Sources/WorkspaceUI/`, `UT/` is `Tests/WorkspaceUITests/`.

## Global Constraints

- Claim counts, never speed. Nothing here was timed in the app.
- No row gains or loses its button, title, mark or place, except the turnless command of Task 2.
- Emptiness of a message is `text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }`. Never `Character.isWhitespace`: they differ on U+200B.
- `ThreadOrder` and `ToolEvidence` stay pure: no SwiftUI, no model.
- `ThreadOrderMemo` never compares items' contents. Entries and cards stay uncached.
- Both forms (`.card`, `.line`) and both platforms go through the same rule. The memo is the Mac's only; without one, callers build directly.
- Counting tests use a thread id of their own, never `t1`, and sit inside `#if DEBUG`.
- `RenderWork` budgets only go down.
- The text-growth limit stays at 64. Step 1 measured text ratios of about 1.7 (1.68 to 1.75) with closed rows' text still read, so the spec's "below 4" for this step would pass before the change and prove nothing. What fails before and passes after is the count of `.evidence`; the ratios are recorded beside it (D-432: counts gate, time informs).
- **While another session holds the Mac**, no step builds, tests or times anything locally, and CI's run is the first build. That covers the runs in Task 1 Steps 3 and 6, Task 2 Steps 2 and 5, Task 3 Steps 2, 3 and 7, and Task 4 Step 1. In place of each "see it fail", trace the test through the old code and write down which assertion fails and with what value. Do not write a stand-in `hasDetail`. Do not push tests ahead of the code only to see them fail, do not weaken a test to save a run, and never report an expected result as seen. Still run here: the format lint, `Scripts/docs-index.sh --check`, `python3 Scripts/check_target_dependencies.py`, `git diff --check`, the greps and the Python script tests.
- **The Swift in this plan is uncompiled text**, read against `f2621e3f`. Where a block does not fit the code, keep what it is for and say so in the report.
- With a free Mac, run tests with `./Scripts/test-swift.sh --filter '...'`, one run at a time. Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. End commit messages with the session's `Co-Authored-By` line.
- `Scripts/ci_scope.py` and `Scripts/test-swift.sh` need no edit: `Tests/WorkspaceUITests/` already selects `apple`, and the one new suite falls in the ordinary batch. Nor does `.github/workflows/ci.yml`: since D-425 a restored build recompiles the callers of a changed signature, so the SwiftPM cache key stays.

## Review Focus

1. A step whose only evidence is its directory has no button, and a present null `input` still hides `arguments`. (Task 1)
2. A background task's "Show in Transcript", for a command after a send that never left: the turn that opens is the one that draws it. (Task 2)
3. An item rewritten in place, so the count is the same: both views show the new one. (Task 3)
4. A later turn arrives before any of its items, so a never-sent message must go while the items have not changed. (Task 3)
5. A transcript with no memo (the iPhone, the sidebar's previews) draws the same rows as one with it. (Task 3)

## What the code says where the spec is brief

Anchors were read again at `f2621e3f` (main with step 8); find each place by its symbol. `DenseTranscript.swift`: `drawn` 189, `entries` 197 (its filter, sort and tree 206-216, its keys 224), `groupKeys` 299, `isOwnMessage` 444-448, `shows` 668-671, `Tree` 673, `Rows.entries` 742-744, `stepRow` 809 and 812, `reveal` 913-944. `WorkCard.swift`: `of` 207 (its order 219-222, its keys 238-239), `holders` 273-287 (its order 276-277). `ThreadCardView.swift`: `card(asking:)` 44-51, the jump 93-96, `CardFolds.reveal` 121-128. `TranscriptView.swift`: `reveal` 411-444, `window(_:)` 557-566. `ToolEvidence.swift` 37-64, `CardRoom.swift` 49-52, `ThreadsView.swift` 81-122 and `SidebarErrorBanner.swift:15` (in `UI/Sidebar/`) are as they were. `TranscriptWindow.swift` (D-438) orders nothing and does not change.

- `hasDetail`'s rule was checked against `shows` and `JSONValue`: a value of the wrong type reads as nil, and `raw` is built exactly when nothing else, `cwd` included, was found.
- On this Mac, scanning every Unicode scalar, "contains a scalar outside `whitespacesAndNewlines`" and "trims to a non-empty text" agreed on all of them; `Character.isWhitespace` differed on U+200B alone. Test scalars, not characters.
- `WorkCard.holders` sorts by sequence without the tie-break. `ThreadOrder` gives it one.
- `reveal` has the card's fault too: it groups without the superseded rule and can name a turn that is not drawn.
- The memo's extra copy costs nothing today: `applyToDetail` already works on a copy of `detail`.
- `DenseTranscript.swift` imports only `WorkspaceProtocol`. Naming `CharacterSet` there needs `import Foundation`.
- `WorkCard.doing` reads a finished command's time only when no command runs. Every `TranscriptWorkload` has one running, so `TranscriptWorkTests` cannot see that cost: it reads no evidence before this change either.
- `DenseTranscript.drawn` and `groupKeys` have no other callers, so they move into `ThreadOrder` as private helpers. `Tree`, `Rows` and `ancestors(of:in:tree:)` stay in `DenseTranscript`.
- `SidebarErrorBanner.swift:15` does **not** take the memo (the spec leaves it open). It is in a model extension with no environment, and runs only while an error stands.
- Left alone: a closed B4 row's **title** still describes its whole input before it is cut to 80 characters (`DenseTranscript.title(of:)`, `toolCall`), and `thoughtText` still joins a closed thought's summary. The spec names neither.

Rulings made on 2027-01-02, where what landed differs from the plan:

- **A jump to an item nothing draws is not `.missing`.** D-438 keeps `.missing` for an item the thread does not have and answers `.notDrawn` for one without a row, and a landed test holds it (`aJumpToAStepWithNoRowSaysSoAndMovesNothing`). So `reveal` gives `.row` with nothing to open (Task 2).
- **No test is seen to fail before its change.** The Mac is held, and CI gets the tests and the code together. Failures are traced by reading, and the record says so.
- **The "before" timings are CI's**, from runs whose projection and card are the same code as this branch's base. They inform and decide nothing.
- **The Release build and the look by hand at the Mac's card wait for a free Mac.** Neither is a condition for merging.

## Files

| File | Change |
|---|---|
| `UI/ToolEvidence.swift` | `hasDetail(of:)`, `output(of:)`, the shared picks |
| `UI/ThreadOrder.swift` (new) | `ThreadOrder`, `ThreadOrderMemo`; no SwiftUI |
| `UI/ThreadCard/CardRoom.swift` | the environment value `threadOrders`, beside `cardRoom` |
| `UI/DenseTranscript.swift` | uses both; loses `shows`, `drawn`, `groupKeys` |
| `UI/ThreadCard/WorkCard.swift`, `UI/ThreadCard/ThreadCardView.swift` | read the shared order |
| `UI/TranscriptView.swift`, `UI/ThreadsView.swift` | take and own the memo |
| `UI/RenderWork.swift` | the kind `orders` |
| `UT/ThreadOrderTests.swift` (new) | the order and the memo |
| `UT/TranscriptGrowthTimingTests.swift` | the comment on `textLimit` only |

---

### Task 1: Closed rows build no text

While another session holds the Mac, nothing here is built, tested or timed locally: CI's run is the first build, and each "see it fail" is a trace by reading. Each Swift block is uncompiled text. Run the format lint, and hold to the Global Constraints.

**Files:**
- Modify: `UI/ToolEvidence.swift:37-64`; `UI/DenseTranscript.swift` (`isOwnMessage` 444-448, `shows` 668-671, `Rows.entries` 742-744, `stepRow` 809 and 812)
- Test: `UT/ToolEvidenceTests.swift`, `UT/TranscriptCorpusTests.swift` (`check(_:)`, 85), `UT/DenseTranscriptTests.swift`, `UT/RenderWorkTests.swift`; `UT/TranscriptGrowthTimingTests.swift:23-24` (the comment on `textLimit`)

**Interfaces:**
- Consumes (step 1): `RenderWork.note(_:_:in:)`, `RenderWork.counts(of:)`, the kind `evidence`, `TranscriptGrowthTimingTests.textGrows(_:)` and its JSON files (only `textLimit`'s comment changes).
- Produces: `static func ToolEvidence.hasDetail(of item: DisplayItem) -> Bool`, which counts nothing; `static func ToolEvidence.output(of item: DisplayItem) -> Output`, which counts one `evidence`.

- [ ] **Step 1: Write the table** in `ToolEvidenceTests`. `shows` is the old private rule, copied. Uncompiled text:

```swift
/// What `DenseTranscript` asked of a detail before `hasDetail`: the oracle.
static func shows(_ detail: ToolEvidence.Detail) -> Bool {
  detail.input != nil || detail.output != .none || detail.exitCode != nil || !detail.changes.isEmpty
    || detail.raw != nil
}

@Test func hasDetailIsWhatTheDetailShows() {
  let keys = ["input", "arguments", "aggregatedOutput", "output", "exitCode", "changes"]
  let values: [JSONValue?] = [nil, .null, "", " \n", ["k": 1], [], [["path": "a"]], 7, true]
  let directories: [JSONValue?] = [nil, "/repo", "", .null, 7]
  func check(_ payload: JSONValue) {
    var item = tool("toolCall", [:])
    item.payload = payload
    #expect(ToolEvidence.hasDetail(of: item) == Self.shows(ToolEvidence.detail(of: item)), "\(payload)")
  }
  // Every key alone, and every two together: one hides the other where both name the same thing.
  for (index, first) in keys.enumerated() {
    for second in keys[(index + 1)...] {
      for (a, b) in values.flatMap({ a in values.map { (a, $0) } }) {
        for cwd in directories {
          var payload: [String: JSONValue] = [:]
          (payload[first], payload[second], payload["cwd"]) = (a, b, cwd)
          check(.object(payload))
        }
      }
    }
  }
  for payload: JSONValue in [.null, "text", [], 7] { check(payload) }
}

@Test func aDirectoryAloneOpensNothingAndANullInputHidesTheArguments() {
  func has(_ payload: [String: JSONValue]) -> Bool { ToolEvidence.hasDetail(of: tool("toolCall", payload)) }
  #expect(!has(["cwd": "/repo", "status": "inProgress"]))
  #expect(!has(["cwd": "/repo", "input": .null, "arguments": ["q": 1]]))
  #expect(has(["cwd": "/repo", "output": .null]))
  #expect(has(["name": "t"]))
}
```

In `TranscriptCorpusTests.check(_:)`, for every item of the scenario: `ToolEvidence.hasDetail(of: item) == ToolEvidenceTests.shows(ToolEvidence.detail(of: item))`.

- [ ] **Step 2: Write the counting tests.** In `DenseTranscriptTests` (uncompiled text):

```swift
#if DEBUG
  @Test func onlyAnOpenedAgentBuildsEvidence() {
    let thread = "evidence-\(UUID().uuidString)"
    let input: [String: JSONValue] = ["name": "Read", "input": ["file_path": "a.swift"], "output": "ok"]
    var agent = input
    (agent["agent"], agent["title"]) = (true, "look")
    let items = numbered([
      user("u"), item("c1", role: .tool, type: "toolUse", status: "completed", payload: input),
      item("c2", role: .tool, type: "toolUse", status: "failed", payload: input),
      item("a1", role: .tool, type: "subAgent", status: "completed", payload: agent),
    ]).map { item in
      var item = item
      item.threadId = thread
      return item
    }
    func opened(_ open: Set<String>) -> [DenseTranscript.Entry] {
      DenseTranscript.entries(items: items, turns: [turn()], open: open)
    }
    func evidence() -> Int { RenderWork.counts(of: thread)[.evidence] ?? 0 }
    let rows = opened(["t1"]).compactMap { if case .step(let row) = $0 { row } else { nil } }
    #expect(rows.map(\.id) == ["c1", "c2", "a1"] && rows.allSatisfy(\.opens))
    #expect(evidence() == 0)
    #expect(opened(["t1", "a1"]).contains { if case .output = $0 { true } else { false } })
    #expect(evidence() == 1)
  }
#endif

/// True before `isOwnMessage` stopped copying the text, and kept: `Character.isWhitespace` would make it an answer.
@Test(arguments: ["", " \r\n\t", "\u{200B}", "\u{00A0}"]) func aMessageOfOnlySpaceIsNoAnswer(_ text: String) {
  #expect(!DenseTranscript.isOwnMessage(message("m", text: text)))
  let result = entries([user("u"), message("a"), message("m", text: text)], turns: [turn()])
  #expect(ids(result) == ["u", "steps-t1", "a"])
}
```

In `RenderWorkTests`, drop `.evidence` from every expected dictionary of `aProjectionCountsItsTurnsAndTheEvidenceItReads` and `aCardCountsItselfAndItsOpenedSteps`, and rename them `aProjectionCountsItsTurnsAndReadsNoEvidence` and `aCardCountsItselfAndReadsNoEvidence`. The comment "The three steps of the opened turn." goes with the count it explains. Add there (uncompiled text):

```swift
/// Between commands the card shows the last one's time.
@Test func theCardsLastCommandReadsNoEvidence() {
  let thread = "last-\(UUID().uuidString)"
  var detail = CardFixture.detail(
    [CardFixture.turn()], [CardFixture.user(), CardFixture.runs("c1", took: 31)])
  for index in detail.items.indices { detail.items[index].threadId = thread }
  guard case .doing(let doing)? = WorkCard.of(detail)?.rows.last else {
    Issue.record("no command")
    return
  }
  #expect(doing.seconds == 31)
  #expect(RenderWork.counts(of: thread)[.evidence] == nil)
}
```

- [ ] **Step 3: See them fail, by reading while the Mac is held.** Without `hasDetail` the tests do not compile, so trace them through the old rule, with no stand-in, and write down each value:
  - `onlyAnOpenedAgentBuildsEvidence`: 3 where 0 is expected, then 7 where 1 is. The second projection builds the three rows again, and the opened agent's detail.
  - `theCardsLastCommandReadsNoEvidence`: 1 where there should be none. `WorkCard.doing` asks `stepRow` for the time.
  - The dictionaries in `RenderWorkTests`: `.evidence` is 3, 3 and 2.
  - The two tables, the corpus's check and `aMessageOfOnlySpaceIsNoAnswer` hold the new rule to the old one. They are guards, not proofs.

  With a free Mac the command is `./Scripts/test-swift.sh --filter 'ToolEvidenceTests|TranscriptCorpusTests|DenseTranscriptTests|RenderWorkTests'`. Expected: FAIL to compile, no member `hasDetail`.
- [ ] **Step 4: Implement `hasDetail(of:)` and `output(of:)`.** True when any holds: `cwd` is not a string; `input ?? arguments` is present and not null; `aggregatedOutput ?? output` is present, null included; `exitCode` is a number; `changes` is a non-empty array. Private helpers pick the input and output values for `detail`, `output` and `hasDetail` alike. `detail(of:)` still counts one `evidence`, not two.
- [ ] **Step 5: Use them.** `stepRow` asks `hasDetail` for an agent, a step and any other row. An opened agent asks `output(of:)`, and `hasDetail` only where it has no children and no output. Delete `shows`. Give `isOwnMessage` the scalar rule, with `import Foundation` at the top of `DenseTranscript.swift`. `WorkCard.doing` does not change. In `TranscriptGrowthTimingTests`, the comment on `textLimit` becomes: "Catches only strongly super-linear growth: the ratios were near 2 at first. That a closed row builds no evidence text is held by the count of `.evidence` (`DenseTranscriptTests.onlyAnOpenedAgentBuildsEvidence`), not by this limit."
- [ ] **Step 6: Run** Step 3's command with `|StepRowTests|TurnLineTests|WorkCardTests|TranscriptWorkTests` added. Expected: PASS. While the Mac is held this is CI's: trace the changed tests through the new code instead, and do not call them passed.
- [ ] **Step 7: Name the "before" timings.** Nothing is timed here. "Before" is the `swift-timing` artifact of two or three CI runs without this change, whatever branch they ran on; "after" is this pull request's, read in Task 4. `gh api "repos/{owner}/{repo}/actions/artifacts?name=swift-timing"` lists them and `gh run download <run> -n swift-timing` fetches one; they last 7 days, so note each run, its commit and its numbers now. Use runs whose `DenseTranscript.swift`, `ToolEvidence.swift`, `WorkCard.swift` and growth suite are this branch's base's. Three are: 53206344352 (`244bb532`, main), 53218083329 (`d727690d`, step 6) and 53223319733 (`c0a64a4c`, pull request 558). They go on 2027-01-09.

  Compare each text ratio with the range of the "before" runs. They come from different hosted Macs, so they inform and decide nothing; if one is clearly above that range, look for text still read and report it. If an "after" `shortMs` is under 1, raise that rule's `repeats`, not the limit. Do not lower `textLimit`.
- [ ] **Step 8: Commit** `perf(transcript): build no evidence text for a closed row`

### Task 2: One order, and the card's missing command

While another session holds the Mac, nothing here is built, tested or timed locally: CI's run is the first build, and each "see it fail" is a trace by reading. Each Swift block is uncompiled text. Run the format lint, and hold to the Global Constraints.

**Files:**
- Create: `UI/ThreadOrder.swift`, `UT/ThreadOrderTests.swift`
- Modify: `UI/DenseTranscript.swift` (`drawn` 189, `entries` 197-281, with its order at 206-216 and its keys at 224, `groupKeys` 299, the comment on `Tree` 673-675, `reveal` 911-944); `UI/ThreadCard/WorkCard.swift` (`of`, its order 219-222 and its keys 238-239; `holders` 273-287); `UI/RenderWork.swift`
- Test: `UT/WorkCardTests.swift` (after line 181), `UT/DenseTranscriptTests.swift`, `UT/RenderWorkTests.swift`, `UT/ThreadOrderTests.swift`

**Interfaces:**
- Consumes: `DenseTranscript.Tree`, `isNeverSent(_:)`; step 4's `DenseTranscript.Destination` and the tests' `.row`; step 1's `RenderWork`.
- Produces (uncompiled text):
  ```swift
  struct ThreadOrder {
    let superseded: Set<String>     // turns whose send never left, once a later turn exists
    let ordered: [DisplayItem]      // by sequence, then by place in `items`
    let tree: DenseTranscript.Tree
    let topLevel: [DisplayItem]
    let groupKeys: [String?]        // one for each of `topLevel`
    init(items: [DisplayItem], turns: [Turn])
    static func superseded(in turns: [Turn]) -> Set<String>
  }
  ```
  and `RenderWork.Kind.orders`, noted once in `ThreadOrder.init`, its thread from the first item given.

- [ ] **Step 1: Write the failing tests.** In `WorkCardTests`, after `aSendThatNeverLeftTakesNothingFromTheTurnBefore` (uncompiled text):

```swift
/// Two sends that never left: the first is not drawn, so a command after it is the turn's before it.
@Test func theCardReadsTheTranscriptsOrder() {
  let turns = [
    F.ended(openWork: 1), F.ended(.failed, "t2", submission: .prepared),
    F.ended(.failed, "t3", submission: .prepared),
  ]
  let items = [
    F.user(), F.agent("a1"), F.user("u2", turn: "t2"), F.runs("c1", turn: nil), F.user("u3", turn: "t3"),
  ]
  // The transcript leaves the command to the card.
  #expect(F.ids(F.entries(turns, items)) == ["u", "u3", "note-t3"])
  #expect(drawn(made(turns, items)) == ["✓ 1 step", "* Agent: check the hub's query", "  Working"])
  #expect(WorkCard.holders(of: "c1", in: F.detail(turns, items))?.contains(WorkCard.soleId) == true)
}
```

In `DenseTranscriptTests`, beside the reveal tests (uncompiled text):

```swift
@Test func revealReadsTheOrderThatIsDrawn() throws {
  let turns = [
    turn("t1"), turn("t2", .terminal, .failed, submission: .prepared), turn("t3", .running, nil),
  ]
  let items = numbered([user("u1"), user("u2", turn: "t2"), command("c1", turn: nil), user("u3", turn: "t3")])
  let reveal = try #require(DenseTranscript.reveal(itemId: "c1", items: items, turns: turns).row)
  #expect(reveal.groups == ["t1"])
  #expect(ids(DenseTranscript.entries(items: items, turns: turns, open: reveal.groups)).contains("c1"))
  // Nothing draws the message that never left: nothing is opened for it, and the jump says `notDrawn` (D-438).
  #expect(
    DenseTranscript.reveal(itemId: "u2", items: items, turns: turns)
      == .row(DenseTranscript.Reveal(groups: [], rowId: "u2")))
}
```

In `ThreadOrderTests` (`@Suite struct`, `typealias F = CardFixture`; uncompiled text):

```swift
@Test func itemsWithOneSequenceKeepTheirPlace() {
  var items = F.numbered([F.user(), F.runs("c1"), F.runs("c2", parent: "c1"), F.runs("c3")])
  for index in items.indices { items[index].sequence = [2, 1, 1, 1][index] }
  let order = ThreadOrder(items: items, turns: [F.turn()])
  #expect(order.ordered.map(\.id) == ["c1", "c2", "c3", "u"])
  #expect(order.topLevel.map(\.id) == ["c1", "c3", "u"] && order.groupKeys == ["t1", "t1", "t1"])
}

@Test func onlyAnEarlierSendThatNeverLeftGoes() {
  let unsent = { F.ended(.failed, $0, submission: .prepared) }
  #expect(ThreadOrder.superseded(in: [unsent("t1")]) == [])
  #expect(ThreadOrder.superseded(in: [unsent("t1"), F.ended(.failed, "t2"), unsent("t3")]) == ["t1"])
}
```

- [ ] **Step 2: See them fail, by reading while the Mac is held.** Trace both through the code before this task and write down each value. The fault is traced and not reproduced; the record says so.
  - `theCardReadsTheTranscriptsOrder` FAILS: `c1` has no turn and follows `u2`, so `groupKeys` gives it `t2`, while the card holds `t1`. The card has no "1 step" row, and `holders` is nil. Its first expectation, the transcript's, is true already.
  - `revealReadsTheOrderThatIsDrawn` FAILS (`["t2"]` for both items).
  - `itemsWithOneSequenceKeepTheirPlace` is a guard: Swift's sort keeps the order in practice. `onlyAnEarlierSendThatNeverLeftGoes` proves the new type only, and does not compile before it.

  With a free Mac: `./Scripts/test-swift.sh --filter 'WorkCardTests|DenseTranscriptTests'`, with `ThreadOrderTests.swift` not yet added.
- [ ] **Step 3: Implement `ThreadOrder`** and move all four callers to it. `drawn` and `groupKeys` become its private helpers. `entries` filters its turns by `order.superseded`. `WorkCard.of` builds the order after its early return, so a thread with no card makes none. `reveal` keeps its first guard, which asks `items`, so `.missing` still means only that the thread has no such item. One that the order leaves out (a send that never left, an emptied plan) is in no group, so it comes back as `.row` with nothing to open, which `TranscriptView` answers with `.notDrawn` (D-438). This needs no branch of its own. Say so in `reveal`'s doc comment. In the comment on `Tree`, "Made once a projection" becomes "Made once an order".
- [ ] **Step 4: Add `orders`** to the expected dictionaries in `RenderWorkTests`: `aProjectionCountsItsTurnsAndReadsNoEvidence` 1 then 2, `aCardCountsItselfAndReadsNoEvidence` 1.
- [ ] **Step 5: Run** `./Scripts/test-swift.sh --filter 'ThreadOrderTests|WorkCardTests|DenseTranscriptTests|DenseTranscriptViewTests|StepRowTests|TurnLineTests|CardProblemTests|TranscriptCorpusTests|RenderWorkTests'`. Expected: PASS, `aJumpToAStepWithNoRowSaysSoAndMovesNothing` among them. While the Mac is held this is CI's. Then, here, `grep -rnE '\bTree\(' Sources/WorkspaceUI --include='*.swift'` shows one call, in `ThreadOrder.swift`.
- [ ] **Step 6: Commit** `fix(transcript): the card reads the transcript's order`

### Task 3: The Mac builds it once a change

While another session holds the Mac, nothing here is built, tested or timed locally: CI's run is the first build, and each "see it fail" is a trace by reading. Each Swift block is uncompiled text. Run the format lint, and hold to the Global Constraints.

**Files:**
- Modify: `UI/ThreadOrder.swift`; `UI/DenseTranscript.swift` (`entries`, `reveal`); `UI/ThreadCard/WorkCard.swift` (`of`, `holders`); `UI/ThreadCard/ThreadCardView.swift` (step 8's `card(asking:)` 44-51, `onChange(of: model.transcriptReveal)` 93-96, `CardFolds.reveal` 121-128); `UI/ThreadCard/CardRoom.swift:49-52`; `UI/TranscriptView.swift` (`TranscriptView.reveal` 411-444, `TranscriptContent.window(_:)` 557-566); `UI/ThreadsView.swift:81-122`
- Test: `UT/ThreadOrderTests.swift`, `UT/ThreadCardViewTests.swift`, `UT/TranscriptCorpusTests.swift`, `UT/TranscriptWorkTests.swift`

**Interfaces:**
- Consumes: Task 2's `ThreadOrder`; step 1's `WorkloadModel` (`isAtRest`, `transport`, `workload.events`), `TranscriptBudget`.
- Produces (uncompiled text):
  ```swift
  // ThreadOrder.swift
  @MainActor final class ThreadOrderMemo {
    func order(items: [DisplayItem], turns: [Turn]) -> ThreadOrder
  }
  extension ThreadOrderMemo? { func order(items: [DisplayItem], turns: [Turn]) -> ThreadOrder }  // nil builds
  // CardRoom.swift, which already imports SwiftUI and builds on both platforms
  extension EnvironmentValues { @Entry var threadOrders: ThreadOrderMemo? }
  ```
  `DenseTranscript.entries`, `DenseTranscript.reveal`, `WorkCard.of`, `WorkCard.holders` and `CardFolds.reveal` each gain a last parameter `orders: ThreadOrderMemo? = nil`. `TranscriptBudget.toolOrders = 1`, `flushOrders = 1`.

- [ ] **Step 1: Write the hosted test** in `ThreadCardViewTests` (uncompiled text):

```swift
#if DEBUG
  @Test func oneNewItemIsPutInOrderOnce() async throws {
    let work = try await WorkloadModel(
      TranscriptWorkload(seed: 9, turns: 4, toolsPerTurn: 3, textLength: 40, mix: .tools))
    let thread = work.workload.detail.thread.id
    let screen = try await screen(work.model)
    defer { screen.close() }
    func orders() -> Int { RenderWork.counts(of: thread)[.orders] ?? 0 }
    /// Ten passes at rest that build none.
    func settled() async throws {
      var (last, passes) = (-1, 0)
      try await screen.until("nothing left to draw") {
        passes = work.isAtRest && orders() == last ? passes + 1 : 0
        last = orders()
        return passes == 10
      }
    }
    try await screen.until("the card") { screen.has("turn-card") }
    try await settled()
    let before = orders()
    #expect(before > 0)
    work.transport.emit(try #require(work.workload.events.first { $0.kind == .toolStarted }))
    try await screen.until("the new command") {
      work.model.detail?.items.contains { $0.id == "s4.new" } == true
    }
    try await settled()
    #expect(orders() - before == 1)
    await work.model.disconnect()
  }
#endif
```

- [ ] **Step 2: See it fail, by reading while the Mac is held.** Traced through Task 2's code the value is 2 where 1 is expected: one from `DenseTranscript.entries`, one from `WorkCard.of`, each of which runs once for a tool's start (`TranscriptBudget.toolProjections` and `toolCards`). It is one more if the end of the card's first hold (1.35 s), which draws the card again, falls in between; with the memo that drawing builds none. With a free Mac: `./Scripts/test-swift.sh --filter 'ThreadCardViewTests/oneNewItemIsPutInOrderOnce'`.
- [ ] **Step 3: Write the memo's tests** in `ThreadOrderTests` (uncompiled text):

```swift
#if DEBUG
  private func made(_ ids: [String], thread: String) -> [DisplayItem] {
    F.numbered(ids.map { F.runs($0) }).map { item in
      var item = item
      item.threadId = thread
      return item
    }
  }

  @Test func theMemoBuildsForNewItemsAndForASupersededSendAlone() {
    let thread = "memo-\(UUID().uuidString)"
    func built() -> Int { RenderWork.counts(of: thread)[.orders] ?? 0 }
    let memo = ThreadOrderMemo()
    var items = made(["c1", "c2"], thread: thread)
    let unsent = F.ended(.failed, "t1", submission: .prepared)
    #expect(memo.order(items: items, turns: [F.turn()]).ordered.count == 2)
    // The turn's end moves nothing.
    #expect(memo.order(items: items, turns: [F.ended()]).ordered.count == 2)
    #expect(memo.order(items: items, turns: [unsent]).ordered.count == 2)
    #expect(built() == 1)
    // A later turn, and the same items: the send that never left goes.
    #expect(memo.order(items: items, turns: [unsent, F.turn("t2")]).ordered.isEmpty)
    #expect(built() == 2)
    // Nothing is superseded any more: another order of the same items.
    #expect(memo.order(items: items, turns: [F.turn()]).ordered.count == 2)
    #expect(built() == 3)
    // One rewritten in place: as many items and the same turns, another content.
    items[1].payload = ["command": "changed"]
    #expect(memo.order(items: items, turns: [F.turn()]).ordered[1].payload["command"] == "changed")
    #expect(built() == 4)
  }

  /// The memo keeps the array it read, so no later one can stand at its address.
  @Test func anArrayThatHasGoneIsNeverTakenForAnother() {
    let memo = ThreadOrderMemo()
    for index in 0..<200 {
      let one = made(["c\(index)"], thread: "gone")
      #expect(memo.order(items: one, turns: [F.turn()]).ordered.first?.id == "c\(index)")
    }
  }
#endif
```

In `TranscriptCorpusTests.check(_:)`, for no group open and for every group open: `entries` given one `ThreadOrderMemo` for the whole scenario equals `entries` given none. Without `ThreadOrderMemo` none of these compile, so they prove the new type only, and there is nothing to run first. `anArrayThatHasGoneIsNeverTakenForAnother` is a guard: a memo that did not retain the array fails it only if an address is used again.

- [ ] **Step 4: Implement the memo.** One entry: the retained items array, the superseded ids, the order. It hits when the address from `withUnsafeBufferPointer`, the count and `ThreadOrder.superseded(in:)` are equal. It is not `@Observable`; a comment says why the array is retained and why contents are never compared.
- [ ] **Step 5: Wire it.** `ThreadDetailView` owns it in `@State`, Mac only, beside `cardRoom`, and sets `\.threadOrders` outside the `safeAreaInset`, so the transcript and the dock both get it. `cardRoom` stays on the dock. `TranscriptContent`, `TranscriptView` and `ThreadCardView` read it with `@Environment(\.threadOrders)`. They pass it on in `window(_:)`, in `TranscriptView.reveal` (to both `DenseTranscript` calls), in `card(asking:)` and in the call of `CardFolds.reveal`. `DenseTranscript.reveal` and `WorkCard.holders` give it to the `entries` and `of` calls they make. The `project` and `card` signposts stay where they are. The order is now built inside whichever of the two asks first, and the other's interval is without it. A recording from before this change is compared by the sum of the two, never by one.
- [ ] **Step 6: Tighten the budgets.** In `TranscriptWorkTests`, `aTokenReachesOneBlock` expects `spent[.orders]` 0; the tool and live output tests expect it above 0 and at most `toolOrders` and `flushOrders`, through a parameter of their helper `expectWithin`. Without the memo each would be 2, by reading.
- [ ] **Step 7: Run** `./Scripts/test-swift.sh --filter 'ThreadOrderTests|TranscriptCorpusTests|TranscriptWorkTests|DenseTranscriptViewTests|TranscriptScrollTests|TranscriptSignpostsTests'`, then `./Scripts/test-swift.sh --filter 'ThreadCardViewTests'` by itself. Expected: PASS, `anEditInTheMiddleStillShows` among them. While the Mac is held this is CI's. `TranscriptSignpostsTests` reads only the marks' values, so by reading it still passes.
- [ ] **Step 8: Commit** `perf(transcript): the transcript and the card share one order`

### Task 4: The record

**Files:**
- Create: `docs/decisions/D-NNN-one-order-for-the-transcript-and-the-card.md`, `docs/verification/YYYY-MM-DD-evidence-text-and-shared-order.md` (the day it is run)
- Modify: `AGENTS.md` (Layout), `docs/milestones.md`

**Interfaces:**
- Consumes: Task 1's "before" runs, the values traced in the three tasks, the counts above.
- Produces: the decision number that section E's triggers and later plans cite.

- [ ] **Step 1: Check both platforms.** CI runs the whole suite and builds both apps in Debug. Once the pull request has run, read its log for new warnings in the changed files. The Release build (`swift build -c release --target WorkspaceUI`) is made once the Mac is free and is no condition for merging. By reading, check that nothing in `Sources` or `Apps` outside `#if DEBUG` names `RenderWork.counts`.
- [ ] **Step 2: Write the decision.** Take the number with `Scripts/docs-index.sh --next` when the pull request opens; `D-NNN` stands for it until then (the next free one was D-449 on 2027-01-02). It **extends D-393** (the card also leaves out a send that never left once a later turn exists) and **D-432** (the kind `orders`, two new budgets, and the count that now holds closed rows' text). D-255, D-438, D-444 and D-448 stand, and it amends nothing. It says: one `ThreadOrder`; the memo's key (the items array's storage and count, and the superseded sends), why it retains the array, and that a reread counts as new; the order is built inside whichever of the `project` and `card` marks asks first, so a recording from before this change is compared by the sum of the two, never by one; entries and cards stay uncached until a measurement asks; whether a row opens is `ToolEvidence.hasDetail`; the sidebar's error check builds its own order; a jump to an item nothing draws opens nothing and is still `.notDrawn` (D-438).
- [ ] **Step 3: Write the gate record.** It says first that nothing was built or run locally, that no test was seen to fail before its change, and that CI cannot show it. Then: the base commit; the CI run with its commit, or that there is none yet; the tests in the three lists below, checked against the tests as written, the proofs with the value each gave before, marked "by reading"; the counts after, which CI asserts (`.evidence` 0 for closed rows, 1 order for a tool's event); the six growth ratios with their runs, from GitHub's Macs, said to inform and not to gate. Not done: a local build or test, a Release build, a run of either app (on the Mac: an opened step, and "Show in Transcript" into the card after a send that never left), a real iPhone or iPad, Instruments, any timing on one machine. Claim no speed.
  - **Proofs**, which fail on the old code: `onlyAnOpenedAgentBuildsEvidence`, `theCardsLastCommandReadsNoEvidence` and the changed dictionaries of the two `RenderWorkTests`; `theCardReadsTheTranscriptsOrder`, and `revealReadsTheOrderThatIsDrawn` for `c1` and for `u2`; `oneNewItemIsPutInOrderOnce` and the `orders` budgets for a tool's start and live output, each 2 without the memo.
  - **Proofs of the new types only**, which do not compile before them: `onlyAnEarlierSendThatNeverLeftGoes`, `theMemoBuildsForNewItemsAndForASupersededSendAlone`, and `orders` in `RenderWorkTests`.
  - **Guards**: `hasDetailIsWhatTheDetailShows`, `aDirectoryAloneOpensNothingAndANullInputHidesTheArguments` and the corpus's check of `hasDetail`; `aMessageOfOnlySpaceIsNoAnswer`; `itemsWithOneSequenceKeepTheirPlace`; `anArrayThatHasGoneIsNeverTakenForAnother`; the corpus with and without a memo; no `orders` for a token; `anEditInTheMiddleStillShows`; `aJumpToAStepWithNoRowSaysSoAndMovesNothing`; `TranscriptGrowthTimingTests`; the suites that exist.
- [ ] **Step 4: Update `AGENTS.md`.** In the bullet on the Mac thread's card, after the sentence on `DenseTranscript.entries` and `reveal`: "`ThreadOrder` (`Sources/WorkspaceUI/ThreadOrder.swift`; D-NNN) is the one rule for a thread's order, sub-agent tree and groups, read by both and by `WorkCard`; on the Mac `ThreadDetailView` owns the `ThreadOrderMemo` they share, which goes by the items' storage and never compares them. Whether a step row opens is `ToolEvidence.hasDetail`, which builds no text; `ToolEvidence.detail` is only for a row that is open." In the bullet on `RenderWork.swift`, "diff splits and rows" becomes "diff splits, rows and orders", and "no projection, card or whole parse" becomes "no projection, order, card or whole parse". In `docs/milestones.md` add a checked line after the last transcript step's, `implemented` and `fixture-tested` on CI only, not live-tested, with the record, and a row after the last one in the table near the end.
- [ ] **Step 5: Run** `Scripts/docs-index.sh --check`, the format lint, `python3 Scripts/check_target_dependencies.py`, `git diff --check` and `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'`. Expected: PASS. These run here, held Mac or not.
- [ ] **Step 6: Commit** `docs: one order for the transcript and the card`, then open the pull request. Once its checks have run, put the run, its commit and the "after" ratios in the record. What waits for a free Mac does not hold the merge: the Release build, and a look at the Mac app for the one change that can be seen (a command that belonged to no turn, after a send that never left, is now in the card while an agent still works).
