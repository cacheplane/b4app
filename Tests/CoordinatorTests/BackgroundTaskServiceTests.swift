import Foundation
import Testing
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// One Claude connection with two threads, a log, and a service with a short snapshot grace.
private struct Rig {
  let db: WorkspaceDatabase
  let log: EventLog
  let service: BackgroundTaskService
  let thread: ConversationThread
  let other: ConversationThread

  init() throws {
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
    timing.snapshotGrace = .milliseconds(150)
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

/// Poll until `condition` holds, for at most `seconds`.
private func eventually(_ seconds: Double = 5, _ condition: () throws -> Bool) async rethrows -> Bool {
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
  @Test func aRowAbsentFromAReportedSnapshotIsLostAfterTheGrace() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.snapshot([])
    #expect(try rig.row("b1")?.status == "running")
    #expect(try await eventually { try rig.row("b1")?.status == "lost" })
    let row = try #require(try rig.row("b1"))
    #expect(row.endReason == "vanished")
    #expect(row.endedAt != nil)
    #expect(await rig.changes().last == row)
  }

  @Test func anEndCancelsTheGrace() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.snapshot([])
    await rig.ended("b1", outcome: "completed")
    try await Task.sleep(for: .milliseconds(450))
    let row = try #require(try rig.row("b1"))
    #expect(row.status == "completed")
    #expect(row.endReason == "exited")
  }

  @Test func aSnapshotThatListsItAgainCancelsTheGrace() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.snapshot([])
    await rig.snapshot(["b1"])
    try await Task.sleep(for: .milliseconds(450))
    #expect(try rig.row("b1")?.status == "running")
  }

  @Test func anUnreportedSnapshotClosesNothing() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.snapshot([], reported: false)
    try await Task.sleep(for: .milliseconds(450))
    #expect(try rig.row("b1")?.status == "running")
  }

  @Test func aSnapshotOfOneThreadLeavesAnothersRows() async throws {
    let rig = try Rig()
    await rig.started("b1")
    await rig.started("b1", on: rig.other)
    await rig.snapshot([])
    #expect(try await eventually { try rig.row("b1")?.status == "lost" })
    try await Task.sleep(for: .milliseconds(300))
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
    #expect(try await eventually { try rig.row("b1")?.isOpen == false })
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
    await rig.started("b1")
    await rig.snapshot([])
    await rig.service.shutdown()
    try await Task.sleep(for: .milliseconds(450))
    #expect(try rig.row("b1")?.status == "running")
    #expect(await rig.ended("b1") == nil)
    #expect(try rig.row("b1")?.status == "running")
  }
}

extension Rig {
  fileprivate func runtimeEnded(deliberate: Bool) async {
    await service.runtimeEnded(threadId: thread.id, deliberate: deliberate)
  }
}
