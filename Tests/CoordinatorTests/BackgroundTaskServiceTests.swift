import Foundation
import Testing
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// One Claude connection with two threads, a log, and a service. Its timers are long unless a test
/// asks for short ones: a test fires an expiry with `fireGrace` or `fireStopFallback`, and only one
/// test per timer waits for the real thing.
private struct Rig {
  let db: WorkspaceDatabase
  let log: EventLog
  let service: BackgroundTaskService
  let thread: ConversationThread
  let other: ConversationThread

  init(snapshotGrace: Duration = .seconds(3600), stopFallback: Duration = .seconds(3600)) throws {
    db = try WorkspaceDatabase.temporary()
    log = EventLog()
    _ = try db.insertConnection(
      Connection(id: "c1", kind: .claude, label: "Claude", target: "/usr/local/bin/claude"))
    thread = try db.insertThread(
      ConversationThread(
        id: "t1", connectionId: "c1", nativeThreadId: "n1", title: "First", context: "/tmp/p"))
    other = try db.insertThread(
      ConversationThread(
        id: "t2", connectionId: "c1", nativeThreadId: "n2", title: "Second", context: "/tmp/p"))
    var timing = BackgroundTaskService.Timing()
    timing.snapshotGrace = snapshotGrace
    timing.stopFallback = stopFallback
    timing.tailEvery = .milliseconds(30)
    service = BackgroundTaskService(database: db, eventLog: log, timing: timing)
  }

  func report(_ report: BackgroundTaskReport, on thread: ConversationThread? = nil) -> AdapterEvent {
    .backgroundTaskReported(
      connectionId: "c1", nativeThreadId: (thread ?? self.thread).nativeThreadId, adapterGeneration: 1,
      report)
  }

  @discardableResult
  func started(
    _ nativeId: String, title: String = "npm run dev", stopHandle: String? = nil,
    on thread: ConversationThread? = nil
  ) async -> BackgroundTask? {
    await service.handle(
      report(
        BackgroundTaskReport(
          nativeId: nativeId, phase: .started, title: title,
          details: .object(["v": .number(1), "command": .string(title)]), stopHandle: stopHandle),
        on: thread), thread: thread ?? self.thread, turnId: "turn-1", displayItemId: "item-1")
  }

  @discardableResult
  func ended(
    _ nativeId: String, outcome: String = "completed", reason: String? = nil
  ) async -> BackgroundTask? {
    await service.handle(
      report(
        BackgroundTaskReport(nativeId: nativeId, phase: .ended, outcome: outcome, endReason: reason)),
      thread: thread, turnId: nil, displayItemId: nil)
  }

  func snapshot(_ ids: [String], reported: Bool = true, on thread: ConversationThread? = nil) async {
    await service.handle(
      .backgroundTaskSnapshot(
        connectionId: "c1", nativeThreadId: (thread ?? self.thread).nativeThreadId, adapterGeneration: 1,
        nativeIds: ids, reported: reported), thread: thread ?? self.thread, turnId: nil,
      displayItemId: nil)
  }

  func events(_ kind: EventKind) async -> [AdapterEvent] {
    await (log.replay(epoch: log.epoch, afterSequence: 0) ?? []).map(\.event).filter { $0.kind == kind }
  }

  func changes() async -> [BackgroundTask] {
    await events(.backgroundTaskChanged).compactMap {
      try? $0.payload["backgroundTask"]?.decode(BackgroundTask.self)
    }
  }

  func row(_ nativeId: String, _ thread: ConversationThread? = nil) throws -> BackgroundTask? {
    try db.backgroundTask(threadId: (thread ?? self.thread).id, nativeId: nativeId)
  }
}

/// Poll until `condition` holds, for at most `seconds`. It returns as soon as the condition holds, so the
/// long budget costs nothing when the run is quiet; the real timers under test are 150 to 200 ms, but in
/// an uncapped run the other suites' synchronous database calls hold every cooperative thread, and a
/// timer's wake-up can wait well past 5 s for one.
private func eventually(_ seconds: Double = 30, _ condition: () throws -> Bool) async rethrows -> Bool {
  let deadline = Date().addingTimeInterval(seconds)
  while Date() < deadline {
    if try condition() { return true }
    try? await Task.sleep(for: .milliseconds(20))
  }
  return try condition()
}

@Suite struct BackgroundTaskServiceTests {
  // Rule 1
  @Test func aStartMakesARunningRow() async throws {
    let rig = try Rig()
    let task = try #require(await rig.started("b1"))
    #expect(task.runtime == "claude")
    #expect(task.kind == "terminal")
    #expect(task.status == "running")
    #expect(task.turnId == "turn-1")
    #expect(task.displayItemId == "item-1")
    #expect(!task.startedAt.isEmpty)
    #expect(task.id == task.id.lowercased())
    #expect(UUID(uuidString: task.id) != nil)
    #expect(task.command == "npm run dev")
    #expect(try rig.row("b1") == task)
    #expect(await rig.changes().count == 1)
  }

  @Test func aSecondStartChangesOnlyMissingFields() async throws {
    let rig = try Rig()
    let first = try #require(await rig.started("b1", title: "npm run dev"))
    let second = try #require(await rig.started("b1", title: "other", stopHandle: "p-1"))
    #expect(second.id == first.id)
    #expect(second.title == "npm run dev")
    #expect(second.stopHandle == "p-1")
    #expect(try rig.db.openBackgroundTasks().count == 1)
    #expect(await rig.changes().count == 2)
    await rig.started("b1", title: "other", stopHandle: "p-1")
    #expect(await rig.changes().count == 2)
  }

  @Test func anUpdateFillsTheOutputPathOnly() async throws {
    let rig = try Rig()
    let update = BackgroundTaskReport(nativeId: "ghost", phase: .updated, outputPath: "/tmp/out")
    let result = await rig.service.handle(
      rig.report(update), thread: rig.thread, turnId: nil, displayItemId: nil)
    #expect(result == nil)
    #expect(try rig.db.openBackgroundTasks().isEmpty)
    #expect(await rig.changes().isEmpty)
    let task = try #require(await rig.started("b1"))
    let known = await rig.service.handle(
      rig.report(BackgroundTaskReport(nativeId: "b1", phase: .updated, outputPath: "/tmp/out")),
      thread: rig.thread, turnId: nil, displayItemId: nil)
    #expect(known == task)
    #expect(try rig.row("b1") == task)
  }

  @Test func anUpdateFillsMissingDetailsAndKeepsStoredOnes() async throws {
    let rig = try Rig()
    let started = BackgroundTaskReport(
      nativeId: "b1", phase: .started, title: "sleep 400",
      details: ["v": 1, "command": "sleep 400", "backgroundedBy": .null, "url": "http://localhost:5173/"])
    let task = try #require(
      await rig.service.handle(rig.report(started), thread: rig.thread, turnId: nil, displayItemId: nil))
    #expect(task.details["backgroundedBy"] == .null)
    let update = BackgroundTaskReport(
      nativeId: "b1", phase: .updated,
      details: ["v": 1, "command": "other", "backgroundedBy": "timeout", "url": "http://localhost:3000/"])
    let updated = try #require(
      await rig.service.handle(rig.report(update), thread: rig.thread, turnId: nil, displayItemId: nil))
    #expect(updated.details["backgroundedBy"]?.stringValue == "timeout")
    #expect(updated.details["url"]?.stringValue == "http://localhost:5173/")
    #expect(updated.details["command"]?.stringValue == "sleep 400")
    #expect(try rig.row("b1") == updated)
    #expect(await rig.changes().count == 2)
    // The same update again fills nothing and writes nothing.
    await rig.service.handle(rig.report(update), thread: rig.thread, turnId: nil, displayItemId: nil)
    #expect(try rig.row("b1") == updated)
    #expect(await rig.changes().count == 2)
  }

  @Test func theFirstTerminalWriteWins() async throws {
    let rig = try Rig()
    await rig.started("b1")
    let first = try #require(await rig.ended("b1", outcome: "completed"))
    #expect(first.status == "completed")
    #expect(first.endReason == "exited")
    #expect(first.endedAt != nil)
    let second = try #require(await rig.ended("b1", outcome: "failed"))
    #expect(second.status == "completed")
    #expect(try rig.row("b1")?.status == "completed")
    #expect(await rig.changes().filter { !$0.isOpen }.count == 1)
  }

  @Test func anEndForAnUnknownTaskIsDropped() async throws {
    let rig = try Rig()
    #expect(await rig.ended("ghost") == nil)
    #expect(try rig.row("ghost") == nil)
    #expect(await rig.changes().isEmpty)
  }

  @Test func anEndCarriesItsExitCode() async throws {
    let rig = try Rig()
    await rig.started("b1")
    let ended = await rig.service.handle(
      rig.report(
        BackgroundTaskReport(
          nativeId: "b1", phase: .ended, details: .object(["exitCode": .number(2)]), outcome: "failed")),
      thread: rig.thread, turnId: nil, displayItemId: nil)
    #expect(ended?.status == "failed")
    #expect(ended?.exitCode == 2)
  }

  @Test func aStoppedEndIsTheModelsUnlessAStopWasPending() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.started("b2")
    let model = try #require(await rig.ended("b1", outcome: "stopped", reason: "modelStop"))
    #expect(model.status == "stopped")
    #expect(model.endReason == "modelStop")
    let id = try #require(try rig.row("b2")).id
    let stamp = Timestamp.now()
    _ = try rig.db.updateOpenBackgroundTask(id: id) {
      $0.status = "stopping"
      $0.stopRequestedAt = stamp
    }
    let user = try #require(await rig.ended("b2", outcome: "failed", reason: "exited"))
    #expect(user.status == "stopped")
    #expect(user.endReason == "userStop")
  }

  // Rule 2
  /// The one grace test on the real timer: the scheduling path itself.
  @Test func aRowAbsentFromAReportedSnapshotIsLostAfterTheGrace() async throws {
    let rig = try Rig(snapshotGrace: .milliseconds(150))
    await rig.started("b1")
    await rig.snapshot([])
    #expect(try rig.row("b1")?.status == "running")
    #expect(try await eventually { try rig.row("b1")?.status == "lost" })
    let row = try #require(try rig.row("b1"))
    #expect(row.endReason == "vanished")
    #expect(row.endedAt != nil)
    // The row is written before its change is published: wait for the event too.
    var last = await rig.changes().last
    for _ in 0..<1500 where last != row {
      try await Task.sleep(for: .milliseconds(20))
      last = await rig.changes().last
    }
    #expect(last == row)
  }

  @Test func anEndCancelsTheGrace() async throws {
    let rig = try Rig()
    let task = try #require(await rig.started("b1"))
    await rig.snapshot([])
    await rig.ended("b1", outcome: "completed")
    #expect(await !rig.service.fireGrace(id: task.id))
    let row = try #require(try rig.row("b1"))
    #expect(row.status == "completed")
    #expect(row.endReason == "exited")
  }

  @Test func aSnapshotThatListsItAgainCancelsTheGrace() async throws {
    let rig = try Rig()
    let task = try #require(await rig.started("b1"))
    await rig.snapshot([])
    await rig.snapshot(["b1"])
    #expect(await !rig.service.fireGrace(id: task.id))
    #expect(try rig.row("b1")?.status == "running")
  }

  @Test func anUnreportedSnapshotClosesNothing() async throws {
    let rig = try Rig()
    let task = try #require(await rig.started("b1"))
    await rig.snapshot([], reported: false)
    #expect(await !rig.service.fireGrace(id: task.id))
    #expect(try rig.row("b1")?.status == "running")
  }

  @Test func aSnapshotOfOneThreadLeavesAnothersRows() async throws {
    let rig = try Rig()
    let task = try #require(await rig.started("b1"))
    let others = try #require(await rig.started("b1", on: rig.other))
    await rig.snapshot([])
    #expect(await !rig.service.fireGrace(id: others.id))
    #expect(await rig.service.fireGrace(id: task.id))
    #expect(try rig.row("b1")?.status == "lost")
    #expect(try rig.row("b1", rig.other)?.status == "running")
  }

  @Test func aRowStoppingWhenItVanishesIsStopped() async throws {
    let rig = try Rig()
    await rig.started("b1")
    let id = try #require(try rig.row("b1")).id
    let stamp = Timestamp.now()
    _ = try rig.db.updateOpenBackgroundTask(id: id) {
      $0.status = "stopping"
      $0.stopRequestedAt = stamp
    }
    await rig.snapshot([])
    #expect(await rig.service.fireGrace(id: id))
    let row = try #require(try rig.row("b1"))
    #expect(row.status == "stopped")
    #expect(row.endReason == "userStop")
  }

  // Rule 3
  @Test func aDeliberateRuntimeEndStopsOpenRows() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.runtimeEnded(deliberate: true)
    let row = try #require(try rig.row("b1"))
    #expect(row.status == "stopped")
    #expect(row.endReason == "runtimeStopped")
  }

  @Test func aRuntimeDeathLosesOpenRows() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.started("b2")
    await rig.ended("b2", outcome: "completed")
    await rig.runtimeEnded(deliberate: false)
    let row = try #require(try rig.row("b1"))
    #expect(row.status == "lost")
    #expect(row.endReason == "runtimeExited")
    #expect(try rig.row("b2")?.status == "completed")
    #expect(try rig.row("b2")?.endReason == "exited")
  }

  @Test func coordinatorStartLosesEveryOpenRow() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.started("b2", on: rig.other)
    await rig.service.closeAllAtStart()
    for (native, thread) in [("b1", rig.thread), ("b2", rig.other)] {
      let row = try #require(try rig.row(native, thread))
      #expect(row.status == "lost")
      #expect(row.endReason == "coordinatorRestarted")
    }
  }

  // Rule 6
  @Test func pruneDeletesRowsEndedMoreThanADayAgo() async throws {
    let rig = try Rig()
    let now = Date()
    for (native, hours) in [("old", 25.0), ("recent", 23.0)] {
      try rig.db.upsertBackgroundTask(
        BackgroundTask(
          id: "id-\(native)", threadId: "t1", runtime: "claude", nativeId: native,
          status: "completed", endReason: "exited",
          endedAt: Timestamp.string(from: now.addingTimeInterval(-hours * 3600))))
    }
    await rig.started("open")
    await rig.service.prune(now: now)
    #expect(try rig.db.backgroundTask(id: "id-old") == nil)
    #expect(try rig.db.backgroundTask(id: "id-recent") != nil)
    #expect(try rig.row("open")?.status == "running")
    let removed = await rig.events(.backgroundTaskRemoved)
    #expect(removed.count == 1)
    #expect(removed.first?.payload["id"]?.stringValue == "id-old")
    #expect(removed.first?.payload["threadId"]?.stringValue == "t1")
  }

  @Test func aPrunedRowLeavesATombstone() async throws {
    let rig = try Rig()
    try rig.db.upsertBackgroundTask(
      BackgroundTask(
        id: "id-old", threadId: "t1", runtime: "claude", nativeId: "old", status: "completed",
        endReason: "exited",
        endedAt: Timestamp.string(from: Date().addingTimeInterval(-25 * 3600))))
    await rig.service.prune(now: Date())
    let changes = try rig.db.changes(after: 0).filter {
      $0.table == "backgroundTasks" && $0.rowId == "id-old"
    }
    #expect(changes.contains { $0.op == "delete" })
  }

  // Deleted threads
  @Test func aDeletedThreadsRowsStillEndButPublishNothing() async throws {
    let rig = try Rig()
    await rig.started("b1")
    let before = await rig.changes().count
    _ = try rig.db.markThreadDeleted(id: "t1", at: Timestamp.now())
    await rig.ended("b1", outcome: "completed")
    #expect(try rig.row("b1")?.status == "completed")
    #expect(await rig.changes().count == before)
  }

  @Test func shutdownDuringAMultiRowEndWritesNothingMore() async throws {
    let rig = try Rig()
    for i in 0..<40 { await rig.started("b\(i)") }
    let ending = Task { await rig.service.runtimeEnded(threadId: "t1", deliberate: true) }
    await Task.yield()
    await rig.service.shutdown()
    let openAfter = try rig.db.openBackgroundTasks().count
    let changesAfter = await rig.changes().count
    await ending.value
    try await Task.sleep(for: .milliseconds(100))
    #expect(try rig.db.openBackgroundTasks().count == openAfter)
    #expect(await rig.changes().count == changesAfter)
  }

  @Test func shutdownStopsWriting() async throws {
    let rig = try Rig()
    let task = try #require(await rig.started("b1"))
    await rig.snapshot([])
    await rig.service.shutdown()
    #expect(await !rig.service.fireGrace(id: task.id))
    #expect(try rig.row("b1")?.status == "running")
    #expect(await rig.ended("b1") == nil)
    #expect(try rig.row("b1")?.status == "running")
  }
}

/// The adapter's side of a stop: records the calls, and can fail the first or run a hook.
private actor StopProbe {
  private(set) var calls: [String] = []
  var failFirst = false
  var hook: (@Sendable () async -> Void)?

  func setFailFirst() { failFirst = true }
  func setHook(_ hook: @escaping @Sendable () async -> Void) { self.hook = hook }

  func stop(_ task: BackgroundTask) async throws {
    calls.append(task.nativeId)
    if let hook { await hook() }
    if failFirst, calls.count == 1 {
      throw WorkspaceError(.cancellationUnconfirmed, "Stop was not confirmed.")
    }
  }
}

/// A scratch file the tail reads.
private func outputFile(_ text: String = "") throws -> String {
  let path = NSTemporaryDirectory() + "bgtask-\(UUID().uuidString).log"
  try Data(text.utf8).write(to: URL(fileURLWithPath: path))
  return path
}

private func append(_ text: String, to path: String) throws {
  let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
  defer { try? handle.close() }
  try handle.seekToEnd()
  try handle.write(contentsOf: Data(text.utf8))
}

extension Rig {
  fileprivate func install(_ probe: StopProbe) async {
    await service.setStopper { task, _ in try await probe.stop(task) }
  }

  fileprivate func update(
    _ nativeId: String, outputPath: String? = nil, delta: String? = nil
  ) async {
    await service.handle(
      report(
        BackgroundTaskReport(
          nativeId: nativeId, phase: .updated, outputPath: outputPath, outputDelta: delta)),
      thread: thread, turnId: nil, displayItemId: nil)
  }

  fileprivate func adapterErrors() async -> [AdapterEvent] {
    await events(.adapterError).filter { $0.threadId == thread.id }
  }
}

@Suite struct BackgroundTaskStopTests {
  // Rule 4
  @Test func stopMarksTheRowStoppingAndCallsTheAdapter() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await rig.install(probe)
    let task = try #require(await rig.started("b1"))
    let rows = try await rig.service.stop(taskId: task.id)
    #expect(rows.count == 1)
    #expect(rows[0].status == "stopping")
    #expect(rows[0].stopRequestedAt != nil)
    #expect(await probe.calls == ["b1"])
    #expect(try rig.row("b1")?.status == "stopping")
    #expect(await rig.changes().last?.status == "stopping")
  }

  @Test func theRuntimesEndAfterAStopIsAUserStop() async throws {
    let rig = try Rig()
    await rig.install(StopProbe())
    let task = try #require(await rig.started("b1"))
    _ = try await rig.service.stop(taskId: task.id)
    await rig.service.handle(
      rig.report(
        BackgroundTaskReport(
          nativeId: "b1", phase: .ended, details: .object(["exitCode": .number(-1)]),
          outcome: "failed", endReason: "exited")),
      thread: rig.thread, turnId: nil, displayItemId: nil)
    let row = try #require(try rig.row("b1"))
    #expect(row.status == "stopped")
    #expect(row.endReason == "userStop")
  }

  /// A runtime that dies while a stop is pending took the task the owner asked to stop: stopped, with
  /// the stop's reason, never lost.
  @Test func aRuntimeDeathDuringAStopIsTheStop() async throws {
    let rig = try Rig()
    await rig.install(StopProbe())
    let task = try #require(await rig.started("b1"))
    _ = try await rig.service.stop(taskId: task.id)
    await rig.runtimeEnded(deliberate: false)
    let row = try #require(try rig.row("b1"))
    #expect(row.status == "stopped")
    #expect(row.endReason == "userStop")
  }

  @Test func stoppingATerminalRowChangesNothing() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await rig.install(probe)
    let task = try #require(await rig.started("b1"))
    let ended = try #require(await rig.ended("b1"))
    let before = await rig.changes().count
    let rows = try await rig.service.stop(taskId: task.id)
    #expect(rows == [ended])
    #expect(await probe.calls.isEmpty)
    #expect(await rig.changes().count == before)
  }

  @Test func stoppingAnUnknownTaskIsNotFound() async throws {
    let rig = try Rig()
    await rig.install(StopProbe())
    await #expect {
      try await rig.service.stop(taskId: "nope")
    } throws: { ($0 as? WorkspaceError)?.code == .notFound }
  }

  @Test func stoppingATaskOfADeletedThreadIsNotFound() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await rig.install(probe)
    let task = try #require(await rig.started("b1"))
    _ = try rig.db.markThreadDeleted(id: "t1", at: Timestamp.now())
    await #expect {
      try await rig.service.stop(taskId: task.id)
    } throws: { ($0 as? WorkspaceError)?.code == .notFound }
    #expect(await probe.calls.isEmpty)
  }

  @Test func aSecondStopWhileStoppingCallsNothing() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await rig.install(probe)
    let task = try #require(await rig.started("b1"))
    let service = rig.service
    let id = task.id
    let inner = Inner()
    await probe.setHook { await inner.set(try? await service.stop(taskId: id)) }
    let rows = try await rig.service.stop(taskId: id)
    #expect(await probe.calls == ["b1"])
    #expect(rows.first?.status == "stopping")
    #expect(await inner.rows?.first?.status == "stopping")
  }

  @Test func aStopTheAdapterRefusesGoesBackToRunningAtOnce() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await probe.setFailFirst()
    await rig.install(probe)
    let task = try #require(await rig.started("b1"))
    await #expect {
      try await rig.service.stop(taskId: task.id)
    } throws: { ($0 as? WorkspaceError)?.code == .cancellationUnconfirmed }
    let row = try #require(try rig.row("b1"))
    #expect(row.status == "running")
    #expect(row.stopRequestedAt == nil)
    #expect(await rig.changes().last?.status == "running")
  }

  /// The one stop fallback test on the real timer: the scheduling path itself.
  @Test func aStopStillListedAfterTheFallbackGoesBackToRunning() async throws {
    let rig = try Rig(stopFallback: .milliseconds(200))
    await rig.install(StopProbe())
    let task = try #require(await rig.started("b1"))
    _ = try await rig.service.stop(taskId: task.id)
    #expect(try await eventually { try rig.row("b1")?.status == "running" })
    #expect(try rig.row("b1")?.stopRequestedAt == nil)
    // The row is written before its error is published: wait for the event too.
    var errors = await rig.adapterErrors()
    for _ in 0..<1500 where errors.isEmpty {
      try await Task.sleep(for: .milliseconds(20))
      errors = await rig.adapterErrors()
    }
    #expect(errors.count == 1)
    #expect(errors.first?.payload["errorCode"]?.stringValue == "cancellation_unconfirmed")
    #expect(errors.first?.payload["backgroundTaskId"]?.stringValue == task.id)
    #expect(errors.first?.payload["message"]?.stringValue == "npm run dev did not stop.")
    #expect(errors.first?.payload["willRetry"]?.boolValue == false)
  }

  /// The fallback fires while the runtime is still being asked, then the runtime's answer comes: the
  /// caller hears the stop did not happen, and the fallback's own error is the only event.
  @Test func aStopWhoseFallbackFiredWhileAskedThrows() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await rig.install(probe)
    let task = try #require(await rig.started("b1"))
    let service = rig.service
    let id = task.id
    await probe.setHook { await service.fireStopFallback(id: id) }
    await #expect {
      try await rig.service.stop(taskId: id)
    } throws: {
      ($0 as? WorkspaceError)?.code == .cancellationUnconfirmed
        && ($0 as? WorkspaceError)?.message == "npm run dev did not stop."
    }
    #expect(try rig.row("b1")?.status == "running")
    #expect(await rig.adapterErrors().count == 1)
  }

  /// Stop all says what each row is and leaves the error to the fallback's event.
  @Test func stopAllWhoseFallbackFiredWhileAskedReturnsTheRunningRow() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await rig.install(probe)
    let task = try #require(await rig.started("b1"))
    let service = rig.service
    let id = task.id
    await probe.setHook { await service.fireStopFallback(id: id) }
    let rows = await rig.service.stopAll(threadId: "t1", reason: "userStop")
    #expect(rows.map(\.status) == ["running"])
    #expect(await rig.adapterErrors().count == 1)
  }

  @Test func theFallbackDoesNothingOnceTheRowEnded() async throws {
    let rig = try Rig()
    await rig.install(StopProbe())
    let task = try #require(await rig.started("b1"))
    _ = try await rig.service.stop(taskId: task.id)
    await rig.ended("b1", outcome: "failed")
    #expect(await !rig.service.fireStopFallback(id: task.id))
    #expect(try rig.row("b1")?.status == "stopped")
    #expect(await rig.adapterErrors().isEmpty)
  }

  @Test func stopAllStopsEachOpenRowWithItsReason() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await rig.install(probe)
    await rig.started("b1")
    await rig.started("b2")
    await rig.started("b3")
    await rig.ended("b3")
    let rows = await rig.service.stopAll(threadId: "t1", reason: "threadDeleted")
    #expect(Set(await probe.calls) == ["b1", "b2"])
    #expect(rows.filter { $0.status == "stopping" }.count == 2)
    for id in ["b1", "b2"] { await rig.ended(id, outcome: "failed") }
    for id in ["b1", "b2"] {
      #expect(try rig.row(id)?.status == "stopped")
      #expect(try rig.row(id)?.endReason == "threadDeleted")
    }
  }

  @Test func stopAllKeepsGoingWhenOneStopFails() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await probe.setFailFirst()
    await rig.install(probe)
    await rig.started("b1")
    await rig.started("b2")
    let rows = await rig.service.stopAll(threadId: "t1", reason: "userStop")
    #expect(await probe.calls.count == 2)
    #expect(rows.count == 2)
    #expect(Set(rows.map(\.status)) == ["running", "stopping"])
    #expect(await rig.adapterErrors().count == 1)
  }

  @Test func shutdownCancelsEveryTimer() async throws {
    let rig = try Rig()
    await rig.install(StopProbe())
    let task = try #require(await rig.started("b1"))
    let path = try outputFile()
    await rig.update("b1", outputPath: path)
    _ = try await rig.service.stop(taskId: task.id)
    await rig.snapshot([])
    let before = try #require(try rig.row("b1"))
    let changes = await rig.changes().count
    #expect(await !rig.service.tails.isEmpty)
    await rig.service.shutdown()
    #expect(await !rig.service.fireGrace(id: task.id))
    #expect(await !rig.service.fireStopFallback(id: task.id))
    #expect(await rig.service.tails.isEmpty)
    try append("Local: http://localhost:5173/\n", to: path)
    #expect(try rig.row("b1") == before)
    #expect(await rig.changes().count == changes)
    #expect(await rig.adapterErrors().isEmpty)
    await #expect {
      try await rig.service.stop(taskId: task.id)
    } throws: { ($0 as? WorkspaceError)?.code == .notFound }
  }

  /// The runtime ends the task while it is asked, then the adapter's call fails: that is the stop.
  @Test func aStopThatRacesTheTasksEndReturnsTheEndedRow() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await probe.setFailFirst()
    await probe.setHook { await rig.ended("b1", outcome: "failed") }
    await rig.install(probe)
    let task = try #require(await rig.started("b1"))
    let rows = try await rig.service.stop(taskId: task.id)
    #expect(rows.map(\.status) == ["stopped"])
    #expect(try rig.row("b1")?.status == "stopped")
    #expect(try rig.row("b1")?.endReason == "userStop")
    #expect(await rig.adapterErrors().isEmpty)
    #expect(await rig.changes().last?.status == "stopped")
  }

  @Test func stopAllSaysNothingForATaskThatEndedWhileAsked() async throws {
    let rig = try Rig()
    let probe = StopProbe()
    await probe.setFailFirst()
    await probe.setHook { await rig.ended("b1", outcome: "failed") }
    await rig.install(probe)
    await rig.started("b1")
    let rows = await rig.service.stopAll(threadId: "t1", reason: "userStop")
    #expect(rows.map(\.status) == ["stopped"])
    #expect(await rig.adapterErrors().isEmpty)
  }

  /// The row ended without the service hearing of it before the fallback fired: nothing is reverted,
  /// and nothing says it did not stop.
  @Test func theFallbackPublishesNothingForARowThatEnded() async throws {
    let rig = try Rig()
    await rig.install(StopProbe())
    let task = try #require(await rig.started("b1"))
    _ = try await rig.service.stop(taskId: task.id)
    _ = try rig.db.endBackgroundTask(
      id: task.id, status: "stopped", endReason: "userStop", endedAt: Timestamp.now(), exitCode: nil)
    #expect(await rig.service.fireStopFallback(id: task.id))
    #expect(try rig.row("b1")?.status == "stopped")
    #expect(await rig.adapterErrors().isEmpty)
    #expect(await rig.service.stopTimers[task.id] == nil)
  }

  /// The first stop's fallback reverts it, the owner stops again, and only then does the first call
  /// fail: the newer stop stands.
  @Test func aLateFailureOfAnEarlierStopLeavesTheNewerStop() async throws {
    let rig = try Rig()
    let probe = GateProbe()
    await rig.service.setStopper { _, _ in try await probe.stop() }
    let task = try #require(await rig.started("b1"))
    let service = rig.service
    let first = Task { try await service.stop(taskId: task.id) }
    var asked = await probe.calls
    for _ in 0..<1500 where asked == 0 {
      try await Task.sleep(for: .milliseconds(20))
      asked = await probe.calls
    }
    try #require(asked == 1)
    #expect(await rig.service.fireStopFallback(id: task.id))
    #expect(try rig.row("b1")?.status == "running")
    #expect(await rig.adapterErrors().count == 1)
    let second = try await rig.service.stop(taskId: task.id)
    #expect(second.map(\.status) == ["stopping"])
    #expect(await probe.calls == 2)
    await probe.release()
    let late = try await first.value
    #expect(late.map(\.status) == ["stopping"])
    #expect(try rig.row("b1")?.status == "stopping")
    #expect(try rig.row("b1")?.stopRequestedAt != nil)
    #expect(await rig.service.stopTimers[task.id] != nil)
    #expect(await rig.adapterErrors().count == 1)
  }

  @Test func theStopFailureMessageIsRedacted() async throws {
    let rig = try Rig()
    await rig.install(StopProbe())
    let task = try #require(await rig.started("b1", title: "API_KEY=hunter2secret npm run dev"))
    _ = try await rig.service.stop(taskId: task.id)
    #expect(await rig.service.fireStopFallback(id: task.id))
    let message = try #require(await rig.adapterErrors().first?.payload["message"]?.stringValue)
    #expect(!message.contains("hunter2secret"))
    #expect(message == "API_KEY=[redacted] npm run dev did not stop.")
  }

  // URL detection
  @Test func anOutputDeltaWithAnAddressSetsTheUrlOnce() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.update("b1", delta: "Local: http://0.0.0.0:5173/\n")
    #expect(try rig.row("b1")?.url == "http://localhost:5173/")
    let changes = await rig.changes().count
    await rig.update("b1", delta: "Other: http://localhost:3000/\n")
    #expect(try rig.row("b1")?.url == "http://localhost:5173/")
    #expect(await rig.changes().count == changes)
  }

  @Test func aTailStartsAtTheBeginningOfTheFile() async throws {
    let rig = try Rig()
    await rig.started("b1")
    let path = try outputFile("VITE ready\nLocal: http://localhost:5173/\n")
    await rig.update("b1", outputPath: path)
    #expect(try await eventually { try rig.row("b1")?.url == "http://localhost:5173/" })
  }

  @Test func aTailFollowsAFileThatGrows() async throws {
    let rig = try Rig()
    await rig.started("b1")
    let path = try outputFile("starting\n")
    await rig.update("b1", outputPath: path)
    try await Task.sleep(for: .milliseconds(200))
    #expect(try rig.row("b1")?.url == nil)
    try append("Local: http://localhost:4000/\n", to: path)
    #expect(try await eventually { try rig.row("b1")?.url == "http://localhost:4000/" })
  }

  @Test func aTailReadsAMultiByteCharacterCutAtAReadBoundary() async throws {
    let rig = try Rig()
    await rig.started("b1")
    let path = try outputFile()
    await rig.update("b1", outputPath: path)
    let bytes = Array("é".utf8)
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    defer { try? handle.close() }
    try handle.write(contentsOf: Data(bytes.prefix(1)))
    try await Task.sleep(for: .milliseconds(150))
    try handle.write(contentsOf: Data(bytes.dropFirst() + Array(" http://localhost:6000/\n".utf8)))
    #expect(try await eventually { try rig.row("b1")?.url == "http://localhost:6000/" })
  }

  @Test func aMissingOutputFileChangesNothing() async throws {
    let rig = try Rig()
    let task = try #require(await rig.started("b1"))
    await rig.update("b1", outputPath: NSTemporaryDirectory() + "nope-\(UUID().uuidString)")
    try await Task.sleep(for: .milliseconds(200))
    #expect(try rig.row("b1") == task)
    #expect(await rig.adapterErrors().isEmpty)
    await rig.ended("b1")
    #expect(try rig.row("b1")?.status == "completed")
  }

  @Test func aTailStopsAtTheCap() async throws {
    let rig = try Rig()
    await rig.started("b1")
    let path = try outputFile(String(repeating: "x", count: 70 * 1024) + "\n")
    await rig.update("b1", outputPath: path)
    try await Task.sleep(for: .milliseconds(200))
    try append("Local: http://localhost:5173/\n", to: path)
    try await Task.sleep(for: .milliseconds(250))
    #expect(try rig.row("b1")?.url == nil)
  }

  @Test func outputAfterTheEndIsIgnored() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.ended("b1")
    let ended = try #require(try rig.row("b1"))
    await rig.update("b1", delta: "Local: http://localhost:5173/\n")
    await rig.service.feedOutput(taskId: ended.id, text: "Local: http://localhost:5173/\n")
    #expect(try rig.row("b1") == ended)
  }

  @Test func feedOutputScansWhatTheTranscriptHolds() async throws {
    let rig = try Rig()
    let task = try #require(await rig.started("b1"))
    await rig.service.feedOutput(taskId: task.id, text: "ready on http://127.0.0.1:8080/app\n")
    #expect(try rig.row("b1")?.url == "http://127.0.0.1:8080/app")
  }
}

/// A stopper whose first call waits for `release()` and then fails; later calls succeed.
private actor GateProbe {
  private(set) var calls = 0
  private var gate: CheckedContinuation<Void, Never>?
  private var released = false

  func stop() async throws {
    calls += 1
    guard calls == 1 else { return }
    if !released { await withCheckedContinuation { gate = $0 } }
    throw WorkspaceError(.cancellationUnconfirmed, "Stop was not confirmed.")
  }

  func release() {
    released = true
    gate?.resume()
    gate = nil
  }
}

private actor Inner {
  var rows: [BackgroundTask]?
  func set(_ rows: [BackgroundTask]?) { self.rows = rows }
}

extension Rig {
  fileprivate func runtimeEnded(deliberate: Bool) async {
    await service.runtimeEnded(threadId: thread.id, deliberate: deliberate)
  }
}
