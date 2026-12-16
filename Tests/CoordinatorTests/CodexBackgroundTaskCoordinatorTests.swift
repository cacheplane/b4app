import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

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
    let run = try await pollingRun("leave", environment: ["FAKE_CODEX_TERMINAL_DIES": "0.2"], timing: timing)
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
}
