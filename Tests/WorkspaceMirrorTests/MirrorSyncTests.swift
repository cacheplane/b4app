import Foundation
import Synchronization
import Testing
import WorkspaceClient
import WorkspaceProtocol
import WorkspaceSync

@testable import WorkspaceMirror

/// Collects what `MirrorSync` hands to `onBatch`.
actor BatchRecorder {
  private(set) var batches: [AppliedBatch] = []
  func record(_ batch: AppliedBatch) { batches.append(batch) }
}

/// Collects what `MirrorSync` hands to `onStatus`.
actor StatusRecorder {
  private(set) var all: [MirrorSyncStatus] = []
  func record(_ status: MirrorSyncStatus) { all.append(status) }
}

/// Wakes waiters whenever something a `MirrorSync` test can observe may have changed: a hub call
/// starting or ending (`ProbedHub`), a batch, or a status. The sync changes the store only before one
/// of those, so `until` re-checks its condition exactly when it can have become true, not on a clock.
final class SyncSignal: Sendable {
  private struct State {
    var generation = 0
    var waiters: [CheckedContinuation<Void, Never>] = []
  }
  private let state = Mutex(State())

  func fire() {
    let waiters = state.withLock { state in
      state.generation += 1
      defer { state.waiters = [] }
      return state.waiters
    }
    for waiter in waiters { waiter.resume() }
  }

  /// Returns once `condition` holds, checking it now and after each signal. The timeout is only a
  /// guard so a failing test ends; the expected path never waits on it.
  func until(
    _ what: String, timeout: Duration = .seconds(60), _ condition: () async throws -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + timeout
    let alarm = Task { [self] in
      guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
      fire()
    }
    defer { alarm.cancel() }
    while true {
      let seen = state.withLock { $0.generation }
      if try await condition() { return }
      if ContinuousClock.now >= deadline {
        throw WorkspaceError(.internalError, "timed out waiting for \(what)")
      }
      await next(after: seen)
    }
  }

  /// Suspends until a signal after generation `seen` (at once if one has already come).
  private func next(after seen: Int) async {
    await withCheckedContinuation { continuation in
      let fired = state.withLock { state in
        if state.generation != seen { return true }
        state.waiters.append(continuation)
        return false
      }
      if fired { continuation.resume() }
    }
  }
}

/// A one-shot latch: `wait()` returns once `open()` has been called, at once if it already has.
final class Gate: Sendable {
  private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

  func open() {
    let waiters = state.withLock { state in
      state.open = true
      defer { state.waiters = [] }
      return state.waiters
    }
    for waiter in waiters { waiter.resume() }
  }

  func wait() async {
    await withCheckedContinuation { continuation in
      let open = state.withLock { state in
        if !state.open { state.waiters.append(continuation) }
        return state.open
      }
      if open { continuation.resume() }
    }
  }
}

/// Forwards to `base`, firing `signal` as each call starts and ends, and counts the long polls in
/// flight so a test can tell when the loop is parked waiting for news.
final class ProbedHub: HubAPI {
  let base: any HubAPI
  let signal: SyncSignal
  private let waiting = Mutex(0)
  private let started = Mutex(0)
  private let waits = Mutex<[Int]>([])
  /// Pulls asked to wait for news (`wait > 0`) that have not returned.
  var longPollsInFlight: Int { waiting.withLock { $0 } }
  /// Every hub call that has started, of any kind.
  var calls: Int { started.withLock { $0 } }
  var pullWaits: [Int] { waits.withLock { $0 } }
  private let reading = Mutex<(now: Int, together: Bool)>((0, false))
  /// Whether a pull and a transcript fetch, or two of either, were ever in flight together.
  var readsOverlapped: Bool { reading.withLock { $0.together } }

  private func alone<T>(_ call: () async throws -> T) async rethrows -> T {
    reading.withLock { $0 = ($0.now + 1, $0.together || $0.now > 0) }
    defer { reading.withLock { $0.now -= 1 } }
    return try await call()
  }

  init(_ base: any HubAPI, _ signal: SyncSignal) {
    self.base = base
    self.signal = signal
  }

  private func probe<T>(_ call: () async throws -> T) async rethrows -> T {
    started.withLock { $0 += 1 }
    signal.fire()
    defer { signal.fire() }
    return try await call()
  }

  func enroll(_ request: EnrollRequest) async throws -> EnrollResponse {
    try await probe { try await base.enroll(request) }
  }
  func me() async throws -> MeResponse { try await probe { try await base.me() } }
  func push(_ changes: [SyncChange]) async throws -> PushResponse {
    try await probe { try await base.push(changes) }
  }
  func pull(after: Int, limit: Int, wait: Int) async throws -> PullResponse {
    waits.withLock { $0.append(wait) }
    if wait > 0 { waiting.withLock { $0 += 1 } }
    defer { if wait > 0 { waiting.withLock { $0 -= 1 } } }
    return try await probe {
      try await alone { try await base.pull(after: after, limit: limit, wait: wait) }
    }
  }
  func transcript(threadId: String, after: (sequence: Int, id: String)?) async throws -> TranscriptPage {
    try await probe { try await alone { try await base.transcript(threadId: threadId, after: after) } }
  }
  func snapshot() async throws -> SnapshotResponse { try await probe { try await base.snapshot() } }
  func devices() async throws -> [DeviceInfo] { try await probe { try await base.devices() } }
  func mintPairingCode() async throws -> PairingCodeResponse {
    try await probe { try await base.mintPairingCode() }
  }
  func revokeSelf() async throws { try await probe { try await base.revokeSelf() } }
}

/// `POST /v1/changes`'s body, to measure what a push sent.
private struct Body: Encodable { var changes: [SyncChange] }

private let link = MirrorLink(
  hubURL: "http://localhost:8080", deviceId: "phone-1", deviceName: "Test Phone", tokenRef: "secret:t",
  orgSlug: "o", username: "u")

@Suite struct MirrorSyncTests {
  @Test func pullsAppliesAdvancesTheCursorAndReportsEachBatch() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let hub = FakeHubAPI(stored: Array(try fixtureAsStored().prefix(8)))
    let recorder = BatchRecorder()
    let signal = SyncSignal()
    let sync = MirrorSync(
      store: store, api: ProbedHub(hub, signal),
      onBatch: {
        await recorder.record($0)
        signal.fire()
      })
    let running = Task { await sync.run() }

    try await signal.until("first page") { store.cursor == 8 }
    #expect(try store.items(threadId: "thread-1").count == 4)
    await hub.append(Array(try fixtureAsStored()[8...]))
    try await signal.until("second page") { store.cursor == 17 }
    #expect(try store.thread(id: "thread-1")?.title == "Renamed")
    try await signal.until("batches") { await recorder.batches.count >= 2 }
    let batches = await recorder.batches
    #expect(batches.first?.touchedThreadIds == ["thread-1"])
    #expect(batches.first?.touchedItems.count == 4)
    #expect(batches.first?.skipped == 0)
    #expect(batches.last?.skipped == 0)
    #expect(batches.allSatisfy { $0.undecodableRows == 0 })
    #expect(try store.link()?.lastSyncAt != nil)
    #expect(try store.link()?.lastError == nil)

    await sync.stop()
    await running.value
  }

  /// Task 14: a 401 means the hub no longer takes this token. The loop stops (retrying could not help)
  /// and says so once, so the phone signs out.
  @Test func a401StopsTheLoopAndReportsItOnce() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let hub = FakeHubAPI()
    try await hub.revokeSelf()
    let refused = Mutex(0)
    let sync = MirrorSync(
      store: store, api: hub, onBatch: { _ in }, initialBackoff: .milliseconds(5),
      onUnauthorized: { refused.withLock { $0 += 1 } })
    // `run()` returns once the loop has ended.
    await sync.run()
    #expect(refused.withLock { $0 } == 1)
    // Other failures keep retrying, as before.
    let flaky = FakeHubAPI()
    await flaky.setFailNext(HubError(kind: "execution_error", code: "transport", message: "down", status: 0))
    let signal = SyncSignal()
    let calls = Mutex(0)
    let other = MirrorSync(
      store: store, api: ProbedHub(flaky, signal), onBatch: { _ in }, initialBackoff: .milliseconds(5),
      onUnauthorized: { calls.withLock { $0 += 1 } })
    let running = Task { await other.run() }
    try await signal.until("a pull after the failure") { await flaky.pushed.count >= 1 }
    await other.stop()
    await running.value
    #expect(calls.withLock { $0 } == 0)
  }

  @Test(arguments: [false, true], [false, true])
  func floorTwoFeedAndSnapshotRequireACompatibleMirror(startFromSnapshot: Bool, modern: Bool) async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    _ = try store.apply(try fixtureAsStored())
    try store.setCursor(17)
    let cachedThread = try #require(try store.thread(id: "thread-1"))
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MirrorFloorProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let api = HTTPHubAPI(
      baseURL: URL(string: "https://mirror-floor.test")!, token: { "fixture-token" },
      session: session, client: modern ? .phoneMirrorV2 : .phoneMirror)
    let signal = SyncSignal()
    let batches = BatchRecorder()
    let onBatch: @Sendable (AppliedBatch) async -> Void = { batch in
      await batches.record(batch)
      signal.fire()
    }
    let sync = MirrorSync(
      store: store, api: api, onBatch: onBatch, onStatus: { _ in signal.fire() },
      initialBackoff: .seconds(60), startFromSnapshot: startFromSnapshot)
    let running = Task { await sync.run() }
    do {
      try await signal.until("phone sync result") {
        if modern { return store.cursor == 18 }
        return try store.link()?.lastError != nil
      }
    } catch {
      await sync.stop()
      await running.value
      throw error
    }
    await sync.stop()
    await running.value

    if modern {
      let connection = try #require(try store.connections().first { $0.id == "protocol-connection" })
      #expect(connection.peerProfile == .agentProtocol)
      #expect(connection.agentId == "fixture-agent")
      #expect(connection.authMode == nil)
      #expect(store.cursor == 18)
      #expect(!(await batches.batches.isEmpty))
    } else {
      let endpoint = startFromSnapshot ? "snapshot" : "changes"
      #expect(try store.link()?.lastError == "Hub error 409 client_too_old: refused \(endpoint)")
      #expect(store.cursor == 17)
      #expect(try store.thread(id: "thread-1") == cachedThread)
      #expect(await batches.batches.isEmpty)
    }
  }

  @Test func resyncUsesTheSnapshot() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    _ = try store.apply(try fixtureAsStored())
    var stale = try #require(try fixtureAsStored()[1].value?.objectValue)
    stale["id"] = "thread-gone"
    stale["nativeThreadId"] = "native-gone"
    _ = try store.apply([change("threads", "thread-gone", "insert", value: .object(stale))])
    try store.setCursor(500)
    let fixture = try fixtureAsStored()
    let fake = FakeHubAPI(stored: fixture)
    await fake.setSnapshot(SnapshotResponse(changes: fixture, clocks: [], next: fixture.count))
    let hub = PrunedHub(base: fake, tip: fixture.count)
    let recorder = BatchRecorder()
    let signal = SyncSignal()
    let sync = MirrorSync(
      store: store, api: ProbedHub(hub, signal),
      onBatch: {
        await recorder.record($0)
        signal.fire()
      })
    let running = Task { await sync.run() }

    try await signal.until("snapshot applied") { store.cursor == fixture.count }
    #expect(try store.thread(id: "thread-gone") == nil)
    #expect(try store.items(threadId: "thread-1").count == 4)
    #expect(hub.snapshotCalls == 1)
    try await signal.until("snapshot batch") {
      await recorder.batches.contains { !$0.touchedThreadIds.isEmpty }
    }
    await sync.stop()
    await running.value
  }

  @Test func aRebuiltMirrorHasASyncTimeBeforeWaitingForMoreChanges() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let hub = FakeHubAPI(stored: [])
    await hub.setSnapshot(SnapshotResponse(changes: [], clocks: [], next: 13))
    let signal = SyncSignal()
    let probe = ProbedHub(hub, signal)
    let sync = MirrorSync(store: store, api: probe, onBatch: { _ in }, startFromSnapshot: true)
    let running = Task { await sync.run() }

    try await signal.until("waiting for more changes") { probe.longPollsInFlight == 1 }
    #expect(store.cursor == 13)
    #expect(probe.pullWaits.first == 0)
    #expect(try store.link()?.lastSyncAt != nil)
    #expect(await sync.lastSyncAt != nil)
    await sync.stop()
    await running.value
  }

  @Test func aRebuiltMirrorStartsFromTheSnapshotNotFromZero() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let fixture = try fixtureAsStored()
    let hub = FakeHubAPI(stored: fixture)
    // The snapshot holds less than the feed, so which one was used shows in the rows.
    await hub.setSnapshot(
      SnapshotResponse(changes: Array(fixture.prefix(2)), clocks: [], next: fixture.count))
    let signal = SyncSignal()
    let sync = MirrorSync(
      store: store, api: ProbedHub(hub, signal), onBatch: { _ in }, startFromSnapshot: true)
    let running = Task { await sync.run() }

    try await signal.until("snapshot applied") { store.cursor == fixture.count }
    #expect(try store.thread(id: "thread-1") != nil)
    #expect(try store.turns(threadId: "thread-1").isEmpty)
    await sync.stop()
    await running.value
  }

  @Test func outboxIsPushedThenPulledBack() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    _ = try store.apply(try fixtureAsStored())
    try store.setCursor(17)
    _ = try store.updateThread(id: "thread-1", title: "From phone", pinned: true, archived: nil)
    #expect(store.outboxCount == 2)
    let hub = FakeHubAPI(stored: try fixtureAsStored())
    await hub.setPlatform("ios")
    let signal = SyncSignal()
    let sync = MirrorSync(store: store, api: ProbedHub(hub, signal), onBatch: { _ in })
    let running = Task { await sync.run() }

    try await signal.until("outbox drained") { store.outboxCount == 0 }
    // The hub echoes the phone's own changes back; they apply as no-ops and the cursor moves past them.
    try await signal.until("pulled back") { store.cursor == 19 }
    let sent = await hub.pushed.flatMap { $0 }
    #expect(sent.map(\.deviceSeq) == [1, 2])
    #expect(sent.map(\.column) == ["title", "pinned"])
    let stored = await hub.stored.suffix(2)
    #expect(stored.map(\.deviceSeq) == [1, 2])
    let thread = try #require(try store.thread(id: "thread-1"))
    #expect(thread.title == "From phone" && thread.pinned)
    #expect(try store.refusedUploads == 0)
    await sync.stop()
    await running.value
  }

  @Test func theHubRefusalsAreCountedAndRemovedWithTheirBatch() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    _ = try store.apply(try fixtureAsStored())
    try store.setCursor(13)
    _ = try store.updateThread(id: "thread-1", title: "From phone", pinned: nil, archived: nil)
    // `threads.environmentId` is the Mac's: an ios device's update of it is refused and covered.
    try store.queueRaw(
      deviceSeq: 2, table: "threads", rowId: "thread-1", column: "environmentId", value: "\"p9\"")
    let hub = FakeHubAPI(stored: try fixtureAsStored())
    await hub.setPlatform("ios")
    let signal = SyncSignal()
    let sync = MirrorSync(store: store, api: ProbedHub(hub, signal), onBatch: { _ in })
    let running = Task { await sync.run() }

    try await signal.until("outbox drained") { store.outboxCount == 0 }
    #expect(try store.refusedUploads == 1)
    let sent = await hub.pushed.flatMap { $0 }
    #expect(sent.map(\.deviceSeq) == [1, 2])
    await sync.stop()
    await running.value
  }

  @Test func offlineEditsWaitAndDrainWhenTheHubReturns() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    _ = try store.apply(try fixtureAsStored())
    try store.setCursor(13)
    _ = try store.updateThread(id: "thread-1", title: "Offline edit", pinned: nil, archived: nil)
    _ = try store.saveDraft(threadId: "thread-1", text: "half a thought")
    let queued = store.outboxCount
    #expect(queued == 2)  // a title, and a new draft row

    let hub = FakeHubAPI(stored: try fixtureAsStored())
    await hub.setPlatform("ios")
    let offline = HubError(kind: "transport", code: "transport", message: "offline", status: 0)
    await hub.setFailNext(offline)
    // Driven by the statuses the sync reports, not by a clock: it awaits `onStatus` before it backs
    // off, so the callback sees the outbox as the failed attempt left it and arms the second failure
    // before the next attempt can start.
    let (statuses, sink) = AsyncStream.makeStream(of: MirrorSyncStatus.self)
    let failures = Mutex(0)
    let outboxAtFailures = Mutex<[Int]>([])
    let sync = MirrorSync(
      store: store, api: hub, onBatch: { _ in },
      onStatus: { status in
        if status.lastError != nil {
          outboxAtFailures.withLock { $0.append(store.outboxCount) }
          let failure = failures.withLock { count in
            count += 1
            return count
          }
          if failure == 1 { await hub.setFailNext(offline) }
        }
        sink.yield(status)
      },
      initialBackoff: .milliseconds(50), maxBackoff: .milliseconds(200))
    let running = Task { await sync.run() }

    var reported = statuses.makeAsyncIterator()
    #expect(await reported.next()?.lastError != nil)
    #expect(await reported.next()?.lastError != nil)
    // The hub is back: the next status is the pull after the push that drained the outbox.
    #expect(await reported.next()?.lastError == nil)
    #expect(outboxAtFailures.withLock { $0 } == [queued, queued])
    #expect(store.outboxCount == 0)
    #expect(await hub.pushed.flatMap { $0 }.count == queued)
    #expect(try store.link()?.lastError == nil)
    #expect(try store.thread(id: "thread-1")?.title == "Offline edit")
    await sync.stop()
    await running.value
  }

  @Test func pushesGoInBatchesOfAtMost500() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    _ = try store.apply(try fixtureAsStored())
    try store.setCursor(13)
    for seq in 1...1100 {
      try store.queueRaw(
        deviceSeq: seq, table: "threads", rowId: "thread-1", column: "title", value: "\"t\(seq)\"")
    }
    let hub = FakeHubAPI(stored: try fixtureAsStored())
    let signal = SyncSignal()
    let sync = MirrorSync(store: store, api: ProbedHub(hub, signal), onBatch: { _ in })
    let running = Task { await sync.run() }

    try await signal.until("outbox drained") { store.outboxCount == 0 }
    // The first request is the empty sequence check.
    #expect(await hub.pushed.map(\.count) == [0, 500, 500, 100])
    await sync.stop()
    await running.value
  }

  @Test func aBacklogLargerThan8MiBDrainsInSeveralPushes() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    _ = try store.apply(try fixtureAsStored())
    try store.setCursor(13)
    // Seven 1.5 MiB titles: 10.5 MiB, each change under the hub's 2 MiB value limit.
    let big = String(repeating: "x", count: 1_572_864)
    for seq in 1...7 {
      try store.queueRaw(
        deviceSeq: seq, table: "threads", rowId: "thread-1", column: "title", value: "\"\(seq)\(big)\"")
    }
    let hub = FakeHubAPI(stored: try fixtureAsStored())
    let signal = SyncSignal()
    let sync = MirrorSync(store: store, api: ProbedHub(hub, signal), onBatch: { _ in })
    let running = Task { await sync.run() }

    try await signal.until("outbox drained") { store.outboxCount == 0 }
    let pushed = await hub.pushed
    // The first request is the empty sequence check; then five changes (7.5 MiB) and two.
    #expect(pushed.map(\.count) == [0, 5, 2])
    for batch in pushed {
      let body = try JSONCoding.encoder.encode(Body(changes: batch))
      #expect(body.count <= MirrorSync.pushBytes)
    }
    #expect(pushed.flatMap { $0 }.map(\.deviceSeq) == Array(1...7))
    await sync.stop()
    await running.value
  }

  @Test func aPushAlwaysCarriesAtLeastOneChange() throws {
    let change = SyncChange(
      deviceSeq: 1, wall: 1, table: "threads", rowId: "t", op: "update", column: "title", value: "long",
      hlc: macClock.next().rawValue)
    var second = change
    second.deviceSeq = 2
    #expect(MirrorStore.uploadPrefix([change, second], rows: 500, bytes: 1).map(\.deviceSeq) == [1])
    #expect(MirrorStore.uploadPrefix([change, second], rows: 1, bytes: .max).map(\.deviceSeq) == [1])
    #expect(MirrorStore.uploadPrefix([change, second], rows: 500, bytes: .max).count == 2)
    #expect(MirrorStore.uploadPrefix([], rows: 500, bytes: 1).isEmpty)
  }

  @Test func theRefusedCountSurvivesReopeningTheFile() throws {
    let path = NSTemporaryDirectory() + "mirror-\(UUID().uuidString.prefix(8)).sqlite"
    defer { MirrorStoreTests.remove(path) }
    do {
      let store = try MirrorStore(path: path)
      try store.queueRaw(deviceSeq: 1, table: "threads", rowId: "t", column: "title", value: "\"x\"")
      try store.completeUpload(through: 1, refused: 2)
      #expect(store.outboxCount == 0)
      #expect(try store.refusedUploads == 2)
    }
    let reopened = try MirrorStore(path: path)
    #expect(try reopened.refusedUploads == 2)
    #expect(try reopened.lastDeviceSeq == 1)
  }

  @Test func theSequenceCounterIsRaisedToTheHubsRecordBeforeAnyPush() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let hub = FakeHubAPI()
    await hub.setPlatform("ios")
    // The hub has recorded sequence 40 for this device (a restored backup lost the phone's counter).
    _ = try await hub.push([
      SyncChange(
        deviceSeq: 40, wall: 1, table: "drafts", rowId: "x", op: "insert", column: nil, value: nil,
        hlc: macClock.next().rawValue)
    ])
    let signal = SyncSignal()
    let sync = MirrorSync(store: store, api: ProbedHub(hub, signal), onBatch: { _ in })
    let running = Task { await sync.run() }

    try await signal.until("counter raised") { try store.lastDeviceSeq == 40 }
    await sync.stop()
    await running.value
  }

  @Test func aNudgeWakesALongPollSoALocalWriteGoesOutAtOnce() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    _ = try store.apply(try fixtureAsStored())
    try store.setCursor(13)
    let hub = FakeHubAPI(stored: try fixtureAsStored())
    await hub.setPlatform("ios")
    let signal = SyncSignal()
    let probed = ProbedHub(hub, signal)
    let sync = MirrorSync(store: store, api: probed, onBatch: { _ in })
    let running = Task { await sync.run() }
    try await signal.until("parked in its 25 s long poll") { probed.longPollsInFlight > 0 }

    _ = try store.updateThread(id: "thread-1", title: "Nudged", pinned: nil, archived: nil)
    await sync.nudge()
    try await signal.until("pushed without waiting out the poll", timeout: .seconds(5)) {
      store.outboxCount == 0
    }
    #expect(await hub.stored.last?.value == "Nudged")
    await sync.stop()
    await running.value
  }

  @Test func failuresAreRecordedAndRetriedWithBackoff() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let hub = FakeHubAPI(stored: Array(try fixtureAsStored().prefix(2)))
    await hub.setFailNext(HubError(kind: "transport", code: "transport", message: "offline", status: 0))
    // The sync reports the failure and then waits inside `onStatus` (before its backoff) until the
    // test has looked, so the retry cannot clear the error first.
    let looked = Gate()
    let signal = SyncSignal()
    let sync = MirrorSync(
      store: store, api: ProbedHub(hub, signal), onBatch: { _ in },
      onStatus: { status in
        signal.fire()
        if status.lastError != nil { await looked.wait() }
      },
      initialBackoff: .milliseconds(300), maxBackoff: .seconds(1))
    let running = Task { await sync.run() }

    try await signal.until("error recorded") { try store.link()?.lastError != nil }
    #expect(try store.link()?.lastError?.contains("offline") == true)
    #expect(store.cursor == 0)
    #expect(await sync.lastError?.contains("offline") == true)
    looked.open()
    // The cursor moves before the success is recorded, so wait for both.
    try await signal.until("recovered") { try store.cursor == 2 && store.link()?.lastError == nil }
    #expect(await sync.lastError == nil)
    await sync.stop()
    await running.value
  }

  @Test func statusCallbackReportsAFailureAndClearsItOnSuccess() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let hub = FakeHubAPI(stored: Array(try fixtureAsStored().prefix(2)))
    await hub.setFailNext(HubError(kind: "transport", code: "transport", message: "offline", status: 0))
    let statuses = StatusRecorder()
    let signal = SyncSignal()
    let sync = MirrorSync(
      store: store, api: ProbedHub(hub, signal), onBatch: { _ in },
      onStatus: {
        await statuses.record($0)
        signal.fire()
      },
      initialBackoff: .milliseconds(300), maxBackoff: .seconds(1))
    let running = Task { await sync.run() }

    try await signal.until("failure reported") { await statuses.all.first != nil }
    let failure = try #require(await statuses.all.first)
    #expect(failure.lastError?.contains("offline") == true)
    #expect(failure.lastSyncAt == nil)
    try await signal.until("success reported") { await statuses.all.contains { $0.lastError == nil } }
    let success = try #require(await statuses.all.first { $0.lastError == nil })
    #expect(success.lastSyncAt != nil)
    #expect(await sync.lastSyncAt != nil)
    await sync.stop()
    await running.value
  }

  @Test func stopEndsALongPoll() async throws {
    let store = try MirrorStore.inMemory()
    let signal = SyncSignal()
    let probed = ProbedHub(FakeHubAPI(), signal)
    let sync = MirrorSync(store: store, api: probed, onBatch: { _ in })
    let running = Task { await sync.run() }
    try await signal.until("parked in its long poll") { probed.longPollsInFlight > 0 }
    let started = ContinuousClock.now
    await sync.stop()
    await running.value
    // Well under the 25 s poll it ends, with room for a loaded CI runner.
    #expect(ContinuousClock.now - started < .seconds(10))
  }

  @Test func aNudgeDuringFailureReportingSkipsTheBackoff() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let hub = FakeHubAPI(stored: Array(try fixtureAsStored().prefix(2)))
    await hub.setFailNext(HubError(kind: "transport", code: "transport", message: "offline", status: 0))
    let reported = Gate()
    let release = Gate()
    let signal = SyncSignal()
    let sync = MirrorSync(
      store: store, api: ProbedHub(hub, signal), onBatch: { _ in },
      onStatus: { status in
        signal.fire()
        if status.lastError != nil {
          reported.open()
          await release.wait()
        }
      }, initialBackoff: .seconds(600))
    let running = Task { await sync.run() }
    defer {
      Task {
        await sync.stop(); await running.value
      }
    }
    await reported.wait()

    // Reconnection can arrive while the failure callback is still running, before the sleep exists.
    await sync.nudge()
    release.open()
    try await signal.until("recovered without waiting out the backoff") {
      try store.cursor == 2 && store.link()?.lastError == nil
    }
  }

  @Test func aNudgeWakesAnExistingFailureBackoff() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let hub = FakeHubAPI(stored: Array(try fixtureAsStored().prefix(2)))
    await hub.setFailNext(HubError(kind: "transport", code: "transport", message: "offline", status: 0))
    let reported = Gate()
    let signal = SyncSignal()
    let sync = MirrorSync(
      store: store, api: ProbedHub(hub, signal), onBatch: { _ in },
      onStatus: { status in
        if status.lastError != nil { reported.open() }
        signal.fire()
      }, initialBackoff: .seconds(600))
    let running = Task { await sync.run() }
    defer {
      Task {
        await sync.stop(); await running.value
      }
    }
    await reported.wait()
    // Give the loop a chance to enter the retry sleep; the other test covers the earlier window.
    try await Task.sleep(for: .milliseconds(100))

    await sync.nudge()
    try await signal.until("recovered without waiting out the backoff") {
      try store.cursor == 2 && store.link()?.lastError == nil
    }
  }

  @Test func recoveryChecksAQuietHubWithoutWaitingForNewChanges() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let rows = Array(try fixtureAsStored().prefix(2))
    _ = try store.apply(rows)
    try store.setCursor(2)
    let hub = FakeHubAPI(stored: rows)
    await hub.setFailNext(HubError(kind: "transport", code: "transport", message: "offline", status: 0))
    let statuses = StatusRecorder()
    let signal = SyncSignal()
    let probed = ProbedHub(hub, signal)
    let sync = MirrorSync(
      store: store, api: probed, onBatch: { _ in },
      onStatus: {
        await statuses.record($0)
        signal.fire()
      }, initialBackoff: .milliseconds(10))
    let running = Task { await sync.run() }
    defer {
      Task {
        await sync.stop(); await running.value
      }
    }

    // Inspect the request rather than timing it: a loaded full-suite run may be descheduled for
    // longer than the long-poll itself. The recovery request must explicitly ask not to wait.
    try await signal.until("the recovery pull started") { !probed.pullWaits.isEmpty }
    #expect(probed.pullWaits.first == 0)
    try await signal.until("successful recovery pull on an unchanged hub") {
      await statuses.all.contains { $0.lastError == nil }
    }
    #expect(await statuses.all.first?.lastError != nil)
    #expect(try store.link()?.lastError == nil)
    #expect(store.cursor == 2)
  }

  // MARK: - Suspension (the app going to the background)

  @Test func suspendCancelsALongPollAndHoldsTheLoopUntilResume() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    _ = try store.apply(try fixtureAsStored())
    try store.setCursor(13)
    let hub = FakeHubAPI(stored: try fixtureAsStored())
    await hub.setPlatform("ios")
    let signal = SyncSignal()
    let probed = ProbedHub(hub, signal)
    let sync = MirrorSync(store: store, api: probed, onBatch: { _ in })
    let running = Task { await sync.run() }
    try await signal.until("parked in its 25 s long poll") { probed.longPollsInFlight > 0 }

    let started = ContinuousClock.now
    await sync.suspend()
    // Well under the 25 s poll it cancels; a loaded CI runner took 2.3 s.
    #expect(ContinuousClock.now - started < .seconds(10))
    let callsAtSuspend = probed.calls

    // A local edit and a nudge while suspended reach neither the hub nor the outbox's upload.
    _ = try store.updateThread(id: "thread-1", title: "While away", pinned: nil, archived: nil)
    await sync.nudge()
    // A second suspend returns at once and changes nothing.
    await sync.suspend()
    // Proving that nothing happens needs a clock: long enough for a pull or push to have started.
    try await Task.sleep(for: .milliseconds(500))
    #expect(probed.calls == callsAtSuspend)
    #expect(store.outboxCount == 1)

    await sync.resume()
    try await signal.until("the queued edit pushed after resume", timeout: .seconds(5)) {
      store.outboxCount == 0
    }
    #expect(await hub.stored.last?.value == "While away")
    // Resuming a running loop is harmless.
    await sync.resume()
    await sync.stop()
    await running.value
  }

  @Test func suspendWaitsForAPushInFlightToFinishItsStoreWork() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    _ = try store.apply(try fixtureAsStored())
    try store.setCursor(13)
    _ = try store.updateThread(id: "thread-1", title: "In flight", pinned: nil, archived: nil)
    let fake = FakeHubAPI(stored: try fixtureAsStored())
    await fake.setPlatform("ios")
    let gate = Gate()
    let signal = SyncSignal()
    let hub = GatedPushHub(base: fake, gate: gate, signal: signal)
    let probed = ProbedHub(hub, signal)
    let sync = MirrorSync(store: store, api: probed, onBatch: { _ in })
    let running = Task { await sync.run() }
    try await signal.until("the upload waiting at the hub") { hub.waitingPushes > 0 }

    let returned = Mutex(false)
    let suspending = Task {
      await sync.suspend()
      returned.withLock { $0 = true }
    }
    try await Task.sleep(for: .milliseconds(300))
    #expect(returned.withLock { $0 } == false)
    gate.open()
    await suspending.value
    // The push's answer was written to the store before `suspend` returned, and nothing followed it.
    #expect(store.outboxCount == 0)
    let callsAtSuspend = probed.calls
    try await Task.sleep(for: .milliseconds(300))
    #expect(probed.calls == callsAtSuspend)

    await sync.stop()
    await running.value
  }

  @Test func suspendBeforeTheLoopStartsHoldsItAtItsFirstTurn() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let signal = SyncSignal()
    let probed = ProbedHub(FakeHubAPI(stored: Array(try fixtureAsStored().prefix(2))), signal)
    let sync = MirrorSync(store: store, api: probed, onBatch: { _ in })
    await sync.suspend()
    let running = Task { await sync.run() }
    try await Task.sleep(for: .milliseconds(300))
    #expect(probed.calls == 0)
    await sync.resume()
    try await signal.until("first page after resume", timeout: .seconds(5)) { store.cursor == 2 }
    await sync.stop()
    await running.value
  }

  @Test func stopEndsASuspendedLoop() async throws {
    let store = try MirrorStore.inMemory()
    let signal = SyncSignal()
    let probed = ProbedHub(FakeHubAPI(), signal)
    let sync = MirrorSync(store: store, api: probed, onBatch: { _ in })
    let running = Task { await sync.run() }
    try await signal.until("parked in its long poll") { probed.longPollsInFlight > 0 }
    await sync.suspend()
    await sync.stop()
    await running.value
  }
}

/// The hub's window: transcripts withdrawn, and fetched again when they are served.
extension MirrorSyncTests {
  /// A store holding `thread-1` with its four items and two turns, a hub whose feed is that far, and a
  /// sync between them.
  private struct Bench {
    let store: MirrorStore
    let hub: FakeHubAPI
    let probed: ProbedHub
    let signal = SyncSignal()
    let batches = BatchRecorder()
    let sync: MirrorSync

    init() async throws {
      let fixture = try fixtureAsStored()
      store = try MirrorStore.inMemory()
      try store.saveLink(link)
      _ = try store.apply(fixture)
      try store.setCursor(17)
      hub = FakeHubAPI(stored: fixture)
      probed = ProbedHub(hub, signal)
      sync = MirrorSync(
        store: store, api: probed,
        onBatch: { [batches, signal] in
          await batches.record($0)
          signal.fire()
        }, onStatus: { [signal] _ in signal.fire() }, initialBackoff: .milliseconds(5),
        maxBackoff: .milliseconds(20))
    }

    var texts: [String: String] {
      get throws {
        Dictionary(
          uniqueKeysWithValues: try store.items(threadId: "thread-1").map {
            ($0.id, $0.payload["text"]?.stringValue ?? "")
          })
      }
    }

    /// Runs the sync until `condition` holds and the loop then waits for news, so everything it had to
    /// do is done.
    func run(until what: String, _ condition: () async throws -> Bool) async throws {
      let running = Task { await sync.run() }
      var failure: (any Error)?
      do {
        try await signal.until(what) { try await condition() }
        try await signal.until("parked after \(what)") { probed.longPollsInFlight > 0 }
      } catch { failure = error }
      await sync.stop()
      await running.value
      #expect(!probed.readsOverlapped)
      if let failure { throw failure }
    }
  }

  private static let served = WindowEntry(threadId: "thread-1", served: true, hasTranscript: true)
  private static let withheld = WindowEntry(threadId: "thread-1", served: false, hasTranscript: true)

  private func item(_ id: String, _ sequence: Int, text: String) -> StoredChange {
    var row = itemJSON(id: id, threadId: "thread-1", sequence: sequence).objectValue ?? [:]
    row["payload"] = ["text": .string(text)]
    return change("displayItems", id, "insert", value: .object(row), seq: 0)
  }

  private func page(_ changes: [StoredChange], more: Bool = false) -> TranscriptPage {
    TranscriptPage(changes: changes, more: more)
  }

  @Test func aWithdrawalIsPublishedForTheOpenThread() async throws {
    let bench = try await Bench()
    // The page also carries an item of the thread: it is not announced once the transcript is gone.
    var late = item("late", 50, text: "late")
    late.hubSeq = 18
    await bench.hub.append([late])
    await bench.hub.changeWindow([Self.withheld])
    try await bench.run(until: "the withdrawal") { await !bench.batches.batches.isEmpty }
    #expect(try bench.store.items(threadId: "thread-1").isEmpty)
    #expect(try bench.store.historyState(threadId: "thread-1") == .onMac)
    let batches = await bench.batches.batches
    #expect(batches.count == 1)
    #expect(batches.first?.touchedThreadIds == ["thread-1"] && batches.first?.touchedItems == [])
    #expect(await bench.hub.transcriptCalls.isEmpty)
    #expect(await bench.hub.pushed.allSatisfy(\.isEmpty))
    // What the host does with the batch: the thread's event makes an open thread read again.
    let transport = MirrorTransport(store: bench.store, version: "0.2.0")
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    let events = await client.events()
    for batch in batches { transport.publish(batch) }
    let first = await events.first { _ in true }
    #expect(first?.event.kind == .threadUpdated)
    #expect(try await client.request(ThreadRead.self, .init(threadId: "thread-1")).items.isEmpty)
    await client.close()
  }

  @Test func anAvailableEntryFetchesEveryPage() async throws {
    let bench = try await Bench()
    var unordered = item("b", 2, text: "two")
    unordered.value = unordered.value?.objectValue.map { row in
      .object(row.merging(["sequence": .null]) { $1 })
    }
    await bench.hub.setTranscript(
      [
        page([item("a", 1, text: "one")], more: true), page([unordered], more: true),
        page([item("c", 3, text: "three")]),
      ],
      threadId: "thread-1")
    await bench.hub.changeWindow([Self.served])
    try await bench.run(until: "the transcript") {
      try bench.store.historyState(threadId: "thread-1") == .local
        && bench.texts == ["a": "one", "c": "three"]
    }
    #expect(try bench.store.owedTranscripts().isEmpty)
    #expect(
      await bench.hub.transcriptCalls == [
        .init(threadId: "thread-1", sequence: nil, id: nil),
        .init(threadId: "thread-1", sequence: 1, id: "a"),
        // The hub counts an item with no sequence as at 0.
        .init(threadId: "thread-1", sequence: 0, id: "b"),
      ])
    // The thread is published as it begins to load and once it has.
    #expect(await bench.batches.batches.map(\.touchedThreadIds) == [["thread-1"], ["thread-1"]])
    #expect(bench.store.outboxCount == 0)
  }

  @Test func aFailedFetchStaysOwedAndIsRetried() async throws {
    let bench = try await Bench()
    await bench.hub.setTranscript([page([item("a", 1, text: "one")])], threadId: "thread-1")
    await bench.hub.setFailNextTranscript(
      HubError(kind: "execution_error", code: "transport", message: "down", status: 0))
    await bench.hub.changeWindow([Self.served])
    let store = bench.store
    let owedAtRetry = Mutex<[String]>([])
    await bench.hub.setOnTranscript { call in
      if call == 2 { owedAtRetry.withLock { $0 = (try? store.owedTranscripts()) ?? [] } }
    }
    try await bench.run(until: "the retry") { try bench.texts == ["a": "one"] }
    #expect(owedAtRetry.withLock { $0 } == ["thread-1"])
    #expect(await bench.hub.transcriptCalls.count == 2)
    #expect(try bench.store.owedTranscripts().isEmpty)
    #expect(await bench.sync.lastError == nil)
  }

  /// A fetch owed when the app last stopped does not wait for the hub to have news.
  @Test func aFetchOwedFromAnEarlierRunStartsAtOnce() async throws {
    let bench = try await Bench()
    try bench.store.applyWindow([Self.served])
    await bench.hub.setTranscript([page([item("a", 1, text: "one")])], threadId: "thread-1")
    try await bench.run(until: "the transcript") { try bench.texts == ["a": "one"] }
    #expect(bench.probed.pullWaits.first == 0)
  }

  private static let secondServed = WindowEntry(threadId: "thread-2", served: true, hasTranscript: true)

  private func addSecondThread(_ bench: Bench) async throws {
    var second = try #require(try fixtureAsStored()[1].value?.objectValue)
    second["id"] = "thread-2"
    second["nativeThreadId"] = "native-2"
    _ = try bench.store.apply([change("threads", "thread-2", "insert", value: .object(second))])
  }

  /// The feed does not wait for every owed transcript: each turn pulls, without waiting for news, and
  /// fetches one.
  @Test func eachTurnFetchesOneThread() async throws {
    let bench = try await Bench()
    try await addSecondThread(bench)
    await bench.hub.changeWindow([Self.served, Self.secondServed])
    let (hub, store, probed) = (bench.hub, bench.store, bench.probed)
    let pulls = Mutex<[Int]>([])
    let titleAtSecond = Mutex<String?>(nil)
    await hub.setOnTranscript { call in
      pulls.withLock { $0.append(probed.pullWaits.count) }
      if call == 1 {
        await hub.append([change("threads", "thread-1", "update", column: "title", value: "News", seq: 30)])
      } else {
        titleAtSecond.withLock { $0 = (try? store.thread(id: "thread-1"))??.title }
      }
    }
    try await bench.run(until: "both") {
      try await hub.transcriptCalls.count == 2 && store.owedTranscripts().isEmpty
    }
    #expect(await hub.transcriptCalls.map(\.threadId) == ["thread-1", "thread-2"])
    let counts = pulls.withLock { $0 }
    #expect(counts.count == 2 && counts[1] == counts[0] + 1)
    #expect(titleAtSecond.withLock { $0 } == "News")
    #expect(probed.pullWaits[counts[0]] == 0)
  }

  /// One failing thread does not hold up the others: the next turn goes on to another at once, and the
  /// failing one is tried again when all were.
  @Test func aFailedFetchDoesNotBlockTheOtherThreads() async throws {
    let bench = try await Bench()
    try await addSecondThread(bench)
    await bench.hub.setTranscript([page([item("a", 1, text: "one")])], threadId: "thread-1")
    await bench.hub.setTranscript(
      [page([change("displayItems", "z", "insert", value: itemJSON(id: "z", threadId: "thread-2"))])],
      threadId: "thread-2")
    await bench.hub.setFailNextTranscript(
      HubError(kind: "execution_error", code: "transport", message: "down", status: 0))
    await bench.hub.changeWindow([Self.served, Self.secondServed])
    let (store, probed) = (bench.store, bench.probed)
    let pulls = Mutex<[Int]>([])
    let owedAtRetry = Mutex<[String]>([])
    await bench.hub.setOnTranscript { call in
      pulls.withLock { $0.append(probed.pullWaits.count) }
      if call == 3 { owedAtRetry.withLock { $0 = (try? store.owedTranscripts()) ?? [] } }
    }
    try await bench.run(until: "the retry") { try bench.texts == ["a": "one"] }
    #expect(await bench.hub.transcriptCalls.map(\.threadId) == ["thread-1", "thread-2", "thread-1"])
    let counts = pulls.withLock { $0 }
    #expect(counts.count == 3 && counts[1] == counts[0] + 1 && counts[1] < counts[2])
    #expect(owedAtRetry.withLock { $0 } == ["thread-1"])
    #expect(try store.items(threadId: "thread-2").map(\.id) == ["z"])
    #expect(try store.owedTranscripts().isEmpty)
  }

  /// A withheld thread's history is on the Mac. One the hub does not have is nowhere, so it keeps no state.
  @Test(arguments: [
    ("transcript_withheld", 403, ThreadHistoryState.onMac), ("not_found", 404, .local),
  ])
  func aRefusedFetchClearsTheDebt(code: String, status: Int, state: ThreadHistoryState) async throws {
    let bench = try await Bench()
    await bench.hub.setFailNextTranscript(
      HubError(kind: "request_error", code: code, message: "no", status: status))
    await bench.hub.changeWindow([Self.served])
    try await bench.run(until: "the refusal") {
      try await !bench.hub.transcriptCalls.isEmpty
        && bench.store.historyState(threadId: "thread-1") == state
    }
    #expect(try bench.store.owedTranscripts().isEmpty && bench.store.items(threadId: "thread-1").isEmpty)
    #expect(await bench.hub.transcriptCalls.count == 1)
    #expect(await bench.sync.lastError == nil)
    #expect(await bench.batches.batches.last?.touchedThreadIds == ["thread-1"])
  }

  /// The hub changes the item while its page is on the way (or the page was already behind the last pull):
  /// the next pull brings the change, and it wins.
  @Test(arguments: [false, true])
  func aFetchRacingTheFeedEndsNewest(newestAlreadyPulled: Bool) async throws {
    let bench = try await Bench()
    let newest: JSONValue = ["text": "B"]
    if newestAlreadyPulled {
      await bench.hub.append([
        change("displayItems", "item-1", "update", column: "payload", value: newest, seq: 18)
      ])
    }
    await bench.hub.setTranscript([page([item("item-1", 1, text: "A")])], threadId: "thread-1")
    await bench.hub.changeWindow([Self.served])
    let (hub, store) = (bench.hub, bench.store)
    let before = Mutex<String?>(nil)
    await hub.setOnTranscript { _ in
      // The mirror's copy went when the fetch began.
      before.withLock { $0 = (try? store.items(threadId: "thread-1").first?.id) ?? nil }
      await hub.append([
        change("displayItems", "item-1", "update", column: "payload", value: newest, seq: 30)
      ])
    }
    try await bench.run(until: "the update") { bench.store.cursor == 30 }
    #expect(before.withLock { $0 } == nil)
    #expect(try bench.texts == ["item-1": "B"])
  }

  /// Deleted at the hub while its page is on the way, or while the thread was withheld: gone at the end.
  @Test func aDeletedItemIsNotBroughtBackByAFetch() async throws {
    let bench = try await Bench()
    await bench.hub.setTranscript(
      [page([item("a", 1, text: "kept"), item("b", 2, text: "deleted")])], threadId: "thread-1")
    await bench.hub.changeWindow([Self.served])
    let hub = bench.hub
    await hub.setOnTranscript { _ in
      await hub.append([change("displayItems", "b", "delete", seq: 30)])
    }
    try await bench.run(until: "the delete") { bench.store.cursor == 30 }
    #expect(try bench.texts == ["a": "kept"])
  }

  @Test func aWithdrawalDuringAFetchWins() async throws {
    let bench = try await Bench()
    await bench.hub.setTranscript(
      [
        page([item("a", 1, text: "one")], more: true), page([item("b", 2, text: "two")], more: true),
        page([item("c", 3, text: "three")]),
      ], threadId: "thread-1")
    await bench.hub.changeWindow([Self.served])
    let store = bench.store
    await bench.hub.setOnTranscript { call in
      if call == 2 { try? store.applyWindow([Self.withheld]) }
    }
    try await bench.run(until: "the second page") { await bench.hub.transcriptCalls.count >= 2 }
    #expect(try bench.store.items(threadId: "thread-1").isEmpty)
    #expect(try bench.store.owedTranscripts().isEmpty)
    #expect(try bench.store.historyState(threadId: "thread-1") == .onMac)
    #expect(await bench.hub.transcriptCalls.count == 2)
  }

  /// Suspending (the app is going to the background) cuts a fetch short; it starts again on resume.
  @Test func suspendingCutsAFetchShortAndItStaysOwed() async throws {
    let bench = try await Bench()
    await bench.hub.setTranscript([page([item("a", 1, text: "one")])], threadId: "thread-1")
    await bench.hub.changeWindow([Self.served])
    // Wake the observer after the fake records the call. The probe can fire before that.
    // The first page stays in flight until suspend cancels it.
    await bench.hub.setOnTranscript { [signal = bench.signal] call in
      guard call == 1 else { return }
      signal.fire()
      try? await Task.sleep(for: .seconds(60))  // Safety bound if cancellation breaks.
    }
    let running = Task { await bench.sync.run() }
    try await bench.signal.until("the fetch") { await bench.hub.transcriptCalls.count == 1 }
    await bench.sync.suspend()
    #expect(try bench.store.owedTranscripts() == ["thread-1"])
    await bench.sync.resume()
    try await bench.signal.until("the transcript") { try bench.texts == ["a": "one"] }
    await bench.sync.stop()
    await running.value
  }

  @Test func aSnapshotDropsAnOwedFetch() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(link)
    let fixture = try fixtureAsStored()
    _ = try store.apply(fixture)
    try store.applyWindow([Self.served])
    let hub = FakeHubAPI(stored: fixture)
    await hub.setSnapshot(SnapshotResponse(changes: fixture, clocks: [], next: 17))
    let signal = SyncSignal()
    let probed = ProbedHub(hub, signal)
    let sync = MirrorSync(store: store, api: probed, onBatch: { _ in signal.fire() }, startFromSnapshot: true)
    let running = Task { await sync.run() }
    try await signal.until("parked after the snapshot") { probed.longPollsInFlight > 0 }
    #expect(await hub.transcriptCalls.isEmpty)
    #expect(try store.items(threadId: "thread-1").count == 4)
    await sync.stop()
    await running.value
  }
}

/// Holds every non-empty push until `gate` opens, counting the ones waiting (and firing `signal`), so
/// a test can act while an upload is at the hub. Everything else is the fake's.
final class GatedPushHub: HubAPI {
  let base: FakeHubAPI
  let gate: Gate
  let signal: SyncSignal
  private let waiting = Mutex(0)
  var waitingPushes: Int { waiting.withLock { $0 } }

  init(base: FakeHubAPI, gate: Gate, signal: SyncSignal) {
    self.base = base
    self.gate = gate
    self.signal = signal
  }

  func enroll(_ request: EnrollRequest) async throws -> EnrollResponse { try await base.enroll(request) }
  func me() async throws -> MeResponse { try await base.me() }
  func push(_ changes: [SyncChange]) async throws -> PushResponse {
    if !changes.isEmpty {
      waiting.withLock { $0 += 1 }
      signal.fire()
      await gate.wait()
      waiting.withLock { $0 -= 1 }
    }
    return try await base.push(changes)
  }
  func pull(after: Int, limit: Int, wait: Int) async throws -> PullResponse {
    try await base.pull(after: after, limit: limit, wait: wait)
  }
  func snapshot() async throws -> SnapshotResponse { try await base.snapshot() }
  func devices() async throws -> [DeviceInfo] { try await base.devices() }
  func mintPairingCode() async throws -> PairingCodeResponse { try await base.mintPairingCode() }
  func revokeSelf() async throws { try await base.revokeSelf() }
}

/// A hub that has pruned its feed: it answers `resync_required` to a pull from past its `tip`, and
/// counts the snapshots asked for. Everything else is the fake's.
final class PrunedHub: HubAPI {
  let base: FakeHubAPI
  let tip: Int
  private let snapshots = Mutex(0)
  var snapshotCalls: Int { snapshots.withLock { $0 } }

  init(base: FakeHubAPI, tip: Int) {
    self.base = base
    self.tip = tip
  }

  func enroll(_ request: EnrollRequest) async throws -> EnrollResponse { try await base.enroll(request) }
  func me() async throws -> MeResponse { try await base.me() }
  func push(_ changes: [SyncChange]) async throws -> PushResponse { try await base.push(changes) }
  func pull(after: Int, limit: Int, wait: Int) async throws -> PullResponse {
    if after > tip {
      throw HubError(kind: "request_error", code: "resync_required", message: "Start over.", status: 410)
    }
    return try await base.pull(after: after, limit: limit, wait: wait)
  }
  func snapshot() async throws -> SnapshotResponse {
    snapshots.withLock { $0 += 1 }
    return try await base.snapshot()
  }
  func transcript(threadId: String, after: (sequence: Int, id: String)?) async throws -> TranscriptPage {
    try await base.transcript(threadId: threadId, after: after)
  }
  func devices() async throws -> [DeviceInfo] { try await base.devices() }
  func mintPairingCode() async throws -> PairingCodeResponse { try await base.mintPairingCode() }
  func revokeSelf() async throws { try await base.revokeSelf() }
}

extension MirrorStore {
  /// Puts an edit in the outbox as an older build or a hand-edited file might have left it.
  func queueRaw(deviceSeq: Int, table: String, rowId: String, column: String, value: String) throws {
    try locked {
      try run(
        #"INSERT INTO "outbox" ("deviceSeq", "hlc", "table", "rowId", "op", "column", "value") VALUES (?, ?, ?, ?, 'update', ?, ?)"#,
        [
          .integer(Int64(deviceSeq)), .text(clock.next().rawValue), .text(table), .text(rowId), .text(column),
          .text(value),
        ])
      try run(#"UPDATE "syncState" SET "lastDeviceSeq" = ? WHERE "id" = 1"#, [.integer(Int64(deviceSeq))])
    }
  }
}

/// The sequence handshake succeeds at floor 1. The next protected read observes a raised floor.
private final class MirrorFloorProtocol: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else { return }
    let status: Int
    let body: String
    switch (request.value(forHTTPHeaderField: "B4-Protocol"), request.httpMethod, url.path) {
    case ("1", "POST", "/v1/changes"), ("2", "POST", "/v1/changes"):
      status = 200
      body = #"{"acceptedThrough":0,"rejected":[]}"#
    case ("1", "GET", "/v1/devices"), ("2", "GET", "/v1/devices"):
      status = 200
      body = #"{"devices":[]}"#
    case ("1", "GET", "/v1/changes"), ("1", "GET", "/v1/snapshot"):
      status = 409
      let endpoint = url.lastPathComponent
      body = """
        {"error":{"kind":"request_error","message":"refused \(endpoint)",
        "details":{"code":"client_too_old","minClientProtocol":2}}}
        """
    case ("2", "GET", "/v1/changes"), ("2", "GET", "/v1/snapshot"):
      status = 200
      let changes = """
        [{"hubSeq":18,"deviceId":"mac","deviceSeq":7,"wall":0,"table":"connections",
          "rowId":"protocol-connection","op":"insert","hlc":"0000000000a1-0000-mac",
          "value":{"id":"protocol-connection","kind":"agentProtocol","label":"Protocol",
            "enabled":true,"profileRevision":1,"target":"","nativeScope":"opaque",
            "capabilities":{},"status":"ready","authStatus":"not_required",
            "createdAt":"2026-11-19T00:00:00Z","updatedAt":"2026-11-19T00:00:00Z",
            "peerProfile":"agentProtocol","agentId":"fixture-agent"}}]
        """
      let metadata = url.lastPathComponent == "snapshot" ? #""clocks":[]"# : #""more":false"#
      body = #"{\#(metadata),"next":18,"changes":\#(changes)}"#
    default:
      status = 400
      body = "{}"
    }
    let response = HTTPURLResponse(
      url: url, statusCode: status, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
