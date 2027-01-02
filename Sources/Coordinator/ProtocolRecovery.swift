import B4Adapter
import Foundation
import WorkspaceProtocol
import WorkspaceStorage

protocol ProtocolRecoveryTransport: ProtocolOperationTransport {
  func history(thread: UUID, before: String) async throws -> [AgentProtocol.B4ThreadState]
  func observe(threadID: String, body: AgentProtocol.Value) async throws -> AgentProtocolClient.Observation
}

extension AgentProtocolClient: ProtocolRecoveryTransport {}

struct RecoveredProtocolThread: Sendable {
  let projection: StagedProtocolProjection
  let replay: AgentProtocol.Replay
  let anchor: String
  let revision: String
}

extension SessionService {
  static var recoveryRefusal: WorkspaceError {
    WorkspaceError(.protocolInvalid, "Refresh the authorized thread before using its protocol state.")
  }

  /// Called only by the staged owner. No runtime route, RPC or background launch is installed.
  func recoverStagedProtocolThread(
    connectionId: String, threadId: String, coverage: ProtocolProjectionCoverage, via link: StagedProtocolLink
  ) async throws -> RecoveredProtocolThread {
    try await recoverProtocolImage(
      connectionId: connectionId, threadId: threadId, coverage: coverage, via: link
    ).thread
  }

  struct RecoveryResult: Sendable {
    let thread: RecoveredProtocolThread
    let recovery: AgentProtocol.Recovery?
    let prompts: [ProtocolPrompt]
    let policy: AgentProtocol.PermissionPolicy?
  }

  func recoverProtocolImage(
    connectionId: String, threadId: String, coverage: ProtocolProjectionCoverage,
    via link: StagedProtocolLink, minimum: UInt64 = 0, expected: ProtocolProjectionPrecondition? = nil,
    observer: UUID? = nil,
    genericInterrupt: String? = nil, quietImage: RecoveryResult? = nil
  ) async throws -> RecoveryResult {
    let profile = try await recoveryProfile(connectionId: connectionId, threadId: threadId)
    let admission = profile.admission
    let fence = try db.protocolRecoveryFence(
      profile: profile.profile, threadId: threadId, admission: admission, expected: expected)
    guard let native = UUID(uuidString: fence.owner.nativeThreadId),
      native.uuidString.lowercased() == fence.owner.nativeThreadId
    else { throw Self.recoveryRefusal }
    let peer = try operationTransport(profile, link)
    let image: AgentProtocol.Thread
    do {
      image = try await peer.thread(id: native)
    } catch  where observer != nil && Self.outageWait(for: error) != nil {
      throw error
    } catch { throw Self.recoveryRefusal }
    guard image.threadID == native, !closing,
      !Task.isCancelled, link.online(), observer == nil || protocolObservers[Data(threadId.utf8)] == observer
    else { throw Self.recoveryRefusal }
    let recovery: AgentProtocol.Recovery?
    let epoch: ProtocolProjectionEpoch
    if profile.profile.peerProfile == .b4 {
      guard
        let current = try? JSONDecoder().decode(
          AgentProtocol.B4Thread.self, from: JSONEncoder().encode(image)
        ).recovery, current.throughSeq.rawValue >= minimum
      else { throw Self.recoveryRefusal }
      // A final frame and EOF can both wake the reader. Reinstalling the very same
      // pause can invalidate an answer between its capability read and its claim.
      // An explicit answer always gets a new policy check (no quietImage).
      if let quietImage, let prior = quietImage.recovery,
        fence.revision == quietImage.thread.projection.precondition.revision,
        current.turn?.state == prior.turn?.state,
        current.generation == prior.generation, current.throughSeq == prior.throughSeq,
        current.revision.utf8.elementsEqual(prior.revision.utf8)
      {
        try db.requireRecovery(quietImage.thread.projection.precondition, admission: admission)
        return quietImage
      }
      epoch = .b4(current.generation.rawValue.uuidString.lowercased())
      recovery = current
    } else {
      epoch = .local(fence.localEpoch ?? UUID().uuidString.lowercased())
      recovery = nil
    }
    let replay = try AgentProtocol.Replay(
      recovery: recovery, channels: coverage.channels, namespaces: coverage.namespaces)
    let anchor = recovery?.history.anchor ?? "standard"
    let revision = recovery?.revision ?? "standard"
    var policy: AgentProtocol.PermissionPolicy?
    if let recovery, let selected = profile.profile.agentId, recovery.run?.reason == .permission,
      recovery.run?.agentID.utf8.elementsEqual(selected.utf8) == true,
      recovery.pending.contains(where: { $0.metadata.status == .waiting || $0.metadata.status == .expired })
    {
      // Refresh capabilities under the same admission as the snapshot. Missing capabilities
      // keep the prompt visible but cannot authorize a decision.
      _ = try db.protocolRecoveryFence(
        profile: profile.profile, threadId: threadId, admission: admission, expected: expected)
      try admission.requireAccount()
      guard let source = peer as? any ProtocolRecoveryTransport else { throw Self.recoveryRefusal }
      let agent: AgentProtocol.Agent
      do {
        agent = try await source.agent(id: selected)
      } catch  where observer != nil && Self.outageWait(for: error) != nil {
        // The prompt is there. An observer reads again for it, as after an outage of the thread's read.
        throw error
      } catch { throw Self.recoveryRefusal }
      guard !closing, !Task.isCancelled, link.online() else { throw Self.recoveryRefusal }
      policy = AgentProtocol.PermissionPolicy(agent: agent, selected: selected)
    }
    let prompts = try Self.prompts(
      recovery, policy: policy, threadId: threadId, genericInterrupt: genericInterrupt, fence: fence)
    let running = recovery?.runningSegment
    let messages = try Self.recoveryMessages(
      image.messages ?? [], coverage, activity: recovery?.activity ?? [], running: running,
      turn: recovery?.turn)
    let coversMessages =
      image.messages != nil && coverage.channels.contains("messages") && coverage.namespaces.contains([])
    let page = ProtocolHistoryPage(
      anchor: anchor, revision: revision, before: nil, next: recovery?.history.nextBefore,
      image: try Self.privateImage(image, recovery), messages: messages, coversMessages: coversMessages)
    let segments =
      coverage.namespaces.contains([]) ? try Self.recoverySegments(recovery, messages: messages) : []
    let state: ProtocolProjectionPrecondition
    do {
      state = try db.installProtocolRecovery(
        fence, admission: admission, epoch: epoch, coverage: coverage, through: replay.through, page: page,
        segments: segments, prompts: prompts, runningRoot: running?.turnID.rawValue.uuidString.lowercased(),
        effectsUncertain: recovery?.hasUncertainEffects == true)
    } catch {
      // An answer can win while the observer awaits GET. Resubscribe only if the same
      // binding and filters survived and another committed hydration superseded this one.
      if observer != nil,
        let latest = try? db.protocolRecoveryFence(
          profile: profile.profile, threadId: threadId, admission: admission, expected: expected),
        latest.revision != fence.revision
      {
        throw AgentProtocolDiagnostic.resyncRequired
      }
      throw error
    }
    let prepared = StagedProtocolProjection(
      precondition: state, session: ObjectIdentifier(self), admission: admission)
    let result = RecoveredProtocolThread(
      projection: prepared, replay: replay, anchor: anchor, revision: revision)
    try? await context.eventLog.publishProtocolProjection(database: db, state: state, admission: admission)
    return RecoveryResult(thread: result, recovery: recovery, prompts: prompts, policy: policy)
  }

  private static func privateImage(
    _ thread: AgentProtocol.Thread, _ recovery: AgentProtocol.Recovery?
  ) throws -> Data {
    // Pending authority has its own protected table. Never archive the entire Thread envelope here.
    var image: AgentProtocol.Object = [
      "values": .object(thread.values ?? [:]),
      "messages": .array((thread.messages ?? []).map { .object($0.raw) }),
    ]
    if let recovery {
      for key in ["checkpoint", "turn", "run", "activity", "throughSeq", "history", "revision"] {
        image[key] = recovery.raw[key]
      }
    }
    return try JSONEncoder().encode(image)
  }

  private static func recoveryMessages(
    _ messages: [AgentProtocol.Message], _ coverage: ProtocolProjectionCoverage,
    activity: [AgentProtocol.Activity], running: AgentProtocol.RunSummary? = nil,
    turn: AgentProtocol.TurnSummary? = nil
  ) throws -> [ProtocolProjectionPresentation] {
    guard coverage.channels.contains("messages"), coverage.namespaces.contains([]) else { return [] }
    var seen = Set<Data>()
    let facts = Dictionary(
      activity.filter { $0.type == "message" && $0.namespace.isEmpty }.map { (Data($0.id.utf8), $0) },
      uniquingKeysWith: { $0.sourceSeq.rawValue > $1.sourceSeq.rawValue ? $0 : $1 })
    var result: [ProtocolProjectionPresentation] = []
    for message in messages {
      // Id-less messages are preserved in the private snapshot without guessing a durable identity.
      guard let id = message.id else { continue }
      guard !id.isEmpty, seen.insert(Data(id.utf8)).inserted else { throw recoveryRefusal }
      let role = DisplayItemRole(rawValue: message.role) ?? .system
      let content: ProtocolProjectionPresentation.Content
      if role == .tool {
        content = .tool(name: message.displayToolName, status: message.displayToolStatus)
      } else if let body = message.content.publicText, role == .assistant || role == .user {
        content = .text(body)
      } else {
        content = .unknown
      }
      let fact = facts[Data(id.utf8)]
      result.append(
        ProtocolProjectionPresentation(
          nativeItemId: id, role: role, content: content,
          partial: fact?.state == .open || fact?.state == .interrupted,
          live: fact?.isLive(in: turn) == true,
          effectsUncertain: fact?.effectsUncertain == true))
    }
    // A checkpoint can get ahead of the last buffered deltas. Until the host supplies
    // the final messageId, show the live draft only. Keep the entire private image
    // and never merge identities or deduplicate settled messages by their text.
    if let running, let live = result.dropLast().last, let tail = result.last,
      live.role == .assistant, tail.role == .assistant,
      case .text(let prefix) = live.content, !prefix.isEmpty,
      case .text(let body) = tail.content, body.utf8.starts(with: prefix.utf8),
      let draftID = messages.dropLast().last?.id, let tailID = messages.last?.id,
      let draft = facts[Data(draftID.utf8)], draft.state == .open,
      draft.runID == running.runID, draft.turnID == running.turnID,
      case .string(let target) = draft.payload["messageId"], target.utf8.elementsEqual(draftID.utf8),
      facts[Data(tailID.utf8)] == nil,
      !facts.values.contains(where: { item in
        guard case .string(let id) = item.payload["messageId"] else { return false }
        return id.utf8.elementsEqual(tailID.utf8)
      })
    {
      result.removeLast()
    }
    return result
  }

  private static func recoverySegments(
    _ recovery: AgentProtocol.Recovery?, messages: [ProtocolProjectionPresentation]
  ) throws -> [ProtocolProjectionSegment] {
    guard let recovery, let run = recovery.run else { return [] }
    guard recovery.turn?.currentRunID == run.runID, recovery.turn?.turnID == run.turnID else {
      throw recoveryRefusal
    }
    let ids = Set(
      recovery.activity.filter { $0.type == "message" && $0.namespace.isEmpty && $0.runID == run.runID }
        .map { Data($0.id.utf8) })
    return [
      ProtocolProjectionSegment(
        namespace: [], nativeRunId: run.runID.rawValue.uuidString.lowercased(),
        rootRunId: run.turnID.rawValue.uuidString.lowercased(),
        predecessorRunId: run.previousRunID?.rawValue.uuidString.lowercased(),
        facts: try ProtocolProjectionJSON(utf8: JSONEncoder().encode(run)),
        presentation: messages.filter { ids.contains(Data($0.nativeItemId.utf8)) })
    ]
  }

  func recoveryTransport(
    _ current: RecoveredProtocolThread, _ link: StagedProtocolLink, observing: Bool = false
  ) throws -> any ProtocolRecoveryTransport {
    let prepared = current.projection
    let owner = prepared.precondition.owner
    guard !closing, prepared.session == ObjectIdentifier(self),
      let staged = stagedProtocolProfiles[Data(owner.connectionId.utf8)]
    else { throw Self.recoveryRefusal }
    try db.requireRecovery(prepared.precondition, admission: prepared.admission)
    guard
      let peer = try operationTransport(staged, link, observing: observing) as? any ProtocolRecoveryTransport
    else {
      throw Self.recoveryRefusal
    }
    return peer
  }

  func loadStagedProtocolHistory(
    _ current: RecoveredProtocolThread, via link: StagedProtocolLink
  ) async throws -> Bool {
    let prepared = current.projection
    let state = prepared.precondition
    guard let generation = current.replay.generation,
      let native = UUID(uuidString: state.owner.nativeThreadId)
    else { throw Self.recoveryRefusal }
    let peer = try recoveryTransport(current, link)
    guard
      let before = try db.protocolHistoryCursor(state, admission: prepared.admission, anchor: current.anchor)
    else { return false }
    let rows: [AgentProtocol.B4ThreadState]
    do {
      rows = try await peer.history(thread: native, before: before)
    } catch let failure as AgentProtocolRESTFailure {
      guard failure.diagnostic == .historyChanged || failure.diagnostic == .historyExpired else {
        throw failure
      }
      throw AgentProtocolDiagnostic.resyncRequired
    } catch AgentProtocolTransportError.http(let status, _) where status == 409 || status == 410 {
      throw AgentProtocolDiagnostic.resyncRequired
    }
    guard !closing, !Task.isCancelled, let last = rows.last else { throw Self.recoveryRefusal }
    var fragments = Set<String>()
    var messages: [ProtocolProjectionPresentation] = []
    for row in rows {
      let page = row.history
      let namespace = try JSONEncoder().encode(page.namespace).base64EncodedString()
      let fragment =
        "\(namespace).\(row.state.checkpoint.checkpointID).\(page.lineage.fragmentIndex.rawValue)"
      guard page.generation.rawValue == generation, page.revision.utf8.elementsEqual(current.revision.utf8),
        page.history.anchor.utf8.elementsEqual(current.anchor.utf8),
        page.history.complete == (page.history.nextBefore == nil),
        page.lineage.checkpointID.rawValue == row.state.checkpoint.checkpointID,
        page.namespace.map({ Data($0.utf8) }) == page.lineage.namespace.map({ Data($0.utf8) }),
        page.throughSeq.rawValue <= current.replay.through,
        fragments.insert(fragment).inserted
      else { throw Self.recoveryRefusal }
      if page.namespace.isEmpty {
        messages += try Self.recoveryMessages(
          row.state.messages ?? [], state.coverage, activity: page.activity)
      }
    }
    let page = ProtocolHistoryPage(
      anchor: current.anchor, revision: current.revision, before: before,
      next: last.history.history.nextBefore,
      image: try JSONEncoder().encode(rows), messages: messages)
    try db.appendProtocolHistory(state, admission: prepared.admission, page: page)
    try? await context.eventLog.publishProtocolProjection(
      database: db, state: state, admission: prepared.admission)
    return true
  }

  /// One owner per thread. A filtered event is a signal to read a coherent replacement image.
  /// Its event ID alone never advances the durable cursor. A resync always goes through GET.
  func observeStagedProtocolThread(
    connectionId: String, threadId: String, coverage: ProtocolProjectionCoverage,
    via link: StagedProtocolLink, conversation: ProtocolConversation? = nil, reconcileOnOpen: Bool = true
  ) async throws {
    let key = Data(threadId.utf8)
    let token = UUID()
    guard protocolObservers[key] == nil else { throw Self.recoveryRefusal }
    protocolObservers[key] = token
    defer { if protocolObservers[key] == token { protocolObservers[key] = nil } }
    var expected: ProtocolProjectionPrecondition?
    var resyncs = 0
    var reconnects = 0
    while true {
      guard !closing, !Task.isCancelled, protocolObservers[key] == token else { throw Self.recoveryRefusal }
      let retry = resyncs < Self.observeAttempts - 1
      do {
        var image = try await recoverProtocolImage(
          connectionId: connectionId, threadId: threadId, coverage: coverage, via: link,
          expected: expected, observer: token
        )
        var current = image.thread
        let reconcileInitial = reconcileOnOpen || expected != nil
        expected = current.projection.precondition
        let replay = current.replay
        let peer = try recoveryTransport(current, link, observing: true)
        if let conversation, let runs = peer as? any ProtocolRunTransport {
          defer { conversation.update(nil) }
          try await observeRuns(
            conversation, runs: runs, initial: image, observer: token, reconnects: &reconnects,
            reconcileInitial: reconcileInitial)
          return
        }
        let stream = try await peer.observe(
          threadID: current.projection.precondition.owner.nativeThreadId, body: replay.body)
        defer {
          conversation?.update(nil)
          if protocolObservers[key] == token { protocolObserverCancellations[key] = nil }
          stream.cancel()
        }
        guard !closing, protocolObservers[key] == token else { throw Self.recoveryRefusal }
        protocolObserverCancellations[key] = stream.cancel
        conversation?.update(image)
        if resyncs > 0 || reconnects > 0, let conversation, image.recovery?.run?.phase == .settled {
          try? await reconcileProtocolReceipts(image, via: conversation)
        }
        for try await event in stream.events {
          try Task.checkCancellation()
          guard let minimum = try replay.next(event.frame, after: current.replay.through) else { continue }
          var interrupt: String?
          if replay.generation == nil, case .event(let signal) = event.frame,
            signal.method == "input.requested", case .string(let id) = signal.params["data"]?["interruptId"]
          {
            interrupt = id
          }
          image = try await recoverProtocolImage(
            connectionId: connectionId, threadId: threadId, coverage: coverage, via: link,
            minimum: minimum, expected: expected, observer: token, genericInterrupt: interrupt
          )
          guard !closing, protocolObservers[key] == token else { throw Self.recoveryRefusal }
          current = image.thread
          expected = current.projection.precondition
          if current.replay.generation != replay.generation { throw AgentProtocolDiagnostic.resyncRequired }
          // Reset only after verified progress. Repeated empty streams must exhaust the budget.
          reconnects = 0
          if let conversation {
            conversation.update(image)
            if image.recovery?.run?.phase == .settled {
              try? await reconcileProtocolReceipts(image, via: conversation)
            }
          }
        }
        // A passive subscription has no successful end while its owner is still open.
        if conversation != nil { throw AgentProtocolTransportError.unavailable(code: nil) }
        return
      } catch let failure as AgentProtocolRESTFailure
        where retry && failure.status == 409 && Self.observeRetried.contains(failure.diagnostic)
      {
        // The thread moved between the GET and subscribe, or its generation turned over.
        guard case .b4 = expected?.epoch else { throw Self.recoveryRefusal }
        try await Task.sleep(for: Self.observeBackoff(resyncs))
      } catch AgentProtocolTransportError.http(status: 409, _) where retry {
        guard case .b4 = expected?.epoch else { throw Self.recoveryRefusal }
        try await Task.sleep(for: Self.observeBackoff(resyncs))
      } catch AgentProtocolDiagnostic.resyncRequired where retry {
        // A concurrent image won. Read it again without delaying.
      } catch {
        guard conversation != nil, case .b4 = expected?.epoch, !closing, !Task.isCancelled,
          protocolObservers[key] == token, let delay = Self.reconnectDelay(for: error, attempt: reconnects)
        else { throw error }
        reconnects += 1
        try await Task.sleep(for: delay)
        continue
      }
      resyncs += 1
    }
  }

  /// Only transient failures of passive reads qualify. Honor the server's minimum wait or
  /// give up if it exceeds our limit. Seven retries cover a short restart even without a hint.
  static func reconnectDelay(for error: any Error, attempt: Int) -> Duration? {
    guard (0..<7).contains(attempt), let wait = outageWait(for: error) else { return nil }
    let delay = max(min(observeBackoff(attempt), .seconds(2)), wait)
    return delay <= .seconds(5) ? delay : nil
  }

  /// The least time the server asks for before another read, for a failure that passes; nil for a refusal.
  static func outageWait(for error: any Error) -> Duration? {
    switch error {
    case AgentProtocolTransportError.unavailable: .zero
    case AgentProtocolTransportError.http(status: 503, let wait): wait ?? .zero
    case let failure as AgentProtocolRESTFailure
    where failure.status == 503 && failure.diagnostic == .storageUnavailable:
      failure.retryAfter ?? .zero
    default: nil
    }
  }

  /// A subscribe refused as stale is read again and retried, at most this many times in all.
  static let observeAttempts = 3
  static let observeRetried: Set<AgentProtocolDiagnostic> = [.resyncRequired, .staleGeneration]
  static func observeBackoff(_ attempt: Int) -> Duration { .milliseconds(100 << attempt) }
}

private extension AgentProtocol.Message {
  // Only the tool identifier and a known outcome can cross into the synced transcript.
  var displayToolName: String {
    guard case .string(let name) = raw["name"], !name.isEmpty, name.utf8.count <= 128,
      name.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil
    else { return "Tool" }
    return name
  }

  var displayToolStatus: ProtocolProjectionPresentation.ToolStatus? {
    // A successful tool message can carry a refusal. Prefer the versioned step over
    // the envelope status and never infer success from the presence of a result.
    if let step = raw["additional_kwargs"]?["b4_step"] ?? metadata?["b4.step"] {
      guard step["v"] == .integer(1) else { return nil }
      switch step["status"] {
      case .string("completed"): return .completed
      case .string("failed"): return .failed
      case .string("denied"): return .declined
      case .string("cancelled"): return .stopped
      case .string("running"): return .inProgress
      default: return nil
      }
    }
    switch raw["status"] {
    case .string("error"): return .failed
    case .string("success"): return .completed
    default: return nil
    }
  }
}

extension AgentProtocol.Recovery {
  fileprivate var runningSegment: AgentProtocol.RunSummary? {
    guard let run, let turn, turn.state == .running, turn.turnID == run.turnID,
      turn.currentRunID == run.runID, run.status == .pending, run.phase != .settled,
      run.reason == nil, run.continuation == .none, turn.continuation == .none,
      pending.isEmpty, maintenance == nil
    else { return nil }
    return run
  }

  /// B4 marks open tools uncertain even while parked for consent. A resume writes the
  /// completion on another run and leaves the parked record in the activity history.
  var hasUncertainEffects: Bool {
    if run?.effectsUncertain == true { return true }
    return activity.contains { item in
      guard item.effectsUncertain else { return false }
      guard item.type == "tool", item.state == .open, item.runID != nil,
        let call = item.toolCallID
      else { return true }
      return !awaitsConsent(item, call) && !resumedAfterConsent(item, call)
    }
  }

  private func awaitsConsent(_ item: AgentProtocol.Activity, _ call: String) -> Bool {
    guard let run, run.reason == .permission, run.phase == .settled, turn?.state == .waiting,
      item.runID == run.runID, item.turnID == run.turnID
    else { return false }
    return pending.contains { input in
      let payload = input.data.payload
      guard input.metadata.status == .waiting, input.runID == run.runID, input.turnID == run.turnID,
        item.matchesNamespace(input.namespace),
        payload["type"] == .string("b4.permission"), payload["v"] == .integer(1),
        payload["request"]?["kind"] == .string("tool"),
        case .string(let requested) = payload["request"]?["toolCallId"]
      else { return false }
      return requested.utf8.elementsEqual(call.utf8)
    }
  }

  private func resumedAfterConsent(_ item: AgentProtocol.Activity, _ call: String) -> Bool {
    guard
      let pause = activity.first(where: {
        $0.type == "outcome" && $0.state == .interrupted && !$0.effectsUncertain
          && $0.runID == item.runID && $0.turnID == item.turnID
          && $0.sourceSeq.rawValue > item.sourceSeq.rawValue && $0.payload["reason"] == .string("permission")
      })
    else { return false }
    // On a direct resume the paused record is still open until the successor
    // publishes the tool result. Check any new tool activity independently.
    if let run, let turn, run.previousRunID == item.runID, run.runID != item.runID,
      run.turnID == item.turnID, turn.turnID == run.turnID, turn.currentRunID == run.runID,
      turn.state == .running, run.status == .pending, run.phase != .settled,
      run.reason == nil, run.continuation == .none, turn.continuation == .none
    {
      return true
    }
    return activity.contains { result in
      result.type == "tool" && result.state == .completed && !result.effectsUncertain
        && result.turnID == item.turnID && result.runID != nil && result.runID != item.runID
        && result.sourceSeq.rawValue > pause.sourceSeq.rawValue && item.matchesNamespace(result.namespace)
        && result.toolCallID?.utf8.elementsEqual(call.utf8) == true
    }
  }
}

extension AgentProtocol.Activity {
  /// Whether this record is still being written: it is open, and the turn it belongs to goes on. A turn that
  /// ended can leave its record open, so the record alone does not say. `runningSegment` will not do: it is
  /// nil while an approval is pending, when the reply is still live.
  func isLive(in turn: AgentProtocol.TurnSummary?) -> Bool {
    guard let turn, state == .open, turnID == turn.turnID else { return false }
    return turn.state == .running || turn.state == .waiting
  }
}

private extension AgentProtocol.Activity {
  var toolCallID: String? {
    guard !id.isEmpty, case .string(let call) = payload["toolCallId"], call.utf8.elementsEqual(id.utf8)
    else { return nil }
    return call
  }

  func matchesNamespace(_ other: [String]) -> Bool {
    namespace.elementsEqual(other, by: { $0.utf8.elementsEqual($1.utf8) })
  }
}
