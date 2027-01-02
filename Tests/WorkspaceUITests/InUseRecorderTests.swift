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

  /// Holes of one event each; the client goes on past each by itself.
  private func tear(_ holes: Int, in client: WorkspaceClient, _ transport: ScriptedTransport) async throws {
    var desync = await client.desync().makeAsyncIterator()
    for _ in 0..<holes {
      transport.lose()
      transport.emit(PhoneFixture.link(.connected))
      let reason = await desync.next()
      try #require(reason == .gap)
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
    // A count after the write waits for a write of its own.
    recorder.turnEnded()
    try await waitUntil("the next write waits") { clock.sleepingCount == 1 }
    #expect(preferences.writes(of: "inUse") == 1)
    clock.advance(by: .seconds(30))
    try await waitUntil("written again") { preferences.writes(of: "inUse") == 2 }
    #expect(recorder.faults.turns == 101)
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
    // Released builds: a report keeps one Debug build only, and the tests run in one.
    let released: (FlavorTag) -> BuildIdentity = { flavor in
      var build = BuildIdentity.current(flavor: flavor)
      build.debug = false
      return build
    }
    let preferences = InMemoryPreferences()
    let beta = InUseRecorder(preferences: preferences, clock: TestClock())
    beta.flavor = .beta
    beta.identity = released
    beta.turnEnded()
    beta.flush()
    let prod = InUseRecorder(preferences: preferences, clock: TestClock())
    prod.flavor = .prod
    prod.identity = released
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

  // MARK: - Stalls and the last minute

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
    func counted() -> Int? { recorder.report().builds.last?.stalls.first?.wall.counts.reduce(0, +) }
    #expect(counted() == 1_001)
    // The turn of the loop that wrote can be slow by itself: it is not counted, and starts no other write.
    recorder.spanEnded(span(40), in: streaming)
    #expect(!recorder.writeIsDue && counted() == 1_001)
    recorder.spanEnded(span(40), in: streaming)
    #expect(recorder.writeIsDue && counted() == 1_002)
  }

  /// What the recorder itself takes is no stall of the app's, in the counts or in a moment.
  @Test func theRecordersOwnWriteIsNoStall() throws {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
    recorder.spanEnded(span(20), in: streaming)
    recorder.flush()
    recorder.spanEnded(span(300), in: .init(phase: .opening, size: .more))
    recorder.spanEnded(span(40), in: streaming)
    // One made as the app went out of sight was in a span the meter dropped.
    recorder.flush()
    recorder.isSeen = false
    recorder.isSeen = true
    recorder.spanEnded(span(50), in: streaming)
    recorder.keepMoment()
    let report = recorder.report()
    #expect(report.builds.last?.stalls.map(\.phase) == [.streaming])
    #expect(report.builds.last?.stalls.first?.wall.total == 110_000)
    #expect(report.felt.last?.entries.compactMap(\.wall) == [20_000, 40_000, 50_000])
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

  /// Key presses that take longer than a frame are stalls: when each came would be how the owner types.
  @Test func aMomentKeepsNoTypingRhythm() throws {
    let clock = TestClock()
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: clock)
    for gap in [180, 420, 95, 610, 240, 1_300] {
      recorder.spanEnded(span(20), in: streaming)
      clock.advance(by: .milliseconds(gap))
    }
    recorder.repairTaken()
    clock.advance(by: .milliseconds(999))
    recorder.keepMoment()
    let entries = try #require(recorder.report().felt.last?.entries)
    #expect(entries.allSatisfy { $0.before.isMultiple(of: 1_000_000) })
    let stalls = entries.filter { $0.kind == .stall }
    #expect(stalls.map(\.before) == [3, 3, 3, 3, 2, 2].map { $0 * 1_000_000 })
    #expect(entries.last?.kind == .fault && entries.last?.before == 0)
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

  /// A cleared report is not filled again by what began before.
  @Test func clearForgetsWhatRuns() {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
    let mark = recorder.openPressed(threadId: "t1")
    recorder.sendPressed("s1", threadId: "t1", kind: .codex)
    recorder.clear()
    recorder.openPublished(mark, items: 3, prepared: false)
    while recorder.loopWaited() {}
    recorder.sendAccepted("s1", turnId: "u1", joined: false)
    recorder.heard(Self.turnEnd)
    #expect(!recorder.isOpening && recorder.runningTurns.isEmpty)
    #expect(recorder.report().builds.isEmpty)
  }

  /// The write that a stall is excused for is gone with the report it wrote.
  @Test func aStallAfterClearStartsAWrite() async throws {
    let (preferences, clock) = (CountingPreferences(), TestClock())
    let recorder = InUseRecorder(preferences: preferences, clock: clock)
    recorder.spanEnded(span(17), in: streaming)
    try await waitUntil("one write waits") { clock.sleepingCount == 1 }
    clock.advance(by: .seconds(30))
    try await waitUntil("written") { preferences.writes(of: "inUse") == 1 }
    recorder.clear()
    recorder.spanEnded(span(40), in: streaming)
    #expect(recorder.writeIsDue)
  }

  private static let turnEnd = PhoneFixture.turnEvent(
    .turnFinished, PhoneFixture.turn("u1", in: "t1", operationId: "op", status: .terminal))

  /// What ended and what went wrong, in order. A read, a merge or a snapshot with nothing wrong is no entry.
  @Test func theMinuteHoldsWhatEndedAndWhatWentWrong() async throws {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
    let (client, transport) = try await readyClient()
    recorder.watch(client)
    try await tear(2, in: client, transport)
    recorder.collect()  // two holes found at once are one entry
    recorder.readLanded(recorder.readAsked(threadId: "t1"))
    recorder.readMerged(refused: false)
    recorder.snapshotAnswered(asked: recorder.snapshotAsked())

    let mark = recorder.openPressed(threadId: "t2")
    recorder.openPublished(mark, items: 3, prepared: false)
    while recorder.loopWaited() {}
    recorder.sendPressed("s1", threadId: "t1", kind: .codex)
    recorder.sendAccepted("s1", turnId: "u1", joined: false)
    let (read, snapshot) = (recorder.readAsked(threadId: "t1"), recorder.snapshotAsked())
    recorder.heard(Self.turnEnd)
    recorder.readLanded(read)
    recorder.readMerged(refused: true)
    recorder.snapshotAnswered(asked: snapshot)
    recorder.liveTextCut()

    recorder.keepMoment()
    let entries = try #require(recorder.report().felt.last?.entries)
    #expect(entries.map(\.kind) == [.fault, .open, .turn, .fault, .fault, .fault, .fault])
    #expect(
      entries.compactMap(\.fault) == [.gap, .readOvertaken, .staleRead, .snapshotOvertaken, .liveTextCut])
    #expect(entries.compactMap(\.open?.outcome) == [.settled])
    #expect(entries.compactMap(\.turn?.outcome) == [.completed])
    await client.close()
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
}
