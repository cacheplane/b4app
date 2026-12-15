import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// The adapter's side of open work, through the fake's replay mode (`replay <fixture> [pause …]`): a send
/// acknowledged by the tracker, a completed agent's held close released by a timer, Stop, the consent a
/// send that would restart Claude Code needs, and an ended agent's requests (the spec's "An agent's life" and
/// "Claude Code").
@Suite(.serialized) struct ClaudeOpenWorkAdapterTests {
  private static let parallelFirst = "toolu_015sKCn4PL39cMsFcm6hHKj7"
  private static let parallelSecond = "toolu_01FE3VwFN3RiarcpMYMjBrLh"
  /// A background shell the first parallel agent starts; its result is that agent's child (line 48).
  private static let parallelShell = "toolu_017bWMSFJ7W5x2mbJQwZ5ecU"
  private static let stoppedAgent = "toolu_01JTjyVjAARdFodXgKQmjMux"
  /// The stopped agent's `sleep 60` (line 36).
  private static let stoppedAgentSleep = "toolu_01V2CsuLBCJcaHQth6onkqRR"

  private static func isRuntimeAck(_ event: AdapterEvent) -> Bool {
    event.kind == .turnAcknowledged && event.payload["origin"]?.stringValue == "runtime"
  }

  private static func isAgentClose(_ event: AdapterEvent, _ id: String) -> Bool {
    event.kind == .toolCompleted && event.nativeIds["itemId"] == id
      && event.payload["item"]?["agent"]?.boolValue == true
      && event.payload["item"]?["status"]?.stringValue != "inProgress"
  }

  /// `lines` written to a file in the rig's work folder, for `replay <path>`.
  private func cut(_ rig: Rig, _ lines: [String]) throws -> String {
    let path = rig.workDir + "/cut-\(UUID().uuidString.prefix(8)).jsonl"
    try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    return path
  }

  private func input(
    _ text: String, model: String? = nil, permission: String? = nil, rig: Rig
  )
    -> TurnInput
  {
    TurnInput(
      operationId: UUID().uuidString, text: text, workingDirectory: rig.workDir, model: model,
      permission: permission)
  }

  /// The first turn has ended with two agents open (paused at line 30); a send then meets the wake-up the
  /// second agent's end begins (lines 45–56): the wake-up is the send's turn, acknowledged at its first
  /// top-level frame (line 49), and no runtime turn is begun.
  @Test func aSendIsFoldedIntoTheWakeUpThroughTheAdapter() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let first = try await rig.turn(ref, "replay subagent-background-parallel pause 30")
    let firstId = try #require(first.nativeTurnId)
    try await rig.collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == firstId }
    let before = await rig.collector.events.count
    let second = try await rig.turn(ref, "and then")
    let secondId = try #require(second.nativeTurnId)
    #expect(second.acknowledged)
    #expect(secondId != firstId)
    // The wake-up's reply (line 53), then the first agent's end (line 60).
    try await rig.collector.waitFor { $0.kind == .messageCompleted && $0.nativeIds["turnId"] == secondId }
    try await rig.collector.waitFor { Self.isAgentClose($0, Self.parallelFirst) }
    let events = Array(await rig.collector.events.dropFirst(before))
    #expect(!events.contains(where: Self.isRuntimeAck))
    let secondClose = try #require(events.firstIndex { Self.isAgentClose($0, Self.parallelSecond) })
    #expect(events[secondClose].nativeIds["turnId"] == firstId)
    // Line 48, the last line before the wake-up's first top-level frame that writes an item.
    let shell = try #require(
      events.lastIndex { $0.kind == .toolCompleted && $0.nativeIds["itemId"] == Self.parallelShell })
    let own = try #require(
      events.firstIndex {
        $0.nativeIds["turnId"] == secondId && $0.payload["item"] != nil
          && $0.payload["item"]?["parentNativeItemId"] == nil
      })
    #expect(own > shell)
    #expect(own > secondClose)
    await rig.adapter.dispose()
  }

  /// A completed agent's end with no turn running is held for the wake-up turn; when none comes, the
  /// adapter releases it after 2 s.
  @Test func heldClosesAreReleasedWithinTwoSeconds() async throws {
    let rig = try Rig()
    let lines = fixtureLines("subagent-background-parallel")
    let path = try cut(rig, Array(lines[0...29]) + [lines[44]])
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let receipt = try await rig.turn(ref, "replay \(path)")
    try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    let finishedAt = ContinuousClock.now
    let close = try await rig.collector.waitFor(timeout: .seconds(10)) {
      Self.isAgentClose($0, Self.parallelSecond)
    }
    let elapsed = ContinuousClock.now - finishedAt
    #expect(close.payload["item"]?["status"]?.stringValue == "completed")
    #expect(close.nativeIds["turnId"] == receipt.nativeTurnId)
    #expect(elapsed >= .milliseconds(1500), "released after \(elapsed)")
    // The hold is 2 s; a busy CI runner has released it 5.005 s after the finish (run 49428532503), so
    // the bound only says the close was not held for good.
    #expect(elapsed <= .seconds(8), "released after \(elapsed)")
    await rig.adapter.dispose()
  }

  /// The wake-up's `init` comes right after the notification, but its first frame waits on the API: here
  /// 3 s (`pause <n>@3`), past the 2 s hold. From the `init` on, the close waits for that frame.
  @Test func aHeldCloseWaitsForASlowWakeUpsFirstFrame() async throws {
    let rig = try Rig()
    let lines = fixtureLines("subagent-background-parallel")
    // Lines 0–29 (the first turn), 44 (the notification), 45 (the wake-up's `init`), then 46–56.
    let path = try cut(rig, Array(lines[0...29]) + Array(lines[44...56]))
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.turn(ref, "replay \(path) pause 32@3")
    try await rig.collector.waitFor(timeout: .seconds(10), Self.isRuntimeAck)
    try await rig.collector.waitFor(timeout: .seconds(10)) { Self.isAgentClose($0, Self.parallelSecond) }
    let events = await rig.collector.events
    let ack = try #require(events.firstIndex(where: Self.isRuntimeAck))
    let close = try #require(events.firstIndex { Self.isAgentClose($0, Self.parallelSecond) })
    #expect(ack < close)
    #expect(events[close].payload["item"]?["status"]?.stringValue == "completed")
    await rig.adapter.dispose()
  }

  /// Stop with an agent open whose notification never comes: the adapter closes it `stopped` once the
  /// stop's wait (shortened here) runs out.
  @Test func stopClosesAnAgentWhoseNotificationNeverComes() async throws {
    let rig = try Rig()
    await rig.adapter.setStopWait(.milliseconds(300))
    let lines = fixtureLines("subagent-background-stopped")
    // Through line 42: the turn has ended and the agent runs; its notification (line 45) is never sent.
    let path = try cut(rig, Array(lines[0...42]))
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let receipt = try await rig.turn(ref, "replay \(path)")
    try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    try await rig.adapter.stopOpenWork(ref)
    #expect(try rig.controls("interrupt").count == 1)
    let close = try await rig.collector.waitFor(timeout: .seconds(5)) {
      Self.isAgentClose($0, Self.stoppedAgent)
    }
    #expect(close.payload["item"]?["status"]?.stringValue == "stopped")
    #expect(close.nativeIds["turnId"] == receipt.nativeTurnId)
    // Nothing is open any more: a second Stop sends nothing.
    try await rig.adapter.stopOpenWork(ref)
    #expect(try rig.controls("interrupt").count == 1)
    await rig.adapter.dispose()
  }

  /// Stop's wait closes only the agents open at the Stop: two agents launched after it (the parallel
  /// recording's launches, lines 3–16, sent once the interrupt arrives) keep running. Its task lists
  /// (lines 8 and 13) are left out: they would close the first agent as missing before the wait runs out.
  @Test func stopsWaitLeavesAgentsLaunchedAfterTheStopOpen() async throws {
    let rig = try Rig()
    await rig.adapter.setStopWait(.milliseconds(300))
    let stopped = fixtureLines("subagent-background-stopped")
    let parallel = fixtureLines("subagent-background-parallel")
    let path = try cut(
      rig, Array(stopped[0...42]) + [3, 4, 5, 6, 7, 9, 10, 11, 12, 14, 15, 16].map { parallel[$0] })
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let receipt = try await rig.turn(ref, "replay \(path) pause 43")
    try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    try await rig.adapter.stopOpenWork(ref)
    // The launches after the Stop: the second agent's launch note (parallel line 15) is their last write.
    try await rig.collector.waitFor(timeout: .seconds(5)) {
      $0.kind == .toolStarted && $0.nativeIds["itemId"] == Self.parallelSecond
    }
    let close = try await rig.collector.waitFor(timeout: .seconds(5)) {
      Self.isAgentClose($0, Self.stoppedAgent)
    }
    #expect(close.payload["item"]?["status"]?.stringValue == "stopped")
    try await Task.sleep(for: .milliseconds(600))
    let events = await rig.collector.events
    #expect(!events.contains { Self.isAgentClose($0, Self.parallelFirst) })
    #expect(!events.contains { Self.isAgentClose($0, Self.parallelSecond) })
    await rig.adapter.dispose()
  }

  @Test func stopOpenWorkInterruptsOnlyWithAgentsOpen() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello")
    // Nothing open: no control request.
    try await rig.adapter.stopOpenWork(ref)
    #expect(try rig.controls("interrupt").isEmpty)
    // Paused at line 43: the turn has ended and the agent still runs.
    let receipt = try await rig.turn(ref, "replay subagent-background-stopped pause 43")
    try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    try await rig.adapter.stopOpenWork(ref)
    #expect(try rig.controls("interrupt").count == 1)
    let interrupt = try #require(try rig.controls("interrupt").first)
    #expect(interrupt["request"]?["cancel_queued"]?.boolValue == true)
    let close = try await rig.collector.waitFor { Self.isAgentClose($0, Self.stoppedAgent) }
    #expect(close.payload["item"]?["status"]?.stringValue == "stopped")
    #expect(close.nativeIds["turnId"] == receipt.nativeTurnId)
    // A turn sent afterwards is not taken for a stopped one.
    try await rig.completedTurn(ref, "hello again")
    // Nothing is open any more.
    try await rig.adapter.stopOpenWork(ref)
    #expect(try rig.controls("interrupt").count == 1)
    await rig.adapter.dispose()
  }

  /// The background shell's call in `background-shell-wake` and its task.
  private static let shell = "toolu_01JgSNVtZKkDfzPyKJSA6v6V"
  private static let shellTask = "bc5319n5a"

  private static func isShellClose(_ event: AdapterEvent) -> Bool {
    event.kind == .toolCompleted && event.nativeIds["itemId"] == shell
      && event.payload["item"]?["status"]?.stringValue != "inProgress"
  }

  /// Claude Code's `interrupt` spares background shells, so Stop ends an open shell with `stop_task` for
  /// its task (D-295); with no notification, the stop's wait closes it `stopped`.
  @Test func stopEndsABackgroundShellWithStopTask() async throws {
    let rig = try Rig()
    await rig.adapter.setStopWait(.milliseconds(300))
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    // Through line 18: the turn has ended and the shell runs; its notification (line 21) never comes.
    let path = try cut(rig, Array(fixtureLines("background-shell-wake")[0...18]))
    let receipt = try await rig.turn(ref, "replay \(path)")
    try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    try await rig.adapter.stopOpenWork(ref)
    let stops = try rig.controls("stop_task")
    #expect(stops.count == 1)
    #expect(stops.first?["request"]?["task_id"]?.stringValue == Self.shellTask)
    let close = try await rig.collector.waitFor(Self.isShellClose)
    #expect(close.payload["item"]?["status"]?.stringValue == "stopped")
    #expect(close.nativeIds["turnId"] == receipt.nativeTurnId)
    await rig.adapter.dispose()
  }

  /// A shell whose `stop_task` Claude Code refuses is not taken for stopped: Stop says it was not
  /// confirmed, and the shell stays open past the wait.
  @Test func aRefusedShellStopLeavesTheShellOpen() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_REJECT_CONTROL": "stop_task"])
    await rig.adapter.setStopWait(.milliseconds(200))
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let path = try cut(rig, Array(fixtureLines("background-shell-wake")[0...18]))
    let receipt = try await rig.turn(ref, "replay \(path)")
    try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    let refused = await #expect(throws: WorkspaceError.self) { try await rig.adapter.stopOpenWork(ref) }
    #expect(refused?.code == .cancellationUnconfirmed)
    try await Task.sleep(for: .milliseconds(600))
    #expect(!(await rig.collector.events.contains(where: Self.isShellClose)))
    await rig.adapter.dispose()
  }

  /// A send only a restart can serve is refused until the owner consents, with what the restart would end;
  /// with consent the restart closes the open agent `stopped` before the new turn begins.
  @Test func aRestartIsRefusedWithoutConsentAndTakenWithIt() async throws {
    // A process that ignores the allow flag cannot switch into bypass live, so that send restarts it.
    let rig = try Rig(environment: ["FAKE_CLAUDE_IGNORE_ALLOW_FLAG": "1"])
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let receipt = try await rig.turn(ref, "replay subagent-background-stopped pause 43")
    try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    let changed = input("look elsewhere", permission: "bypassPermissions", rig: rig)
    let refused = await #expect(throws: WorkspaceError.self) {
      try await rig.adapter.admitSend(ref, input: changed)
    }
    #expect(refused?.code == .protocolInvalid)
    #expect(refused?.message == ClaudeAdapter.restartMessage(agents: 1, commands: 0))
    #expect(refused?.details?["reason"]?.stringValue == "restart_required")
    #expect(refused?.details?["restartCause"]?.stringValue == "bypass_not_launched")
    #expect(refused?.details?["openWork"]?.numberValue == 1)
    #expect(refused?.details?["agents"]?.numberValue == 1)
    #expect(refused?.details?["commands"]?.numberValue == 0)
    let launches = try rig.launches().count
    let users = try rig.logLines().compactMap { $0["user"]?.stringValue }
    let sent = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.adapter.sendTurn(ref, input: changed)
    }
    #expect(sent?.code == .protocolInvalid)
    #expect(sent?.details?["reason"]?.stringValue == "restart_required")
    // Nothing reached the fake and the process was not started again.
    #expect(try rig.launches().count == launches)
    #expect(try rig.logLines().compactMap { $0["user"]?.stringValue } == users)
    // Consent admits the send; nothing restarts before the turn is made.
    var consented = changed
    consented.allowRestart = true
    try await rig.adapter.admitSend(ref, input: consented)
    #expect(try rig.launches().count == launches)
    let before = await rig.collector.events.count
    let next = try await rig.adapter.sendTurn(ref, input: consented)
    let nextId = try #require(next.nativeTurnId)
    let finished = try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == nextId
    }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    #expect(try rig.launches().count == launches + 1)
    let events = Array(await rig.collector.events.dropFirst(before))
    let close = try #require(events.firstIndex { Self.isAgentClose($0, Self.stoppedAgent) })
    #expect(events[close].payload["item"]?["status"]?.stringValue == "stopped")
    let ack = try #require(
      events.firstIndex { $0.kind == .turnAcknowledged && $0.nativeIds["turnId"] == nextId })
    #expect(close < ack)
    // The restarted process runs in bypass: the same settings again take no restart and need no consent.
    try await rig.completedTurn(ref, "and again", permission: "bypassPermissions")
    #expect(try rig.launches().count == launches + 1)
    await rig.adapter.dispose()
  }

  @Test func theRestartMessageCountsWhatEnds() {
    #expect(
      ClaudeAdapter.restartMessage(agents: 0, commands: 0)
        == "Claude Code has to restart to apply this thread's settings. The conversation carries on; anything allowed for the session is asked again."
    )
    #expect(
      ClaudeAdapter.restartMessage(agents: 1, commands: 0)
        == "Claude Code has to restart to apply this thread's settings. That ends the agent still running.")
    #expect(
      ClaudeAdapter.restartMessage(agents: 3, commands: 0).hasSuffix("That ends the 3 agents still running."))
    #expect(
      ClaudeAdapter.restartMessage(agents: 0, commands: 1).hasSuffix(
        "That ends the background command still running."))
    #expect(
      ClaudeAdapter.restartMessage(agents: 0, commands: 2).hasSuffix(
        "That ends the 2 background commands still running."))
    #expect(
      ClaudeAdapter.restartMessage(agents: 2, commands: 1).hasSuffix(
        "That ends the 3 background tasks still running."))
  }

  /// A request a background agent's step opened is resolved by the adapter when the agent ends.
  @Test func anAgentsEndResolvesItsPendingRequest() async throws {
    let rig = try Rig()
    let lines = fixtureLines("subagent-background-stopped")
    let request =
      #"{"type":"control_request","request_id":"req_agent","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"sleep 60"},"tool_use_id":"\#(Self.stoppedAgentSleep)","permission_suggestions":[]}}"#
    let path = try cut(rig, Array(lines[0...36]) + [request, lines[45]])
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.turn(ref, "replay \(path)")
    let opened = try await rig.collector.waitFor {
      $0.kind == .runtimeRequestOpened && $0.nativeIds["requestId"] == "req_agent"
    }
    let resolved = try await rig.collector.waitFor {
      $0.kind == .runtimeRequestResolved && $0.nativeIds["requestId"] == "req_agent"
    }
    #expect(resolved.payload["source"]?.stringValue == "agent_ended")
    #expect(resolved.nativeIds["threadId"] == ref.nativeSessionId)
    let events = await rig.collector.events
    let close = try #require(events.firstIndex { Self.isAgentClose($0, Self.stoppedAgent) })
    let resolvedAt = try #require(events.firstIndex { $0.kind == .runtimeRequestResolved })
    #expect(close < resolvedAt)
    let answered = await #expect(throws: WorkspaceError.self) {
      try await rig.adapter.respond(
        RuntimeRequestRef(
          nativeRequestId: "req_agent", kind: .toolPermission, adapterGeneration: opened.adapterGeneration),
        response: .decision(.allowOnce))
    }
    #expect(answered?.code == .staleRuntimeRequest)
    await rig.adapter.dispose()
  }

  /// A consented restart under open agents closes them (`aRestartIsRefusedWithoutConsentAndTakenWithIt`).
  /// Here: a consented restart with none open closes nothing.
  @Test func aConsentedRestartWithNothingOpenClosesNothing() async throws {
    // A process that ignores the allow flag, as one launched before it was passed: a switch into bypass
    // takes a restart.
    let rig = try Rig(environment: ["FAKE_CLAUDE_IGNORE_ALLOW_FLAG": "1"])
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, permission: "acceptEdits"))
    try await rig.completedTurn(ref, "hello", permission: "acceptEdits")
    try await rig.completedTurn(ref, "hello again", permission: "bypassPermissions", allowRestart: true)
    #expect(try rig.launches().count == 2)
    let closes = await rig.collector.events.filter {
      $0.kind == .toolCompleted && $0.payload["item"]?["agent"]?.boolValue == true
    }
    #expect(closes.isEmpty)
    await rig.adapter.dispose()
  }
}
