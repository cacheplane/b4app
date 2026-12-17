import Foundation
import WorkspaceProtocol

/// Sits in front of `CodexEventTranslator` and gives Codex's sub-agents their one-row shape (design
/// 2026-11-19, "Codex" and "An agent's life"). A sub-agent is a thread of its own, named by a `started`
/// `subAgentActivity` item on its parent and ended by a `completed` one; this tracker turns the pair into
/// one `subAgent` item (`agent: true`) on the parent's turn, re-addresses the child's items and requests
/// to the parent thread and the root turn under that item, and drops the child's other traffic. It also
/// marks a `turn/started` the owner did not send as `origin: "runtime"`.
public struct CodexAgentTracker: Sendable {
  private struct Child: Sendable {
    var parentThreadId: String
    var rootTurnId: String
    var currentTurnId: String?
    var title: String
    var agentPath: String?
    var lastMessage: String?
    var pending: [String] = []
    var closed = false
  }

  private var children: [String: Child] = [:]
  /// Threads that turned out to be a child (their turn names a root turn that is not their own) with no
  /// `started` activity seen: everything on them is dropped.
  private var foreign: [String: (turnId: String, rootTurnId: String)] = [:]
  /// Each thread's sends not yet answered by a `turn/started`, oldest first: nil for an ordinary send, the
  /// app's item id for a message sent during a turn that ended first (`turn/steer`'s fallback). A steer
  /// that joins the running turn is never one of them.
  private var pendingSends: [String: [String?]] = [:]
  /// Agent messages started and not completed, completed `abandoned` at their turn's end.
  private var messages = CodexOpenMessages()
  public private(set) var closedByLastMessage: [String] = []

  private static let log = CodexLog.logger("codex.agents")

  public init() {}

  public mutating func reset() {
    children = [:]
    foreign = [:]
    pendingSends = [:]
    messages = CodexOpenMessages()
    closedByLastMessage = []
  }

  public mutating func noteSend(threadId: String, itemId: String? = nil) {
    pendingSends[threadId, default: []].append(itemId)
  }

  /// Gives back the oldest pending send naming `itemId` (nil: an ordinary send).
  public mutating func sendFailed(threadId: String, itemId: String? = nil) {
    guard var queue = pendingSends[threadId], let index = queue.firstIndex(where: { $0 == itemId }) else {
      return
    }
    queue.remove(at: index)
    pendingSends[threadId] = queue.isEmpty ? nil : queue
  }

  public func openChildTurns(parentThreadId: String) -> [(threadId: String, turnId: String)] {
    children.compactMap { id, child in
      guard !child.closed, child.parentThreadId == parentThreadId, let turn = child.currentTurnId else {
        return nil
      }
      return (threadId: id, turnId: turn)
    }.sorted { $0.threadId < $1.threadId }
  }

  /// Closes `stopped` every open agent under this thread with no turn to interrupt (its child turn
  /// finished `completed` and the `completed` activity has not come, or it was adopted without a turn),
  /// so Stop never leaves it working. The returned events are its ends; `closedByLastMessage` names them.
  public mutating func stopUnreachable(
    parentThreadId: String, connectionId: String, generation: Int
  ) -> [AdapterEvent] {
    let ids = children.filter { _, child in
      !child.closed && child.parentThreadId == parentThreadId && child.currentTurnId == nil
    }.keys.sorted()
    var events: [AdapterEvent] = []
    for id in ids {
      events += close(id, status: "stopped", connectionId: connectionId, generation: generation)
    }
    closedByLastMessage = ids
    return events
  }

  public func pendingRequests(ofAgent agentThreadId: String) -> [String] {
    children[agentThreadId]?.pending ?? []
  }

  /// The thread an agent runs under; its requests and items are drawn on it.
  public func parentThreadId(ofAgent agentThreadId: String) -> String? {
    children[agentThreadId]?.parentThreadId
  }

  public static func nativeItemId(agent threadId: String) -> String { "agent:\(threadId)" }

  /// A sub-agent's thread: a child, closed or open, or a foreign thread. Its work is its agent's.
  public func isAgentThread(_ threadId: String) -> Bool {
    children[threadId] != nil || foreign[threadId] != nil
  }

  // MARK: - Processing

  public mutating func process(
    _ message: RpcMessage, connectionId: String, generation: Int
  )
    -> [AdapterEvent]
  {
    closedByLastMessage = []
    switch message {
    case .request(let id, _, let params):
      return request(message, id: id, params: params, connectionId: connectionId, generation: generation)
    case .notification(let method, let params):
      return notification(
        message, method: method, params: params, connectionId: connectionId, generation: generation)
    default:
      return CodexEventTranslator.translate(message, connectionId: connectionId, generation: generation)
    }
  }

  private mutating func request(
    _ message: RpcMessage, id: RpcId, params: JSONValue, connectionId: String, generation: Int
  ) -> [AdapterEvent] {
    var events = CodexEventTranslator.translate(message, connectionId: connectionId, generation: generation)
    guard let threadId = params["threadId"]?.stringValue ?? params["conversationId"]?.stringValue else {
      return events
    }
    if foreign[threadId] != nil { return dropped(threadId, "request on a thread with no started activity") }
    guard var child = children[threadId] else { return events }
    if child.closed { return dropped(threadId, "request on a closed agent") }
    let requestId = CodexEventTranslator.requestIdString(id)
    child.pending.append(requestId)
    children[threadId] = child
    for index in events.indices { readdress(&events[index], child) }
    return events
  }

  private mutating func notification(
    _ message: RpcMessage, method: String, params: JSONValue, connectionId: String, generation: Int
  ) -> [AdapterEvent] {
    let threadId = params["threadId"]?.stringValue
    switch method {
    case "turn/started":
      guard let threadId, let turnId = params["turn"]?["id"]?.stringValue else { break }
      let root = params["turn"]?["rootTurnId"]?.stringValue
      if foreign[threadId] != nil { return dropped(threadId, "turn on a thread with no started activity") }
      if var child = children[threadId] {
        if !child.closed {
          child.currentTurnId = turnId
          child.rootTurnId = root ?? child.rootTurnId
          children[threadId] = child
        }
        return []
      }
      if let root, root != turnId {
        foreign[threadId] = (turnId: turnId, rootTurnId: root)
        return dropped(threadId, "turn before the started activity")
      }
      var events = CodexEventTranslator.translate(
        message, connectionId: connectionId, generation: generation)
      if var queue = pendingSends[threadId], !queue.isEmpty {
        let itemId = queue.removeFirst()
        pendingSends[threadId] = queue.isEmpty ? nil : queue
        // The turn a message sent during a turn began once that turn had ended: it names the message.
        if let itemId {
          for index in events.indices where events[index].kind == .turnAcknowledged {
            if case .object(var payload) = events[index].payload {
              payload["userItemId"] = .string(itemId)
              events[index].payload = .object(payload)
            }
          }
        }
      } else {
        for index in events.indices where events[index].kind == .turnAcknowledged {
          if case .object(var payload) = events[index].payload {
            payload["origin"] = "runtime"
            events[index].payload = .object(payload)
          }
        }
      }
      return events
    case "item/started", "item/completed":
      if let item = params["item"], item["type"]?.stringValue == "subAgentActivity" {
        return activity(
          item, params: params, completed: method == "item/completed", connectionId: connectionId,
          generation: generation)
      }
      guard let threadId else { break }
      if foreign[threadId] != nil { return dropped(threadId, "item before the started activity") }
      guard var child = children[threadId] else { break }
      if child.closed { return dropped(threadId, "item on a closed agent") }
      if method == "item/completed", params["item"]?["type"]?.stringValue == "agentMessage",
        let text = params["item"]?["text"]?.stringValue
      {
        child.lastMessage = text
        children[threadId] = child
      }
      var events = CodexEventTranslator.translate(
        message, connectionId: connectionId, generation: generation)
      for index in events.indices {
        readdress(&events[index], child)
        if case .object(var payload) = events[index].payload, case .object(var item)? = payload["item"] {
          item["parentNativeItemId"] = .string(Self.nativeItemId(agent: threadId))
          payload["item"] = .object(item)
          events[index].payload = .object(payload)
        }
      }
      return events
    case "item/commandExecution/outputDelta":
      // A child's running command prints under the parent, like its started and completed items.
      guard let threadId, let child = children[threadId] else { break }
      if child.closed { return dropped(threadId, "output on a closed agent") }
      var events = CodexEventTranslator.translate(
        message, connectionId: connectionId, generation: generation)
      for index in events.indices { readdress(&events[index], child) }
      return events
    case "turn/completed":
      guard let threadId else { break }
      if foreign[threadId] != nil { return [] }
      guard var child = children[threadId] else { break }
      child.currentTurnId = nil
      children[threadId] = child
      let status = params["turn"]?["status"]?.stringValue
      switch status {
      case "interrupted":
        return close(threadId, status: "stopped", connectionId: connectionId, generation: generation)
      case "failed":
        return close(threadId, status: "failed", connectionId: connectionId, generation: generation)
      default: return []
      }
    case "serverRequest/resolved":
      guard let requestId = params["requestId"] else { break }
      let text = requestId.stringValue ?? requestId.numberValue.map { String(Int($0)) } ?? ""
      for (agent, var child) in children where child.pending.contains(text) {
        child.pending.removeAll { $0 == text }
        children[agent] = child
        var events = CodexEventTranslator.translate(
          message, connectionId: connectionId, generation: generation)
        for index in events.indices { readdress(&events[index], child) }
        return events
      }
    default:
      break
    }
    // Every other child notification is dropped on purpose (completed items carry the output).
    if let threadId, foreign[threadId] != nil || children[threadId] != nil { return [] }
    messages.note(method: method, params: params)
    let events = CodexEventTranslator.translate(message, connectionId: connectionId, generation: generation)
    if method == "turn/completed", events.contains(where: { $0.kind == .turnFinished }),
      let turnId = params["turn"]?["id"]?.stringValue
    {
      return messages.abandoned(turnId: turnId, connectionId: connectionId, generation: generation) + events
    }
    return events
  }

  // MARK: - The agent's row

  private mutating func activity(
    _ item: JSONValue, params: JSONValue, completed: Bool, connectionId: String, generation: Int
  ) -> [AdapterEvent] {
    guard let kind = item["kind"]?.stringValue, let agent = item["agentThreadId"]?.stringValue,
      let parent = params["threadId"]?.stringValue, let turn = params["turnId"]?.stringValue
    else { return [] }
    if children[parent] != nil || foreign[parent] != nil {
      return dropped(parent, "sub-agent activity on an agent's own thread")
    }
    switch kind {
    case "started":
      guard children[agent] == nil else { return [] }
      let path = item["agentPath"]?.stringValue
      let title = path?.split(separator: "/").last.map(String.init) ?? "agent"
      // A turn the child sent before this activity names the root turn, and is its current turn.
      let earlier = foreign.removeValue(forKey: agent)
      let child = Child(
        parentThreadId: parent, rootTurnId: earlier?.rootTurnId ?? turn, currentTurnId: earlier?.turnId,
        title: title, agentPath: path)
      children[agent] = child
      Self.log.debug("agent \(agent, privacy: .public) started under \(parent, privacy: .public)")
      return [
        agentEvent(
          .toolStarted, agent: child, agentThreadId: agent, status: "inProgress",
          connectionId: connectionId, generation: generation)
      ]
    case "completed":
      guard completed else { return [] }
      return close(agent, status: "completed", connectionId: connectionId, generation: generation)
    default:
      return []
    }
  }

  private mutating func close(
    _ agent: String, status: String, connectionId: String, generation: Int
  )
    -> [AdapterEvent]
  {
    guard var child = children[agent], !child.closed else { return [] }
    child.closed = true
    children[agent] = child
    closedByLastMessage = [agent]
    Self.log.debug("agent \(agent, privacy: .public) closed: \(status, privacy: .public)")
    return [
      agentEvent(
        .toolCompleted, agent: child, agentThreadId: agent, status: status, connectionId: connectionId,
        generation: generation)
    ]
  }

  private func agentEvent(
    _ kind: EventKind, agent child: Child, agentThreadId: String, status: String, connectionId: String,
    generation: Int
  ) -> AdapterEvent {
    let itemId = Self.nativeItemId(agent: agentThreadId)
    var item: [String: JSONValue] = [
      "id": .string(itemId), "type": "subAgent", "agent": true, "title": .string(child.title),
      "status": .string(status), "agentThreadId": .string(agentThreadId),
    ]
    if let path = child.agentPath { item["agentPath"] = .string(path) }
    if kind == .toolCompleted, let output = child.lastMessage { item["output"] = .string(output) }
    return AdapterEvent(
      kind: kind, connectionId: connectionId,
      nativeIds: ["threadId": child.parentThreadId, "turnId": child.rootTurnId, "itemId": itemId],
      adapterGeneration: generation,
      payload: ["item": .object(item), "role": "tool", "type": "subAgent"])
  }

  private func dropped(_ threadId: String, _ why: String) -> [AdapterEvent] {
    Self.log.debug("dropped on \(threadId, privacy: .public): \(why, privacy: .public)")
    return []
  }

  private func readdress(_ event: inout AdapterEvent, _ child: Child) {
    event.nativeIds["threadId"] = child.parentThreadId
    event.nativeIds["turnId"] = child.rootTurnId
  }
}
