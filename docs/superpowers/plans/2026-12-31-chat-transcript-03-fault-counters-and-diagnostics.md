# Fault Counters and Diagnostics Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Count broken ordering rules in real use on the Mac and the iPhone, keep the counts on the device per build, and show them in Diagnostics, so there is a baseline from before the fixes (Order step 3, section F1).

**Architecture:** `WorkspaceClient` keeps a cumulative `faults` value. A main-actor `InUseRecorder`, owned by `WorkspaceModel` and not observable, adds the client's differences to the model's own counts and folds them into one `InUseReport` stored under the key `inUse` through `LocalPreferences`. `InUseSection` draws a pure list of facts from that report in `DiagnosticsView`.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, `Synchronization.Mutex`. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`: the head through "Calls made" ("Where the sections disagree, this holds" wins), then section F through F1, and "Not collected, on purpose" and "README and decisions".

**Branch and order:** one branch, one pull request. It needs Order step 2 on main first (the iPhone privacy manifest's `UserDefaults` entry). It uses no code from step 1. It must land before steps 4 to 7. All line anchors are at `3dd6359d`.

## Global Constraints

- Local only: nothing here sends anything. `README.md:3`, "There is no telemetry.", is not edited.
- The report holds numbers and closed enums, with one exception: the binary's `UUID`. No text, title, path, thread, turn, item, account or device id, or a hash of one, and no clock time.
- One preferences key, `inUse`, through `WorkspaceModel.preferences`. Written at most once in 30 s, plus on Quit and on `.background`; never on a tick.
- Caps: 4 builds, of which 1 Debug; oldest out first.
- A count nobody could have taken is nil or reads "Not measured", never 0.
- On in every flavour, Release included. These are not `RenderWork` (Order step 1), which is DEBUG-only and counts drawing work for tests.
- `WorkspaceClient` stays Foundation-only (plus `Synchronization`). `WorkspaceUI` imports neither `Flavor` nor `PhoneFlavor`.
- `InUseRecorder` is not `@Observable` and no transcript view reads it.
- This pull request changes no behaviour of gaps, repairs or reads. Those are steps 5 and 6.
- Tests use fixtures and fakes, and assert counts and state, never time.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. End each commit message with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.

## What each counter means, before and after the fixes

Later steps must keep these meanings. Put this table's rules in the doc comments of `Faults`.

| Counter | Rule | After A2 and A3 |
|---|---|---|
| `gaps`, `eventsMissed` | One per hole: the first `.gap` at a cursor position. Missed is event sequence minus cursor sequence, minus 1 | Same code. A2 resets the cursor to the event, so the next hole is a new position |
| `epochChanges` | The first `.epochChanged` at a cursor position | Same |
| `repairs` | One per signal **taken** by the desync loop in `observe`, before the repair starts; never per retry | A2 replaces the call after it (`reconcileAfter("reconnect")` becomes `repairAfterGap()`) and keeps the count line. The counter's name does not change |
| `readsOvertaken` | An item or turn event was applied between a read's request and its rows going into `detail` | Same |
| `staleReadsRefused` | nil in this pull request. Counts reads, not rows | A3 calls `readMerged(refused:)` once per read of the open thread |
| `snapshotsOvertaken` | Any event was applied between an `events.snapshot` request and its answer, in `refreshSnapshot`, whoever called it | Same. A2's repair holds events, so it adds nothing |

In tests a repair is seen as a second `events.snapshot`. That is true both now (`reconcileAfter` runs `refreshSnapshot`) and after A2. Never wait on `workspace.reconcile` here: A2 removes it from this path.

## Read against the code

The spec's anchors for this step are right at `3dd6359d`. Find places by symbol if step 1 or 2 has moved them. Choices made here, where the spec leaves room:

- `WorkspaceModel.preferences` is replaced after `init` by the smoke harness and by tests, so the recorder follows its `didSet`.
- Before A2 the client drops every event after a hole, so once a snapshot moves the cursor, the events it dropped itself can show as a second hole. The rule is the same before and after; the baseline's `gaps` and `eventsMissed` are therefore high for that reason too, and its `repairs` higher still, since each event dropped after a hole sends its own signal. Say so in the gate record.
- `readsOvertaken` is not a strict upper bound on `staleReadsRefused`: A3 also refuses a read older than the last one taken, with no event between.
- `snapshots` is a third denominator, beside the spec's reads and turns; without it `snapshotsOvertaken` could not tell 0 from "Not measured".
- `turns` counts `turn.finished` events of the open thread, the only thread whose text streams.
- The Diagnostics rule for under 20 samples is about durations. No F1 row is one, so it comes with F2.
- `recordingSendsNothing` sits in `AttentionModelTests.swift`, whose private builders it needs, not in `InUseReportTests.swift`.

## Review Focus

1. The stored data is unreadable, or from a later schema: Diagnostics opens with "Not measured" and counting goes on; nothing crashes. (Task 2, `unreadableDataIsAnEmptyReport`)
2. The connection is replaced while signals are unread: the old client's counts are kept and none is counted twice. (Task 3, `aReplacedClientsCountsAreKeptOnce`)
3. The owner presses Clear with a live connection: earlier gaps do not come back at the next write. (Task 3, `clearDoesNotBringOldCountsBack`)
4. Beta and prod on one iPhone share one `UserDefaults`: their numbers stay apart. (Task 3, `twoFlavoursAreKeptApart`)
5. The app is quit or put away inside the 30 s window: the last counts are written. (Task 3, `flushWritesAtOnce`)

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceClient/WorkspaceClient.swift` | `ClientFaults`, and counting in `handle` |
| `Sources/WorkspaceUI/InUse/InUseReport.swift` (new) | The closed schema, caps, tolerant decoding |
| `Sources/WorkspaceUI/InUse/BuildIdentity.swift` (new) | Which binary this is, `LC_UUID` included |
| `Sources/WorkspaceUI/InUse/InUseRecorder.swift` (new) | Collecting, folding, writing |
| `Sources/WorkspaceUI/InUse/InUseSection.swift` (new) | The words (pure) and the section |
| `Sources/WorkspaceUI/WorkspaceModel.swift`, `Streaming/MessageStreamStore.swift`, `Streaming/MessageStream.swift` | One-line calls where each thing happens |
| `Sources/WorkspaceUI/DiagnosticsView.swift` | Places the section, outside the coordinator's report |
| `Apps/macOS/B4App/B4AppMac.swift`, `Apps/iOS/B4App/MirrorHost.swift` | The flavour tag, and the write on Quit and `.background` |

---

### Task 1: The client counts its gaps

**Files:**
- Modify: `Sources/WorkspaceClient/WorkspaceClient.swift` (new type; `handle(line:)`, the `.gap` and `.epochChanged` cases at 232-235)
- Test: `Tests/WorkspaceClientTests/ClientTests.swift`, beside `deliversOrderedEventsAndSignalsDesyncOnGap` (182)

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `public struct ClientFaults: Sendable, Equatable { public var gaps, eventsMissed, epochChanges: Int; public init(gaps: Int = 0, eventsMissed: Int = 0, epochChanges: Int = 0) }`
  - `public nonisolated var faults: ClientFaults { get }` on `WorkspaceClient`, cumulative for the client's life.

- [ ] **Step 1: Write the failing tests**

```swift
private func event(_ sequence: Int, epoch: String = "e1") -> ServerEnvelope {
  .event(
    EventEnvelope(
      epoch: epoch, sequence: sequence,
      event: .connectionChanged(
        connectionId: "c", status: .ready, authStatus: .unknown, transport: .connected)))
}

/// One hole is one gap, whether or not the client goes on past it (A2).
@Test func aHoleIsCountedOnce() async throws {
  let transport = FakeTransport()
  let client = WorkspaceClient(transport: transport)
  try transport.receive(.hello(hello))
  _ = try await client.ready()
  let events = await client.events()
  for sequence in [1, 3, 4] { try transport.receive(event(sequence)) }
  await transport.close()
  for await _ in events {}  // ends once every line has been handled
  #expect(client.faults == ClientFaults(gaps: 1, eventsMissed: 1))
}

@Test func aHoleAfterTheCursorMovedIsAnotherGap() async throws {
  let transport = FakeTransport()
  let client = WorkspaceClient(transport: transport)
  try transport.receive(.hello(hello))
  _ = try await client.ready()
  let events = await client.events()
  var desync = await client.desync().makeAsyncIterator()
  for sequence in [1, 3] { try transport.receive(event(sequence)) }
  #expect(await desync.next() == .gap)
  await client.resetCursor(epoch: "e1", sequence: 3)
  for sequence in [4, 7] { try transport.receive(event(sequence)) }
  await transport.close()
  for await _ in events {}
  #expect(client.faults == ClientFaults(gaps: 2, eventsMissed: 3))
}

@Test func anEpochChangeIsCountedOnceAndIsNoGap() async throws {
  let transport = FakeTransport()
  let client = WorkspaceClient(transport: transport)
  try transport.receive(.hello(hello))
  _ = try await client.ready()
  let events = await client.events()
  for sequence in [1, 2] { try transport.receive(event(sequence, epoch: "e2")) }
  await transport.close()
  for await _ in events {}
  #expect(client.faults == ClientFaults(epochChanges: 1))
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'WorkspaceClientTests'`
Expected: does not compile, "cannot find 'ClientFaults' in scope".

- [ ] **Step 3: Implement `ClientFaults` and `faults`**

Back `faults` with a `Mutex<ClientFaults>` so the main actor can read it without suspending (the write on `.background` cannot wait). In `handle`, count **before** yielding the signal, so whoever hears the signal sees the count. "First at a position" needs no flag to clear: keep the `EventCursor` value at which the last gap was counted, and count only when `cursor` differs from it (a second value for epoch changes). Change nothing else in `handle`.

- [ ] **Step 4: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'WorkspaceClientTests|EventCursorTests'`
Expected: PASS, `aSnapshotOlderThanDeliveredEventsKeepsTheCursor` included.

- [ ] **Step 5: Lint and commit**

```bash
swift format lint --strict --recursive Sources Tests Apps Package.swift
git add Sources/WorkspaceClient Tests/WorkspaceClientTests
git commit -m "Count event gaps and epoch changes in the client"
```

---

### Task 2: The closed report

**Files:**
- Create: `Sources/WorkspaceUI/InUse/InUseReport.swift`, `Sources/WorkspaceUI/InUse/BuildIdentity.swift`
- Test: create `Tests/WorkspaceUITests/InUseReportTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces (all `nonisolated`, `Codable`, `Equatable`, `Sendable`):

```swift
struct InUseReport {
  static let key = "inUse"
  static let currentSchema = 1
  static let maximumBuilds = 4
  var schema: Int
  var platform: Platform            // enum: mac, ios, unknown
  var builds: [Build]               // least recently used first
  init(platform: Platform = .current)
  static func load(from data: Data?) -> InUseReport
  func encoded() -> Data?           // JSONEncoder, .sortedKeys
  mutating func add(_ faults: Faults, to id: BuildIdentity, day: Int)
  func build(_ id: BuildIdentity) -> Build?
  func build(before id: BuildIdentity) -> Build?   // the last one that is not `id`

  struct Build { var id: BuildIdentity; var firstDay: Int /* yyyymmdd */; var faults: Faults }
  struct EndBursts { var count = 0; var sum = 0; var largest = 0 }
  struct Faults {
    var gaps = 0, eventsMissed = 0, epochChanges = 0, repairs = 0, liveTextCut = 0
    var readsOvertaken = 0
    var staleReadsRefused: Int?
    var snapshotsOvertaken = 0
    var endBursts = EndBursts()
    var reads = 0, snapshots = 0, turns = 0    // the denominators
    mutating func add(_ other: Faults)         // sums; the larger `largest`; nil + n = n
  }
}
public enum FlavorTag: String { case prod, beta, local, hosted, unknown }
struct BuildIdentity {
  var major, minor, patch, number: Int
  var binary: UUID
  var flavor: FlavorTag
  var debug: Bool
  static func current(flavor: FlavorTag) -> BuildIdentity
  static func binaryUUID(header: UnsafeRawPointer) -> UUID?
  static func day(_ date: Date, in timeZone: TimeZone = .current) -> Int   // Gregorian yyyymmdd
}
```

`Platform`, `Build`, `EndBursts` and `Faults` are nested in `InUseReport`; `Platform` has `static var current: Platform`, `.mac` or `.ios` by `#if os`. The spec's `stalls` and `felt` come with F2, `opens` and `turns` records with F3 (Order step 12), so they are not declared here.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing

@testable import WorkspaceUI

@Suite struct InUseReportTests {
  private func id(_ number: Int, debug: Bool = false) -> BuildIdentity {
    BuildIdentity(
      major: 0, minor: 1, patch: 6, number: number, binary: UUID(), flavor: .prod, debug: debug)
  }

  /// Every key and every string in `data` that is not on the lists.
  private func strays(in data: Data, keys: Set<String>, strings: Set<String>) throws -> [String] {
    func walk(_ value: Any) -> [String] {
      switch value {
      case let object as [String: Any]:
        object.flatMap { (keys.contains($0.key) ? [] : [$0.key]) + walk($0.value) }
      case let array as [Any]: array.flatMap(walk)
      case let string as String: strings.contains(string) ? [] : [string]
      default: []
      }
    }
    return walk(try JSONSerialization.jsonObject(with: data))
  }

  private let keys: Set<String> = [
    "schema", "platform", "builds", "id", "firstDay", "faults", "major", "minor", "patch", "number",
    "binary", "flavor", "debug", "gaps", "eventsMissed", "epochChanges", "repairs", "liveTextCut",
    "readsOvertaken", "staleReadsRefused", "snapshotsOvertaken", "endBursts", "count", "sum", "largest",
    "reads", "snapshots", "turns",
  ]

  @Test func everyStringIsAnEnumOrTheBinary() throws {
    let build = id(1)
    var report = InUseReport(platform: .mac)
    var faults = InUseReport.Faults()
    faults.staleReadsRefused = 1
    report.add(faults, to: build, day: 20_261_231)
    let strings: Set<String> = ["mac", "prod", build.binary.uuidString]
    #expect(try strays(in: try #require(report.encoded()), keys: keys, strings: strings) == [])
    // The control: a type with a free string is caught.
    struct Leaky: Encodable {
      var gaps = 1
      var title = "my thread"
    }
    let leaked = try strays(in: JSONEncoder().encode(Leaky()), keys: keys, strings: strings)
    #expect(leaked.sorted() == ["my thread", "title"])
  }

  @Test func theCapsHold() {
    var report = InUseReport(platform: .mac)
    var last = id(0)
    for number in 1...10_000 {
      last = id(number, debug: number.isMultiple(of: 2))
      report.add(.init(), to: last, day: 20_261_231)
    }
    #expect(report.builds.count == 4)
    #expect(report.builds.filter(\.id.debug).count == 1)
    #expect(report.builds.last?.id == last)
    #expect(report.builds.map(\.id.number) == [9_995, 9_997, 9_999, 10_000])
  }

  @Test func aBuildUsedAgainIsTheNewestAndKeepsItsFirstDay() {
    var report = InUseReport(platform: .ios)
    let (a, b) = (id(1), id(2))
    var one = InUseReport.Faults()
    one.gaps = 1
    report.add(one, to: a, day: 20_261_230)
    report.add(one, to: b, day: 20_261_231)
    report.add(one, to: a, day: 20_270_101)
    #expect(report.builds.map(\.id) == [b, a])
    #expect(report.build(a)?.firstDay == 20_261_230 && report.build(a)?.faults.gaps == 2)
    #expect(report.build(before: a)?.id == b)
  }

  @Test func faultsAdd() {
    var total = InUseReport.Faults()
    var more = InUseReport.Faults()
    more.eventsMissed = 3
    more.endBursts = .init(count: 1, sum: 22, largest: 22)
    total.add(more)
    #expect(total.staleReadsRefused == nil)
    more.staleReadsRefused = 0
    more.endBursts = .init(count: 1, sum: 5, largest: 5)
    total.add(more)
    #expect(total.eventsMissed == 6 && total.staleReadsRefused == 0)
    #expect(total.endBursts == .init(count: 2, sum: 27, largest: 22))
  }

  @Test(arguments: [nil, "", "not json", #"{"schema":2,"platform":"mac","builds":[]}"#] as [String?])
  func unreadableDataIsAnEmptyReport(_ text: String?) {
    #expect(InUseReport.load(from: text.map { Data($0.utf8) }) == InUseReport())
  }

  /// A later pull request adds counters without losing the baseline, and a later flavour is no error.
  @Test func missingCountersAreZeroAndUnknownNamesAreUnknown() {
    let text = """
      {"schema":1,"platform":"watch","builds":[{"firstDay":20261231,"faults":{"gaps":2},"id":
      {"major":0,"minor":1,"patch":6,"number":1,"flavor":"staging","debug":false,
      "binary":"5E3C9C0E-6C0B-4B0E-9B0B-2F6F3F1D7A11"}}]}
      """
    let report = InUseReport.load(from: Data(text.utf8))
    #expect(report.platform == .unknown)
    #expect(report.builds.first?.id.flavor == .unknown)
    #expect(report.builds.first?.faults.gaps == 2)
    #expect(report.builds.first?.faults.reads == 0)
    #expect(report.builds.first?.faults.staleReadsRefused == nil)
  }

  @Test func theBinaryIsReadFromItsLoadCommands() throws {
    let uuid = try #require(UUID(uuidString: "5E3C9C0E-6C0B-4B0E-9B0B-2F6F3F1D7A11"))
    // mach_header_64, one 16-byte command to step over, then LC_UUID (0x1b, 24 bytes).
    var words: [UInt32] = [0xfeed_facf, 0x0100_000c, 0, 2, 2, 40, 0, 0, 0x2a, 16, 0, 0, 0x1b, 24]
    words += (0..<4).map { index in
      withUnsafeBytes(of: uuid.uuid) { $0.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self) }
    }
    words.withUnsafeBytes { bytes in
      #expect(BuildIdentity.binaryUUID(header: bytes.baseAddress!) == uuid)
    }
    words[4] = 1  // ncmds: only the first command
    words.withUnsafeBytes { bytes in
      #expect(BuildIdentity.binaryUUID(header: bytes.baseAddress!) == nil)
    }
  }

  @Test func thisBinaryHasAnIdentity() {
    let here = BuildIdentity.current(flavor: .beta)
    #expect(here == BuildIdentity.current(flavor: .beta))
    #expect(here.binary.uuidString != "00000000-0000-0000-0000-000000000000")
    #expect(here.flavor == .beta)
  }

  @Test func theDayIsANumber() throws {
    let date = Date(timeIntervalSince1970: 1_798_675_200)  // 2026-12-31T00:00:00Z
    #expect(BuildIdentity.day(date, in: try #require(TimeZone(identifier: "UTC"))) == 20_261_231)
  }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'InUseReportTests'`
Expected: does not compile, "cannot find 'InUseReport' in scope".

- [ ] **Step 3: Implement `InUseReport.swift`**

- Decode every field with `decodeIfPresent` and its default, as `SidebarState` does (`Chrome/ChromeState.swift:18`). Enums decode an unknown raw value as `.unknown`.
- `load` returns an empty report for nil, for data that does not decode, and for a schema other than `currentSchema`. The doc comment on `currentSchema` says: a new counter does not raise it; it rises only when a stored number changes meaning.
- `add` moves the build to the end, then drops Debug builds but the newest, then the oldest until 4 remain.

- [ ] **Step 4: Implement `BuildIdentity.swift`**

- `current`: `CFBundleShortVersionString` split on "." and `CFBundleVersion` from `Bundle.main`, each missing or non-numeric part 0; `debug` from `#if DEBUG`; `binary` from `binaryUUID(header: #dsohandle)`, or the all-zero UUID when there is none. Compute the binary once.
- `binaryUUID`: refuse anything but `MH_MAGIC_64`, walk `ncmds` commands by `cmdsize`, stop at a size under 8. `import MachO` for the constants.

- [ ] **Step 5: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'InUseReportTests'`
Expected: PASS.

- [ ] **Step 6: Lint and commit**

```bash
swift format lint --strict --recursive Sources Tests Apps Package.swift
git add Sources/WorkspaceUI/InUse Tests/WorkspaceUITests/InUseReportTests.swift
git commit -m "Add the closed report of numbers from use"
```

---

### Task 3: The recorder, its store, and the apps' two writes

**Files:**
- Create: `Sources/WorkspaceUI/InUse/InUseRecorder.swift`
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`preferences` 515, `init` 800-809)
- Modify: `Apps/macOS/B4App/B4AppMac.swift` (`makeSharedModel` 16-22; `applicationShouldTerminate`, after `persistDraftNow()` at 157)
- Modify: `Apps/iOS/B4App/MirrorHost.swift` (`makeModel` 222-226; `enter(_:)`, `case .background`, about 754)
- Test: create `Tests/WorkspaceUITests/InUseRecorderTests.swift`; modify `Tests/WorkspaceUITests/AttentionModelTests.swift` (`ScriptedTransport` gets `lose` and `sequence`)

**Interfaces:**
- Consumes: `WorkspaceClient.faults`, `ClientFaults` (Task 1); `InUseReport`, `BuildIdentity`, `FlavorTag` (Task 2).
- Produces:

```swift
@MainActor public final class InUseRecorder {
  public var flavor: FlavorTag                       // .unknown until the app sets it
  public func flush()                                // collects, then writes if anything is unsaved
  init(preferences: any LocalPreferences, clock: any Clock<Duration> = ContinuousClock())
  static let writeInterval: Duration = .seconds(30)
  var preferences: any LocalPreferences
  var isOn = true                                    // false records nothing; for `recordingSendsNothing`
  func watch(_ client: WorkspaceClient)              // collects from the last client, then follows this one
  func collect()                                     // adds what the followed client counted since last time
  func heard(_ event: AdapterEvent)                  // every applied event
  func repairTaken()
  func snapshotAsked() -> Int
  func snapshotAnswered(asked: Int)
  struct ReadMark { var threadId: String; var heard: Int }
  func readAsked(threadId: String) -> ReadMark
  func readLanded(_ mark: ReadMark)
  func readMerged(refused: Bool)                     // for A3; not called in this pull request
  func liveTextCut()
  func turnEnded()
  func endBurst(characters: Int)
  func report() -> InUseReport                       // stored plus unsaved
  var faults: InUseReport.Faults { get }             // this build's, stored plus unsaved
  func storedJSON() -> String?                       // flushes first; nil when nothing is stored
  func clear()
}
```
  and `public let inUse: InUseRecorder` on `WorkspaceModel`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Synchronization
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

/// Preferences that count the reads and writes of each key.
nonisolated final class CountingPreferences: LocalPreferences {
  private let state = Mutex<(values: [String: Data], reads: [String: Int], writes: [String: Int])>(
    ([:], [:], [:]))
  func data(forKey key: String) -> Data? {
    defer { ConditionNudge.post() }
    return state.withLock {
      $0.reads[key, default: 0] += 1
      return $0.values[key]
    }
  }
  func set(_ data: Data?, forKey key: String) {
    state.withLock {
      $0.writes[key, default: 0] += 1
      $0.values[key] = data
    }
    ConditionNudge.post()
  }
  func reads(of key: String) -> Int { state.withLock { $0.reads[key, default: 0] } }
  func writes(of key: String) -> Int { state.withLock { $0.writes[key, default: 0] } }
}

@Suite @MainActor struct InUseRecorderTests {
  private func readyClient() async throws -> (WorkspaceClient, ScriptedTransport) {
    let transport = ScriptedTransport()
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    return (client, transport)
  }

  /// Holes of one event each, closed by moving the cursor, as a repair does.
  private func tear(_ holes: Int, in client: WorkspaceClient, _ transport: ScriptedTransport) async throws {
    var desync = await client.desync().makeAsyncIterator()
    for _ in 0..<holes {
      transport.lose()
      transport.emit(PhoneFixture.link(.connected))
      try #require(await desync.next() == .gap)
      await client.resetCursor(epoch: "scripted-epoch", sequence: transport.sequence)
    }
  }

  @Test func countsAreWrittenOnceInThirtySeconds() async throws {
    let (preferences, clock) = (CountingPreferences(), TestClock())
    let recorder = InUseRecorder(preferences: preferences, clock: clock)
    for _ in 0..<100 { recorder.turnEnded() }
    try await waitUntil("one write waits") { clock.sleepingCount == 1 }
    #expect(preferences.writes(of: "inUse") == 0)
    clock.advance(by: .seconds(30))
    try await waitUntil("written") { preferences.writes(of: "inUse") == 1 }
    #expect(recorder.faults.turns == 100)
    // The next launch reads them.
    #expect(InUseRecorder(preferences: preferences, clock: clock).faults.turns == 100)
  }

  @Test func flushWritesAtOnce() {
    let preferences = CountingPreferences()
    let recorder = InUseRecorder(preferences: preferences, clock: TestClock())
    recorder.turnEnded()
    recorder.flush()
    #expect(preferences.writes(of: "inUse") == 1)
    recorder.flush()  // nothing new
    #expect(preferences.writes(of: "inUse") == 1)
    #expect(recorder.faults.turns == 1)
  }

  @Test func aReplacedClientsCountsAreKeptOnce() async throws {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
    let (first, firstTransport) = try await readyClient()
    recorder.watch(first)
    try await tear(2, in: first, firstTransport)
    recorder.collect()
    try await tear(1, in: first, firstTransport)
    let (second, secondTransport) = try await readyClient()
    recorder.watch(second)
    try await tear(1, in: second, secondTransport)
    #expect(recorder.faults.gaps == 4 && recorder.faults.eventsMissed == 4)
    #expect(recorder.faults.gaps == 4)
    await first.close()
    await second.close()
  }

  @Test func clearDoesNotBringOldCountsBack() async throws {
    let preferences = InMemoryPreferences()
    let recorder = InUseRecorder(preferences: preferences, clock: TestClock())
    let (client, transport) = try await readyClient()
    recorder.watch(client)
    try await tear(1, in: client, transport)
    recorder.clear()
    #expect(preferences.data(forKey: "inUse") == nil && recorder.storedJSON() == nil)
    #expect(recorder.faults == InUseReport.Faults())
    try await tear(1, in: client, transport)
    #expect(recorder.faults.gaps == 1)
    await client.close()
  }

  @Test func twoFlavoursAreKeptApart() {
    let preferences = InMemoryPreferences()
    let beta = InUseRecorder(preferences: preferences, clock: TestClock())
    beta.flavor = .beta
    beta.turnEnded()
    beta.flush()
    let prod = InUseRecorder(preferences: preferences, clock: TestClock())
    prod.flavor = .prod
    #expect(prod.faults.turns == 0)
    prod.turnEnded()
    prod.flush()
    #expect(prod.report().builds.map(\.id.flavor) == [.beta, .prod])
    #expect(prod.report().builds.map(\.faults.turns) == [1, 1])
  }

  @Test func refusedReadsAreNotMeasuredUntilOneIsMerged() {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
    #expect(recorder.faults.staleReadsRefused == nil)
    recorder.readMerged(refused: false)
    #expect(recorder.faults.staleReadsRefused == 0)
    recorder.readMerged(refused: true)
    #expect(recorder.faults.staleReadsRefused == 1)
  }

  @Test func theModelRecordsIntoItsOwnPreferences() {
    let model = WorkspaceModel(transportProvider: { throw CancellationError() })
    let preferences = InMemoryPreferences()
    model.preferences = preferences  // set after init, as the smoke harness does
    model.inUse.turnEnded()
    model.inUse.flush()
    #expect(preferences.data(forKey: "inUse") != nil)
  }
}
```

Also add to `ScriptedTransport` (`Tests/WorkspaceUITests/AttentionModelTests.swift`, beside `emit` at 141), in the shape A2's plan needs:

```swift
/// Raises the sequence and sends nothing: the next event leaves a gap of `count`.
func lose(_ count: Int = 1) { state.withLock { $0.sequence += count } }
var sequence: Int { state.withLock { $0.sequence } }
```

- [ ] **Step 2: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'InUseRecorderTests'`
Expected: does not compile, "cannot find 'InUseRecorder' in scope".

- [ ] **Step 3: Implement `InUseRecorder`**

- Hold only `unsaved: Faults` in memory. `flush` loads the stored report, adds `unsaved` for `BuildIdentity.current(flavor:)`, applies the caps, writes, and empties `unsaved`. `report()` does the same without writing, and reads the preference once a call. So the flavour may be set after `init`, and nothing is read at launch.
- The first count after a write starts one `Task` that sleeps `writeInterval` on the recorder's own clock and flushes; it holds the recorder weakly. Do not share `WorkspaceModel.clock`: tests count its sleepers.
- `watch` keeps the client strongly until the next `watch`, with the `ClientFaults` already added. `collect` adds the difference. `faults`, `report`, `flush` and `clear` collect first.
- `heard` raises a count of all applied events, and a count per thread for item and turn events only: `messageStarted`, `messageCompleted`, `toolStarted`, `toolCompleted`, `turnAcknowledged`, `turnStateChanged`, `turnFinished`. Neither is stored. `readLanded` adds one to `reads`, and one to `readsOvertaken` when the thread's count moved. `snapshotAnswered` does the same with `snapshots`, `snapshotsOvertaken` and the count of all events.
- `endBurst` ignores 0: a turn that ended with everything shown is in `turns` already.

- [ ] **Step 4: Give the model its recorder**

`inUse` is made in `init` from `preferences`. `preferences` gets a `didSet` that passes the new value on.

- [ ] **Step 5: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'InUseRecorderTests|InUseReportTests|LocalPreferencesTests|NewThreadDraftTests'`
Expected: PASS.

- [ ] **Step 6: Wire the two apps**

- Mac: in `makeSharedModel`, `model.inUse.flavor = FlavorTag(rawValue: flavor.rawValue) ?? .unknown`. In `applicationShouldTerminate`, `sharedModel.inUse.flush()` right after `await sharedModel.persistDraftNow()`.
- iPhone: in `makeModel`, the same with `Self.flavor`. In `enter(_:)`, `case .background`: `model?.inUse.flush()` before `controlSync(.suspend)`. It is synchronous on purpose: no background task is needed.

- [ ] **Step 7: Build both apps**

```bash
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS' -quiet
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator' -quiet
```
Expected: both succeed.

- [ ] **Step 8: Lint and commit**

```bash
swift format lint --strict --recursive Sources Tests Apps Package.swift
git add Sources/WorkspaceUI Tests/WorkspaceUITests Apps
git commit -m "Record numbers from use per build on this device"
```

---

### Task 4: Gaps, repairs and overtaken snapshots

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift`: `connect()` (955), `refreshSnapshot` (1219-1224), `observe` (2618-2636), `apply` (2663-2664)
- Test: `Tests/WorkspaceUITests/AttentionModelTests.swift`, a new suite `InUseCountTests` at the end, using that file's private builders

**Interfaces:**
- Consumes: `InUseRecorder.watch`, `collect`, `heard`, `repairTaken`, `snapshotAsked`, `snapshotAnswered`, `faults` (Task 3); `ScriptedTransport.lose` (Task 3).
- Produces: `inUse.repairTaken()` as the first line of the desync loop, which A2 keeps; `inUse.heard(event)` in `apply`, which A3 keeps ahead of any rule that skips a row.

- [ ] **Step 1: Write the failing tests**

```swift
/// The counts of broken rules (F1). They must mean the same before and after the connection fix (A2)
/// and the read fix (A3), so a repair is seen here as a second `events.snapshot`, true of both.
@Suite(.serialized) @MainActor struct InUseCountTests {
  private func turnEvent(_ id: String, in threadId: String) throws -> AdapterEvent {
    AdapterEvent(
      kind: .turnStateChanged, connectionId: "c1", threadId: threadId, turnId: id,
      payload: ["turn": try JSONValue(encoding: turn(id, in: threadId, status: .running))])
  }

  /// Connected, and past the point where `observe` has asked for desync signals.
  private func observing(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
    transport.set(threads: [thread("t1"), thread("t2")])
    let model = try await connected(transport)
    model.refetchDelay = .seconds(3600)
    transport.emit(try turnEvent("u0", in: "t2"))
    try await waitUntil("events are applied") { model.activeTurns["t2"]?.id == "u0" }
    return model
  }

  @Test func aGapAndItsRepairAreCounted() async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    #expect(model.inUse.faults.gaps == 0 && model.inUse.faults.repairs == 0)
    transport.lose(2)
    transport.emit(try turnEvent("u1", in: "t2"))
    try await waitUntil("the repair") { transport.recorded(.eventsSnapshot).count == 2 }
    let faults = model.inUse.faults
    #expect(faults.gaps == 1 && faults.eventsMissed == 2 && faults.repairs == 1)
    #expect(faults.epochChanges == 0)
    await model.disconnect()
  }

  /// `observe` asks for signals only after the first snapshot, so today nobody hears this one.
  @Test func aGapNobodyHeardIsStillCounted() async throws {
    let transport = ScriptedTransport()
    transport.script(.eventsSnapshot, [.hold])
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try await waitUntil("snapshot asked") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.lose()
    transport.emit(try turnEvent("u1", in: "t2"))
    let snapshot = EventsSnapshot.Result(epoch: "scripted-epoch", sequence: 2, connections: [], threads: [])
    transport.release(.eventsSnapshot, with: .result(try JSONValue(encoding: snapshot)))
    try #require(await model.settledLink() == .ready)
    #expect(model.inUse.faults.gaps == 1 && model.inUse.faults.eventsMissed == 1)
    await model.disconnect()
    #expect(model.inUse.faults.gaps == 1)
  }

  @Test func aSnapshotAnEventOvertookIsCounted() async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    #expect(model.inUse.faults.snapshots == 1 && model.inUse.faults.snapshotsOvertaken == 0)
    let old = EventsSnapshot.Result(
      epoch: "scripted-epoch", sequence: 1, connections: [], threads: [thread("t1"), thread("t2")])
    transport.script(.eventsSnapshot, [.hold])
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("snapshot asked") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.emit(try turnEvent("u1", in: "t2"))
    try await waitUntil("the event") { model.activeTurns["t2"]?.id == "u1" }
    transport.release(.eventsSnapshot, with: .result(try JSONValue(encoding: old)))
    try await refresh.value
    #expect(model.inUse.faults.snapshots == 2 && model.inUse.faults.snapshotsOvertaken == 1)
    // One nothing overtook.
    try await model.refreshSnapshot()
    #expect(model.inUse.faults.snapshots == 3 && model.inUse.faults.snapshotsOvertaken == 1)
    await model.disconnect()
  }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'InUseCountTests'`
Expected: FAIL, every count is 0.

- [ ] **Step 3: Add the calls**

| Where | Call |
|---|---|
| `connect()`, right after `self.client = client` (955) | `inUse.watch(client)` |
| `refreshSnapshot`, before the `EventsSnapshot` request (1223) | `let asked = inUse.snapshotAsked()` |
| `refreshSnapshot`, after the generation guard (1224) | `inUse.snapshotAnswered(asked: asked)` |
| `observe`, first in the desync loop's body (2623) | `inUse.repairTaken()`, which also collects |
| `observe`, after the event loop ends (2629) | `inUse.collect()` |
| `apply`, after the deleted-thread guard (2664) | `inUse.heard(event)` |

The loop keeps ignoring the `DesyncReason`: `gaps` and `epochChanges` already say which it was, and after A2 merged signals carry only the last reason. Say so in a comment. The first snapshot of a connect cannot be overtaken, since nothing is applied until `observe` runs.

- [ ] **Step 4: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'InUseCountTests|AttentionModelTests|LinkReconnectTests|HostPresenceTests|SignInTests'`
Expected: PASS, `aSnapshotDoesNotUndoLaterPresence` included.

- [ ] **Step 5: Lint and commit**

```bash
swift format lint --strict --recursive Sources Tests Apps Package.swift
git add Sources/WorkspaceUI/WorkspaceModel.swift Tests/WorkspaceUITests/AttentionModelTests.swift
git commit -m "Count gaps, repairs and overtaken snapshots"
```

---

### Task 5: Overtaken reads, cut text and end bursts

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift`: `init`, `loadDetail` (1638-1695), `reconcileThread` (1787-1810), `refetch` (2203-2262), `applyToDetail` (2830-2858)
- Modify: `Sources/WorkspaceUI/Streaming/MessageStream.swift`, `Sources/WorkspaceUI/Streaming/MessageStreamStore.swift` (`turnFinished()`, 103)
- Test: `Tests/WorkspaceUITests/MessageStreamStoreTests.swift`; `InUseCountTests` in `Tests/WorkspaceUITests/AttentionModelTests.swift`

**Interfaces:**
- Consumes: `InUseRecorder.readAsked`, `readLanded`, `liveTextCut`, `turnEnded`, `endBurst`, `isOn` (Task 3); `InUseCountTests` and its helpers (Task 4).
- Produces:
  - `MessageStream.unshownCharacters: Int { get }`
  - `MessageStreamStore.onEndBurst: (@MainActor (Int) -> Void)?`, `@ObservationIgnored`
  - `readAsked` and `readLanded` at the three places A3 puts `LiveRows.adopt`

- [ ] **Step 1: Write the failing store tests**

```swift
/// What a turn's end shows at once is reported before it is shown, so the pace can be judged from use.
@Test func aTurnsEndReportsWhatWasNotYetShown() throws {
  let ticker = ManualTicker()
  let store = MessageStreamStore(pacing: .paced, makeTicker: { ticker })
  var bursts: [Int] = []
  store.onEndBurst = { bursts.append($0) }
  store.append(String(repeating: "a", count: 24), to: "m1")
  ticker.fire()
  let shown = try #require(store.stream(for: "m1")?.shown.count)
  try #require(shown > 0 && shown < 24)
  store.turnFinished()
  #expect(bursts == [24 - shown])
  // Its other callers find no streams, and say nothing.
  store.turnFinished()
  #expect(bursts.count == 1)
}

@Test func anEndWithNothingHeldBackIsNoBurst() {
  var bursts = 0
  store.onEndBurst = { _ in bursts += 1 }  // the suite's store is immediate
  store.append("Hello", to: "m1")
  store.turnFinished()
  #expect(bursts == 0)
}
```

- [ ] **Step 2: Write the failing model tests**, in `InUseCountTests`

```swift
  private func item(_ kind: EventKind, _ id: String, in threadId: String, unfinished: Bool? = nil) throws
    -> AdapterEvent
  {
    let row = DisplayItem(
      id: id, threadId: threadId, nativeItemId: "n-\(id)", role: .assistant, type: "agentMessage",
      payload: ["text": "x"], sequence: 1, provenance: .live)
    var payload: [String: JSONValue] = ["displayItem": try JSONValue(encoding: row)]
    if let unfinished { payload["unfinished"] = .bool(unfinished) }
    return AdapterEvent(
      kind: kind, connectionId: "c1", threadId: threadId, nativeIds: ["itemId": "n-\(id)"],
      payload: .object(payload))
  }

  @Test(arguments: ["loadDetail", "reconcileThread", "refetch"])
  func aReadAnItemOvertookIsCounted(path: String) async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    transport.setRead(read(thread("t1")))
    await model.openThread(id: "t1")
    try #require(model.detail?.thread.id == "t1")
    #expect(model.inUse.faults.reads == 1 && model.inUse.faults.readsOvertaken == 0)

    let method: WorkspaceProtocol.Method = path == "reconcileThread" ? .threadReconcile : .threadRead
    transport.script(method, [.hold])
    var reading: Task<Void, Never>?
    switch path {
    case "loadDetail": reading = Task { await model.openThread(id: "t1") }
    case "reconcileThread": reading = Task { await model.reconcileThread(id: "t1") }
    default:
      model.refetchDelay = .zero
      model.scheduleRefetch(threadId: "t1")
      reading = model.refetchTasks["t1"]
    }
    try await waitUntil("the read is out") { transport.heldCount(method) == 1 }
    model.refetchDelay = .seconds(3600)
    transport.emit(try item(.toolCompleted, "i1", in: "t1"))
    try await waitUntil("the item") { model.detail?.items.map(\.id) == ["i1"] }
    transport.release(method, with: .result(try JSONValue(encoding: read(thread("t1")))))
    try #require(reading != nil)
    await reading?.value
    // Not judged by the rows: today the read removes the item, and A3 keeps it.
    #expect(model.inUse.faults.reads == 2 && model.inUse.faults.readsOvertaken == 1)
    await model.disconnect()
  }

  /// There is no `detail` yet, so the item is counted before `applyToDetail` gives it up.
  @Test func aFirstOpenAnItemOvertookIsCounted() async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    transport.script(.threadRead, [.hold])
    let opening = Task { await model.openThread(id: "t1") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    transport.emit(try item(.toolCompleted, "i1", in: "t1"))
    transport.emit(try turnEvent("u9", in: "t2"))
    try await waitUntil("both were applied") { model.activeTurns["t2"]?.id == "u9" }
    transport.release(.threadRead, with: .result(try JSONValue(encoding: read(thread("t1")))))
    await opening.value
    #expect(model.inUse.faults.reads == 1 && model.inUse.faults.readsOvertaken == 1)
    await model.disconnect()
  }

  /// Text, and another thread's rows, do not make a read stale.
  @Test func aDeltaOrAnotherThreadsRowOvertakesNoRead() async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    transport.script(.threadRead, [.hold])
    let opening = Task { await model.openThread(id: "t1") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    transport.emit(delta("t1"))
    transport.emit(try turnEvent("u9", in: "t2"))
    try await waitUntil("both were applied") { model.activeTurns["t2"]?.id == "u9" }
    transport.release(.threadRead, with: .result(try JSONValue(encoding: read(thread("t1")))))
    await opening.value
    #expect(model.inUse.faults.reads == 1 && model.inUse.faults.readsOvertaken == 0)
    await model.disconnect()
  }

  @Test func cutTextTurnsAndBurstsAreCounted() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [thread("t1")])
    transport.setRead(read(thread("t1"), turns: [turn("u1", in: "t1", status: .running)]))
    let ticker = ManualTicker()
    let model = WorkspaceModel(
      transportProvider: { transport }, streams: MessageStreamStore(pacing: .paced, makeTicker: { ticker }))
    model.refetchDelay = .seconds(3600)
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: "t1")
    model.apply(try item(.messageCompleted, "i1", in: "t1", unfinished: true))
    model.apply(try item(.messageCompleted, "i1", in: "t1"))
    #expect(model.inUse.faults.liveTextCut == 1)
    model.apply(delta("t1"))
    model.apply(try finished(turn("u1", in: "t1")))
    #expect(model.inUse.faults.turns == 1)
    #expect(model.inUse.faults.endBursts == .init(count: 1, sum: 1, largest: 1))
    await model.disconnect()
  }

  @Test func recordingSendsNothing() async throws {
    func methods(recording: Bool) async throws -> [String] {
      let transport = ScriptedTransport()
      let model = try await observing(transport)
      model.inUse.isOn = recording
      transport.setRead(read(thread("t1")))
      await model.openThread(id: "t1")
      transport.emit(try turnEvent("u1", in: "t1"))
      transport.emit(delta("t1"))
      transport.emit(try item(.messageCompleted, "i1", in: "t1"))
      transport.emit(try finished(turn("u1", in: "t1")))
      try await waitUntil("read") { transport.recorded(.threadMarkRead).count == 1 }
      model.inUse.flush()
      #expect(model.inUse.faults.turns == (recording ? 1 : 0))
      await model.disconnect()
      return transport.methods().sorted()
    }
    #expect(try await methods(recording: true) == methods(recording: false))
  }
```

- [ ] **Step 3: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'MessageStreamStoreTests|InUseCountTests'`
Expected: does not compile, "has no member 'onEndBurst'". With that member added alone, every new test but `anEndWithNothingHeldBackIsNoBurst` fails on a count of 0.

- [ ] **Step 4: Implement the burst**

`unshownCharacters` counts `received` from the reveal point; do not return `backlogChars`, which can be 0 before a recount. In `turnFinished()`, before the loop: if `pacing == .paced`, add up `unshownCharacters` of every stream and call `onEndBurst` when the sum is above 0. One turn's end is one burst, however many streams it had. The model's `init` sets `streams.onEndBurst` to `inUse.endBurst(characters:)`.

- [ ] **Step 5: Add the read, cut and turn calls**

| Where | Call |
|---|---|
| `loadDetail`, before `prepared?.activate(id:)` (1639) | `let mark = inUse.readAsked(threadId: id)` |
| `loadDetail`, right before `detail = next` (1695) | `inUse.readLanded(mark)` |
| `reconcileThread`, before `perform` (1791); before `detail = next` (1809) | the same pair |
| `refetch`, before the read is sent (2216); before `detail = current` (2257) | the same pair; a peek never lands |
| `applyToDetail`, `.messageCompleted` with `payload["unfinished"]` true (2847) | `inUse.liveTextCut()` |
| `applyToDetail`, `.turnFinished` (2851) | `inUse.turnEnded()` |

`readLanded` is after the last `await`, so a change that arrives while the draft is read counts too: that is where A3 will merge.

- [ ] **Step 6: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'MessageStreamStoreTests|MessageStreamTests|InUseCountTests|AttentionModelTests|RequestAnswerTests|MirrorModelTests|MarkdownViewTests'`
Expected: PASS, `theStoredTextWinsOnceTheTurnFinishes`, `theRevealFollowsReduceMotionAndTheScreen` and `aTokenDoesNotRerunTheGrouping` included.

- [ ] **Step 7: Lint and commit**

```bash
swift format lint --strict --recursive Sources Tests Apps Package.swift
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "Count overtaken reads, cut text and end bursts"
```

---

### Task 6: "On this device" in Diagnostics

**Files:**
- Create: `Sources/WorkspaceUI/InUse/InUseSection.swift`
- Modify: `Sources/WorkspaceUI/DiagnosticsView.swift` (after the `if let report` / `else` block that starts at 13)
- Test: create `Tests/WorkspaceUITests/InUseSectionTests.swift`

**Interfaces:**
- Consumes: `InUseReport`, `BuildIdentity` (Task 2); `InUseRecorder.report`, `storedJSON`, `clear` (Task 3); `Clipboard.copy` (`TranscriptView.swift:1037`); `LLAFacts`, `LLAFact`, `LLASectionHead`.
- Produces: `struct InUseSection: View { let model: WorkspaceModel }`, with
  - `struct Fact: Equatable { var label: String; var value: String }`
  - `static func facts(_ faults: InUseReport.Faults?, coordinatorVersion: String?) -> [Fact]`
  - `static func title(_ id: BuildIdentity) -> String`

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite struct InUseSectionTests {
  private let labels = [
    "Event gaps", "Epoch changes", "Repairs", "Snapshots overtaken", "Reads overtaken",
    "Stale reads refused", "Live text cut", "Text left at a turn's end",
  ]

  @Test func nothingSampledIsNotMeasured() {
    for faults in [nil, InUseReport.Faults()] {
      let facts = InUseSection.facts(faults, coordinatorVersion: "0.1.5")
      #expect(facts.map(\.label) == labels)
      #expect(facts.allSatisfy { $0.value == "Not measured" })
    }
  }

  @Test func countsAreGivenWithTheirSamples() {
    var faults = InUseReport.Faults()
    faults.snapshots = 14
    faults.reads = 210
    faults.turns = 80
    #expect(
      InUseSection.facts(faults, coordinatorVersion: "0.1.5").map(\.value) == [
        "None in 14 snapshots", "None in 14 snapshots", "None in 14 snapshots", "None in 14 snapshots",
        "None in 210 reads", "Not measured", "None in 80 turns", "None in 80 turns",
      ])
    faults.gaps = 2
    faults.eventsMissed = 5
    faults.epochChanges = 1
    faults.repairs = 3
    faults.snapshotsOvertaken = 1
    faults.readsOvertaken = 4
    faults.staleReadsRefused = 1
    faults.liveTextCut = 2
    faults.endBursts = .init(count: 3, sum: 140, largest: 90)
    #expect(
      InUseSection.facts(faults, coordinatorVersion: "0.1.5").map(\.value) == [
        "2 in 14 snapshots, 5 events missed, coordinator 0.1.5", "1 in 14 snapshots", "3 in 14 snapshots",
        "1 in 14 snapshots", "4 in 210 reads", "1 in 210 reads", "2 in 80 turns",
        "3 in 80 turns, 140 characters, 90 at most",
      ])
  }

  @Test func oneIsSingular() {
    var faults = InUseReport.Faults()
    (faults.snapshots, faults.reads, faults.turns) = (1, 1, 1)
    (faults.gaps, faults.eventsMissed) = (1, 1)
    faults.endBursts = .init(count: 1, sum: 1, largest: 1)
    let values = InUseSection.facts(faults, coordinatorVersion: nil).map(\.value)
    #expect(values[0] == "1 in 1 snapshot, 1 event missed")
    #expect(values[4] == "None in 1 read")
    #expect(values[7] == "1 in 1 turn, 1 character, 1 at most")
  }

  @Test func aBuildIsNamedByItsBinary() throws {
    var id = BuildIdentity(
      major: 0, minor: 1, patch: 6, number: 1,
      binary: try #require(UUID(uuidString: "5E3C9C0E-6C0B-4B0E-9B0B-2F6F3F1D7A11")), flavor: .prod,
      debug: false)
    #expect(InUseSection.title(id) == "0.1.6 (1), prod, 5E3C9C0E")
    id.debug = true
    #expect(InUseSection.title(id) == "0.1.6 (1), prod, debug, 5E3C9C0E")
  }

  /// The numbers matter most when the link is broken, so the section needs no coordinator. It reads
  /// once: the page does not follow a stream.
  @Test @MainActor func theSectionShowsWithoutACoordinatorAndReadsOnce() async throws {
    let preferences = CountingPreferences()
    let model = WorkspaceModel(transportProvider: { throw CancellationError() }, preferences: preferences)
    let window = SnapshotWindow(rootView: DiagnosticsView(model: model), untitled: true)
    defer { window.close() }
    try await waitUntil("the section read its numbers") { preferences.reads(of: "inUse") == 1 }
    try #require(model.diagnostics == nil)
    model.inUse.turnEnded()
    window.host.layoutSubtreeIfNeeded()
    await Task.yield()
    #expect(preferences.reads(of: "inUse") == 1)
  }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'InUseSectionTests'`
Expected: does not compile, "cannot find 'InUseSection' in scope".

- [ ] **Step 3: Implement `InUseSection`**

- `facts`: a row reads "Not measured" only when both its count and its sample are 0, or its count is nil. `staleReadsRefused`'s sample is `reads`; the first four rows' sample is `snapshots`. The missed events and the coordinator's version follow only a gap count above 0, and the version is left out when nil.
- The view, in order: `LLASectionHead("On this device")`; "This build" with `title` and its `LLAFacts`; "The build before" with the same, only when there is one; Copy and Clear in `.llaOutline`; the footnote, exactly "Kept on this device. The app never sends it. Main thread only."
- `coordinatorVersion` is `model.diagnostics?.coordinator.version`, given to this build's facts only.
- Keep the report, and this build's `BuildIdentity.current(flavor: model.inUse.flavor)`, in `@State`: one `report()` call in `onAppear`, and one after Clear. This build is `report.build(id)`, the one before `report.build(before: id)`. Read the recorder nowhere in `body`.
- Copy: `Clipboard.copy(json)` with `model.inUse.storedJSON()`. Copy and Clear are disabled while the report has no builds.

Place it in `DiagnosticsView` after the whole `if let report … else …`, inside the same `VStack`, with `.padding(.top, LLA.Space.l)` like the other sections.

- [ ] **Step 4: Run them to see them pass**

Run: `./Scripts/test-swift.sh --filter 'InUseSectionTests|ThreadDeleteDiagnosticsTests|openingDiagnosticsRefreshesACachedMirrorReport|GlyphTests'`
Expected: PASS.

- [ ] **Step 5: Lint and commit**

```bash
swift format lint --strict --recursive Sources Tests Apps Package.swift
git add Sources/WorkspaceUI Tests/WorkspaceUITests/InUseSectionTests.swift
git commit -m "Show numbers from use in Diagnostics"
```

---

### Task 7: The record, the checks and the baseline

**Files:**
- Create: `docs/decisions/D-NNN-numbers-from-use-stay-on-the-device.md` (take NNN with `Scripts/docs-index.sh --next` when the pull request opens)
- Create: `docs/verification/YYYY-MM-DD-fault-counters.md` (the day it is run)
- Modify: `AGENTS.md` (Layout), `docs/milestones.md`

**Interfaces:**
- Consumes: everything above.
- Produces: the decision that A2, A3 and F2 to F4 refer to.

- [ ] **Step 1: Write the decision.** One entry in the log's style. It amends no decision. It says:
  - the closed list: every counter with its rule from "What each counter means", and what is never collected (the spec's list);
  - local only: no upload without a new decision; a system backup copies preferences, and Universal Clipboard can carry a Copy to the owner's other devices;
  - the removal rule: a number that decides nothing after two releases is deleted;
  - it follows D-035 by having no field for text; D-252's reveal numbers stand;
  - `snapshotsOvertaken` counts any applied event, text included, so it is an upper bound.
- [ ] **Step 2: Add to `AGENTS.md`'s Layout** one bullet: `Sources/WorkspaceUI/InUse/` holds the numbers from use: `InUseReport` (the closed schema: numbers and enums only; a new field decodes as absent, never raising the schema), `InUseRecorder` (the only writer of the `inUse` preference; not observable, read by no transcript view), `InUseSection` (the words and the section); `WorkspaceClient.faults` counts gaps; `ScriptedTransport.lose` makes one in a test. Add a row at the end of the last table in `docs/milestones.md`: `| Numbers from use (D-NNN) | Broken-rule counters in Diagnostics | Fixture-tested | ` followed by the suites `InUseReportTests`, `InUseRecorderTests`, `InUseCountTests` and `InUseSectionTests`.
- [ ] **Step 3: Confirm `Scripts/ci_scope.py` needs no change.** Every new file is under `Sources/WorkspaceClient`, `Sources/WorkspaceUI`, `Apps` or an existing `Tests/*Tests` folder, which its rules cover.

Run: `printf 'Sources/WorkspaceUI/InUse/InUseReport.swift\0' | python3 Scripts/ci_scope.py`
Expected: `apple=true`, `apps=true`, `layout=true`, `hub=false`, `runtime=false`.

- [ ] **Step 4: Run the full checks**

```bash
./Scripts/test-swift.sh
swift format lint --strict --recursive Sources Tests Apps Package.swift
Scripts/docs-index.sh --check
```
Expected: all pass.

- [ ] **Step 5: Check by hand, in a Debug build and a Release build of the Mac app and on the iPhone Simulator.** Use `B4APP_RUNTIME_DIR` and `B4APP_DATA_DIR` as `AGENTS.md` says, and make no runtime thread. Open Settings, Diagnostics:
  - the section shows before the coordinator answers, and this build's title has 8 hexadecimal digits that are not zeros;
  - they match `dwarfdump --uuid` of the image that holds the code (in a Debug build that may be the app's `.debug.dylib`, not its main executable);
  - quit within 30 s of opening a thread that already exists, start again: `reads` was kept;
  - Copy gives JSON holding only numbers, enums and UUIDs; Clear brings back "Not measured".

Record what was seen, and what was not checked, in the verification file.

- [ ] **Step 6: Commit and open the pull request.** Its description says which numbers are the baseline, that `staleReadsRefused` stays "Not measured" until step 6, and that counting is on in every flavour, `hosted` included, by the spec's proposal, which the owner may still refuse (owner decision 4).

```bash
git add AGENTS.md docs/milestones.md docs/decisions/D-*-numbers-from-use-stay-on-the-device.md \
  docs/verification/*-fault-counters.md
git commit -m "Record that numbers from use stay on the device"
```

## For the plans that follow

- **A2 (step 5)** finds `ScriptedTransport.lose` already there, with the signature its plan gives. In `observe` it replaces the call after `inUse.repairTaken()` and keeps that line, counting a signal once and not each retry. It leaves the counting in `WorkspaceClient.handle` ahead of its cursor reset, or every gap is lost. `aHoleIsCountedOnce` and `InUseCountTests` must pass unchanged.
- **A3 (step 6)** keeps `inUse.heard(event)` ahead of the rule that skips a row. `upToDate(_:asked:)` calls `readMerged(refused:)` once for each read of the selected thread: true when the read was refused whole or a newer item or turn was kept, false otherwise. `readLanded(mark)` stays where the detail is set, after it. A read refused whole is then still in `reads`; a refresh or reconcile merged before the detail is on screen is not (D-444). `InUseCountTests` must pass unchanged.
- **C 10 (step 10)** changes the pace. `aTurnsEndReportsWhatWasNotYetShown` reads what was shown, so it need not change.
- **F2 and F3 (step 12)** add `stalls`, `felt`, `opens` and `turns` as fields that decode as empty when absent, their caps, and the "under 20 samples: median and worst only" rule.
