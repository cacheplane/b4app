import B4Adapter
import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

/// Only an enrolled owner with a matching passive observer can supply readiness.
/// No production factory, startup drain or RPC enables the transport.
struct StagedProtocolLink: Sendable {
  let online: @Sendable () -> Bool
  let observing: @Sendable (String, UUID, ProtocolProjectionEpoch) -> Bool
  let receiptSeconds: UInt64?
  let transport: @Sendable (AgentProtocolClient) -> any ProtocolOperationTransport
}

protocol ProtocolOperationTransport: Sendable {
  func agent(id: String) async throws -> AgentProtocol.Agent
  func createThread(_ request: AgentProtocol.ThreadCreateRequest) async throws -> AgentProtocol.Thread
  func thread(id: UUID) async throws -> AgentProtocol.Thread
  func run(id: UUID) async throws -> AgentProtocol.Run
  func lookupOperation(_ query: AgentProtocol.OperationLookupRequest) async throws -> [AgentProtocol.B4Run]
  func command(threadID: String, command: AgentProtocol.Command) async throws -> AgentProtocolFrame
  func cancelRun(id: UUID, wait: Bool) async throws
}

/// The live B4 client has a Run observer and a REST admission path. Legacy staged
/// transports exercise the command grammar separately. A failed Run never falls back.
protocol ProtocolRunTransport: ProtocolOperationTransport {
  func submitRun(_ submission: AgentProtocol.RunSubmission) async throws -> AgentProtocol.B4Run
  func followRun(_ run: UUID, changed: @Sendable () -> Void) async throws
}

extension AgentProtocolClient: ProtocolRunTransport {}

enum ProtocolAttempt: Sendable { case submit, check, retry }

extension SessionService {
  private static let operationRefusal = WorkspaceError(
    .unsupportedCapability, "This protocol operation is unavailable. Recheck the account and connection.")

  func operationTransport(
    _ staged: StagedProtocolProfile, _ link: StagedProtocolLink, observing: Bool = false,
    stopDeadline: TimeInterval? = nil
  ) throws -> any ProtocolOperationTransport {
    guard !closing, link.online(), !Task.isCancelled else { throw Self.operationRefusal }
    try staged.admission.requireAccount()
    let profile = staged.profile
    let authentication: AgentProtocolClient.Authentication
    switch profile.authMode {
    case .some(.none): authentication = .none
    case .some(.bearer), .some(.header):
      guard let raw = profile.authReference, let reference = SecretRef(rawValue: raw) else {
        throw Self.operationRefusal
      }
      if let name = profile.authHeaderName {
        authentication = .header(name: name, reference: reference)
      } else {
        authentication = .bearer(reference)
      }
    case nil: throw Self.operationRefusal
    }
    // B4 sends a heartbeat every 15 seconds. Allow a missed heartbeat plus jitter
    // on passive subscriptions only. Keep Stop bound to its original deadline.
    let idle: TimeInterval = observing && profile.peerProfile == .b4 ? 35 : 15
    let timeout = stopDeadline.map { $0 - ProcessInfo.processInfo.systemUptime } ?? idle
    guard timeout > 0 else { throw Self.operationRefusal }
    return link.transport(
      try AgentProtocolClient(
        baseURL: profile.target, authentication: authentication,
        decodingPolicy: profile.peerProfile == .b4 ? .negotiatedB4V1 : .generic,
        secretStore: context.secretStore, timeout: timeout))
  }

  /// Supply the same creation UUID on explicit retry. No mutable metadata is sent or merged.
  func createStagedProtocolThread(
    connectionId: String, id: UUID, localID: String? = nil, title: String? = nil, via link: StagedProtocolLink
  ) async throws -> ConversationThread {
    guard !closing, !Task.isCancelled, link.online(),
      let staged = stagedProtocolProfiles[Data(connectionId.utf8)], let scope = staged.profile.nativeScope,
      protocolOperationsInFlight.insert(id).inserted
    else { throw Self.operationRefusal }
    defer { protocolOperationsInFlight.remove(id) }
    let native = id.uuidString.lowercased()
    guard localID == nil || localID == native else { throw Self.operationRefusal }
    var thread = ConversationThread(
      id: localID ?? "protocol.thread." + native, connectionId: connectionId, nativeThreadId: native,
      nativeScope: scope, context: staged.profile.agentId)
    if let title { thread.title = title }
    thread.environmentId = staged.profile.environmentId
    let request = AgentProtocol.ThreadCreateRequest(threadID: id)
    let intent = ProtocolIntent(
      id: id, kind: .create, target: nil, payload: try Self.operationBody(request.body))
    let state = try db.protocolCreation(
      profile: staged.profile, thread: thread, intent: intent, admission: staged.admission)
    if state.status != .created {
      let peer = try operationTransport(staged, link)
      guard let created = try? await peer.createThread(request), created.threadID == id, !closing else {
        throw Self.operationRefusal
      }
      _ = try db.protocolCreation(
        profile: staged.profile, thread: thread, intent: intent, admission: staged.admission,
        resolution: ProtocolResolution(.created))
    }
    guard let saved = try db.thread(id: thread.id) else { throw Self.operationRefusal }
    return saved
  }

  /// The `run.b4.controls` flag a B4 action needs: a steer is an injection, a fork a fork (D-293).
  /// A start and a stop need none.
  private static func control(of action: AgentProtocol.Action) -> String? {
    switch action {
    case .inject: "injection"
    case .fork: "fork"
    case .start, .stop: nil
    }
  }

  /// A new steer or fork goes only to an agent whose host offers it now: the agent's descriptor is read
  /// just before the submission, since a host's controls can change when it restarts (a reduced host
  /// offers fewer). Nothing is stored or sent when it does not; an unreadable descriptor refuses too.
  private func requireControl(
    _ control: String, agent: String, staged: StagedProtocolProfile, link: StagedProtocolLink
  ) async throws {
    let peer = try operationTransport(staged, link)
    guard let descriptor = try? await peer.agent(id: agent),
      descriptor.agentID.utf8.elementsEqual(agent.utf8),
      !closing, !Task.isCancelled, link.online()
    else { throw Self.operationRefusal }
    guard descriptor.capabilities["run.b4.controls"]?[control] == .bool(true) else {
      throw WorkspaceError(
        .unsupportedCapability,
        control == "injection"
          ? "This agent's host does not take a message into a running turn. Wait for the turn to end."
          : "This agent's host does not fork threads.",
        details: ["reason": "control_unavailable", "control": .string(control)])
    }
  }

  private static func operationBody(_ body: AgentProtocol.Value) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(body)
  }

  /// A B4 host may interpret a start during a turn as an injection. Only an explicit steer
  /// may target that turn. A permission wait can outlive its interrupted Run.
  private func requireIdleThread(
    _ thread: UUID, generation: UUID, state: ProtocolProjectionPrecondition,
    staged: StagedProtocolProfile, link: StagedProtocolLink
  ) async throws {
    let peer = try operationTransport(staged, link)
    guard let snapshot = try? await peer.thread(id: thread), snapshot.threadID == thread,
      let recovery = try? Self.recovery(snapshot, generation: generation),
      !closing, !Task.isCancelled, link.online(),
      link.observing(state.owner.connectionId, thread, state.epoch)
    else { throw Self.operationRefusal }
    guard snapshot.status != .busy, snapshot.status != .interrupted, recovery.pending.isEmpty,
      recovery.turn?.state != .running, recovery.turn?.state != .waiting,
      recovery.turn?.continuation != .waiting,
      recovery.run?.status != .pending, recovery.run?.continuation != .waiting
    else {
      throw WorkspaceError(
        .protocolInvalid, "A turn is still active on this thread. Wait for it to finish or stop it first.",
        details: ["reason": "turn_active"])
    }
  }

  private static func intent(_ outgoing: AgentProtocol.Outgoing) throws -> ProtocolIntent {
    let kind: ProtocolIntent.Kind
    var optimistic: (UUID, String)?
    switch outgoing.action {
    case .start(let message, let text): kind = .start; optimistic = (message, text)
    case .inject: kind = .inject
    case .fork: kind = .fork
    case .stop: kind = .stop
    }
    let body = outgoing.command?.raw ?? ["action": .string("interrupt"), "wait": .bool(false)]
    // Keep the exact command for replay, but exclude transport and submission tokens from
    // the content fingerprint. Object keys sort deterministically. Array order is significant.
    var normalized = body
    normalized.removeValue(forKey: "id")
    normalized["params"]?["metadata"]?["b4"]?["submissionId"] = nil
    normalized["params"]?["message"]?["b4"]?["submissionId"] = nil
    normalized["b4"]?["submissionId"] = nil
    return ProtocolIntent(
      id: outgoing.id, kind: kind, target: outgoing.action.target,
      payload: try operationBody(.object(body)), normalized: try operationBody(.object(normalized)),
      optimistic: optimistic)
  }

  /// Explicit read-only reconciliation by durable ID. This path cannot create or resend a command.
  func checkStagedProtocolOperation(
    _ prepared: StagedProtocolProjection, id: UUID, via link: StagedProtocolLink,
    verifiedSnapshot: VerifiedSnapshot? = nil
  ) async throws -> ProtocolOperationState {
    guard !closing, prepared.session == ObjectIdentifier(self) else { throw Self.operationRefusal }
    let stored = try db.protocolInquiry(prepared.precondition, id: id, admission: prepared.admission)
    guard let target = stored.target else { throw Self.operationRefusal }
    let action: AgentProtocol.Action
    switch (stored.kind, stored.text) {
    case (.start, let text?): action = .start(message: target, text: text)
    case (.inject, let text?): action = .inject(run: target, text: text)
    case (.fork, nil): action = .fork(checkpoint: target)
    case (.stop, nil): action = .stop(run: target)
    default: throw Self.operationRefusal
    }
    return try await stagedProtocolOperation(
      prepared, id: id, action: action, attempt: .check, via: link, verifiedSnapshot: verifiedSnapshot)
  }

  func stagedProtocolOperation(
    _ prepared: StagedProtocolProjection, id: UUID, action: AgentProtocol.Action,
    attempt: ProtocolAttempt, via link: StagedProtocolLink, verifiedSnapshot: VerifiedSnapshot? = nil
  ) async throws -> ProtocolOperationState {
    let state = prepared.precondition
    let owner = state.owner
    guard !closing, !Task.isCancelled, prepared.session == ObjectIdentifier(self), link.online(),
      let staged = stagedProtocolProfiles[Data(owner.connectionId.utf8)],
      let agent = staged.profile.agentId, let thread = UUID(uuidString: owner.nativeThreadId),
      thread.uuidString.lowercased() == owner.nativeThreadId,
      link.observing(owner.connectionId, thread, state.epoch),
      protocolOperationsInFlight.insert(id).inserted
    else { throw Self.operationRefusal }
    defer { protocolOperationsInFlight.remove(id) }
    let generation: UUID?
    if case .b4(let value) = state.epoch {
      guard let uuid = UUID(uuidString: value) else { throw Self.operationRefusal }
      generation = uuid
    } else {
      generation = nil
    }
    let outgoing = try AgentProtocol.Outgoing(
      id: id, thread: thread, generation: generation, agent: agent, action: action)
    if attempt == .submit, generation != nil, let control = Self.control(of: action) {
      try await requireControl(control, agent: agent, staged: staged, link: link)
    }
    if attempt == .submit, generation != nil, outgoing.command != nil, (link.receiptSeconds ?? 0) < 604_800 {
      throw Self.operationRefusal
    }
    let intent = try Self.intent(outgoing)
    if attempt == .submit, case .start = action, let generation {
      if let saved = try db.storedProtocolOperation(state, intent: intent, admission: prepared.admission) {
        return saved
      }
      try await requireIdleThread(thread, generation: generation, state: state, staged: staged, link: link)
    }
    let current = try db.protocolOperation(
      state, intent: intent, admission: prepared.admission, insertIfMissing: attempt == .submit)
    if !current.inserted && attempt == .submit { return current }

    func transport(replaying: Bool = false) throws -> any ProtocolOperationTransport {
      guard link.observing(owner.connectionId, thread, state.epoch) else { throw Self.operationRefusal }
      let fresh = try db.protocolOperation(state, intent: intent, admission: prepared.admission)
      if replaying {
        guard fresh.replayPermitted, fresh.run == nil, fresh.status == .unknown || fresh.status == .noMatch,
          (link.receiptSeconds ?? 0) >= 604_800
        else { throw Self.operationRefusal }
      }
      return try operationTransport(staged, link, stopDeadline: verifiedSnapshot?.deadline)
    }
    func commit(_ resolution: ProtocolResolution) async throws -> ProtocolOperationState {
      guard !closing else { throw Self.operationRefusal }
      let result = try db.protocolOperation(
        state, intent: intent, admission: prepared.admission, resolution: resolution)
      try? await context.eventLog.publishProtocolProjection(
        database: db, state: state, admission: prepared.admission)
      return result
    }

    func refresh(
      _ saved: ProtocolOperationState, run: UUID, cancel: Bool
    ) async throws -> ProtocolOperationState {
      let peer = try transport()
      if let generation {
        let recovery: AgentProtocol.Recovery
        // A settled observation already supplied the verified Thread. Check its Run
        // directly, even if the next Thread read would stall or see a later turn.
        // Replaying an existing Stop still needs a fresh read of its outcome.
        if let verifiedSnapshot, cancel || attempt == .check {
          guard verifiedSnapshot.thread == thread, verifiedSnapshot.image.generation.rawValue == generation
          else {
            return saved
          }
          recovery = verifiedSnapshot.image
        } else {
          guard let snapshot = try? await peer.thread(id: thread), snapshot.threadID == thread,
            let fresh = try? Self.recovery(snapshot, generation: generation)
          else { return saved }
          recovery = fresh
        }
        let followsTurn: Bool
        if case .start = action { followsTurn = true } else { followsTurn = false }
        guard let turn = recovery.turn, let summary = recovery.run,
          turn.currentRunID == summary.runID, turn.turnID == summary.turnID,
          (followsTurn ? turn.turnID : summary.runID).rawValue == run
        else {
          // A newer unrelated turn cannot settle this one. Only its own original Run can.
          guard followsTurn, recovery.turn?.turnID.rawValue != run else { return saved }
          let reader = try transport()
          guard let original = try? await reader.run(id: run),
            let outcome = Self.historicalOutcome(original, thread, generation, run)
          else { return saved }
          return try await commit(ProtocolResolution(outcome, run: run, root: run))
        }
        let image = CurrentSegment(generation: generation, run: summary, turn: turn)
        if cancel {
          guard image.turn.state == .running || image.turn.state == .waiting else { return saved }
          let sender = try transport()
          do { try await sender.cancelRun(id: run, wait: false) } catch { return saved }
          return try await commit(ProtocolResolution(.stopping, run: run, root: image.turn.turnID.rawValue))
        }
        let reader = try transport()
        guard let segment = try? await reader.run(id: summary.runID.rawValue),
          let outcome = Self.settlement(segment, thread: thread, image: image)
        else { return saved }
        return try await commit(ProtocolResolution(outcome, run: run, root: image.turn.turnID.rawValue))
      }
      // Generic peers supply no generation, continuation or receipt semantics.
      guard let segment = try? await peer.run(id: run), segment.threadID == thread, segment.runID == run
      else { return saved }
      let outcome: ProtocolOperationState.Status
      switch segment.status {
      case .pending where cancel:
        let sender = try transport()
        do { try await sender.cancelRun(id: run, wait: false) } catch { return saved }
        outcome = .stopping
      case .success: outcome = .completed
      case .error, .timeout: outcome = .failed
      default: return saved
      }
      return try await commit(ProtocolResolution(outcome, run: run, root: run))
    }

    func accepted(_ resolution: ProtocolResolution) async throws -> ProtocolOperationState {
      let saved = try await commit(resolution)
      guard case .start = action, let raw = saved.run, let run = UUID(uuidString: raw) else { return saved }
      return try await refresh(saved, run: run, cancel: false)
    }

    if case .stop(let run) = action {
      // A later check never repeats the Stop, even if the first response was lost.
      return try await refresh(current, run: run, cancel: current.inserted)
    }
    if case .start = action, let raw = current.run, let run = UUID(uuidString: raw) {
      guard attempt == .check, [.accepted, .waiting, .uncertain].contains(current.status) else {
        return current
      }
      return try await refresh(current, run: run, cancel: false)
    }

    if !current.inserted {
      guard generation != nil,
        current.status == .unknown || current.status == .noMatch || current.status == .lookupRequired
          || (current.status == .accepted && outgoing.action.target != nil)
      else { return current }
      let peer = try transport()
      let matches: [AgentProtocol.B4Run]
      do {
        matches = try await peer.lookupOperation(outgoing.lookup)
      } catch {
        guard current.run == nil, current.status != .lookupRequired else { return current }
        return try await commit(Self.unresolved(error))
      }
      let ack: AgentProtocol.Acknowledgement?
      do {
        ack = try outgoing.reconcile(matches)
      } catch {
        guard current.run == nil, current.status != .lookupRequired else { return current }
        return try await commit(Self.unresolved(error))
      }
      if let ack { return try await accepted(Self.resolution(ack)) }
      guard current.run == nil, current.status != .lookupRequired else { return current }
      guard attempt == .retry, current.replayPermitted, (link.receiptSeconds ?? 0) >= 604_800 else {
        return try await commit(ProtocolResolution(.noMatch))
      }
    }

    guard let command = outgoing.command else { throw Self.operationRefusal }
    let sender = try transport(replaying: !current.inserted)
    if case .start = action, generation != nil, let runs = sender as? any ProtocolRunTransport {
      let request = try AgentProtocol.RunSubmission(thread: thread, agent: agent, command: command)
      let result: AgentProtocol.B4Run
      do {
        result = try await runs.submitRun(request)
      } catch let refusal as AgentProtocolRESTFailure
        where current.inserted && Self.definitiveRefusals.contains(refusal.diagnostic)
      {
        return try await commit(
          ProtocolResolution(.notApplied, refusal: "protocol_" + refusal.diagnostic.rawValue))
      } catch {
        return try await commit(Self.unresolved(error))
      }
      // POST identifies the Run. Only the original selector can provide its durable receipt.
      let resolution: ProtocolResolution
      do {
        try request.validate(result, root: nil)
        let matches = try await transport().lookupOperation(outgoing.lookup)
        guard let ack = try outgoing.reconcile(matches), ack.run == result.run.runID else {
          throw AgentProtocolTransportError.correlationMismatch
        }
        resolution = try Self.resolution(ack)
      } catch {
        resolution = ProtocolResolution(.lookupRequired)
      }
      return try await accepted(resolution)
    }
    let resolution: ProtocolResolution
    do {
      let frame = try await sender.command(threadID: owner.nativeThreadId, command: command)
      // Another client can start between the GET and this command. A refusal of an exact replay
      // cannot disprove an earlier acceptance. A receipt always goes through reconciliation.
      if current.inserted, generation != nil, case .start = action, case .failure(let error) = frame,
        error.id == command.id, error.receipt == nil, let reason = error.diagnostic,
        Self.definitiveRefusals.contains(reason)
      {
        resolution = ProtocolResolution(.notApplied, refusal: "protocol_" + reason.rawValue)
      } else {
        resolution = try Self.resolution(outgoing.acknowledge(frame))
      }
    } catch {
      resolution = Self.unresolved(error)
    }
    // A failed local commit must escape. In particular it must never become an acknowledgement.
    return try await accepted(resolution)
  }

  /// What b4run answers before it accepts a start, so nothing ran. Storage and internal errors can
  /// follow a commit, and the submission and receipt codes speak of an earlier one: those are checked.
  private static let definitiveRefusals: Set<AgentProtocolDiagnostic> = [
    .invalidArgument, .threadBusy, .notSupported, .staleGeneration, .capacityExceeded, .notFound,
    .permissionDenied, .authRequired,
  ]

  private static func unresolved(_ error: any Error) -> ProtocolResolution {
    let code = (error as? AgentProtocolRESTFailure)?.diagnostic ?? (error as? AgentProtocolDiagnostic)
    switch code {
    case .receiptExpired: return ProtocolResolution(.expired)
    case .submissionTargetGone: return ProtocolResolution(.gone)
    case .submissionConflict, .submissionAmbiguous: return ProtocolResolution(.conflict)
    case .submissionAlreadyAccepted: return ProtocolResolution(.lookupRequired)
    default: return ProtocolResolution(.unknown)
    }
  }

  private static func resolution(_ ack: AgentProtocol.Acknowledgement) throws -> ProtocolResolution {
    let status: ProtocolOperationState.Status
    switch ack.receipt?.disposition {
    case .applied: status = .applied
    case .notApplied: status = .notApplied
    default: status = .accepted
    }
    struct Record: Encodable {
      let destination: String
      let receipt: AgentProtocolFailureReceipt?
    }
    let record = Record(destination: ack.destination.uuidString.lowercased(), receipt: ack.receipt)
    return ProtocolResolution(
      status, run: ack.run, root: ack.root, receipt: try JSONEncoder().encode(record))
  }

  private struct CurrentSegment {
    let generation: UUID
    let run: AgentProtocol.RunSummary
    let turn: AgentProtocol.TurnSummary
  }

  static func recovery(
    _ thread: AgentProtocol.Thread, generation: UUID
  ) throws -> AgentProtocol.Recovery {
    let snapshot = try JSONDecoder().decode(AgentProtocol.B4Thread.self, from: JSONEncoder().encode(thread))
    let recovery = snapshot.recovery
    guard recovery.generation.rawValue == generation, recovery.maintenance == nil else {
      throw operationRefusal
    }
    return recovery
  }

  private static func historicalOutcome(
    _ segment: AgentProtocol.Run, _ thread: UUID, _ generation: UUID, _ root: UUID
  ) -> ProtocolOperationState.Status? {
    guard segment.threadID == thread, segment.runID == root,
      let run = try? JSONDecoder().decode(AgentProtocol.B4Run.self, from: JSONEncoder().encode(segment)),
      run.metadata.generation.rawValue == generation, run.metadata.turnID.rawValue == root,
      run.metadata.phase == .settled
    else { return nil }
    if run.metadata.effectsUncertain { return .uncertain }
    switch (run.metadata.reason, segment.status) {
    case (.completed, .success): return .completed
    case (.executionError, .error), (.deadline, .timeout): return .failed
    case (.userStop, .interrupted): return .stopped
    case (.executionLost, _): return .uncertain
    default: return nil
    }
  }

  private static func settlement(
    _ segment: AgentProtocol.Run, thread: UUID, image: CurrentSegment
  ) -> ProtocolOperationState.Status? {
    guard segment.threadID == thread, segment.runID == image.run.runID.rawValue,
      let run = try? JSONDecoder().decode(AgentProtocol.B4Run.self, from: JSONEncoder().encode(segment)),
      run.metadata.generation.rawValue == image.generation, run.metadata.turnID == image.turn.turnID,
      run.metadata.phase == .settled, image.run.phase == .settled,
      run.metadata.reason == image.run.reason, segment.status == image.run.status
    else { return nil }
    if run.metadata.effectsUncertain || image.run.effectsUncertain { return .uncertain }
    switch (image.turn.state, image.run.reason, segment.status) {
    case (.completed, .completed, .success): return .completed
    case (.error, .executionError, .error), (.timeout, .deadline, .timeout): return .failed
    case (.waiting, .permission, .interrupted): return .waiting
    case (.stopped, .userStop, .interrupted): return .stopped
    case (.stopped, .permission, .interrupted) where image.turn.continuation == .closed: return .stopped
    case (_, .executionLost, _): return .uncertain
    default: return nil
    }
  }
}
