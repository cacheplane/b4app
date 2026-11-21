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
}
