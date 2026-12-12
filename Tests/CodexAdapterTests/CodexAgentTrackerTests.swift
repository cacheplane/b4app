import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

private func fixture(_ name: String) throws -> [RpcMessage] {
  let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures/\(name).jsonl")
  return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
    let value = try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8))
    return try #require(JSONRPC.classify(value))
  }
}

private func rpc(_ text: String) throws -> RpcMessage {
  try #require(JSONRPC.classify(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))))
}

/// Feeds every line and returns the events of each (1-based line numbers: index + 1).
private func run(_ name: String, tracker: inout CodexAgentTracker) throws -> [[AdapterEvent]] {
  try fixture(name).map { tracker.process($0, connectionId: "c", generation: 1) }
}

private let child = "01a1f55c-50fd-79d2-ba0a-733d13b50743"
private let root = "01a1f55c-3975-74b2-8427-9024d77bbc8e"
private let rootTurn = "01a1f55c-3d4d-7f61-9492-75bb0b510a9b"
private let childTurn = "01a1f55c-518d-7c00-8ab8-1b47ee46ccf0"

private func startActivity(
  thread: String = root, turn: String = "rt", agent: String = "ch"
) throws
  -> RpcMessage
{
  try rpc(
    """
    {"method":"item/started","params":{"item":{"type":"subAgentActivity","id":"a1","kind":"started","agentThreadId":"\(agent)","agentPath":"/root/worker"},"threadId":"\(thread)","turnId":"\(turn)"}}
    """)
}

private func endActivity(agent: String = "ch") throws -> RpcMessage {
  try rpc(
    """
    {"method":"item/completed","params":{"item":{"type":"subAgentActivity","id":"a2","kind":"completed","agentThreadId":"\(agent)","agentPath":"/root/worker"},"threadId":"p1","turnId":"rt"}}
    """)
}

private func childTurnStarted(agent: String = "ch") throws -> RpcMessage {
  try rpc(
    """
    {"method":"turn/started","params":{"threadId":"\(agent)","turn":{"id":"ct","rootTurnId":"rt","status":"inProgress"}}}
    """)
}

private func childTurnCompleted(_ status: String) throws -> RpcMessage {
  try rpc(
    """
    {"method":"turn/completed","params":{"threadId":"ch","turn":{"id":"ct","rootTurnId":"rt","status":"\(status)","error":null}}}
    """)
}

@Suite struct CodexAgentTrackerTests {
  @Test func notAwaitedAgentOutlivesItsTurn() throws {
    var tracker = CodexAgentTracker()
    let lines = try run("subagent-not-awaited", tracker: &tracker)
    let agentId = "agent:\(child)"
    #expect(lines[5].count == 1)
    let started = try #require(lines[5].first)
    #expect(started.kind == .toolStarted)
    #expect(started.nativeIds["itemId"] == agentId)
    #expect(started.nativeIds["threadId"] == root)
    #expect(started.nativeIds["turnId"] == rootTurn)
    let item = try #require(started.payload["item"])
    #expect(item["type"]?.stringValue == "subAgent")
    #expect(item["agent"]?.boolValue == true)
    #expect(item["title"]?.stringValue == "read_swift")
    #expect(item["status"]?.stringValue == "inProgress")
    #expect(lines[6].isEmpty)
    for line in [8, 9, 10, 21, 22] { #expect(lines[line - 1].isEmpty, "line \(line)") }
    #expect(lines[13].map(\.kind) == [.turnFinished])
    for line in 15...20 {
      #expect(lines[line - 1].count == 1, "line \(line)")
      for event in lines[line - 1] {
        #expect(event.nativeIds["threadId"] == root)
        #expect(event.nativeIds["turnId"] == rootTurn)
        #expect(event.payload["item"]?["parentNativeItemId"]?.stringValue == agentId)
      }
    }
    #expect(lines[14].count == 1 && lines[19].count == 1)
    #expect(lines[22].isEmpty)
    let done = try #require(lines[23].first)
    #expect(lines[23].count == 1)
    #expect(done.kind == .toolCompleted)
    #expect(done.nativeIds["itemId"] == agentId)
    #expect(done.payload["item"]?["status"]?.stringValue == "completed")
    #expect(
      done.payload["item"]?["output"]?.stringValue == "`a.swift` contains `let a = 1` followed by a newline.")
    #expect(tracker.closedByLastMessage == [child])
  }

  @Test func awaitedAgentClosesBeforeTheTurnEnds() throws {
    var tracker = CodexAgentTracker()
    let lines = try run("subagent-run", tracker: &tracker)
    #expect(lines[24].map(\.kind) == [.toolCompleted])
    #expect(lines[24].first?.payload["item"]?["type"]?.stringValue == "subAgent")
    #expect(lines[29].map(\.kind) == [.turnFinished])
    for line in [13, 26] {
      let event = try #require(lines[line - 1].first)
      #expect(event.payload["item"]?["type"]?.stringValue == "collabAgentToolCall")
      #expect(event.payload["item"]?["agent"] == nil)
    }
  }

  @Test func aChildInterruptedClosesTheAgentStoppedOnce() throws {
    var tracker = CodexAgentTracker()
    _ = tracker.process(try startActivity(turn: "rt", agent: "ch"), connectionId: "c", generation: 1)
    _ = tracker.process(try childTurnStarted(), connectionId: "c", generation: 1)
    let stopped = tracker.process(try childTurnCompleted("interrupted"), connectionId: "c", generation: 1)
    #expect(stopped.map(\.kind) == [.toolCompleted])
    #expect(stopped.first?.payload["item"]?["status"]?.stringValue == "stopped")
    #expect(tracker.closedByLastMessage == ["ch"])
    #expect(tracker.process(try endActivity(), connectionId: "c", generation: 1).isEmpty)
    #expect(tracker.closedByLastMessage == [])

    var other = CodexAgentTracker()
    _ = other.process(try startActivity(), connectionId: "c", generation: 1)
    _ = other.process(try childTurnStarted(), connectionId: "c", generation: 1)
    let failed = other.process(try childTurnCompleted("failed"), connectionId: "c", generation: 1)
    #expect(failed.first?.payload["item"]?["status"]?.stringValue == "failed")
  }

  @Test func aChildWithNoStartedActivityIsDropped() throws {
    var tracker = CodexAgentTracker()
    let turn = try rpc(
      """
      {"method":"turn/started","params":{"threadId":"x","turn":{"id":"xt","rootTurnId":"elsewhere","status":"inProgress"}}}
      """)
    let item = try rpc(
      """
      {"method":"item/started","params":{"item":{"type":"agentMessage","id":"m","text":""},"threadId":"x","turnId":"xt"}}
      """)
    let request = try rpc(
      """
      {"id":7,"method":"item/commandExecution/requestApproval","params":{"threadId":"x","turnId":"xt","itemId":"i","command":"ls"}}
      """)
    #expect(tracker.process(turn, connectionId: "c", generation: 1).isEmpty)
    #expect(tracker.process(item, connectionId: "c", generation: 1).isEmpty)
    #expect(tracker.process(request, connectionId: "c", generation: 1).isEmpty)
  }

  @Test func aChildRequestIsReaddressed() throws {
    var tracker = CodexAgentTracker()
    _ = tracker.process(try startActivity(thread: "p1", turn: "rt"), connectionId: "c", generation: 1)
    _ = tracker.process(try childTurnStarted(), connectionId: "c", generation: 1)
    let request = try rpc(
      """
      {"id":9,"method":"item/commandExecution/requestApproval","params":{"threadId":"ch","turnId":"ct","itemId":"i","command":"ls"}}
      """)
    let opened = tracker.process(request, connectionId: "c", generation: 1)
    #expect(opened.map(\.kind) == [.runtimeRequestOpened])
    #expect(opened.first?.nativeIds["threadId"] == "p1")
    #expect(opened.first?.nativeIds["turnId"] == "rt")
    #expect(opened.first?.nativeIds["requestId"] == "9")
    #expect(tracker.pendingRequests(ofAgent: "ch") == ["9"])
    let resolved = tracker.process(
      try rpc(#"{"method":"serverRequest/resolved","params":{"threadId":"ch","requestId":9}}"#),
      connectionId: "c", generation: 1)
    #expect(resolved.map(\.kind) == [.runtimeRequestResolved])
    #expect(resolved.first?.nativeIds["threadId"] == "p1")
    #expect(tracker.pendingRequests(ofAgent: "ch").isEmpty)
  }

  @Test func unsentTurnStartedIsRuntime() throws {
    func started(_ id: String) throws -> RpcMessage {
      try rpc(
        """
        {"method":"turn/started","params":{"threadId":"t","turn":{"id":"\(id)","rootTurnId":"\(id)","status":"inProgress"}}}
        """)
    }
    var tracker = CodexAgentTracker()
    let first = tracker.process(try started("a"), connectionId: "c", generation: 1)
    #expect(first.first?.payload["origin"]?.stringValue == "runtime")
    tracker.noteSend(threadId: "t")
    #expect(
      tracker.process(try started("b"), connectionId: "c", generation: 1).first?.payload["origin"] == nil)
    #expect(
      tracker.process(try started("c"), connectionId: "c", generation: 1).first?.payload["origin"]?
        .stringValue == "runtime")
    tracker.noteSend(threadId: "t")
    tracker.sendFailed(threadId: "t")
    #expect(
      tracker.process(try started("d"), connectionId: "c", generation: 1).first?.payload["origin"]?
        .stringValue == "runtime")
    _ = tracker.process(try startActivity(thread: "t", turn: "d"), connectionId: "c", generation: 1)
    #expect(tracker.process(try childTurnStarted(), connectionId: "c", generation: 1).isEmpty)
  }

  @Test func openChildTurnsListsOnlyOpenAgents() throws {
    var tracker = CodexAgentTracker()
    let messages = try fixture("subagent-not-awaited")
    for message in messages.prefix(10) { _ = tracker.process(message, connectionId: "c", generation: 1) }
    let open = tracker.openChildTurns(parentThreadId: root)
    #expect(open.map(\.threadId) == [child])
    #expect(open.map(\.turnId) == [childTurn])
    for message in messages.dropFirst(10) { _ = tracker.process(message, connectionId: "c", generation: 1) }
    #expect(tracker.openChildTurns(parentThreadId: root).isEmpty)
  }

  /// A sub-agent's running command shows its output too: the delta reaches the parent's thread and turn,
  /// keyed by the child's item, whose started and completed events are re-addressed the same way.
  @Test func aChildCommandsOutputIsReaddressed() throws {
    var tracker = CodexAgentTracker()
    _ = tracker.process(try startActivity(thread: "p1", turn: "rt"), connectionId: "c", generation: 1)
    _ = tracker.process(try childTurnStarted(), connectionId: "c", generation: 1)
    let delta = try rpc(
      """
      {"method":"item/commandExecution/outputDelta","params":{"threadId":"ch","turnId":"ct","itemId":"cmd","delta":"tick\\n"}}
      """)
    let events = tracker.process(delta, connectionId: "c", generation: 1)
    #expect(events.map(\.kind) == [.toolOutputDelta])
    #expect(events.first?.nativeIds == ["threadId": "p1", "turnId": "rt", "itemId": "cmd"])
    #expect(events.first?.payload["delta"]?.stringValue == "tick\n")
    _ = tracker.process(try childTurnCompleted("interrupted"), connectionId: "c", generation: 1)
    #expect(tracker.process(delta, connectionId: "c", generation: 1).isEmpty)
  }

  @Test func afterResetAChildItemIsNotReaddressed() throws {
    var tracker = CodexAgentTracker()
    _ = tracker.process(try startActivity(thread: "p1", turn: "rt"), connectionId: "c", generation: 1)
    tracker.reset()
    let item = try rpc(
      """
      {"method":"item/started","params":{"item":{"type":"agentMessage","id":"m","text":""},"threadId":"ch","turnId":"ct"}}
      """)
    let events = tracker.process(item, connectionId: "c", generation: 1)
    #expect(events.count == 1)
    #expect(events.first?.nativeIds["threadId"] == "ch")
    #expect(events.first?.payload["item"]?["parentNativeItemId"] == nil)
    #expect(tracker.openChildTurns(parentThreadId: "p1").isEmpty)
  }

  @Test func anAgentsOwnActivityIsDropped() throws {
    var tracker = CodexAgentTracker()
    _ = tracker.process(try startActivity(thread: "p1", turn: "rt"), connectionId: "c", generation: 1)
    let grandchild = try startActivity(thread: "ch", turn: "ct", agent: "gc")
    #expect(tracker.process(grandchild, connectionId: "c", generation: 1).isEmpty)
    #expect(tracker.openChildTurns(parentThreadId: "ch").isEmpty)
    _ = tracker.process(try childTurnCompleted("interrupted"), connectionId: "c", generation: 1)
    #expect(tracker.process(grandchild, connectionId: "c", generation: 1).isEmpty)
  }

  @Test func theRootTurnIsTheChildsRootTurnId() throws {
    var tracker = CodexAgentTracker()
    _ = tracker.process(try startActivity(thread: "p1", turn: "late"), connectionId: "c", generation: 1)
    _ = tracker.process(try childTurnStarted(), connectionId: "c", generation: 1)  // rootTurnId "rt"
    let item = try rpc(
      """
      {"method":"item/started","params":{"item":{"type":"agentMessage","id":"m","text":""},"threadId":"ch","turnId":"ct"}}
      """)
    #expect(tracker.process(item, connectionId: "c", generation: 1).first?.nativeIds["turnId"] == "rt")
    let closed = tracker.process(try childTurnCompleted("failed"), connectionId: "c", generation: 1)
    #expect(closed.first?.nativeIds["turnId"] == "rt")
  }

  @Test func aChildTurnBeforeItsStartedActivityIsAdopted() throws {
    var tracker = CodexAgentTracker()
    #expect(tracker.process(try childTurnStarted(), connectionId: "c", generation: 1).isEmpty)
    _ = tracker.process(try startActivity(thread: "p1", turn: "late"), connectionId: "c", generation: 1)
    #expect(tracker.openChildTurns(parentThreadId: "p1").map(\.turnId) == ["ct"])
    let item = try rpc(
      """
      {"method":"item/started","params":{"item":{"type":"agentMessage","id":"m","text":""},"threadId":"ch","turnId":"ct"}}
      """)
    let events = tracker.process(item, connectionId: "c", generation: 1)
    #expect(events.first?.nativeIds["threadId"] == "p1")
    #expect(events.first?.nativeIds["turnId"] == "rt")
    let request = try rpc(
      """
      {"id":4,"method":"item/commandExecution/requestApproval","params":{"threadId":"ch","turnId":"ct","itemId":"i","command":"ls"}}
      """)
    let opened = tracker.process(request, connectionId: "c", generation: 1)
    #expect(opened.first?.nativeIds["threadId"] == "p1")
    #expect(tracker.pendingRequests(ofAgent: "ch") == ["4"])
    #expect(tracker.parentThreadId(ofAgent: "ch") == "p1")
    #expect(tracker.parentThreadId(ofAgent: "other") == nil)
  }

  @Test func anAgentStartedOnlyAtItsCompletedItemStarts() throws {
    var tracker = CodexAgentTracker()
    let message = try rpc(
      """
      {"method":"item/completed","params":{"item":{"type":"subAgentActivity","id":"a1","kind":"started","agentThreadId":"ch","agentPath":"/root/worker"},"threadId":"p1","turnId":"rt"}}
      """)
    let events = tracker.process(message, connectionId: "c", generation: 1)
    #expect(events.map(\.kind) == [.toolStarted])
    #expect(events.first?.nativeIds["itemId"] == "agent:ch")
  }

  @Test func aChildTurnCompletedGivesNothingAndEndsItsTurn() throws {
    var tracker = CodexAgentTracker()
    _ = tracker.process(try startActivity(thread: "p1", turn: "rt"), connectionId: "c", generation: 1)
    _ = tracker.process(try childTurnStarted(), connectionId: "c", generation: 1)
    #expect(tracker.openChildTurns(parentThreadId: "p1").count == 1)
    #expect(tracker.process(try childTurnCompleted("completed"), connectionId: "c", generation: 1).isEmpty)
    #expect(tracker.openChildTurns(parentThreadId: "p1").isEmpty)
    #expect(
      tracker.process(try endActivity(), connectionId: "c", generation: 1).map(\.kind) == [.toolCompleted])
  }

  @Test func aKeptSendLeavesTheNextTurnStartedUnmarked() throws {
    // A send that timed out is not given back: its late `turn/started` is the owner's, no origin.
    var tracker = CodexAgentTracker()
    tracker.noteSend(threadId: "t")
    let late = try rpc(
      """
      {"method":"turn/started","params":{"threadId":"t","turn":{"id":"a","rootTurnId":"a","status":"inProgress"}}}
      """)
    #expect(tracker.process(late, connectionId: "c", generation: 1).first?.payload["origin"] == nil)
  }

  @Test func stopUnreachableClosesOpenAgentsWithNoTurn() throws {
    var tracker = CodexAgentTracker()
    _ = tracker.process(try startActivity(), connectionId: "c", generation: 1)
    _ = tracker.process(try childTurnStarted(), connectionId: "c", generation: 1)
    // The child's turn finished `completed`; its `completed` activity has not come.
    _ = tracker.process(try childTurnCompleted("completed"), connectionId: "c", generation: 1)
    #expect(tracker.openChildTurns(parentThreadId: root).isEmpty)
    _ = tracker.process(try startActivity(agent: "other"), connectionId: "c", generation: 1)
    #expect(tracker.stopUnreachable(parentThreadId: "elsewhere", connectionId: "c", generation: 1).isEmpty)

    let events = tracker.stopUnreachable(parentThreadId: root, connectionId: "c", generation: 1)
    #expect(events.count == 2)
    #expect(events.allSatisfy { $0.kind == .toolCompleted })
    #expect(events.allSatisfy { $0.payload["item"]?["status"]?.stringValue == "stopped" })
    #expect(Set(tracker.closedByLastMessage) == ["ch", "other"])
    // Closed once: the late `completed` activity and a second stop add nothing.
    #expect(tracker.process(try endActivity(), connectionId: "c", generation: 1).isEmpty)
    #expect(tracker.stopUnreachable(parentThreadId: root, connectionId: "c", generation: 1).isEmpty)
  }

  @Test func aSteerIsNotAPendingSend() throws {
    // The steer recording as Codex sent it (the steer's own answer left out): the sent turn takes the one
    // pending send, the steered message's echo takes nothing, and a later turn nobody sent is runtime.
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/steer-mid-turn.jsonl")
    let messages = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap {
      JSONRPC.classify(try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)))
    }
    var tracker = CodexAgentTracker()
    tracker.noteSend(threadId: "01a2635c-0263-7ce1-84c1-26af77fc250c")
    let events = messages.flatMap { tracker.process($0, connectionId: "c", generation: 1) }
    let acknowledged = events.filter { $0.kind == .turnAcknowledged }
    #expect(acknowledged.count == 1)
    #expect(acknowledged.first?.payload["origin"] == nil)
    #expect(acknowledged.first?.payload["userItemId"] == nil)
    let later = try rpc(
      """
      {"method":"turn/started","params":{"threadId":"01a2635c-0263-7ce1-84c1-26af77fc250c","turn":{"id":"z","rootTurnId":"z","status":"inProgress"}}}
      """)
    #expect(
      tracker.process(later, connectionId: "c", generation: 1).first?.payload["origin"]?.stringValue
        == "runtime")
  }

  @Test func pendingSendsAreTakenInOrderAndNameTheirItem() throws {
    func started(_ id: String) throws -> RpcMessage {
      try rpc(
        """
        {"method":"turn/started","params":{"threadId":"t","turn":{"id":"\(id)","rootTurnId":"\(id)","status":"inProgress"}}}
        """)
    }
    var tracker = CodexAgentTracker()
    tracker.noteSend(threadId: "t")
    tracker.noteSend(threadId: "t", itemId: "item-1")
    let first = try #require(tracker.process(try started("a"), connectionId: "c", generation: 1).first)
    #expect(first.payload["origin"] == nil)
    #expect(first.payload["userItemId"] == nil)
    let second = try #require(tracker.process(try started("b"), connectionId: "c", generation: 1).first)
    #expect(second.payload["origin"] == nil)
    #expect(second.payload["userItemId"]?.stringValue == "item-1")
    // A failed fallback gives back its own entry, not another's.
    tracker.noteSend(threadId: "t")
    tracker.noteSend(threadId: "t", itemId: "item-2")
    tracker.sendFailed(threadId: "t", itemId: "item-2")
    let third = try #require(tracker.process(try started("c"), connectionId: "c", generation: 1).first)
    #expect(third.payload["userItemId"] == nil)
    #expect(third.payload["origin"] == nil)
    #expect(
      tracker.process(try started("d"), connectionId: "c", generation: 1).first?.payload["origin"]?
        .stringValue
        == "runtime")
  }
}
