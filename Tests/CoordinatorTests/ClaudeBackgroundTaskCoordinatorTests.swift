import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

/// A background shell through the coordinator, from the fake Claude's replay of `background-shell-wake`:
/// a task row and never open work (the background tasks decision, which amends D-295).
@Suite(.serialized) struct ClaudeBackgroundTaskCoordinatorTests {
  typealias Rig = ClaudeRuntimeTurnTests.Rig

  private func tasks(_ rig: Rig) async throws -> [BackgroundTask] {
    try await rig.h.read(rig.thread).backgroundTasks
  }

  private func eventually(
    _ what: String, _ condition: () async throws -> Bool
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(60))
    while try await !condition() {
      guard ContinuousClock.now < deadline else { throw WorkspaceError(.internalError, "never: \(what)") }
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  @Test func aBackgroundShellNeverCountsAsOpenWork() async throws {
    let rig = try await Rig.start()
    let first = try await rig.send("replay background-shell-wake.jsonl pause 19")
    try await rig.finished(first)
    try await eventually("the task row") { try await tasks(rig).first?.status == "running" }
    let opens = await rig.turnEvents().filter { $0.payload["turn"]?["id"]?.stringValue == first.id }
      .compactMap { $0.payload["turn"]?["openWork"]?.numberValue }
    #expect(!opens.isEmpty)
    #expect(opens.allSatisfy { $0 == 0 })
    #expect(await rig.openWorkSeries(first.id).isEmpty)
    // The row is still running, and the thread reads finished, not working.
    let thread = try #require(try await rig.h.read(rig.thread).thread)
    #expect(thread.activity?.openWork == 0)
    #expect(thread.activity?.runningTasks == 1)
    #expect(Attention.state(of: thread) == .finished)
    await rig.h.stop()
  }

  @Test func theShellIsARowThatEndsCompleted() async throws {
    let rig = try await Rig.start()
    _ = try await rig.send("replay background-shell-wake.jsonl")
    try await eventually("the task ends") { try await tasks(rig).first?.status == "completed" }
    let row = try #require(try await tasks(rig).first)
    #expect(try await tasks(rig).count == 1)
    #expect(row.runtime == "claude")
    #expect(row.kind == "terminal")
    #expect(row.title == "sleep 8; echo done")
    #expect(row.endReason == "exited")
    let step = try #require(try await rig.items().first { $0.id == row.displayItemId })
    #expect(step.payload["backgroundTaskId"]?.stringValue == row.id)
    #expect(step.payload["status"]?.stringValue == "completed")
    await rig.h.stop()
  }

  @Test func stopOnAThreadWithOnlyATaskIsRefusedAsBefore() async throws {
    let rig = try await Rig.start()
    let first = try await rig.send("replay background-shell-wake.jsonl pause 19")
    try await rig.finished(first)
    try await eventually("the task row") { try await tasks(rig).first?.status == "running" }
    do {
      _ = try await rig.h.client.request(
        TurnInterrupt.self, TurnInterrupt.Params(threadId: rig.thread.id),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
      Issue.record("Stop was accepted with no turn and no open work")
    } catch let error as WorkspaceError {
      #expect(error.code == .notFound)
      #expect(error.message == "No turn is active on this thread.")
    }
    #expect(try await tasks(rig).first?.status == "running")
    await rig.h.stop()
  }

  @Test func stoppingTheTaskThroughTheCommandEndsItAsAUserStop() async throws {
    let rig = try await Rig.start()
    let first = try await rig.send("replay background-shell-wake.jsonl pause 19")
    try await rig.finished(first)
    try await eventually("the task row") { try await tasks(rig).first?.status == "running" }
    let row = try #require(try await tasks(rig).first)
    let result = try await rig.h.client.request(
      BackgroundTaskStop.self, BackgroundTaskStop.Params(taskId: row.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    #expect(result.tasks.first?.id == row.id)
    try await eventually("the task stops") { try await tasks(rig).first?.status == "stopped" }
    #expect(try await tasks(rig).first?.endReason == "userStop")
    await rig.h.stop()
  }

  // A restart-needing send: a process that ignores the allow flag cannot switch into bypass live.
  private let ignoring = ["FAKE_CLAUDE_IGNORE_ALLOW_FLAG": "1"]

  @Test func aRestartRefusalNamesTheRunningTasks() async throws {
    let rig = try await Rig.start(environment: ignoring)
    let first = try await rig.send("replay background-shell-wake.jsonl pause 19")
    try await rig.finished(first)
    try await eventually("the task row") { try await tasks(rig).first?.status == "running" }
    let turnsBefore = try await rig.turns().count
    try await rig.setPermission("bypassPermissions")
    let refused = await #expect(throws: WorkspaceError.self) { _ = try await rig.send("again") }
    #expect(refused?.details?["reason"]?.stringValue == "restart_required")
    #expect(refused?.details?["backgroundTasks"] == ["sleep 8; echo done"])
    #expect(refused?.details?["commands"]?.numberValue == 1)
    #expect(refused?.details?["openWork"]?.numberValue == 1)
    #expect(try await rig.turns().count == turnsBefore)
    await rig.h.stop()
  }

  @Test func aRestartRefusalWithNoTasksCarriesAnEmptyList() async throws {
    let rig = try await Rig.start(environment: ignoring)
    let first = try await rig.send("hello there")
    try await rig.finished(first)
    try await rig.setPermission("bypassPermissions")
    let refused = await #expect(throws: WorkspaceError.self) { _ = try await rig.send("again") }
    #expect(refused?.details?["reason"]?.stringValue == "restart_required")
    #expect(refused?.details?["backgroundTasks"] == [])
    await rig.h.stop()
  }

  @Test func anotherRefusalIsLeftAsItIs() {
    let other = WorkspaceError(.protocolInvalid, "no", details: ["reason": "something_else"])
    #expect(SessionService.refusal(other, naming: ["npm run dev"]) == other)
    let bare = WorkspaceError(.protocolInvalid, "no")
    #expect(SessionService.refusal(bare, naming: ["x"]) == bare)
    let restart = WorkspaceError(
      .protocolInvalid, "no", details: ["reason": "restart_required", "agents": 1])
    let named = SessionService.refusal(restart, naming: ["npm run dev"])
    #expect(named.details?["backgroundTasks"] == ["npm run dev"])
    #expect(named.details?["agents"]?.numberValue == 1)
  }

  @Test func aConsentedRestartEndsTheRowsStopped() async throws {
    let rig = try await Rig.start(environment: ignoring)
    let first = try await rig.send("replay background-shell-wake.jsonl pause 19")
    try await rig.finished(first)
    try await eventually("the task row") { try await tasks(rig).first?.status == "running" }
    try await rig.setPermission("bypassPermissions")
    _ = try await rig.send("again", allowRestart: true)
    try await eventually("the task stops") { try await tasks(rig).first?.status == "stopped" }
    #expect(try await tasks(rig).first?.endReason == "runtimeStopped")
    await rig.h.stop()
  }
}
