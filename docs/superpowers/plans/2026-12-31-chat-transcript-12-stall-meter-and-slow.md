# Stall Meter, `/slow` and Spans Implementation Plan (Order step 12, F2 and F3)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Say where real use feels slow, on this device only: how long the main thread was kept from waiting, where the time of a thread's opening and of a turn went, and what the last minute held when the owner says "that felt slow".

**Architecture:** Two run loop observers feed a pure `StallRule`; its spans, and the stage times of each thread open and each sent turn, go to F1's `InUseRecorder`, which buckets them into `InUseReport` and keeps the last 60 s in memory. `/slow`, the Mac's palette and a button in Diagnostics freeze that minute into a `SlowMoment`. `InUseSection` draws it all through pure functions.

**Tech Stack:** Swift 6, SwiftUI, CoreFoundation run loop observers, Swift Testing. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`: the head through "Calls made", then section F: "Shared ground", F2, F3, "Not collected, on purpose", "README and decisions".

**Depends on:** step 3 (`2026-12-31-chat-transcript-03-fault-counters-and-diagnostics.md`) for everything in `Sources/WorkspaceUI/InUse/`. Also uses step 1 (`Phone.macModel(streams:)`, `RenderWork`) and step 2 (`SourceScan`, the privacy manifest test). Branch from a freshly fetched `origin/main` after steps 1 to 11.

**One branch, one pull request.** Section F speaks of F2 and F3 as two. The Order table and the project's plan rule make them one, and they need each other: the meter's phase `opening` is F3's open record, and F3's stage "settled" is the meter's second wait.

Line anchors are at `3dd6359d`, all read there. Steps 3 to 10 edit the same functions first, so **find each place by the statement, not the line**.

## Global Constraints

- Local only: nothing here sends anything. `README.md:3`, "There is no telemetry.", is not edited (spec default; owner's question still open).
- On in every flavour, `hosted` included (spec default; owner's question still open).
- The command is `/slow`, titled "That felt slow", with **no shortcut** (`/slow` is the spec's name; no shortcut is this plan's default; owner's question still open).
- The report holds numbers and closed enums, plus the binary's `UUID`. Never text, titles, model or tool names, paths, ids or a hash of one, or a clock time. Thread and turn ids are keys in memory only.
- Durations are whole microseconds. A stage not seen is nil, never 0. Unknown enum values decode as `.unknown`.
- Buckets end at 8, 16.7, 33, 50, 100, 250, 500 and 1,000 ms, then above. Size bands: up to 12, 50, 200, 1,000, more.
- Caps: 100 opens and 100 turns per build, 10 slow moments; oldest out first.
- The schema number stays 1: new fields decode as empty when absent.
- One preferences key, `inUse`, written at most once in 30 s, on Quit, on `.background`, and when a moment is kept. Never on a tick.
- Only the two app targets call `startStallMeter()`, never a test's model.
- `InUseRecorder` is not `@Observable`, and no transcript view reads it.
- Tests assert counts, states and lower bounds, never that something was fast. No wall-clock gate in CI.
- Stay off `systemUptime` and `mach_absolute_time`: either would need a privacy manifest entry (step 2's test).
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Trailer: `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.

## Rules the spec leaves open, settled here

| Rule | Decision |
|---|---|
| "Time beyond 16.7 ms" | The sum of each span's excess over 16.7 ms, not of whole spans |
| Which phase a span has | The one that holds at its end, first match: `opening` (an open record runs), `streaming` (the open thread's turn is `running`), `settling` (under 1.5 s since a turn of the open thread ended), `other` |
| `streaming` includes a turn's tool work | On purpose. Little beyond 16.7 ms in the wider set still closes the tick, table and paragraph items |
| Stage times | Microseconds since the press, not since the stage before: a turn's first event can precede its acceptance. The words show the waits between |
| "Settled" | The second wait of the main loop after the detail was published. The loop is woken for it, or an idle app would settle at the next mouse move |
| "First event" of a turn | The first message, tool or request event of that thread that is not the owner's own message. Turn-state events are the coordinator's, not the runtime's |
| Leaving the foreground | Mac: no window can be seen (`NSApplication.occlusionState`), or the Mac sleeps. iPhone: `.background`; `.inactive` is still seen, as in step 10 |
| A moment's size | At most 200 entries; the shortest stalls go first |
| What starts a write | A record, a fault or a stall over 16.7 ms. Shorter spans wait for the next write, or an idle app would write every 30 s for ever |

## Review Focus

1. The owner says "that felt slow" while the thread is still opening or the reply still streaming: the running record is in the moment as it stands, with no outcome. (Task 5, `aRunningOpenIsInTheMoment`)
2. No coordinator is running: `/slow` still keeps the moment. (Task 6, `slowWorksWithoutACoordinator`)
3. The Mac sleeps or the phone is put away mid-open: hours never reach a median. (Task 3, `anOpenLeftBehindIsInterrupted`; Task 7, `interruptedRecordsAreLeftOut`)
4. An app left open all day with nothing happening: no write every 30 s. (Task 5, `aQuietMainThreadStartsNoWrite`)
5. A stored report from step 3's build: its counts survive the update. (Task 1, `aReportFromBeforeTheMeterKeepsItsCounts`)

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceUI/InUse/InUseRecords.swift` (new) | The closed types: bands, phases, `Spread`, `StallSummary`, `OpenRecord`, `TurnRecord`, `SlowMoment` |
| `Sources/WorkspaceUI/InUse/InUseReport.swift` | Holds them, with the caps |
| `Sources/WorkspaceUI/InUse/StallRule.swift` (new) | The pure rule from loop activity to spans |
| `Sources/WorkspaceUI/InUse/MainThreadStalls.swift` (new) | The two observers |
| `Sources/WorkspaceUI/InUse/LastMinute.swift` (new) | The pure 60 s memory and how it becomes a `SlowMoment` |
| `Sources/WorkspaceUI/InUse/InUseRecorder.swift`, `InUseRecorder+Spans.swift` (new) | Gathering; the running opens and turns |
| `Sources/WorkspaceUI/InUse/InUseSection.swift` | The words and the button |
| `Sources/WorkspaceUI/WorkspaceModel.swift`, `SendState.swift`, `Streaming/MessageStreamStore.swift` | One-line calls where each stage happens |
| `Sources/WorkspaceUI/Palette/CommandCatalog.swift`, `SlashCommands.swift` | The command |
| `Apps/macOS/B4App/B4AppMac.swift`, `Apps/iOS/B4App/MirrorHost.swift` | Starting the meter; whether the app is seen |

---

### Task 1: The report's new records

**Files:**
- Create: `Sources/WorkspaceUI/InUse/InUseRecords.swift`
- Modify: `Sources/WorkspaceUI/InUse/InUseReport.swift`
- Test: `Tests/WorkspaceUITests/InUseReportTests.swift`

**Interfaces:**
- Consumes (step 3): `InUseReport` (`builds`, `load(from:)`, `encoded()`, `add(_:to:day:)`), `InUseReport.Build`, `InUseReport.Faults`, `BuildIdentity`; the test's `id(_:debug:)`, `keys` and `strays(in:keys:strings:)`.
- Produces, all `nonisolated`, `Codable`, `Equatable`, `Sendable`:

```swift
enum StallPhase: String, CaseIterable { case opening, streaming, settling, other, unknown
  static func of(isOpening: Bool, isStreaming: Bool, sinceTurnEnded: Duration?) -> StallPhase }
enum SizeBand: String, CaseIterable { case upTo12, upTo50, upTo200, upTo1000, more, unknown
  static func of(_ items: Int) -> SizeBand }
struct Spread { static let ends = [8_000, 16_700, 33_000, 50_000, 100_000, 250_000, 500_000, 1_000_000]
  static let frame = 16_700
  var counts: [Int]            // nine: one for each end, then above
  var total: Int; var beyond: Int
  init()
  mutating func add(_ microseconds: Int); mutating func add(_ other: Spread) }
struct StallSummary { var phase: StallPhase; var size: SizeBand; var wall = Spread(); var cpu = Spread() }

struct OpenRecord {
  enum Outcome: String { case settled, superseded, failed, unknown }
  enum Stage: CaseIterable { case draftSaved, read, draftRead, published, settled }   // not stored
  var size: SizeBand?; var prepared = false; var first = false
  var outcome: Outcome?; var interrupted = false
  var draftSaved, read, draftRead, published, settled: Int?     // since the press
  func wait(_ stage: Stage) -> Int?      // since the last earlier stage seen, or the press
}
struct TurnRecord {
  enum Kind: String { case codex, claude, b4, agentProtocol, unknown; init(_ kind: ConnectionKind) }
  enum Outcome: String { case completed, cancelled, failed, unknown; init(_ outcome: TurnOutcome) }
  enum Text: String { case delta, reread, none, unknown }
  var kind: Kind; var outcome: Outcome?; var text = Text.none
  var paced = false; var joined = false; var interrupted = false
  var accepted, firstEvent, firstDelta, firstShown, lastDelta, ended: Int?   // since the press
}
struct SlowMoment {
  static let maximumEntries = 200
  enum Fault: String { case gap, epochChange, repair, snapshotOvertaken, readOvertaken, staleRead, liveTextCut, unknown }
  struct Entry {
    enum Kind: String { case stall, phase, fault, open, turn, unknown }
    var kind: Kind; var before: Int      // microseconds before the command
    var phase: StallPhase?; var size: SizeBand?; var wall: Int?; var cpu: Int?
    var fault: Fault?; var open: OpenRecord?; var turn: TurnRecord?
  }
  var build: BuildIdentity; var day: Int; var entries: [Entry]     // oldest first
}
```

  On `InUseReport`: `var felt: [SlowMoment]`; on `Build`: `var stalls: [StallSummary]`, `var opens: [OpenRecord]`, `var turns: [TurnRecord]`; and

```swift
struct Gathered { var faults = Faults(); var stalls: [StallSummary] = []; var opens: [OpenRecord] = []
                  var turns: [TurnRecord] = []; var felt: [SlowMoment] = []; var isEmpty: Bool { get } }
mutating func add(_ gathered: Gathered, to id: BuildIdentity, day: Int)
static let maximumRecords = 100, maximumMoments = 10
```
  Step 3's `add(_ faults:to:day:)` stays and calls this one.

- [ ] **Step 1: Write the failing tests** in `InUseReportTests`

```swift
@Test func aSpanFallsInTheBucketItEndsIn() {
  var spread = Spread()
  for microseconds in [0, 8_000, 8_001, 16_700, 16_701, 1_000_000, 1_000_001] { spread.add(microseconds) }
  #expect(spread.counts == [2, 2, 1, 0, 0, 0, 0, 1, 1])
  #expect(spread.total == 2_049_403)
  #expect(spread.beyond == 1 + 983_300 + 983_301)
}

@Test func sizesAreBands() {
  #expect([0, 12, 13, 50, 51, 200, 201, 1_000, 1_001].map(SizeBand.of) == [
    .upTo12, .upTo12, .upTo50, .upTo50, .upTo200, .upTo200, .upTo1000, .upTo1000, .more,
  ])
}

@Test func theFirstPhaseThatHoldsWins() {
  func phase(_ opening: Bool, _ streaming: Bool, _ ended: Duration?) -> StallPhase {
    .of(isOpening: opening, isStreaming: streaming, sinceTurnEnded: ended)
  }
  #expect(phase(true, true, .zero) == .opening)
  #expect(phase(false, true, .zero) == .streaming)
  #expect(phase(false, false, .milliseconds(1_499)) == .settling)
  #expect(phase(false, false, .milliseconds(1_500)) == .other)
  #expect(phase(false, false, nil) == .other)
}

@Test func aWaitIsSinceTheLastStageSeen() {
  let record = OpenRecord(size: .upTo12, read: 200_000, published: 230_000, settled: 235_000)
  #expect(OpenRecord.Stage.allCases.map(record.wait) == [nil, 200_000, nil, 30_000, 5_000])
}

@Test func theRecordCapsHold() {
  var report = InUseReport(platform: .mac)
  let build = id(1)
  for number in 1...10_000 {
    var gathered = InUseReport.Gathered()
    gathered.opens = [OpenRecord(size: .upTo12, settled: number)]
    gathered.turns = [TurnRecord(kind: .codex, ended: number)]
    gathered.felt = [SlowMoment(build: build, day: number, entries: [])]
    gathered.stalls = [StallSummary(phase: .other, size: .upTo12)]
    gathered.stalls[0].wall.add(1)
    report.add(gathered, to: build, day: 20_261_231)
  }
  #expect(report.builds[0].opens.map(\.settled) == Array(9_901...10_000))
  #expect(report.builds[0].turns.map(\.ended) == Array(9_901...10_000))
  #expect(report.felt.map(\.day) == Array(9_991...10_000))
  // One summary for each phase and band, however often it is added.
  #expect(report.builds[0].stalls.count == 1 && report.builds[0].stalls[0].wall.counts[0] == 10_000)
}

/// Step 3's report, written before there was a meter.
@Test func aReportFromBeforeTheMeterKeepsItsCounts() {
  let text = """
    {"schema":1,"platform":"mac","builds":[{"firstDay":20261231,"faults":{"gaps":2},"id":
    {"major":0,"minor":1,"patch":6,"number":1,"flavor":"prod","debug":false,
    "binary":"5E3C9C0E-6C0B-4B0E-9B0B-2F6F3F1D7A11"}}]}
    """
  let report = InUseReport.load(from: Data(text.utf8))
  #expect(report.builds.first?.faults.gaps == 2)
  #expect(report.builds.first?.opens.isEmpty == true && report.felt.isEmpty)
}

/// Preferences are read whole at launch: a full report stays well under a megabyte.
@Test func aFullReportIsSmall() throws {
  let data = try #require(Self.full().encoded())
  #expect(data.count < 1_000_000, "\(data.count) bytes")
}
```

`Self.full()` is a new helper: 4 builds, each with every phase and band but `.unknown` (20 summaries), 100 opens and 100 turns with every field set; 10 moments of 200 entries, a tenth of them holding an open or a turn. Extend `everyStringIsAnEnumOrTheBinary` to run over `full()` as well: add the new keys to `keys`, and to `strings` every new enum's raw values and the `binary` of each of its builds and moments.

- [ ] **Step 2: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'InUseReportTests'`
Expected: does not compile, "cannot find 'Spread' in scope".

- [ ] **Step 3: Implement the types and the report's fields.** Decode each with `decodeIfPresent` and its default, as step 3 does. `Spread` refuses a `counts` that has not nine numbers by decoding as empty. If `aFullReportIsSmall` fails, stop: the spec's answer is a file-backed `LocalPreferences`, which is a decision, not a smaller test.

- [ ] **Step 4: Run them to see them pass.** Same command. Expected: PASS, step 3's tests unchanged.

- [ ] **Step 5: Lint and commit** `Add stalls, opens, turns and slow moments to the report`

---

### Task 2: The stall rule and the meter, with its positive control

**Files:**
- Create: `Sources/WorkspaceUI/InUse/StallRule.swift`, `Sources/WorkspaceUI/InUse/MainThreadStalls.swift`
- Test: create `Tests/WorkspaceUITests/StallRuleTests.swift`, `Tests/WorkspaceUITests/MainThreadStallTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:

```swift
nonisolated struct StallRule {
  enum Activity { case woke, waiting }
  struct Reading { var wall: Duration; var cpu: Duration }     // each since any fixed start
  struct Span: Equatable, Sendable { var wall: Duration; var cpu: Duration }
  mutating func note(_ activity: Activity, at reading: Reading) -> Span?
  mutating func drop()                                         // the span under way does not count
}
@MainActor final class MainThreadStalls {
  /// `onWait` runs at every wait, after the span; true asks for one more turn of the loop at once.
  init(onSpan: @escaping (StallRule.Span) -> Void, onWait: @escaping () -> Bool = { false })
  func start()      // idempotent
  func stop()
  func dropOpenSpan()
}
```

- [ ] **Step 1: Write the failing rule tests**

```swift
@Suite struct StallRuleTests {
  private func at(_ wall: Int, _ cpu: Int) -> StallRule.Reading {
    .init(wall: .milliseconds(wall), cpu: .milliseconds(cpu))
  }

  @Test func aSpanIsFromWakingToWaiting() {
    var rule = StallRule()
    #expect(rule.note(.waiting, at: at(5, 1)) == nil)  // nothing was seen to wake
    #expect(rule.note(.woke, at: at(100, 10)) == nil)
    #expect(rule.note(.waiting, at: at(140, 15)) == .init(wall: .milliseconds(40), cpu: .milliseconds(5)))
    #expect(rule.note(.waiting, at: at(900, 15)) == nil)
  }

  /// A nested loop waits inside the outer one's turn: each stretch between waits is a span.
  @Test func aNestedLoopsWaitEndsTheSpan() {
    var rule = StallRule()
    let spans = [
      rule.note(.woke, at: at(0, 0)), rule.note(.waiting, at: at(5, 5)),
      rule.note(.woke, at: at(500, 5)), rule.note(.waiting, at: at(507, 6)),
    ].compactMap { $0?.wall }
    #expect(spans == [.milliseconds(5), .milliseconds(7)])
  }

  /// A loop that left without waiting (AppKit takes a key or a click that way) has not ended its span.
  @Test func aSecondWakeDoesNotRestartTheSpan() {
    var rule = StallRule()
    _ = rule.note(.woke, at: at(0, 0))
    _ = rule.note(.woke, at: at(50, 40))
    #expect(rule.note(.waiting, at: at(60, 45)) == .init(wall: .milliseconds(60), cpu: .milliseconds(45)))
  }

  @Test func aDroppedSpanSaysNothingAndTheNextOneCounts() {
    var rule = StallRule()
    _ = rule.note(.woke, at: at(0, 0))
    rule.drop()
    #expect(rule.note(.waiting, at: at(9_000, 1)) == nil)
    _ = rule.note(.woke, at: at(9_100, 1))
    #expect(rule.note(.waiting, at: at(9_103, 2))?.wall == .milliseconds(3))
  }
}
```

- [ ] **Step 2: Write the positive control.** No number from the meter is believed until these pass.

```swift
/// The real observers on the real main loop. Lower bounds only: other suites share the main thread.
@Suite(.serialized) @MainActor struct MainThreadStallTests {
  /// A class, since the timer's block is `@Sendable` and may not capture a `var`.
  private final class Seen {
    var spans: [StallRule.Span] = []
    var worked = false
    var done = false
  }

  /// Runs `work` inside the loop, after a wake, and turns the loop until the meter has seen a wait after it.
  private func spans(during work: @escaping @MainActor () -> Void) -> [StallRule.Span] {
    let seen = Seen()
    let meter = MainThreadStalls(onSpan: {
      seen.spans.append($0)
      if seen.worked { seen.done = true }
    })
    meter.start()
    defer { meter.stop() }
    let timer = Timer(timeInterval: 0.01, repeats: false) { _ in
      MainActor.assumeIsolated {
        work()
        seen.worked = true
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    for _ in 0..<1_000 where !seen.done { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    #expect(seen.done, "the loop never waited after the work")
    return seen.spans
  }

  private func cpuTime() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

  @Test func aBlockedThreadIsWallWithoutCPU() {
    let found = spans { usleep(100_000) }
    #expect(found.contains { $0.wall - $0.cpu >= .milliseconds(90) }, "\(found)")
  }

  @Test func aBusyThreadIsBoth() {
    let found = spans {
      let start = cpuTime()
      while cpuTime() - start < 100_000_000 {}
    }
    #expect(found.contains { $0.wall >= .milliseconds(100) && $0.cpu >= .milliseconds(100) }, "\(found)")
  }

  /// With nothing else to do, the loop turns once more when asked, not at the next event.
  @Test func anotherTurnComesWhenAsked() {
    var waits = 0
    let meter = MainThreadStalls(onSpan: { _ in }, onWait: {
      waits += 1
      return waits < 20
    })
    meter.start()
    defer { meter.stop() }
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    #expect(waits >= 20)
  }

  @Test func aStoppedMeterSaysNothing() {
    var heard = 0
    let meter = MainThreadStalls(onSpan: { _ in heard += 1 }, onWait: { heard += 1; return false })
    meter.start()
    meter.stop()
    for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    #expect(heard == 0)
  }
}
```

- [ ] **Step 3: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'StallRuleTests|MainThreadStallTests'`
Expected: does not compile, "cannot find 'StallRule' in scope".

- [ ] **Step 4: Implement both.** `MainThreadStalls` makes two `CFRunLoopObserver`s on `CFRunLoopGetMain()` in `.commonModes`: `.afterWaiting` at order `CFIndex.min`, and `.beforeWaiting` at order 2,000,001, after Core Animation's (the pattern of `Tests/iOSLayout/Harness/DrawnScreens.swift:22-29`, but **without** its `.exit`). Wall is `SuspendingClock`, CPU `clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)`. When `onWait` answers true, call `CFRunLoopWakeUp(CFRunLoopGetMain())`; if `anotherTurnComesWhenAsked` fails with that, use an empty `DispatchQueue.main.async`. `StallRule`'s comment says what a span is not: a frame rate, the render server or the GPU; and that a nested loop in a mode that is not common is seen as wall without CPU.

- [ ] **Step 5: Run them to see them pass.** Same command, three times in a row. Expected: PASS each time.

- [ ] **Step 6: Lint and commit** `Measure how long the main thread goes without waiting`

---

### Task 3: Spans of a thread's opening

**Files:**
- Create: `Sources/WorkspaceUI/InUse/InUseRecorder+Spans.swift`
- Modify: `Sources/WorkspaceUI/InUse/InUseRecorder.swift`; `Sources/WorkspaceUI/WorkspaceModel.swift` (`openThread(id:from:whilePresented:)` 1521, `loadDetail` 1622)
- Test: create `Tests/WorkspaceUITests/InUseSpanTests.swift`

**Interfaces:**
- Consumes: `OpenRecord`, `Gathered` (Task 1); step 3's `InUseRecorder` (`isOn`, `report()`, `flush()`); `ScriptedTransport`, `Phone.macModel`, `PhoneFixture.thread`, `TestClock`, `waitUntil`.
- Produces, on `InUseRecorder`:

```swift
var clock: any Clock<Duration>             // step 3's, now settable: writes and spans both use it
struct OpenMark: Equatable { fileprivate let number: Int }
func openPressed(threadId: String) -> OpenMark             // ends a running open as superseded
func openReached(_ stage: OpenRecord.Stage, _ mark: OpenMark?)
func openPublished(_ mark: OpenMark?, items: Int, prepared: Bool)
func openLeft(_ mark: OpenMark, superseded: Bool)          // an open that never published
func loopWaited() -> Bool                                  // true: one more turn is wanted
var isOpening: Bool { get }
func interrupt()                                           // marks every running record
public var isSeen: Bool                                    // default true; false interrupts
```
  A nil or ended mark does nothing. `loadDetail` gains `span: InUseRecorder.OpenMark? = nil`.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite(.serialized) @MainActor struct InUseSpanTests {
  private let clock = TestClock()

  private func thread(_ id: String) -> ConversationThread {
    var thread = PhoneFixture.thread(id, owner: nil)
    thread.connectionId = "codex-1"
    return thread
  }

  /// A Mac model with `t1` and `t2`, `t1` open and settled, its spans on the test clock.
  private func model(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
    let threads = [thread("t1"), thread("t2")]
    for thread in threads {
      transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
    }
    let model = try await Phone.macModel(transport, threads: threads)
    model.inUse.clock = clock
    model.draftSaveDelay = .seconds(600)
    model.refetchDelay = .seconds(600)
    await model.openThread(id: "t1")
    settle(model)
    return model
  }

  private func settle(_ model: WorkspaceModel) { while model.inUse.loopWaited() {} }

  private func opens(_ model: WorkspaceModel) -> [OpenRecord] {
    model.inUse.report().builds.last?.opens ?? []
  }

  private func reply(_ value: some Encodable) throws -> ScriptedTransport.Reply {
    .result(try JSONValue(encoding: value))
  }

  @Test func eachWaitOfAnOpenLandsInItsOwnStage() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    model.composerText = "unsaved"
    for method: WorkspaceProtocol.Method in [.draftSave, .threadRead, .draftRead] {
      transport.script(method, [.hold])
    }
    let opening = Task { await model.openThread(id: "t2") }
    try await waitUntil("the draft is being saved") { transport.heldCount(.draftSave) == 1 }
    clock.advance(by: .milliseconds(10))
    transport.release(
      .draftSave, with: try reply(DraftSave.Result(draft: Draft(threadId: "t1", text: "unsaved"))))
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    clock.advance(by: .milliseconds(200))
    transport.release(
      .threadRead,
      with: try reply(ThreadRead.Result(thread: thread("t2"), turns: [], items: [], requests: [])))
    try await waitUntil("the draft is being read") { transport.heldCount(.draftRead) == 1 }
    clock.advance(by: .milliseconds(30))
    transport.release(.draftRead, with: try reply(DraftRead.Result(draft: nil)))
    await opening.value

    #expect(model.inUse.isOpening)
    #expect(model.inUse.loopWaited())  // the wait of the turn that published
    clock.advance(by: .milliseconds(5))
    #expect(!model.inUse.loopWaited())
    #expect(!model.inUse.isOpening)
    #expect(
      opens(model).last
        == OpenRecord(
          size: .upTo12, first: true, outcome: .settled, draftSaved: 10_000, read: 210_000,
          draftRead: 240_000, published: 240_000, settled: 245_000))
    await model.disconnect()
  }

  @Test func anotherOpenEndsTheOneBeforeIt() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    transport.script(.threadRead, [.hold])
    let first = Task { await model.openThread(id: "t2") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    await model.openThread(id: "t1")
    settle(model)
    transport.release(
      .threadRead,
      with: try reply(ThreadRead.Result(thread: thread("t2"), turns: [], items: [], requests: [])))
    await first.value
    #expect(opens(model).map(\.outcome) == [.settled, .superseded, .settled])
    #expect(opens(model)[1].read == nil && opens(model)[1].size == nil)
    #expect(opens(model).map(\.first) == [true, true, false])
    await model.disconnect()
  }

  @Test func aReadThatFailsIsAFailedOpen() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    transport.script(.threadRead, [.failure(WorkspaceError(.internalError, "No."))])
    await model.openThread(id: "t2")
    #expect(opens(model).last?.outcome == .failed && opens(model).last?.published == nil)
    #expect(!model.inUse.isOpening)
    await model.disconnect()
  }

  @Test func anOpenLeftBehindIsInterrupted() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    transport.script(.threadRead, [.hold])
    let opening = Task { await model.openThread(id: "t2") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    model.inUse.isSeen = false
    clock.advance(by: .seconds(20))
    model.inUse.isSeen = true
    transport.release(
      .threadRead,
      with: try reply(ThreadRead.Result(thread: thread("t2"), turns: [], items: [], requests: [])))
    await opening.value
    settle(model)
    #expect(opens(model).map(\.interrupted) == [false, true])
    await model.disconnect()
  }

  /// `loadDetail` also refreshes the open thread: that is no open.
  @Test func aRefreshIsNoOpen() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    let reads = transport.recorded(.threadRead).count
    await model.reconcileAfter("wake")
    #expect(transport.recorded(.threadRead).count > reads)
    #expect(opens(model).count == 1 && !model.inUse.isOpening)
    await model.disconnect()
  }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'InUseSpanTests'`
Expected: does not compile, "has no member 'isOpening'".

- [ ] **Step 3: Implement the recorder's side.** Step 3's `unsaved: Faults` becomes `unsaved: InUseReport.Gathered`. Read time through one closure made from `clock` (open the existential once: `func reader<C: Clock<Duration>>(_ clock: C) -> () -> Duration`), remade when `clock` is set. One open runs at a time. `first` comes from a `Set<String>` of thread ids kept in memory only. `loopWaited` counts waits after `openPublished` and settles at the second; with nothing published it is one optional check and answers false. `isSeen` set to false calls `interrupt()`.

- [ ] **Step 4: Add the model's calls**

| Where | Call |
|---|---|
| `openThread`, after the first `guard current()` | `let span = inUse.openPressed(threadId: id)` and `defer { inUse.openLeft(span, superseded: selectedThreadId != id) }` |
| `openThread`, the last line inside the branch that saves the old draft (1540-1547) | `inUse.openReached(.draftSaved, span)` |
| `openThread`, its call of `loadDetail` (1563) | pass `span: span` |
| `loadDetail`, once `read` has its value, prepared or answered | `inUse.openReached(.read, span)` |
| `loadDetail`, once `draft` has its value | `inUse.openReached(.draftRead, span)` |
| `loadDetail`, right after the detail is published (`detail = next` at 1695; step 6 takes its rows from `upToDate(_:asked:)`) | `inUse.openPublished(span, items: next.items.count, prepared: ready != nil)` |

`openLeft` does nothing once the detail was published: the record then ends when it settles. An open refused by the first guard starts no record. A thread that is gone (`not_found`) drops the selection, so its record reads `superseded`, not `failed`; neither is counted in the words.

- [ ] **Step 5: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'InUseSpanTests|InUseRecorderTests|InUseCountTests|AttentionModelTests|SessionBrowserTests|ThreadOpenRequestTests|ThreadTabsModelTests'`
Expected: PASS.

- [ ] **Step 6: Lint and commit** `Time each stage of opening a thread`

---

### Task 4: Spans of a turn

**Files:**
- Modify: `Sources/WorkspaceUI/InUse/InUseRecorder+Spans.swift`; `Sources/WorkspaceUI/WorkspaceModel.swift` (`init` 800, `send` 2303, `applyToDetail`'s `.messageDelta` 2836); `Sources/WorkspaceUI/SendState.swift` (`relaySend` 443, `startThread` 472, `attempt` 524, `accept` 590, `lookUp`'s `.didNotReach` 738); `Sources/WorkspaceUI/Streaming/MessageStreamStore.swift` (`append`)
- Test: `Tests/WorkspaceUITests/InUseSpanTests.swift`

**Interfaces:**
- Consumes: `TurnRecord` (Task 1), the recorder's time (Task 3), step 3's `heard(_:)` and `watch(_:)`, `Phone.macModel(streams:)` (step 1), `ManualTicker`.
- Produces, on `InUseRecorder`:

```swift
func sendPressed(_ key: String, threadId: String, kind: ConnectionKind?)
func sendAccepted(_ key: String, turnId: String, joined: Bool)
func sendRefused(_ key: String)                 // no turn was made: the record goes
func deltaHeard(threadId: String, paced: Bool)
func textShown(threadId: String?)
```
  `heard(_:)` also notes a running turn's first event and its end. On `MessageStreamStore`: `@ObservationIgnored var onShown: (@MainActor () -> Void)?`, called where `revision` is raised.

- [ ] **Step 1: Write the failing tests** in `InUseSpanTests`. Give `model(_:)` a `streams: MessageStreamStore = MessageStreamStore()` parameter that it passes on.

```swift
  private func turns(_ model: WorkspaceModel) -> [TurnRecord] {
    model.inUse.report().builds.last?.turns ?? []
  }

  private func event(_ kind: EventKind, _ id: String, role: DisplayItemRole = .assistant) throws -> AdapterEvent {
    let item = DisplayItem(
      id: id, threadId: "t1", turnId: "u1", nativeItemId: "n-\(id)", role: role, type: "agentMessage",
      payload: ["text": ""], sequence: 1, provenance: .live)
    return AdapterEvent(
      kind: kind, connectionId: "codex-1", threadId: "t1", turnId: "u1", nativeIds: ["itemId": "n-\(id)"],
      payload: ["displayItem": try JSONValue(encoding: item), "delta": "Twelve words of text to show"])
  }

  private func end(_ outcome: TurnOutcome) -> AdapterEvent {
    var turn = PhoneFixture.turn("u1", operationId: "op", status: .terminal)
    turn.outcome = outcome
    return PhoneFixture.turnEvent(.turnFinished, turn)
  }

  /// Sends in `t1`; the reply comes after 40 ms and names the turn `u1`.
  private func sendGo(_ model: WorkspaceModel, _ transport: ScriptedTransport, itemId: String? = nil)
    async throws
  {
    transport.script(.turnSend, [.hold])
    model.composerText = "Go"
    let sending = Task { await model.send() }
    try await waitUntil("the send is out") { transport.heldCount(.turnSend) == 1 }
    clock.advance(by: .milliseconds(40))
    let result = TurnSend.Result(turn: PhoneFixture.turn("u1", operationId: "op"), itemId: itemId)
    transport.release(.turnSend, with: try reply(result))
    await sending.value
  }

  /// A stopped turn keeps its outcome.
  @Test func eachStageOfATurnIsSinceTheSend() async throws {
    let transport = ScriptedTransport()
    let ticker = ManualTicker()
    let model = try await model(
      transport, streams: MessageStreamStore(pacing: .paced, makeTicker: { ticker }))
    try await sendGo(model, transport)
    model.apply(try event(.messageCompleted, "mine", role: .user))  // the owner's own message
    model.apply(
      PhoneFixture.turnEvent(.turnStateChanged, PhoneFixture.turn("u1", operationId: "op")))
    clock.advance(by: .milliseconds(300))
    model.apply(try event(.messageStarted, "a"))
    clock.advance(by: .milliseconds(20))
    model.apply(try event(.messageDelta, "a"))
    clock.advance(by: .milliseconds(16))
    ticker.fire()
    clock.advance(by: .milliseconds(100))
    model.apply(try event(.messageDelta, "a"))
    clock.advance(by: .milliseconds(24))
    model.apply(end(.cancelled))
    #expect(
      turns(model) == [
        TurnRecord(
          kind: .codex, outcome: .cancelled, text: .delta, paced: true, accepted: 40_000,
          firstEvent: 340_000, firstDelta: 360_000, firstShown: 376_000, lastDelta: 476_000,
          ended: 500_000)
      ])
    await model.disconnect()
  }

  @Test func aTurnLeftMidwayHasNoLaterDeltas() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    try await sendGo(model, transport)
    await model.openThread(id: "t2")
    model.apply(try event(.messageStarted, "a"))
    model.apply(try event(.messageDelta, "a"))
    model.apply(end(.completed))
    let turn = try #require(turns(model).first)
    #expect(turn.firstEvent != nil && turn.ended != nil)
    #expect(turn.firstDelta == nil && turn.lastDelta == nil && turn.text == TurnRecord.Text.none)
    await model.disconnect()
  }

  /// A quick runtime can end the turn before the answer to the send.
  @Test func anEndBeforeTheAcceptanceCounts() async throws {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: clock)
    recorder.sendPressed("s1", threadId: "t1", kind: .agentProtocol)
    recorder.heard(end(.completed))
    clock.advance(by: .milliseconds(5))
    recorder.sendAccepted("s1", turnId: "u1", joined: false)
    let turn = try #require(recorder.report().builds.last?.turns.first)
    #expect(turn.accepted == 5_000 && turn.ended == 0)
    #expect(turn.text == .reread)  // B4 text comes by rereading
  }

  @Test func aSendThatJoinedIsTaggedAndARefusedOneIsNoTurn() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    try await sendGo(model, transport, itemId: "i-steer")
    model.apply(end(.completed))
    #expect(turns(model).map(\.joined) == [true])
    transport.script(.turnSend, [.failure(WorkspaceError(.internalError, "No."))])
    model.composerText = "Again"
    await model.send()
    model.apply(end(.completed))
    #expect(turns(model).count == 1)
    await model.disconnect()
  }
```

- [ ] **Step 2: Run them to see them fail.** `./Scripts/test-swift.sh --filter 'InUseSpanTests'`. Expected: does not compile, "has no member 'sendPressed'".

- [ ] **Step 3: Implement the recorder's side.** Rules the tests do not show:
  - At most 20 records run; the oldest is dropped unsaved, so a turn whose end never comes does not leak.
  - A record ends only on `.turnFinished` whose `turnId` is its own. While a send of that thread waits for its acceptance, the ends heard are kept by turn id until it comes or is refused; otherwise none is kept. The outcome is the event's `payload["turn"]`'s.
  - An event or a delta counts for every running record of its thread: a send that joined shares the turn with the one that made it.
  - First event: `messageStarted`, `messageDelta`, `messageCompleted`, `toolStarted`, `toolCompleted` or `runtimeRequestOpened`, unless `payload["displayItem"]["role"]` is `user`.
  - `text` is `.delta` with a first delta; else `.reread` for `b4` and `agentProtocol`; else `.none`.
  - `watch(_:)` interrupts the running turns: the new connection may never bring their ends.

- [ ] **Step 4: Add the calls**

| Where | Call |
|---|---|
| `send()`, once the text is known not to be empty (the Mac) | `sendPressed` with a fresh UUID string and the thread's connection's kind |
| `send()`, on the answer | `sendAccepted(joined: itemId != nil)`, so its `perform` returns the whole `TurnSend.Result`; `sendRefused` when it is nil |
| `relaySend`, `startThread`, where the `PendingSend` is stored | `sendPressed(send.id, …)`; `startThread` uses its `connection.kind` |
| `accept(threadId:id:as:turnId:)`, after its guard | `sendAccepted(id, turnId: turnId, joined: send.itemId != nil)`; a second call does nothing |
| `attempt` and `lookUp`, where the state becomes `.refused` or `.didNotReach` | `sendRefused(id)`; `.notConfirmed` keeps the record, since a lookup can still find its turn |
| `applyToDetail`, `.messageDelta`, **before** `streams.append` | `inUse.deltaHeard(threadId: current.thread.id, paced: streams.pacing == .paced)` |
| `init`, beside step 3's `onEndBurst` | `streams.onShown`, weakly, calling `inUse.textShown(threadId: detail?.thread.id)` |

Before the append matters: an immediate reveal happens inside it. A retry of a kept send does not press again: the time is the owner's wait.

- [ ] **Step 5: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'InUseSpanTests|SendStateTests|LocalSendDraftTests|NewThreadDraftTests|MessageStreamStoreTests|InUseCountTests|InUseRecorderTests'`
Expected: PASS.

- [ ] **Step 6: Lint and commit** `Time each stage of a sent turn`

---

### Task 5: The meter recorded, the last minute, and the two apps

**Files:**
- Create: `Sources/WorkspaceUI/InUse/LastMinute.swift`
- Modify: `Sources/WorkspaceUI/InUse/InUseRecorder.swift`; `Sources/WorkspaceUI/WorkspaceModel.swift` (beside `inUse`)
- Modify: `Apps/macOS/B4App/B4AppMac.swift` (`applicationDidFinishLaunching`, beside `wakeObserver`), `Apps/iOS/B4App/MirrorHost.swift` (`makeModel` 222, `enter(_:)` 751)
- Test: `Tests/WorkspaceUITests/InUseRecorderTests.swift`, `Tests/WorkspaceUITests/MarkdownViewTests.swift`

**Interfaces:**
- Consumes: Tasks 1 to 4; step 3's `CountingPreferences`; `SourceScan.code(in:)` (step 2); `RenderWork.counts(of:)` (step 1).
- Produces:

```swift
nonisolated struct StallContext { var phase: StallPhase; var size: SizeBand }
nonisolated struct LastMinute {
  static let length: Duration = .seconds(60)
  mutating func note(_ entry: SlowMoment.Entry, at: Duration)     // `before` is filled in by `moment`
  func moment(at: Duration, build: BuildIdentity, day: Int, running: [SlowMoment.Entry]) -> SlowMoment
}
// InUseRecorder
func startMeter(context: @escaping () -> StallContext)
func stopMeter()
func spanEnded(_ span: StallRule.Span, in context: StallContext)
var sinceTurnEnded: Duration? { get }                              // since step 3's turnEnded()
var writeIsDue: Bool { get }
func keepMoment()
// WorkspaceModel
public func startStallMeter()
```

- [ ] **Step 1: Write the failing tests** in `InUseRecorderTests`

```swift
  private func span(_ wall: Int, _ cpu: Int = 0) -> StallRule.Span {
    .init(wall: .milliseconds(wall), cpu: .milliseconds(cpu))
  }
  private let streaming = StallContext(phase: .streaming, size: .upTo200)

  @Test func spansAreSummedByPhaseAndSize() throws {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
    recorder.spanEnded(span(20, 5), in: streaming)
    recorder.spanEnded(span(4, 4), in: streaming)
    recorder.spanEnded(span(300, 290), in: .init(phase: .opening, size: .more))
    let stalls = try #require(recorder.report().builds.last?.stalls)
    #expect(stalls.map(\.phase) == [.streaming, .opening] && stalls.map(\.size) == [.upTo200, .more])
    #expect(stalls[0].wall.counts == [1, 0, 1, 0, 0, 0, 0, 0, 0] && stalls[0].wall.beyond == 3_300)
    #expect(stalls[0].cpu.counts == [2, 0, 0, 0, 0, 0, 0, 0, 0] && stalls[0].cpu.total == 9_000)
  }

  @Test func nothingIsMeasuredWhileTheAppCannotBeSeen() {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
    recorder.isSeen = false
    recorder.spanEnded(span(500), in: streaming)
    #expect(recorder.report().builds.last?.stalls.isEmpty != false)
  }

  @Test func aQuietMainThreadStartsNoWrite() async throws {
    let (preferences, clock) = (CountingPreferences(), TestClock())
    let recorder = InUseRecorder(preferences: preferences, clock: clock)
    for _ in 0..<1_000 { recorder.spanEnded(span(1), in: streaming) }
    #expect(!recorder.writeIsDue)
    recorder.spanEnded(span(17), in: streaming)
    #expect(recorder.writeIsDue)
    try await waitUntil("one write waits") { clock.sleepingCount == 1 }
    clock.advance(by: .seconds(30))
    try await waitUntil("written") { preferences.writes(of: "inUse") == 1 }
    #expect(recorder.report().builds.last?.stalls.first?.wall.counts.reduce(0, +) == 1_001)
    // The turn of the loop that wrote can be slow by itself. It is counted, and starts no other write.
    recorder.spanEnded(span(40), in: streaming)
    #expect(!recorder.writeIsDue)
    recorder.spanEnded(span(40), in: streaming)
    #expect(recorder.writeIsDue)
  }

  @Test func theLastMinuteIsKeptAndNoMore() throws {
    let clock = TestClock()
    let preferences = CountingPreferences()
    let recorder = InUseRecorder(preferences: preferences, clock: clock)
    recorder.spanEnded(span(20, 5), in: .init(phase: .other, size: .upTo200))
    clock.advance(by: .seconds(61))
    recorder.spanEnded(span(100, 5), in: streaming)
    clock.advance(by: .seconds(2))
    recorder.spanEnded(span(10, 5), in: streaming)  // under 16.7 ms: no stall
    recorder.repairTaken()
    let writes = preferences.writes(of: "inUse")
    recorder.keepMoment()
    #expect(preferences.writes(of: "inUse") == writes + 1)  // at once
    let moment = try #require(recorder.report().felt.last)
    #expect(moment.build == BuildIdentity.current(flavor: .unknown))
    #expect(
      moment.entries == [
        .init(kind: .phase, before: 2_000_000, phase: .streaming),
        .init(kind: .stall, before: 2_000_000, phase: .streaming, size: .upTo200, wall: 100_000, cpu: 5_000),
        .init(kind: .fault, before: 0, fault: .repair),
      ])
  }

  @Test func aLongMinuteKeepsItsLongestStalls() throws {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
    for wall in 17...1_016 { recorder.spanEnded(span(wall), in: streaming) }
    recorder.keepMoment()
    let entries = try #require(recorder.report().felt.last?.entries)
    #expect(entries.count == 200 && entries.first?.kind == .phase)
    #expect(entries.dropFirst().compactMap(\.wall) == (818...1_016).map { $0 * 1_000 })
  }

  @Test func aRunningOpenIsInTheMoment() throws {
    let clock = TestClock()
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: clock)
    let mark = recorder.openPressed(threadId: "t1")
    clock.advance(by: .milliseconds(800))
    recorder.openReached(.read, mark)
    recorder.keepMoment()
    let entry = try #require(recorder.report().felt.last?.entries.last)
    #expect(entry.kind == .open && entry.open?.read == 800_000 && entry.open?.outcome == nil)
    #expect(recorder.isOpening && recorder.report().builds.last?.opens.isEmpty != false)
  }

  @Test func clearForgetsTheLastMinuteToo() {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
    recorder.spanEnded(span(100), in: streaming)
    recorder.keepMoment()
    recorder.clear()
    #expect(recorder.report().felt.isEmpty && recorder.storedJSON() == nil)
    recorder.keepMoment()
    #expect(recorder.report().felt.last?.entries.isEmpty == true)
  }

  /// A test's model has no meter: other tests' work would land in it.
  @Test func onlyTheAppsStartTheMeter() throws {
    var callers: Set<String> = []
    for directory in ["Sources", "Apps", "Tests"] {
      for (path, text) in try SourceScan.code(in: directory)
      where text.contains(".startStallMeter" + "()") { callers.insert(path) }
    }
    #expect(callers == ["Apps/macOS/B4App/B4AppMac.swift", "Apps/iOS/B4App/MirrorHost.swift"])
  }
```

  Beside `aTokenDoesNotRerunTheGrouping` in `MarkdownViewTests` (inside its `#if DEBUG`), with that test's body moved, as step 10 left it with `simulatesVisibleWindow: true`, into a helper both call (the first test keeps its name: `Scripts/tests/test_swift_batches.py:86` names it):

```swift
/// F2's guard: recording what the main thread does draws nothing.
@Test func recordingAddsNoProjection() async throws {
  let recorder = InUseRecorder(preferences: InMemoryPreferences())
  recorder.startMeter { StallContext(phase: .streaming, size: .upTo200) }
  defer { recorder.stopMeter() }
  try await tokensRerunNoGrouping(recording: recorder)  // sets the store's `onShown` to the recorder's
  #expect(recorder.report().builds.last?.stalls.isEmpty == false, "the meter never ran")
}
```

- [ ] **Step 2: Run them to see them fail.** `./Scripts/test-swift.sh --filter 'InUseRecorderTests|recordingAddsNoProjection'`. Expected: does not compile, "has no member 'spanEnded'".

- [ ] **Step 3: Implement.**
  - `LastMinute` prunes on `note`. A `.phase` entry is noted before the span's own when the phase at a span's end differs from the one before. Each fault of `SlowMoment.Fault` notes one where step 3 counts it (end bursts are no fault); `collect()` notes one `gap` and one `epochChange` at most each time it finds more of them. An open or turn is noted when it ends.
  - `keepMoment` collects, freezes the minute **first of all else**, then adds the running records at the end, with outcome nil and `before` 0, appends it to `felt` and flushes. It works with no meter and with nothing to say.
  - `writeIsDue` is true while a timed write waits. After a timed write, the first span over 16.7 ms starts no other. `clear()` also empties the last minute and forgets its last phase; `isOn` false records none of this.
  - `startMeter` makes one `MainThreadStalls` whose `onWait` is `loopWaited`. `isSeen` changing either way calls `dropOpenSpan()`.
  - `startStallMeter` gives the context, holding the model weakly: `isStreaming` is `activeTurns[selectedThreadId]?.status == .running`, the size is `detail?.items.count ?? 0`. All are constant-time: this runs at every wait of the main thread.

- [ ] **Step 4: Wire the apps.**
  - Mac, in `applicationDidFinishLaunching` after `wakeObserver`: `sharedModel.startStallMeter()`; observe `NSApplication.didChangeOcclusionStateNotification` and set `sharedModel.inUse.isSeen = NSApp.occlusionState.contains(.visible)`; observe `NSWorkspace.willSleepNotification` (on `NSWorkspace.shared.notificationCenter`) and call `sharedModel.inUse.interrupt()`, which becomes `public`. Keep the tokens as `wakeObserver` is kept.
  - iPhone: `model.startStallMeter()` in `makeModel`; in `enter(_:)`, `isSeen` is false for `.background`, set **before** step 3's `flush()`, and true for `.active` and `.inactive`.

- [ ] **Step 5: Run them to see them pass**, then build both apps

```bash
./Scripts/test-swift.sh --filter 'InUse|MarkdownViewTests|MainThreadStallTests|PrivacyManifestTests'
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS' -quiet
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator' -quiet
```
Expected: PASS, and both succeed.

- [ ] **Step 6: Lint and commit** `Record stalls and keep the last minute`

- [ ] **Step 7: The control by hand, in Release.** Do it now, before any words are written over the numbers. It uses the two test harnesses, not the apps, whose Release bundle ids are the owner's prod ones. Neither has been built in Release before. All edits are temporary, made on top of Step 6's commit: `git status --short Sources Tests` prints nothing after it.
  - Mac (takes the screen: ask first): in `Tests/macOSSmoke/Harness/SmokeApp.swift`, after `model.preferences` is set in `init`, call `model.startStallMeter()` and add a local key monitor. F13 runs `usleep(100_000)`; F14 calls `model.inUse.flush()` and writes `model.preferences.data(forKey: "inUse")` to `/tmp/b4app-in-use-mac.json`. A temporary UI test in `Tests/macOSSmoke/UITests`, set up as `testPaletteAndSlashByKeyboard` is, presses F14 and keeps that file as the "before", presses F13 five times, then F14. Run: `./Scripts/test-macos-smoke.sh -configuration Release -only-testing:WorkspaceSmokeTests/<the test>`.
  - iPhone: in `Tests/iOSLayout/Harness/LayoutApp.swift`, call `model.startStallMeter()` after the model is made. In `openFromSidebar` (`Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift:122`), as its first line and **before** its `Task`, so it blocks the tap itself, add `usleep(100_000)`; after its `openThread`, inside the `Task`, sleep one second and write `inUse.storedJSON()` to `/tmp/b4app-in-use-ios.json`. A temporary UI test taps a thread's row and goes Back, five times. Run: `./Scripts/test-ios-layout.sh -configuration Release -only-testing:WorkspaceLayoutTests/<the test>`.
  - Expected each time: at least five spans more in the wall buckets above 100 ms than before the presses (on the iPhone the "before" is an empty report), and wall time over CPU time by at least 450 ms more. **If either is missing, stop:** the meter does not see input handling, and nothing after this step is worth building. A real iPhone needs a TestFlight build; leave it for the owner and say so.

---

### Task 6: "That felt slow"

**Files:**
- Modify: `Sources/WorkspaceUI/Palette/CommandCatalog.swift` (ids 10-40, `all`, `commands(for:)` 246, `slashCommands` 291, `availability` 443-466, `run` 628), `Sources/WorkspaceUI/Palette/SlashCommands.swift` (166, 312)
- Test: `Tests/WorkspaceUITests/PaletteTests.swift` (582, 868 and new), `Tests/macOSSmoke/UITests/PaletteSmokeTests.swift` (182-184)

**Interfaces:**
- Consumes: `InUseRecorder.keepMoment()` (Task 5), `Glyph.diagnostics`.
- Produces: `CommandID.feltSlow` (`"workspace.feltSlow"`), slash name `slow`.

- [ ] **Step 1: Write the failing tests** in `SlashControllerTests`

```swift
@Test func slowKeepsOneMomentAndSendsNothing() async throws {
  // One quiet thread: a card's brief, read in the background, would land in the log below.
  let (model, transport) = try await connected(threads: [fixtureThreads[0]])
  let slash = SlashController(workspace: model, target: .thread("quiet"))
  slash.textChanged(from: "", to: "/")
  slash.textChanged(from: "/", to: "/slow")
  #expect(slash.items.compactMap(\.command) == ["/slow"])
  #expect(slash.selected?.title == "That felt slow")
  let sent = transport.methods()
  #expect(await slash.choose() == .text(""))
  #expect(slash.state == .closed && slash.failure == nil)
  #expect(model.inUse.report().felt.count == 1)
  #expect(transport.methods() == sent)
  #expect(
    await model.run(.feltSlow, target: .workspace) == .completed("Kept the last minute on this device."))
  #expect(model.inUse.report().felt.count == 2)
  await model.disconnect()
}

/// It matters most when the link is broken.
@Test func slowWorksWithoutACoordinator() async throws {
  let model = WorkspaceModel(transportProvider: { throw CancellationError() })
  try #require(model.link != .ready)
  guard case .completed = await model.run(.feltSlow, target: .workspace) else {
    Issue.record("the command was refused")
    return
  }
  #expect(model.inUse.report().felt.count == 1)
}

@Test func slowIsOfferedWhereNewIs() async throws {
  let (model, _) = try await connected()
  #expect(model.slashCommands(for: .thread("quiet")).suffix(2) == [.newThread, .feltSlow])
  #expect(!model.slashCommands(for: .draft).contains(.feltSlow))
  #if os(macOS)
    #expect(model.commands(for: .workspace).last == .feltSlow)
  #endif
  #expect(CommandCatalog.definition(.feltSlow).shortcut == nil)
  await model.disconnect()
}
```

  Update the pinned lists: `"/slow"` after `"/new"` in `onlyASlashTypedIntoAnEmptyDraftOpensCompletions` and in `aRuntimesCommandsFollowTheAppsOnItsOwnThreads`. In `PaletteSmokeTests`, the count 8 becomes 9 and positions 6 and 7 become 7 and 8.

- [ ] **Step 2: Run them to see them fail.** `./Scripts/test-swift.sh --filter 'SlashControllerTests|CommandCatalogTests'`. Expected: does not compile, "has no member 'feltSlow'".

- [ ] **Step 3: Implement.**
  - The definition, last of the workspace's: title "That felt slow", `symbol: .diagnostics`, aliases `["slow", "lag", "stutter"]`, `slash: "slow"`, no shortcut, no argument.
  - `commands(for: .workspace)`: last, on the Mac only. The iPhone has it through `/slow` and Diagnostics.
  - `slashCommands`: `[.newThread, .feltSlow]` where `[.newThread]` is, still not for `.draft`.
  - `availability`: in the case that answers `.available` before the link check.
  - `run`: `case (.feltSlow, _)` calls `inUse.keepMoment()` before anything else and returns the words.
  - `SlashController`: one private rule for both places, `private func commandTarget(_ id: CommandID) -> CommandTarget`: `.workspace` for `.newThread` and `.feltSlow`, else `target`.

- [ ] **Step 4: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'PaletteTests|SlashControllerTests|CommandCatalogTests|PaletteModelTests|SlashListTests|SessionBrowserTests|GlyphTests'`, then `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/GlassComposerTests -only-testing:WorkspaceLayoutTests/ErrorNoticeTests` (the `/` list in a thread has one row more), then `./Scripts/test-macos-smoke.sh` if this Mac's screen may be taken; otherwise CI runs it, and say so in the pull request.
Expected: PASS, the heights in `SlashListTests` unchanged (its lists are the draft's).

- [ ] **Step 5: Lint and commit** `Add /slow to keep the last minute`

---

### Task 7: The words in Diagnostics

**Files:**
- Modify: `Sources/WorkspaceUI/InUse/InUseSection.swift`
- Test: `Tests/WorkspaceUITests/InUseSectionTests.swift`

**Interfaces:**
- Consumes: Tasks 1, 5 and 6; step 3's `InUseSection.Fact`, `facts(_:coordinatorVersion:)`, `title(_:)`.
- Produces, static and pure on `InUseSection`:

```swift
static func time(_ microseconds: Int) -> String
static func summary(_ samples: [Int]) -> String
static func stallFacts(_ stalls: [StallSummary]) -> [Fact]
static func openFacts(_ opens: [OpenRecord]) -> [Fact]
static func turnFacts(_ turns: [TurnRecord]) -> [Fact]
static func momentFacts(_ moments: [SlowMoment]) -> [Fact]     // newest first
```

- [ ] **Step 1: Write the failing tests**

```swift
@Test func timesAndSamplesAreGivenPlainly() {
  #expect([400, 9_900, 10_000, 340_000, 1_000_000, 2_340_000].map(InUseSection.time) == [
    "0.4 ms", "9.9 ms", "10 ms", "340 ms", "1.0 s", "2.3 s",
  ])
  let samples = (1...20).map { $0 * 10_000 }
  #expect(InUseSection.summary([]) == "Not measured")
  #expect(InUseSection.summary([40_000]) == "median 40 ms, worst 40 ms, 1 sample")
  // Under 20 samples a 95th percentile is only the worst by another name.
  #expect(InUseSection.summary(Array(samples.dropLast())) == "median 100 ms, worst 190 ms, 19 samples")
  #expect(
    InUseSection.summary(samples.reversed()) == "median 100 ms, 95th 190 ms, worst 200 ms, 20 samples")
}

@Test func stallsAreGivenByPhaseThenSize() {
  var streaming = StallSummary(phase: .streaming, size: .upTo200)
  for _ in 0..<10 { streaming.wall.add(5_000) }
  streaming.wall.add(116_700)
  streaming.cpu.add(26_700)
  var opening = StallSummary(phase: .opening, size: .more)
  opening.wall.add(2_000_000)
  opening.cpu.add(1_000)
  var quiet = StallSummary(phase: .other, size: .upTo12)
  quiet.wall.add(1_000)
  #expect(
    InUseSection.stallFacts([quiet, streaming, opening]) == [
      .init(
        label: "Opening, over 1000 items",
        value: "1 of 1 over 16.7 ms, 2.0 s beyond, CPU 0.0 ms beyond, worst over 1.0 s"),
      .init(
        label: "Streaming, up to 200 items",
        value: "1 of 11 over 16.7 ms, 100 ms beyond, CPU 10 ms beyond, worst up to 250 ms"),
      .init(label: "Otherwise, up to 12 items", value: "None of 1 over 16.7 ms"),
    ])
  #expect(InUseSection.stallFacts([]) == [.init(label: "Main thread", value: "Not measured")])
}

@Test func interruptedRecordsAreLeftOut() {
  let settled = OpenRecord(
    size: .upTo12, outcome: .settled, draftSaved: 10_000, read: 210_000, draftRead: 240_000,
    published: 240_000, settled: 290_000)
  var asleep = settled
  asleep.interrupted = true
  asleep.settled = 9_000_000_000
  let gone = OpenRecord(outcome: .superseded)
  let facts = InUseSection.openFacts([settled, asleep, gone])
  #expect(facts.map(\.label) == [
    "Opening a thread", "Saving the last draft", "Reading the thread", "Reading its draft", "Drawing it",
  ])
  #expect(facts.map(\.value) == [290, 10, 200, 30, 50].map { "median \($0) ms, worst \($0) ms, 1 sample" })
}

@Test func onlyNewTurnsAreSummed() {
  let turn = TurnRecord(
    kind: .codex, outcome: .completed, text: .delta, accepted: 50_000, firstEvent: 450_000,
    firstDelta: 500_000, firstShown: 516_000, ended: 900_000)
  var joined = turn
  joined.joined = true
  var early = turn
  early.firstEvent = 20_000  // before the answer to the send: no wait, never a negative one
  let facts = InUseSection.turnFacts([turn, joined, early])
  #expect(facts.map(\.label) == ["Send to accepted", "Accepted to first event", "First text to shown"])
  #expect(facts.map(\.value) == [
    "median 50 ms, worst 50 ms, 2 samples", "median 0.0 ms, worst 400 ms, 2 samples",
    "median 16 ms, worst 16 ms, 2 samples",
  ])
}

@Test func aMomentSaysWhereToLook() {
  let build = BuildIdentity.current(flavor: .prod)
  let slow = SlowMoment(
    build: build, day: 20_261_231,
    entries: [
      .init(kind: .stall, before: 9, phase: .streaming, wall: 40_000),
      .init(kind: .stall, before: 5, phase: .opening, wall: 320_000), .init(kind: .fault, before: 1, fault: .gap),
    ])
  let clean = SlowMoment(build: build, day: 20_270_102, entries: [])
  #expect(
    InUseSection.momentFacts([slow, clean]) == [
      .init(label: "2027-01-02", value: "No stall on the main thread"),
      .init(label: "2026-12-31", value: "2 stalls, worst 320 ms while opening, 1 fault"),
    ])
  #expect(InUseSection.momentFacts([]) == [])
}
```

- [ ] **Step 2: Run them to see them fail.** `./Scripts/test-swift.sh --filter 'InUseSectionTests'`. Expected: does not compile, "has no member 'time'".

- [ ] **Step 3: Implement the words.** Percentiles are nearest rank. Opens count when settled and not interrupted; turns when new and not interrupted. A wait is `OpenRecord.wait` for the open's stages ("Drawing it" is published to settled). A phase reads Opening, Streaming, Settling or Otherwise, in that order, then sizes rising; `.unknown` is not shown. "Worst" is a bucket's end, since the report keeps no single value. A moment's fault count follows a comma only when there is one, also after "No stall on the main thread"; its running open or turn is in Copy, not in the words.

- [ ] **Step 4: Draw them.** In `InUseSection`, this build and the build before each list their fault facts, then stalls, opens and turns. Under both: "Slow moments" with `momentFacts`, only when there are any; then the button "That felt slow" in `.llaOutline` beside Copy and Clear. It runs `model.run(.feltSlow, target: .workspace)` and reads the report again, as Clear does. The footnote is unchanged. The recorder is still read nowhere in `body`, and `theSectionShowsWithoutACoordinatorAndReadsOnce` passes as it is.

- [ ] **Step 5: Run them to see them pass.** `./Scripts/test-swift.sh --filter 'InUseSectionTests|InUseReportTests|ThreadDeleteDiagnosticsTests|GlyphTests'`. Expected: PASS.

- [ ] **Step 6: Lint and commit** `Show stalls, spans and slow moments in Diagnostics`

---

### Task 8: Its own cost, and the record

**Files:**
- Create: `docs/decisions/D-NNN-stall-meter-and-slow.md` (take NNN with `Scripts/docs-index.sh --next` when the pull request opens), `docs/verification/YYYY-MM-DD-stall-meter.md` (the day it is run)
- Modify: `AGENTS.md` (Layout, step 3's `InUse/` bullet), `docs/milestones.md`

**Interfaces:**
- Consumes: everything above.
- Produces: the journeys `/slow` names, which decide what the Release harness replays; the thread-open numbers section E waits on; `SlowMoment` and `InUseReport` unchanged by F4, whose payloads never enter them.

- [ ] **Step 1: Measure the meter's own cost by hand.** One scripted stream in the smoke project in Release, temporarily edited as in Task 5's Step 7 (`SmokeApp.swift`), meter on and off, 10 runs each, alternating, a fresh process each. Follow the spec's measuring rules (section B, item 7): the control job first, and the noise floor beside each result. Record process CPU time. Proposed budget: 0.1% of a core. If the difference is smaller than the noise, say that and claim no number. If it is over the budget, stop and report before opening the pull request.

- [ ] **Step 2: Write the decision.** It extends step 3's decision ("numbers from use stay on the device"; cite its number) and amends none. It says:
  - what a span is and is not, and why only waiting ends one;
  - the closed list as it now stands: `stalls`, `opens`, `turns`, `felt`, each with what it decides (the spec's "Decides" lines), under the same removal rule;
  - this plan's table "Rules the spec leaves open, settled here";
  - `/slow`, its words, and that Diagnostics lists the moments because a command's `.completed` words are only spoken;
  - what stays open for the owner, with the default taken: the name `/slow`, no shortcut, on in every flavour, README line 3 unchanged.

- [ ] **Step 3: Write the gate record:** the positive control (tests and by hand), the cost, the size of a full report from `aFullReportIsSmall`, and what was not checked: a real iPhone, and VoiceOver hearing "Kept the last minute on this device."

- [ ] **Step 4: Update `AGENTS.md` and `docs/milestones.md`.** To the `InUse/` bullet add: `StallRule` (the one rule for a main-thread span: only waiting ends it), `MainThreadStalls` (started by the two apps alone, `startStallMeter`), `LastMinute`, the open and turn records (`InUseRecorder+Spans.swift`; only `openThread` starts an open), and `CommandID.feltSlow`. One milestones row, "Fixture-tested".

- [ ] **Step 5: Confirm `Scripts/ci_scope.py` needs no change**

Run: `printf 'Sources/WorkspaceUI/InUse/StallRule.swift\0Tests/macOSSmoke/UITests/PaletteSmokeTests.swift\0' | python3 Scripts/ci_scope.py`
Expected: `apple=true`, `apps=true`, `layout=true`, `hub=false`. Every suite's inputs are in folders it already covers.

- [ ] **Step 6: Run the full checks**

```bash
./Scripts/test-swift.sh
swift format lint --strict --recursive Sources Tests Apps Package.swift
Scripts/docs-index.sh --check
```
Expected: all pass.

- [ ] **Step 7: Commit** `Record the stall meter and /slow`, and open the pull request. Its description lists the open owner's questions with the defaults taken.
