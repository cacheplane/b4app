# Transcript Signposts Implementation Plan (Order step 8, B2)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A recording of either app in Instruments shows when a thread opens, is read, takes an event, is projected, draws its card and reveals text, with sizes and no content.

**Architecture:** One file, `TranscriptSignposts.swift`, holds the app's only `OSSignposter` behind a wrapper that has no parameter a text could go in. The model, the reveal and two views call it around work that already happens; the pure rules and the parser are not touched. A DEBUG-only task-local probe lets tests see the marks.

**Tech Stack:** Swift 6, SwiftUI, `os` (`OSSignposter`), Swift Testing, `xcrun xctrace` for the check by hand.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`, section B item 5 ("Signposts") and "Where the sections disagree, this holds". `UI/` is `Sources/WorkspaceUI/`, `UT/` is `Tests/WorkspaceUITests/`.

**Depends on:** step 2 (`SourceScan`, for the source checks). It is step 8, so branch `blove/transcript-signposts` from a freshly fetched `origin/main` after steps 1 to 7. One branch, one pull request.

## Global Constraints

- `OSSignposter(subsystem: "com.cacheplane.b4app", category: "transcript")`, both platforms, Release included.
- The wrapper accepts only a `StaticString` name, `Int` values and an `EventKind`. No ids, titles or paths.
- Call it from views and the model, never inside `DenseTranscript.entries`, `WorkCard` or `StreamingMarkdown`. `StreamingMarkdown` stays Foundation-only.
- Exactly these names: `open`, `read`, `apply`, `project`, `card`, `reveal`, and the event `turn-ended`.
- No behaviour changes: no write to `detail`, await, or return moves. No speed is claimed, and no test reads a clock.
- Nothing is sent or stored by the app; README line 3, "There is no telemetry.", stays as it is.
- Tests: `./Scripts/test-swift.sh --filter '...'`, one run at a time. Fixtures and fake runtimes only.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Stage files by name. Trailer: `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.

## The marks

Anchors are `3dd6359d`, all checked there. Steps 4 to 6 edit `WorkspaceModel.swift` and `TranscriptView.swift` first, so **find each place by the statement, not the line**.

| Name | Where at HEAD | Begins | Ends | Values at the end |
|---|---|---|---|---|
| `open` | `WorkspaceModel.loadDetail`, 1622 | after `guard let client` | right after `detail = next` (1695) | items published |
| `read` | the `client.request(ThreadRead.self, …)` at 1644 (`loadDetail`) and 2222 (`refetch`) | before the request | when it answers | items in the answer |
| `apply` | `applyToDetail`, 2830, not for `.messageDelta` | after the guard for the open thread; carries the event kind | when the function returns | none |
| `project` | `TranscriptContent.window`, `TranscriptView.swift:446` | before `entries` | after the cut | items, then entries |
| `card` | `WorkCard.of` in `ThreadCardView.body`, `ThreadCardView.swift:47` | before | after | rows; 0 with no card |
| `reveal` | `MessageStream.reveal(upTo:)`, `MessageStream.swift:119` | after its guard | after `onReveal` | UTF-8 bytes revealed |
| `turn-ended` | beside `streams.turnFinished()` at 2857, for `.turnFinished` only | an event | | none |

Calls the spec leaves open, made here:

- **An interval that did not finish ends with no value.** A superseded open, a refused read and a deleted thread all leave early. An interval left open would run to the end of the recording.
- **`entries` in `project` is every entry built, before the window is cut.** That is the work the mark is around.
- **Not marked:** a peek (2220), `reconcileThread`'s read, pages of `thread.history`, the card `SidebarErrorBanner` builds, `TranscriptView.reveal`'s projection, and a final text that replaces the received one (`MessageStream.replace`). The spec names none of them.
- **`loadDetail` also refreshes the open thread**, so an `open` is not always a press. The spec's F3 spans tell those apart; these marks do not.

## Review Focus

1. The reader opens a second thread before the first has loaded: both `open` intervals end, and only the second has a value. Task 2.
2. The read fails or the link drops mid-open: `read` and `open` still end. Task 2.
3. A long reply streams: no `apply` for each token, so the recording is not flooded. Task 2.
4. A thread at rest is reread, or one turn ends while another runs: no false `turn-ended`. Task 2.
5. Someone later adds a title or path to a mark, or a second signposter elsewhere: a test fails. Tasks 1 and 3.

---

### Task 1: The wrapper

**Files:**
- Create: `Sources/WorkspaceUI/TranscriptSignposts.swift`
- Create: `Tests/WorkspaceUITests/TranscriptSignpostsTests.swift`
- Modify: `Tests/WorkspaceUITests/GlyphTests.swift` (beside `noSymbolIsNamedOutsideGlyph`)

**Interfaces:**
- Consumes: `EventKind` (`WorkspaceProtocol/Events.swift`); step 2's `SourceScan.code(in:)`, which gives each file by its path from the root with its comment lines emptied.
- Produces, for Tasks 2 and 3 (main actor, as all of `WorkspaceUI` is by default):

```swift
enum TranscriptSignposts {
  static func begin(_ name: StaticString, _ kind: EventKind? = nil) -> Interval
  static func event(_ name: StaticString)

  final class Interval {
    /// Only the first call counts, so a `defer` can end what an early return left.
    func end(_ first: Int? = nil, _ second: Int? = nil)
  }

  #if DEBUG
    final class Probe {
      struct Mark: Equatable {
        enum Phase { case began, ended, event }
        var phase: Phase
        var name: String
        var kind: EventKind? = nil
        var values: [Int] = []
      }
      private(set) var marks: [Mark]
    }
    @TaskLocal static var probe: Probe?
  #endif
}
```

- [ ] **Step 1: Write the failing source check** in `GlyphTests`. It reads the sources through `SourceScan`; do not write a second scanner.

```swift
/// The Swift files of `Sources` and `Apps` that name one of `words` outside a comment line.
private func files(naming words: [String]) throws -> Set<String> {
  var files: Set<String> = []
  for directory in ["Sources", "Apps"] {
    for (path, text) in try SourceScan.code(in: directory)
    where words.contains(where: { text.contains($0) }) { files.insert(path) }
  }
  return files
}

/// The transcript's marks go through a wrapper that no text can be passed to.
@Test func theSignposterIsInOneFile() throws {
  #expect(try files(naming: ["OSSignposter", "os_signpost"]) == ["Sources/WorkspaceUI/TranscriptSignposts.swift"])
}
```

- [ ] **Step 2: Run it.** `./Scripts/test-swift.sh --filter 'GlyphTests/theSignposterIsInOneFile'`. Expected: FAIL, the set is empty.

- [ ] **Step 3: Write the wrapper's tests** in the new file. The suite is `@MainActor`, and the file's tests are inside `#if DEBUG`.

```swift
@Suite @MainActor struct TranscriptSignpostsTests {
  typealias Mark = TranscriptSignposts.Probe.Mark

  @Test func anIntervalEndsOnceWithItsValues() {
    let probe = TranscriptSignposts.Probe()
    TranscriptSignposts.$probe.withValue(probe) {
      let interval = TranscriptSignposts.begin("apply", .toolStarted)
      interval.end(3, 40)
      interval.end()
      TranscriptSignposts.event("turn-ended")
    }
    #expect(
      probe.marks == [
        Mark(phase: .began, name: "apply", kind: .toolStarted),
        Mark(phase: .ended, name: "apply", values: [3, 40]),
        Mark(phase: .event, name: "turn-ended"),
      ])
  }

  /// Marks made outside a probe reach the system alone.
  @Test func aProbeHearsOnlyItsOwnTest() {
    let probe = TranscriptSignposts.Probe()
    TranscriptSignposts.begin("card").end(1)
    #expect(probe.marks.isEmpty)
  }

  /// Nothing the wrapper takes can hold a text.
  @Test func theWrapperTakesNoText() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/WorkspaceUI/TranscriptSignposts.swift")
    let signatures = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
      .filter { $0.contains("func ") || $0.contains("init(") }
    #expect(signatures.count >= 3)
    for line in signatures { #expect(!line.contains(/\bString\b|\bAny\b|JSONValue/), "\(line)") }
  }
}
```

  Run `./Scripts/test-swift.sh --filter 'TranscriptSignpostsTests'`. Expected: the build FAILS, no `TranscriptSignposts` in scope.

- [ ] **Step 4: Implement `TranscriptSignposts`** to the interface above, with `import os`. Decisions:
  - Each interval takes `makeSignpostID()`, so overlapping `open`s and `read`s pair correctly.
  - `Interval` keeps the name and an optional `OSSignpostIntervalState`, set to nil by the first `end`.
  - The begin message is `"\(kind.rawValue, privacy: .public)"`, or none. The end message is the values, each `privacy: .public`, separated by a space, or none.
  - The probe is a task local, not a shared list, so suites that run in parallel cannot hear each other. Its writes are inside `#if DEBUG`; the signposts are not. A probe is needed because the system keeps no signpost that nobody is recording: `OSLogStore(scope: .currentProcessIdentifier)` returned none in a scratch program on this Mac. In that program a task local was also read inside a hosted view's `body` during `layoutSubtreeIfNeeded()`, and by a `Task` begun under it.
  - The file's comment says what the marks are not: `project` does not contain layout, and `reveal` is not a drawn frame.

- [ ] **Step 5: Run.** `./Scripts/test-swift.sh --filter 'GlyphTests|TranscriptSignpostsTests'`. Expected: PASS.

- [ ] **Step 6: Commit.** `feat: one signposter for the transcript, with no place for text`

### Task 2: The model's marks: `open`, `read`, `apply`, `turn-ended`

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`loadDetail`, `refetch`, `applyToDetail`)
- Test: `Tests/WorkspaceUITests/TranscriptSignpostsTests.swift`

**Interfaces:**
- Consumes: Task 1's `begin`, `event`, `Interval.end`, `Probe`. Test helpers at HEAD: `ScriptedTransport` (`script`, `heldCount`, `release`, `setRead`, `recorded`), `Phone.macModel(_:threads:connections:)`, `PhoneFixture.thread(_:owner:)`, `CardFixture` (`working`, `turn`, `ended`, `numbered`), `waitUntil`, `AdapterEvent.threadUpdated`.
- From earlier steps, to live beside and not to change: A3's `upToDate(_:asked:)` in both reads, and the `at:` and `inSnapshot:` of `apply`; A2's held events. An event A3 finds covered by a read still reaches `applyToDetail`, so it is still marked.
- Produces: the marks `open`, `read`, `apply`, `turn-ended`.

- [ ] **Step 1: Write the failing tests.** Helpers in the suite:

```swift
typealias F = CardFixture

/// On a signed-in connection the scripted Mac has, so the card has no trouble to show.
private func thread(_ id: String) -> ConversationThread {
  var thread = PhoneFixture.thread(id, owner: nil)
  thread.connectionId = "claude-1"
  return thread
}

/// Two threads: `t1` with a turn at work, `t2` empty. Neither is open yet.
private func model(
  _ transport: ScriptedTransport, turns: [Turn] = [F.turn()]
) async throws -> WorkspaceModel {
  let threads = [thread("t1"), thread("t2")]
  let connections = Phone.macConnections.map { connection in
    var connection = connection
    connection.authStatus = .authenticated
    return connection
  }
  let model = try await Phone.macModel(transport, threads: threads, connections: connections)
  model.refetchDelay = .seconds(60)
  transport.setRead(read(threads[0], turns: turns, items: F.numbered(F.working)))
  transport.setRead(read(threads[1]))
  return model
}

private func read(
  _ thread: ConversationThread, turns: [Turn] = [], items: [DisplayItem] = []
) -> ThreadRead.Result {
  ThreadRead.Result(thread: thread, turns: turns, items: items, requests: [])
}

private func event(
  _ kind: EventKind, turn: Turn? = nil, item: DisplayItem? = nil, delta: String? = nil
) throws -> AdapterEvent {
  var payload: [String: JSONValue] = [:]
  if let turn { payload["turn"] = try JSONValue(encoding: turn) }
  if let item { payload["displayItem"] = try JSONValue(encoding: item) }
  if let delta { payload["delta"] = .string(delta) }
  return AdapterEvent(
    kind: kind, connectionId: "claude-1", threadId: "t1", turnId: turn?.id,
    nativeIds: delta == nil ? [:] : ["itemId": "n-live"], payload: .object(payload))
}

private func ends(_ name: String, in probe: TranscriptSignposts.Probe) -> [[Int]] {
  probe.marks.filter { $0.phase == .ended && $0.name == name }.map(\.values)
}

private func count(_ phase: Mark.Phase, _ name: String, in probe: TranscriptSignposts.Probe) -> Int {
  probe.marks.count { $0.phase == phase && $0.name == name }
}
```

Tests:

```swift
@Test func openingAThreadMarksTheOpenAndTheReadInIt() async throws {
  let model = try await model(ScriptedTransport())
  let probe = TranscriptSignposts.Probe()
  await TranscriptSignposts.$probe.withValue(probe) { await model.openThread(id: "t1") }
  let items = F.working.count
  #expect(
    probe.marks == [
      Mark(phase: .began, name: "open"), Mark(phase: .began, name: "read"),
      Mark(phase: .ended, name: "read", values: [items]),
      Mark(phase: .ended, name: "open", values: [items]),
    ])
  await model.disconnect()
}

@Test func aReadThatFailsEndsBothWithNoValue() async throws {
  let transport = ScriptedTransport()
  let model = try await model(transport)
  transport.script(.threadRead, [.failure(WorkspaceError(.internalError, "No."))])
  let probe = TranscriptSignposts.Probe()
  await TranscriptSignposts.$probe.withValue(probe) { await model.openThread(id: "t1") }
  #expect(ends("read", in: probe) == [[]] && ends("open", in: probe) == [[]])
  await model.disconnect()
}

@Test func anOpenOvertakenByAnotherStillEnds() async throws {
  let transport = ScriptedTransport()
  let model = try await model(transport)
  transport.script(.threadRead, [.hold])
  let late = try JSONValue(encoding: read(thread("t1"), items: F.numbered(F.working)))
  let probe = TranscriptSignposts.Probe()
  try await TranscriptSignposts.$probe.withValue(probe) {
    let first = Task { await model.openThread(id: "t1") }
    try await waitUntil("the first read") { transport.heldCount(.threadRead) == 1 }
    await model.openThread(id: "t2")
    #expect(transport.release(.threadRead, with: .result(late)))
    await first.value
  }
  #expect(model.detail?.thread.id == "t2")
  #expect(count(.began, "open", in: probe) == 2)
  #expect(ends("open", in: probe) == [[0], []])  // t2 is published first; t1 never is
  await model.disconnect()
}

@Test func aRereadOfTheOpenThreadIsMarkedAndAPeekIsNot() async throws {
  let transport = ScriptedTransport()
  // At rest, so the reread calls `streams.turnFinished()`, which is no turn's end.
  let model = try await model(transport, turns: [F.ended()])
  await model.openThread(id: "t1")
  model.refetchDelay = .zero
  for (id, expected) in [("t1", [[F.working.count]]), ("t2", [])] {
    let reads = transport.recorded(.threadRead).count
    let probe = TranscriptSignposts.Probe()
    try await TranscriptSignposts.$probe.withValue(probe) {
      model.apply(try .threadUpdated(thread(id)))
      await model.refetchTasks[id]?.value
    }
    #expect(transport.recorded(.threadRead).count == reads + 1)
    #expect(ends("read", in: probe) == expected)
    #expect(count(.began, "open", in: probe) == 0)
    #expect(count(.event, "turn-ended", in: probe) == 0)
  }
  await model.disconnect()
}

@Test func everyEventOfTheOpenThreadButATokenIsMarkedWithItsKind() async throws {
  let model = try await model(ScriptedTransport())
  await model.openThread(id: "t1")
  let probe = TranscriptSignposts.Probe()
  try TranscriptSignposts.$probe.withValue(probe) {
    for index in 0..<50 { model.apply(try event(.messageDelta, delta: "word\(index) ")) }
    #expect(count(.began, "apply", in: probe) == 0)
    model.apply(try event(.toolStarted, item: F.runs("c9", status: "inProgress")))
  }
  #expect(
    probe.marks.filter { $0.name == "apply" } == [
      Mark(phase: .began, name: "apply", kind: .toolStarted), Mark(phase: .ended, name: "apply"),
    ])
  #expect(model.detail?.items.contains { $0.id == "c9" } == true)
  await model.disconnect()
}

@Test func onlyATurnsOwnEndIsMarkedAsOne() async throws {
  func marks(_ turns: [Turn], _ made: AdapterEvent) async throws -> Int {
    let model = try await model(ScriptedTransport(), turns: turns)
    await model.openThread(id: "t1")
    let probe = TranscriptSignposts.Probe()
    TranscriptSignposts.$probe.withValue(probe) { model.apply(made) }
    #expect(ends("apply", in: probe) == [[]])
    await model.disconnect()
    return count(.event, "turn-ended", in: probe)
  }
  #expect(try await marks([F.turn()], event(.turnFinished, turn: F.ended())) == 1)
  // Its `turn.finished` was lost: another event says it is over.
  #expect(try await marks([F.turn()], event(.turnStateChanged, turn: F.ended())) == 0)
  // Another turn is still at work.
  #expect(try await marks([F.turn(), F.turn("t2")], event(.turnFinished, turn: F.ended())) == 0)
}
```

- [ ] **Step 2: Run.** `./Scripts/test-swift.sh --filter 'TranscriptSignpostsTests'`. Expected: the six new tests FAIL with no marks recorded; Task 1's pass.

- [ ] **Step 3: Mark `loadDetail`.** Begin `open` after `guard let client`, with a `defer` that ends it with no value. Call `end(next.items.count)` on the line after `detail = next`. In the branch that sends the request (not the prepared one), begin `read`, `defer` its bare end inside that branch, and end it with `read.items.count` once answered.

- [ ] **Step 4: Mark `refetch`** the same way, in the branch that is not a peek.

- [ ] **Step 5: Mark `applyToDetail`.** After the guard on `detail`, begin `apply` with `event.kind` unless it is `.messageDelta`, and end it in a `defer`. Where `streams.turnFinished()` is called for turn events, make the event `turn-ended` first, only if `event.kind == .turnFinished`.

- [ ] **Step 6: Run.** `./Scripts/test-swift.sh --filter 'TranscriptSignpostsTests|AttentionModelTests|MessageStreamStoreTests|MirrorModelTests|ThreadOpenRequestTests'`. Expected: PASS.

- [ ] **Step 7: Commit.** `feat: mark a thread's open, reads and events`

### Task 3: The drawing's marks: `reveal`, `project`, `card`

**Files:**
- Modify: `Sources/WorkspaceUI/Streaming/MessageStream.swift` (`reveal(upTo:)`)
- Modify: `Sources/WorkspaceUI/TranscriptView.swift` (`TranscriptContent.window(_:)`)
- Modify: `Sources/WorkspaceUI/ThreadCard/ThreadCardView.swift` (`body`)
- Test: `Tests/WorkspaceUITests/TranscriptSignpostsTests.swift`, `Tests/WorkspaceUITests/GlyphTests.swift`

**Interfaces:**
- Consumes: Task 1's wrapper; Task 2's test helpers; `HostedScreen` and its synchronous `layout(_:until:)`; `ManualTicker`. After step 4 (A1), `TranscriptContent.window(_:)` cuts with `folds.draw(_:)` instead of `DenseTranscript.window(_:shown:)`: the mark goes around whichever is there.
- Produces: `reveal`, which B3's hand trace reads main-thread CPU between; `project`; `card`. Step 9 (C 9, `ThreadOrder`) keeps `project` and `card` around the same two calls. Step 10 (C 10a) keeps one `reveal` mark for one reveal, however many beats it covers.

- [ ] **Step 1: Write the failing tests.**

```swift
@Test func aRevealIsMarkedWithTheBytesItShowed() {
  let ticker = ManualTicker()
  let stream = MessageStream(pacing: .paced, ticker: ticker)
  let probe = TranscriptSignposts.Probe()
  TranscriptSignposts.$probe.withValue(probe) {
    stream.append(String(repeating: "é", count: 120))
    #expect(probe.marks.isEmpty)  // nothing has been shown yet
    ticker.fire()
  }
  #expect(ends("reveal", in: probe) == [[20]])  // ten characters of two bytes
}

@Test func aProjectionIsMarkedWithItsItemsAndEveryEntryItBuilt() throws {
  let turns = (1...20).map { F.ended(.completed, "t\($0)") }
  let items = turns.flatMap { [F.user("u-\($0.id)", turn: $0.id), F.says("a-\($0.id)", turn: $0.id)] }
  let detail = F.detail(turns, items)
  let built = DenseTranscript.entries(items: detail.items, turns: detail.turns, open: []).count
  try #require(built > 12)
  let probe = TranscriptSignposts.Probe()
  let screen = try TranscriptSignposts.$probe.withValue(probe) {
    let screen = HostedScreen(
      TranscriptView(
        detail: detail, streams: MessageStreamStore(), folds: TranscriptFolds(initialRows: 12)),
      size: CGSize(width: 720, height: 480))
    try screen.layout("the transcript") { !ends("project", in: probe).isEmpty }
    return screen
  }
  defer { screen.close() }
  #expect(ends("project", in: probe).first == [40, built])
}

@Test func theCardIsMarkedWithItsRows() async throws {
  let model = try await model(ScriptedTransport())
  await model.openThread(id: "t1")
  let working = try #require(model.detail)
  let rows = try #require(WorkCard.of(working, asking: model.asking(in: working.thread))).rows.count
  var atRest = working
  (atRest.turns, atRest.items) = ([], [])
  try #require(WorkCard.of(atRest, asking: model.asking(in: atRest.thread)) == nil)
  for (detail, expected) in [(working, rows), (atRest, 0)] {
    let probe = TranscriptSignposts.Probe()
    let screen = try TranscriptSignposts.$probe.withValue(probe) {
      let screen = HostedScreen(
        ThreadCardView(model: model, detail: detail), size: CGSize(width: 720, height: 480))
      try screen.layout("the card") { !ends("card", in: probe).isEmpty }
      return screen
    }
    #expect(ends("card", in: probe).first == [expected])
    screen.close()
  }
  await model.disconnect()
}
```

Beside `theSignposterIsInOneFile`, with Task 1's `files(naming:)`:

```swift
/// The pure rules and the parser are timed from outside.
@Test func onlyTheModelTheRevealAndTwoViewsMakeMarks() throws {
  // The wrapper may name itself.
  let callers = try files(naming: ["TranscriptSignposts."])
    .subtracting(["Sources/WorkspaceUI/TranscriptSignposts.swift"])
  #expect(
    callers == [
      "Sources/WorkspaceUI/WorkspaceModel.swift", "Sources/WorkspaceUI/Streaming/MessageStream.swift",
      "Sources/WorkspaceUI/TranscriptView.swift", "Sources/WorkspaceUI/ThreadCard/ThreadCardView.swift",
    ])
}
```

The hosted tests read the first mark: it is made as the test's own screen is first laid out. A later turn of the run loop could draw another suite's window under the same probe.

- [ ] **Step 2: Run.** `./Scripts/test-swift.sh --filter 'TranscriptSignpostsTests|GlyphTests'`. Expected: the reveal test and the source check FAIL on their assertions; the two hosted tests FAIL as `layout` times out after 30 s.

- [ ] **Step 3: Mark `MessageStream.reveal(upTo:)`** after its guard, ended after `onReveal?()` with `end` less the old `revealed`.

- [ ] **Step 4: Mark `TranscriptContent.window(_:)`** around both the entries and the cut, ended with `detail.items.count` and the number of entries before the cut.

- [ ] **Step 5: Mark the card.** Add `private func card(asking: WorkCard.Asking) -> WorkCard?` to `ThreadCardView`, holding the `WorkCard.of` call `body` makes today, unchanged, inside the mark; end it with `rows.count`, or 0 for nil. `body` calls it once. A `ViewBuilder` cannot hold the statement pair itself.

- [ ] **Step 6: Run.** `./Scripts/test-swift.sh --filter 'TranscriptSignpostsTests|GlyphTests|MessageStreamTests|MarkdownViewTests|DenseTranscriptViewTests'`, then `./Scripts/test-swift.sh --filter 'ThreadCardViewTests'` by itself. Expected: PASS, with `aTokenDoesNotRerunTheGrouping` unchanged.

- [ ] **Step 7: Commit.** `feat: mark the reveal, the projection and the card`

### Task 4: Both platforms, a real recording, and the record

**Files:**
- Create: `docs/decisions/D-NNN-transcript-signposts.md`, `docs/verification/YYYY-MM-DD-transcript-signposts.md` (the day it is run)
- Modify: `AGENTS.md` (Layout, the `Sources/StreamingMarkdown` bullet), `docs/milestones.md`

**Interfaces:**
- Consumes: every mark.
- Produces: the recording commands B3's hand trace starts from.

- [ ] **Step 1: Build what ships.** The tests are Debug, so a call left inside `#if DEBUG`, or a probe outside it, shows only here.
  - `swift build -c release --target WorkspaceUI`. Expected: succeeds with no new warning.
  - `./Scripts/generate-project.sh && xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'`. Expected: BUILD SUCCEEDED.

- [ ] **Step 2: See the marks in a recording,** without taking the screen or touching the owner's app. Start the first command, then the second in another shell while it records:

```bash
xcrun xctrace record --template Logging --all-processes --time-limit 60s --no-prompt --output "$TMPDIR/signposts.trace"
```
```bash
./Scripts/test-swift.sh --filter 'TranscriptSignpostsTests'
```
```bash
xcrun xctrace export --input "$TMPDIR/signposts.trace" --xpath '/trace-toc/run/data/table[@schema="os-signpost"]' > "$TMPDIR/signposts.xml"
```

  Expected: rows for subsystem `com.cacheplane.b4app`, category `transcript`, with all seven names, and no thread id, title or message text in them. Build the tests before recording, so the run falls inside the 60 s. The template, the export and the `os-signpost` table were tried on this Mac with `--launch` and a scratch program; `--all-processes` was not: if it is refused or the table is empty, write in the gate record that the marks were not seen in a recording, and do not claim they were. Afterwards run `rm -rf "$TMPDIR/signposts.trace" "$TMPDIR/signposts.xml"`: they can hold paths and other apps' names.

- [ ] **Step 3: Write the decision.** Take the number with `Scripts/docs-index.sh --next` when the pull request opens. It says: one signposter in the shipped apps, Release included; the wrapper's three kinds of argument, and why (D-035: redaction is not proof); the table of marks and what is not marked; that nothing leaves the device or is stored by the app, so README line 3 stands; that the marks inform and never gate, extending step 1's "counts gate, time informs" decision (cite its number). The spec names no decision for this step to amend, so it amends none.

- [ ] **Step 4: Write the gate record**: the two builds, the test run, the recording's names and counts, and what was not done. Not done: a recording of the running Mac app or an iPhone, which waits for the owner's answer on when a trace may take the screen. No time from the recording is quoted.

- [ ] **Step 5: Update `AGENTS.md` and `docs/milestones.md`.** In the Layout bullet on the streaming text, one sentence: `TranscriptSignposts.swift` is the only `OSSignposter`; its names; it is called from the model, `MessageStream` and two views, never from a pure rule or the parser; and `GlyphTests` holds that. In milestones, one row: `implemented`, `fixture-tested`. `Scripts/ci_scope.py` needs no edit: `Sources/` and `Tests/WorkspaceUITests/` already select the Mac jobs, and the new suite falls in the ordinary batch.

- [ ] **Step 6: Check and commit.** `Scripts/docs-index.sh --check`, the format lint, then `./Scripts/test-swift.sh` once in full. Expected: all pass. Commit: `docs: record the transcript's signposts`
