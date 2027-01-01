# Chat Transcript 6 (A3): Reads That Carry Their Place Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

Amended 2027-01-01 for D-439 and D-441.

**Goal:** A late `thread.read` never puts older turns or items over newer events, on the Mac or the iPhone.

**Architecture:** D-439 gave `thread.read` and `thread.reconcile` their `position` (`EventPosition`) and one way in, `WorkspaceModel.upToDate(_:asked:)`. This step adds `LiveRows`, a pure struct in `WorkspaceUI` that remembers the selected thread's items heard by event with the sequence each was heard at. It is the one rule for items against a read or a page from the Mac. `upToDate` uses it in place of `ThreadReadOut.items`, and the pages use it in place of `unfinishedItems`. Turns keep D-436's rule, by `updatedAt`.

**Tech Stack:** Swift 6, Swift Testing; `WorkspaceUI`. Tests only in `WorkspaceProtocol` and `Coordinator`.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`, section A3 and "Where the sections disagree, this holds".

**Branch:** one branch, one pull request, Order step 6. **Depends on** step 5 (A2, D-441; both edit `observe`), D-436 and D-439 (pull request 554), step 1 (B1, `SplitMix64`) and step 3 (F1, `staleReadsRefused`). All are on this branch. D.13, which waits on the owner, would build on it; step 7 (A4's first item) does not need it.

## Global Constraints

- The contract, in force since D-439: "the rows hold at least everything that events up to `position` said. They may hold more. So the position is taken *before* the rows."
- New names, exactly: `LiveRows`, `hear`, `adopt`, `over`, `liveRows`, `appliedSequence`, `streamEpoch`, `askedAt`.
- `EventPosition` (`epoch`, `sequence`), `ThreadRead.Result.position`, `EventLog.position`, `MirrorTransport`'s stamps and `staleReadsRefused` exist. Do not add them again or change them. Keep the signature `apply(_ event: AdapterEvent, at sequence: Int = .max, inSnapshot: Bool = false)`.
- **Turns are not in `LiveRows`.** `newest(_:of:)`, `noteTurns`, the turns loop of `upToDate(_:asked:)`, the thread row's activity, `ThreadReadOut.shown` and everything under "Snapshots" in `WorkspaceModel+ThreadReads.swift` keep their rules (D-436, D-439, D-441). An older read gives way to the newer one whole, its title, requests and history included.
- `EventHold`, `repairAfterGap`, `isInSnapshot` and the order of `observe`'s checks keep their rules (D-441).
- `LiveRows` is `nonisolated` and imports Foundation and `WorkspaceProtocol` only. `WorkspaceProtocol` stays Foundation-only. `SessionService` stays the only writer of turns and items.
- No change in `Sources/WorkspaceProtocol`, `Sources/Coordinator` or `Sources/WorkspaceMirror`. No protocol bump. No change to `Tests/Fixtures/sync/*.json` or `Hub/`.
- Requests (`projectRequests`), background tasks (`BackgroundTaskMerge.folded`) and `predatesRunningTurn` keep their rules. No text is compared and streams are untouched (D-252). Peeks do not merge.
- No view changes. No speed is claimed. Tests assert state and counts, never elapsed time.
- Fixtures and fake runtimes only. Run `./Scripts/test-swift.sh --filter '...'` as each task says, one heavy suite at a time, and `swift format lint --strict --recursive Sources Tests Apps Package.swift` before every commit.
- Commit messages end with the session's attribution line.
- The code blocks in this plan have not been compiled. The ones written or changed on 2027-01-01 say so beside them. They were checked by reading against the fixtures at `867cd6bc`; where the compiler disagrees, keep the assertion and fix the form.

## Anchors at `867cd6bc`

Read again in the source for the amendment; find by name. `WM` is `Sources/WorkspaceUI/WorkspaceModel.swift`, `TR` is `WorkspaceModel+ThreadReads.swift` and `WM+H` is `WorkspaceModel+History.swift` beside it. The spec's own line numbers are from `3dd6359d`.

- `WM`: `unfinishedItems` 184, its clear in `selectedThreadId`'s `didSet` 430, `threadReadsOut` 793, `connect` 954 (`client.ready()` 976), `loadDetail` 1666, `reconcileThread` 1838, `patchItems` 2228, `refetch` 2257, `observe` 2682, `apply` 2762, the comment over `projectRequests` 2856, `applyToDetail` 2937, its call of `noteUnfinished` 2953.
- `TR`: `ThreadReadOut` 11, `beginThreadRead` 27, `noteTurns` 37, `noteItem` 46, `newest` 60, `upToDate(_:asked:)` 71, `isInSnapshot` 129.
- `WM+H`: `LoadedHistory` 27, `transcriptItems(of:)` 48, `shown(_:under:)` 57, `noteUnfinished` 64, `startHistory` 164, `hold` 226.
- All three read paths call `upToDate(_:asked:)` once, after their last `await`, and what follows reads the merged turns. `refetch` skips it for a peek. `transcriptItems(of:)` is called right after it in each (1737, 1861, 2308).
- `observe` is the only caller of `apply` in `Sources`, and passes `at: envelope.sequence`. Only tests call it without one.
- `ThreadReconcile.Result` is a typealias of `ThreadRead.Result`: one field serves both.
- The spec leaves open whether every writer in `SessionService` stores before it publishes. Read for this plan at `3dd6359d`: every item and turn event there is built from the row a `db.` call returned, so yes. Two writes publish no turn event of their own (a request that opens or resolves flips the turn's `waitingForUser`); the request event schedules a refetch, which the rule takes. That is the spec's known limit.

## Decisions made here where the spec is silent

1. **A read that is not whole (`history` not `local`) and lacks a heard item keeps the item.** Only a `local` read removes rows.
2. **Pages survive a reconnect, so their `askedAt` must not be an old number.** At a new hello, held pages go to `askedAt` 0, and a page answered by a client that has been replaced is stored with 0. *As built:* the epoch, the number, `LiveRows` and the pages' places start again where `connect()` sets the new client, before its hello (a review found a page could be asked for in between).
3. **A read with no position of this stream** (none, or another epoch's) is placed at `min(askedAt, appliedSequence)`. Numbers only rise within a stream, so the minimum matters only for a read that crosses a hello.
4. **`reconcileThread` drops a reply from a replaced client,** as `loadDetail` and `refetch` already do.
5. **A row kept counts as newer** only if the read lacks it or holds it differently, so `keptNewer` is not set by an event the read simply repeats.
6. **`LiveRows` holds items only.** The spec has turns in it too, judged by sequence. That contradicts D-436: on the phone an older turn event can come after the synced row that overtook it, and only `updatedAt` tells them apart. `AttentionModelTests.aReadNewerThanWhatWasHeardWins` would fail. So a turn event is never refused as covered by a read, and `activeTurns` is set as today.
7. **An older read gives way whole.** The spec lets its title and requests show. D-439 shows the newer read in its place, title, requests and history included, which is newer in all of it. That stands.
8. **Only positions of this stream are compared for giving way.** A read without one keeps `position` nil and is not given a made-up one: `note(.row(_:), at:)` takes a position as the read's own word. If `LiveRows` refuses such a read, its items alone are refused, and the shown detail's stay. *As built:* a refused read shows `LiveRows.over` of the held pages, and `LiveRows` keeps the last whole read's items for it, so a read refused before the detail is on screen shows none of its own items.
9. **An item event that `isInSnapshot` is heard as any other.** A snapshot lists threads, connections and running turns, never items, so it says nothing of one (D-441). Only a read can cover it.
10. **`reconcileThread` adopts whether or not the thread's detail is on screen yet,** since it calls `upToDate(_:asked:)` either way. An open that is still out then gives way to that answer and shows it.
11. **The items noted for a thread that is not the selected one go.** `ThreadReadOut.items` also served a thread left and opened again while its first read was out. That read can now briefly show an older item, until the second read lands. Accepted, and recorded as a limit.

## Review Focus

1. **The link drops and comes back while an older thread's pages are shown.** A reply that begins on the new link must not be hidden behind a page asked for on the old one. (Task 6)
2. **A stale read.** It gives way whole to the newer read shown since, and is counted once. (Task 6)
3. **A reply's end that a read already covered.** Its live text must still finish; the row write is skipped, the end is not. The same holds for an end held by a repair, whatever `isInSnapshot` says of it. (Task 5)
4. **A read from a coordinator that has just restarted.** Its number belongs to another stream and must not be used to refuse live events. (Task 5)
5. **An older thread's read that lacks something just heard.** On the iPhone the row stays on screen. (Task 2)

## File Structure

| File | Responsibility |
| --- | --- |
| `Sources/WorkspaceUI/LiveRows.swift` (new) | the one merge rule for items, pure |
| `Sources/WorkspaceUI/WorkspaceModel.swift` | place in the stream, hearing items |
| `Sources/WorkspaceUI/WorkspaceModel+ThreadReads.swift` | `upToDate(_:asked:)`: a read's place, adopting, the count |
| `Sources/WorkspaceUI/WorkspaceModel+History.swift` | pages by the time of asking |
| `Tests/WorkspaceUITests/LiveRowsTests.swift` (new) | each line of the rule and the property test |

---

### Task 1: Reproduce the traced faults

D-439 reproduced and fixed the placed half of this: a message heard after a read that has a position. What is left is a read without a position, and a page. This task turns those traces into failing tests, kept green by `withKnownIssue` until Task 5 removes it. **If a wrapped expectation passes unwrapped, stop and report it: the trace is wrong.**

The same Mac tests also run with a position, unwrapped. Those cases pass at once. They cover what D-439 did not test: a tool, `reconcileThread`, and an event heard while the draft is out.

**Files:**
- Test: `Tests/WorkspaceUITests/RequestAnswerTests.swift` (beside `olderPendingReadCannotRestoreSettledRequest` and `staleInitialReadStillBuildsDetailWithoutSettledCard`)
- Test: `Tests/WorkspaceUITests/MirrorModelTests.swift` (after `anOlderPageWaitsForAReadAgain`, 1093)

**Interfaces:**
- Consumes: `ScriptedTransport` (`script`, `release`, `heldCount`, `emit`, `setRead`, `position`), `PhoneFixture.turn` and `.turnEvent`, `waitUntil`, `loadedOlder()`, `dropMac(_:)`, `Older.request()` and `.answer(_:items:next:)`, `agent(_:)`, `itemEvent(_:_:)`.
- Produces, private to `RequestAnswerTests` and used in Task 5: `tool(ended: Bool) -> DisplayItem`, `itemEvent(_ kind: EventKind, _ item: DisplayItem) throws -> AdapterEvent`, `renamed(_ title: String) throws -> AdapterEvent`.

- [ ] **Step 1: Write the two Mac tests**

Uncompiled.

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
/// `positioned`: whether the read says where it was taken.
@Test(arguments: ["loadDetail", "reconcileThread", "refetch"], [false, true])
func aReadFromBeforeAnEventDoesNotUndoIt(path: String, positioned: Bool) async throws {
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
  if positioned { before.position = transport.position }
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
  if positioned {
    #expect(model.detail?.items == [tool(ended: true)])
  } else {
    withKnownIssue("A3") { #expect(model.detail?.items == [tool(ended: true)]) }
  }
  #expect(model.detail?.turns.map(\.status) == [.terminal])
  #expect(model.activeTurns["th"] == nil)
  await model.disconnect()
}

/// What happens between choosing a thread and its detail showing is not lost.
@Test(arguments: [false, true])
func anEventDuringTheOpenIsShown(positioned: Bool) async throws {
  let transport = ScriptedTransport()
  let model = try await model(transport, open: false)
  transport.setRead(
    ThreadRead.Result(
      thread: thread, turns: [PhoneFixture.turn("turn-1", in: "th", operationId: "op")],
      items: [tool(ended: false)], requests: [], position: positioned ? transport.position : nil))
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
  if positioned {
    #expect(model.detail?.items == [tool(ended: true)])
  } else {
    withKnownIssue("A3") { #expect(model.detail?.items == [tool(ended: true)]) }
  }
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
Expected: FAIL on exactly the wrapped expectations: without a position, the tool is running again on all three paths, and the open shows the running tool; the text is "the page's older copy". The turns already stand in every case (D-436), and both tests pass with a position (D-439). If a positioned case fails, stop and report it. Put the output in the pull request, which records the faults as reproduced.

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
- Turns are not here. On the phone an older turn event can come after the synced row that overtook it, so they go by `updatedAt`, in `upToDate(_:asked:)` (D-436).
- Produces, for Tasks 5 and 6 and for F1's count (`nil`, or `keptNewer`). D.13 would take its merged turns and items from `upToDate(_:asked:)`, which alone calls `adopt`. Uncompiled:

```swift
nonisolated struct LiveRows {
  /// What an item's event says of its end. `unfinished` restates an old row after a gap
  /// (`MirrorTransport.cleared`).
  enum End { case open, ended, unfinished }
  /// An item of a page from the Mac, and the last event applied when the page was asked for.
  struct Page: Equatable { var item: DisplayItem; var askedAt: Int }
  /// `keptNewer`: at least one item heard after the read stood over it.
  struct Adopted: Equatable { var items: [DisplayItem]; var keptNewer: Bool }

  init()
  /// False when a read already covers the row, which must then not be written. `unplaced`: the event has
  /// no sequence of its own, so its row is always taken.
  mutating func hear(_ item: DisplayItem, at sequence: Int, _ end: End, unplaced: Bool = false) -> Bool
  /// Nil when a newer read was taken before: this one's items say nothing.
  mutating func adopt(_ read: ThreadRead.Result, at position: Int, over pages: [Page]) -> Adopted?
  /// The pages with the live items over them, by `(sequence, id)`.
  func over(_ pages: [Page]) -> [DisplayItem]
  /// How many rows are held (for tests: a local thread must not grow it).
  var count: Int { get }
}
```

- [ ] **Step 1: Write the failing tests**

`hear` and `adopt` are mutating, and `#expect(live.hear(...))` alone does not compile (the macro calls it on a copy it cannot change), so each is compared with a value. Uncompiled.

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

  private func read(_ items: [DisplayItem], _ history: ThreadHistoryState = .local) -> ThreadRead.Result {
    ThreadRead.Result(thread: thread, turns: [], items: items, requests: [], history: history)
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

One entry per item: the row, `heardAt`, `ended`. Also the last read's position and whether its history was `local`. The parts the tests do not make obvious:

- `ended` follows the last event heard: a later `.open` clears it, as `noteUnfinished` does today.
- `keptNewer` is set when an entry after the position is an item the read lacks or holds differently.
- `.unfinished` replaces the row, clears `ended`, and keeps the earlier `heardAt` (0 if there is none). Whether it is *covered* is judged by its own sequence.
- A covered item on a thread whose last read was `local` is not recorded. On any other it updates `heardAt` and `ended` and keeps the read's row if there is one.
- `adopt` with a `local` read drops every entry at or before the position. With any other it keeps them, puts the read's row in each entry at or before the position, and adds a read item with no entry as heard at 0 and not ended.
- Items sort by `(sequence, id)`.

Its doc comment is the rule's one statement for items: the four lines for a read, the two for a page, and one saying that turns go by `updatedAt` in `upToDate(_:asked:)`.

- [ ] **Step 4: Run to see it pass**

Run: `./Scripts/test-swift.sh --filter 'LiveRowsTests'`
Expected: PASS, all seeds.

- [ ] **Step 5: Lint and commit**

```bash
git add Sources/WorkspaceUI/LiveRows.swift Tests/WorkspaceUITests/LiveRowsTests.swift
git commit -m "Add LiveRows, the one rule for items against a read or a page"
```

---

### Task 3: Two tests D-439 left out

`EventPosition`, `ThreadRead.Result.position`, `EventLog.position` and the stamp in `readResult` are D-439's. Two things are not tested: that a read without a position says nothing of one on the wire, and that a read holds the tools its position covers (D-439's test reads messages only). **Change no source in this task.**

**Files:**
- Test: `Tests/WorkspaceProtocolTests/ConversationCommandTests.swift`, `Tests/CoordinatorTests/SessionTests.swift` (`SessionServiceTests`)

**Interfaces:**
- Consumes: `EventPosition`, `ThreadRead.Result.position`; `Harness.start(adapterFactory:)`, `InjectingAdapter`, `EventCollector.until`, as `aCompletedToolItemRecordsWhenItEnded` uses them.

- [ ] **Step 1: Write the two tests**

In `ConversationCommandTests`. Uncompiled:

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

In `SessionServiceTests`. Uncompiled:

```swift
/// The contract for tools, whose rows are written twice: a read holds at least everything that events up to
/// its position said. `aReadHoldsWhatTheEventsUpToItsPositionSaid` has it for messages.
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
  while !ends(await h.events.events.map(\.event)), reads.count < 500 { reads.append(try await h.read(thread)) }
  let settled = await h.events.until(ends)
  try #require(settled != nil)
  reads.append(try await h.read(thread))
  reads.append(
    try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))))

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

- [ ] **Step 2: Run them**

Run: `./Scripts/test-swift.sh --filter 'aReadCarriesItsPlaceOnlyWhenItHasOne|aReadHoldsWhatItsPositionCovers'`
Expected: PASS at once, both. If one fails, D-439 has a fault: stop and report it, and change no source.

- [ ] **Step 3: See whether the second can notice the order**

For one run only, move `let position = context.eventLog.position` in `readResult` below the rows, run `aReadHoldsWhatItsPositionCovers` five times, and put the line back. Note for Task 7's record whether it failed. D-439's record says that its own test passed both ways. Then `git diff --stat Sources` must print nothing.

- [ ] **Step 4: Lint and commit**

```bash
git add Tests/WorkspaceProtocolTests/ConversationCommandTests.swift Tests/CoordinatorTests/SessionTests.swift
git commit -m "Test a read's position on the wire and for tools"
```

---

### Task 4: The iPhone's reads say where they stand (done by D-439)

Nothing to build, and no commit. `MirrorTransport` stamps every read it answers with its own epoch and sequence (`MirrorTransportTests.readsSayWhereTheEventStreamWas`), and passes no start on after its item's end, relayed or brought by sync (`aLateStartIsNotAnnounced`).

One thing differs from what this task asked for: a prepared read is placed before its rows are read, not as it is activated. That is a safe lower bound, since the activation proves the rows unchanged and that the thread has no overlay. Do not change it, and do not add the test that asked for the later place.

- [ ] **Step 1: Check that both tests are there**

Run: `grep -n "func readsSayWhereTheEventStreamWas\|func aLateStartIsNotAnnounced" Tests/WorkspaceMirrorTests/MirrorTransportTests.swift`
Expected: two lines.

---

### Task 5: The model hears first and adopts reads

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`unfinishedItems`, its clear in `selectedThreadId`'s `didSet`, `connect`, `loadDetail`, `reconcileThread`, `refetch`, `observe`, `apply`, `applyToDetail`, the comments over `apply` and `projectRequests`)
- Modify: `Sources/WorkspaceUI/WorkspaceModel+ThreadReads.swift` (`ThreadReadOut`, `beginThreadRead`, `noteItem`, `upToDate(_:asked:)`, the header comment)
- Modify: `Sources/WorkspaceUI/WorkspaceModel+History.swift` (`LoadedHistory`, `transcriptItems`, `shown`, `noteUnfinished`, `startHistory`, `hold`, `merged`)
- Test: `Tests/WorkspaceUITests/RequestAnswerTests.swift`, `Tests/WorkspaceUITests/MirrorModelTests.swift`, `Tests/WorkspaceUITests/LinkReconnectTests.swift`

**Interfaces:**
- Consumes: `LiveRows` (Task 2); D-439's `beginThreadRead(of:)`, `endThreadRead(_:)`, `upToDate(_:asked:)` and `ThreadReadOut.shown`; D-441's `observe(_:events:desync:covered:)` with its `EventHold`, and `isInSnapshot(_:)`; step 3's `inUse.heard`, `readAsked`, `readLanded`.
- Produces, on `WorkspaceModel`:
  - `@ObservationIgnored var liveRows = LiveRows()`
  - `@ObservationIgnored private(set) var appliedSequence = 0` and `@ObservationIgnored private(set) var streamEpoch: String?`. Not `private`: `upToDate(_:asked:)` and `startHistory` read them from other files.
  - `ThreadReadOut.askedAt: Int`, set by `beginThreadRead(of:)` from `appliedSequence`
  - `LoadedHistory.items: [LiveRows.Page]`
  - `upToDate(_:asked:)` as the only caller of `LiveRows.adopt`, and where D.13 will take its merged turns and items. There is no `WorkspaceModel.adopt`.
- Keeps: `apply(_:at:inSnapshot:)`, `newest(_:of:)`, `noteTurns`, `ThreadReadOut.turns` and `.shown`, `heardForSnapshots`, `upToDate(_:)` for a snapshot.
- Removes: `noteItem(of:at:)`, `ThreadReadOut.items`, `unfinishedItems`, `noteUnfinished`, `transcriptItems(of:)`, `shown(_:under:)`.

- [ ] **Step 1: Unwrap Task 1's three `withKnownIssue` blocks and write the rest**

With the wrappers gone, the `if positioned` branches around them go too: one `#expect` serves both cases.

In `RequestAnswerTests`. `placed` is the reply of `thread.reconcile`, which any test can ask for at any time. Uncompiled:

```swift
private func placed(_ read: ThreadRead.Result, _ sequence: Int, epoch: String = "scripted-epoch") throws
  -> ScriptedTransport.Reply
{
  var read = read
  read.position = EventPosition(epoch: epoch, sequence: sequence)
  return .result(try JSONValue(encoding: read))
}

private var running: Turn { PhoneFixture.turn("turn-1", in: "th", operationId: "op") }
private var ended: Turn {
  var turn = PhoneFixture.turn("turn-1", in: "th", operationId: "op", status: .terminal)
  turn.updatedAt = PhoneFixture.at(2)  // turns are judged by `updatedAt`, which the fixture leaves at 0
  return turn
}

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

/// A guard, green before this change, for a read without a position: the history merge removes rows (D-031).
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

An older read after a newer one needs no test here: `AttentionModelTests.anOlderReadDoesNotTakeAMessageANewerOneBrought` is it.

In `LinkReconnectTests`, for decision 4. Uncompiled:

```swift
/// A reconcile can outlive its connection: its answer says nothing of the new one.
@Test func aReconcileOfAReplacedConnectionIsDropped() async throws {
  let first = ScriptedTransport()
  let second = ScriptedTransport()
  for transport in [first, second] { transport.set(threads: [thread("t")]) }
  let transports = TransportQueue([first, second])
  let model = WorkspaceModel(transportProvider: { try transports.next() })
  model.connect()
  try #require(await model.settledLink() == .ready)
  first.script(.threadReconcile, [.hold])
  let reconcile = Task { await model.reconcileThread(id: "t") }
  try await waitUntil("the reconcile is out") { first.heldCount(.threadReconcile) == 1 }
  // Unlike `reconnect()`, this leaves the old client open, so its answer still comes.
  model.connect()
  try #require(await model.settledLink() == .ready)
  var old = thread("t")
  old.title = "from the old connection"
  let read = ThreadRead.Result(thread: old, turns: [], items: [], requests: [])
  #expect(first.release(.threadReconcile, with: .result(try JSONValue(encoding: read))))
  await reconcile.value
  #expect(model.threads.first?.title == "t")
  await first.close()
  await model.disconnect()
}
```

- [ ] **Step 2: Run to see them fail**

Run: `./Scripts/test-swift.sh --filter 'RequestAnswerTests|MirrorModelTests|LinkReconnectTests'`
Expected: FAIL: Task 1's unplaced cases (three paths and the open) and its page; the item expectation of `aReadThatCoversAnEventIsNotUndoneByIt` (the tool runs again; its turns already stand by D-436); `aReconcileOfAReplacedConnectionIsDropped` (the old title shows). The rest pass and must go on passing.

- [ ] **Step 3: Know the place and hear first**

- In `connect()`, right after `client.ready()` returns, set `streamEpoch` and `appliedSequence` from the **hello**, only while `self.client === client` (a connect replaced while it waited must not renumber the newer one). Not from `covered`: on a reconnect `refreshSnapshot` rereads the open thread before `observe` begins.
- In `observe`, set `appliedSequence = envelope.sequence` right after the check that leaves the loop for a replaced client, so after `await hold.wait()` and before the `covered` check. It then follows both the events that `covered` skips and those that are applied, with no `await` before `apply(envelope.event, at: envelope.sequence, inSnapshot: isInSnapshot(envelope))`, which stays as it is.
- In `apply`, keep the guard for a deleted thread and then `inUse.heard(event)`, and put the hearing where `noteItem(of:at:)` is called today, before the `switch`. For `.messageStarted`, `.messageCompleted`, `.toolStarted` and `.toolCompleted` of the selected thread (`event.threadId == selectedThreadId`), decode `displayItem` once and hear it in `liveRows`. So it is heard before `applyToDetail` can return for a missing detail. `End` is `.ended` for the two completions, `.unfinished` when one of them carries `unfinished: true`, else `.open`.
- An `at` of `.max` means that the event has no sequence: hear it at `appliedSequence` with `unplaced: true`, which always writes. Never store `.max`: it would stand over every later read. Never pass `appliedSequence` without `unplaced`: it can equal the last read's position, and the rule would drop the row.
- **An item event that `isInSnapshot` is heard as any other, at its own sequence.** `apply` reads `inSnapshot` in three places, for what a snapshot lists: the thread's row, the connection, and a running turn. It lists no items, so `inSnapshot` must not reach `hear` or the row write. A repair's held events are judged by the read of the open thread that follows its lists: heard before that read lands, they are covered by it; applied after, `hear` is false.
- Hand the decoded item and what `hear` said on to `applyToDetail`, which decodes nothing twice. When `hear` is false, skip only `current.upsert(item)`. Everything else there still runs: `inUse.liveTextCut()`, `streams.complete`, announcements, `readHistoryIfATurnEnded`. `noteUnfinished(item, event)` goes.
- A thread whose detail is still shown while another is being opened is not the selected one. Its items are decoded and written as today, and not heard. Items of a thread that is neither are not decoded.
- Turn events do not change: `newest(_:of:)`, `noteTurns`, `note(.turn(_:threadId:), at:)`, `activeTurns` and `stopStates` stay as they are.
- `selectedThreadId`'s `didSet` sets `liveRows = LiveRows()` where it clears `unfinishedItems` today.
- Correct `apply`'s comment: without a sequence an event is newer than every snapshot's rows, as before, but an item is heard at `appliedSequence`, and the next read decides.

- [ ] **Step 4: Use `LiveRows` in `upToDate(_:asked:)`**

`ThreadReadOut` gets `let askedAt: Int`, which `beginThreadRead(of:)` fills from `appliedSequence`, and loses `items`. All three paths already call `beginThreadRead` before their request (`loadDetail`: before `prepared?.activate` too).

`upToDate(_:asked:)` then reads as below. The turns loop and its two lines on the thread's row are today's, unchanged; the loop over `items` and its sort go. Uncompiled:

```swift
/// A read's own place in this stream: nil when it does not say, or says another stream's.
private func position(of read: ThreadRead.Result) -> Int? {
  guard let position = read.position, position.epoch == streamEpoch else { return nil }
  return position.sequence
}

func upToDate(_ answer: ThreadRead.Result, asked ticket: Int) -> ThreadRead.Result {
  let out = threadReadsOut[ticket]
  var read = answer
  if let taken = position(of: answer), let shown = out?.shown, let later = position(of: shown), later > taken {
    read = shown
  }
  // … today's loop over `out?.turns`, unchanged …
  endThreadRead(ticket)
  noteTurns(read.turns, of: read.thread.id, answering: ticket)
  // Before any page is merged in: a read that gives way to this one is judged again with its own items.
  if let taken = position(of: read) {
    for (other, out) in threadReadsOut
    where out.threadId == read.thread.id && (out.shown.flatMap { position(of: $0) } ?? -1) < taken {
      threadReadsOut[other]?.shown = read
    }
  }
  guard read.thread.id == selectedThreadId else { return read }
  let place = position(of: read) ?? min(out?.askedAt ?? 0, appliedSequence)
  if let adopted = liveRows.adopt(read, at: place, over: loadedHistory?.items ?? []) {
    read.items = adopted.items
  } else if let detail, detail.thread.id == read.thread.id {
    read.items = detail.items
  }
  return read
}
```

- An older read has given way by the time it is adopted, so `adopt` answers nil only for a read with no position of this stream. Its items are then refused alone, and the shown detail's stay.
- Do not write the place into `read.position`: the callers give that to `note(.row(_:), at:)`, where nil means that the read says nothing of its place.
- Adopt a `reconcileThread` answer even when the thread's detail is not on screen yet. The open that is still out gives way to it.
- In the three paths, replace `transcriptItems(of: read)` with `read.items`. Nothing else in them moves: `inUse.readLanded(mark)` stays right before `detail` is set, and the turns, `activeTurns`, `keepStreams`, `followHistory` and `readHistoryIfATurnEnded` already read the merged `read`.
- In `reconcileThread`, take `let client = self.client` before the request, and add `self.client === client` to the guard after it, as the other two have.
- `refetch` still calls `upToDate` for no peek.
- Correct the header comment of `WorkspaceModel+ThreadReads.swift` and the doc comment of `upToDate(_:asked:)`: items are `LiveRows`' to judge.

- [ ] **Step 5: Pages by the time of asking**

- `startHistory` takes `let askedAt = appliedSequence` before its task starts, and passes it to `hold`, which stores it with each of the page's items. A read of several pages has the one `askedAt`. `hold`'s own merging of pages is unchanged, now over `LiveRows.Page`, so `merged` and `newestHeld` read `item.id` and `item.sequence`.
- `hold` ends with `patchItems(of: threadId) { _ in liveRows.over(items) }`. The `copies` comparison goes.
- Correct the comment over `projectRequests`: a read reaches it with its turns and items already settled by `upToDate(_:asked:)`; what it must not do is restore settled request cards.
- `InUseCountTests.aReadAnItemOvertookIsCounted` has a comment on what the read does "today". Correct that comment and nothing else there.

- [ ] **Step 6: Run to see them pass**

Run: `./Scripts/test-swift.sh --filter 'RequestAnswerTests|LiveRowsTests|AttentionModelTests|InUseCountTests|WorkspaceModelTests|TurnEndGuardTests|EventGapTests|LinkReconnectTests|HostPresenceTests|SendStateTests|OwnSendTests|ThreadTabsModelTests|NeighbourDetailsTests'`, then `./Scripts/test-swift.sh --filter 'MirrorModelTests'`
Expected: PASS. These must pass **unchanged**: `theMacsCopyEndsAMessageThatWasCutShort`, the tests from `theNewestPageIsReadAgainWhenTheMacReturns` to `anOlderPageWaitsForAReadAgain`, `aThreadServedAgainGoesBackToTheMirror`, `aReadThatPredatesTheRunningTurnKeepsItsStream`, D-436's `aReadNewerThanWhatWasHeardWins` and `aLateEventDoesNotUndoATurnsEnd`, D-439's `aLateReadKeepsAMessageThatCompleted`, `aReadTakenAfterAMessageWasSaidWins` and `anOlderReadDoesNotTakeAMessageANewerOneBrought`, and all of `EventGapTests`.

Run: `grep -rn "unfinishedItems\|noteUnfinished\|noteItem(of\|transcriptItems(of\|withKnownIssue(\"A3\")" Sources Tests`
Expected: nothing.

- [ ] **Step 7: Lint and commit**

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "Judge a thread's items by when they were heard, against reads and pages"
```

---

### Task 6: A new stream, and the count of stale reads

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`connect`), `Sources/WorkspaceUI/WorkspaceModel+ThreadReads.swift` (`upToDate(_:asked:)`), `Sources/WorkspaceUI/WorkspaceModel+History.swift` (`startHistory`), `Sources/WorkspaceUI/InUse/InUseReport.swift` (one comment)
- Test: `Tests/WorkspaceUITests/LinkReconnectTests.swift`, `Tests/WorkspaceUITests/RequestAnswerTests.swift`

**Interfaces:**
- Consumes: `TransportQueue` (in `LinkReconnectTests.swift`), `TestClock`; `placed`, `running`, `ended`, `tool` and `itemEvent` of Task 5's tests; step 3's `InUseRecorder.readMerged(refused: Bool)` and `model.inUse.faults.staleReadsRefused: Int?`, nil until the first call. Nothing calls `readMerged` yet.
- Produces: `staleReadsRefused` measured, by read and not by row. A row that stood can be an item or a turn. Diagnostics then shows a number by itself.

- [ ] **Step 1: Write the failing reconnect tests**

In `LinkReconnectTests`. Uncompiled:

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

Where Task 5 sets `streamEpoch` and `appliedSequence` from the hello, under the same check: `liveRows = LiveRows()`, and every held page's `askedAt` becomes 0. In `startHistory`'s task, a page answered by a client that is no longer `self.client` is held with `askedAt` 0. `connect()` already clears `heardForSnapshots` for the same reason, earlier, where it sets `self.client`; leave that there.

- [ ] **Step 4: Run to see it pass**

Expected: PASS, both cases.

- [ ] **Step 5: Write the failing count test**

In `RequestAnswerTests`. The refused read must be out while the newer one is shown: a coordinator's positions only rise, so one asked for later is never the older. Uncompiled:

```swift
/// Reads, not rows: one refused whole is one, and one in which any number of newer rows stood is one.
@Test func aStaleReadIsCountedOnce() async throws {
  let transport = ScriptedTransport()
  let model = try await opened(transport, items: [tool(ended: false)])
  let old = ThreadRead.Result(thread: thread, turns: [running], items: [tool(ended: false)], requests: [])
  let new = ThreadRead.Result(thread: thread, turns: [ended], items: [tool(ended: true)], requests: [])
  // The open merged one read and refused nothing: measured, and 0.
  #expect(model.inUse.faults.staleReadsRefused == 0)
  func reconcile() -> Task<Void, Never> { Task { await model.reconcileThread(id: "th") } }

  // Taken, with two newer rows kept: an item and a turn.
  transport.script(.threadReconcile, [.hold])
  let first = reconcile()
  try await waitUntil("the first is out") { transport.heldCount(.threadReconcile) == 1 }
  transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))  // 1
  transport.emit(PhoneFixture.turnEvent(.turnFinished, ended))  // 2
  try await waitUntil("both ends") {
    model.activeTurns["th"] == nil && model.detail?.items == [tool(ended: true)]
  }
  #expect(transport.release(.threadReconcile, with: try placed(old, 0)))
  await first.value
  #expect(model.detail?.items == [tool(ended: true)] && model.detail?.turns == [ended])
  #expect(model.inUse.faults.staleReadsRefused == 1)

  // Taken whole.
  transport.script(.threadReconcile, [try placed(new, 2), .hold, .hold])
  await model.reconcileThread(id: "th")
  #expect(model.inUse.faults.staleReadsRefused == 1)

  // Refused whole: a newer read is shown while it is out.
  let older = reconcile()
  try await waitUntil("the older is out") { transport.heldCount(.threadReconcile) == 1 }
  let newer = reconcile()
  try await waitUntil("the newer is out") { transport.heldCount(.threadReconcile) == 2 }
  #expect(transport.release(.threadReconcile, with: try placed(new, 3), newest: true))
  await newer.value
  #expect(model.inUse.faults.staleReadsRefused == 1)
  #expect(transport.release(.threadReconcile, with: try placed(old, 2)))
  await older.value
  #expect(model.detail?.items == [tool(ended: true)] && model.detail?.turns == [ended])
  #expect(model.inUse.faults.staleReadsRefused == 2)
  await model.disconnect()
}
```

- [ ] **Step 6: Run to see it fail, then count in `upToDate(_:asked:)`**

Run: `./Scripts/test-swift.sh --filter 'aStaleReadIsCountedOnce|InUse'`
Expected: FAIL, the count is nil. Then, at the end of `upToDate(_:asked:)` and nowhere else, past the guard for the selected thread, call `inUse.readMerged(refused:)` once. It is true when any of these holds, else false:

- the read gave way to `shown`;
- the turns loop put in a turn that the read lacks or holds differently (a heard turn equal to the read's is not one);
- `LiveRows.adopt` answered nil, or `keptNewer`.

Make no second counter. `inUse.readLanded(mark)` stays in the three paths, so a `reconcileThread` answer or a refresh that is merged while the thread's detail is not on screen yet counts here and not in `reads`. That is rare and accepted; the decision says so, and `Faults`' comment on `staleReadsRefused` gets half a line for it. Run again: PASS, `InUseCountTests` unchanged included.

- [ ] **Step 7: Lint and commit**

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "Start the numbers again on a new link, and count stale reads"
```

---

### Task 7: Decision, layout notes and the gate

**Files:**
- Create: `docs/decisions/D-NNN-items-go-by-when-they-were-heard.md`, `docs/verification/YYYY-MM-DD-items-go-by-when-they-were-heard.md`
- Modify: `AGENTS.md` (Layout), `docs/milestones.md`

- [ ] **Step 1: Write the decision**

Number it with `Scripts/docs-index.sh --next` when the pull request opens; `D-NNN` until then. It records:
- the rule for an item against a read, and the rule against a page, which uses the time of asking since a page's rows come from the Mac's database;
- that turns stay with D-436's rule by `updatedAt`, and why: on the phone a turn's event can come after the synced row that overtook it;
- the other "Decisions made here" above, as far as a reader of the code needs them;
- that `staleReadsRefused` (D-437) is measured from now on, what it counts, and the one case in which a read counts there and not in `reads`;
- **amends D-439's "Not covered"**: an item event that comes after a read which holds it no longer writes its row, and a page now has a place, the time of asking. It amends the same line in **D-441's** known limits;
- **amends D-426** in one respect: how the phone lays its pages under live items;
- D-031, D-252, D-253, D-306, D-308 and D-436 stand, and so do D-439's position and D-441's hold and `isInSnapshot`. Do not repeat the contract of `position` or how it is sampled: D-439 records both;
- the known limits, as the spec's A3 lists them. Add one: a thread left and opened again while its first read is out can briefly show an older item, until the second read lands.

- [ ] **Step 2: Update `AGENTS.md` and `docs/milestones.md`**

In Layout, one bullet: `Sources/WorkspaceUI/LiveRows.swift` is the one rule for the open thread's items against a read (`adopt`) and against pages from the Mac (`over`), by the sequence each was heard at. Every read path goes through `upToDate(_:asked:)` (`WorkspaceModel+ThreadReads.swift`), which alone calls `adopt`, and never assigns a read's items itself. Turns are not in it: they go by `updatedAt` (D-436). In `docs/milestones.md`, a row beside "Late answers (D-439)" and "Event gaps (D-441)": implemented and fixture-tested.

`Scripts/ci_scope.py` needs no change: every file is in a directory it already maps.

- [ ] **Step 3: Run the whole gate**

```bash
./Scripts/test-swift.sh
swift format lint --strict --recursive Sources Tests Apps Package.swift
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'
Scripts/docs-index.sh --check
git diff --stat 867cd6bc -- Hub Tests/Fixtures Sources/WorkspaceProtocol Sources/Coordinator Sources/WorkspaceMirror
```

Expected: tests and builds pass, lint and the index check are silent, and the last command prints nothing. (If main is merged into the branch meanwhile, compare with the merge base instead.)

- [ ] **Step 4: Write the gate record and commit**

The record says what was run and its result, which faults Task 1 reproduced and on which paths, whether Task 3's test noticed the position taken after the rows, and that nothing was timed or used by hand unless it was. It says too that the two Mac faults need a read without a position, which neither transport sends today; the page's fault and the covered event do not.

```bash
git add AGENTS.md docs
git commit -m "Record that items go by when they were heard"
```

## Self-review

- **Coverage:** design 1 is D-439's, with Task 3's two tests; 2 is Task 2, for items, and D-436's rule for turns; 3 is Tasks 5 and 6; 4 is held by the Global Constraints and the gate's last command. Every test the spec names is here or has its counterpart in D-436 or D-439 (`AttentionModelTests`, `MirrorTransportTests`, `SessionTests`, `EventLogTests`). `staleReadsRefused` follows the ruling that it counts reads.
- **Not covered, by design:** the connections of an older `events.snapshot` outside a repair (D-441's known limit), text deltas during an open, and a read's thread row against `thread.updated` (D-439's "Not covered").
