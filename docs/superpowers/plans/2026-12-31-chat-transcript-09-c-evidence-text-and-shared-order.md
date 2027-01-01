# Evidence Text and Shared Order (Order step 9, C 8 and 9) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A closed step row builds none of the text it would show when opened, and the transcript and the Mac's card read one order of the thread, built once a change.

**Architecture:** `ToolEvidence.hasDetail(of:)` answers "does this row open?" from the payload's shape, through the same field picks as `detail(of:)`. A pure `ThreadOrder` holds the filter, sort, tree, top level and group keys that are written four times today. On the Mac, `ThreadDetailView` owns a `ThreadOrderMemo` that the transcript and the card both ask, so they share one `ThreadOrder`.

**Tech Stack:** Swift 6, SwiftUI, Foundation, Swift Testing. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`: section C items 8 and 9, Order step 9, and "Where the sections disagree, this holds".

**Branch and dependencies:** one branch, one pull request (C says a pull request a heading; the Order table overrides it), with item 8 committed before item 9. It starts from `main` after:

- step 1 (B1): `RenderWork`, `RenderWorkTests`, `TranscriptWorkload`, `WorkloadModel`, `TranscriptWorkTests`, `TranscriptBudget`, `TranscriptGrowthTimingTests`;
- step 4 (A1): `DenseTranscript.reveal` returns `Destination`, and tests read `.row`;
- step 8 (B2): the `project` and `card` signposts stay around the same two calls.

It needs nothing from steps 5 to 7. `UI/` is `Sources/WorkspaceUI/`, `UT/` is `Tests/WorkspaceUITests/`.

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
- Run tests with `./Scripts/test-swift.sh --filter '...'`, one run at a time. Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. End commit messages with the session's `Co-Authored-By` line.
- `Scripts/ci_scope.py` and `Scripts/test-swift.sh` need no edit: `Tests/WorkspaceUITests/` already selects `apple`, and the one new suite falls in the ordinary batch. Nor does `.github/workflows/ci.yml`: since D-425 a restored build recompiles the callers of a changed signature, so the SwiftPM cache key stays.

## Review Focus

1. A step whose only evidence is its directory has no button, and a present null `input` still hides `arguments`. (Task 1)
2. A background task's "Show in Transcript", for a command after a send that never left: the turn that opens is the one that draws it. (Task 2)
3. An item rewritten in place, so the count is the same: both views show the new one. (Task 3)
4. A later turn arrives before any of its items, so a never-sent message must go while the items have not changed. (Task 3)
5. A transcript with no memo (the iPhone, the sidebar's previews) draws the same rows as one with it. (Task 3)

## What the code says where the spec is brief

Anchors were read at `3dd6359d` and hold. Steps 1, 4 and 8 move them, so find each place by its symbol.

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

---

### Task 1: Closed rows build no text

**Files:**
- Modify: `UI/ToolEvidence.swift:37-63`; `UI/DenseTranscript.swift` (`isOwnMessage` 487-491, `shows` 711-714, `Rows.entries` 783-788, `stepRow` 852 and 855)
- Test: `UT/ToolEvidenceTests.swift`, `UT/TranscriptCorpusTests.swift` (`check(_:)`, 85), `UT/DenseTranscriptTests.swift`, `UT/RenderWorkTests.swift`

**Interfaces:**
- Consumes (step 1): `RenderWork.note(_:_:in:)`, `RenderWork.counts(of:)`, the kind `evidence`, `TranscriptGrowthTimingTests.textGrows(_:)` and its JSON files (read, not changed).
- Produces: `static func ToolEvidence.hasDetail(of item: DisplayItem) -> Bool`, which counts nothing; `static func ToolEvidence.output(of item: DisplayItem) -> Output`, which counts one `evidence`.

- [ ] **Step 1: Write the table** in `ToolEvidenceTests`. `shows` is the old private rule, copied:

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

- [ ] **Step 2: Write the counting tests.** In `DenseTranscriptTests`:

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

In `RenderWorkTests`, drop `.evidence` from every expected dictionary of `aProjectionCountsItsTurnsAndTheEvidenceItReads` and `aCardCountsItselfAndItsOpenedSteps`, and rename the first `aProjectionCountsItsTurnsAndReadsNoEvidence`. Add there:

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

- [ ] **Step 3: See them fail.** Run `./Scripts/test-swift.sh --filter 'ToolEvidenceTests|TranscriptCorpusTests|DenseTranscriptTests|RenderWorkTests'`. Expected: FAIL to compile, no member `hasDetail`. Add a stand-in `hasDetail(of:)` that applies `shows`' rule to `detail(of:)`, which nothing in `Sources` calls yet, and run again. Expected: `onlyAnOpenedAgentBuildsEvidence` (3, not 0), `theCardsLastCommandReadsNoEvidence` (1) and the two `RenderWorkTests` whose dictionaries changed (3 and 2) FAIL; the tables and `aMessageOfOnlySpaceIsNoAnswer` PASS. Then run `B4APP_TIMING=1 B4APP_TIMING_DIR="$TMPDIR/timing-before" ./Scripts/test-swift.sh --filter 'TranscriptGrowthTimingTests'`. Expected: PASS at the limit of 64, which this step leaves alone. The counts above are what fail first; the ratios are only recorded. Keep the JSON for Task 4.
- [ ] **Step 4: Implement `hasDetail(of:)` and `output(of:)`.** True when any holds: `cwd` is not a string; `input ?? arguments` is present and not null; `aggregatedOutput ?? output` is present, null included; `exitCode` is a number; `changes` is a non-empty array. Private helpers pick the input and output values for `detail`, `output` and `hasDetail` alike. `detail(of:)` still counts one `evidence`, not two.
- [ ] **Step 5: Use them.** `stepRow` asks `hasDetail` for an agent, a step and any other row. An opened agent asks `output(of:)`, and `hasDetail` only where it has no children and no output. Delete `shows`. Give `isOwnMessage` the scalar rule, with `import Foundation` at the top of `DenseTranscript.swift`. `WorkCard.doing` does not change.
- [ ] **Step 6: Run** Step 3's first command with `|StepRowTests|TurnLineTests|WorkCardTests|TranscriptWorkTests` added. Expected: PASS.
- [ ] **Step 7: Run the growth suite** again, into `timing-after`. Expected: PASS at 64, and no text ratio above the one in `timing-before` by more than the spread between two runs of the same tree. Less work may bring `shortMs` under 1: raise that rule's `repeats`, not the limit. If a text ratio rose, find the text still read and report it. Do not lower `textLimit`.
- [ ] **Step 8: Commit** `perf(transcript): build no evidence text for a closed row`

### Task 2: One order, and the card's missing command

**Files:**
- Create: `UI/ThreadOrder.swift`, `UT/ThreadOrderTests.swift`
- Modify: `UI/DenseTranscript.swift` (`drawn` 193, `entries` 214-242, `groupKeys` 342, `reveal` 950-982); `UI/ThreadCard/WorkCard.swift` (`of` 218-240, `holders` 272-277); `UI/RenderWork.swift`
- Test: `UT/WorkCardTests.swift` (after line 181), `UT/DenseTranscriptTests.swift`, `UT/RenderWorkTests.swift`

**Interfaces:**
- Consumes: `DenseTranscript.Tree`, `isNeverSent(_:)`; step 4's `DenseTranscript.Destination` and the tests' `.row`; step 1's `RenderWork`.
- Produces:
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

- [ ] **Step 1: Write the failing tests.** In `WorkCardTests`, after `aSendThatNeverLeftTakesNothingFromTheTurnBefore`:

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

In `DenseTranscriptTests`, beside the reveal tests:

```swift
@Test func revealReadsTheOrderThatIsDrawn() throws {
  let turns = [
    turn("t1"), turn("t2", .terminal, .failed, submission: .prepared), turn("t3", .running, nil),
  ]
  let items = numbered([user("u1"), user("u2", turn: "t2"), command("c1", turn: nil), user("u3", turn: "t3")])
  let reveal = try #require(DenseTranscript.reveal(itemId: "c1", items: items, turns: turns).row)
  #expect(reveal.groups == ["t1"])
  #expect(ids(DenseTranscript.entries(items: items, turns: turns, open: reveal.groups)).contains("c1"))
  // Nothing draws the message that never left.
  #expect(DenseTranscript.reveal(itemId: "u2", items: items, turns: turns) == .missing)
}
```

In `ThreadOrderTests` (`@Suite struct`, `typealias F = CardFixture`):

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

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter 'WorkCardTests|DenseTranscriptTests'` with `ThreadOrderTests.swift` not yet added. Expected: `theCardReadsTheTranscriptsOrder` FAILS (the card has no "1 step" row, and `holders` is nil) and `revealReadsTheOrderThatIsDrawn` FAILS (`["t2"]`, and a row for `u2`). If either passes, stop and report: the fault was traced, not reproduced.
- [ ] **Step 3: Implement `ThreadOrder`** and move all four callers to it. `drawn` and `groupKeys` become its private helpers. `entries` filters its turns by `order.superseded`. `WorkCard.of` builds the order after its early return, so a thread with no card makes none. `reveal` gives `.missing` for an item that is not in `order.ordered`. Update `reveal`'s doc comment.
- [ ] **Step 4: Add `orders`** to the expected dictionaries in `RenderWorkTests`: `aProjectionCountsItsTurnsAndReadsNoEvidence` 1 then 2, `aCardCountsItselfAndItsOpenedSteps` 1.
- [ ] **Step 5: Run** `./Scripts/test-swift.sh --filter 'ThreadOrderTests|WorkCardTests|DenseTranscriptTests|StepRowTests|TurnLineTests|CardProblemTests|TranscriptCorpusTests|RenderWorkTests'`. Expected: PASS. Then `grep -rnE '\bTree\(' Sources/WorkspaceUI --include='*.swift'` shows one call, in `ThreadOrder.swift`.
- [ ] **Step 6: Commit** `fix(transcript): the card reads the transcript's order`

### Task 3: The Mac builds it once a change

**Files:**
- Modify: `UI/ThreadOrder.swift`; `UI/DenseTranscript.swift` (`entries`, `reveal`); `UI/ThreadCard/WorkCard.swift` (`of`, `holders`); `UI/ThreadCard/ThreadCardView.swift` (step 8's `card(asking:)`, `onChange(of: model.transcriptReveal)`, `CardFolds.reveal`); `UI/ThreadCard/CardRoom.swift:49-52`; `UI/TranscriptView.swift` (`TranscriptView.reveal`, `TranscriptContent.window(_:)`); `UI/ThreadsView.swift:81-122`
- Test: `UT/ThreadOrderTests.swift`, `UT/ThreadCardViewTests.swift`, `UT/TranscriptCorpusTests.swift`, `UT/TranscriptWorkTests.swift`

**Interfaces:**
- Consumes: Task 2's `ThreadOrder`; step 1's `WorkloadModel` (`isAtRest`, `transport`, `workload.events`), `TranscriptBudget`.
- Produces:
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

- [ ] **Step 1: Write the hosted test** in `ThreadCardViewTests`:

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

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter 'ThreadCardViewTests/oneNewItemIsPutInOrderOnce'`. Expected: FAIL with 2 or more: the transcript and the card each build one.
- [ ] **Step 3: Write the memo's tests** in `ThreadOrderTests`:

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
    // One rewritten in place: as many items, another content.
    items[1].payload = ["command": "changed"]
    #expect(memo.order(items: items, turns: [F.turn()]).ordered[1].payload["command"] == "changed")
    #expect(built() == 3)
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

In `TranscriptCorpusTests.check(_:)`, for no group open and for every group open: `entries` given one `ThreadOrderMemo` for the whole scenario equals `entries` given none. Run `./Scripts/test-swift.sh --filter 'ThreadOrderTests|TranscriptCorpusTests'`. Expected: FAIL to compile, no `ThreadOrderMemo`.

- [ ] **Step 4: Implement the memo.** One entry: the retained items array, the superseded ids, the order. It hits when the address from `withUnsafeBufferPointer`, the count and `ThreadOrder.superseded(in:)` are equal. It is not `@Observable`; a comment says why the array is retained and why contents are never compared.
- [ ] **Step 5: Wire it.** `ThreadDetailView` owns it in `@State`, Mac only, beside `cardRoom`, and sets `\.threadOrders` outside the `safeAreaInset`, so the transcript and the dock both get it. `cardRoom` stays on the dock. `TranscriptContent`, `TranscriptView` and `ThreadCardView` read it with `@Environment(\.threadOrders)`. They pass it on in `window(_:)`, in `TranscriptView.reveal` (to both `DenseTranscript` calls), in `card(asking:)` and in the call of `CardFolds.reveal`. `DenseTranscript.reveal` and `WorkCard.holders` give it to the `entries` and `of` calls they make. The `project` and `card` signposts stay where they are.
- [ ] **Step 6: Tighten the budgets.** In `TranscriptWorkTests`, `aTokenReachesOneBlock` expects `spent[.orders]` 0; the tool and live output tests expect it above 0 and at most `toolOrders` and `flushOrders`.
- [ ] **Step 7: Run** `./Scripts/test-swift.sh --filter 'ThreadOrderTests|TranscriptCorpusTests|TranscriptWorkTests|DenseTranscriptViewTests|TranscriptScrollTests|TranscriptSignpostsTests'`, then `./Scripts/test-swift.sh --filter 'ThreadCardViewTests'` by itself. Expected: PASS, `anEditInTheMiddleStillShows` among them.
- [ ] **Step 8: Commit** `perf(transcript): the transcript and the card share one order`

### Task 4: The record

**Files:**
- Create: `docs/decisions/D-NNN-one-order-for-the-transcript-and-the-card.md`, `docs/verification/YYYY-MM-DD-evidence-text-and-shared-order.md` (the day it is run)
- Modify: `AGENTS.md` (Layout), `docs/milestones.md`

**Interfaces:**
- Consumes: Task 1's ratios, the counts above.
- Produces: the decision number that section E's triggers and later plans cite.

- [ ] **Step 1: Check both platforms.** `./Scripts/test-swift.sh`; `swift build -c release --target WorkspaceUI`; `./Scripts/generate-project.sh`, then `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'`. Expected: all pass, with no new warning.
- [ ] **Step 2: Write the decision.** Take the number with `Scripts/docs-index.sh --next` when the pull request opens; `D-NNN` stands for it until then. It **extends D-393** (the card also leaves out a send that never left once a later turn exists), leaves **D-255 unchanged**, and amends nothing. It says: one `ThreadOrder`; the memo's key and why it retains the array; entries and cards stay uncached until a measurement asks; whether a row opens is `ToolEvidence.hasDetail`; the sidebar's error check builds its own order; a jump to an item nothing draws is `.missing`.
- [ ] **Step 3: Write the gate record:** commit and Mac, the `.evidence` counts before (3 and 1) and after (0), the six growth ratios before and after at the unchanged limit of 64, said to inform and not to gate, orders for a tool event before (from Task 3, Step 2) and after (1), and what was not checked (Release, a real iPhone). Claim no speed.
- [ ] **Step 4: Update `AGENTS.md`.** In the bullet on the Mac thread's card, after the sentence on `DenseTranscript.entries` and `reveal`: "`ThreadOrder` (`Sources/WorkspaceUI/ThreadOrder.swift`; D-NNN) is the one rule for a thread's order, sub-agent tree and groups, read by both and by `WorkCard`; on the Mac `ThreadDetailView` owns the `ThreadOrderMemo` they share, which goes by the items' storage and never compares them. Whether a step row opens is `ToolEvidence.hasDetail`, which builds no text; `ToolEvidence.detail` is only for a row that is open." Add one fixture-tested row to `docs/milestones.md`.
- [ ] **Step 5: Run** `Scripts/docs-index.sh --check`, the format lint and `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'`. Expected: PASS.
- [ ] **Step 6: Commit** `docs: one order for the transcript and the card`, then open the pull request.
