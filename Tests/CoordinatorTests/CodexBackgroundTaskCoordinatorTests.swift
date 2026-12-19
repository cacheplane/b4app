import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// A Codex background terminal through the coordinator, from the fake Codex's "leave" turns: a command
/// still running at its turn's end is a task row, its late output finds the URL, and its late completion
/// ends the row (the background tasks design, "Codex").
@Suite(.serialized) struct CodexBackgroundTaskCoordinatorTests {
  typealias Run = CodexRuntimeTurnTests.Run

  private func tasks(_ run: Run) async throws -> [BackgroundTask] {
    try await run.h.read(run.thread).backgroundTasks
  }

  private func eventually(_ what: String, _ condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(60))
    while try await !condition() {
      guard ContinuousClock.now < deadline else { throw WorkspaceError(.internalError, "never: \(what)") }
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  @Test func aCodexTerminalIsARowWithItsUrl() async throws {
    let run = try await Run.start("leave quick")
    try await eventually("the task ends") { try await tasks(run).first.map { !$0.isOpen } ?? false }
    let rows = try await tasks(run)
    #expect(rows.count == 1)
    let row = try #require(rows.first)
    let nativeTurnId = try #require(try await run.h.read(run.thread).turns.first?.nativeTurnId)
    #expect(row.runtime == "codex")
    #expect(row.stopHandle == "p-\(nativeTurnId)")
    #expect(row.url == "http://localhost:5173/")
    #expect(row.status == "completed")
    #expect(row.endReason == "exited")
    #expect(row.exitCode == 0)
    #expect(row.turnId == run.turn.id)

    let read = try await run.h.read(run.thread)
    let step = try #require(read.items.first { $0.id == row.displayItemId })
    #expect(step.payload["backgroundTaskId"]?.stringValue == row.id)
    // Closed when the task was reported, so it is never drawn "Unfinished"; the late completion did not
    // reopen or rewrite it.
    #expect(step.payload["status"]?.stringValue == "completed")
    #expect(step.payload["endedAt"]?.stringValue != nil)
    #expect(step.payload["exitCode"] == nil || step.payload["exitCode"] == .null)
    #expect(read.turns.allSatisfy { $0.status == .terminal && $0.openWork == 0 })

    let thread = try #require(read.thread)
    #expect(thread.activity?.openWork == 0)
    #expect(thread.activity?.runningTasks == 0)
    #expect(thread.activity?.failedTasks == 0)
    #expect(Attention.state(of: thread) == .finished)
    await run.h.stop()
  }

  @Test func exitMinusOneWithNoStopPendingIsStoppedAndNotAFailure() async throws {
    let run = try await Run.start("leave clean")
    try await eventually("the task ends") { try await tasks(run).first.map { !$0.isOpen } ?? false }
    let row = try #require(try await tasks(run).first)
    #expect(row.status == "stopped")
    #expect(row.endReason == "unknown")
    #expect(row.exitCode == nil)
    let thread = try #require(try await run.h.read(run.thread).thread)
    #expect(thread.activity?.failedTasks == 0)
    #expect(Attention.state(of: thread) == .finished)
    await run.h.stop()
  }

  // MARK: Membership

  /// A run whose adapter polls the terminal list every 100 ms, with `environment` for the fake.
  private func pollingRun(
    _ text: String, environment: [String: String] = [:], timing: BackgroundTaskService.Timing = .init()
  ) async throws -> Run {
    let h = try await Harness.start(
      extraEnvironment: environment.merging(["B4APP_CODEX_TERMINAL_POLL": "0.1"]) { $1 },
      backgroundTaskTiming: timing)
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, text)
    return Run(h: h, thread: thread, turn: turn)
  }

  @Test func aVanishedTerminalEndsLostAfterTheGrace() async throws {
    // A long grace, fired by hand once a reported snapshot leaves the row out: never a short real timer.
    var timing = BackgroundTaskService.Timing()
    timing.snapshotGrace = .seconds(600)
    let run = try await pollingRun(
      "leave", environment: ["FAKE_CODEX_VANISH_AFTER_LIST": "1"], timing: timing)
    try await eventually("the task is a row") { try await !tasks(run).isEmpty }
    let row = try #require(try await tasks(run).first)
    #expect(row.isOpen)
    let service = run.h.coordinator.scope.backgroundTasks
    try await eventually("the grace is armed and fired") { await service.fireGrace(id: row.id) }
    let ended = try #require(try await tasks(run).first)
    #expect(ended.status == "lost")
    #expect(ended.endReason == "vanished")
    let thread = try #require(try await run.h.read(run.thread).thread)
    #expect(thread.activity?.failedTasks == 1)
    await run.h.stop()
  }

  @Test func anAppServerDeathLosesTheRows() async throws {
    let pidfile = NSTemporaryDirectory() + "fake-codex-death-\(UUID().uuidString).pid"
    defer { try? FileManager.default.removeItem(atPath: pidfile) }
    let run = try await pollingRun("leave", environment: ["FAKE_CODEX_PIDFILE": pidfile])
    try await eventually("the task is a row") { try await !tasks(run).isEmpty }
    let pid = try #require(Int32(String(contentsOfFile: pidfile, encoding: .utf8)))
    kill(pid, SIGKILL)
    try await eventually("the task ends") { try await tasks(run).first.map { !$0.isOpen } ?? false }
    let row = try #require(try await tasks(run).first)
    #expect(row.status == "lost")
    #expect(row.endReason == "runtimeExited")
    await run.h.stop()
  }

  // MARK: Shutdown

  /// Stops the coordinator with its task open and reads the row back from the store.
  private func rowAfterShutdown(_ run: Run) async throws -> BackgroundTask {
    try await eventually("the task is a row") { try await tasks(run).first?.status == "running" }
    let row = try #require(try await tasks(run).first)
    let paths = run.h.coordinator.paths
    await run.h.stop()
    let database = try WorkspaceDatabase(endpoint: paths.postgres, binDir: paths.postgres.binDir!)
    defer { try? database.close() }
    return try #require(try database.backgroundTask(id: row.id))
  }

  /// App-server leaves when its stdin closes and sends nothing for the terminals it ends: the rows end
  /// on the runtime's deliberate stop.
  @Test func aCleanShutdownStopsCodexTasks() async throws {
    let row = try await rowAfterShutdown(try await pollingRun("leave"))
    #expect(row.status == "stopped")
    #expect(row.endReason == "runtimeStopped")
  }

  /// App-server that outstays the shutdown grace is terminated, and what its terminals did is unknown.
  @Test func aForcedShutdownLosesCodexTasks() async throws {
    let row = try await rowAfterShutdown(
      try await pollingRun(
        "leave", environment: ["FAKE_CODEX_IGNORE_EOF": "1", "B4APP_CODEX_SHUTDOWN_GRACE": "0.3"]))
    #expect(row.status == "lost")
    #expect(row.endReason == "runtimeExited")
  }

  /// A second `shutdown()` that overlaps the first returns only once the first has ended the rows, so
  /// `AccountScope.close` never shuts the task service down under it. App-server outstays a 1 s grace
  /// here, so the first is still disposing when the second is called.
  @Test func anOverlappingShutdownWaitsForTheFirst() async throws {
    let run = try await pollingRun(
      "leave", environment: ["FAKE_CODEX_IGNORE_EOF": "1", "B4APP_CODEX_SHUTDOWN_GRACE": "1"])
    try await eventually("the task is a row") { try await tasks(run).first?.status == "running" }
    let row = try #require(try await tasks(run).first)
    let scope = run.h.coordinator.scope
    let sessions = scope.sessions
    let first = Task { await sessions.shutdown() }
    try await eventually("the first shutdown has begun") { await sessions.closing }
    await sessions.shutdown()
    let ended = try #require(try scope.database.backgroundTask(id: row.id))
    #expect(!ended.isOpen, "the second call returned before the first ended the row")
    #expect(ended.status == "lost")
    #expect(ended.endReason == "runtimeExited")
    await first.value
    await run.h.stop()
  }

  /// A thread's first row, appearing while the runtimes are leaving (as a start report already in flight
  /// when the pumps were cancelled would add it), is ended too: the open rows are read after disposal.
  /// App-server outstays its 2 s grace here, which holds the shutdown in disposal.
  @Test func aRowAddedWhileTheRuntimesLeaveIsEnded() async throws {
    let run = try await pollingRun("ordinary", environment: ["FAKE_CODEX_IGNORE_EOF": "1"])
    try await eventually("the turn is terminal") {
      try await run.h.read(run.thread).turns.allSatisfy { $0.status == .terminal }
    }
    #expect(try await tasks(run).isEmpty)
    let scope = run.h.coordinator.scope
    let sessions = scope.sessions
    let shutdown = Task { await sessions.shutdown() }
    try await eventually("the shutdown has begun") { await sessions.closing }
    let late = try scope.database.upsertBackgroundTask(
      BackgroundTask(
        id: UUID().uuidString.lowercased(), threadId: run.thread.id, runtime: "codex", nativeId: "late",
        title: "late", details: ["v": 1]))
    await shutdown.value
    let ended = try #require(try scope.database.backgroundTask(id: late.id))
    #expect(!ended.isOpen, "a row added during disposal was left running")
    await run.h.stop()
  }

  // MARK: Stop

  /// The statuses published for `taskId`, in order, repeats dropped.
  private func statuses(_ run: Run, taskId: String) async -> [String] {
    var seen: [String] = []
    for envelope in await run.h.events.events where envelope.event.kind == .backgroundTaskChanged {
      let task = envelope.event.payload["backgroundTask"]
      guard task?["id"]?.stringValue == taskId, let status = task?["status"]?.stringValue else { continue }
      if seen.last != status { seen.append(status) }
    }
    return seen
  }

  private func stop(_ run: Run, _ params: BackgroundTaskStop.Params) async throws -> [BackgroundTask] {
    try await run.h.client.request(
      BackgroundTaskStop.self, params,
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
    ).tasks
  }

  @Test func stopWorksWithNoActiveTurn() async throws {
    let run = try await Run.start("leave")
    try await eventually("the task is a row") { try await tasks(run).first?.status == "running" }
    try await eventually("the turn is terminal") {
      try await run.h.read(run.thread).turns.allSatisfy { $0.status == .terminal }
    }
    let row = try #require(try await tasks(run).first)
    let returned = try await stop(run, BackgroundTaskStop.Params(taskId: row.id))
    #expect(returned.map(\.id) == [row.id])
    try await eventually("the task ends") { try await tasks(run).first.map { !$0.isOpen } ?? false }
    let ended = try #require(try await tasks(run).first)
    // The late completion's own code reads as a failure or an unknown stop; the pending Stop wins.
    #expect(ended.status == "stopped")
    #expect(ended.endReason == "userStop")
    #expect(await statuses(run, taskId: row.id) == ["running", "stopping", "stopped"])
    // The turn's Stop is still refused: a task is not the turn's work.
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await run.h.client.request(
        TurnInterrupt.self, TurnInterrupt.Params(threadId: run.thread.id),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    }
    #expect(refused?.code == .notFound)
    await run.h.stop()
  }

  @Test func stopAllEndsEveryTerminalOfTheThread() async throws {
    let run = try await Run.start("leave")
    try await eventually("the first task") { try await tasks(run).count == 1 }
    try await eventually("the first turn is terminal") {
      try await run.h.read(run.thread).turns.allSatisfy { $0.status == .terminal }
    }
    _ = try await run.h.send(run.thread, "leave")
    try await eventually("both tasks run") {
      let rows = try await tasks(run)
      return rows.count == 2 && rows.allSatisfy { $0.status == "running" }
    }
    let returned = try await stop(run, BackgroundTaskStop.Params(threadId: run.thread.id, all: true))
    #expect(returned.count == 2)
    try await eventually("both end") { try await tasks(run).allSatisfy { !$0.isOpen } }
    for row in try await tasks(run) {
      #expect(row.status == "stopped")
      #expect(row.endReason == "userStop")
    }
    await run.h.stop()
  }

  @Test func deletingACodexThreadTerminatesItsTerminals() async throws {
    let run = try await Run.start("leave")
    try await eventually("the task is a row") { try await tasks(run).first?.status == "running" }
    let row = try #require(try await tasks(run).first)
    _ = try await run.h.delete(run.thread)
    let database = run.h.coordinator.database
    try await eventually("the task ends") { try database.backgroundTask(id: row.id)?.isOpen == false }
    let ended = try #require(try database.backgroundTask(id: row.id))
    #expect(ended.status == "stopped")
    #expect(ended.endReason == "threadDeleted")
    await run.h.stop()
  }
}
