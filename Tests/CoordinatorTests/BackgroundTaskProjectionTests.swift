import Foundation
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// Short enough that a test never waits on a real-world period; the stop fallback is long, so a stop
/// is never undone while a test is still delivering its end.
private let taskTiming: BackgroundTaskService.Timing = {
  var timing = BackgroundTaskService.Timing()
  timing.snapshotGrace = .milliseconds(200)
  timing.stopFallback = .milliseconds(30_000)
  timing.tailEvery = .milliseconds(20)
  return timing
}()

/// The fake Codex runtime behind an injecting adapter, with one finished turn, then a runtime turn
/// "rt-1" (T) running a tool step "call-1" that leaves a task behind.
private struct TaskRig {
  let h: Harness
  let deliver: AsyncStream<AdapterEvent>.Continuation
  let connection: Connection
  let thread: ConversationThread
  let stops: RuntimeCalls

  static func make(paths: PlatformPaths? = nil) async throws -> TaskRig {
    let (injected, deliver) = AsyncStream<AdapterEvent>.makeStream()
    let stops = RuntimeCalls()
    let h = try await Harness.start(
      paths: paths,
      adapterFactory: { connection, environment, version, secrets in
        InjectingAdapter(
          inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets),
          injected: injected, stops: stops)
      }, backgroundTaskTiming: taskTiming)
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "hello there")
    _ = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    _ = try await h.events.waitFor {
      $0.kind == .turnStateChanged && $0.payload["nativeStatus"]?.stringValue == "idle"
    }
    return TaskRig(h: h, deliver: deliver, connection: connection, thread: thread, stops: stops)
  }

  var db: WorkspaceDatabase { h.coordinator.database }

  /// Delivers `events`, then a marker, and waits until the marker is published: every event before it
  /// has been handled by then (one adapter's events are handled in order).
  func deliverAll(_ events: [AdapterEvent], to thread: ConversationThread? = nil) async throws {
    let target = thread ?? self.thread
    for event in events { deliver.yield(event) }
    let marker = UUID().uuidString
    deliver.yield(
      AdapterEvent(
        kind: .messageDelta, connectionId: connection.id,
        nativeIds: ["threadId": target.nativeThreadId, "itemId": "marker"],
        payload: ["delta": .string(marker)]))
    try await h.events.waitFor { $0.kind == .messageDelta && $0.payload["delta"]?.stringValue == marker }
  }

  func event(
    _ kind: EventKind, turn: String?, item: String? = nil, payload: JSONValue = [:],
    thread: ConversationThread? = nil
  ) -> AdapterEvent {
    var ids = ["threadId": (thread ?? self.thread).nativeThreadId]
    if let turn { ids["turnId"] = turn }
    if let item { ids["itemId"] = item }
    return AdapterEvent(kind: kind, connectionId: connection.id, nativeIds: ids, payload: payload)
  }

  func toolStarted(_ item: String, turn: String?, thread: ConversationThread? = nil) -> AdapterEvent {
    event(
      .toolStarted, turn: turn, item: item,
      payload: [
        "role": "tool", "type": "commandExecution",
        "item": ["command": "npm run dev", "status": "inProgress", "background": true],
      ], thread: thread)
  }

  func report(
    _ nativeId: String, _ phase: BackgroundTaskReport.Phase, item: String? = nil, turn: String? = nil,
    outcome: String? = nil, thread: ConversationThread? = nil
  ) -> AdapterEvent {
    .backgroundTaskReported(
      connectionId: connection.id, nativeThreadId: (thread ?? self.thread).nativeThreadId,
      adapterGeneration: 1,
      BackgroundTaskReport(
        nativeId: nativeId, phase: phase, nativeItemId: item, nativeTurnId: turn, title: "npm run dev",
        outcome: outcome))
  }

  /// T ("rt-1") acknowledged, its step "call-1" started and the task "b1" reported. T and the row.
  func launch() async throws -> (Turn, BackgroundTask) {
    try await deliverAll([
      runtimeAck(connection, thread, turn: "rt-1"), toolStarted("call-1", turn: "rt-1"),
      report("b1", .started, item: "call-1", turn: "rt-1"),
    ])
    let turn = try #require(try db.turn(threadId: thread.id, nativeTurnId: "rt-1"))
    let row = try #require(try db.backgroundTask(threadId: thread.id, nativeId: "b1"))
    return (turn, row)
  }

  func item(_ native: String) throws -> DisplayItem {
    try #require(try db.displayItem(threadId: thread.id, nativeItemId: native))
  }

  func row(_ nativeId: String, of thread: ConversationThread? = nil) throws -> BackgroundTask? {
    try db.backgroundTask(threadId: (thread ?? self.thread).id, nativeId: nativeId)
  }

  func published() async -> [AdapterEvent] { await h.events.events.map(\.event) }

  func update(_ params: ThreadUpdate.Params) async throws -> ConversationThread {
    try await h.client.request(
      ThreadUpdate.self, params,
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
    ).thread
  }
}

/// Waits until `condition` holds; the timeout is only a guard so a failing test ends.
private func eventually(
  _ what: String, timeout: Duration = .seconds(30), _ condition: () async throws -> Bool
) async throws {
  let deadline = ContinuousClock.now + timeout
  while try await !condition() {
    guard ContinuousClock.now < deadline else { throw WorkspaceError(.internalError, "never: \(what)") }
    try await Task.sleep(for: .milliseconds(20))
  }
}

/// A row written straight through the store: `ended` hours ago, or open.
private func storedRow(
  _ db: WorkspaceDatabase, thread: ConversationThread, nativeId: String, status: String = "completed",
  reason: String = "exited", endedHoursAgo: Double?
) throws -> BackgroundTask {
  let row = try db.upsertBackgroundTask(
    BackgroundTask(
      id: UUID().uuidString.lowercased(), threadId: thread.id, runtime: "codex", nativeId: nativeId,
      title: nativeId, details: ["v": 1]))
  guard let endedHoursAgo else { return row }
  let endedAt = Timestamp.string(from: Date().addingTimeInterval(-endedHoursAgo * 3600))
  return try #require(
    try db.endBackgroundTask(id: row.id, status: status, endReason: reason, endedAt: endedAt, exitCode: nil))
}

@Suite(.serialized) struct BackgroundTaskProjectionTests {
  @Test func aReportedTaskMakesARowOfItsThreadTurnAndStep() async throws {
    let r = try await TaskRig.make()
    let (turn, row) = try await r.launch()
    let read = try await r.h.read(r.thread)
    #expect(read.backgroundTasks == [row])
    #expect(row.turnId == turn.id)
    #expect(row.displayItemId == (try r.item("call-1")).id)
    #expect(row.threadId == r.thread.id)
    #expect(row.runtime == "codex")
    #expect(row.state == .running)
    await r.h.stop()
  }

  @Test func theLaunchingStepClosesWithTheTasksId() async throws {
    let r = try await TaskRig.make()
    let (_, row) = try await r.launch()
    let item = try r.item("call-1")
    #expect(item.payload["status"]?.stringValue == "completed")
    #expect(item.payload["endedAt"]?.stringValue != nil)
    #expect(item.payload["backgroundTaskId"]?.stringValue == row.id)
    let completions = await r.published().filter {
      $0.kind == .toolCompleted && $0.payload["displayItem"]?["id"]?.stringValue == item.id
    }
    #expect(completions.count == 1)
    #expect(completions.first?.payload["displayItem"]?["payload"]?["backgroundTaskId"]?.stringValue == row.id)
    await r.h.stop()
  }

  @Test func aLaterWriteOfTheStepKeepsTheTasksId() async throws {
    let r = try await TaskRig.make()
    let (_, row) = try await r.launch()
    try await r.deliverAll([
      r.event(
        .toolCompleted, turn: "rt-1", item: "call-1",
        payload: [
          "role": "tool", "type": "commandExecution",
          "item": ["command": "npm run dev", "status": "completed", "aggregatedOutput": "ready"],
        ])
    ])
    let item = try r.item("call-1")
    #expect(item.payload["backgroundTaskId"]?.stringValue == row.id)
    #expect(item.payload["aggregatedOutput"]?.stringValue == "ready")
    await r.h.stop()
  }

  @Test func aReconcileKeepsTheTasksId() async throws {
    let r = try await TaskRig.make()
    let (_, row) = try await r.launch()
    let result = try await r.h.client.request(
      ThreadReconcile.self, .init(threadId: r.thread.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    let item = try #require(result.items.first { $0.nativeItemId == "call-1" })
    #expect(item.payload["backgroundTaskId"]?.stringValue == row.id)
    #expect(try r.item("call-1").payload["backgroundTaskId"]?.stringValue == row.id)
    await r.h.stop()
  }

  @Test func theTurnIsNeverTheOneActiveLater() async throws {
    let r = try await TaskRig.make()
    let (turn, _) = try await r.launch()
    try await r.deliverAll([
      r.event(.turnFinished, turn: "rt-1", payload: ["outcome": "completed"]),
      runtimeAck(r.connection, r.thread, turn: "rt-2"),
      // A task of T reported only now, while T2 runs: its turn comes from its own ids.
      r.report("b2", .started, turn: "rt-1"),
      r.report("b1", .ended, outcome: "completed"),
    ])
    let later = try #require(try r.db.turn(threadId: r.thread.id, nativeTurnId: "rt-2"))
    #expect(try r.db.activeTurn(threadId: r.thread.id)?.id == later.id)
    let ended = try #require(try r.row("b1"))
    #expect(ended.state == .completed)
    #expect(ended.turnId == turn.id)
    #expect(try r.row("b2")?.turnId == turn.id)
    await r.h.stop()
  }

  @Test func neitherAdapterKindReachesAClient() async throws {
    let r = try await TaskRig.make()
    _ = try await r.launch()
    try await r.deliverAll([
      .backgroundTaskSnapshot(
        connectionId: r.connection.id, nativeThreadId: r.thread.nativeThreadId, adapterGeneration: 1,
        nativeIds: ["b1"], reported: true)
    ])
    let kinds = await r.published().map(\.kind)
    #expect(!kinds.contains(.backgroundTaskReported))
    #expect(!kinds.contains(.backgroundTaskSnapshot))
    #expect(kinds.contains(.backgroundTaskChanged))
    await r.h.stop()
  }

  @Test func aRunningTaskIsNotOpenWork() async throws {
    let r = try await TaskRig.make()
    let (turn, _) = try await r.launch()
    try await r.deliverAll([r.event(.turnFinished, turn: "rt-1", payload: ["outcome": "completed"])])
    #expect(try r.db.turn(id: turn.id)?.openWork == 0)
    let thread = try #require(try await r.h.read(r.thread).thread)
    #expect(thread.activity?.openWork == 0)
    #expect(thread.activity?.runningTasks == 1)
    #expect(Attention.state(of: thread) == .finished)
    await r.h.stop()
  }

  @Test func outputPrintedBeforeDiscoveryIsScanned() async throws {
    let r = try await TaskRig.make()
    try await r.deliverAll([
      runtimeAck(r.connection, r.thread, turn: "rt-1"), r.toolStarted("call-1", turn: "rt-1"),
      r.event(.toolOutputDelta, turn: "rt-1", item: "call-1", payload: ["delta": "http://localhost:5173/\n"]),
      r.report("b1", .started, item: "call-1", turn: "rt-1"),
    ])
    try await eventually("the URL") { try r.row("b1")?.url == "http://localhost:5173/" }
    #expect(try r.item("call-1").payload["aggregatedOutput"]?.stringValue == "http://localhost:5173/\n")
    await r.h.stop()
  }

  @Test func aThreadsRuntimeExitLosesItsTasks() async throws {
    let r = try await TaskRig.make()
    _ = try await r.launch()
    try await r.deliverAll([
      r.event(.connectionChanged, turn: nil, payload: ["transport": "disconnected"])
    ])
    let row = try #require(try r.row("b1"))
    #expect(row.state == .lost)
    #expect(row.endReason == "runtimeExited")
    await r.h.stop()
  }

  @Test func aConnectionThatDropsLosesEveryThreadsTasks() async throws {
    let r = try await TaskRig.make()
    _ = try await r.launch()
    let other = try await r.h.newThread(r.connection)
    try await r.deliverAll([r.report("b9", .started, thread: other)], to: other)
    #expect(try r.row("b9", of: other)?.state == .running)
    try await r.deliverAll([
      AdapterEvent(
        kind: .connectionChanged, connectionId: r.connection.id, payload: ["transport": "disconnected"])
    ])
    for row in [try r.row("b1"), try r.row("b9", of: other)] {
      #expect(row?.state == .lost)
      #expect(row?.endReason == "runtimeExited")
    }
    await r.h.stop()
  }

  @Test func startUpLosesTasksLeftRunning() async throws {
    let r = try await TaskRig.make()
    _ = try await r.launch()
    let paths = r.h.coordinator.paths
    await r.h.stop()
    // A coordinator that died leaves its rows open: one is written as such while none runs.
    let database = try WorkspaceDatabase(endpoint: paths.postgres, binDir: paths.postgres.binDir!)
    let left = try storedRow(database, thread: r.thread, nativeId: "b2", endedHoursAgo: nil)
    try database.close()
    #expect(left.isOpen)
    let back = try await Harness.start(paths: paths, backgroundTaskTiming: taskTiming)
    let row = try #require(try back.coordinator.database.backgroundTask(id: left.id))
    #expect(row.state == .lost)
    #expect(row.endReason == "coordinatorRestarted")
    await back.stop()
  }

  @Test func aCleanShutdownStopsTasks() async throws {
    let r = try await TaskRig.make()
    let (_, launched) = try await r.launch()
    let paths = r.h.coordinator.paths
    await r.h.stop()
    let database = try WorkspaceDatabase(endpoint: paths.postgres, binDir: paths.postgres.binDir!)
    defer { try? database.close() }
    let row = try #require(try database.backgroundTask(id: launched.id))
    #expect(row.state == .stopped)
    #expect(row.endReason == "runtimeStopped")
  }

  /// An in-flight next() can return a disconnect after the coordinator cancels its pump.
  /// Hold disposal until the pump exits so the disconnect would win the first terminal write.
  @Test(arguments: [false, true])
  func shutdownOwnsDisconnectReturnedAfterCancellation(perThread: Bool) async throws {
    let reading = Gate()
    let disposing = Gate()
    let finish = Gate()
    let h = try await Harness.start(adapterFactory: { connection, _, _, _ in
      let events = AsyncStream<AdapterEvent>(unfolding: {
        guard !Task.isCancelled else { return nil }
        reading.open()
        await disposing.wait()
        guard Task.isCancelled else {
          Issue.record("Adapter disposed before its pump was cancelled")
          return nil
        }
        return AdapterEvent(
          kind: .connectionChanged, connectionId: connection.id,
          nativeIds: perThread ? ["threadId": "native"] : [:],
          payload: ["transport": "disconnected", "status": "offline"])
      })
      return CurrentCoordinatorFixtureAdapter(
        state: CurrentCoordinatorFixtureState(), stream: events,
        onDispose: {
          disposing.open()
          await finish.wait()
        })
    })
    let scope = h.coordinator.scope
    let db = scope.database
    let connection = try db.insertConnection(
      Connection(id: "c1", kind: .codex, label: "Fixture", target: "/fixture", status: .ready))
    let thread = try db.insertThread(
      ConversationThread(
        id: "t1", connectionId: connection.id, nativeThreadId: "native", title: "Test", context: "/tmp"))
    let row = try storedRow(db, thread: thread, nativeId: "b1", endedHoursAgo: nil)
    _ = try await scope.sessions.adapter(for: connection)
    let pump = try #require(await scope.sessions.pumps[connection.id])

    // Release every wait on failure, including if shutdown starts joining the pump before disposal.
    let watchdog = Task {
      do { try await Task.sleep(for: .seconds(60)) } catch { return }
      Issue.record("Shutdown did not complete the pending read")
      reading.open()
      disposing.open()
      finish.open()
    }
    defer { watchdog.cancel() }

    await reading.wait()
    let shutdown = Task { await scope.sessions.shutdown() }
    await pump.value
    finish.open()
    await shutdown.value

    let ended = try #require(try db.backgroundTask(id: row.id))
    #expect(ended.state == .stopped)
    #expect(ended.endReason == "runtimeStopped")
    #expect(try db.connection(id: connection.id)?.status == .ready)
    await h.stop()
  }

  @Test func deletingAThreadStopsItsTasks() async throws {
    let r = try await TaskRig.make()
    let (_, launched) = try await r.launch()
    _ = try await r.h.delete(r.thread)
    try await eventually("the stop") { await !r.stops.calls.isEmpty }
    #expect(await r.stops.calls == ["stopBackgroundTask:\(r.thread.nativeThreadId):b1"])
    #expect(try r.row("b1")?.state == .stopping)
    // The runtime's end of it, as the adapter reports it.
    r.deliver.yield(r.report("b1", .ended, outcome: "failed"))
    try await eventually("the end") { try r.row("b1")?.isOpen == false }
    let row = try #require(try r.db.backgroundTask(id: launched.id))
    #expect(row.state == .stopped)
    #expect(row.endReason == "threadDeleted")
    #expect(await r.stops.calls.count == 1)
    let errors = await r.published().filter { $0.kind == .adapterError }
    #expect(errors.isEmpty)
    let recorded = try await r.h.coordinator.diagnostics.read().recentErrors
    #expect(!recorded.contains { $0.message.contains("did not stop") })
    await r.h.stop()
  }

  /// Deleting the thread closes its runtime (Claude: one process per session), whose exit arrives as the
  /// thread's disconnect while the stop is pending: the task was stopped, not lost.
  @Test func aDeletedThreadsRuntimeExitIsTheStop() async throws {
    let r = try await TaskRig.make()
    let (_, launched) = try await r.launch()
    _ = try await r.h.delete(r.thread)
    try await eventually("the stop") { try r.row("b1")?.state == .stopping }
    r.deliver.yield(r.event(.connectionChanged, turn: nil, payload: ["transport": "disconnected"]))
    try await eventually("the end") { try r.row("b1")?.isOpen == false }
    let row = try #require(try r.db.backgroundTask(id: launched.id))
    #expect(row.state == .stopped)
    #expect(row.endReason == "threadDeleted")
    await r.h.stop()
  }

  @Test func stopOverTheSocketReturnsTheStoppingRow() async throws {
    let r = try await TaskRig.make()
    let (_, launched) = try await r.launch()
    let result = try await r.h.client.request(
      BackgroundTaskStop.self, BackgroundTaskStop.Params(taskId: launched.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    #expect(result.tasks.map(\.id) == [launched.id])
    #expect(result.tasks.first?.state == .stopping)
    #expect(await r.stops.calls == ["stopBackgroundTask:\(r.thread.nativeThreadId):b1"])
    await r.h.stop()
  }

  @Test func stopAllOverTheSocketReturnsTheThreadsRows() async throws {
    let r = try await TaskRig.make()
    let (_, first) = try await r.launch()
    let second = try storedRow(r.db, thread: r.thread, nativeId: "b2", endedHoursAgo: nil)
    let result = try await r.h.client.request(
      BackgroundTaskStop.self, BackgroundTaskStop.Params(threadId: r.thread.id, all: true),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    #expect(Set(result.tasks.map(\.id)) == [first.id, second.id])
    #expect(result.tasks.allSatisfy { $0.state == .stopping })
    #expect(try r.row("b1")?.state == .stopping)
    await r.h.stop()
  }

  @Test func stopWithNeitherFormIsRefused() async throws {
    let r = try await TaskRig.make()
    for params in [BackgroundTaskStop.Params(), BackgroundTaskStop.Params(threadId: r.thread.id)] {
      let error = await #expect(throws: WorkspaceError.self) {
        _ = try await r.h.client.request(
          BackgroundTaskStop.self, params,
          options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
      }
      #expect(error?.code == .protocolInvalid)
    }
    await r.h.stop()
  }

  @Test func archivingAThreadLeavesItsTasks() async throws {
    let r = try await TaskRig.make()
    _ = try await r.launch()
    let archived = try await r.update(.init(threadId: r.thread.id, archived: true))
    #expect(archived.archived)
    #expect(try r.row("b1")?.state == .running)
    #expect(await r.stops.calls.isEmpty)
    await r.h.stop()
  }

  @Test func threadReadGivesOpenRowsAndThoseEndedInADay() async throws {
    let r = try await TaskRig.make()
    let (_, open) = try await r.launch()
    let old = try storedRow(r.db, thread: r.thread, nativeId: "old", endedHoursAgo: 25)
    let recent = try storedRow(r.db, thread: r.thread, nativeId: "recent", endedHoursAgo: 1)
    let ids = Set(try await r.h.read(r.thread).backgroundTasks.map(\.id))
    #expect(ids == [open.id, recent.id])
    #expect(!ids.contains(old.id))
    await r.h.stop()
  }

  @Test func tasksSeenAtIsSetAndNeverMovesBack() async throws {
    let r = try await TaskRig.make()
    _ = try storedRow(r.db, thread: r.thread, nativeId: "f1", status: "failed", endedHoursAgo: 2)
    #expect(try await r.h.read(r.thread).thread.activity?.failedTasks == 1)
    let eleven = Timestamp.string(from: Date().addingTimeInterval(-3600))
    let ten = Timestamp.string(from: Date().addingTimeInterval(-3 * 3600))
    let seen = try await r.update(.init(threadId: r.thread.id, tasksSeenAt: eleven))
    #expect(seen.tasksSeenAt == eleven)
    #expect(try await r.h.read(r.thread).thread.activity?.failedTasks == 0)
    let back = try await r.update(.init(threadId: r.thread.id, tasksSeenAt: ten))
    #expect(back.tasksSeenAt == eleven)
    #expect(try r.db.thread(id: r.thread.id)?.tasksSeenAt == eleven)
    #expect(try await r.h.read(r.thread).thread.activity?.failedTasks == 0)
    await r.h.stop()
  }

  /// Timestamps compare bytewise, so a seen time is stored as `Timestamp.now()` writes one.
  @Test func tasksSeenAtIsStoredNormalisedAndComparedAsATime() async throws {
    let r = try await TaskRig.make()
    let bare = try await r.update(.init(threadId: r.thread.id, tasksSeenAt: "2026-12-15T10:00:00Z"))
    #expect(bare.tasksSeenAt == "2026-12-15T10:00:00.000Z")
    #expect(try r.db.thread(id: r.thread.id)?.tasksSeenAt == "2026-12-15T10:00:00.000Z")
    // Bytewise, "10:00:00.500Z" sorts before "10:00:00Z"; as a time it is later.
    let later = try await r.update(.init(threadId: r.thread.id, tasksSeenAt: "2026-12-15T10:00:00.500Z"))
    #expect(later.tasksSeenAt == "2026-12-15T10:00:00.500Z")
    let offset = try await r.update(.init(threadId: r.thread.id, tasksSeenAt: "2026-12-15T12:00:00+02:00"))
    #expect(offset.tasksSeenAt == "2026-12-15T10:00:00.500Z")
    let forward = try await r.update(.init(threadId: r.thread.id, tasksSeenAt: "2026-12-15T12:00:01+02:00"))
    #expect(forward.tasksSeenAt == "2026-12-15T10:00:01.000Z")
    await r.h.stop()
  }

  @Test func anUnparseableTasksSeenAtIsRefused() async throws {
    let r = try await TaskRig.make()
    for bad in ["yesterday", "", "2026-12-15"] {
      await #expect {
        try await r.update(.init(threadId: r.thread.id, tasksSeenAt: bad))
      } throws: { ($0 as? WorkspaceError)?.code == .protocolInvalid }
    }
    #expect(try r.db.thread(id: r.thread.id)?.tasksSeenAt == nil)
    await r.h.stop()
  }
}
