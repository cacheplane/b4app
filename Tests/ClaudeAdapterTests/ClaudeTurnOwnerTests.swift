import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// Whose turn it is: a turn the owner sent, or one Claude Code began itself (a wake-up), and a wake-up
/// that runs while a send waits folded into the owner's turn (the spec's "Claude Code": Whose turn,
/// Runtime turns, Empty wake-ups, A send that meets a wake-up turn, Acknowledging a send).
@Suite struct ClaudeTurnOwnerTests {
  private static let parallelSecond = "toolu_01FE3VwFN3RiarcpMYMjBrLh"

  private func isRuntimeAck(_ event: AdapterEvent) -> Bool {
    event.kind == .turnAcknowledged && event.payload["origin"]?.stringValue == "runtime"
  }
  private func isInit(_ event: AdapterEvent) -> Bool {
    event.kind == .turnStateChanged && event.payload["nativeStatus"]?.stringValue == "init"
  }
  private func finishes(_ events: [AdapterEvent]) -> [AdapterEvent] {
    events.filter { $0.kind == .turnFinished }
  }
  private func frame(_ line: String) -> ClaudeStream.Frame { ClaudeStream.decodeFrame(line) }

  @Test func theParallelRecordingHasOneSentAndTwoRuntimeTurns() throws {
    let fixture = "subagent-background-parallel"
    let sent = try #require(sentUuids(fixture).first)
    let run = replayed(fixture)
    let events = run.events
    let ackLines = run.byLine.indices.filter { run.byLine[$0].contains(where: isRuntimeAck) }
    #expect(ackLines == [49, 63])
    var runtimeIds: [String] = []
    for line in ackLines {
      let lineEvents = run.byLine[line]
      let ack = try #require(lineEvents.firstIndex(where: isRuntimeAck))
      #expect(ack == 0)
      #expect(lineEvents.indices.contains(ack + 1) && isInit(lineEvents[ack + 1]))
      let id = try #require(lineEvents[ack].nativeIds["turnId"])
      #expect(lineEvents[ack + 1].nativeIds["turnId"] == id)
      #expect(id != sent)
      runtimeIds.append(id)
    }
    #expect(Set(runtimeIds).count == 2)
    // The second agent's held close goes out right after the first runtime turn's acknowledgement and init.
    let first = run.byLine[49]
    #expect(first.count >= 3)
    #expect(first[2].kind == .toolCompleted && first[2].nativeIds["itemId"] == Self.parallelSecond)
    #expect(first[2].nativeIds["turnId"] == sent)
    let finished = finishes(events)
    #expect(finished.map { $0.nativeIds["turnId"] } == [sent] + runtimeIds)
    #expect(finished[0].payload["origin"] == nil)
    #expect(finished.dropFirst().allSatisfy { $0.payload["origin"]?.stringValue == "task-notification" })
    #expect(events.filter(isRuntimeAck).count == 2)
    #expect(events.filter(isInit).count == 3)
  }

  @Test func theShellWakeRecordingHasOneRuntimeTurn() throws {
    let run = replayed("background-shell-wake")
    #expect(run.events.filter(isRuntimeAck).count == 1)
    #expect(run.byLine[24].first.map(isRuntimeAck) == true)
    let finished = finishes(run.events)
    #expect(finished.count == 2)
    #expect(finished.last?.payload["origin"]?.stringValue == "task-notification")
    #expect(finished.last?.nativeIds["turnId"] == run.byLine[24].first?.nativeIds["turnId"])
    #expect(!run.events.contains { $0.payload["item"]?["agent"]?.boolValue == true })
  }

  @Test func aSendThatMeetsAWakeUpIsOneTurn() throws {
    let fixture = "send-meets-wake"
    let uuids = sentUuids(fixture)
    try #require(uuids.count == 2)
    let run = replayed(fixture, sends: [0: 0, 22: 1])
    #expect(!run.events.contains(where: isRuntimeAck))
    let finished = finishes(run.events)
    #expect(finished.map { $0.nativeIds["turnId"] } == [uuids[0], uuids[1]])
    // The first turn's background shell closes at its launch note (line 10), under that turn, and nothing
    // of it closes in the wake-up. Its task's reports and snapshots are left out of the turn check.
    let shell = "toolu_014GafwXnuqVCe3qHxDPqbQr"
    let isShellClose: (AdapterEvent) -> Bool = {
      $0.nativeIds["itemId"] == shell && $0.kind == .toolCompleted
    }
    let isTask: (AdapterEvent) -> Bool = {
      $0.kind == .backgroundTaskReported || $0.kind == .backgroundTaskSnapshot
    }
    for line in 22...46 {
      #expect(
        run.byLine[line].allSatisfy { isTask($0) || $0.nativeIds["turnId"] == uuids[1] }, "line \(line)")
    }
    let close = try #require(run.byLine[10].first(where: isShellClose))
    #expect(close.nativeIds["turnId"] == uuids[0])
    #expect(close.payload["item"]?["status"]?.stringValue == "completed")
    #expect(run.events.filter(isShellClose).count == 1)
    #expect(!run.byLine[22...46].joined().isEmpty)
    #expect(finishes(run.byLine[36]).isEmpty)
    #expect(finishes(run.byLine[46]).count == 1)
    // Acknowledged at the wake-up's first top-level frame; pending until its replayed frame.
    #expect(!replayed(fixture, sends: [0: 0, 22: 1], through: 23).tracker.sendAcknowledged)
    let at24 = replayed(fixture, sends: [0: 0, 22: 1], through: 24).tracker
    #expect(at24.sendAcknowledged)
    #expect(at24.pendingSendUuid == uuids[1])
    #expect(replayed(fixture, sends: [0: 0, 22: 1], through: 38).tracker.pendingSendUuid == uuids[1])
    #expect(replayed(fixture, sends: [0: 0, 22: 1], through: 39).tracker.pendingSendUuid == nil)
  }

  @Test func aTaskThatEndsDuringATurnStartsNoTurn() throws {
    let fixture = "task-ends-during-turn"
    let uuids = sentUuids(fixture)
    try #require(uuids.count == 2)
    let run = replayed(fixture, sends: [0: 0, 19: 1])
    #expect(!run.events.contains(where: isRuntimeAck))
    #expect(finishes(run.events).map { $0.nativeIds["turnId"] } == [uuids[0], uuids[1]])
    #expect(run.byLine[34].isEmpty)
  }

  @Test func aResultWithNoTurnBegunProducesNothing() throws {
    for subtype in ["success", "error_during_execution"] {
      var run = replayed("background-shell-wake", through: 18)
      #expect(run.tracker.activeTurnUuid == nil)
      let events = run.tracker.translate(
        frame(
          #"{"type":"result","subtype":"\#(subtype)","is_error":\#(subtype != "success"),"num_turns":0,"session_id":"s1"}"#
        ))
      #expect(events.isEmpty)
      // An `init` held before a lone result is dropped with it: the next turn's acknowledgement is followed by
      // no state change of that `init`.
      #expect(run.tracker.translate(frame(Self.initLine)).isEmpty)
      #expect(
        run.tracker.translate(
          frame(#"{"type":"result","subtype":"success","is_error":false,"num_turns":0,"session_id":"s1"}"#)
        ).isEmpty)
      let next = run.tracker.translate(frame(Self.wakeStart))
      #expect(next.count == 1)
      #expect(next.first.map(isRuntimeAck) == true)
      #expect(!next.contains(where: isInit))
    }
  }

  private static let initLine =
    #"{"type":"system","subtype":"init","session_id":"s1","model":"claude-x","apiKeySource":"none","tools":[],"capabilities":[]}"#
  private static let wakeStart =
    #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_w","role":"assistant","content":[]}},"parent_tool_use_id":null,"session_id":"s1"}"#

  @Test func aRuntimeTurnEndedByAnExitNamesItsOrigin() throws {
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 1)
    tracker.makeTurnId = { "runtime-1" }
    _ = tracker.translate(frame(Self.initLine))
    _ = tracker.translate(frame(Self.wakeStart))
    let finished = finishes(tracker.processExited(status: "exited(1)"))
    #expect(finished.count == 1)
    #expect(finished.first?.nativeIds["turnId"] == "runtime-1")
    #expect(finished.first?.payload["origin"]?.stringValue == "runtime")
    #expect(finished.first?.payload["outcome"]?.stringValue == "failed")
    // A sent turn ended by an exit names no origin.
    var sent = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 1)
    sent.beginTurn(uuid: "owner")
    let owner = finishes(sent.processExited(status: "exited(1)"))
    #expect(owner.count == 1)
    #expect(owner.first?.payload["origin"] == nil)
  }

  /// A wake-up folded into a pending send ends with its own error; the send's turn does not inherit it.
  @Test func aFoldedWakeUpResultClearsItsErrorCode() throws {
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 1)
    tracker.beginTurn(uuid: "owner")
    let woke = [
      #"{"type":"assistant","message":{"id":"msg_w","role":"assistant","content":[{"type":"text","text":"Limit"}]},"error":"rate_limit","parent_tool_use_id":null,"session_id":"s1"}"#,
      #"{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"s1","origin":{"kind":"task-notification"}}"#,
    ].flatMap { tracker.translate(frame($0)) }
    #expect(finishes(woke).isEmpty)
    let last = tracker.translate(
      frame(
        #"{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"s1","user_message_uuid":"owner"}"#
      ))
    let finished = finishes(last)
    #expect(finished.count == 1)
    #expect(finished.first?.payload["outcome"]?.stringValue == "failed")
    #expect(finished.first?.payload["errorCode"]?.stringValue == ErrorCode.internalError.rawValue)
  }

  @Test func aSendAdoptsARuntimeTurnAlreadyBegun() throws {
    let fixture = "subagent-background-parallel"
    let lines = fixtureLines(fixture)
    var run = replayed(fixture, through: 50)
    let runtime = try #require(run.byLine[49].first(where: isRuntimeAck)?.nativeIds["turnId"])
    #expect(run.tracker.activeTurnUuid == runtime)
    run.tracker.beginTurn(uuid: "owner")
    #expect(run.tracker.pendingSendUuid == "owner")
    #expect(!run.tracker.sendAcknowledged)
    var byLine: [Int: [AdapterEvent]] = [:]
    for index in 51...56 { byLine[index] = run.tracker.translate(frame(lines[index])) }
    for index in 53...56 {
      #expect(byLine[index]!.allSatisfy { $0.nativeIds["turnId"] == "owner" }, "line \(index)")
    }
    #expect(!byLine[53]!.isEmpty)
    #expect(finishes(byLine[56]!).isEmpty)
    #expect(run.tracker.activeTurnUuid == "owner")
    let last = run.tracker.translate(
      frame(
        #"{"type":"result","subtype":"success","is_error":false,"num_turns":1,"session_id":"s1","user_message_uuid":"owner"}"#
      ))
    let finished = finishes(last)
    #expect(finished.count == 1)
    #expect(finished.first?.nativeIds["turnId"] == "owner")
    #expect(finished.first?.payload["origin"] == nil)
    #expect(finished.first?.payload["outcome"]?.stringValue == "completed")
    #expect(run.tracker.activeTurnUuid == nil)
    #expect(run.tracker.pendingSendUuid == nil)
  }

  @Test func aStopWhileASendWaitsEndsTheTurnAtTheNextResult() throws {
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 1)
    tracker.makeTurnId = { "runtime-id" }
    tracker.beginTurn(uuid: "owner")
    tracker.markInterruptRequested()
    let events = [
      #"{"type":"system","subtype":"init","session_id":"s1","model":"claude-x","apiKeySource":"none","tools":[],"capabilities":[]}"#,
      #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_w","role":"assistant","content":[]}},"parent_tool_use_id":null,"session_id":"s1"}"#,
      #"{"type":"assistant","message":{"id":"msg_w","role":"assistant","content":[{"type":"text","text":"Woke."}]},"parent_tool_use_id":null,"session_id":"s1"}"#,
      #"{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"s1","origin":{"kind":"task-notification"}}"#,
    ].flatMap { tracker.translate(frame($0)) }
    #expect(!events.contains(where: isRuntimeAck))
    #expect(events.allSatisfy { $0.nativeIds["turnId"] == "owner" })
    let finished = finishes(events)
    #expect(finished.count == 1)
    #expect(finished.first?.nativeIds["turnId"] == "owner")
    #expect(finished.first?.payload["outcome"]?.stringValue == "cancelled")
    #expect(finished.first?.payload["origin"] == nil)
    #expect(tracker.activeTurnUuid == nil)
    #expect(tracker.pendingSendUuid == nil)
  }

  @Test func aParentedFrameNeverAcknowledgesASend() throws {
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 1)
    tracker.beginTurn(uuid: "owner")
    _ = tracker.translate(
      frame(
        #"{"type":"assistant","message":{"id":"msg_c","role":"assistant","content":[{"type":"text","text":"child"}]},"parent_tool_use_id":"toolu_parent","session_id":"s1"}"#
      ))
    #expect(!tracker.sendAcknowledged)
    _ = tracker.translate(
      frame(
        #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_t","role":"assistant","content":[]}},"parent_tool_use_id":null,"session_id":"s1"}"#
      ))
    #expect(tracker.sendAcknowledged)
    #expect(tracker.pendingSendUuid == "owner")
  }

  /// The coordinator projects events in stream order, and the send's receipt can reach it after them: the
  /// send's acknowledgement is an event of its own, once, ahead of the turn's request and finish.
  @Test func aSendIsAcknowledgedInTheStreamBeforeItsRequestAndFinish() throws {
    let turnFrames = [
      #"{"type":"control_request","request_id":"req_1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"},"tool_use_id":"toolu_1"}}"#,
      #"{"type":"result","subtype":"success","is_error":false,"num_turns":1,"session_id":"s1","user_message_uuid":"owner"}"#,
    ]
    let starts = [
      "replayed":
        #"{"type":"user","message":{"role":"user","content":"hi"},"parent_tool_use_id":null,"uuid":"owner","isReplay":true,"session_id":"s1"}"#,
      "streamed":
        #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_1","role":"assistant","content":[]}},"parent_tool_use_id":null,"session_id":"s1"}"#,
    ]
    for (name, start) in starts {
      var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 1)
      tracker.beginTurn(uuid: "owner")
      let initFrame =
        #"{"type":"system","subtype":"init","session_id":"s1","model":"claude-x","apiKeySource":"none","tools":[],"capabilities":[]}"#
      let events = ([initFrame, start] + turnFrames).flatMap { tracker.translate(frame($0)) }
      let acks = events.indices.filter { events[$0].kind == .turnAcknowledged }
      #expect(acks.count == 1, "\(name)")
      let ack = try #require(acks.first)
      #expect(events[ack].nativeIds["turnId"] == "owner", "\(name)")
      #expect(events[ack].payload["origin"] == nil, "\(name)")
      let opened = try #require(events.firstIndex { $0.kind == .runtimeRequestOpened })
      let finished = try #require(events.firstIndex { $0.kind == .turnFinished })
      #expect(ack < opened && opened < finished, "\(name)")
    }
  }

  @Test func aRuntimeTurnUsesMakeTurnId() throws {
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 1)
    tracker.makeTurnId = { "runtime-1" }
    let initEvents = tracker.translate(
      frame(
        #"{"type":"system","subtype":"init","session_id":"s1","model":"claude-x","apiKeySource":"none","tools":[],"capabilities":[]}"#
      ))
    #expect(initEvents.isEmpty)
    let events = tracker.translate(
      frame(
        #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_w","role":"assistant","content":[]}},"parent_tool_use_id":null,"session_id":"s1"}"#
      ))
    #expect(events.count == 2)
    #expect(events.first.map(isRuntimeAck) == true)
    #expect(events.allSatisfy { $0.nativeIds["turnId"] == "runtime-1" })
    #expect(events.last.map(isInit) == true)
    #expect(tracker.activeTurnUuid == "runtime-1")
  }
}
