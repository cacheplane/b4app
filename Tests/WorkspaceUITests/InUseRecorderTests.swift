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
      let reason = await desync.next()
      try #require(reason == .gap)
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
}
