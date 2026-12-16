import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// The adapter's Stop of one background task (`stop_task`), and the turn's Stop, which spares shells (the
/// background tasks design, "Claude Code"): through the fake's replay of `background-shell-wake` lines
/// 0–18, where the turn has ended and the shell still runs.
@Suite(.serialized) struct ClaudeBackgroundTaskAdapterTests {
  /// `background-shell-wake`'s background shell: its call and its task.
  private static let shell = "toolu_01JgSNVtZKkDfzPyKJSA6v6V"
  private static let shellTask = "bc5319n5a"
  /// `subagent-background-stopped`'s agent.
  private static let stoppedAgent = "toolu_01JTjyVjAARdFodXgKQmjMux"

  private static func isEnded(_ event: AdapterEvent) -> Bool {
    event.backgroundTaskReport?.nativeId == shellTask && event.backgroundTaskReport?.phase == .ended
  }

  private static func isStarted(_ event: AdapterEvent) -> Bool {
    event.backgroundTaskReport?.nativeId == shellTask && event.backgroundTaskReport?.phase == .started
  }

  /// `lines` written to a file in the rig's work folder, for `replay <path>`.
  private func cut(_ rig: Rig, _ lines: [String]) throws -> String {
    let path = rig.workDir + "/cut-\(UUID().uuidString.prefix(8)).jsonl"
    try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    return path
  }

  /// A session whose first turn ran `lines` to its end.
  private func session(_ rig: Rig, _ lines: [String]) async throws -> NativeSessionRef {
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let receipt = try await rig.turn(ref, "replay \(try cut(rig, lines))")
    try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    return ref
  }

  /// The turn has ended and the shell runs; its end (line 21) never comes.
  private func shellOpen(_ rig: Rig) async throws -> NativeSessionRef {
    let ref = try await session(rig, Array(fixtureLines("background-shell-wake")[0...18]))
    try await rig.collector.waitFor(Self.isStarted)
    return ref
  }

  /// The turn has ended with the agent of `subagent-background-stopped` (lines 0–42) and the shell of
  /// `background-shell-wake` (its call, task start and launch note, lines 5, 9 and 10, put in after the
  /// agent's launch note) both open.
  private func agentAndShellOpen(_ rig: Rig) async throws -> NativeSessionRef {
    let stopped = fixtureLines("subagent-background-stopped")
    let shell = fixtureLines("background-shell-wake")
    let ref = try await session(
      rig, Array(stopped[0...9]) + [shell[5], shell[9], shell[10]] + Array(stopped[10...42]))
    try await rig.collector.waitFor(Self.isStarted)
    return ref
  }

  @Test func stopTaskSendsOneStopTaskAndTheNotificationEndsIt() async throws {
    let rig = try Rig()
    let ref = try await shellOpen(rig)
    try await rig.adapter.stopBackgroundTask(ref, nativeId: Self.shellTask, stopHandle: nil)
    let stops = try rig.controls("stop_task")
    #expect(stops.count == 1)
    #expect(stops.first?["request"]?["task_id"]?.stringValue == Self.shellTask)
    let ended = try await rig.collector.waitFor(timeout: .seconds(10), Self.isEnded)
    #expect(ended.backgroundTaskReport?.outcome == "stopped")
    await rig.adapter.dispose()
  }

  /// `stop_task`'s success means only that Claude Code took the request: the task ends on its notification.
  @Test func aSuccessReplyAloneEndsNothing() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_STOP_TASK_SILENT": "1"])
    let ref = try await shellOpen(rig)
    try await rig.adapter.stopBackgroundTask(ref, nativeId: Self.shellTask, stopHandle: nil)
    #expect(try rig.controls("stop_task").count == 1)
    try await Task.sleep(for: .milliseconds(500))
    #expect(!(await rig.collector.events.contains(where: Self.isEnded)))
    await rig.adapter.dispose()
  }

  @Test func aRefusedStopTaskIsUnconfirmed() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_REJECT_CONTROL": "stop_task"])
    let ref = try await shellOpen(rig)
    let refused = await #expect(throws: WorkspaceError.self) {
      try await rig.adapter.stopBackgroundTask(ref, nativeId: Self.shellTask, stopHandle: nil)
    }
    #expect(refused?.code == .cancellationUnconfirmed)
    #expect(!(await rig.collector.events.contains(where: Self.isEnded)))
    await rig.adapter.dispose()
  }

  @Test func stoppingWithNoProcessIsUnconfirmed() async throws {
    let rig = try Rig()
    let ref = NativeSessionRef(nativeSessionId: UUID().uuidString.lowercased(), nativeScope: "claude")
    let refused = await #expect(throws: WorkspaceError.self) {
      try await rig.adapter.stopBackgroundTask(ref, nativeId: Self.shellTask, stopHandle: nil)
    }
    #expect(refused?.code == .cancellationUnconfirmed)
    #expect(try rig.controls("stop_task").isEmpty)
    await rig.adapter.dispose()
  }

  /// The turn's Stop spares shells: with only a shell open there is nothing for it to stop.
  @Test func theTurnsStopSendsNoStopTask() async throws {
    let rig = try Rig()
    let ref = try await shellOpen(rig)
    try await rig.adapter.stopOpenWork(ref)
    #expect(try rig.controls("interrupt").isEmpty)
    #expect(try rig.controls("stop_task").isEmpty)
    #expect(await rig.adapter.openShellTaskIds(sessionId: ref.nativeSessionId) == [Self.shellTask])
    await rig.adapter.dispose()
  }

  @Test func theTurnsStopWithAnAgentAndAShellInterruptsOnly() async throws {
    let rig = try Rig()
    await rig.adapter.setStopWait(.milliseconds(200))
    let ref = try await agentAndShellOpen(rig)
    try await rig.adapter.stopOpenWork(ref)
    #expect(try rig.controls("interrupt").count == 1)
    #expect(try rig.controls("stop_task").isEmpty)
    // The agent closes once the stop's wait runs out; the shell stays open.
    try await rig.collector.waitFor(timeout: .seconds(5)) {
      $0.kind == .toolCompleted && $0.nativeIds["itemId"] == Self.stoppedAgent
        && $0.payload["item"]?["status"]?.stringValue == "stopped"
    }
    #expect(await rig.adapter.openShellTaskIds(sessionId: ref.nativeSessionId) == [Self.shellTask])
    #expect(!(await rig.collector.events.contains(where: Self.isEnded)))
    await rig.adapter.dispose()
  }

  /// Without `perTaskStopAffordance`, Claude Code's `interrupt` spares shells, which is the owner's rule.
  @Test func initializeNeverDeclaresThePerTaskStopAffordance() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello")
    let initialize = try #require(try rig.controls("initialize").first)
    #expect(initialize["request"]?["perTaskStopAffordance"] == nil)
    await rig.adapter.dispose()
  }

  /// A consented restart kills the process's shells: each ends `stopped`, `runtimeStopped`, before the
  /// new process's turn begins.
  @Test func aRestartEndsTheShellsItKills() async throws {
    // A process that ignores the allow flag cannot switch into bypass live, so that send restarts it.
    let rig = try Rig(environment: ["FAKE_CLAUDE_IGNORE_ALLOW_FLAG": "1"])
    let ref = try await shellOpen(rig)
    let launches = try rig.launches().count
    let before = await rig.collector.events.count
    let next = try await rig.turn(ref, "hello", permission: "bypassPermissions", allowRestart: true)
    let nextId = try #require(next.nativeTurnId)
    try await rig.collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == nextId }
    #expect(try rig.launches().count == launches + 1)
    let events = Array(await rig.collector.events.dropFirst(before))
    let ends = events.filter(Self.isEnded)
    #expect(ends.count == 1)
    #expect(ends.first?.backgroundTaskReport?.outcome == "stopped")
    #expect(ends.first?.backgroundTaskReport?.endReason == "runtimeStopped")
    let end = try #require(events.firstIndex(where: Self.isEnded))
    let ack = try #require(
      events.firstIndex { $0.kind == .turnAcknowledged && $0.nativeIds["turnId"] == nextId })
    #expect(end < ack)
    #expect(await rig.adapter.openShellTaskIds(sessionId: ref.nativeSessionId).isEmpty)
    await rig.adapter.dispose()
  }

  /// A restart's refusal names the open agents and the open shells apart.
  @Test func aRestartRefusalCountsAgentsAndShellsApart() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_IGNORE_ALLOW_FLAG": "1"])
    let ref = try await agentAndShellOpen(rig)
    let changed = TurnInput(
      operationId: UUID().uuidString, text: "look elsewhere", workingDirectory: rig.workDir,
      permission: "bypassPermissions")
    let refused = await #expect(throws: WorkspaceError.self) {
      try await rig.adapter.admitSend(ref, input: changed)
    }
    #expect(refused?.details?["reason"]?.stringValue == "restart_required")
    #expect(refused?.details?["agents"]?.numberValue == 1)
    #expect(refused?.details?["commands"]?.numberValue == 1)
    #expect(refused?.details?["openWork"]?.numberValue == 2)
    #expect(refused?.message == ClaudeAdapter.restartMessage(agents: 1, commands: 1))
    await rig.adapter.dispose()
  }
}
