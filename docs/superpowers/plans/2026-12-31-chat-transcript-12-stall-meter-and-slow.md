# Stall Meter, `/slow` and Spans Implementation Plan (Order step 12, F2 and F3)

Amended 2027-01-02 for what landed since (D-436 to D-453); the Release control and the meter's cost are deferred.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Say where real use feels slow, on this device only: how long the main thread was kept from waiting, where the time of a thread's opening and of a turn went, and what the last minute held when the owner says "that felt slow".

**Architecture:** Two run loop observers feed a pure `StallRule`; its spans, and the stage times of each thread open and each sent turn, go to F1's `InUseRecorder`, which buckets them into `InUseReport` and keeps the last 60 s in memory. `/slow`, the Mac's palette and a button in Diagnostics freeze that minute into a `SlowMoment`. `InUseSection` draws it all through pure functions.

**Tech Stack:** Swift 6, SwiftUI, CoreFoundation run loop observers, Swift Testing. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`: the head through "Calls made", then section F: "Shared ground", F2, F3, "Not collected, on purpose", "README and decisions".

**Depends on:** step 3 (`2026-12-31-chat-transcript-03-fault-counters-and-diagnostics.md`) for everything in `Sources/WorkspaceUI/InUse/`. Also uses step 1 (`Phone.macModel(streams:)`, `RenderWork`) and step 2 (`SourceScan`, the privacy manifest test). Steps 8 to 11 (pull requests 564, 565, 566 and 570) are open and stacked. The branch, `blove/chat-transcript-12-stall-meter`, is cut from step 11's head (`blove/chat-transcript-11-counts`); merge `main` in as they land, before this merges. Read no verdict from CI until theirs are green, or a fault of theirs reads as one of this step's.

**One branch, one pull request.** Section F speaks of F2 and F3 as two. The Order table and the project's plan rule make them one, and they need each other: the meter's phase `opening` is F3's open record, and F3's stage "settled" is the meter's second wait.

Line anchors in `WorkspaceModel.swift`, `InUse/`, the apps and the tests were read again at `a249baf6` (step 11's head); the rest are at `3dd6359d`. **Find each place by the statement, not the line.** `SendState.swift`, `Palette/`, `PaletteTests.swift` and `Tests/macOSSmoke` have not changed since `3dd6359d`. `WorkspaceModel.swift` has: `init` 823, `openThread(id:from:whilePresented:)` 1585, `loadDetail` 1686, its `detail = next` 1770, `send` 2396, `applyToDetail` 2971, `streams.append` 2982.

## Global Constraints

- Local only: nothing here sends anything, and any upload needs a new decision of the owner's (D-437). `README.md` is not edited; it no longer speaks of telemetry (#533).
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
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift` (`swift format format --in-place` fixes the layout: the blocks below are not all wrapped as it wants). Stage files by name. Trailer: `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.
- **The Mac is held by another session: nothing is built or run here.** Locally only these run: `swift format`, `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'`, `Scripts/docs-index.sh --check`, `Scripts/check_target_dependencies.py` (it reads the package's manifest and builds no target), `Scripts/ci_scope.py` and `git diff --check`. CI is the first compile and the only run. Every "see them fail" step is skipped, and every "see them pass" step is read from CI.
- **By CI alone:** Tasks 1 to 4; Task 5 Steps 1 to 6 and 7a; Tasks 6 and 7; Task 8 Steps 2 to 7. CI runs the Debug package tests, the Debug builds of both apps, the macOS smoke tests and the iOS layout tests. It builds nothing in Release.
- **Not now:** Task 5 Step 7b and Task 8 Step 1. Both need a free Mac. What takes its screen (7b's Mac half and the cost) also needs the owner's explicit yes. Neither holds the merge.
- **No number from the meter is evidence until 7b has passed.** Until then none closes an item, moves one up or appears in a claim.
- **The Swift in this plan is uncompiled text.** Where a block does not fit the code, keep what it is for and say so.

### What waits for the owner

| Question | Steps it touches | Default taken |
|---|---|---|
| On in every flavour | Task 5 Step 4, the two `startStallMeter()` calls. Spans and `/slow` go with D-437's recorder | On. A refusal is a condition at those two calls |
| The name `/slow`, and a shortcut | Task 6 Step 3, the button's words in Task 7, the pinned lists | `/slow`, no shortcut. Nothing stored holds the name |
| When a Release trace may take the screen | Task 5 Step 7b (Mac half), Task 8 Step 1 | Not run |
| A MetricKit trial | None: F4 is not in this plan | Not built |
| Any upload | None | None |

## Rules the spec leaves open, settled here

| Rule | Decision |
|---|---|
| "Time beyond 16.7 ms" | The sum of each span's excess over 16.7 ms, not of whole spans |
| Which phase a span has | The one that holds at its end, first match: `opening` (an open record runs), `streaming` (the open thread's turn is `running`), `settling` (under 1.5 s since a turn of the open thread ended), `other` |
| `streaming` includes a turn's tool work | On purpose. Little beyond 16.7 ms in the wider set still closes the tick, table and paragraph items |
| Stage times | Microseconds since the press, not since the stage before: a turn's first event can precede its acceptance. The words show the waits between |
| "Settled" | The second wait of the main loop after the detail was published. The loop is woken for it, or an idle app would settle at the next mouse move |
| "First event" of a turn | The first message, tool or request event of that thread that is not the owner's own message. Turn-state events are the coordinator's, not the runtime's |
| Leaving the foreground | Mac: no titled window can be seen (`AppVisibility`; not `NSApplication.occlusionState`, which counts the menu bar item's window), or the Mac sleeps. iPhone: `.background`; `.inactive` is still seen, as in step 10. The meter stops while the app is not seen and starts again when it is |
| What else marks a turn `interrupted` | A new client and the repair after a gap (D-441): its end may never come, or come late. An open is not marked by them |
| A turn's `paced` | The pacing at its first delta. It can change during a turn (D-453) |
| A moment's size | At most 200 entries; the shortest stalls go first |
| What starts a write | A record, a fault or a stall over 16.7 ms. Shorter spans wait for the next write, or an idle app would write every 30 s for ever |

## Rulings of 2027-01-02

- **The merge does not wait for the Release control.** The spec asks for it "before any number is believed" and says to stop without it. So the meter merges and no number of it is believed until 7b has passed. 7a asks CI, in Debug, whether the meter sees a key press and a tap; if it was read and does not, this does not merge.
- **The order of work is Tasks 1 to 7, then Step 7a by the controller, then Task 8.** All of Tasks 1 to 7 is pushed once for the first compile, so each is reviewed by reading before that.
- **Nothing is seen to fail first.** CI gets the tests and the code together. Write no stand-in and push no test ahead of its code; the record says it.
- **The new way in is labelled, `add(gathered:to:day:)`.** With two unlabelled `add`s, `report.add(.init(), …)` in step 3's `theCapsHold` would fit both and not compile.
- **`full()` is an instance helper, not a static one.** Step 3's `id(_:debug:)` stays as it is: made static, its unqualified calls in the other tests would not compile.
- **The spans stand beside D-448's marks and replace none.** D-448's `open` also marks refreshes; an `OpenRecord` is only a press.
- **The record is finished by a commit of its own** after the green run, since its links and last counts do not exist before.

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

> **Nothing is built or run here.** The Mac is held, so CI is the first compile and the only run, and no test can be seen to fail first. Skip a step marked *(skipped)*. One marked *(read from CI)* is the controller's, once Tasks 1 to 7 are pushed: the task ends without it. The Swift below is uncompiled text: where it does not fit the code, keep what it is for and say so. Find each place by the statement, not the line.

**Files:**
- Create: `Sources/WorkspaceUI/InUse/InUseRecords.swift`
- Modify: `Sources/WorkspaceUI/InUse/InUseReport.swift`
- Test: `Tests/WorkspaceUITests/InUseReportTests.swift`

**Interfaces:**
- Consumes (step 3): `InUseReport` (`builds`, `load(from:)`, `encoded()`, `add(_:to:day:)`), `InUseReport.Build`, `InUseReport.Faults`, `BuildIdentity`; the test's `id(_:debug:)`, `keys` and `strays(in:keys:strings:)`.
- Produces, all `nonisolated`, `Codable`, `Equatable`, `Sendable`. Write `nonisolated` on each nested type too, those of Task 2's `StallRule` and Task 5's `LastMinute` included, as `InUseReport` does: the target's default is the main actor.

*(uncompiled)*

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
  enum Fault: String {
    case gap, epochChange, repair, snapshotOvertaken, readOvertaken, staleRead, liveTextCut, unknown
  }
  struct Entry {
    enum Kind: String { case stall, phase, fault, open, turn, unknown }
    var kind: Kind; var before: Int      // microseconds before the command, in whole seconds
    var phase: StallPhase?; var size: SizeBand?; var wall: Int?; var cpu: Int?
    var fault: Fault?; var open: OpenRecord?; var turn: TurnRecord?
  }
  var build: BuildIdentity; var day: Int; var entries: [Entry]     // oldest first
}
```

  On `InUseReport`: `var felt: [SlowMoment] = []`; on `Build`: `var stalls: [StallSummary] = []`, `var opens: [OpenRecord] = []`, `var turns: [TurnRecord] = []`. The defaults keep the two calls of `Build(id:firstDay:faults:)` compiling (`add` in `InUseReport.swift`, and `aBuildThatLacksEveryFieldStillReads`). Each is also read in the existing `init(from:)`, by `decodeIfPresent`. And on `InUseReport`:

*(uncompiled)*

```swift
struct Gathered { var faults = Faults(); var stalls: [StallSummary] = []; var opens: [OpenRecord] = []
                  var turns: [TurnRecord] = []; var felt: [SlowMoment] = []; var isEmpty: Bool { get } }
mutating func add(gathered: Gathered, to id: BuildIdentity, day: Int)
static let maximumRecords = 100, maximumMoments = 10
```
  Step 3's `add(_ faults:to:day:)` stays and calls this one. The new one has a label: without it `report.add(.init(), to: last, …)` in `theCapsHold` would fit both.

- [ ] **Step 1: Write the failing tests** in `InUseReportTests`

*(uncompiled)*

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
    report.add(gathered: gathered, to: build, day: 20_261_231)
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
  let data = try #require(full().encoded())
  print("A full report is \(data.count) bytes")  // for the gate record
  #expect(data.count < 1_000_000, "\(data.count) bytes")
}
```

`full()` is a new private helper of the suite, an instance method since it calls `id(_:debug:)`, which is one: 4 builds, at most one of them Debug, each with every phase and band but `.unknown` (20 summaries), 100 opens and 100 turns with every field set; 10 moments of 200 entries, a tenth of them holding an open or a turn. Extend `everyStringIsAnEnumOrTheBinary` to run over `full()` as well: add the new keys to `keys`, and to `strings` every new enum's raw values and the `binary` of each of its builds and moments.

- [ ] *(skipped)* **Step 2: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'InUseReportTests'`
Expected: does not compile, "cannot find 'Spread' in scope".

- [ ] **Step 3: Implement the types and the report's fields.** Decode each with `decodeIfPresent` and its default, as step 3 does. `Spread` refuses a `counts` that has not nine numbers by decoding as empty. If `aFullReportIsSmall` fails, stop: the spec's answer is a file-backed `LocalPreferences`, which is a decision, not a smaller test.

- [ ] *(read from CI)* **Step 4: Run them to see them pass.** Same command. Expected: PASS, step 3's tests unchanged.

- [ ] **Step 5: Lint and commit** `Add stalls, opens, turns and slow moments to the report`

---

### Task 2: The stall rule and the meter, with its positive control

> **Nothing is built or run here.** The Mac is held, so CI is the first compile and the only run, and no test can be seen to fail first. Skip a step marked *(skipped)*. One marked *(read from CI)* is the controller's, once Tasks 1 to 7 are pushed: the task ends without it. The Swift below is uncompiled text: where it does not fit the code, keep what it is for and say so. Find each place by the statement, not the line.

**Files:**
- Create: `Sources/WorkspaceUI/InUse/StallRule.swift`, `Sources/WorkspaceUI/InUse/MainThreadStalls.swift`
- Test: create `Tests/WorkspaceUITests/StallRuleTests.swift`, `Tests/WorkspaceUITests/MainThreadStallTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:

*(uncompiled)*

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
  func start()      // idempotent; starts again after `stop`
  func stop()       // removes both observers and drops the span under way
}
```

- [ ] **Step 1: Write the failing rule tests**

*(uncompiled)*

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

- [ ] **Step 2: Write the positive control.** No number from the meter is believed until these pass (and, by the plan's constraints, none is evidence until the Release control has passed too).

A loop with no timer and no source returns without waiting, and the main queue does not count in a loop nested in a main-actor job. So every test that turns the loop holds a port in it for as long as it runs (from knowledge of CoreFoundation, not run). The repository's other tests that turn the loop have a hosted window; this suite has none. The two controls take a round, so that one CI run gives three of each.

*(uncompiled)*

```swift
/// The real observers on the real main loop. Lower bounds only: other suites share the main thread.
@Suite(.serialized) @MainActor struct MainThreadStallTests {
  /// A class, since the timer's block is `@Sendable` and may not capture a `var`.
  private final class Seen {
    var spans: [StallRule.Span] = []
    var worked = false
    var done = false
  }

  /// What the loop waits on: with no timer and no source it would return at once. The caller removes it.
  private func heldPort() -> Port {
    let port = Port()
    RunLoop.main.add(port, forMode: .common)
    return port
  }

  /// Runs `work` inside the loop, after a wake, and turns the loop until the meter has seen a wait after it.
  private func spans(during work: @escaping @MainActor () -> Void) -> [StallRule.Span] {
    let port = heldPort()
    defer { RunLoop.main.remove(port, forMode: .common) }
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

  @Test(arguments: 0..<3) func aBlockedThreadIsWallWithoutCPU(_ round: Int) {
    let found = spans { usleep(100_000) }
    #expect(found.contains { $0.wall - $0.cpu >= .milliseconds(90) }, "\(found)")
  }

  @Test(arguments: 0..<3) func aBusyThreadIsBoth(_ round: Int) {
    let found = spans {
      let start = cpuTime()
      while cpuTime() - start < 100_000_000 {}
    }
    #expect(found.contains { $0.wall >= .milliseconds(100) && $0.cpu >= .milliseconds(100) }, "\(found)")
  }

  /// With nothing else to do, the loop turns once more when asked, not at the next event.
  @Test func anotherTurnComesWhenAsked() {
    let port = heldPort()
    defer { RunLoop.main.remove(port, forMode: .common) }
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

  @Test func aStoppedMeterSaysNothing() throws {
    let port = heldPort()
    defer { RunLoop.main.remove(port, forMode: .common) }
    var heard = 0
    let meter = MainThreadStalls(
      onSpan: { _ in heard += 1 },
      onWait: {
        heard += 1
        return false
      })
    meter.start()
    defer { meter.stop() }
    for _ in 0..<1_000 where heard == 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    try #require(heard > 0, "the meter never ran")
    meter.stop()
    heard = 0
    for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    #expect(heard == 0)
  }
}
```

- [ ] *(skipped)* **Step 3: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'StallRuleTests|MainThreadStallTests'`
Expected: does not compile, "cannot find 'StallRule' in scope".

- [ ] **Step 4: Implement both.** `MainThreadStalls` makes two `CFRunLoopObserver`s on `CFRunLoopGetMain()` in `.commonModes`: `.afterWaiting` at order `CFIndex.min`, and `.beforeWaiting` at order 2,000,001, after Core Animation's (the pattern of `Tests/iOSLayout/Harness/DrawnScreens.swift:22-29`, but **without** its `.exit`). Wall is `SuspendingClock`, CPU `clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)`. When `onWait` answers true, call `CFRunLoopWakeUp(CFRunLoopGetMain())`; if `anotherTurnComesWhenAsked` fails with that, queue an empty `CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)` before the wake-up; not `DispatchQueue.main.async`, which a nested loop does not serve. `StallRule`'s comment says what a span is not: a frame rate, the render server or the GPU; and that a nested loop in a mode that is not common is seen as wall without CPU.

- [ ] *(read from CI)* **Step 5: Run them to see them pass.** Same command. Expected: PASS, each control in all three rounds.

- [ ] **Step 6: Lint and commit** `Measure how long the main thread goes without waiting`

---

### Task 3: Spans of a thread's opening

> **Nothing is built or run here.** The Mac is held, so CI is the first compile and the only run, and no test can be seen to fail first. Skip a step marked *(skipped)*. One marked *(read from CI)* is the controller's, once Tasks 1 to 7 are pushed: the task ends without it. The Swift below is uncompiled text: where it does not fit the code, keep what it is for and say so. Find each place by the statement, not the line.

**Files:**
- Create: `Sources/WorkspaceUI/InUse/InUseRecorder+Spans.swift`
- Modify: `Sources/WorkspaceUI/InUse/InUseRecorder.swift`; `Sources/WorkspaceUI/WorkspaceModel.swift` (`openThread(id:from:whilePresented:)` 1585, `loadDetail` 1686)
- Test: create `Tests/WorkspaceUITests/InUseSpanTests.swift`

**Interfaces:**
- Consumes: `OpenRecord`, `Gathered` (Task 1); step 3's `InUseRecorder` (`isOn`, `report()`, `flush()`); `ScriptedTransport`, `Phone.macModel`, `PhoneFixture.thread`, `TestClock`, `waitUntil`.
- Produces, on `InUseRecorder`:

*(uncompiled)*

```swift
var clock: any Clock<Duration>             // step 3's, now settable: writes and spans both use it
struct OpenMark: Equatable { fileprivate let number: Int }
func openPressed(threadId: String) -> OpenMark             // ends a running open as superseded
func openReached(_ stage: OpenRecord.Stage, _ mark: OpenMark?)
func openPublished(_ mark: OpenMark?, items: Int, prepared: Bool)
func openLeft(_ mark: OpenMark, superseded: Bool)          // an open that never published
func loopWaited() -> Bool                                  // true: one more turn is wanted
var isOpening: Bool { get }
func interrupt()                                           // marks every running record, open and turn
public var isSeen: Bool                                    // default true; false interrupts
```
  A nil or ended mark does nothing. `loadDetail` gains `span: InUseRecorder.OpenMark? = nil`.

- [ ] **Step 1: Write the failing tests**

*(uncompiled)*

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

- [ ] *(skipped)* **Step 2: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'InUseSpanTests'`
Expected: does not compile, "has no member 'isOpening'".

- [ ] **Step 3: Implement the recorder's side.** Step 3's `unsaved: Faults` becomes `unsaved: InUseReport.Gathered`. Read time through one closure made from `clock` (open the existential once: `func reader<C: Clock<Duration>>(_ clock: C) -> () -> Duration`), remade when `clock` is set.

Stored state cannot be in an extension, and `clock`, `unsaved`, `write` and `count` are private to `InUseRecorder.swift`. Declare the running opens and turns in the class, internal; `InUseRecorder+Spans.swift` holds only functions and the small types. `clock` becomes an internal `var`. `count(_:)` keeps its signature and goes through a new internal `gather(_ change: (inout InUseReport.Gathered) -> Void)`, which the extension calls and which starts the timed write as `count` does now. (Task 5's short spans start no write, so `spanEnded` is in the class and adds to `unsaved` itself.) `flush`, `report` and `forgetUnsaved` use `unsaved.isEmpty` and an empty `Gathered` where they name `Faults()`, and `report` calls `add(gathered:to:day:)`.

One open runs at a time. `first` comes from a `Set<String>` of thread ids kept in memory only. `loopWaited` counts waits after `openPublished` and settles at the second; with nothing published it is one optional check and answers false. `isSeen` set to false calls `interrupt()`, and a record that begins while `isSeen` is false begins interrupted: an open published while nobody looks settles only once the app is seen again, which can be hours later.

- [ ] **Step 4: Add the model's calls**

| Where | Call |
|---|---|
| `openThread`, after the first `guard current()` | `let span = inUse.openPressed(threadId: id)` and `defer { inUse.openLeft(span, superseded: selectedThreadId != id) }` |
| `openThread`, the last line inside the branch that saves the old draft (after its `guard current(), ticket == navigationGeneration`) | `inUse.openReached(.draftSaved, span)` |
| `openThread`, its call of `loadDetail` | pass `span: span` |
| `loadDetail`, after the whole `if let ready … else …` that gives `read` its value, before `guard currentRead()` | `inUse.openReached(.read, span)` |
| `loadDetail`, once `draft` has its value, before the `guard` after it | `inUse.openReached(.draftRead, span)` |
| `loadDetail`, right after `detail = next`, beside `openInterval.end(…)`. `reconcileThread` and the refetch publish after a read too, and get no call | `inUse.openPublished(span, items: next.items.count, prepared: ready != nil)` |

The calls stand beside D-448's marks and replace none. Add no mark and no second signposter (`GlyphTests.theSignposterIsInOneFile`). D-448's `open` also marks refreshes; an `OpenRecord` is only a press.

`openLeft` does nothing once the detail was published: the record then ends when it settles. An open refused by the first guard starts no record. A thread that is gone (`not_found`) drops the selection, so its record reads `superseded`, not `failed`; neither is counted in the words.

- [ ] *(read from CI)* **Step 5: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'InUseSpanTests|InUseRecorderTests|InUseCountTests|AttentionModelTests|SessionBrowserTests|ThreadOpenRequestTests|ThreadTabsModelTests'`
Expected: PASS.

- [ ] **Step 6: Lint and commit** `Time each stage of opening a thread`

---

### Task 4: Spans of a turn

> **Nothing is built or run here.** The Mac is held, so CI is the first compile and the only run, and no test can be seen to fail first. Skip a step marked *(skipped)*. One marked *(read from CI)* is the controller's, once Tasks 1 to 7 are pushed: the task ends without it. The Swift below is uncompiled text: where it does not fit the code, keep what it is for and say so. Find each place by the statement, not the line.

**Files:**
- Modify: `Sources/WorkspaceUI/InUse/InUseRecorder+Spans.swift`; `Sources/WorkspaceUI/WorkspaceModel.swift` (`init` 823, `send` 2396, `applyToDetail` 2971 and its `.messageDelta`); `Sources/WorkspaceUI/SendState.swift` (`relaySend` 443, `startThread` 471, `attempt` 523, `accept` 590, `lookUp`'s `.didNotReach` 738); `Sources/WorkspaceUI/Streaming/MessageStreamStore.swift` (`append`)
- Test: `Tests/WorkspaceUITests/InUseSpanTests.swift`

**Interfaces:**
- Consumes: `TurnRecord` (Task 1), the recorder's time (Task 3), step 3's `heard(_:)` and `watch(_:)`, `Phone.macModel(streams:)` (step 1), `ManualTicker`.
- Produces, on `InUseRecorder`:

*(uncompiled)*

```swift
func sendPressed(_ key: String, threadId: String, kind: ConnectionKind?)
func sendAccepted(_ key: String, turnId: String, joined: Bool)
func sendRefused(_ key: String)                 // no turn was made: the record goes
func deltaHeard(threadId: String, paced: Bool)
func textShown(threadId: String?)
```
  `heard(_:)` also notes a running turn's first event and its end. On `MessageStreamStore`: `@ObservationIgnored var onShown: (@MainActor () -> Void)?`, called where `revision` is raised (`stream.onReveal` in `append`), never in the ticker.

- [ ] **Step 1: Write the failing tests** in `InUseSpanTests`. Give `model(_:)` a `streams: MessageStreamStore = MessageStreamStore()` parameter that it passes on.

*(uncompiled)*

```swift
  private func turns(_ model: WorkspaceModel) -> [TurnRecord] {
    model.inUse.report().builds.last?.turns ?? []
  }

  private func event(
    _ kind: EventKind, _ id: String, role: DisplayItemRole = .assistant
  ) throws -> AdapterEvent {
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

  These are the phone's calls and a thread start's, which the tests above do not reach (five rows of Step 4's table), and the recorder's own rules:

*(uncompiled)*

```swift
  /// Sends "Go" from the phone; the link loses the answer, and the lookup 30 s after the tap says `found`.
  private func sendUnanswered(
    _ transport: ScriptedTransport, lookup: (PendingSend) -> ScriptedTransport.Reply
  ) async throws -> (model: WorkspaceModel, sent: PendingSend) {
    transport.script(.turnSend, [PhoneFixture.notConfirmed("timeout")])
    let model = try await PhoneFixture.model(transport, clock: clock)
    model.inUse.clock = clock
    model.composerText = "Go"
    await model.send()
    let sent = try #require(model.pendingSends["t1"])
    try #require(sent.state == .notConfirmed)
    transport.script(.turnLookup, [lookup(sent)])
    clock.advance(by: .seconds(30))
    return (model, sent)
  }

  /// The wait is the owner's: from the tap to the lookup that found the turn.
  @Test func aRelayedSendIsTimedThroughItsLookup() async throws {
    let (model, sent) = try await sendUnanswered(PhoneFixture.transport()) {
      PhoneFixture.lookup(.found, PhoneFixture.turn("turn-9", operationId: $0.id))
    }
    try await waitUntil("found") { model.pendingSends["t1"]?.state == .accepted(turnId: "turn-9") }
    model.apply(
      PhoneFixture.turnEvent(
        .turnFinished, PhoneFixture.turn("turn-9", operationId: sent.id, status: .terminal)))
    #expect(
      turns(model) == [
        TurnRecord(kind: .codex, outcome: .completed, accepted: 30_000_000, ended: 30_000_000)
      ])
    await model.disconnect()
  }

  @Test func aSendThatDidNotReachIsNoTurn() async throws {
    let (model, sent) = try await sendUnanswered(PhoneFixture.transport()) { _ in PhoneFixture.lookup(.none) }
    try await waitUntil("did not reach") { model.pendingSends["t1"]?.state == .didNotReach }
    model.apply(
      PhoneFixture.turnEvent(
        .turnFinished, PhoneFixture.turn("turn-9", operationId: sent.id, status: .terminal)))
    #expect(turns(model).isEmpty)
    await model.disconnect()
  }

  @Test func aStartedThreadsTurnIsTimed() async throws {
    let transport = PhoneFixture.transport()
    transport.set(environments: [PhoneFixture.environment])
    let model = try await PhoneFixture.model(transport, clock: clock, open: nil)
    model.inUse.clock = clock
    transport.script(.threadStart, [.hold])
    let starting = Task {
      await model.startThread(environmentId: "p1", connectionId: "c1", folder: nil, text: "Go")
    }
    try await waitUntil("starting") { transport.heldCount(.threadStart) == 1 }
    let sent = try #require(model.pendingSends.values.first)
    let thread = PhoneFixture.thread(sent.threadId)
    transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
    clock.advance(by: .milliseconds(40))
    transport.release(.threadStart, with: Phone.started(thread, sent.id))  // names the turn `turn-1`
    _ = await starting.value
    model.apply(
      PhoneFixture.turnEvent(
        .turnFinished,
        PhoneFixture.turn("turn-1", in: thread.id, operationId: sent.id, status: .terminal)))
    #expect(
      turns(model) == [TurnRecord(kind: .codex, outcome: .completed, accepted: 40_000, ended: 40_000)])
    await model.disconnect()
  }

  // MARK: The recorder alone

  private func bareRecorder() -> InUseRecorder {
    InUseRecorder(preferences: InMemoryPreferences(), clock: clock)
  }

  /// The end of turn `u<n>` of thread `t<n>`.
  private func end(of number: Int) -> AdapterEvent {
    PhoneFixture.turnEvent(
      .turnFinished,
      PhoneFixture.turn("u\(number)", in: "t\(number)", operationId: "op", status: .terminal))
  }

  @Test func atMostTwentyTurnsRun() {
    let recorder = bareRecorder()
    for number in 1...21 {
      recorder.sendPressed("s\(number)", threadId: "t\(number)", kind: .codex)
      recorder.sendAccepted("s\(number)", turnId: "u\(number)", joined: false)
      clock.advance(by: .milliseconds(1))
    }
    for number in 1...21 { recorder.heard(end(of: number)) }
    // The first would have ended after 21 ms: it was dropped.
    let ended = (recorder.report().builds.last?.turns ?? []).compactMap(\.ended)
    #expect(ended == (1...20).reversed().map { $0 * 1_000 })
  }

  /// A send that joined shares its turn with the one that made it.
  @Test func twoSendsOfOneTurnBothEnd() {
    let recorder = bareRecorder()
    for (key, joined) in [("s1", false), ("s2", true)] {
      recorder.sendPressed(key, threadId: "t1", kind: .codex)
      recorder.sendAccepted(key, turnId: "u1", joined: joined)
    }
    recorder.heard(end(of: 1))
    let turns = recorder.report().builds.last?.turns ?? []
    #expect(turns.map(\.joined) == [false, true] && turns.allSatisfy { $0.outcome == .completed })
  }

  @Test func anotherClientInterruptsTheRunningTurns() {
    let recorder = bareRecorder()
    recorder.sendPressed("s1", threadId: "t1", kind: .codex)
    recorder.sendAccepted("s1", turnId: "u1", joined: false)
    recorder.watch(WorkspaceClient(transport: ScriptedTransport()))
    recorder.heard(end(of: 1))
    #expect(recorder.report().builds.last?.turns.map(\.interrupted) == [true])
  }

  /// A turn's times are not the wire's after a gap. An open's are its own read's.
  @Test func aRepairInterruptsTheRunningTurn() {
    let recorder = bareRecorder()
    recorder.sendPressed("s1", threadId: "t1", kind: .codex)
    recorder.sendAccepted("s1", turnId: "u1", joined: false)
    let mark = recorder.openPressed(threadId: "t2")
    recorder.repairTaken()
    recorder.heard(end(of: 1))
    recorder.openPublished(mark, items: 0, prepared: false)
    while recorder.loopWaited() {}
    let build = recorder.report().builds.last
    #expect(build?.turns.map(\.interrupted) == [true])
    #expect(build?.opens.map(\.interrupted) == [false])
  }
```

  The file imports `WorkspaceClient` and `WorkspaceProtocol`. `aSendThatDidNotReachIsNoTurn` is a guard: it would pass if nothing were recorded.

- [ ] *(skipped)* **Step 2: Run them to see them fail.** `./Scripts/test-swift.sh --filter 'InUseSpanTests'`. Expected: does not compile, "has no member 'sendPressed'".

- [ ] **Step 3: Implement the recorder's side.** Rules the tests do not show:
  - At most 20 records run; the oldest is dropped unsaved, so a turn whose end never comes does not leak.
  - A record ends only on `.turnFinished` whose `turnId` is its own. While a send of that thread waits for its acceptance, the ends heard are kept by turn id until it comes or is refused; otherwise none is kept. The outcome is the event's `payload["turn"]`'s.
  - An event or a delta counts for every running record of its thread: a send that joined shares the turn with the one that made it.
  - First event: `messageStarted`, `messageDelta`, `messageCompleted`, `toolStarted`, `toolCompleted` or `runtimeRequestOpened`, unless `payload["displayItem"]["role"]` is `user`.
  - `text` is `.delta` with a first delta; else `.reread` for `b4` and `agentProtocol`; else `.none`.
  - `watch(_:)`, when the client is another one, and `repairTaken()` interrupt the running turns, and no open. A new connection may never bring their ends; after a gap an event may be lost and the rest wait for the snapshot (D-441), so their times are not the wire's. `heard(_:)` still runs for an event that a snapshot already counts, as it should.
  - `paced` is the pacing at the record's first delta. It can change during a turn (D-453).

- [ ] **Step 4: Add the calls**

| Where | Call |
|---|---|
| `send()`, once the text is known not to be empty (the Mac) | `sendPressed` with a fresh UUID string and the thread's connection's kind |
| `send()`, on the answer | `sendAccepted(joined: itemId != nil)`, so its `perform` returns the whole `TurnSend.Result`; `sendRefused` when it is nil |
| `relaySend`, `startThread`, where the `PendingSend` is stored | `sendPressed(send.id, …)`; `startThread` uses its `connection.kind` |
| `accept(threadId:id:as:turnId:)`, after its guard | `sendAccepted(id, turnId: turnId, joined: send.itemId != nil)`; a second call does nothing |
| `attempt` and `lookUp`, where the state becomes `.refused` or `.didNotReach` | `sendRefused(id)`; `.notConfirmed` keeps the record, since a lookup can still find its turn |
| `applyToDetail`, `.messageDelta`, inside the `if let itemId, let delta` and only when `delta` is not empty, **before** `streams.append` | `inUse.deltaHeard(threadId: current.thread.id, paced: streams.pacing == .paced)` |
| `init`, beside step 3's `onEndBurst` | `streams.onShown`, weakly, calling `inUse.textShown(threadId: detail?.thread.id)` |

Before the append matters: an immediate reveal happens inside it. A retry of a kept send does not press again: the time is the owner's wait.

- [ ] *(read from CI)* **Step 5: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'InUseSpanTests|SendStateTests|LocalSendDraftTests|NewThreadDraftTests|MessageStreamStoreTests|InUseCountTests|InUseRecorderTests'`
Expected: PASS.

- [ ] **Step 6: Lint and commit** `Time each stage of a sent turn`

---

### Task 5: The meter recorded, the last minute, and the two apps

> **Nothing is built or run here.** The Mac is held, so CI is the first compile and the only run, and no test can be seen to fail first. Skip a step marked *(skipped)*. One marked *(read from CI)* is the controller's, once Tasks 1 to 7 are pushed: the task ends without it. The Swift below is uncompiled text: where it does not fit the code, keep what it is for and say so. Find each place by the statement, not the line.

**Files:**
- Create: `Sources/WorkspaceUI/InUse/LastMinute.swift`
- Modify: `Sources/WorkspaceUI/InUse/InUseRecorder.swift`; `Sources/WorkspaceUI/WorkspaceModel.swift` (beside `inUse`)
- Modify: `Apps/macOS/B4App/B4AppMac.swift` (`applicationDidFinishLaunching`, beside `wakeObserver`), `Apps/iOS/B4App/MirrorHost.swift` (`makeModel` 222, `enter(_:)` 752)
- Test: `Tests/WorkspaceUITests/InUseRecorderTests.swift`, `Tests/WorkspaceUITests/MarkdownViewTests.swift`

**Interfaces:**
- Consumes: Tasks 1 to 4; step 3's `CountingPreferences`; `SourceScan.code(in:)` (step 2); `RenderWork.counts(of:)` (step 1).
- Produces:

*(uncompiled)*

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

*(uncompiled)*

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

  /// Stopped while the app cannot be seen, not only deaf: an open published just before settles when it is
  /// seen again. The test above would pass with the observers still installed.
  @Test func anUnseenMeterSettlesNothing() throws {
    let port = Port()  // a loop with no timer and no source returns without waiting
    RunLoop.main.add(port, forMode: .common)
    defer { RunLoop.main.remove(port, forMode: .common) }
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
    recorder.startMeter { StallContext(phase: .opening, size: .upTo12) }
    defer { recorder.stopMeter() }
    let mark = recorder.openPressed(threadId: "t1")
    recorder.openPublished(mark, items: 3, prepared: false)
    recorder.isSeen = false
    for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    #expect(recorder.isOpening)
    recorder.isSeen = true
    for _ in 0..<1_000 where recorder.isOpening {
      RunLoop.main.run(until: Date().addingTimeInterval(0.005))
    }
    let open = try #require(recorder.report().builds.last?.opens.last)
    #expect(open.outcome == .settled && open.interrupted)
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

  Beside `aTokenDoesNotRerunTheGrouping` in `MarkdownViewTests` (inside its `#if DEBUG`), with that test's body moved into a helper both call, as step 10 left it: with `simulatesVisibleWindow: true`, and `\._accessibilityReduceMotion` false on the view, with its `#expect(streams.pacing == .paced)` (GitHub's Macs have Reduce Motion on). The first test keeps its name: `Scripts/tests/test_swift_batches.py:91` names it. The new one also holds a port in the main loop, as `MainThreadStallTests` does, put in and taken out by synchronous helpers like `turnRunLoop`, which the async test may call:

*(uncompiled)*

```swift
/// F2's guard: recording what the main thread does draws nothing.
@Test func recordingAddsNoProjection() async throws {
  let recorder = InUseRecorder(preferences: InMemoryPreferences())
  recorder.startMeter { StallContext(phase: .streaming, size: .upTo200) }
  defer { recorder.stopMeter() }
  let port = Self.holdPort()  // as `MainThreadStallTests.heldPort`
  defer { Self.letGo(port) }
  try await tokensRerunNoGrouping(recording: recorder)  // sets the store's `onShown` to the recorder's
  #expect(recorder.report().builds.last?.stalls.isEmpty == false, "the meter never ran")
}
```

- [ ] *(skipped)* **Step 2: Run them to see them fail.** `./Scripts/test-swift.sh --filter 'InUseRecorderTests|recordingAddsNoProjection'`. Expected: does not compile, "has no member 'spanEnded'".

- [ ] **Step 3: Implement.**
  - `LastMinute` prunes on `note`. A `.phase` entry is noted before the span's own when the phase at a span's end differs from the one before. Each fault of `SlowMoment.Fault` notes one where step 3 counts it (end bursts are no fault): `readMerged` notes a `staleRead` only when `refused` is true, and `readLanded` and `snapshotAnswered` theirs only when overtaken, since all three also run with nothing wrong. `collect()` notes one `gap` and one `epochChange` at most each time it finds more of them. An open or turn is noted when it ends.
  - `keepMoment` collects, freezes the minute **first of all else**, then adds the running records at the end, with outcome nil and `before` 0, appends it to `felt` and flushes. It works with no meter and with nothing to say.
  - `writeIsDue` is true while a timed write waits. The span in which the report was written is the recorder's own work: it is not counted and starts no write. `clear()` also empties the last minute and forgets its last phase; `isOn` false records none of this.
  - `startMeter` makes one `MainThreadStalls` whose `onWait` is `loopWaited`. `isSeen` false interrupts the running records and stops the meter, which removes both observers. `isSeen` true starts it again if `startMeter` was called and `stopMeter` was not; so `startMeter` while `isSeen` is false starts it only then. `stop()` drops the span under way. `spanEnded` still records nothing while `isSeen` is false.
  - `startStallMeter` gives the context, holding the model weakly: `isStreaming` is `activeTurns[selectedThreadId]?.status == .running`, the size is `detail?.items.count ?? 0`. All are constant-time: this runs at every wait of the main thread.

- [ ] **Step 4: Wire the apps.**
  - Mac, in `applicationDidFinishLaunching` after `wakeObserver`: keep an `AppVisibility` that sets `sharedModel.inUse.isSeen`, and call `sharedModel.startStallMeter()`; observe `NSWorkspace.willSleepNotification` (on `NSWorkspace.shared.notificationCenter`) and call `sharedModel.inUse.interrupt()`, which becomes `public`. Keep the tokens as `wakeObserver` is kept. The sleep observer's block is on the main queue and acts at once by `MainActor.assumeIsolated`, not in a `Task` as `wakeObserver` does: a task made as the Mac falls asleep can run after it wakes.
  - Mac: `AppVisibility`, beside `WindowVisibility` in `Theme/WindowVisibility.swift`, is whether any titled window of the app can be seen. Not `NSApp.occlusionState`: the menu bar item has a window of the app's own, so that stays on with every window closed. What AppKit says at launch is not checked. If it says "not seen" before the first window shows, an open made then is left out of the medians, which is the safe side.
  - iPhone: in `makeModel`, `model.inUse.isSeen = UIApplication.shared.applicationState != .background`, then `model.startStallMeter()`. A push can launch the app with nobody looking; `enter(.active)` sets it true. In `enter(_:)`, `isSeen` is false for `.background`, set **before** step 3's `flush()`, and true for `.active` and `.inactive`.

- [ ] *(read from CI)* **Step 5: Run them to see them pass**, then build both apps

```bash
./Scripts/test-swift.sh --filter 'InUse|MarkdownViewTests|MainThreadStallTests|PrivacyManifestTests'
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS' -quiet
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator' -quiet
```
Those are the commands for a free Mac. CI runs the same tests and builds both apps in Debug in its own steps. Expected: PASS, and both succeed.

- [ ] **Step 6: Lint and commit** `Record stalls and keep the last minute`

- [ ] **Step 7a: The control in CI, in Debug.** *(The controller's, after Task 7. Not part of this task's turn, and no reason to hold Tasks 6 and 7.)* What matters is whether a key press and a tap are inside a span, which the build configuration does not decide. Push one commit on top, marked temporary, with the harness edits below and the two UI tests: the smoke job and the layout job run them on GitHub's Macs. Each test asserts the numbers, gives them in its failure's words and attaches the JSON, since CI keeps both result bundles. Expected, each time: at least five more spans above 100 ms in the wall buckets than before the presses (on the iPhone the "before" is an empty report), and at least 450 ms more wall time than CPU time. `onlyTheAppsStartTheMeter` fails on that commit by design. Then revert it, and whatever commit mended it, newest first (`git revert 4b7130b1 9f0b2b0b`). Main has been merged in since, so check instead that `git grep -nE 'StallControl|STALL_CONTROL|say_control' -- Sources Apps Tests Scripts` and `git diff origin/main HEAD -- Scripts Sources/WorkspaceUI/Sidebar Tests/iOSLayout/Harness Tests/macOSSmoke/Harness` print nothing.
  - The numbers were read and are missing: **stop, do not merge, and report.** The meter does not see input.
  - The harness itself failed (no file, no launch, a key that did not arrive): mend it once. If it fails again, drop it and record 7a as not done. A harness that fails is not a meter that is blind.
  - Say in the gate record what 7a is: Debug, in a test harness, on GitHub's runners. It is no Release control and makes no number evidence.

- [ ] **Step 7b: The control by hand, in Release. Deferred:** it needs a free Mac, and its Mac half the owner's explicit yes. The iPhone half runs in a Simulator and takes no screen. It holds neither Tasks 6 to 8 nor the merge. Until it has passed, no number from the meter is evidence. The edits and the numbers are 7a's; if they are missing here, the meter's numbers are not used and it is mended or turned off. Neither harness has been built in Release before.

  **The two harnesses, for both steps** (the apps are not used: their Release bundle ids are the owner's prod ones). All edits are temporary: `git status --short Sources Tests` prints nothing after them.
  - Mac (7b takes the screen: ask first): in `Tests/macOSSmoke/Harness/SmokeApp.swift`, after `model.preferences` is set in `init`, call `model.startStallMeter()` and add a local key monitor. F13 runs `usleep(100_000)`; F14 calls `model.inUse.flush()` and writes `model.preferences.data(forKey: "inUse")` to `/tmp/b4app-in-use-mac.json`. A temporary UI test in `Tests/macOSSmoke/UITests`, set up as `testPaletteAndSlashByKeyboard` is, presses F14 and keeps that file as the "before", presses F13 five times, then F14. For 7b run: `./Scripts/test-macos-smoke.sh -configuration Release -only-testing:WorkspaceSmokeTests/<the test>`.
  - iPhone: in `Tests/iOSLayout/Harness/LayoutApp.swift`, call `model.startStallMeter()` after the model is made. In `openFromSidebar` (`Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift:123`), as its first line and **before** its `Task`, so it blocks the tap itself, add `usleep(100_000)`; after its `openThread`, inside the `Task`, sleep one second and write `inUse.storedJSON()` to `/tmp/b4app-in-use-ios.json`. A temporary UI test taps a thread's row and goes Back, five times. Whether that test can read a file the app wrote in `/tmp` is not checked; an accessibility value does as well. For 7b run: `./Scripts/test-ios-layout.sh -configuration Release ENABLE_TESTABILITY=YES -only-testing:WorkspaceLayoutTests/<the test>` (three harness files import `WorkspaceUI` as `@testable`, which Release refuses without it).
  - 7a uses neither `-configuration Release` nor `-only-testing`: CI runs its whole jobs.
  - A real iPhone needs a TestFlight build; leave it for the owner and say so.

---

### Task 6: "That felt slow"

> **Nothing is built or run here.** The Mac is held, so CI is the first compile and the only run, and no test can be seen to fail first. Skip a step marked *(skipped)*. One marked *(read from CI)* is the controller's, once Tasks 1 to 7 are pushed: the task ends without it. The Swift below is uncompiled text: where it does not fit the code, keep what it is for and say so. Find each place by the statement, not the line.

**Files:**
- Modify: `Sources/WorkspaceUI/Palette/CommandCatalog.swift` (ids 10-40, `all`, `commands(for:)` 246, `slashCommands` 291, `availability` 443-466, `run` 628), `Sources/WorkspaceUI/Palette/SlashCommands.swift` (166, 312)
- Test: `Tests/WorkspaceUITests/PaletteTests.swift` (582, 868 and new), `Tests/macOSSmoke/UITests/PaletteSmokeTests.swift` (182-184, 216, 228), `Tests/iOSLayout/UITests/GlassComposerTests.swift` (519, 672)

**Interfaces:**
- Consumes: `InUseRecorder.keepMoment()` (Task 5), `Glyph.diagnostics`.
- Produces: `CommandID.feltSlow` (`"workspace.feltSlow"`), slash name `slow`.

- [ ] **Step 1: Write the failing tests** in `SlashControllerTests`

*(uncompiled)*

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

  Update the pinned lists: `"/slow"` after `"/new"` in `onlyASlashTypedIntoAnEmptyDraftOpensCompletions` and in `aRuntimesCommandsFollowTheAppsOnItsOwnThreads`. In `PaletteSmokeTests` each of the three counts of 8 (182, 216, 228) becomes 9, and positions 6 and 7 (183, 184) become 7 and 8; `/pin` stays at 2. The last row is then below the card's fold, and still in the tree, since the rows are in a plain `VStack`. In `Tests/iOSLayout/UITests/GlassComposerTests.swift` the thread's case becomes `("thread", "detail", 7)` (519) and `count: 6 + 2` becomes `7 + 2` (672). The new-thread counts stay 3.

- [ ] *(skipped)* **Step 2: Run them to see them fail.** `./Scripts/test-swift.sh --filter 'SlashControllerTests|CommandCatalogTests'`. Expected: does not compile, "has no member 'feltSlow'".

- [ ] **Step 3: Implement.**
  - The definition, last of the workspace's: title "That felt slow", `symbol: .diagnostics`, aliases `["slow", "lag", "stutter"]`, `slash: "slow"`, no shortcut, no argument.
  - `commands(for: .workspace)`: last, on the Mac only. The iPhone has it through `/slow` and Diagnostics.
  - `slashCommands`: `[.newThread, .feltSlow]` where `[.newThread]` is, still not for `.draft`.
  - `availability`: in the case that answers `.available` before the link check.
  - `run`: `case (.feltSlow, _)` calls `inUse.keepMoment()` before anything else and returns the words.
  - `SlashController`: one private rule for both places, `private func commandTarget(_ id: CommandID) -> CommandTarget`: `.workspace` for `.newThread` and `.feltSlow`, else `target`.

- [ ] *(read from CI)* **Step 4: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'SlashControllerTests|CommandCatalogTests|PaletteModelTests|SlashListTests|SessionBrowserTests|GlyphTests'`, then `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/GlassComposerTests -only-testing:WorkspaceLayoutTests/ErrorNoticeTests` (the `/` list in a thread has one row more), then `./Scripts/test-macos-smoke.sh`. CI runs the layout and smoke suites.
Expected: PASS, the heights in `SlashListTests` unchanged (the counted lists are the draft's; `aLongListStaysInAShortThread` is a thread's and checks only that it fits).

- [ ] **Step 5: Lint and commit** `Add /slow to keep the last minute`

---

### Task 7: The words in Diagnostics

> **Nothing is built or run here.** The Mac is held, so CI is the first compile and the only run, and no test can be seen to fail first. Skip a step marked *(skipped)*. One marked *(read from CI)* is the controller's, once Tasks 1 to 7 are pushed: the task ends without it. The Swift below is uncompiled text: where it does not fit the code, keep what it is for and say so. Find each place by the statement, not the line.

**Files:**
- Modify: `Sources/WorkspaceUI/InUse/InUseSection.swift`
- Test: `Tests/WorkspaceUITests/InUseSectionTests.swift`

**Interfaces:**
- Consumes: Tasks 1, 5 and 6; step 3's `InUseSection.Fact`, `facts(_:coordinatorVersion:)`, `title(_:)`.
- Produces, static and pure on `InUseSection`:

*(uncompiled)*

```swift
static func time(_ microseconds: Int) -> String
static func summary(_ samples: [Int]) -> String
static func stallFacts(_ stalls: [StallSummary]) -> [Fact]
static func openFacts(_ opens: [OpenRecord]) -> [Fact]
static func turnFacts(_ turns: [TurnRecord]) -> [Fact]
static func momentFacts(_ moments: [SlowMoment]) -> [Fact]     // newest first
```

- [ ] **Step 1: Write the failing tests**

*(uncompiled)*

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
      .init(kind: .stall, before: 5, phase: .opening, wall: 320_000),
      .init(kind: .fault, before: 1, fault: .gap),
    ])
  let clean = SlowMoment(build: build, day: 20_270_102, entries: [])
  #expect(
    InUseSection.momentFacts([slow, clean]) == [
      .init(label: "2027-01-02", value: "No stall on the main thread"),
      .init(label: "2026-12-31", value: "2 stalls, worst 320 ms while opening, 1 fault"),
    ])
  #expect(InUseSection.momentFacts([]) == [])
  // Two moments of one day give two facts, under one label.
  #expect(InUseSection.momentFacts([clean, clean]).map(\.label) == ["2027-01-02", "2027-01-02"])
}
```

- [ ] *(skipped)* **Step 2: Run them to see them fail.** `./Scripts/test-swift.sh --filter 'InUseSectionTests'`. Expected: does not compile, "has no member 'time'".

- [ ] **Step 3: Implement the words.** Percentiles are nearest rank. Opens count when settled and not interrupted; turns when new and not interrupted. A wait is `OpenRecord.wait` for the open's stages ("Drawing it" is published to settled). A phase reads Opening, Streaming, Settling or Otherwise, in that order, then sizes rising; `.unknown` is not shown. "Worst" is a bucket's end, since the report keeps no single value. A moment's fault count follows a comma only when there is one, also after "No stall on the main thread"; its running open or turn is in Copy, not in the words.

- [ ] **Step 4: Draw them.** In `InUseSection`, this build and the build before each list their fault facts, then stalls, opens and turns. Under both: "Slow moments" with `momentFacts`, only when there are any; then the button "That felt slow" in `.llaOutline` beside Copy and Clear. It runs `model.run(.feltSlow, target: .workspace)` and reads the report again, as Clear does. The footnote gains the sense of the spec's last words (Main thread only): `Kept on this device. The app never sends it. Stalls are the main thread's only.` The recorder is still read nowhere in `body`, and `theSectionShowsWithoutACoordinatorAndReadsOnce` passes as it is.
  - Move `.disabled` from the `HStack` to Copy and Clear each. "That felt slow" is never disabled: on a fresh install there is no build yet.
  - The private `build(…)` takes the whole `InUseReport.Build?` in place of `Faults?`.
  - The moments' rows are identified by their position, not by `\.label`: two of one day have one label.

- [ ] *(read from CI)* **Step 5: Run them to see them pass.** `./Scripts/test-swift.sh --filter 'InUseSectionTests|InUseReportTests|ThreadDeleteDiagnosticsTests|GlyphTests'`. Expected: PASS.

- [ ] **Step 6: Lint and commit** `Show stalls, spans and slow moments in Diagnostics`

---

### Task 8: Its own cost, and the record

> **Nothing is built or run here.** The Mac is held. Step 1 is deferred; the other steps need only the scripts they name. This task comes after Task 5's Step 7a and its revert. The gate record is finished, and the milestones rows moved up, in a commit of their own after the green run.

**Files:**
- Create: `docs/decisions/D-NNN-stall-meter-and-slow.md` (take NNN with `Scripts/docs-index.sh --next` when the pull request opens), `docs/verification/YYYY-MM-DD-stall-meter.md` (the day it is run)
- Modify: `AGENTS.md` (Layout, step 3's `InUse/` bullet), `docs/milestones.md`

**Interfaces:**
- Consumes: everything above.
- Produces: the journeys `/slow` names, which decide what the Release harness replays; the thread-open numbers section E waits on; `SlowMoment` and `InUseReport` unchanged by F4, whose payloads never enter them.

- [ ] **Step 1: Measure the meter's own cost by hand. Deferred: needs a free Mac and the owner's explicit yes.** It does not hold the merge. One scripted stream in the smoke project in Release, temporarily edited as in Task 5's Step 7b (`SmokeApp.swift`), meter on and off, 10 runs each, alternating, a fresh process each. Follow the spec's measuring rules (section B, item 7): the control job first, and the noise floor beside each result. Record process CPU time. Proposed budget: 0.1% of a core. If the difference is smaller than the noise, say that and claim no number. If it is over the budget, turn the meter off or mend it before its numbers are used. Until it has been run the record says: cost not measured; 0.1% of a core is a proposal, not a result.

- [ ] **Step 2: Write the decision.** Take its number when the pull request opens: step 11 takes one first (`--next` printed D-454 on 2027-01-02). It extends D-437 and amends its "Where it is kept": a kept moment is written at once. It cites D-437's "Never collected" and says how the new records stay inside it: a moment holds offsets and a day, never a clock time; opens and turns are kept in order with no time of day; the ten moments are kept to be read, not counted as use. It says:
  - what a span is and is not, and why only waiting ends one;
  - the closed list as it now stands: `stalls`, `opens`, `turns`, `felt`, each with what it decides (the spec's "Decides" lines), under the same removal rule;
  - this plan's table "Rules the spec leaves open, settled here";
  - `/slow`, its words, and that Diagnostics lists the moments because a command's `.completed` words are only spoken;
  - why the reveal's elapsed time (D-453) is no stall measure: it exists only while text streams, and holds the timer's own lateness;
  - that an `OpenRecord` is a press, while D-448's `open` also marks refreshes, and that a repair interrupts a turn's record;
  - that 7b and the cost were not run, so nothing is decided by these numbers yet;
  - what stays open for the owner, with the default taken: the name `/slow`, no shortcut, on in every flavour, no MetricKit trial, and no Release run until the owner says when.

- [ ] **Step 3: Write the gate record.** It says: **nothing was built or run locally**, and no test was seen to fail first, since CI gets the tests and the code together; the base; CI's run with its link; the tests sorted as below; 7a's numbers, or that it was not done; the size of a full report (`aFullReportIsSmall` prints it). **Not done:** the control in Release on either platform, the meter's cost (no budget is claimed), a Release build, the apps opened, a real iPhone, VoiceOver hearing "Kept the last minute on this device.", the section and `/slow` seen on screen, MetricKit. No number from the meter is evidence yet.
  - **Proofs of changed behaviour,** which fail on the old code by value: the two pinned `/` lists in `PaletteTests.swift`, the counts and positions in `PaletteSmokeTests`, the two counts in `GlassComposerTests`.
  - **Proofs of the new types only,** which do not compile before them. Task 1: `aSpanFallsInTheBucketItEndsIn`, `sizesAreBands`, `theFirstPhaseThatHoldsWins`, `aWaitIsSinceTheLastStageSeen`, `theRecordCapsHold`. Task 2: `StallRuleTests`, the two controls, `anotherTurnComesWhenAsked`. Tasks 3 and 4: all of `InUseSpanTests` but its two guards. Task 5: `spansAreSummedByPhaseAndSize`, `aQuietMainThreadStartsNoWrite`, `theLastMinuteIsKeptAndNoMore`, `aLongMinuteKeepsItsLongestStalls`, `aRunningOpenIsInTheMoment`, `clearForgetsTheLastMinuteToo`, `anUnseenMeterSettlesNothing`. Task 6's three new tests, and all of Task 7's.
  - **Guards only,** which an empty implementation would pass or whose rule already holds: `aReportFromBeforeTheMeterKeepsItsCounts`, `aFullReportIsSmall`, `everyStringIsAnEnumOrTheBinary`, `aStoppedMeterSaysNothing` (but for its "the meter never ran"), `aRefreshIsNoOpen`, `aSendThatDidNotReachIsNoTurn`, `nothingIsMeasuredWhileTheAppCannotBeSeen`, `onlyTheAppsStartTheMeter`, `recordingAddsNoProjection` (but for its "the meter never ran"), the `shortcut == nil` line, and the existing `recordingSendsNothing`, `aTokenDoesNotRerunTheGrouping` and `theSectionShowsWithoutACoordinatorAndReadsOnce`.
  - **Held by no test:** that AppKit posts what `AppVisibilityTests` posts by hand, and the sleep and background wiring in the two apps (CI only compiles it).
  - `MainThreadStallTests` show that the observers see blocked and busy work run from a timer in a Debug test process. They do not show that a key press or a tap is seen; only 7a and 7b do.

- [ ] **Step 4: Update `AGENTS.md` and `docs/milestones.md`.** To the `InUse/` bullet add: `StallRule` (the one rule for a main-thread span: only waiting ends it), `MainThreadStalls` (started by the two apps alone, `startStallMeter`), `LastMinute`, the open and turn records (`InUseRecorder+Spans.swift`; only `openThread` starts an open), and `CommandID.feltSlow`. Also: "`isSeen` is set by the two apps alone, and false stops the meter; a kept moment writes at once, the one exception to 30 s; no number from the meter is evidence until the Release control in the gate record has been run." `Theme/WindowVisibility.swift` stays "the one reading of it": add that its `AppVisibility` is the app's, for the stall meter. In `docs/milestones.md` add a checklist line and a table row after the last of steps 8 to 11's, both `implemented` / "Implemented only", with what was not run. They become fixture-tested in a commit of their own after the green run.

- [ ] **Step 5: Confirm `Scripts/ci_scope.py` needs no change**

Run: `printf 'Sources/WorkspaceUI/InUse/StallRule.swift\0Tests/macOSSmoke/UITests/PaletteSmokeTests.swift\0' | python3 Scripts/ci_scope.py`
Expected: `apple=true`, `apps=true`, `hub=false`, `layout=true`, `runtime=false`. Every suite's inputs are in folders it already covers.

- [ ] **Step 6: Run the full checks**

```bash
swift format lint --strict --recursive Sources Tests Apps Package.swift
python3 -m unittest discover -s Scripts/tests -p 'test_*.py'
Scripts/check_target_dependencies.py
Scripts/docs-index.sh --check
git diff --check
```
Expected: all pass. The package tests, both apps, the smoke tests and the layout tests are CI's run.

- [ ] **Step 7: Commit** `Record the stall meter and /slow`, and open the pull request. Its description lists the open owner's questions with the defaults taken, and says that the meter ships switched on while its control in Release and its cost are both unmeasured: holding the merge until 7b is the owner's other choice.
