import Foundation
import WorkspaceProtocol

/// Turns Claude Code stream-json frames into normalized adapter events for one native session.
/// Holds only what the protocol forces: the current assistant message id and block types from
/// `stream_event`, tool uses awaiting results, the active turn uuid, the pending send, and the interrupt
/// flag. A turn is the owner's when a send is pending at its first top-level frame, else Claude Code's own
/// (a runtime turn, with an id of the tracker's making).
public struct ClaudeTurnTracker: Sendable {
  public let connectionId: String
  public let sessionId: String
  public var generation: Int
  public private(set) var activeTurnUuid: String?
  public private(set) var model: String?
  public private(set) var apiKeySource: String?
  /// A send written to Claude Code whose replayed frame has not been seen. While it is set, the work
  /// Claude Code does (a wake-up turn run first included) is the send's turn, and only a result naming
  /// it (or one after a stop) finishes that turn.
  public private(set) var pendingSendUuid: String?
  /// The pending send's turn has begun: its replayed frame, a top-level stream or assistant frame, or a
  /// result naming it has arrived since `beginTurn`.
  public private(set) var sendAcknowledged = false
  /// The id of a turn Claude Code begins itself (a wake-up turn).
  public var makeTurnId: @Sendable () -> String = { UUID().uuidString.lowercased() }
  /// Messages written to Claude Code during a turn (`noteSteer`) whose replayed frame has not been seen.
  /// A replay of one while a turn runs is a user item of that turn; with no turn running it begins a sent
  /// turn of its own (Claude Code took it only after the turn's result). Forgotten at its replay, when a
  /// result lists it, and at Stop (`forgetSteers`).
  public private(set) var steeredUuids: Set<String> = []
  /// The active turn was begun by Claude Code, not sent: its finish names its origin.
  private var activeTurnIsRuntime = false
  /// The `turn.state_changed` payload of an `init` that came with no turn and no send: it goes out once
  /// the turn's owner is decided, under that turn.
  private var heldInit: JSONValue?
  private var interruptRequested = false
  private var currentMessageId: String?
  private var blocks: [Int: (type: String, itemId: String)] = [:]
  /// Text and thinking blocks the stream started and no `assistant` frame has completed yet, by
  /// message id, in stream order. Claude Code sends each block in its own `assistant` frame, so a
  /// frame's position is not the block's stream index; a completion takes the first of its type here.
  private var unfinished: [String: [(type: String, itemId: String)]] = [:]
  private var toolUses: [String: (name: String, input: JSONValue)] = [:]
  /// The tool call that started the sub-agent a tool use belongs to, by tool use id: every write of the
  /// item names it, so the app draws the step under that call. Kept for the session: a refusal can
  /// close the use again, and a background agent's frames arrive after its turn, even after its end.
  /// It, `toolTurns`, `agentTasks` and `declinedToolUses` live for the session (the tracker's life, one
  /// process): a few short strings per tool use, bounded by the uses one process makes, and dropped
  /// with the tracker at an exit or restart. Pruning them could lose a late frame's parent or turn.
  private var toolParents: [String: String] = [:]
  /// The turn each tool use belongs to, by tool use id: the turn of the agent it runs under, else the
  /// turn active at the use. Every write about the use, and every frame of a sub-agent, carries it,
  /// whichever turn is active when it arrives. Kept for the session (see `toolParents`).
  private var toolTurns: [String: String] = [:]
  /// Background agents launched and not ended, by their call's tool use id: the turn that started
  /// each, its task, and the last text it sent (its report, should its end carry none).
  private var openAgents: [String: (turn: String?, taskId: String?, lastText: String?)] = [:]
  /// The calls of `openAgents`, in launch order.
  private var agentLaunches: [String] = []
  /// The task of each background agent's call, from its `task_started`, which comes before the call's
  /// launch note. Kept until the agent ends; a `task_started` for a call never launched stays for the
  /// session (see `toolParents`).
  private var agentTasks: [String: String] = [:]
  /// Open agents a live-task frame left out: closed as completed at the next live-task frame or result,
  /// should their notification not come first.
  private var missingAgents: Set<String> = []
  /// Completed closes that arrived with no turn running. Claude Code begins a wake-up turn after each;
  /// the close waits for that turn's first frame, so the hub sees the turn before the agent's end.
  private var heldCloses: [AdapterEvent] = []
  /// An `init` came while closes were held and no turn ran: the wake-up has begun (`holdExtended`).
  private var wakeUpBegun = false
  /// Tool uses whose permission the app refused (the user's "Deny", a decline, a stop). Claude Code
  /// reports each as an error result; it is the user's refusal, not the tool's failure (D-227). An
  /// entry whose result never comes stays for the session (see `toolParents`).
  private var declinedToolUses: Set<String> = []
  /// Tool uses this turn closed as failed, as they were closed. Claude Code can say afterwards that it
  /// refused one itself (a `permission_denied` frame, the result's `permission_denials`); that one
  /// is closed again as declined (D-230).
  private var failedToolUses: [String: (use: (name: String, input: JSONValue)?, extra: [String: JSONValue])] =
    [:]
  private var lastErrorCode: ErrorCode?
  /// The error Claude Code named with `lastErrorCode`, set and cleared with it.
  private var lastErrorName: String?
  /// Whether the last `rate_limit_event` said the plan refuses requests, and that credits are what is
  /// missing. A limit of the plan and a short burst both come as the error `rate_limit`.
  private var planRefuses = false
  private var creditsRequired = false
  /// The tool uses of the session's own latest message, so a change to the list can name the calls sent
  /// with it.
  private var latestMessage: (id: String, toolUses: [String]) = ("", [])
  /// The session's task list (`TodoWrite` and the task tools): the turn's `taskList` item, not tool rows.
  private var tasks = ClaudeTaskFold()
  /// Task tools a sub-agent used, still waiting for their results. A sub-agent keeps its own list, and
  /// its lines are not in the session's transcript, so neither the list nor a row is made of them.
  private var subAgentTaskUses: Set<String> = []
  /// The session's own background shells, reported as tasks (`ClaudeShellTasks`).
  private var shellTasks = ClaudeShellTasks()

  public init(connectionId: String, sessionId: String, generation: Int) {
    self.connectionId = connectionId
    self.sessionId = sessionId
    self.generation = generation
  }

  /// A send is written to Claude Code under `uuid`: the active turn and the pending send. A runtime turn
  /// already running is adopted: its remaining frames are the send's turn (the coordinator refuses the
  /// runtime turn a row while the send's turn is unfinished, D-263).
  public mutating func beginTurn(uuid: String) {
    activeTurnUuid = uuid
    pendingSendUuid = uuid
    sendAcknowledged = false
    activeTurnIsRuntime = false
    tasks.beginTurn()
    interruptRequested = false
    lastErrorCode = nil
    lastErrorName = nil
  }

  /// A message was written to Claude Code under `uuid` during a turn. Whether it joins that turn or runs
  /// as its own is decided by its replay; the pending send and its acknowledgement are not touched.
  public mutating func noteSteer(uuid: String) { steeredUuids.insert(uuid) }

  /// Stop's interrupt (`cancel_queued`) cancels the steered messages Claude Code has not taken: none of
  /// them will be replayed, and their uuids must not claim a later frame.
  public mutating func forgetSteers() { steeredUuids = [] }

  /// A steered message that was never written: nothing will replay it.
  public mutating func forgetSteer(uuid: String) { steeredUuids.remove(uuid) }

  /// The replay of a steered message. While a turn runs it is a user item of that turn. With none, it
  /// begins a sent turn under its uuid (as `beginTurn`, acknowledged at once: the replay is the
  /// acknowledgement): the acknowledgement naming the item, the held `init`, then the item.
  private mutating func steeredReplay(uuid: String, value: JSONValue) -> [AdapterEvent] {
    steeredUuids.remove(uuid)
    var events: [AdapterEvent] = []
    if activeTurnUuid == nil {
      activeTurnUuid = uuid
      activeTurnIsRuntime = false
      tasks.beginTurn()
      interruptRequested = false
      lastErrorCode = nil
      lastErrorName = nil
      events.append(event(.turnAcknowledged, ["userItemId": .string(uuid)]))
      events += releaseHeldInit()
    }
    let text = Self.text(of: value["message"]?["content"]) ?? ""
    events.append(
      event(
        .messageCompleted,
        item("userMessage", role: .user, ["text": .string(text), "clientId": .string(uuid)]), itemId: uuid))
    return events
  }

  /// The held `init`'s event under the active turn, if one is held.
  private mutating func releaseHeldInit() -> [AdapterEvent] {
    guard let payload = heldInit else { return [] }
    heldInit = nil
    return [event(.turnStateChanged, payload)]
  }

  /// The pending send's turn has begun: its acknowledgement (no origin: the owner's), then the held `init`
  /// under it. The acknowledgement travels in the event stream, ahead of the turn's own events, so the
  /// coordinator marks the turn acknowledged and running before it sees a request or a finish of it;
  /// `sendTurn`'s receipt reaches the coordinator on another path and can come after both.
  private mutating func acknowledgeSend() -> [AdapterEvent] {
    guard let pending = pendingSendUuid, !sendAcknowledged else { return [] }
    sendAcknowledged = true
    return [event(.turnAcknowledged, turn: pending)] + releaseHeldInit()
  }

  /// What a top-level stream or assistant frame brings before its own events. With no turn and no send,
  /// Claude Code has begun a turn itself: its acknowledgement (origin `runtime`), the held `init`, then the
  /// held closes. With a send waiting, the frame acknowledges it.
  private mutating func topLevelFrame() -> [AdapterEvent] {
    guard activeTurnUuid == nil else { return acknowledgeSend() + releaseHeldCloses() }
    let id = makeTurnId()
    activeTurnUuid = id
    activeTurnIsRuntime = true
    tasks.beginTurn()
    interruptRequested = false
    lastErrorCode = nil
    lastErrorName = nil
    let acknowledged = event(.turnAcknowledged, ["origin": "runtime"])
    return [acknowledged] + releaseHeldInit() + releaseHeldCloses()
  }

  /// The background agents launched and not ended, by call id, in launch order.
  public var openAgentIds: [String] { agentLaunches.filter { openAgents[$0] != nil } }

  /// The session's own background shells reported and not ended, by task id, in report order.
  public var openShellTaskIds: [String] { shellTasks.openIds }

  /// The process is being stopped on purpose: an `ended` report (outcome "stopped", endReason
  /// "runtimeStopped") for each open shell.
  public mutating func endShellTasks(endReason: String) -> [AdapterEvent] {
    taskEvents(shellTasks.endAll(endReason: endReason))
  }

  /// What a restart would end: the open agents, and the open background shells (commands).
  public var openWorkCounts: (agents: Int, commands: Int) { (openAgentIds.count, openShellTaskIds.count) }

  /// The outermost Agent or Task call `toolUseId` runs under; nil for a use at the session's own level.
  public func agent(of toolUseId: String) -> String? {
    var outermost: String?
    var current = toolUseId
    var seen: Set<String> = [toolUseId]
    while let parent = toolParents[current], seen.insert(parent).inserted {
      outermost = parent
      current = parent
    }
    return outermost
  }

  /// Whether `toolUseId` runs under the call `agent`, at any depth.
  public func toolUse(_ toolUseId: String, runsUnder agent: String) -> Bool {
    var current = toolUseId
    var seen: Set<String> = [toolUseId]
    while let parent = toolParents[current], seen.insert(parent).inserted {
      if parent == agent { return true }
      current = parent
    }
    return false
  }

  /// Whether a completed agent's close waits for the next turn (`releaseHeldCloses`).
  public var hasHeldCloses: Bool { !heldCloses.isEmpty }

  /// The wake-up turn has begun: its `init` arrived while closes were held and no turn ran. Its first
  /// frame follows the API's time to first byte, so the adapter holds the closes longer (D-265).
  public var holdExtended: Bool { wakeUpBegun && !heldCloses.isEmpty }

  /// The held closes, in order; none are held afterwards. The adapter calls this when the hold's time
  /// runs out; the next turn's first frame, a result, and `closeOpenAgents` release them too.
  public mutating func releaseHeldCloses() -> [AdapterEvent] {
    defer {
      heldCloses = []
      wakeUpBegun = false
    }
    return heldCloses
  }

  /// Close every open agent with `status` (the process is gone or dropped), after the held closes.
  /// `openAgentIds` is empty afterwards.
  public mutating func closeOpenAgents(status: String) -> [AdapterEvent] {
    releaseHeldCloses() + openAgentIds.map { closeAgent($0, status: status, summary: nil) }
  }

  /// Close with `status` those of `ids` still open, in launch order; held closes stay held. Stop's wait
  /// uses it for the agents open at the Stop, so an agent launched after it runs on.
  public mutating func closeAgents(_ ids: [String], status: String) -> [AdapterEvent] {
    let wanted = Set(ids)
    return openAgentIds.filter { wanted.contains($0) }.map { closeAgent($0, status: status, summary: nil) }
  }

  /// End background agent `id`: its row completes with `status` and its report, its last text, else
  /// `summary`. Its uses' parents and turns stay, for its late frames.
  private mutating func closeAgent(_ id: String, status: String, summary: String?) -> AdapterEvent {
    let agent = openAgents[id]
    var extra: [String: JSONValue] = [:]
    if let output = agent?.lastText ?? summary { extra["output"] = .string(output) }
    let close = event(
      .toolCompleted, toolItem(id: id, status: status, extra: extra), itemId: id,
      turn: agent?.turn ?? toolTurns[id])
    openAgents[id] = nil
    agentLaunches.removeAll { $0 == id }
    agentTasks[id] = nil
    missingAgents.remove(id)
    toolUses[id] = nil
    return close
  }

  /// Close the agents a live-task frame left out that no notification has ended since, and that
  /// `live` (the task ids a newer list names) does not name again: as completed, or as stopped once a
  /// stop was asked for (no notification came to say how they ended).
  private mutating func closeMissingAgents(live: Set<String> = []) -> [AdapterEvent] {
    let missing = openAgentIds.filter { id in
      guard missingAgents.contains(id) else { return false }
      guard let task = openAgents[id]?.taskId ?? agentTasks[id] else { return true }
      return !live.contains(task)
    }
    missingAgents = []
    let status = interruptRequested ? "stopped" : "completed"
    return missing.map { closeAgent($0, status: status, summary: nil) }
  }

  /// Foreground agents of the active turn still in progress (an Agent or Task use with no result and no
  /// launch note) when it ends cancelled or failed: closed `stopped` or `failed`, before the finish.
  private mutating func closeForegroundAgents(outcome: TurnOutcome) -> [AdapterEvent] {
    guard let turn = activeTurnUuid, outcome == .cancelled || outcome == .failed else { return [] }
    let status = outcome == .cancelled ? "stopped" : "failed"
    let left = toolUses.filter { id, use in
      Self.agentToolNames.contains(use.name) && openAgents[id] == nil && toolTurns[id] == turn
        && !(agent(of: id).map { openAgents[$0] != nil } ?? false)
    }.keys.sorted()
    return left.map { id in
      defer { toolUses[id] = nil }
      return event(.toolCompleted, toolItem(id: id, status: status), itemId: id, turn: toolTurns[id])
    }
  }

  // MARK: - Background tasks

  private mutating func taskStarted(_ body: JSONValue) -> [AdapterEvent] {
    let call = body["tool_use_id"]?.stringValue
    if body["task_type"]?.stringValue == Self.agentTaskType, let call, let task = body["task_id"]?.stringValue
    {
      agentTasks[call] = task
      openAgents[call]?.taskId = task
    }
    return taskEvents(shellTasks.started(body, call: call.map(shellCall)))
  }

  /// A shell's end is reported at once, never held for a wake-up: it is no turn's work.
  private mutating func taskNotification(_ body: JSONValue) -> [AdapterEvent] {
    let ended = taskEvents(shellTasks.notification(body))
    return ended + agentNotification(body)
  }

  private mutating func agentNotification(_ body: JSONValue) -> [AdapterEvent] {
    guard let id = body["tool_use_id"]?.stringValue, openAgents[id] != nil else { return [] }
    let status: String
    switch body["status"]?.stringValue {
    case "completed": status = "completed"
    case "stopped": status = "stopped"
    default: status = "failed"
    }
    let close = closeAgent(id, status: status, summary: body["summary"]?.stringValue)
    if activeTurnUuid == nil, status == "completed" {
      heldCloses.append(close)
      return []
    }
    return [close]
  }

  /// The live tasks: open agents whose task is left out are marked missing, after the ones an earlier
  /// frame left out, and this one does not list again, are closed. An agent whose task is not known is
  /// never marked. The shells it lists are the coordinator's snapshot, always sent.
  private mutating func backgroundTasksChanged(_ body: JSONValue) -> [AdapterEvent] {
    let live = Set(
      (body["tasks"]?.arrayValue ?? []).filter { $0["task_type"]?.stringValue == Self.agentTaskType }
        .compactMap { $0["task_id"]?.stringValue })
    let closed = closeMissingAgents(live: live)
    for id in openAgentIds {
      if let task = openAgents[id]?.taskId ?? agentTasks[id], !live.contains(task) {
        missingAgents.insert(id)
      }
    }
    let snapshot = AdapterEvent.backgroundTaskSnapshot(
      connectionId: connectionId, nativeThreadId: sessionId, adapterGeneration: generation,
      nativeIds: ClaudeShellTasks.listed(body), reported: true)
    return closed + [snapshot]
  }

  /// The call a shell task names, as far as the tracker knows it.
  private func shellCall(_ id: String) -> ClaudeShellTasks.Call {
    ClaudeShellTasks.Call(
      name: toolUses[id]?.name, input: toolUses[id]?.input ?? .null, underAgent: toolParents[id] != nil,
      turn: toolTurns[id])
  }

  private func taskEvents(_ reports: [BackgroundTaskReport]) -> [AdapterEvent] {
    reports.map {
      AdapterEvent.backgroundTaskReported(
        connectionId: connectionId, nativeThreadId: sessionId, adapterGeneration: generation, $0)
    }
  }

  public mutating func markInterruptRequested() { interruptRequested = true }

  /// The app refused this tool use's permission: its result is "declined", whatever Claude Code says.
  public mutating func markDeclined(toolUseId: String) { declinedToolUses.insert(toolUseId) }

  /// The refusal was never sent, so the tool use's result is its own.
  public mutating func unmarkDeclined(toolUseId: String) { declinedToolUses.remove(toolUseId) }

  /// `turn` is the turn the event belongs to when it is not the active one: a tool use's, or a
  /// sub-agent frame's (`turn(ofToolUse:)`).
  private func event(
    _ kind: EventKind, _ payload: JSONValue = [:], itemId: String? = nil, requestId: String? = nil,
    turn: String? = nil
  ) -> AdapterEvent {
    var ids = ["threadId": sessionId]
    if let turn = turn ?? activeTurnUuid { ids["turnId"] = turn }
    if let itemId { ids["itemId"] = itemId }
    if let requestId { ids["requestId"] = requestId }
    return AdapterEvent(
      kind: kind, connectionId: connectionId, nativeIds: ids, adapterGeneration: generation, payload: payload)
  }

  private func item(
    _ type: String, role: DisplayItemRole, _ body: [String: JSONValue], parent: String? = nil
  ) -> JSONValue {
    var merged = body
    merged["type"] = .string(type)
    if let parent { merged["parentNativeItemId"] = .string(parent) }
    return ["item": .object(merged), "role": .string(role.rawValue), "type": .string(type)]
  }

  /// The tool names that start a sub-agent.
  static let agentToolNames: Set<String> = ["Agent", "Task"]
  /// The `task_type` of a background agent's task.
  static let agentTaskType = "local_agent"

  /// An agent's title: its description, else the first line of its prompt.
  static func agentTitle(input: JSONValue) -> String {
    if let description = input["description"]?.stringValue, !description.isEmpty { return description }
    if let line = input["prompt"]?.stringValue?.split(separator: "\n").first, !line.isEmpty {
      return String(line)
    }
    return "Agent"
  }

  /// The turn a tool use belongs to (`toolTurns`); nil leaves the active turn.
  private func turn(ofToolUse id: String?) -> String? { id.flatMap { toolTurns[$0] } }

  /// Record a tool use's parent and turn as its use is seen.
  private mutating func recordUse(_ id: String, parent: String?) {
    toolParents[id] = parent
    toolTurns[id] = turn(ofToolUse: parent) ?? activeTurnUuid
  }

  private func toolItem(id: String, status: String, extra: [String: JSONValue] = [:]) -> JSONValue {
    let use = toolUses[id]
    var body: [String: JSONValue] = [
      "id": .string(id), "name": .string(use?.name ?? "tool"), "input": use?.input ?? .null,
      "status": .string(status),
    ]
    if let command = use?.input["command"]?.stringValue { body["command"] = .string(command) }
    if let path = use?.input["file_path"]?.stringValue { body["path"] = .string(path) }
    if let use, Self.agentToolNames.contains(use.name) {
      body["agent"] = true
      body["title"] = .string(Self.agentTitle(input: use.input))
    }
    body.merge(extra) { _, new in new }
    return item("toolUse", role: .tool, body, parent: toolParents[id])
  }

  // MARK: - Frames

  public mutating func translate(_ frame: ClaudeStream.Frame) -> [AdapterEvent] {
    switch frame {
    case .systemInit(let info):
      model = info.model
      apiKeySource = info.apiKeySource
      let state: JSONValue = [
        "status": .string(TurnStatus.running.rawValue), "nativeStatus": "init",
        "model": info.model.map(JSONValue.string) ?? .null,
        "claudeCodeVersion": info.claudeCodeVersion.map(JSONValue.string) ?? .null,
      ]
      var events: [AdapterEvent] = []
      // With no turn and no send, whose turn this is is not known until its first top-level frame.
      if activeTurnUuid == nil {
        heldInit = state
        if !heldCloses.isEmpty { wakeUpBegun = true }
      } else {
        events.append(event(.turnStateChanged, state))
      }
      if let source = info.apiKeySource, source != "none" {
        events.append(
          event(
            .adapterError,
            [
              "message": .string(
                "Claude Code is using API credentials (\(source)), not the Claude plan login. Unset them to keep plan billing."
              ),
              "errorCode": .string(ErrorCode.authModeConflict.rawValue), "willRetry": false,
            ]))
      }
      return events
    case .system(let subtype, let body):
      switch subtype {
      case "session_state_changed":
        let state = body["state"]?.stringValue ?? ""
        let mapped: String
        switch state {
        case "requires_action": mapped = TurnStatus.waitingForUser.rawValue
        case "running": mapped = TurnStatus.running.rawValue
        default: mapped = "idle"
        }
        return [event(.turnStateChanged, ["status": .string(mapped), "nativeStatus": .string(state)])]
      case "api_retry":
        return [
          event(
            .adapterError,
            [
              "message": body["error"] ?? "Claude is retrying an API request.", "willRetry": true,
              "errorCode": .string(ErrorCode.endpointUnavailable.rawValue),
              TurnFailure.payloadKey: .string(Self.cause(ofRetry: body).rawValue),
            ])
        ]
      case "task_started":
        return taskStarted(body)
      case "task_updated":
        return taskEvents(shellTasks.updated(body))
      case "task_notification":
        return taskNotification(body)
      case "background_tasks_changed":
        return backgroundTasksChanged(body)
      case "permission_denied":
        // Claude Code refused the tool use without asking (a deny rule, the permission mode). The
        // frame can come before the tool use's error result or after it.
        guard let id = body["tool_use_id"]?.stringValue else { return [] }
        let closed = redecline(id)
        if closed.isEmpty { declinedToolUses.insert(id) }
        return closed
      default:
        return []
      }
    case .streamEvent(let value):
      let parent = value["parent_tool_use_id"]?.stringValue
      let before = parent == nil ? topLevelFrame() : []
      return before + streamEvent(value["event"] ?? [:], parent: parent)
    case .assistant(let value):
      let before = value["parent_tool_use_id"]?.stringValue == nil ? topLevelFrame() : []
      return before + assistant(value)
    case .user(let value):
      // The pending send's replayed frame: its turn has begun, and the send waits no longer.
      if value["isReplay"]?.boolValue == true, let uuid = pendingSendUuid,
        value["uuid"]?.stringValue == uuid, value["origin"] == nil
      {
        let acknowledged = acknowledgeSend()
        pendingSendUuid = nil
        return acknowledged
      }
      if value["isReplay"]?.boolValue == true, value["origin"] == nil, let uuid = value["uuid"]?.stringValue,
        steeredUuids.contains(uuid)
      {
        return steeredReplay(uuid: uuid, value: value)
      }
      return toolResults(value)
    case .result(let result):
      return finish(result)
    case .controlRequest(let request):
      return [requestOpened(request)]
    case .controlCancel(let requestId):
      return [event(.runtimeRequestResolved, ["source": "server"], requestId: requestId)]
    case .rateLimit(let info):
      planRefuses = info["status"]?.stringValue == "rejected"
      creditsRequired = planRefuses && info["errorCode"]?.stringValue == "credits_required"
      guard let reading = ClaudeUsage.reading(from: info, observedAt: Timestamp.now()),
        let event = try? AdapterEvent.usageChanged(
          connectionId: connectionId, reading: reading, adapterGeneration: generation)
      else { return [] }
      return [event]
    case .controlResponse, .keepAlive, .unknown:
      return []
    }
  }

  /// `parent` is the call that started the sub-agent this frame is from, if any. Claude Code was not
  /// seen to stream a sub-agent (2.1.282); were it to, the items carry the parent and its text is not
  /// streamed, as a sub-agent's text is not the reply.
  private mutating func streamEvent(_ raw: JSONValue, parent: String?) -> [AdapterEvent] {
    let frameTurn = turn(ofToolUse: parent)
    switch raw["type"]?.stringValue {
    case "message_start":
      currentMessageId = raw["message"]?["id"]?.stringValue
      blocks = [:]
      return []
    case "content_block_start":
      guard let index = raw["index"]?.numberValue.map(Int.init), let block = raw["content_block"],
        let type = block["type"]?.stringValue
      else { return [] }
      let messageId = currentMessageId ?? "message"
      switch type {
      case "text":
        let itemId = "\(messageId)#\(index)"
        blocks[index] = ("text", itemId)
        unfinished[messageId, default: []].append(("text", itemId))
        return [
          event(
            .messageStarted, item("agentMessage", role: .assistant, ["text": ""], parent: parent),
            itemId: itemId, turn: frameTurn)
        ]
      case "tool_use":
        guard let id = block["id"]?.stringValue else { return [] }
        if parent == nil { noteToolUse(id, message: messageId) }
        // A task tool is never a row: its `assistant` frame brings the input the list is made from.
        if let name = block["name"]?.stringValue, ClaudeTaskFold.toolNames.contains(name) { return [] }
        toolUses[id] = (block["name"]?.stringValue ?? "tool", .null)
        recordUse(id, parent: parent)
        blocks[index] = ("tool_use", id)
        return [event(.toolStarted, toolItem(id: id, status: "inProgress"), itemId: id, turn: toolTurns[id])]
      case "thinking":
        let itemId = "\(messageId)#\(index)"
        blocks[index] = ("thinking", itemId)
        unfinished[messageId, default: []].append(("thinking", itemId))
        return [
          event(
            .toolStarted, item("thinking", role: .assistant, ["text": ""], parent: parent), itemId: itemId,
            turn: frameTurn)
        ]
      default:
        return []
      }
    case "content_block_delta":
      guard parent == nil, let index = raw["index"]?.numberValue.map(Int.init),
        let block = blocks[index], block.type == "text",
        let delta = raw["delta"]?["text"]?.stringValue
      else { return [] }
      return [event(.messageDelta, ["delta": .string(delta)], itemId: block.itemId)]
    default:
      return []
    }
  }

  private mutating func assistant(_ value: JSONValue) -> [AdapterEvent] {
    var events: [AdapterEvent] = []
    let message = value["message"] ?? [:]
    let messageId = message["id"]?.stringValue ?? currentMessageId ?? "message"
    let parent = value["parent_tool_use_id"]?.stringValue
    let frameTurn = turn(ofToolUse: parent)
    if let errorName = value["error"]?.stringValue {
      let code = Self.errorCode(forAssistantError: errorName)
      lastErrorCode = code
      lastErrorName = errorName
      events.append(
        event(
          .adapterError,
          [
            "message": .string(Self.text(of: message["content"]) ?? errorName),
            "errorCode": .string(code.rawValue),
            "willRetry": false, "nativeError": .string(errorName),
          ], turn: frameTurn))
    }
    for (index, block) in (message["content"]?.arrayValue ?? []).enumerated() {
      switch block["type"]?.stringValue {
      case "text":
        let itemId = completedItemId(type: "text", messageId: messageId, index: index)
        if let parent, openAgents[parent] != nil, let text = block["text"]?.stringValue {
          openAgents[parent]?.lastText = text
        }
        events.append(
          event(
            .messageCompleted,
            item("agentMessage", role: .assistant, ["text": block["text"] ?? ""], parent: parent),
            itemId: itemId, turn: frameTurn))
      case "tool_use":
        guard let id = block["id"]?.stringValue else { continue }
        if parent == nil { noteToolUse(id, message: messageId) }
        if let name = block["name"]?.stringValue, ClaudeTaskFold.toolNames.contains(name) {
          if parent != nil {
            subAgentTaskUses.insert(id)
            continue
          }
          tasks.use(id: id, name: name, input: block["input"] ?? .null)
          continue
        }
        toolUses[id] = (block["name"]?.stringValue ?? "tool", block["input"] ?? .null)
        recordUse(id, parent: parent)
        events.append(
          event(.toolStarted, toolItem(id: id, status: "inProgress"), itemId: id, turn: toolTurns[id]))
      case "thinking":
        let itemId = completedItemId(type: "thinking", messageId: messageId, index: index)
        events.append(
          event(
            .toolCompleted,
            item("thinking", role: .assistant, ["text": block["thinking"] ?? ""], parent: parent),
            itemId: itemId, turn: frameTurn))
      default:
        continue
      }
    }
    return events
  }

  /// The item a completed text or thinking block belongs to: the first block of that type the stream
  /// started for this message and nothing has completed yet; without one (nothing was streamed), the
  /// block's position in the frame.
  private mutating func completedItemId(type: String, messageId: String, index: Int) -> String {
    if let position = unfinished[messageId]?.firstIndex(where: { $0.type == type }) {
      return unfinished[messageId]!.remove(at: position).itemId
    }
    return "\(messageId)#\(index)"
  }

  private mutating func toolResults(_ value: JSONValue) -> [AdapterEvent] {
    if value["isReplay"]?.boolValue == true { return [] }
    var events: [AdapterEvent] = []
    for block in value["message"]?["content"]?.arrayValue ?? []
    where block["type"]?.stringValue == "tool_result" {
      guard let id = block["tool_use_id"]?.stringValue else { continue }
      let failed = block["is_error"]?.boolValue == true
      if subAgentTaskUses.remove(id) != nil {
        declinedToolUses.remove(id)
        continue
      }
      if tasks.owns(toolUseId: id) {
        // A refused task tool is the fold's failed result, not a declined row: nothing waits on the id.
        declinedToolUses.remove(id)
        let text = Self.text(of: block["content"]) ?? ""
        if let list = tasks.result(toolUseId: id, text: text, isError: failed) {
          events.append(taskListEvent(list, changedBy: id))
        }
        continue
      }
      // A result whose use was never seen still names the sub-agent its own frame comes from. A use that
      // was seen keeps what its own frame said, a parent or none; one already closed keeps its parent.
      if toolUses[id] == nil, toolParents[id] == nil,
        let frameParent = value["parent_tool_use_id"]?.stringValue
      {
        toolParents[id] = frameParent
      }
      if toolTurns[id] == nil {
        toolTurns[id] = turn(ofToolUse: value["parent_tool_use_id"]?.stringValue) ?? activeTurnUuid
      }
      // A background agent's launch note: the agent runs on, so its row stays open, with its use.
      let note = value["tool_use_result"]
      if note?["isAsync"]?.boolValue == true, let name = toolUses[id]?.name,
        Self.agentToolNames.contains(name)
      {
        declinedToolUses.remove(id)
        if openAgents[id] == nil {
          openAgents[id] = (toolTurns[id], taskId: agentTasks[id], lastText: nil)
          agentLaunches.append(id)
        }
        continue
      }
      let declined = declinedToolUses.remove(id) != nil
      let extra: [String: JSONValue] = [
        "output": .string(Self.text(of: block["content"]) ?? ""), "isError": .bool(failed),
      ]
      events.append(
        event(
          .toolCompleted,
          toolItem(id: id, status: declined ? "declined" : failed ? "failed" : "completed", extra: extra),
          itemId: id, turn: toolTurns[id]))
      if failed, !declined { failedToolUses[id] = (toolUses[id], extra) }
      // A background shell's launch note closes its step as any result does, and names its task.
      if !failed, !declined, let note, let task = note["backgroundTaskId"]?.stringValue {
        events += taskEvents(
          shellTasks.launchNote(
            task, callId: id, call: shellCall(id), note: note, text: Self.text(of: block["content"]) ?? ""))
      }
      toolUses[id] = nil
    }
    return events
  }

  private func taskListEvent(_ list: SnapshotItem, changedBy use: String) -> AdapterEvent {
    var payload: [String: JSONValue] = [
      "item": list.payload, "role": .string(list.role), "type": .string(list.type),
    ]
    let calls = latestMessage.toolUses.contains(use) ? latestMessage.toolUses.filter { $0 != use } : []
    if !calls.isEmpty { payload[PlanStep.sentTogetherKey] = .array(calls.map(JSONValue.string)) }
    return event(.toolCompleted, .object(payload), itemId: list.nativeItemId)
  }

  private mutating func noteToolUse(_ id: String, message: String) {
    if latestMessage.id != message { latestMessage = (message, []) }
    if !latestMessage.toolUses.contains(id) { latestMessage.toolUses.append(id) }
  }

  /// Rebuild the session's task list from its transcript, for a session whose process was started
  /// again: the list lives for the session, and this tracker was made empty. Emits nothing.
  public mutating func seedTasks(transcriptLines: [String]) {
    seedTasks(Self.tasks(transcriptLines: transcriptLines))
  }

  /// Resume needs the final list and pending uses, never the history of displayed items.
  static func tasks(transcriptLines: [String]) -> ClaudeTaskFold {
    var fold = ClaudeTaskFold()
    for line in transcriptLines { seed(Data(line.utf8), into: &fold) }
    fold.beginTurn()
    return fold
  }

  /// Keep at most one incomplete record between reads. A split UTF-8 scalar is
  /// validated only when the record is complete. As with the whole-file read,
  /// invalid UTF-8 invalidates the seed, while malformed JSON skips just that row.
  static func tasks(reading handle: FileHandle) throws -> ClaudeTaskFold {
    var fold = ClaudeTaskFold()
    try forEachRecord(in: handle) { seed($0, into: &fold) }
    fold.beginTurn()
    return fold
  }

  private static func forEachRecord(in handle: FileHandle, _ visit: (Data) throws -> Void) throws {
    var pending = Data()
    let newline = Data([10])
    func consume() throws {
      guard String(validating: pending, as: UTF8.self) != nil else {
        throw CocoaError(.fileReadInapplicableStringEncoding)
      }
      try visit(pending)
      pending.removeAll(keepingCapacity: true)
    }
    // FileHandle can autorelease every read until the detached task finishes.
    func readChunk() throws -> Data? {
      try autoreleasepool { try handle.read(upToCount: 64 * 1024) }
    }
    while let chunk = try readChunk(), !chunk.isEmpty {
      var start = chunk.startIndex
      while let separator = chunk.range(of: newline, in: start..<chunk.endIndex) {
        pending.append(chunk[start..<separator.lowerBound])
        if pending.last == 13 { pending.removeLast() }
        if !pending.isEmpty { try consume() }
        start = separator.upperBound
      }
      pending.append(chunk[start...])
    }
    if !pending.isEmpty { try consume() }
  }

  private static func seed(_ line: Data, into tasks: inout ClaudeTaskFold) {
    guard let row = try? JSONCoding.decoder.decode(JSONValue.self, from: line),
      let type = row["type"]?.stringValue, type == "user" || type == "assistant",
      row["isMeta"]?.boolValue != true, let blocks = row["message"]?["content"]?.arrayValue
    else { return }
    for block in blocks {
      switch block["type"]?.stringValue {
      case "tool_use":
        tasks.recordUse(block)
      case "tool_result":
        guard let id = block["tool_use_id"]?.stringValue, tasks.owns(toolUseId: id) else { continue }
        _ = tasks.apply(
          toolUseId: id, text: text(of: block["content"]) ?? "", isError: block["is_error"]?.boolValue == true
        )
      default:
        continue
      }
    }
  }

  mutating func seedTasks(_ fold: ClaudeTaskFold) { tasks = fold }

  /// Close a tool use again as declined, if this turn closed it as failed: Claude Code refused it.
  private mutating func redecline(_ id: String) -> [AdapterEvent] {
    guard let closed = failedToolUses.removeValue(forKey: id) else { return [] }
    toolUses[id] = closed.use
    defer { toolUses[id] = nil }
    return [
      event(
        .toolCompleted, toolItem(id: id, status: "declined", extra: closed.extra), itemId: id,
        turn: toolTurns[id])
    ]
  }

  private mutating func finish(_ result: ClaudeStream.ResultFrame) -> [AdapterEvent] {
    // Claude Code's own record of what it refused this turn; `permission_denied` frames are advisory.
    let redeclined = result.permissionDenials.flatMap { redecline($0) }
    // A message the result lists was taken by its turn: its replay, if not yet seen, claims nothing more.
    steeredUuids.subtract(result.userMessageUuids)
    failedToolUses = [:]
    blocks = [:]
    unfinished = [:]
    // An empty wake-up (no top-level frame since the last result) is no turn: nothing finishes. Held and
    // missed closes still go out; each carries its agent's turn.
    guard activeTurnUuid != nil else {
      heldInit = nil
      return redeclined + releaseHeldCloses() + closeMissingAgents()
    }
    var acknowledged: [AdapterEvent] = []
    if let pending = pendingSendUuid, result.userMessageUuid == pending { acknowledged = acknowledgeSend() }
    // A wake-up turn run while a send waits is folded into the send's turn: only the result naming the
    // send (or any result after a stop) finishes it.
    if let pending = pendingSendUuid, result.userMessageUuid != pending, !interruptRequested {
      // The wake-up's own error ends with it: the send's turn is judged by its own frames.
      lastErrorCode = nil
      lastErrorName = nil
      return redeclined + releaseHeldCloses() + closeMissingAgents()
    }
    return acknowledged + redeclined + finishActiveTurn(result)
  }

  private mutating func finishActiveTurn(_ result: ClaudeStream.ResultFrame) -> [AdapterEvent] {
    // The turn's list item ends with the turn: history starts a new item at its user line.
    tasks.beginTurn()
    let reason = (result.terminalReason ?? "").lowercased()
    let outcome: TurnOutcome
    // A stop we asked for is a cancellation even though the real CLI reports it as an error result
    // (seen live with Claude Code 2.1.282); only an unrequested error is a failure.
    if interruptRequested || reason.contains("interrupt") || reason.contains("cancel")
      || reason.contains("abort")
    {
      outcome = .cancelled
    } else if result.isError {
      outcome = .failed
    } else {
      outcome = .completed
    }
    var payload: [String: JSONValue] = [
      "outcome": .string(outcome.rawValue), "status": .string(result.subtype),
      "terminalReason": result.terminalReason.map(JSONValue.string) ?? .null,
      "numTurns": result.numTurns.map { .number(Double($0)) } ?? .null,
      "costUsd": result.totalCostUsd.map(JSONValue.number) ?? .null,
    ]
    if outcome == .failed {
      let message = result.result ?? result.errors.first ?? "Claude Code reported an error."
      payload["error"] = [
        "message": .string(message), "details": .array(result.errors.map(JSONValue.string)),
      ]
      payload["errorCode"] = .string(
        (lastErrorCode ?? Self.errorCode(forResultSubtype: result.subtype)).rawValue)
      if let cause = turnFailure() ?? Self.turnFailure(forResultSubtype: result.subtype) {
        payload[TurnFailure.payloadKey] = .string(cause.rawValue)
      }
    }
    // A turn Claude Code began itself names what began it, from the result.
    if activeTurnIsRuntime { payload["origin"] = .string(result.originKind ?? "runtime") }
    let ended = releaseHeldCloses() + closeMissingAgents() + closeForegroundAgents(outcome: outcome)
    let finished = event(.turnFinished, .object(payload))
    activeTurnUuid = nil
    activeTurnIsRuntime = false
    pendingSendUuid = nil
    interruptRequested = false
    return ended + [finished]
  }

  private func requestOpened(_ request: ClaudeStream.ControlRequestFrame) -> AdapterEvent {
    let (kind, answerable) = Self.requestKind(subtype: request.subtype, toolName: request.toolName)
    return event(
      .runtimeRequestOpened,
      [
        "kind": .string(kind.rawValue), "method": .string(request.subtype), "answerable": .bool(answerable),
        "request": Self.safePayload(request),
      ],
      requestId: request.requestId, turn: turn(ofToolUse: request.toolUseId))
  }

  /// Process exit with a turn in flight: the CLI process is the execution, so the turn is over.
  /// Its agents die with it: each open one closes as stopped.
  public mutating func processExited(status: String) -> [AdapterEvent] {
    var events = closeOpenAgents(status: "stopped")
    if activeTurnUuid != nil {
      events += closeForegroundAgents(outcome: .failed)
      var payload: [String: JSONValue] = [
        "outcome": .string(TurnOutcome.failed.rawValue), "status": "exited",
        "errorCode": .string((lastErrorCode ?? .internalError).rawValue),
        "error": ["message": .string("claude exited (\(status)) before the turn finished.")],
        TurnFailure.payloadKey: .string((turnFailure() ?? .runtimeExited).rawValue),
      ]
      // A turn Claude Code began itself names its origin even when no result came to say which.
      if activeTurnIsRuntime { payload["origin"] = "runtime" }
      events.append(event(.turnFinished, .object(payload)))
      activeTurnUuid = nil
      activeTurnIsRuntime = false
      pendingSendUuid = nil
    }
    heldInit = nil
    wakeUpBegun = false
    events.append(
      AdapterEvent(
        kind: .connectionChanged, connectionId: connectionId, nativeIds: ["threadId": sessionId],
        adapterGeneration: generation,
        payload: [
          "status": .string(ConnectionStatus.ready.rawValue),
          "authStatus": .string(AuthStatus.unknown.rawValue),
          "transport": .string(TransportStatus.disconnected.rawValue),
          "message": .string("claude exited (\(status)) for thread \(sessionId)."),
        ]))
    return events
  }

  // MARK: - Classification helpers

  public static func requestKind(subtype: String, toolName: String?) -> (RuntimeRequestKind, answerable: Bool)
  {
    switch subtype {
    case "can_use_tool":
      return toolName == "AskUserQuestion" ? (.userQuestion, true) : (.toolPermission, true)
    case "elicitation": return (.elicitation, false)
    default: return (.unknown, false)
    }
  }

  /// What the UI may see. Questions get synthetic ids `q0`, `q1`, … because the native shape has none.
  public static func safePayload(_ request: ClaudeStream.ControlRequestFrame) -> JSONValue {
    var out: [String: JSONValue] = [:]
    if let toolName = request.toolName { out["toolName"] = .string(toolName) }
    if let toolUseId = request.toolUseId { out["toolUseId"] = .string(toolUseId) }
    if request.subtype == "can_use_tool" {
      if request.toolName == "AskUserQuestion" {
        let questions = (request.input["questions"]?.arrayValue ?? []).enumerated().map { index, question in
          JSONValue.object([
            "id": .string("q\(index)"), "header": question["header"] ?? "",
            "question": question["question"] ?? "",
            "options": question["options"] ?? [], "multiSelect": question["multiSelect"] ?? false,
          ])
        }
        out["questions"] = .array(questions)
      } else {
        out["input"] = request.input
        if let command = request.input["command"]?.stringValue { out["command"] = .string(command) }
        if let path = request.input["file_path"]?.stringValue { out["path"] = .string(path) }
        if let description = request.input["description"]?.stringValue {
          out["reason"] = .string(description)
        }
      }
      if let reason = request.request["decision_reason"]?.stringValue {
        out["decisionReason"] = .string(reason)
      }
      let rules = sessionRules(request: request.request)
      if request.toolName != "AskUserQuestion", !rules.isEmpty {
        out[AllowScope.payloadKey] = .string(AllowScope.session.rawValue)
        out[AllowScope.rulePayloadKey] = .string(ruleText(rules))
      }
    } else if request.subtype == "elicitation" {
      out["message"] = request.request["message"] ?? ""
    }
    return .object(out)
  }

  /// The allow rules a `can_use_tool` request suggests, each re-addressed to the session, so the rule
  /// lives in the process and no settings file is written. A suggested mode change or directory is
  /// left out: "Allow for session" grants the rule the card shows and nothing more (D-250).
  static func sessionRules(request: JSONValue) -> [JSONValue] {
    (request["permission_suggestions"]?.arrayValue ?? []).compactMap { suggestion in
      guard suggestion["type"]?.stringValue == "addRules", suggestion["behavior"]?.stringValue == "allow",
        let rules = suggestion["rules"]?.arrayValue, !rules.isEmpty,
        rules.allSatisfy({ $0["toolName"]?.stringValue?.isEmpty == false }),
        case .object(var update) = suggestion
      else { return nil }
      update["destination"] = "session"
      return .object(update)
    }
  }

  /// The rules as Claude Code writes them, `Bash(touch one.txt)` or a bare tool name.
  static func ruleText(_ updates: [JSONValue]) -> String {
    updates.flatMap { $0["rules"]?.arrayValue ?? [] }.map { rule in
      let tool = rule["toolName"]?.stringValue ?? ""
      guard let content = rule["ruleContent"]?.stringValue, !content.isEmpty else { return tool }
      return "\(tool)(\(content))"
    }.joined(separator: ", ")
  }

  static func errorCode(forAssistantError name: String) -> ErrorCode {
    switch name {
    case "authentication_failed", "unauthorized": return .authRequired
    case "rate_limit", "usage_limit", "billing_error": return .allowanceExceeded
    case "server_error", "overloaded", "connection_error": return .endpointUnavailable
    default: return .internalError
    }
  }

  /// Why Claude Code sends a request again: a rate limit, else a server's own error by its status, else the
  /// connection, for which there is no status.
  static func cause(ofRetry body: JSONValue) -> TurnFailure {
    if body["error"]?.stringValue == "rate_limit" { return .rateLimit }
    return body["error_status"]?.numberValue == nil ? .connection : .providerBusy
  }

  /// The cause of the error Claude Code last named in this turn, finer than its code (the Agent SDK's
  /// `SDKAssistantMessageError`).
  private func turnFailure() -> TurnFailure? {
    switch lastErrorName {
    case "rate_limit": return creditsRequired ? .billing : planRefuses ? .usageLimit : .rateLimit
    case "usage_limit": return .usageLimit
    case "billing_error": return .billing
    case "authentication_failed", "unauthorized", "cloud_credential_error": return .signedOut
    case "oauth_org_not_allowed", "account_on_hold": return .accountRefused
    case "model_not_found": return .modelUnavailable
    case "server_error", "overloaded": return .providerBusy
    case "connection_error": return .connection
    case "max_output_tokens": return .tooLong
    default: return nil
    }
  }

  private static func turnFailure(forResultSubtype subtype: String) -> TurnFailure? {
    switch subtype {
    case "error_max_budget_usd", "error_max_turns": return .runtimeLimit
    default: return nil
    }
  }

  static func errorCode(forResultSubtype subtype: String) -> ErrorCode {
    switch subtype {
    case "error_max_budget_usd": return .allowanceExceeded
    default: return .internalError
    }
  }

  /// Flatten Messages API content into text.
  static func text(of content: JSONValue?) -> String? {
    guard let content else { return nil }
    if let text = content.stringValue { return text }
    let parts = (content.arrayValue ?? []).compactMap { block -> String? in
      if block["type"]?.stringValue == "text" { return block["text"]?.stringValue }
      return nil
    }
    return parts.isEmpty ? nil : parts.joined(separator: "\n")
  }

  // MARK: - Transcript snapshots

  /// Items from the native transcript JSONL Claude Code writes (`user` and `assistant` lines).
  ///
  /// An assistant block is named as the stream names it, `<message id>#<index>`, so a reconcile finds
  /// the row the live turn wrote (D-238). The transcript writes one line per block, each carrying the
  /// message's id, so the index is the block's position among all of that message's blocks, counted
  /// across lines. A line with no message id falls back to the line's `uuid`.
  ///
  /// The task tools are folded as the live tracker folds them: one `taskList` item for each turn that
  /// changed the list, under the same id, and no tool rows. A turn begins at a user line with text.
  ///
  /// `agents`: each sub-agent's own transcript (`<session>/subagents/agent-<id>.jsonl`), keyed by the
  /// call that started it. Its steps follow that call, each naming it in `parentNativeItemId` as the
  /// live tracker names them, and an agent's call inside another agent's steps takes that agent's
  /// steps in turn. An agent whose call the history does not hold adds nothing.
  public static func snapshotItems(
    transcriptLines: [String], agents: [ClaudeAgentTranscript] = []
  ) -> [SnapshotItem] {
    var tasks = ClaudeTaskFold()
    let top = snapshotItems(lines: transcriptLines, parent: nil, tasks: &tasks)
    var steps: [String: [SnapshotItem]] = [:]
    for agent in agents where steps[agent.toolUseId] == nil {
      // An agent's task tools are its own, never the thread's list (the live tracker drops them too).
      var ownTasks = ClaudeTaskFold()
      steps[agent.toolUseId] = snapshotItems(lines: agent.lines, parent: agent.toolUseId, tasks: &ownTasks)
    }
    return attaching(steps, to: top)
  }

  static func attaching(_ steps: [String: [SnapshotItem]], to top: [SnapshotItem]) -> [SnapshotItem] {
    guard !steps.isEmpty else { return top }
    var placed: Set<String> = []
    func splice(_ items: [SnapshotItem]) -> [SnapshotItem] {
      var out: [SnapshotItem] = []
      for item in items {
        out.append(item)
        guard item.type == "toolUse", let id = item.nativeItemId, let children = steps[id],
          placed.insert(id).inserted
        else { continue }
        out.append(contentsOf: splice(children))
      }
      return out
    }
    return splice(top)
  }

  /// Strict imports validate each decoded row before projecting it. A failure anywhere in
  /// the file discards the projection. Linked agents each have a separate set of message IDs.
  static func snapshotItems(
    file: URL, parent: String?, session: NativeSessionRef?, strict: Bool, tasks: inout ClaudeTaskFold
  ) throws -> [SnapshotItem] {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var validation = ImportValidation()
    return try snapshotItems(parent: parent, tasks: &tasks) { consume in
      try forEachRecord(in: handle) { data in
        let row = (try? JSONCoding.decoder.decode(JSONValue.self, from: data)) ?? .null
        if strict { try validation.check(row, session: session) }
        consume(row)
      }
    }
  }

  private struct ImportValidation {
    var checkedDirectories: Set<String> = []
    var seen: Set<String> = []

    mutating func check(_ row: JSONValue, session: NativeSessionRef?) throws {
      let invalid = WorkspaceError(.protocolInvalid, "The Claude Code transcript is incomplete or malformed.")
      guard let type = row["type"]?.stringValue, !type.isEmpty else { throw invalid }
      guard type == "user" || type == "assistant", row["isMeta"]?.boolValue != true else { return }
      if let session {
        guard row["sessionId"]?.stringValue == session.nativeSessionId, let cwd = row["cwd"]?.stringValue
        else { throw invalid }
        if checkedDirectories.insert(cwd).inserted { try session.checkImportDirectory(cwd) }
      }
      guard let uuid = row["uuid"]?.stringValue, !uuid.isEmpty, seen.insert(uuid).inserted,
        let message = row["message"], message["role"] == nil || message["role"]?.stringValue == type,
        let content = message["content"]
      else { throw invalid }
      if type == "user", content.stringValue != nil { return }
      guard let blocks = content.arrayValue, !blocks.isEmpty else { throw invalid }
      for block in blocks {
        guard let kind = block["type"]?.stringValue, !kind.isEmpty else { throw invalid }
        switch kind {
        case "text", "thinking":
          guard block[kind]?.stringValue != nil else { throw invalid }
        case "tool_use":
          guard block["id"]?.stringValue?.isEmpty == false, block["name"]?.stringValue?.isEmpty == false
          else { throw invalid }
        case "tool_result":
          guard block["tool_use_id"]?.stringValue?.isEmpty == false,
            let result = block["content"],
            block["is_error"] == nil || block["is_error"]?.boolValue != nil
          else { throw invalid }
          if result.stringValue != nil { continue }
          guard let parts = result.arrayValue else { throw invalid }
          for part in parts {
            guard let kind = part["type"]?.stringValue, !kind.isEmpty,
              kind != "text" || part["text"]?.stringValue != nil
            else { throw invalid }
          }
        default: continue
        }
      }
    }
  }

  /// One transcript's items. `parent`: the call of the sub-agent whose transcript this is; its prompt
  /// (a user line) makes no row, and every item names the call.
  private static func snapshotItems(
    lines transcriptLines: [String], parent: String?, tasks: inout ClaudeTaskFold
  ) -> [SnapshotItem] {
    snapshotItems(parent: parent, tasks: &tasks) { consume in
      for line in transcriptLines {
        if let row = try? JSONCoding.decoder.decode(JSONValue.self, from: Data(line.utf8)) { consume(row) }
      }
    }
  }

  private static func snapshotItems(
    parent: String?, tasks: inout ClaudeTaskFold, read: (_ consume: (JSONValue) -> Void) throws -> Void
  ) rethrows -> [SnapshotItem] {
    var items: [SnapshotItem] = []
    func place(_ list: SnapshotItem?, in items: inout [SnapshotItem]) {
      guard let list else { return }
      if let index = items.firstIndex(where: { $0.nativeItemId == list.nativeItemId }) {
        items[index] = list
      } else {
        items.append(list)
      }
    }
    var blocksSeen: [String: Int] = [:]
    try read { value in
      guard let type = value["type"]?.stringValue, type == "user" || type == "assistant",
        value["isMeta"]?.boolValue != true
      else { return }
      let uuid = value["uuid"]?.stringValue ?? UUID().uuidString
      let content = value["message"]?["content"]
      // A compaction summary is a user line with text in the middle of a turn, not a turn.
      let beginsTurn = value["isCompactSummary"]?.boolValue != true
      if type == "user", let text = content?.stringValue {
        if parent != nil { return }
        if beginsTurn { tasks.beginTurn() }
        items.append(
          SnapshotItem(
            nativeItemId: uuid, role: "user", type: "userMessage", payload: ["text": .string(text)]))
        return
      }
      let messageId = type == "assistant" ? value["message"]?["id"]?.stringValue : nil
      for (index, block) in (content?.arrayValue ?? []).enumerated() {
        let id: String
        if let messageId {
          id = "\(messageId)#\(blocksSeen[messageId, default: 0])"
          blocksSeen[messageId, default: 0] += 1
        } else {
          id = "\(uuid)#\(index)"
        }
        switch block["type"]?.stringValue {
        case "thinking":
          guard type == "assistant" else { continue }
          items.append(
            SnapshotItem(
              nativeItemId: id, role: "assistant", type: "thinking",
              payload: ["text": block["thinking"] ?? ""]))
        case "text":
          if type == "user" {
            if parent != nil { continue }
            if beginsTurn { tasks.beginTurn() }
            items.append(
              SnapshotItem(
                nativeItemId: id, role: "user", type: "userMessage", payload: ["text": block["text"] ?? ""]))
          } else {
            items.append(
              SnapshotItem(
                nativeItemId: id, role: "assistant", type: "agentMessage",
                payload: ["text": block["text"] ?? ""]))
          }
        case "tool_use":
          guard let toolId = block["id"]?.stringValue else { continue }
          let name = block["name"]?.stringValue ?? "tool"
          if tasks.recordUse(block, parent: parent) { continue }
          var body: [String: JSONValue] = [
            "id": .string(toolId), "name": .string(name), "input": block["input"] ?? .null,
            "status": "inProgress",
          ]
          if let command = block["input"]?["command"]?.stringValue { body["command"] = .string(command) }
          if agentToolNames.contains(name) {
            body["agent"] = true
            body["title"] = .string(agentTitle(input: block["input"] ?? .null))
          }
          items.append(
            SnapshotItem(nativeItemId: toolId, role: "tool", type: "toolUse", payload: .object(body)))
        case "tool_result":
          guard let toolId = block["tool_use_id"]?.stringValue else { continue }
          if tasks.owns(toolUseId: toolId) {
            place(
              tasks.result(
                toolUseId: toolId, text: text(of: block["content"]) ?? "",
                isError: block["is_error"]?.boolValue == true), in: &items)
            continue
          }
          guard let index = items.lastIndex(where: { $0.nativeItemId == toolId }) else { continue }
          var body = items[index].payload.objectValue ?? [:]
          body["status"] = block["is_error"]?.boolValue == true ? "failed" : "completed"
          body["output"] = .string(text(of: block["content"]) ?? "")
          items[index].payload = .object(body)
        default:
          continue
        }
      }
    }
    guard let parent else { return items }
    return items.map { item in
      var item = item
      if var body = item.payload.objectValue {
        body["parentNativeItemId"] = .string(parent)
        item.payload = .object(body)
      }
      return item
    }
  }
}

/// A sub-agent's own transcript, as Claude Code keeps it beside the session's: its lines, and the
/// call that started it (`toolUseId` in `agent-<id>.meta.json`).
public struct ClaudeAgentTranscript: Sendable, Equatable {
  public var toolUseId: String
  public var lines: [String]
  public init(toolUseId: String, lines: [String]) {
    self.toolUseId = toolUseId
    self.lines = lines
  }
}
