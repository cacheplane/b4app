# Chat Transcript 6 (A3): Reads That Carry Their Place Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A late `thread.read` never puts older turns or items over newer events, on the Mac or the iPhone.

**Architecture:** `thread.read` and `thread.reconcile` say which event their rows are at least as new as (`EventPosition`). A pure struct in `WorkspaceUI`, `LiveRows`, remembers the selected thread's rows heard by event with each event's sequence, and is the one rule for merging them with a read or with pages from the Mac. The model hears every row there first, and its three read paths take their turns and items from `LiveRows.adopt`.

**Tech Stack:** Swift 6, Swift Testing, `Synchronization.Mutex`; `WorkspaceProtocol`, `Coordinator`, `WorkspaceMirror`, `WorkspaceUI`.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`, section A3 and "Where the sections disagree, this holds".

**Branch:** one branch, one pull request, Order step 6. **Depends on** step 5 (A2, both edit `observe`), step 1 (B1, `SplitMix64`) and step 3 (F1, `staleReadsRefused`), all on main. D.13, which waits on the owner, would build on it; step 7 (A4's first item) does not need it.

## Global Constraints

- The contract: "the rows hold at least everything that events up to `position` said. They may hold more. So the position is taken *before* the rows."
- Names exactly: `EventPosition` (`epoch`, `sequence`), `ThreadRead.Result.position`, `LiveRows`, `hear`, `adopt`, `over`, `appliedSequence`, `EventLog.position`, `staleReadsRefused`. Do not call the read's field `sequence`.
- `LiveRows` is `nonisolated` and imports Foundation and `WorkspaceProtocol` only. `WorkspaceProtocol` stays Foundation-only. `SessionService` stays the only writer of turns and items.
- Never `await eventLog.sequence` in `readResult`: `publish` can wait on the hub pull's lock while it holds the actor.
- `MirrorTransport` stamps its own epoch and sequence, never the Mac's.
- No protocol bump. No change to `RelayMethod`, `ThreadHistoryPage`, `ThreadHistoryChunk`, `Tests/Fixtures/sync/*.json` or `Hub/`.
- Requests (`projectRequests`), background tasks (`BackgroundTaskMerge.folded`), the thread row and `predatesRunningTurn` keep their rules. No text is compared and streams are untouched (D-252). Peeks do not merge.
- No view changes. No speed is claimed. Tests assert state and counts, never elapsed time.
- Fixtures and fake runtimes only. Run `./Scripts/test-swift.sh --filter '...'` as each task says, one heavy suite at a time, and `swift format lint --strict --recursive Sources Tests Apps Package.swift` before every commit.
- Commit messages end with the session's attribution line.

## Anchors at `3dd6359d`

Read in the source for this plan; steps 1 to 5 will move them, so find by name. `WM` is `Sources/WorkspaceUI/WorkspaceModel.swift`, `WM+H` is `WorkspaceModel+History.swift` beside it, `MT` is `Sources/WorkspaceMirror/MirrorTransport.swift`, `SS` is `Sources/Coordinator/SessionService.swift`.

- The spec's anchors hold, with these precisions: `noteUnfinished` is called at WM:2846, its state is WM:184, the clear is WM:430; `hold`'s `copies` comparison is WM+H:237-239; the comment to correct is WM:2749-2750.
- `ThreadReconcile.Result` is a typealias of `ThreadRead.Result` (`Commands.swift:668`): one field serves both.
- The spec leaves open whether every writer in `SessionService` stores before it publishes. Read for this plan: every item and turn event there is built from the row a `db.` call returned, so yes. Two writes publish no turn event of their own (a request that opens or resolves flips the turn's `waitingForUser`); the request event schedules a refetch, which the rule takes. That is the spec's known limit.

## Decisions made here where the spec is silent

1. **A read that is not whole (`history` not `local`) and lacks a heard item keeps the item.** Only a `local` read removes rows.
2. **Pages survive a reconnect, so their `askedAt` must not be an old number.** At a new hello, held pages go to `askedAt` 0, and a page answered by a client that has been replaced is stored with 0.
3. **An unplaced read that crosses a hello** is placed at `min(askedAt, appliedSequence)`: numbers only rise within a stream, so the minimum changes nothing otherwise.
4. **`reconcileThread` drops a reply from a replaced client,** as `loadDetail` and `refetch` already do.
5. **A row kept counts as newer** only if the read lacks it or holds it differently, so `keptNewer` is not set by an event the read simply repeats.

## Review Focus

1. **The link drops and comes back while an older thread's pages are shown.** A reply that begins on the new link must not be hidden behind a page asked for on the old one. (Task 6)
2. **A stale read that carries a new title or a new approval.** Its rows are refused, but the title and the request still show. (Task 5)
3. **A reply's end that a read already covered.** Its live text must still finish; the row write is skipped, the end is not. (Task 5)
4. **A read from a coordinator that has just restarted.** Its number belongs to another stream and must not be used to refuse live events. (Task 5)
5. **An older thread's read that lacks something just heard.** On the iPhone the row stays on screen. (Task 2)

## File Structure

| File | Responsibility |
| --- | --- |
| `Sources/WorkspaceProtocol/Events.swift` | `EventPosition` |
| `Sources/WorkspaceProtocol/Commands.swift` | `ThreadRead.Result.position` |
| `Sources/Coordinator/EventLog.swift`, `SessionService.swift` | the Mac's position and its stamp |
| `Sources/WorkspaceMirror/MirrorTransport.swift` | the phone's three stamps; a late start is not announced |
| `Sources/WorkspaceUI/LiveRows.swift` (new) | the one merge rule, pure |
| `Sources/WorkspaceUI/WorkspaceModel.swift`, `WorkspaceModel+History.swift` | place in the stream, hearing, adopting, pages |
| `Tests/WorkspaceUITests/LiveRowsTests.swift` (new) | each line of the rule and the property test |

---

### Task 1: Reproduce the traced faults

Nothing in A3 has been reproduced. This task turns three traces into failing tests, kept green by `withKnownIssue` until Task 5 removes it. **If one passes unwrapped, stop and report it: the trace is wrong.**

**Files:**
- Test: `Tests/WorkspaceUITests/RequestAnswerTests.swift` (beside `olderPendingReadCannotRestoreSettledRequest`, 335, and `staleInitialReadStillBuildsDetailWithoutSettledCard`, 376)
- Test: `Tests/WorkspaceUITests/MirrorModelTests.swift` (after `anOlderPageWaitsForAReadAgain`, 1057)

**Interfaces:**
- Consumes: `ScriptedTransport` (`script`, `release`, `heldCount`, `emit`, `setRead`), `PhoneFixture.turn` and `.turnEvent`, `waitUntil`, `loadedOlder()`, `dropMac(_:)`, `Older.request()` and `.answer(_:items:next:)`, `agent(_:)`, `itemEvent(_:_:)`.
- Produces, private to `RequestAnswerTests` and used in Task 5: `tool(ended: Bool) -> DisplayItem`, `itemEvent(_ kind: EventKind, _ item: DisplayItem) throws -> AdapterEvent`, `renamed(_ title: String) throws -> AdapterEvent`.

- [ ] **Step 1: Write the two Mac tests**

```swift
private func tool(ended: Bool) -> DisplayItem {
  DisplayItem(
    id: "tool-1", threadId: "th", turnId: "turn-1", nativeItemId: "native-tool-1", role: .tool,
    type: "commandExecution",
    payload: ended
      ? ["command": "ls", "status": "completed", "endedAt": .string(PhoneFixture.at(2))]
      : ["command": "ls", "status": "inProgress"],
    sequence: 1, provenance: .live, createdAt: PhoneFixture.at(1))
}

private func itemEvent(_ kind: EventKind, _ item: DisplayItem) throws -> AdapterEvent {
  AdapterEvent(
    kind: kind, connectionId: "c", threadId: "th", turnId: item.turnId,
    nativeIds: item.nativeItemId.map { ["itemId": $0] } ?? [:],
    payload: ["displayItem": try JSONValue(encoding: item)])
}

private func renamed(_ title: String) throws -> AdapterEvent {
  var thread = self.thread
  thread.title = title
  return try .threadUpdated(thread)
}

/// A read taken before a tool and its turn ended, landing after both ends were heard.
@Test(arguments: ["loadDetail", "reconcileThread", "refetch"])
func aReadFromBeforeAnEventDoesNotUndoIt(path: String) async throws {
  let transport = ScriptedTransport()
  let model = try await model(transport, open: false)
  let running = PhoneFixture.turn("turn-1", in: "th", operationId: "op")
  let ended = PhoneFixture.turn("turn-1", in: "th", operationId: "op", status: .terminal)
  var before = ThreadRead.Result(
    thread: thread, turns: [running], items: [tool(ended: false)], requests: [])
  transport.setRead(before)
  await model.openThread(id: "th")
  try #require(model.activeTurns["th"]?.id == "turn-1")

  let method: WorkspaceProtocol.Method = path == "reconcileThread" ? .threadReconcile : .threadRead
  transport.script(method, [.hold])
  var readTask: Task<Void, Never>?
  switch path {
  case "loadDetail": readTask = Task { await model.openThread(id: "th") }
  case "reconcileThread": readTask = Task { await model.reconcileThread(id: "th") }
  default:
    model.refetchDelay = .zero
    model.apply(try renamed("asks for a read"))
  }
  try await waitUntil("the read is held") { transport.heldCount(method) == 1 }
  // The read that follows the turn's end would hide the fault.
  model.refetchDelay = .seconds(3600)
  // `emit`, not `apply`: only it gives a sequence.
  transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))
  transport.emit(PhoneFixture.turnEvent(.turnFinished, ended))
  try await waitUntil("both ends show") {
    model.detail?.items == [tool(ended: true)] && model.activeTurns["th"] == nil
  }
  before.thread.title = "the read landed"
  #expect(transport.release(method, with: .result(try JSONValue(encoding: before))))
  await readTask?.value
  try await waitUntil("the read landed") { model.threads.first?.title == "the read landed" }
  withKnownIssue("A3") {
    #expect(model.detail?.items == [tool(ended: true)])
    #expect(model.detail?.turns.map(\.status) == [.terminal])
    #expect(model.activeTurns["th"] == nil)
  }
  await model.disconnect()
}

/// What happens between choosing a thread and its detail showing is not lost.
@Test func anEventDuringTheOpenIsShown() async throws {
  let transport = ScriptedTransport()
  let model = try await model(transport, open: false)
  transport.setRead(
    ThreadRead.Result(
      thread: thread, turns: [PhoneFixture.turn("turn-1", in: "th", operationId: "op")],
      items: [tool(ended: false)], requests: []))
  transport.script(.draftRead, [.hold])
  let opening = Task { await model.openThread(id: "th") }
  try await waitUntil("the draft is held") { transport.heldCount(.draftRead) == 1 }
  transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))
  transport.emit(try renamed("heard"))
  try await waitUntil("both events applied") { model.threads.first?.title == "heard" }
  #expect(model.detail == nil)
  let draft = DraftRead.Result(draft: nil)
  #expect(transport.release(.draftRead, with: .result(try JSONValue(encoding: draft))))
  await opening.value
  withKnownIssue("A3") { #expect(model.detail?.items == [tool(ended: true)]) }
  await model.disconnect()
}
```

- [ ] **Step 2: Write the phone test**

```swift
/// An item heard after a page was asked for is newer than the page's copy of it, ended or not.
@Test func anItemHeardDuringAPageReadStands() async throws {
  let older = try await loadedOlder()
  let text = { older.model.detail?.items.last?.payload["text"]?.stringValue }
  try await dropMac(older)
  older.presence(online: true)
  let request = try await older.request()
  // Awaited, not polled: `historyTask` is not observed, so `waitUntil` would sit out its whole timeout.
  let page = try #require(older.model.historyTask)
  older.socket.deliver(try itemEvent(.messageStarted, agent("heard meanwhile")))
  try await waitUntil("the live item") { older.ids == ["old-5", "old-6", "item-9"] }
  try older.answer(request.id, items: [Self.old(6), agent("the page's older copy")], next: 6)
  await page.value
  withKnownIssue("A3") { #expect(text() == "heard meanwhile") }
  // A page asked for after it began is the newer one.
  try await dropMac(older)
  older.presence(online: true)
  let next = try await older.request()
  try older.answer(next.id, items: [Self.old(6), agent("the whole message")], next: 6)
  try await waitUntil("the newer copy") { text() == "the whole message" }
  await older.model.disconnect()
}
```

- [ ] **Step 3: See each fail for the traced reason**

Remove the three `withKnownIssue` wrappers for one run.
Run: `./Scripts/test-swift.sh --filter 'RequestAnswerTests|MirrorModelTests'`
Expected: FAIL on exactly the wrapped expectations, on all three paths: the tool and turn are running again; the open shows the running tool; the text is "the page's older copy". Put the output in the pull request, which records the faults as reproduced.

- [ ] **Step 4: Put the wrappers back and run again**

Expected: PASS, with the known issues listed.

- [ ] **Step 5: Lint and commit**

```bash
git add Tests/WorkspaceUITests/RequestAnswerTests.swift Tests/WorkspaceUITests/MirrorModelTests.swift
git commit -m "Reproduce a late read undoing newer events"
```

---

### Task 2: `LiveRows`, the one merge rule

**Files:**
- Create: `Sources/WorkspaceUI/LiveRows.swift`
- Create: `Tests/WorkspaceUITests/LiveRowsTests.swift`

**Interfaces:**
- Consumes: `SplitMix64` (`init(seed: UInt64)`) from step 1's `Tests/WorkspaceUITests/TranscriptWorkload.swift`; do not write a second generator. The test below passes it to `Int.random(in:using:)`, and step 1 makes it a `RandomNumberGenerator`.
- Produces, for Tasks 5 and 6, for D.13 (which would take its merged turns and items from `adopt`), and for F1's count (`nil`, or `keptNewer`):

```swift
nonisolated struct LiveRows {
  /// What an item's event says of its end. `unfinished` restates an old row after a gap (`MT` `cleared`).
  enum End { case open, ended, unfinished }
  /// An item of a page from the Mac, and the last event applied when the page was asked for.
  struct Page: Equatable { var item: DisplayItem; var askedAt: Int }
  /// `keptNewer`: at least one row heard after the read stood over it.
  struct Adopted: Equatable { var turns: [Turn]; var items: [DisplayItem]; var keptNewer: Bool }

  init()
  /// False when a read already covers the row, which must then not be written. `unplaced`: the event has
  /// no sequence of its own, so its row is always taken.
  mutating func hear(_ item: DisplayItem, at sequence: Int, _ end: End, unplaced: Bool = false) -> Bool
  mutating func hear(_ turn: Turn, at sequence: Int, unplaced: Bool = false) -> Bool
  /// Nil when a newer read was taken before: nothing of this one's turns, items or history counts.
  mutating func adopt(_ read: ThreadRead.Result, at position: Int, over pages: [Page]) -> Adopted?
  /// The pages with the live items over them, by `(sequence, id)`.
  func over(_ pages: [Page]) -> [DisplayItem]
  /// How many rows are held (for tests: a local thread must not grow it).
  var count: Int { get }
}
```

- [ ] **Step 1: Write the failing tests**

`hear` and `adopt` are mutating, and `#expect(live.hear(...))` alone does not compile (the macro calls it on a copy it cannot change), so each is compared with a value.

```swift
import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite struct LiveRowsTests {
  private let thread = ConversationThread(id: "th", connectionId: "c", nativeThreadId: "n")

  private func item(_ id: String, _ version: Int, sequence: Int = 1) -> DisplayItem {
    DisplayItem(
      id: id, threadId: "th", role: .assistant, type: "agentMessage",
      payload: ["v": .number(Double(version))], sequence: sequence, provenance: .live,
      createdAt: PhoneFixture.at(0))
  }

  private func turn(_ id: String, _ status: TurnStatus, at seconds: Double = 0) -> Turn {
    Turn(
      id: id, threadId: "th", operationId: "op-\(id)", status: status, createdAt: PhoneFixture.at(seconds))
  }

  private func read(
    _ items: [DisplayItem], turns: [Turn] = [], _ history: ThreadHistoryState = .local
  ) -> ThreadRead.Result {
    ThreadRead.Result(thread: thread, turns: turns, items: items, requests: [], history: history)
  }

  @Test func aRowHeardAfterTheReadStands() {
    var live = LiveRows()
    #expect(live.hear(item("a", 2), at: 5, .ended) == true)
    #expect(live.hear(item("new", 1, sequence: 2), at: 6, .open) == true)
    let adopted = live.adopt(read([item("a", 1)]), at: 4, over: [])
    #expect(adopted?.items == [item("a", 2), item("new", 1, sequence: 2)])
    #expect(adopted?.keptNewer == true)
  }

  @Test func aRowTheReadCoversIsTheReads() {
    var live = LiveRows()
    _ = live.hear(item("a", 1), at: 5, .open)
    let adopted = live.adopt(read([item("a", 2)]), at: 5, over: [])
    #expect(adopted?.items == [item("a", 2)] && adopted?.keptNewer == false)
    #expect(live.hear(item("a", 1), at: 5, .open) == false)
    #expect(live.hear(item("a", 3), at: 6, .open) == true)
  }

  @Test func aRowTheReadRepeatsIsNotANewerOne() {
    var live = LiveRows()
    _ = live.hear(item("a", 2), at: 5, .ended)
    #expect(live.adopt(read([item("a", 2)]), at: 4, over: [])?.keptNewer == false)
  }

  /// D-031: the history merge removes rows, and they must not linger.
  @Test func aRowTheReadLacksGoes() {
    var live = LiveRows()
    _ = live.hear(item("a", 1), at: 3, .ended)
    #expect(live.adopt(read([]), at: 3, over: [])?.items == [])
  }

  @Test func anOlderReadIsRefusedAndAnEqualOneTaken() {
    var live = LiveRows()
    #expect(live.adopt(read([item("a", 2)]), at: 5, over: []) != nil)
    #expect(live.adopt(read([item("a", 1)]), at: 4, over: []) == nil)
    #expect(live.adopt(read([item("a", 3)]), at: 5, over: [])?.items == [item("a", 3)])
  }

  @Test func turnsFollowTheSameRuleAndKeepTheReadsOrder() {
    var live = LiveRows()
    _ = live.hear(turn("one", .terminal, at: 1), at: 5)
    _ = live.hear(turn("two", .running, at: 2), at: 6)
    let adopted = live.adopt(
      read([], turns: [turn("zero", .terminal), turn("one", .running, at: 1)]), at: 4, over: [])
    #expect(adopted?.turns.map(\.id) == ["zero", "one", "two"])
    #expect(adopted?.turns.map(\.status) == [.terminal, .terminal, .running])
    #expect(live.adopt(read([], turns: [turn("zero", .terminal)]), at: 6, over: [])?.turns.count == 1)
  }

  @Test func anUnplacedEventIsAlwaysWrittenAndTheNextReadDecides() {
    var live = LiveRows()
    _ = live.adopt(read([item("a", 1)]), at: 5, over: [])
    #expect(live.hear(item("a", 2), at: 5, .ended, unplaced: true) == true)
    #expect(live.adopt(read([item("a", 1)]), at: 5, over: [])?.items == [item("a", 1)])
  }

  @Test func aLocalReadForgetsWhatItCovers() {
    var live = LiveRows()
    for n in 1...100 { _ = live.hear(item("i\(n)", 1, sequence: n), at: n, .ended) }
    _ = live.adopt(read([]), at: 98, over: [])
    #expect(live.count == 2)
  }

  // MARK: Pages

  @Test(arguments: [
    (LiveRows.End.open, 5, 1), (.open, 4, 2), (.ended, 9, 2), (.unfinished, 0, 1),
  ])
  func aPageAgainstALiveItemHeardAtFive(end: LiveRows.End, askedAt: Int, expected: Int) {
    var live = LiveRows()
    _ = live.hear(item("a", 2), at: 5, end)
    #expect(live.over([.init(item: item("a", 1), askedAt: askedAt)]) == [item("a", expected)])
  }

  /// A gap restates an old row: the row is replaced and is no longer ended, but it was heard when it was.
  @Test func aRestatedRowKeepsWhenItWasHeard() {
    var live = LiveRows()
    _ = live.hear(item("a", 1), at: 3, .ended)
    #expect(live.hear(item("a", 2), at: 9, .unfinished) == true)
    #expect(live.over([.init(item: item("a", 7), askedAt: 3)]) == [item("a", 7)])
    #expect(live.over([.init(item: item("a", 7), askedAt: 2)]) == [item("a", 2)])
  }

  /// Unless the history is local, the read holds only what was heard live: what it lacks stays, and what
  /// only it knows gives way to a page.
  @Test(arguments: [ThreadHistoryState.onMac, .loading])
  func aReadThatIsNotWholeRemovesNothing(history: ThreadHistoryState) {
    var live = LiveRows()
    _ = live.hear(item("heard", 1, sequence: 2), at: 3, .ended)
    let pages = [
      LiveRows.Page(item: item("old", 1), askedAt: 2), .init(item: item("only-read", 2, sequence: 3), askedAt: 2),
    ]
    let adopted = live.adopt(read([item("only-read", 1, sequence: 3)], history), at: 4, over: pages)
    #expect(
      adopted?.items == [item("old", 1), item("heard", 1, sequence: 2), item("only-read", 2, sequence: 3)])
  }

  /// A covered event writes nothing, but that it ended still counts against a page.
  @Test func aCoveredEndStillCountsAgainstAPage() {
    var live = LiveRows()
    _ = live.adopt(read([item("a", 3)], .onMac), at: 5, over: [])
    #expect(live.hear(item("a", 2), at: 4, .ended) == false)
    #expect(live.over([.init(item: item("a", 1), askedAt: 9)]) == [item("a", 3)])
  }

  @Test func aLocalReadIgnoresPages() {
    var live = LiveRows()
    let pages = [LiveRows.Page(item: item("old", 1), askedAt: 0)]
    #expect(live.adopt(read([item("a", 1)]), at: 1, over: pages)?.items == [item("a", 1)])
  }

  // MARK: The property

  /// A store writes versions and publishes them later, in order; reads are taken at random and delivered
  /// late. Not asserted: that a row never goes back, since a read may show a write before its event.
  @Test(arguments: UInt64(0)..<200)
  func aShownRowIsNeverBehindWhatWasHeardOrRead(seed: UInt64) {
    var random = SplitMix64(seed: seed)
    var live = LiveRows()
    var store: [String: Int] = [:]
    var shown: [String: Int] = [:]
    var unpublished: [DisplayItem] = []
    var published: [DisplayItem] = []
    var reads: [(rows: ThreadRead.Result, at: Int)] = []
    var (applied, taken) = (0, 0)
    func version(_ item: DisplayItem) -> Int { Int(item.payload["v"]?.numberValue ?? 0) }

    func applyNext() {
      guard applied < published.count else { return }
      let row = published[applied]
      applied += 1
      if live.hear(row, at: applied, .open) { shown[row.id] = version(row) }
    }
    func deliver(_ index: Int) {
      let read = reads.remove(at: index)
      guard let adopted = live.adopt(read.rows, at: read.at, over: []) else { return }
      taken = read.at
      shown = Dictionary(uniqueKeysWithValues: adopted.items.map { ($0.id, version($0)) })
    }

    for _ in 0..<200 {
      switch Int.random(in: 0..<5, using: &random) {
      case 0:
        let id = ["a", "b", "c"][Int.random(in: 0..<3, using: &random)]
        store[id, default: 0] += 1
        unpublished.append(item(id, store[id]!))
      case 1: if !unpublished.isEmpty { published.append(unpublished.removeFirst()) }
      case 2: reads.append((read(store.map { item($0.key, $0.value) }), published.count))
      case 3: if !reads.isEmpty { deliver(Int.random(in: 0..<reads.count, using: &random)) }
      default: applyNext()
      }
      let behind = published.prefix(max(applied, taken)).filter { shown[$0.id, default: 0] < version($0) }
      #expect(behind.isEmpty, "seed \(seed)")
    }
    published += unpublished
    while applied < published.count { applyNext() }
    while !reads.isEmpty { deliver(0) }
    #expect(shown == store, "seed \(seed)")
  }
}
```

- [ ] **Step 2: Run to see it fail**

Run: `./Scripts/test-swift.sh --filter 'LiveRowsTests'`
Expected: FAIL to compile, `cannot find 'LiveRows' in scope`.

- [ ] **Step 3: Implement `LiveRows`**

One entry per item: the row, `heardAt`, `ended`. One per turn: the row, `heardAt`. Also the last read's position. The parts the tests do not make obvious:

- `ended` follows the last event heard: a later `.open` clears it, as `noteUnfinished` does today.
- `.unfinished` replaces the row, clears `ended`, and keeps the earlier `heardAt` (0 if there is none). Whether it is *covered* is judged by its own sequence.
- A covered item on a thread whose last read was `local` is not recorded. On any other it updates `heardAt` and `ended` and keeps the read's row if there is one.
- `adopt` with a `local` read drops every entry at or before the position. With any other it keeps them, puts the read's row in each entry at or before the position, and adds a read item with no entry as heard at 0 and not ended. A turn's entry at or before the position is dropped whatever the history, since a read's turns are always whole.
- Items sort by `(sequence, id)`. Turns keep the read's order; ones it lacks are added and the list is then sorted stably by `createdAt`, only when something was added.

Its doc comment is the rule's one statement: the four lines for a read, the two for a page.

- [ ] **Step 4: Run to see it pass**

Run: `./Scripts/test-swift.sh --filter 'LiveRowsTests'`
Expected: PASS, all seeds.

- [ ] **Step 5: Lint and commit**

```bash
git add Sources/WorkspaceUI/LiveRows.swift Tests/WorkspaceUITests/LiveRowsTests.swift
git commit -m "Add LiveRows, the one rule for a read against events and pages"
```

---

### Task 3: The Mac's reads say where they stand

**Files:**
- Modify: `Sources/WorkspaceProtocol/Events.swift`, `Sources/WorkspaceProtocol/Commands.swift` (`ThreadRead.Result`, 541-589)
- Modify: `Sources/Coordinator/EventLog.swift`, `Sources/Coordinator/SessionService.swift` (`readResult`, 896-903)
- Test: `Tests/WorkspaceProtocolTests/ConversationCommandTests.swift`, `Tests/CoordinatorTests/CoordinatorTests.swift` (`EventLogTests`, 349), `Tests/CoordinatorTests/SessionTests.swift`

**Interfaces:**
- Consumes: `EventLog` as A2 left it (`subscribe() -> EventSubscription`).
- Produces: `public struct EventPosition: Codable, Sendable, Equatable { public var epoch: String; public var sequence: Int; public init(epoch: String, sequence: Int) }`; `ThreadRead.Result.position: EventPosition?`, the last parameter of its `init`, defaulting to nil; `EventLog`'s `public nonisolated var position: EventPosition`.

- [ ] **Step 1: Write the failing tests**

In `ConversationCommandTests`:

```swift
@Test func aReadCarriesItsPlaceOnlyWhenItHasOne() throws {
  let thread = ConversationThread(id: "th", connectionId: "c", nativeThreadId: "n")
  var read = ThreadRead.Result(thread: thread, turns: [], items: [], requests: [])
  #expect(try JSONValue(encoding: read)["position"] == nil)
  #expect(try JSONValue(encoding: read).decode(ThreadRead.Result.self).position == nil)
  read.position = EventPosition(epoch: "e", sequence: 7)
  #expect(try JSONValue(encoding: read)["position"] == ["epoch": "e", "sequence": 7])
  #expect(try JSONValue(encoding: read).decode(ThreadRead.Result.self) == read)
}
```

In `EventLogTests`:

```swift
@Test func thePositionIsTheLastEventPublished() async {
  let log = EventLog(epoch: "e")
  #expect(log.position == EventPosition(epoch: "e", sequence: 0))
  let event = AdapterEvent(kind: .sessionCreated, connectionId: "c", payload: ["nativeSessionId": "s"])
  for _ in 0..<3 { await log.publish(event) }
  // No `await`: a read never waits for whoever holds the log.
  #expect(log.position == EventPosition(epoch: "e", sequence: 3))
}
```

In `SessionServiceTests`, with the harness of `aCompletedToolItemRecordsWhenItEnded` (356):

```swift
/// The contract: a read holds at least everything that events up to its position said.
@Test func aReadHoldsWhatItsPositionCovers() async throws {
  let (injected, deliver) = AsyncStream<AdapterEvent>.makeStream()
  let h = try await Harness.start(adapterFactory: { connection, environment, version, secrets in
    InjectingAdapter(
      inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets),
      injected: injected)
  })
  let connection = try await h.addCodex()
  let thread = try await h.newThread(connection)
  let turn = try await h.send(thread, "hello there")
  func tool(_ kind: EventKind, _ id: Int, _ status: String) -> AdapterEvent {
    AdapterEvent(
      kind: kind, connectionId: connection.id,
      nativeIds: ["threadId": thread.nativeThreadId, "itemId": "call-\(id)"],
      payload: [
        "type": "commandExecution", "role": "tool", "item": ["command": "ls", "status": .string(status)],
      ])
  }
  for id in 0..<40 {
    deliver.yield(tool(.toolStarted, id, "inProgress"))
    deliver.yield(tool(.toolCompleted, id, "completed"))
  }
  let ends: @Sendable ([AdapterEvent]) -> Bool = {
    $0.filter { $0.kind == .toolCompleted }.count >= 40
      && $0.contains { $0.kind == .turnFinished && $0.turnId == turn.id }
  }
  var reads: [ThreadRead.Result] = []
  while !ends(await h.events.events.map(\.event)) || reads.isEmpty { reads.append(try await h.read(thread)) }
  let reconciled = try await h.client.request(
    ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id),
    options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
  reads.append(reconciled)

  let events = await h.events.events
  for read in reads {
    let position = try #require(read.position)
    #expect(position.epoch == h.coordinator.epoch)
    for envelope in events where envelope.sequence <= position.sequence {
      if envelope.event.kind == .toolCompleted {
        let said = try #require(envelope.event.payload["displayItem"]).decode(DisplayItem.self)
        #expect(read.items.first { $0.id == said.id }?.payload["endedAt"] != nil)
      }
      if envelope.event.kind == .turnFinished {
        #expect(read.turns.first { $0.id == envelope.event.turnId }?.status == .terminal)
      }
    }
  }
  await h.stop()
}
```

- [ ] **Step 2: Run to see them fail**

Run: `./Scripts/test-swift.sh --filter 'ConversationCommandTests|EventLogTests|aReadHoldsWhatItsPositionCovers'`
Expected: FAIL to compile, `cannot find 'EventPosition' in scope`.

- [ ] **Step 3: Implement**

- `EventPosition`, with the contract in its doc comment. In `ThreadRead.Result`: `decodeIfPresent`, `encodeIfPresent`.
- `EventLog`: a `private nonisolated let` `Mutex<Int>` that `publish` sets to the new sequence before it yields to subscribers. `position` reads it.
- `readResult` stays synchronous. `context.eventLog.position` is its first line, before any `db` call. Not at the start of `threadRead`, which may reconcile and publish first.

- [ ] **Step 4: Run to see them pass**

Run: `./Scripts/test-swift.sh --filter 'ConversationCommandTests|BackgroundTaskTests|EventLogTests|SessionServiceTests'`
Expected: PASS.

- [ ] **Step 5: Lint and commit**

```bash
git add Sources/WorkspaceProtocol Sources/Coordinator/EventLog.swift Sources/Coordinator/SessionService.swift Tests/WorkspaceProtocolTests Tests/CoordinatorTests
git commit -m "Say which event a thread read is at least as new as"
```

---

### Task 4: The iPhone's reads say where they stand

**Files:**
- Modify: `Sources/WorkspaceMirror/MirrorTransport.swift` (`prepareThread` 276-293, `peekThread` 298-308, `.threadRead` 530-545, `relayed` 997-1001)
- Test: `Tests/WorkspaceMirrorTests/MirrorTransportTests.swift` (beside 315, 713 and 783)

**Interfaces:**
- Consumes: `EventPosition`, `ThreadRead.Result.position` (Task 3).
- Produces: every read the transport answers carries `position` in its own epoch. A start heard after its completion emits no event.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func everyReadCarriesTheLastPublishedSequence() async throws {
  let store = try MirrorStore.inMemory()
  let transport = MirrorTransport(store: store, version: "0.2.0")
  let client = WorkspaceClient(transport: transport)
  let hello = try await client.ready()
  // Thread, connection, turns and items of the fixture; how many events they make is `publish`'s affair.
  transport.publish(try store.apply(try fixtureAsStored()))
  let last = try await client.request(EventsSnapshot.self, EmptyParams()).sequence
  try #require(last > 0)
  let expected = EventPosition(epoch: hello.epoch, sequence: last)

  let peeked = try await client.peekThread(id: "thread-1", scope: .init(itemLimit: 1))
  #expect(peeked.position == expected)
  let prepared = try #require(await client.prepareThread(id: "thread-1"))
  #expect(prepared.activate(id: "thread-1")?.read.position == expected)
  #expect(try await client.request(ThreadRead.self, .init(threadId: "thread-1")).position == expected)
  await client.close()
}

/// The overlay keeps the completion, so the start would be a newer event with an older row.
@Test func aLateStartIsNotAnnounced() async throws {
  let (store, h, socket) = try await relayedMirror()
  let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
  _ = try await client.ready()
  var events = (await client.events()).makeAsyncIterator()
  _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
  let done = agent("item-9", native: "native-item-9", text: "Done", sequence: 9)
  let start = agent("item-9", native: "native-item-9", text: "", sequence: 9)
  socket.deliver(.event(try itemEvent(.messageCompleted, done)))
  socket.deliver(.event(try itemEvent(.messageStarted, start)))
  socket.deliver(.event(marker()))
  let seen = try await collect(&events, until: .turnStateChanged)
  #expect(seen.map(\.kind) == [.messageCompleted, .turnStateChanged])
  let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
  #expect(read.items.last == done)
  await client.close()
  await h.relay.stop()
}
```

```swift
/// The activation proves the rows unchanged, so they cover what was published since they were read.
@Test func aPreparedReadIsPlacedWhenItIsActivated() async throws {
  let (store, h, _) = try await relayedMirror()
  let transport = MirrorTransport(store: store, version: "0.2.0")
  let client = WorkspaceClient(transport: transport)
  _ = try await client.ready()
  let prepared = try #require(await client.prepareThread(id: "thread-1"))
  transport.publish(try store.apply([change("threads", "thread-2", "update", column: "title", value: "x")]))
  let last = try await client.request(EventsSnapshot.self, EmptyParams()).sequence
  try #require(last > 0)
  #expect(prepared.activate(id: "thread-1")?.read.position?.sequence == last)
  await client.close()
  await h.relay.stop()
}
```

- [ ] **Step 2: Run to see them fail**

Run: `./Scripts/test-swift.sh --filter 'MirrorTransportTests'`
Expected: FAIL: `position` is nil in the first and third; the second sees `[.messageCompleted, .messageStarted, .turnStateChanged]`.

- [ ] **Step 3: Implement the stamps and the return**

- `.threadRead`: `state.sequence`, under the lock already held.
- `peekThread`: take the sequence in the `withLock` that copies the overlay, before the store reads.
- `prepareThread`: the activation closure returns the sequence it saw under its lock (nil when it failed), and the read is stamped with that. It must not wait for the lock.
- `relayed`: a start whose item is known as completed stores `overlay` (with its `connectionId`) and returns without `emit`.

- [ ] **Step 4: Run to see them pass**

Run: `./Scripts/test-swift.sh --filter 'MirrorTransportTests'`
Expected: PASS, `preparingKeepsTheWatchAndActivatingUsesNoSQLiteReads` (713) included: it compares a prepared read with a live one whole. If a `host.presence` event of the fake link falls between the two, make the test wait for that event before `prepareThread`; do not loosen the comparison. `aSyncedRowOfAStreamingItemKeepsItsLiveText` (844) passes unchanged.

- [ ] **Step 5: Lint and commit**

```bash
git add Sources/WorkspaceMirror/MirrorTransport.swift Tests/WorkspaceMirrorTests/MirrorTransportTests.swift
git commit -m "Place the phone's reads in its event stream"
```

---

### Task 5: The model hears first and adopts reads

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (184, 430, `connect` 956, `loadDetail` 1631-1720, `reconcileThread` 1787, `refetch` 2204, `observe` 2618, `apply` 2663, comment 2749-2750, `applyToDetail` 2830)
- Modify: `Sources/WorkspaceUI/WorkspaceModel+History.swift` (`LoadedHistory`, `transcriptItems`, `shown`, `noteUnfinished`, `startHistory`, `hold`)
- Test: `Tests/WorkspaceUITests/RequestAnswerTests.swift`, `Tests/WorkspaceUITests/MirrorModelTests.swift`

**Interfaces:**
- Consumes: `LiveRows` (Task 2), `position` (Tasks 3 and 4), A2's `observe(_:events:desync:covered:)` with its `EventHold`; step 3's `inUse.heard`, `readAsked`, `readLanded`.
- Produces, on `WorkspaceModel`:
  - `@ObservationIgnored var liveRows: LiveRows`
  - `@ObservationIgnored private(set) var appliedSequence: Int`, and `@ObservationIgnored private var streamEpoch: String?`
  - `func apply(_ event: AdapterEvent, sequence: Int? = nil)`
  - `private func adopt(_ read: ThreadRead.Result, askedAt: Int) -> LiveRows.Adopted?`, the only caller of `LiveRows.adopt` and where D.13 will take its merged items
  - `LoadedHistory.items: [LiveRows.Page]`
- Removes: `unfinishedItems`, `noteUnfinished`, `transcriptItems(of:)`, `shown(_:under:)`.

- [ ] **Step 1: Unwrap Task 1's three `withKnownIssue` blocks and write the rest**

In `RequestAnswerTests`. `placed` is the reply of `thread.reconcile`, which any test can ask for at any time:

```swift
private func placed(_ read: ThreadRead.Result, _ sequence: Int, epoch: String = "scripted-epoch") throws
  -> ScriptedTransport.Reply
{
  var read = read
  read.position = EventPosition(epoch: epoch, sequence: sequence)
  return .result(try JSONValue(encoding: read))
}

private var running: Turn { PhoneFixture.turn("turn-1", in: "th", operationId: "op") }
private var ended: Turn { PhoneFixture.turn("turn-1", in: "th", operationId: "op", status: .terminal) }

private func opened(_ transport: ScriptedTransport, items: [DisplayItem]) async throws -> WorkspaceModel {
  let model = try await model(transport, open: false)
  transport.setRead(ThreadRead.Result(thread: thread, turns: [running], items: items, requests: []))
  await model.openThread(id: "th")
  try #require(model.detail?.items == items)
  return model
}

/// A read can land before the events it covers are applied: they must not undo it.
@Test func aReadThatCoversAnEventIsNotUndoneByIt() async throws {
  let transport = ScriptedTransport()
  let model = try await opened(transport, items: [tool(ended: false)])
  let read = ThreadRead.Result(thread: thread, turns: [ended], items: [tool(ended: true)], requests: [])
  transport.script(.threadReconcile, [try placed(read, 2)])
  await model.reconcileThread(id: "th")
  transport.emit(try itemEvent(.toolStarted, tool(ended: false)))
  transport.emit(PhoneFixture.turnEvent(.turnStateChanged, running))
  transport.emit(try renamed("all applied"))
  try await waitUntil("all applied") { model.threads.first?.title == "all applied" }
  #expect(model.detail?.items == [tool(ended: true)])
  #expect(model.detail?.turns == [ended] && model.activeTurns["th"] == nil)
  await model.disconnect()
}

/// Only its rows are refused: the title and the requests have rules of their own.
@Test func anOlderReadAfterANewerOneChangesNothing() async throws {
  let transport = ScriptedTransport()
  let model = try await opened(transport, items: [tool(ended: false)])
  let newer = ThreadRead.Result(thread: thread, turns: [ended], items: [tool(ended: true)], requests: [])
  var titled = thread
  titled.title = "from the older read"
  let older = ThreadRead.Result(
    thread: titled, turns: [running], items: [], requests: [request(.pending)], history: .onMac)
  transport.script(.threadReconcile, [try placed(newer, 5), try placed(older, 3)])
  await model.reconcileThread(id: "th")
  await model.reconcileThread(id: "th")
  #expect(model.detail?.items == [tool(ended: true)] && model.detail?.turns == [ended])
  #expect(model.detail?.history == .local && model.remoteHistory == .none)
  #expect(model.activeTurns["th"] == nil)
  #expect(model.detail?.thread.title == "from the older read")
  #expect(model.detail?.requests.map(\.id) == ["r1"])
  await model.disconnect()
}

/// A guard, green before this change: the history merge removes rows (D-031).
@Test func aRowTheReadNoLongerHasGoes() async throws {
  let transport = ScriptedTransport()
  let model = try await opened(transport, items: [])
  transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))
  try await waitUntil("heard") { model.detail?.items == [tool(ended: true)] }
  await model.openThread(id: "th")
  #expect(model.detail?.items == [])
  await model.disconnect()
}

/// A number from another stream says nothing about this one.
@Test func aReadFromAnotherEpochIsPlacedByItsAsking() async throws {
  let transport = ScriptedTransport()
  let model = try await opened(transport, items: [tool(ended: false)])
  let read = ThreadRead.Result(thread: thread, turns: [running], items: [tool(ended: false)], requests: [])
  transport.script(.threadReconcile, [try placed(read, 500, epoch: "another")])
  await model.reconcileThread(id: "th")
  transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))
  try await waitUntil("the event is taken") { model.detail?.items == [tool(ended: true)] }
  await model.disconnect()
}

/// The read covers the reply's end, so its row is not written again; its live text still ends.
@Test func aCoveredEndStillCompletesItsStream() async throws {
  func reply(_ text: String) -> DisplayItem {
    DisplayItem(
      id: "reply", threadId: "th", turnId: "turn-1", nativeItemId: "native-reply", role: .assistant,
      type: "agentMessage", payload: ["text": .string(text)], sequence: 1, provenance: .live,
      createdAt: PhoneFixture.at(1))
  }
  let transport = ScriptedTransport()
  let model = try await opened(transport, items: [reply("")])
  transport.emit(
    AdapterEvent(
      kind: .messageDelta, connectionId: "c", threadId: "th", nativeIds: ["itemId": "native-reply"],
      payload: ["delta": "Hel"]))
  try await waitUntil("streaming") { model.streams.isStreaming("native-reply") }
  let read = ThreadRead.Result(thread: thread, turns: [running], items: [reply("Hello")], requests: [])
  transport.script(.threadReconcile, [try placed(read, 2)])
  await model.reconcileThread(id: "th")
  #expect(model.streams.isStreaming("native-reply"))
  transport.emit(try itemEvent(.messageCompleted, reply("Hello")))
  try await waitUntil("the stream ends") { !model.streams.isStreaming("native-reply") }
  #expect(model.detail?.items == [reply("Hello")])
  await model.disconnect()
}
```

- [ ] **Step 2: Run to see them fail**

Run: `./Scripts/test-swift.sh --filter 'RequestAnswerTests|MirrorModelTests'`
Expected: FAIL: Task 1's three; `aReadThatCoversAnEventIsNotUndoneByIt` (running again); `anOlderReadAfterANewerOneChangesNothing` (the older rows show). The other three pass and must go on passing.

- [ ] **Step 3: Know the place and hear first**

- In `connect()`, right after `client.ready()` returns, set `streamEpoch` and `appliedSequence` from the **hello**, only while `self.client === client` (a connect replaced while it waited must not renumber the newer one), and not from `covered`: on a reconnect `refreshSnapshot` rereads the open thread before `observe` begins.
- Keep step 3's calls: `inUse.heard(event)` in `apply` goes ahead of any rule that skips a row, and `readAsked` and `readLanded` stay in the three paths, `readLanded` right before `adopt`, for a refused read too.
- In `observe`, set `appliedSequence` to each envelope's sequence as its turn comes: for one that `covered` skips, and for one that is applied, after A2's `await hold.wait()` and its client check, with no `await` in between, right before `apply(envelope.event, sequence: envelope.sequence)`.
- At the top of `apply`, after the deleted-thread guard, decode the row and hear it when `event.threadId == selectedThreadId`, before `activeTurns` is set and before `applyToDetail` can return. `End` is `.ended` for `messageCompleted` and `toolCompleted`, `.unfinished` when such a one carries `unfinished: true`, else `.open`. With no sequence: heard at `appliedSequence`, `unplaced: true`, always written.
- Do not give `sequence` a default of `appliedSequence`: that equals the last read's position, and the rule would drop the row.
- Decode a row once and pass it on. Items of a thread that is neither selected nor shown are not decoded, as today.
- When `hear` is false, skip `current.upsert` and, for a turn, the change to `activeTurns`. Everything else still runs: clearing `stopStates` (by today's condition), `resolvePendingSends`, `streams.complete`, `turnFinished()`, announcements, `scheduleRefetch`.
- `selectedThreadId`'s `didSet` starts `liveRows` afresh where it clears `unfinishedItems` today.

- [ ] **Step 4: Adopt in the three paths**

`adopt(_:askedAt:)` passes a thread that is not selected through as it is. Otherwise it places the read and calls `liveRows.adopt(read, at:, over: loadedHistory?.items ?? [])`. The place is `read.position` when its epoch is `streamEpoch`, else `min(askedAt, appliedSequence)`.

Each path takes `askedAt = appliedSequence` right before its request (`loadDetail`: before `prepared?.activate` too) and calls `adopt` once, after its last `await`; in `loadDetail` that is after the draft.

- **Adopted:** `turns` and `items` are the merged ones. Everything that read `read.turns` for the open thread now reads them: `keepStreams`, the `streams.turnFinished()` check, `activeTurns`, `readHistoryIfATurnEnded`. Keep today's order, `activeTurns` after the streams. `followHistory` as now.
- **Nil:** the shown turns, items, history and `activeTurns` stay, and `followHistory` is not called. The thread row, requests, background tasks, `resolvePendingSends` and clearing `lastError` go on as now.
- `loadDetail` with nil and no detail of this thread on screen cannot happen, since a read is adopted only as its detail is set; build from the read's own rows rather than return without a detail.
- `reconcileThread` adopts only when the detail shown is the thread's; else it sets `activeTurns` as now. It also drops a reply whose client was replaced meanwhile.
- `refetch` for a peek does not merge.

- [ ] **Step 5: Pages by the time of asking**

- `startHistory` takes `askedAt = appliedSequence` before its task starts, and `hold` stores it with each of the page's items. `hold`'s own merging of pages is unchanged, now over `LiveRows.Page`.
- `hold` ends with `patchItems(of: threadId) { _ in liveRows.over(items) }`. The `copies` comparison goes.
- Correct the comment over `projectRequests` (WM:2749-2750): a stale read may supply the thread row and task rows; its turns and items are `LiveRows`' to judge.

- [ ] **Step 6: Run to see them pass**

Run: `./Scripts/test-swift.sh --filter 'RequestAnswerTests|LiveRowsTests|AttentionModelTests|WorkspaceModelTests|TurnEndGuardTests|EventGapTests|LinkReconnectTests|HostPresenceTests|SendStateTests|OwnSendTests|ThreadTabsModelTests|NeighbourDetailsTests'`, then `./Scripts/test-swift.sh --filter 'MirrorModelTests'`
Expected: PASS. These must pass **unchanged**: `theMacsCopyEndsAMessageThatWasCutShort`, the tests from `theNewestPageIsReadAgainWhenTheMacReturns` to `anOlderPageWaitsForAReadAgain`, `aThreadServedAgainGoesBackToTheMirror`, `aReadThatPredatesTheRunningTurnKeepsItsStream`.

Run: `grep -rn "unfinishedItems\|noteUnfinished\|transcriptItems(of\|withKnownIssue(\"A3\")" Sources Tests`
Expected: nothing.

- [ ] **Step 7: Lint and commit**

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "Never let a late read put older rows over newer events"
```

---

### Task 6: A new stream, and the count of stale reads

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`connect`, `adopt`), `Sources/WorkspaceUI/WorkspaceModel+History.swift` (`hold`)
- Test: `Tests/WorkspaceUITests/LinkReconnectTests.swift`, `Tests/WorkspaceUITests/RequestAnswerTests.swift`

**Interfaces:**
- Consumes: `TransportQueue` (in `LinkReconnectTests.swift`; step 5 made it internal), `TestClock`; from step 3's plan, `model.inUse.readMerged(refused: Bool)` and `model.inUse.faults.staleReadsRefused: Int?`, nil until the first call.
- Produces: `staleReadsRefused` measured, by read and not by row. Diagnostics then shows a number by itself.

- [ ] **Step 1: Write the failing reconnect tests**

```swift
private func item(_ text: String) -> DisplayItem {
  DisplayItem(
    id: "i1", threadId: "t", turnId: nil, nativeItemId: "n-i1", role: .assistant, type: "agentMessage",
    payload: ["text": .string(text)], sequence: 1, provenance: .live, createdAt: "2026-10-31T10:00:00Z")
}

private func started(_ item: DisplayItem) throws -> AdapterEvent {
  AdapterEvent(
    kind: .messageStarted, connectionId: "c1", threadId: "t", nativeIds: ["itemId": "n-i1"],
    payload: ["displayItem": try JSONValue(encoding: item)])
}

/// Both transports use one epoch name, so only the hello says that the numbers begin again.
@Test(arguments: [false, true])
func aReconnectStartsTheNumbersAgain(pages: Bool) async throws {
  let history: ThreadHistoryState = pages ? .onMac : .local
  let old = item("before")
  let first = ScriptedTransport()
  let second = ScriptedTransport()
  for transport in [first, second] {
    transport.set(threads: [thread("t")])
    transport.setRead(
      ThreadRead.Result(
        thread: thread("t"), turns: [], items: pages ? [] : [old], requests: [], history: history))
  }
  first.script(.threadHistory, [.result(try JSONValue(encoding: ThreadHistoryPage(items: [old])))])
  let transports = TransportQueue([first, second])
  let clock = TestClock()
  let model = WorkspaceModel(transportProvider: { try transports.next() })
  model.clock = clock
  model.refetchDelay = .seconds(3600)
  model.connect()
  try #require(await model.settledLink() == .ready)
  for n in 1...5 {
    var row = thread("t")
    row.title = "event \(n)"
    first.emit(try .threadUpdated(row))
  }
  // On the title, which is observed; `appliedSequence` is not.
  try await waitUntil("five events") { model.threads.first?.title == "event 5" }
  try #require(model.appliedSequence == 5)
  // The read is taken, and the page asked for, at 5.
  await model.openThread(id: "t")
  try await waitUntil("opened") { model.detail?.items == [old] }

  await first.close()
  try await waitUntil("the next attempt waits") { model.link == .unavailable && clock.sleepingCount > 0 }
  clock.advance(by: WorkspaceModel.reconnectDelays[0])
  try await waitUntil("connected again") { model.link == .ready && transports.count == 2 }

  let new = item("after")
  second.emit(try started(new))
  try await waitUntil("event 1 of the new stream shows") { model.detail?.items == [new] }
  second.setRead(
    ThreadRead.Result(thread: thread("t"), turns: [], items: [new], requests: [], history: history))
  await model.openThread(id: "t")
  // Not the page's copy, which was asked for on the old stream.
  #expect(model.detail?.items == [new])
  await model.disconnect()
}
```

- [ ] **Step 2: Run to see it fail**

Run: `./Scripts/test-swift.sh --filter 'aReconnectStartsTheNumbersAgain'`
Expected: FAIL: event 1 is refused as covered by the read at 5, so the wait times out in both cases.

- [ ] **Step 3: Start afresh at the hello**

Where Task 5 sets `appliedSequence` from the hello: `liveRows = LiveRows()`, and every held page's `askedAt` becomes 0. In `startHistory`'s task, a page answered by a client that is no longer `self.client` is held with `askedAt` 0.

- [ ] **Step 4: Run to see it pass**

Expected: PASS, both cases.

- [ ] **Step 5: Write the failing count test**

In `RequestAnswerTests`:

```swift
/// Reads, not rows: one refused whole is one, and one in which any number of newer rows stood is one.
@Test func aStaleReadIsCountedOnce() async throws {
  let transport = ScriptedTransport()
  let model = try await opened(transport, items: [tool(ended: false)])
  let old = ThreadRead.Result(thread: thread, turns: [running], items: [tool(ended: false)], requests: [])
  let new = ThreadRead.Result(thread: thread, turns: [ended], items: [tool(ended: true)], requests: [])
  transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))
  transport.emit(PhoneFixture.turnEvent(.turnFinished, ended))
  try await waitUntil("both ends") { model.activeTurns["th"] == nil && model.appliedSequence == 2 }
  // The open merged one read and refused nothing: measured, and 0.
  #expect(model.inUse.faults.staleReadsRefused == 0)
  // Taken, with two newer rows kept; taken whole; refused whole.
  transport.script(.threadReconcile, [try placed(old, 0), try placed(new, 2), try placed(old, 1)])
  await model.reconcileThread(id: "th")
  #expect(model.inUse.faults.staleReadsRefused == 1)
  await model.reconcileThread(id: "th")
  #expect(model.inUse.faults.staleReadsRefused == 1)
  await model.reconcileThread(id: "th")
  #expect(model.inUse.faults.staleReadsRefused == 2)
  await model.disconnect()
}
```

- [ ] **Step 6: Run to see it fail, then count in `adopt`**

Run: `./Scripts/test-swift.sh --filter 'aStaleReadIsCountedOnce|InUse'`
Expected: FAIL, the count is nil. Then, in `WorkspaceModel.adopt` only, call `inUse.readMerged(refused:)` once for each read of the selected thread: true when `LiveRows.adopt` answers nil or `keptNewer`, else false. Make no second counter. Run again: PASS.

- [ ] **Step 7: Lint and commit**

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "Start the numbers again on a new link, and count stale reads"
```

---

### Task 7: Decision, layout notes and the gate

**Files:**
- Create: `docs/decisions/D-NNN-reads-carry-their-position.md`, `docs/verification/YYYY-MM-DD-reads-carry-their-position.md`
- Modify: `AGENTS.md` (Layout), `docs/milestones.md`

- [ ] **Step 1: Write the decision**

Number it with `Scripts/docs-index.sh --next` when the pull request opens; `D-NNN` until then. It records:
- the contract, and that the position is sampled before the rows, without waiting for the log;
- the rule for a read, and the rule for a page, which uses the time of asking since a page's rows come from the Mac's database;
- the five "Decisions made here" above;
- **amends D-426** in one respect: how the phone lays its pages under live items;
- D-031, D-252, D-253, D-306 and D-308 stand;
- the known limits, as the spec's A3 lists them.

- [ ] **Step 2: Update `AGENTS.md` and `docs/milestones.md`**

In Layout, one bullet: `Sources/WorkspaceUI/LiveRows.swift` is the one rule for the open thread's turns and items against a read (`adopt`) and for its live items against pages (`over`), by the sequence each was heard at. Every read path goes through `WorkspaceModel.adopt`, never an assignment. `ThreadRead.Result.position` is taken before the rows, by `EventLog.position` on the Mac and by `MirrorTransport`'s own sequence on the phone. In `docs/milestones.md`: implemented and fixture-tested.

`Scripts/ci_scope.py` needs no change: every file is in a directory it already maps.

- [ ] **Step 3: Run the whole gate**

```bash
./Scripts/test-swift.sh
swift format lint --strict --recursive Sources Tests Apps Package.swift
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'
Scripts/docs-index.sh --check
git diff --stat origin/main -- Hub Tests/Fixtures
```

Expected: tests and builds pass, lint and the index check are silent, and the last command prints nothing.

- [ ] **Step 4: Write the gate record and commit**

The record says what was run and its result, which faults Task 1 reproduced and on which paths, and that nothing was timed or used by hand unless it was.

```bash
git add AGENTS.md docs
git commit -m "Record that reads carry their position"
```

## Self-review

- **Coverage:** design 1 is Tasks 3 and 4; 2 is Task 2; 3 is Tasks 5 and 6; 4 is held by the Global Constraints and the gate's last command. Every test the spec names has a task. `staleReadsRefused` follows the ruling that it counts reads.
- **Not covered, by design:** an older `events.snapshot` outside a repair (A2's known limit), text deltas during an open, and the thread row.
