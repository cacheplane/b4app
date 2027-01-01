# Chat transcript 1: evidence counter and growth tests: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Count the transcript's drawing work in tests, and check that projecting a thread grows linearly, so later changes are gated by counts and ratios.

**Architecture:** One DEBUG-only counter, `RenderWork`, is keyed by thread id and noted where work happens. One seeded generator, `TranscriptWorkload`, feeds pure growth tests (thread CPU time at n and 16n), hosted count budgets over the real `ThreadDetailView`, and the by-hand tick test. CI keeps the timing suites' JSON.

**Tech Stack:** Swift 6.2, SwiftUI, Swift Testing, Python `unittest`, GitHub Actions. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`: Order step 1, section B items 1 to 4 and 8 ("B1"), and "CI timing JSON" in section C.

**Depends on:** nothing. One branch, one pull request. Steps 4, 6 and 9 to 12 of the Order use what it produces.

## Global Constraints

- "Counts gate, growth ratios gate, milliseconds inform." No wall-clock gate in CI.
- `RenderWork` is DEBUG only. There is no reset: a test reads before and after and subtracts. Every counting test uses its own thread id. Never count on `t1` (`CardFixture`, `ThreadCardViewTests.model`).
- `MarkdownBlockView` keeps its synthesised `Equatable`: no `@Environment` property in it.
- `TranscriptWorkload.swift` imports `Foundation` and `WorkspaceProtocol` only. Its generator is SplitMix64, never `SystemRandomNumberGenerator`.
- `TranscriptWorkTests` never calls `SystemMotion.on()`; it must pass with Reduce Motion on or off.
- Fixtures and fake transports only. No behaviour changes: nothing the owner sees may differ.
- No speed is claimed anywhere, in code comments, the decision or the record.
- Before each Swift commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Run Swift tests with `./Scripts/test-swift.sh --filter '...'`, one run at a time.
- `UI/` below is `Sources/WorkspaceUI/`; `UT/` is `Tests/WorkspaceUITests/`.

## Where the plan departs from the spec's text

The line anchors were read again at `3dd6359d` and hold. These points did not, or were left open:

1. `ThreadDetail` is a `WorkspaceUI` type, so a file limited to `WorkspaceProtocol` cannot hold one. `TranscriptWorkload.detail` is a `ThreadRead.Result` (same turns, items and requests; what `ScriptedTransport.setRead` takes), and a test-only `ThreadDetail.init(_ read:)` converts it.
2. B's table gives `rowsDrawn` no place. It is noted in `TranscriptContent.rows(_:)`, straight after the window is cut, with `window.entries.count`. It adds up like every kind, so rows per draw is `rowsDrawn / projections`.
3. "A second `detail` write per token" must change the value: an observable property set to an equal `Equatable` value may notify nobody. Task 8 gives the mutation.
4. The first key press in an empty field also turns `hasText` on. The key budget counts the second key.
5. Every card, asking or not, redraws itself once 1.35 s after it is first drawn: `ThreadCardView.hold` runs for `AnswerHold.interval + CardMotion.move` and its end sets `holdEnded`. A zero of `cards` read across that moment would fail with nothing wrong, so each hosted test waits the hold out before it counts (`settled`, Task 5).
6. `MarkdownText` gains a parameter, which used to mean a new version of CI's SwiftPM cache key. Not since D-425 (on `main` after `3dd6359d`): every target depends on all it reaches, so a restored build recompiles its callers. The key stays, here and in the later steps. D-425 also moved the lines of `ci.yml`, so find each place there by its anchor name.

## Review Focus

1. A list, quote or nested reply: the thread id must reach every nested block, or their bodies go uncounted. Pinned in Task 3.
2. A reply growing under many settled replies: no settled block may be drawn again because of the new `thread` property. Pinned in Task 5, the token budget.
3. An item in the middle of the thread edited after the counts read zero: it must still show. Pinned in Task 5.
4. A thread with turns and no items, or a view with no thread id: nothing is counted and nothing crashes. Pinned in Task 2.
5. CI where the tests fail or never reach the timing suites: the upload must neither fail the job nor hide the failure. Pinned in Task 7.

## Files

| File | Holds |
|---|---|
| `UI/RenderWork.swift` (new) | The counter |
| `UT/TranscriptWorkload.swift` (new) | SplitMix64 and the generator |
| `UT/TranscriptWorkloadTests.swift` (new) | Tests of the generator; `ThreadDetail.init(_ read:)` |
| `UT/RenderWorkTests.swift` (new) | Tests of each counted kind |
| `UT/TranscriptGrowthTimingTests.swift` (new) | Ratios at n and 16n |
| `UT/WorkloadModel.swift` (new) | A Mac model over a workload, for hosted tests |
| `UT/TranscriptWorkTests.swift` (new) | Count budgets per event |

---

### Task 1: The seeded workload

**Files:**
- Create: `UT/TranscriptWorkload.swift`, `UT/TranscriptWorkloadTests.swift`
- Modify: `UT/MarkdownViewTests.swift:23-56` (`everyKind`'s text moves; the name stays as `static let everyKind = TranscriptWorkload.everyKind`, which `SnapshotTests.swift:1337` reads)

**Interfaces:**
- Consumes: nothing.
- Produces:
  ```swift
  struct SplitMix64: RandomNumberGenerator { init(seed: UInt64); mutating func next() -> UInt64 }  // step 6 draws with it too
  struct TranscriptWorkload {
    enum Mix: String, CaseIterable { case prose, markdown, tools, plan, agents, noisyCommand, fileApproval }
    let detail: ThreadRead.Result
    let opened: Set<String>
    let events: [AdapterEvent]
    init(
      seed: UInt64, turns: Int, toolsPerTurn: Int, textLength: Int, mix: Mix,
      thread: String = "workload-\(UUID().uuidString)")
    static let everyKind: String
  }
  extension ThreadDetail { init(_ read: ThreadRead.Result) }  // in TranscriptWorkloadTests.swift
  ```

The generator's contract, which later tasks rely on:

- **Thread:** `connectionId` `claude-1`, `model` `opus`, `permission` `acceptEdits`. Every date (of the thread, turns, items, requests and each event's `at`) is computed from `2026-12-27T10:00:00.000Z`, never `Timestamp.now()`; `createdAt` rises from one turn to the next, since the model sorts turns by it.
- **Turns:** `t1` to `t<turns>`. All but the last are `.terminal`, `.completed`, `.acknowledged`; the last is `.running`, or `.waitingForUser` for `fileApproval`. Each has a `nativeTurnId`.
- **Items of turn n:** user message `u<n>`, tools `s<n>.1` to `s<n>.<toolsPerTurn>`, reply `a<n>`. Native ids are `n-<id>`; `sequence` counts from 1. The last turn's reply is stored with empty text (it streams).
- **Tools:** in `tools` and `fileApproval`, `toolUse` items named `Bash`, `Read` or `Edit` (counted steps, never `Task` or `TodoWrite`) with an object `input` and a string `output`; in every other mix, `commandExecution` items with a short `command` and a string `aggregatedOutput`. The one in progress has no output yet. At least 3 a turn (`precondition`). The second has status `failed`, the last `inProgress`, the others `completed`. In an ended turn the last one draws as unfinished.
- **Sizes:** `prose`, `tools`, `noisyCommand` and `fileApproval` have exactly `turns * (toolsPerTurn + 2)` items. `plan` adds one item a turn, `agents` three, each straight after the user message. With 3 tools, 4, 30, 80 and 200 turns give 20, 150, 400 and 1,000 items.
- **Text:** each reply, tool output and string inside a tool's `input` has exactly `textLength` characters, drawn from the seed as plain words with no markdown and no newline (`noisyCommand`'s one large output aside). `markdown` replies are `everyKind` repeated, whole, until at least `textLength`.
- **`plan`:** a `TaskList` item `p<n>` (`TaskList.payload`, native id `TaskList.nativeItemId(turn:)`) of two steps, the first completed and the second in progress, and `planStep` (`PlanStep.json`) on the turn's tools: the first step for the first two, the second for the rest. **`agents`:** a completed `subAgent` item `g<n>.1` (`agent: true`) holding another, `g<n>.2`, holding one completed command, `g<n>.3`, by `parentNativeItemId`. **`noisyCommand`:** the first tool of each turn has an `aggregatedOutput` of `20 * textLength` characters, newlines included, in lines of 80. **`fileApproval`:** one pending `toolPermission` request on the last turn, naming its running tool in `toolUseId`, `answerable: true`, `toolName: "Edit"`, with an `input` of `file_path`, `old_string` and `new_string`.
- **`opened`:** the id of the last ended turn, and in `agents` its two agents; empty when `turns` is 1.
- **`events`,** in order, all for the last turn: 24 `messageDelta` (`nativeIds["itemId"]` `n-a<turns>`, `payload["delta"]`), one `toolStarted` for a new `commandExecution` `s<turns>.new` (`inProgress`, the next free `sequence`), three more `toolStarted` for it with a longer `aggregatedOutput` each (live output as the coordinator sends it), `toolCompleted`, `messageCompleted` with the 24 deltas joined, `turnFinished`. Rows are under `displayItem` or `turn`.

- [ ] **Step 1: Write the failing tests** in `TranscriptWorkloadTests` (`@Suite`)

```swift
private func made(_ mix: TranscriptWorkload.Mix, seed: UInt64 = 7, thread: String = "same") -> TranscriptWorkload {
  TranscriptWorkload(seed: seed, turns: 4, toolsPerTurn: 3, textLength: 200, mix: mix, thread: thread)
}

@Test func theGeneratorIsSplitMix64() {
  var generator = SplitMix64(seed: 0)
  #expect(generator.next() == 0xE220_A839_7B1D_CDAF)
  #expect(generator.next() == 0x6E78_9E6A_A1B9_65F4)
  #expect(generator.next() == 0x06C4_5D18_8009_454F)
}

@Test(arguments: TranscriptWorkload.Mix.allCases)
func oneSeedGivesEqualContentTwice(_ mix: TranscriptWorkload.Mix) {
  let (first, second) = (made(mix), made(mix))
  #expect(first.detail == second.detail && first.opened == second.opened && first.events == second.events)
  #expect(made(mix, seed: 8).detail != first.detail)
}

@Test func eachWorkloadHasAThreadOfItsOwn() {
  func id() -> String {
    TranscriptWorkload(seed: 1, turns: 4, toolsPerTurn: 3, textLength: 20, mix: .prose).detail.thread.id
  }
  #expect(id() != id())
}

@Test func theSizesAreExact() {
  for (turns, items) in [(4, 20), (30, 150), (80, 400), (200, 1_000)] {
    let made = TranscriptWorkload(seed: 1, turns: turns, toolsPerTurn: 3, textLength: 20, mix: .tools)
    #expect(made.detail.items.count == items)
  }
  let texts = made(.tools).detail.items.filter { $0.role == .assistant }.dropLast()
  #expect(texts.allSatisfy { $0.payload["text"]?.stringValue?.count == 200 })
}
```

Then `everyMixDrawsWhatItPromises`, over `Mix.allCases`. It takes the `StepRow`s of `DenseTranscript.entries(items:turns:open: opened)` and expects a `.failed` and an `.unfinished` mark in every mix. By mix it also expects:

| Mix | Expected |
|---|---|
| `prose` | a reply with `textLength` characters |
| `markdown` | an ended reply that contains `TranscriptWorkload.everyKind` |
| `tools` | a step row whose `item.payload["input"]?.objectValue` is not nil |
| `plan` | an entry `.planStep` with `form: .card`, and an item whose `planStep` is not nil |
| `agents` | rows of kind `.agent` at depths 1 and 2, and a step at depth 3 |
| `noisyCommand` | an `aggregatedOutput` of `20 * 200` characters |
| `fileApproval` | one pending request whose `CardRequest.of(_:item:asking:)` has `ask` `.files` with one file |

And `theFileNeedsNothingOfTheApp`: the lines of `TranscriptWorkload.swift` that begin with `import` are exactly `import Foundation` and `import WorkspaceProtocol` (read the source by `#filePath`, as `GlyphTests` reads sources).

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter 'TranscriptWorkloadTests'`. Expected: FAIL to compile, `cannot find 'TranscriptWorkload' in scope`.
- [ ] **Step 3: Implement** the file to the contract above. Pick with `next() % count`, not `Int.random(in:using:)`, whose mapping belongs to the standard library.
- [ ] **Step 4: Run** `./Scripts/test-swift.sh --filter 'TranscriptWorkloadTests|MarkdownViewTests'`. Expected: PASS.
- [ ] **Step 5: Commit** `test(transcript): a seeded thread for counting and timing`

### Task 2: `RenderWork`, noted in the rules

**Files:**
- Create: `UI/RenderWork.swift`, `UT/RenderWorkTests.swift`
- Modify: `UI/DenseTranscript.swift:3-5, 197-208, 214-226, 289-302`; `UI/ThreadCard/WorkCard.swift:207`; `UI/ToolEvidence.swift:37`; `UI/ThreadCard/CardRequest.swift:323-324, 331`; `UI/Streaming/MessageStreamStore.swift:148-149`; `UI/TranscriptView.swift:460`
- Test: `UT/MarkdownViewTests.swift:159-223`, `UT/DenseTranscriptViewTests.swift:471, 479`

**Interfaces:**
- Consumes: `TranscriptWorkload`, `ThreadDetail.init(_ read:)`.
- Produces:
  ```swift
  enum RenderWork {
    enum Kind { case projections, turnsLaidOut, cards, evidence, blockBodies, parses, diffSplits, rowsDrawn }
    static func note(_ kind: Kind, _ amount: Int = 1, in thread: String?)  // body is #if DEBUG
    #if DEBUG
      static func counts(of thread: String) -> [Kind: Int]
    #endif
  }
  ```

| Kind | Noted at | Amount |
|---|---|---|
| `projections` | the start of `DenseTranscript.entries`, thread from the first item | 1 |
| `turnsLaidOut` | the end of `entries` | `groupOrder.count` plus the turns with no items there |
| `cards` | the start of `WorkCard.of`, so a call that returns nil counts | 1 |
| `evidence` | `ToolEvidence.detail(of:)` | 1 |
| `diffSplits` | `CardRequest.card(of:)`: after line 324, and in Claude's branch at 331; thread from the request | one per file |
| `parses` | `MessageStreamStore.document(for:)`, beside `settledParses` | 1 |
| `rowsDrawn` | `TranscriptContent.rows(_:)`, after `window(unfolded)`; thread from `detail.thread.id` | `window.entries.count` |

`entries` takes the thread from its `items` parameter before superseded sends are filtered out of it, as `countProjection` does now. The other rows take it from the item, the request or `detail.thread.id`.

- [ ] **Step 1: Write the failing tests** in `RenderWorkTests` (`@Suite @MainActor`, inside `#if DEBUG`)

```swift
private func made(_ mix: TranscriptWorkload.Mix) -> TranscriptWorkload {
  TranscriptWorkload(seed: 3, turns: 4, toolsPerTurn: 3, textLength: 40, mix: mix)
}

@Test func aProjectionCountsItsTurnsAndTheEvidenceItReads() {
  let work = made(.tools)
  let (detail, thread) = (work.detail, work.detail.thread.id)
  #expect(RenderWork.counts(of: thread) == [:])
  _ = DenseTranscript.entries(items: detail.items, turns: detail.turns, open: work.opened)
  // The three steps of the opened turn.
  #expect(RenderWork.counts(of: thread) == [.projections: 1, .turnsLaidOut: 4, .evidence: 3])
  // Three turns whose items are not here are laid out too.
  _ = DenseTranscript.entries(
    items: detail.items.filter { $0.turnId == "t1" }, turns: detail.turns, open: [])
  #expect(RenderWork.counts(of: thread) == [.projections: 2, .turnsLaidOut: 8, .evidence: 3])
}

@Test func aCardCountsItselfAndItsOpenedSteps() {
  let work = made(.tools)
  let card = WorkCard.of(ThreadDetail(work.detail), open: [WorkCard.soleId])
  #expect(card != nil)
  #expect(RenderWork.counts(of: work.detail.thread.id) == [.cards: 1, .evidence: 2])
}

@Test func aChangeToApproveCountsASplitForEachFile() throws {
  let work = made(.fileApproval)
  let thread = work.detail.thread.id
  let request = try #require(work.detail.requests.first)
  _ = CardRequest.of(request, item: nil, asking: WorkCard.Asking())
  #expect(RenderWork.counts(of: thread)[.diffSplits] == 1)

  var codex = request
  codex.kind = .fileChangeApproval
  codex.payload = ["answerable": true, "request": ["itemId": "n-s4.1"]]
  var item = try #require(work.detail.items.first { $0.id == "s4.1" })
  item.payload = ["changes": [["path": "a", "diff": "+a"], ["path": "b", "diff": "+b"]]]
  _ = CardRequest.of(codex, item: item, asking: WorkCard.Asking())
  #expect(RenderWork.counts(of: thread)[.diffSplits] == 3)
}

@Test func aSettledTextCountsOneParse() {
  let work = made(.markdown)
  let store = MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })
  let item = work.detail.items.first { $0.id == "a1" }!
  _ = store.document(for: item)
  _ = store.document(for: item)
  #expect(RenderWork.counts(of: work.detail.thread.id) == [.parses: 1])
}

@Test func workWithNoThreadIsNotCounted() {
  RenderWork.note(.cards, in: nil)
  RenderWork.note(.cards, in: "")
  #expect(RenderWork.counts(of: "") == [:])
  // Turns and no items: no first item names a thread, as before.
  let work = made(.tools)
  _ = DenseTranscript.entries(items: [], turns: work.detail.turns, open: [])
  #expect(RenderWork.counts(of: work.detail.thread.id) == [:])
}
```

Inside `#if os(macOS)`, `aTranscriptCountsTheRowsItDraws`: lay out `TranscriptContent(detail:streams:folds:)` for the `.tools` workload in an `NSHostingView` 720 pt wide, with an immediate store and nothing open. Expect `projections > 0` and `rowsDrawn == 12 * projections` (4 turns of message, line and reply).

- [ ] **Step 2: Rewrite the two present callers.** `aTokenDoesNotRerunTheGrouping` keeps its name (`Scripts/tests/test_swift_batches.py:86`). Read `RenderWork.counts(of: thread)` before and after; expect `.projections` above 0 before and unchanged after, and `.parses` unchanged. `theClockCountsAndTheProjectionDoesNot` compares `.projections` of `clock-th` the same way.
- [ ] **Step 3: Run** `./Scripts/test-swift.sh --filter 'RenderWorkTests|MarkdownViewTests|DenseTranscriptViewTests'`. Expected: FAIL to compile, `cannot find 'RenderWork' in scope`. (The zero in the token test already holds today; it fails only for the missing type.)
- [ ] **Step 4: Implement** `RenderWork` and the notes. `WorkspaceUI` is main-actor by default (`Package.swift`, `mainActorDefault`), so it is a plain static dictionary with no lock. A nil or empty thread, or an amount of 0, does nothing, so a kind with no work has no entry. Delete `projectionCalls`, `projections(of:)`, `countProjection` and the `Synchronization` import. Keep `settledParses` and `madeChunks`.
- [ ] **Step 5: Run** Step 3's command, then `./Scripts/test-swift.sh --filter 'DenseTranscriptTests|WorkCardTests|CardRequestTests|ToolEvidenceTests'` and `swift build -c release --target WorkspaceUI`. Expected: PASS, and no Release warning about `RenderWork`.
- [ ] **Step 6: Commit** `test(transcript): count projections, cards, evidence, parses and rows by thread`

### Task 3: Count block bodies and the plan's parse

**Files:**
- Modify: `UI/Markdown/MarkdownText.swift:9-124`; `UI/TranscriptView.swift:860`; `UI/StepRowView.swift:30`; `UI/ThreadCard/CardRequestView.swift:66, 149-168`
- Test: `UT/RenderWorkTests.swift`

**Interfaces:**
- Consumes: `RenderWork.note`, `TranscriptWorkload.everyKind`.
- Produces: `MarkdownText.init(document:streaming:thread:)` and `init(text:streaming:thread:)`, with `thread: String = ""` last; `MarkdownBlockView` with `var thread: String = ""`, synthesised `Equatable` kept; `CardPlan(text:thread:)`.

- [ ] **Step 1: Write the failing test** in `RenderWorkTests`, Mac only

```swift
@Test func everyNestedBlockCountsItsBody() {
  func bodies(_ text: String, thread: String) -> Int {
    let host = NSHostingView(
      rootView: MarkdownText(document: MarkdownParser.parse(text), thread: thread).frame(width: 420))
    host.layoutSubtreeIfNeeded()
    return RenderWork.counts(of: thread)[.blockBodies] ?? 0
  }
  let id = UUID().uuidString
  let plain = bodies("One.", thread: "plain-\(id)")
  #expect(plain > 0)
  // A quote and its paragraph; a list, its paragraph, the list in it and that one's paragraph.
  #expect(bodies("> One.", thread: "quote-\(id)") >= 2 * plain)
  #expect(bodies("- One\n  - Two", thread: "list-\(id)") >= 4 * plain)
  _ = bodies("One.", thread: "")
  #expect(RenderWork.counts(of: "") == [:])
}
```

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter 'RenderWorkTests'`. Expected: FAIL to compile, extra argument `thread`.
- [ ] **Step 3: Implement.** Pass `thread` from `MarkdownText` through `MarkdownBlocksView`, `MarkdownBlockView` (quotes) and `MarkdownListView` as a plain value. `MarkdownBlockView.body` begins with `let _ = RenderWork.note(.blockBodies, in: thread)`. The callers give `item.threadId`, `row.item.threadId` and, for `CardPlan`, `source?.threadId ?? ""`. `CardPlan`'s memo notes `.parses` when it parses.
- [ ] **Step 4: Run** `./Scripts/test-swift.sh --filter 'RenderWorkTests|MarkdownViewTests|CodeFenceViewTests|StepRowTests'`. Expected: PASS. `CodeFenceViewTests`' `madeChunks` numbers must not change.
- [ ] **Step 5: Commit** `test(transcript): count the block bodies a reply draws`

### Task 4: Growth at n and 16n

**Files:**
- Create: `UT/TranscriptGrowthTimingTests.swift`
- Modify: `Scripts/test-swift.sh:50`, `Scripts/tests/test_swift_batches.py:43`

**Interfaces:**
- Consumes: `TranscriptWorkload`, `ThreadDetail.init(_ read:)`.
- Produces: `TranscriptGrowthTimingTests` with `itemsGrow(_:)` and `textGrows(_:)`; JSON files `transcript-growth-items-<rule>.json` and `transcript-growth-text-<rule>.json` in `B4APP_TIMING_DIR`, with keys `n`, `shortMs`, `longMs`, `ratio`. Order step 9 (C 8) lowers `textLimit` from 64 to 4.

- [ ] **Step 1: Extend the driver's test.** Replace line 43's assertion:

```python
self.assertTrue(ci[6].endswith(
    ' 1 test --skip-build --filter ParserTimingTests|CodeColouringTimingTests|TranscriptGrowthTimingTests'), ci[6])
```

- [ ] **Step 2: Run** `python3 -m unittest discover -s Scripts/tests -p 'test_swift_batches.py' -v`. Expected: FAIL in `test_full_local_run_and_ci_use_identical_suite_filters`.
- [ ] **Step 3: Add** `|TranscriptGrowthTimingTests` to the filter at `Scripts/test-swift.sh:50`, and run Step 2 again. Expected: PASS.
- [ ] **Step 4: Write the growth tests,** `.serialized` and enabled only with `B4APP_TIMING`, as `ParserTimingTests` is

```swift
enum Rule: String, CaseIterable { case line, card, workCard }
static let itemLimit = 64.0
/// Text that is not drawn is still read. "Build no text for closed rows" lowers this to 4.
static let textLimit = 64.0

@Test(arguments: Rule.allCases) func itemsGrow(_ rule: Rule) throws {
  try expectLinear("items-\(rule)", n: 30, limit: Self.itemLimit) { turns in
    Input(TranscriptWorkload(seed: 11, turns: turns, toolsPerTurn: 3, textLength: 200, mix: .tools), rule)
  }
}

@Test(arguments: Rule.allCases) func textGrows(_ rule: Rule) throws {
  try expectLinear("text-\(rule)", n: 2_000, limit: Self.textLimit) { length in
    Input(TranscriptWorkload(seed: 11, turns: 10, toolsPerTurn: 3, textLength: length, mix: .tools), rule)
  }
}
```

`Input` holds the `ThreadDetail`, the rule and the turn count, all built outside the clock. `line` and `card` call `DenseTranscript.entries` with `open: opened`; `workCard` calls `WorkCard.of(_:open: [WorkCard.soleId])`. In both cases every step row itself stays closed. `.tools` inputs are objects on purpose: a string input is not copied.

`expectLinear(_ name: String, n: Int, limit: Double, repeats: Int = 1, _ input: (Int) -> Input) throws` copies `ParserTimingTests`' method: `clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)`, sizes n and 16n in five interleaved rounds, the fastest of each, `long < short * limit`, and the JSON. `repeats` runs the rule that many times inside the clock. It proves the work on the long run's result, for T turns:

| Rule | Expected |
|---|---|
| `line` | `count == 3 * T + 3`, `last?.id == "a\(T)"` |
| `card` | `count == 3 * T + 2`, `last?.id == "a\(T)"` |
| `workCard` | not nil, `turnId == "t\(T)"`, `rows.count == 4` (the row, its two finished steps, the one running) |

- [ ] **Step 5: Run** `B4APP_TIMING=1 B4APP_TIMING_DIR="$TMPDIR/timing" ./Scripts/test-swift.sh --filter 'TranscriptGrowthTimingTests'`. Expected: PASS with six JSON files. If a file's `shortMs` is under 1, raise that rule's `repeats` until it is at least 1. If a ratio reaches 64, stop: that is a finding for the owner, not a limit to raise.
- [ ] **Step 6: Run** the same filter without `B4APP_TIMING`. Expected: the suite is skipped.
- [ ] **Step 7: Commit** `test(transcript): projection and the card grow linearly`

### Task 5: Count budgets per event

**Files:**
- Create: `UT/WorkloadModel.swift`, `UT/TranscriptWorkTests.swift`
- Modify: `UT/NewThreadDraftTests.swift:97-109` (`Phone.macModel`), `Scripts/tests/test_swift_batches.py:86`

**Interfaces:**
- Consumes: `RenderWork.counts(of:)`, `TranscriptWorkload.events`, `ScriptedTransport` (`setRead`, `emit`), `ThreadCardViewTests.Live` (the view only; its suite's `init` turns motion on and is not run).
- Produces:
  ```swift
  // Phone.macModel gains, last:  streams: MessageStreamStore = MessageStreamStore()
  @MainActor struct WorkloadModel {
    let workload: TranscriptWorkload
    let transport: ScriptedTransport
    let ticker: ManualTicker
    let model: WorkspaceModel
    init(_ workload: TranscriptWorkload) async throws
    var isAtRest: Bool  // !model.detailLoading && model.refetchTasks.isEmpty
  }
  enum TranscriptBudget {
    static let toolProjections = 1, toolCards = 1
    static let flushProjections = 1, flushCards = 1
    static let keyPressDiffSplits = 0  // replaced in Step 5 by what is measured
  }
  ```
  `init` builds a paced store on `ticker` and passes it as `streams`, with the workload's thread in `threads` and `Phone.macConnections` with `authStatus` `.authenticated` (as `ThreadCardViewTests.model` does). It then calls `setRead(workload.detail)`, opens the thread, and sets `draftSaveDelay` to an hour so no draft write lands in a count. Order step 11 judges `keyPressDiffSplits` against c3.

- [ ] **Step 1: Add the batch assertion** beside line 86, then run `test_swift_batches.py`; it passes, since the ordinary batch takes every suite not named elsewhere:

```python
self.assertEqual(batches('WorkspaceUITests.TranscriptWorkTests/aTokenReachesOneBlock(_:)'), [5])
```

- [ ] **Step 2: Write the tests** in `TranscriptWorkTests` (`@Suite(.serialized) @MainActor`, `#if os(macOS) && DEBUG`). Those marked "both sizes" take `arguments: [4, 80]` turns (20 and 400 items), 3 tools, `textLength: 200`, mix `.tools`. Each hosts `ThreadCardViewTests.Live(model:)` in a `HostedScreen` of 720 by 700 pt. `settled` is the suite's private helper, which step 11 uses too: `func settled(_ screen: HostedScreen, _ live: WorkloadModel, quiet: Duration = .zero) async throws`. It waits by `HostedScreen.until` for `composer`, `transcript` and `isAtRest`, then for ten layout passes in a row that leave the counts unchanged and for `quiet` since they last changed. The first `settled` of every test passes `quiet: .seconds(2)`, longer than the card's hold of 1.35 s, so the redraw at its end is behind the count. No time is asserted. `spent` below is the counts after a last `settled`, less the counts before; a kind with no entry is 0. Each test closes its screen and calls `model.disconnect()`. Wait for a token with `screen.until`, not `waitUntil`: `MessageStream.received` is not observed.

| Test | What happens after `settled` | Assertions |
|---|---|---|
| `aTokenReachesOneBlock(_:)`, both sizes | Two deltas, each with `ticker.fire()`, open the stream; `settled`, then the other 22 the same way, a pass after each; fire until the ticker stops | `spent[.projections]`, `[.cards]`, `[.parses]` are 0. With `reveals` the change of `streams.revision`: `reveals > 0`, `blockBodies > 0`, `blockBodies <= reveals`. The stream's `shown` is the 24 deltas joined |
| `aToolsStartIsWithinItsBudget(_:)`, both sizes | The new `toolStarted`; wait for the item in `model.detail` | `projections` and `cards` are above 0 and at most their budgets; `turnsLaidOut == turns * projections`; `rowsDrawn <= 180 * projections` (`page` plus the look-back's 30); `parses` is 0 |
| `liveOutputIsWithinItsBudget(_:)`, both sizes | The new `toolStarted`, `settled`, then one of the three flushes | The same, with the flush budgets |
| `anEditInTheMiddleStillShows(_:)`, both sizes | `messageCompleted` for `a<k>` with text `Edited in the middle.`, where k is `turns - max(1, turns / 8)`, so it is among the drawn rows | An element's label contains the text; `parses == 1`; `projections > 0` |
| `aKeyDoesNotProjectTheThread` | `.fileApproval`, 4 turns. Wait for `allow-once` to be enabled. `composerText = "a"`, `settled`, then `composerText = "ab"` | `projections` is 0; `diffSplits <= keyPressDiffSplits`; the window's `ComposerNSTextView` (found as `ComposerTextViewTests.editor(in:)` does) has the string `ab` |
| `aPlanToApproveIsParsedOnce` | `.tools`, 4 turns. `setRead` with an added pending `toolPermission` request on the last turn (payload `answerable: true`, `request.toolName` `ExitPlanMode`, `request.input.plan` `1. Write it.`), then emit `runtimeRequestOpened` with it; wait for `card-plan` and `settled` | `parses == 1` |

In every test expect `model.lastError == nil`: an error on screen can build a second card (`UI/Sidebar/SidebarErrorBanner.swift:15`). Turn, request and `thread.updated` events also schedule a reread (`WorkspaceModel.swift:2672, 2727, 2743`), which `settled` waits out.

- [ ] **Step 3: Run** `./Scripts/test-swift.sh --filter 'TranscriptWorkTests'`. Expected: FAIL to compile, `cannot find 'WorkloadModel' in scope`.
- [ ] **Step 4: Implement** `WorkloadModel` and `macModel`'s parameter, and run again. Expected: `aKeyDoesNotProjectTheThread` FAILS on `diffSplits` with the measured number in its message; the token, edit and plan tests PASS; the tool and live output tests pass, or fail only on a budget of 1, which Step 5 sets. If a token's zero fails, stop and report it: that is a fault the spec did not trace, not a budget.
- [ ] **Step 5: Record the first measured numbers.** Run the suite five times. Set each `TranscriptBudget` value to the largest count seen, with the comment "First measured 2026-12-31 at 20 and 400 items. Whoever improves a number lowers it." Keep the five runs' numbers for Task 8. If the 400-item cases take over 20 s each, use 40 turns (200 items) and say so in the record.
- [ ] **Step 6: Run** `./Scripts/test-swift.sh --filter 'TranscriptWorkTests|NewThreadDraftTests|ThreadCardViewTests'`. Expected: PASS. This run has motion on for the whole process, so run `--filter 'TranscriptWorkTests'` alone as well.
- [ ] **Step 7: Commit** `test(transcript): budgets for a token, a tool, live output and a key`

### Task 6: The tick test gets the card

**Files:**
- Modify: `UT/StreamingTickTimingTests.swift` (whole test)

**Interfaces:**
- Consumes: `WorkloadModel`, `ThreadCardViewTests.Live`, `RenderWork`.
- Produces: `aTickOfAPacedRevealIsCheap(turns:)` for 1 and 75 turns; `streaming-tick-1.json` and `streaming-tick-75.json`, with the present keys.

- [ ] **Step 1: Write the failing check.** At the end of the present test, inside `#if DEBUG`, add `#expect((RenderWork.counts(of: thread)[.cards] ?? 0) > 0, "no card was drawn")`.
- [ ] **Step 2: Run** `B4APP_TIMING=1 ./Scripts/test-swift.sh --filter 'StreamingTickTimingTests'`. Expected: FAIL, "no card was drawn": it hosts `TranscriptView` with no `card:`.
- [ ] **Step 3: Rewrite the test** over `@Test(arguments: [1, 75])`:
  - Call `SystemMotion.on()` first. The suite runs by its own filter, so no other suite sees it.
  - Workload: seed 5, 3 tools a turn, `textLength` 200, mix `.tools`. Host `ThreadCardViewTests.Live` in a `SnapshotWindow` of 720 by 480 pt, not a `HostedScreen`, whose accessibility tree would be timed too. Wait for `isAtRest`, then ten passes.
  - Reply: `TranscriptWorkload.everyKind` three times over, 24 characters a tick, through `model.streams` into `n-a<turns>`; then `complete`, and tick until the ticker stops.
  - One tick's time is `CLOCK_THREAD_CPUTIME_ID` from before `append` to after the second layout: `append`, `fire`, layout, the run-loop turn, layout. `Task.yield()` comes after the clock stops.
  - Keep `worst < 250 ms` and the check that `shown` equals the reply. The doc comment says it is thread CPU time over the Mac's card, that its numbers do not compare with those before this change, and that CI does not run it.
- [ ] **Step 4: Run** Step 2's command with `B4APP_TIMING_DIR="$TMPDIR/timing"`. Expected: PASS, two JSON files.
- [ ] **Step 5: Commit** `test(transcript): time a tick with the Mac's card`

### Task 7: CI keeps the timing numbers

**Files:**
- Modify: `.github/workflows/ci.yml` (`&swift-tests`, 246-258; `queue-mac`, 533; lines at `3dd6359d`), `Scripts/tests/test_ci_scope.py:312-324`

**Interfaces:**
- Consumes: the timing suites' JSON.
- Produces: the `&upload-timing` step and an artifact `swift-timing` on both routes. `queue-mac` and `package` never run in the same run, so the name cannot clash.

`Scripts/ci_scope.py` needs no edit: `Tests/WorkspaceUITests/` already selects `apple`, and `Scripts/` and `.github/` select every job.

- [ ] **Step 1: Write the failing test,** and narrow the old one. In `test_swift_cache_contains_a_clean_test_build_before_the_suite_runs`, the last two assertions read the Test step alone:

```python
        step = job[tests:].split("\n      - ", 1)[0]
        self.assertIn("Swift-tests ./Scripts/test-swift.sh --ci", step)
        self.assertNotIn("continue-on-error", step)

    def test_both_routes_keep_the_timing_numbers_and_never_fail_on_them(self):
        package = self.jobs["package"]
        tests = package.split("      - &swift-tests\n")[1].split("      - ", 1)[0]
        self.assertIn("B4APP_TIMING_DIR: ${{ runner.temp }}/timing\n", tests)
        upload = package.split("      - &upload-timing\n")[1].split("      - ", 1)[0]
        self.assertIn("        if: always()\n", upload)
        self.assertIn("        continue-on-error: true\n", upload)
        self.assertIn("uses: actions/upload-artifact@", upload)
        self.assertIn("name: swift-timing\n", upload)
        self.assertIn("path: ${{ runner.temp }}/timing\n", upload)
        self.assertIn("if-no-files-found: ignore\n", upload)
        self.assertIn("      - *swift-tests\n      - *upload-timing\n", self.jobs["queue-mac"])
```

- [ ] **Step 2: Run** `python3 -m unittest discover -s Scripts/tests -p 'test_ci_scope.py' -v`. Expected: only the new test FAILS.
- [ ] **Step 3: Edit the workflow.** Add `B4APP_TIMING_DIR` to `&swift-tests`' `env`. Add `&upload-timing` straight after it, with the upload action pinned as at line 346 and `retention-days: 7`. Reuse it in `queue-mac` straight after `*swift-tests`. Name `TranscriptGrowthTimingTests` in the comment at 246-248. Leave the SwiftPM cache key alone (departure 6).
- [ ] **Step 4: Run** `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'` and `actionlint`. Expected: PASS and no output.
- [ ] **Step 5: Commit** `ci: keep the timing suites' numbers`

### Task 8: Prove the guards, then record

**Files:**
- Create: `docs/decisions/D-NNN-counts-gate-time-informs.md`, `docs/verification/YYYY-MM-DD-transcript-counts-and-growth.md` (the day it is run)
- Modify: `AGENTS.md` (line 22 and Layout), `docs/milestones.md` (after the D-294 line)

**Interfaces:**
- Consumes: every task above.
- Produces: the recorded baseline that section E's triggers and Order step 11 are judged against.

- [ ] **Step 1: Break it on purpose, once each,** and never commit it:
  - In `WorkspaceModel.applyToDetail`, before `.messageDelta`'s `return`: `current.thread.title += "."; detail = current`. Run `--filter 'TranscriptWorkTests|aTokenDoesNotRerunTheGrouping'`. Expected: `aTokenReachesOneBlock` FAILS on its projections. `aTokenDoesNotRerunTheGrouping` still passes, since it has no model.
  - In `DenseTranscript.entries`, compare every item's id with every other's, ten times over so that it outweighs the linear work, and use the result. Run the growth suite with `B4APP_TIMING=1`. Expected: `itemsGrow(.line)` and `itemsGrow(.card)` FAIL at 64. Note the ratios.
  - Undo both; `git diff --stat Sources` prints nothing.
- [ ] **Step 2: Write the gate record:** commit and Mac; the first counts for each event at both sizes; the six growth ratios; the tick's numbers at 1 and 75 turns, said to be not comparable with `2026-11-17-streaming-text-foundation.md`'s; both mutations and what failed; and what was not checked (Release, an iPhone, real thread sizes). Claim no speed.
- [ ] **Step 3: Write the decision,** "Counts gate, time informs". Take its number with `Scripts/docs-index.sh --next` when the pull request opens; `D-NNN` stands for it until then. It says: counters are DEBUG only and keyed by thread; CI gates on counts and on n against 16n; milliseconds are kept, not judged; budgets are first measurements that only go down. It extends D-252's timing suite and amends no decision.
- [ ] **Step 4: Update `AGENTS.md`.** Line 22: CI's last process also runs `TranscriptGrowthTimingTests` and uploads the JSON as `swift-timing`; `StreamingTickTimingTests` now times the whole thread with the Mac's card at 1 and 75 turns. Layout: one bullet for `Sources/WorkspaceUI/RenderWork.swift` (what it counts, DEBUG only, no reset, a counting test's own thread id) with `TranscriptWorkload`, `TranscriptWorkTests` and `TranscriptBudget`. Add one `fixture-tested` line to `docs/milestones.md`.
- [ ] **Step 5: Run** `./Scripts/test-swift.sh`, the format lint, `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'` and `Scripts/docs-index.sh --check`. Also build the iPhone app, since `WorkspaceUI` changed: `./Scripts/generate-project.sh`, then `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'`. Expected: all pass.
- [ ] **Step 6: Commit** `docs: counts gate, time informs`. After CI's first run, check that `swift-timing` holds the six growth files beside the parser's and the colouring's.
