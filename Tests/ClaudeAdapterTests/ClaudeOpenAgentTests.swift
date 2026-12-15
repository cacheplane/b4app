import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// A recording's lines, from `Fixtures/` (`docs/verification/2026-11-19-live-sub-agent-recordings.md`).
func fixtureLines(_ fixture: String) -> [String] {
  let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures/\(fixture).jsonl")
  guard let text = try? String(contentsOf: url, encoding: .utf8) else {
    Issue.record("No fixture \(fixture).jsonl")
    return []
  }
  return text.split(separator: "\n").map(String.init)
}

/// A recording's frames, one decoded JSON value per line.
func fixtureFrames(_ fixture: String) -> [JSONValue] {
  fixtureLines(fixture).map { (try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8))) ?? .null }
}

/// The uuids of a recording's replayed owner messages (`user` frames with `isReplay` and no `origin`), in order.
func sentUuids(_ fixture: String) -> [String] {
  fixtureFrames(fixture).filter {
    $0["type"]?.stringValue == "user" && $0["isReplay"]?.boolValue == true && $0["origin"] == nil
  }.compactMap { $0["uuid"]?.stringValue }
}

/// A recording fed to one tracker, its events kept by the line that produced them.
struct Replayed {
  var tracker: ClaudeTurnTracker
  /// The events of each line, by the line's 0-based index.
  var byLine: [[AdapterEvent]]
  var events: [AdapterEvent] { byLine.flatMap { $0 } }
}

/// Feed every line of `fixture` (through `last`, when given) to one tracker. Before the line at each key
/// of `sends`, the tracker begins the turn of the fixture's n-th replayed owner message, n the value.
func replayed(_ fixture: String, sends: [Int: Int] = [0: 0], through last: Int? = nil) -> Replayed {
  let lines = fixtureLines(fixture)
  let uuids = sentUuids(fixture)
  var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "session-1", generation: 1)
  var byLine: [[AdapterEvent]] = []
  for (index, line) in lines.enumerated() {
    if let last, index > last { break }
    if let n = sends[index] {
      guard uuids.indices.contains(n) else {
        Issue.record("\(fixture) has no replayed owner message \(n)")
        break
      }
      tracker.beginTurn(uuid: uuids[n])
    }
    byLine.append(tracker.translate(ClaudeStream.decodeFrame(line)))
  }
  return Replayed(tracker: tracker, byLine: byLine)
}

/// Every event a recording produces, fed to one tracker (`replayed`).
func replay(_ fixture: String, sends: [Int: Int] = [0: 0]) -> [AdapterEvent] {
  replayed(fixture, sends: sends).events
}

/// Background agents are open work: their rows stay in progress past the turn that started them, and
/// every frame they send keeps that turn (the spec's "An agent's life" and "Claude Code").
@Suite struct ClaudeOpenAgentTests {
  private static let first = "toolu_015sKCn4PL39cMsFcm6hHKj7"
  private static let second = "toolu_01FE3VwFN3RiarcpMYMjBrLh"
  private static let stoppedAgent = "toolu_01JTjyVjAARdFodXgKQmjMux"
  private static let stoppedChild = "toolu_01FYfBZoYinuRXpBDPf1GXj6"

  private func item(_ event: AdapterEvent) -> JSONValue? { event.payload["item"] }
  private func status(_ event: AdapterEvent) -> String? { item(event)?["status"]?.stringValue }
  private func isToolWrite(_ event: AdapterEvent) -> Bool {
    event.kind == .toolStarted || event.kind == .toolCompleted
  }

  @Test func backgroundAgentsStayInProgressPastTheirTurn() throws {
    let run = replayed("subagent-background-parallel")
    let events = run.events
    for (id, title) in [(Self.first, "Count lines then sleep"), (Self.second, "Read file then sleep")] {
      let writes = events.filter { isToolWrite($0) && $0.nativeIds["itemId"] == id }
      #expect(!writes.isEmpty)
      #expect(writes.allSatisfy { item($0)?["agent"]?.boolValue == true })
      #expect(writes.allSatisfy { item($0)?["title"]?.stringValue?.isEmpty == false })
      // The stream's start has no input yet; every write that has it is titled by the description.
      #expect(writes.contains { item($0)?["title"]?.stringValue == title })
      #expect(
        writes.allSatisfy {
          item($0)?["input"] == .null || item($0)?["title"]?.stringValue == title
        })
    }
    let finished = try #require(events.firstIndex { $0.kind == .turnFinished })
    for event in events[..<finished]
    where event.kind == .toolCompleted
      && [Self.first, Self.second].contains(event.nativeIds["itemId"] ?? "")
    {
      #expect(status(event) == "inProgress")
    }
    let result = try #require(
      fixtureFrames("subagent-background-parallel").firstIndex { $0["type"]?.stringValue == "result" })
    let atResult = replayed("subagent-background-parallel", through: result)
    #expect(atResult.tracker.openAgentIds == [Self.first, Self.second])
  }

  @Test func lateChildFramesKeepTheirAgentsTurn() throws {
    let run = replayed("subagent-background-parallel")
    let sent = try #require(sentUuids("subagent-background-parallel").first)
    #expect(sent.hasPrefix("6e7d5ed1"))
    let agents: Set<String> = [Self.first, Self.second]
    let children = run.events.filter { agents.contains(item($0)?["parentNativeItemId"]?.stringValue ?? "") }
    #expect(!children.isEmpty)
    #expect(children.allSatisfy { $0.nativeIds["turnId"] == sent })
    // The child's tool result and the child's last text, both after the first turn's result.
    let result48 = run.byLine[48].filter { $0.kind == .toolCompleted }
    #expect(result48.count == 1)
    #expect(result48.allSatisfy { agents.contains(item($0)?["parentNativeItemId"]?.stringValue ?? "") })
    #expect(result48.allSatisfy { $0.nativeIds["turnId"] == sent })
    let text57 = run.byLine[57].filter { $0.kind == .messageCompleted }
    #expect(text57.count == 1)
    #expect(text57.allSatisfy { item($0)?["parentNativeItemId"]?.stringValue == Self.first })
    #expect(text57.allSatisfy { $0.nativeIds["turnId"] == sent })
  }

  @Test func stoppedAgentsLateFramesKeepParentAndTurn() throws {
    let run = replayed("subagent-background-stopped")
    let sent = try #require(sentUuids("subagent-background-stopped").first)
    let completion = run.byLine[51].filter {
      $0.kind == .toolCompleted && $0.nativeIds["itemId"] == Self.stoppedChild
    }
    #expect(completion.count == 1)
    #expect(completion.first.flatMap { item($0)?["parentNativeItemId"]?.stringValue } == Self.stoppedAgent)
    #expect(completion.first?.nativeIds["turnId"] == sent)
    // The agent's interrupted prompt, a parented user frame with text, is no row.
    #expect(run.byLine[52].isEmpty)
  }

  @Test func aForegroundAgentClosesAtItsResult() throws {
    let run = replayed("subagent-foreground-text")
    let call = "toolu_01WTuTBvGoEjeXbfTbVR1fH3"
    let writes = run.events.filter { isToolWrite($0) && $0.nativeIds["itemId"] == call }
    #expect(!writes.isEmpty)
    #expect(writes.allSatisfy { item($0)?["agent"]?.boolValue == true })
    let closed = try #require(writes.last)
    #expect(closed.kind == .toolCompleted)
    #expect(status(closed) == "completed")
    #expect(run.tracker.openAgentIds.isEmpty)
  }

  /// The nested recording sends no step of the inner agent; one is written here as the recorded
  /// child frames are.
  @Test func aNestedAgentsUsesNameTheOuterAgent() throws {
    let result = try #require(
      fixtureFrames("subagent-nested").firstIndex { $0["type"]?.stringValue == "result" })
    var run = replayed("subagent-nested", through: result - 1)
    let outer = "toolu_01V2samCxZBkbCx6VFGa2Eyk"
    let inner = "toolu_0143oHMtomARXiYqnW9HfcSZ"
    _ = run.tracker.translate(
      ClaudeStream.decodeFrame(
        #"{"type":"assistant","message":{"id":"msg_n1","role":"assistant","content":[{"type":"tool_use","id":"toolu_innerStep","name":"Bash","input":{"command":"ls"}}]},"parent_tool_use_id":"toolu_0143oHMtomARXiYqnW9HfcSZ","session_id":"s1","uuid":"n1"}"#
      ))
    #expect(run.tracker.agent(of: "toolu_innerStep") == outer)
    #expect(run.tracker.agent(of: inner) == outer)
    #expect(run.tracker.agent(of: outer) == nil)
  }

  @Test func aWakeUpResultNamesItsOrigin() throws {
    let results = fixtureLines("subagent-background-parallel").map(ClaudeStream.decodeFrame).filter {
      if case .result = $0 { return true }
      return false
    }
    let kinds = results.map { frame -> String? in
      guard case .result(let result) = frame else { return "not a result" }
      return result.originKind
    }
    #expect(kinds == [nil, "task-notification", "task-notification"])
  }

  // MARK: - How an agent ends

  /// The text of a recorded line's first content block.
  private func text(_ fixture: String, line: Int) -> String? {
    fixtureFrames(fixture)[line]["message"]?["content"]?.arrayValue?.first?["text"]?.stringValue
  }

  /// The close of agent `id`: its `tool.completed` with a final status.
  private func isClose(_ event: AdapterEvent, of id: String) -> Bool {
    event.kind == .toolCompleted && event.nativeIds["itemId"] == id && status(event) != "inProgress"
  }

  @Test func notificationsCloseAgentsWithTheirReport() throws {
    let fixture = "subagent-background-parallel"
    let lines = fixtureLines(fixture)
    let sent = try #require(sentUuids(fixture).first)
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "session-1", generation: 1)
    tracker.beginTurn(uuid: sent)
    var events: [AdapterEvent] = []
    var openCounts: [Int] = []
    for line in lines {
      events += tracker.translate(ClaudeStream.decodeFrame(line))
      if tracker.hasHeldCloses { events += tracker.releaseHeldCloses() }
      if openCounts.last != tracker.openAgentIds.count { openCounts.append(tracker.openAgentIds.count) }
    }
    #expect(openCounts == [0, 1, 2, 1, 0])
    for (id, line) in [(Self.second, 41), (Self.first, 57)] {
      let closes = events.filter { isClose($0, of: id) }
      #expect(closes.count == 1)
      let close = try #require(closes.first)
      #expect(status(close) == "completed")
      #expect(item(close)?["output"]?.stringValue == text(fixture, line: line))
      #expect(item(close)?["output"]?.stringValue?.isEmpty == false)
      #expect(item(close)?["agent"]?.boolValue == true)
      #expect(close.nativeIds["turnId"] == sent)
    }
  }

  @Test func aStoppedNotificationClosesAsStopped() throws {
    let fixture = "subagent-background-stopped"
    let run = replayed(fixture)
    let closes = run.events.filter { isClose($0, of: Self.stoppedAgent) }
    #expect(closes.count == 1)
    #expect(run.byLine[45].contains { isClose($0, of: Self.stoppedAgent) })
    let close = try #require(closes.first)
    #expect(status(close) == "stopped")
    #expect(item(close)?["output"]?.stringValue == text(fixture, line: 40))
    #expect(item(close)?["output"]?.stringValue?.isEmpty == false)
    #expect(run.tracker.openAgentIds.isEmpty)
    #expect(!run.tracker.hasHeldCloses)
  }

  private static let foregroundCall =
    #"{"type":"assistant","message":{"id":"msg_f1","role":"assistant","content":[{"type":"tool_use","id":"toolu_fg","name":"Agent","input":{"description":"Look around","prompt":"Look"}}]},"session_id":"s1","uuid":"f1"}"#

  private func errorResult(_ tracker: inout ClaudeTurnTracker) -> [AdapterEvent] {
    tracker.translate(
      ClaudeStream.decodeFrame(
        #"{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"s1","errors":["boom"]}"#
      ))
  }

  @Test func aForegroundAgentLeftByAStoppedTurnIsClosed() throws {
    for interrupted in [true, false] {
      // The parallel recording through its second launch: two background agents are open.
      var run = replayed("subagent-background-parallel", through: 15)
      #expect(run.tracker.openAgentIds.count == 2)
      _ = run.tracker.translate(ClaudeStream.decodeFrame(Self.foregroundCall))
      if interrupted { run.tracker.markInterruptRequested() }
      let events = errorResult(&run.tracker)
      let close = try #require(events.firstIndex { isClose($0, of: "toolu_fg") })
      let finished = try #require(events.firstIndex { $0.kind == .turnFinished })
      #expect(close < finished)
      #expect(status(events[close]) == (interrupted ? "stopped" : "failed"))
      #expect(item(events[close])?["agent"]?.boolValue == true)
      #expect(events[finished].payload["outcome"]?.stringValue == (interrupted ? "cancelled" : "failed"))
      // The background agents run on.
      #expect(!events.contains { isClose($0, of: Self.first) || isClose($0, of: Self.second) })
      #expect(run.tracker.openAgentIds == [Self.first, Self.second])
    }
  }

  /// The background shell's call (line 5), its task (line 9's `task_started`, line 10's launch note).
  private static let shell = "toolu_01JgSNVtZKkDfzPyKJSA6v6V"
  private static let shellTask = "bc5319n5a"

  /// Open work counted by kind, by the call's tool: a background shell is a command from its launch note
  /// (line 10) to its notification; background agents are agents.
  @Test func openWorkCountsShellsAsCommandsAndTheRestAsAgents() throws {
    let launched = replayed("background-shell-wake", through: 10).tracker
    #expect(launched.openWorkCounts.agents == 0)
    #expect(launched.openWorkCounts.commands == 1)
    let ended = replayed("background-shell-wake", through: 18).tracker
    #expect(ended.openWorkCounts.agents == 0)
    #expect(ended.openWorkCounts.commands == 1)
    #expect(replayed("background-shell-wake").tracker.openWorkCounts.commands == 0)
    // Two background agents (line 30).
    let parallel = replayed("subagent-background-parallel", through: 30).tracker
    #expect(parallel.openWorkCounts.agents == 2)
    #expect(parallel.openWorkCounts.commands == 0)
  }

  /// A shell command run in the background is open work, as an agent is (D-295): its row is marked
  /// `background`, stays in progress past its launch note and its turn, and closes at its notification,
  /// held (line 21) for the wake-up turn it begins (line 24), under the turn that started it.
  @Test func aBackgroundShellIsOpenWorkUntilItsNotification() throws {
    let run = replayed("background-shell-wake")
    let sent = try #require(sentUuids("background-shell-wake").first)
    #expect(!run.events.contains { item($0)?["agent"]?.boolValue == true })
    let started = try #require(
      run.byLine[5].first { $0.kind == .toolStarted && $0.nativeIds["itemId"] == Self.shell })
    #expect(item(started)?["background"]?.boolValue == true)
    // Its launch note closes nothing, and it is still open when its turn ends.
    #expect(!run.byLine[10].contains { $0.kind == .toolCompleted })
    let atEnd = replayed("background-shell-wake", through: 18).tracker
    #expect(atEnd.openAgentIds == [Self.shell])
    #expect(atEnd.openShellTasks == [Self.shellTask])
    // The empty task list (line 19) only marks it; the notification's close is held for the wake-up.
    #expect(run.byLine[19].isEmpty)
    #expect(run.byLine[21].isEmpty)
    let wake = run.byLine[24]
    #expect(wake.first.map { $0.kind == .turnAcknowledged } == true)
    let close = try #require(wake.first { isClose($0, of: Self.shell) })
    #expect(status(close) == "completed")
    #expect(item(close)?["background"]?.boolValue == true)
    #expect(item(close)?["output"]?.stringValue?.hasPrefix("Background command") == true)
    #expect(close.nativeIds["turnId"] == sent)
    #expect(run.tracker.openAgentIds.isEmpty)
    #expect(run.events.filter { isClose($0, of: Self.shell) }.count == 1)
  }

  /// A background shell that failed to start (its result an error) never opens: it closes failed.
  @Test func aBackgroundShellThatFailsToStartClosesAtOnce() throws {
    var run = replayed("background-shell-wake", through: 9)
    let lines = fixtureLines("background-shell-wake")
    var note = try #require(try JSONSerialization.jsonObject(with: Data(lines[10].utf8)) as? [String: Any])
    var message = try #require(note["message"] as? [String: Any])
    var blocks = try #require(message["content"] as? [[String: Any]])
    blocks[0]["is_error"] = true
    message["content"] = blocks
    note["message"] = message
    let line = String(decoding: try JSONSerialization.data(withJSONObject: note), as: UTF8.self)
    let events = run.tracker.translate(ClaudeStream.decodeFrame(line))
    let close = try #require(
      events.first { $0.kind == .toolCompleted && $0.nativeIds["itemId"] == Self.shell })
    #expect(status(close) == "failed")
    #expect(run.tracker.openAgentIds.isEmpty)
  }

  @Test func aMissedNotificationClosesAtTheNextLiveTaskFrame() throws {
    let fixture = "subagent-background-parallel"
    let sent = try #require(sentUuids(fixture).first)
    let lines = fixtureLines(fixture)
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "session-1", generation: 1)
    tracker.beginTurn(uuid: sent)
    var byLine: [Int: [AdapterEvent]] = [:]
    for (index, line) in lines.enumerated() where index != 44 {
      byLine[index] = tracker.translate(ClaudeStream.decodeFrame(line))
    }
    let closedAt = byLine.keys.sorted().filter { line in
      byLine[line]!.contains { isClose($0, of: Self.second) }
    }
    // Absent from line 42's task list, with no notification, it is closed at the next live-task frame
    // or result: the wake-up turn's result at line 56 comes before line 58's task list.
    #expect(closedAt == [56])
    let close = try #require(byLine[56]?.first { isClose($0, of: Self.second) })
    #expect(status(close) == "completed")
    #expect(item(close)?["output"]?.stringValue == text(fixture, line: 41))
    #expect(close.nativeIds["turnId"] == sent)
    #expect(tracker.openAgentIds.isEmpty)
  }

  @Test func aCompletedCloseIsHeldUntilTheNextTurnBegins() throws {
    let run = replayed("subagent-background-parallel", through: 44)
    #expect(!run.byLine[44].contains { isClose($0, of: Self.second) })
    #expect(run.tracker.hasHeldCloses)
    #expect(run.tracker.openAgentIds == [Self.first])
    let full = replayed("subagent-background-parallel")
    let closedAt = full.byLine.indices.filter { line in
      full.byLine[line].contains { isClose($0, of: Self.second) }
    }
    #expect(closedAt == [49])
    // The first agent's close, held at line 60, goes out with the next turn's first frame (line 63).
    #expect(full.byLine.indices.filter { full.byLine[$0].contains { isClose($0, of: Self.first) } } == [63])
    // That frame begins a runtime turn: its acknowledgement, the held `init`, then the held close.
    for (line, id) in [(49, Self.second), (63, Self.first)] {
      let events = Array(full.byLine[line].prefix(3))
      #expect(events.count == 3)
      guard events.count == 3 else { continue }
      #expect(events[0].kind == .turnAcknowledged && events[0].payload["origin"]?.stringValue == "runtime")
      #expect(events[1].kind == .turnStateChanged && events[1].payload["nativeStatus"]?.stringValue == "init")
      #expect(events[1].nativeIds["turnId"] == events[0].nativeIds["turnId"])
      #expect(isClose(events[2], of: id))
    }
    // A stopped close is never held.
    let stopped = replayed("subagent-background-stopped", through: 45)
    #expect(stopped.byLine[45].contains { isClose($0, of: Self.stoppedAgent) })
    #expect(!stopped.tracker.hasHeldCloses)
  }

  /// The wake-up's `init` (line 45) comes right after the notification (line 44), and its first frame
  /// (line 49) after the API's time to first byte: from the `init` on, the hold lasts until that frame.
  @Test func anInitWhileClosesAreHeldExtendsTheHold() throws {
    let lines = fixtureLines("subagent-background-parallel")
    var run = replayed("subagent-background-parallel", through: 44)
    #expect(run.tracker.hasHeldCloses)
    #expect(!run.tracker.holdExtended)
    #expect(run.tracker.translate(ClaudeStream.decodeFrame(lines[45])).isEmpty)
    #expect(run.tracker.holdExtended)
    for line in lines[46...48] {
      let events = run.tracker.translate(ClaudeStream.decodeFrame(line))
      #expect(!events.contains { isClose($0, of: Self.second) })
    }
    #expect(run.tracker.holdExtended)
    let events = run.tracker.translate(ClaudeStream.decodeFrame(lines[49]))
    let ack = try #require(events.firstIndex { $0.kind == .turnAcknowledged })
    let close = try #require(events.firstIndex { isClose($0, of: Self.second) })
    #expect(ack < close)
    #expect(events[ack].payload["origin"]?.stringValue == "runtime")
    #expect(!run.tracker.hasHeldCloses)
    #expect(!run.tracker.holdExtended)
  }

  /// A live-task list from the parallel recording: `tasks` are its agents' task ids.
  private static func taskList(_ tasks: [String]) -> ClaudeStream.Frame {
    let entries = tasks.map { #"{"task_id":"\#($0)","task_type":"local_agent","description":"agent"}"# }
    return ClaudeStream.decodeFrame(
      #"{"type":"system","subtype":"background_tasks_changed","tasks":[\#(entries.joined(separator: ","))],"session_id":"s1"}"#
    )
  }

  private static let firstTask = "a03e211a9c6e08bfb"
  private static let secondTask = "a5c5285229561efed"

  /// Line 42's list leaves the second agent out; a later list that names it again keeps it open.
  @Test func anAgentListedAgainStaysOpen() throws {
    var run = replayed("subagent-background-parallel", through: 42)
    #expect(run.tracker.openAgentIds == [Self.first, Self.second])
    for _ in 0..<2 {
      let events = run.tracker.translate(Self.taskList([Self.firstTask, Self.secondTask]))
      #expect(!events.contains { isClose($0, of: Self.second) })
      #expect(run.tracker.openAgentIds == [Self.first, Self.second])
    }
    // Left out again, it closes at the next list.
    _ = run.tracker.translate(Self.taskList([Self.firstTask]))
    let events = run.tracker.translate(Self.taskList([Self.firstTask]))
    #expect(events.contains { isClose($0, of: Self.second) })
    #expect(run.tracker.openAgentIds == [Self.first])
  }

  /// A missing agent closed at the result of a turn the owner stopped was stopped, not completed.
  @Test func aMissingAgentClosedAfterAStopIsStopped() throws {
    var run = replayed("subagent-background-parallel", through: 15)
    #expect(run.tracker.openAgentIds == [Self.first, Self.second])
    _ = run.tracker.translate(Self.taskList([Self.firstTask]))
    run.tracker.markInterruptRequested()
    let events = errorResult(&run.tracker)
    let close = try #require(events.first { isClose($0, of: Self.second) })
    #expect(status(close) == "stopped")
    #expect(run.tracker.openAgentIds == [Self.first])
  }

  /// An agent closed `stopped` by the adapter (its notification never came in time) stays closed: a
  /// notification arriving afterwards emits nothing.
  @Test func aLateNotificationForAClosedAgentEmitsNothing() throws {
    let lines = fixtureLines("subagent-background-stopped")
    var run = replayed("subagent-background-stopped", through: 42)
    #expect(run.tracker.openAgentIds == [Self.stoppedAgent])
    let closes = run.tracker.closeOpenAgents(status: "stopped")
    #expect(closes.filter { isClose($0, of: Self.stoppedAgent) }.count == 1)
    #expect(run.tracker.translate(ClaudeStream.decodeFrame(lines[45])).isEmpty)
    #expect(run.tracker.openAgentIds.isEmpty)
  }

  @Test func aCloseDuringARunningTurnIsNotHeld() throws {
    var run = replayed("subagent-background-parallel", through: 15)
    let events = run.tracker.translate(
      ClaudeStream.decodeFrame(
        #"{"type":"system","subtype":"task_notification","task_id":"a5c5285229561efed","tool_use_id":"toolu_01FE3VwFN3RiarcpMYMjBrLh","status":"completed","summary":"Done.","session_id":"s1"}"#
      ))
    let close = try #require(events.first { isClose($0, of: Self.second) })
    #expect(status(close) == "completed")
    #expect(item(close)?["output"]?.stringValue == "Done.")
    #expect(!run.tracker.hasHeldCloses)
    #expect(run.tracker.openAgentIds == [Self.first])
  }

  @Test func exitClosesOpenAgentsAsStopped() throws {
    var run = replayed("subagent-background-parallel", through: 30)
    #expect(run.tracker.openAgentIds == [Self.first, Self.second])
    let events = run.tracker.processExited(status: "1")
    let connection = try #require(events.firstIndex { $0.kind == .connectionChanged })
    for id in [Self.first, Self.second] {
      let close = try #require(events.firstIndex { isClose($0, of: id) })
      #expect(close < connection)
      #expect(status(events[close]) == "stopped")
    }
    #expect(run.tracker.openAgentIds.isEmpty)
  }
}
