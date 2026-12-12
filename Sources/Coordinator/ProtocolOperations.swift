import B4Adapter
import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

/// The owner of a passive observer supplies readiness for its exact binding. There is deliberately
/// no installed producer, adapter factory, startup drain or RPC that can enable this path.
struct StagedProtocolLink: Sendable {
  let online: @Sendable () -> Bool
  let observing: @Sendable (String, UUID, ProtocolProjectionEpoch) -> Bool
  let receiptSeconds: UInt64?
  let transport: @Sendable (AgentProtocolClient) -> any ProtocolOperationTransport
}

protocol ProtocolOperationTransport: Sendable {
  func createThread(_ request: AgentProtocol.ThreadCreateRequest) async throws -> AgentProtocol.Thread
  func thread(id: UUID) async throws -> AgentProtocol.Thread
  func run(id: UUID) async throws -> AgentProtocol.Run
  func lookupOperation(_ query: AgentProtocol.OperationLookupRequest) async throws -> [AgentProtocol.B4Run]
  func command(threadID: String, command: AgentProtocol.Command) async throws -> AgentProtocolFrame
  func cancelRun(id: UUID, wait: Bool) async throws
}

extension AgentProtocolClient: ProtocolOperationTransport {}

enum ProtocolAttempt: Sendable { case submit, check, retry }

extension SessionService {
  private static let operationRefusal = WorkspaceError(
    .unsupportedCapability, "This protocol operation is unavailable. Recheck the account and connection.")

  private func operationTransport(
    _ staged: StagedProtocolProfile, _ link: StagedProtocolLink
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
    return link.transport(
      try AgentProtocolClient(
        baseURL: profile.target, authentication: authentication,
        decodingPolicy: profile.peerProfile == .b4 ? .negotiatedB4V1 : .generic,
        secretStore: context.secretStore))
  }

  /// Supply the same creation UUID on explicit retry. No mutable metadata is sent or merged.
  func createStagedProtocolThread(
    connectionId: String, id: UUID, via link: StagedProtocolLink
  ) async throws -> ConversationThread {
    guard !closing, link.online(), let staged = stagedProtocolProfiles[Data(connectionId.utf8)],
      let scope = staged.profile.nativeScope
    else { throw Self.operationRefusal }
    let native = id.uuidString.lowercased()
    let thread = ConversationThread(
      id: "protocol.thread." + native, connectionId: connectionId, nativeThreadId: native,
      nativeScope: scope, context: staged.profile.agentId)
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

  private static func operationBody(_ body: AgentProtocol.Value) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(body)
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
    return ProtocolIntent(
      id: outgoing.id, kind: kind, target: outgoing.action.target,
      payload: try operationBody(.object(body)), optimistic: optimistic)
  }

  func stagedProtocolOperation(
    _ prepared: StagedProtocolProjection, id: UUID, action: AgentProtocol.Action,
    attempt: ProtocolAttempt, via link: StagedProtocolLink
  ) async throws -> ProtocolOperationState {
    let state = prepared.precondition
    let owner = state.owner
    guard !closing, prepared.session == ObjectIdentifier(self), link.online(),
      let staged = stagedProtocolProfiles[Data(owner.connectionId.utf8)],
      let agent = staged.profile.agentId, let thread = UUID(uuidString: owner.nativeThreadId),
      thread.uuidString.lowercased() == owner.nativeThreadId,
      link.observing(owner.connectionId, thread, state.epoch),
      protocolOperationsInFlight.insert(id).inserted
    else { throw Self.operationRefusal }
    defer { protocolOperationsInFlight.remove(id) }
    var generation: UUID?
    if case .b4(let value) = state.epoch {
      guard let uuid = UUID(uuidString: value) else { throw Self.operationRefusal }
      generation = uuid
    }
    let outgoing = try AgentProtocol.Outgoing(
      id: id, thread: thread, generation: generation, agent: agent, action: action)
    let intent = try Self.intent(outgoing)
    let current = try db.protocolOperation(
      state, intent: intent, admission: prepared.admission, insertIfMissing: attempt == .submit)
    if !current.inserted && attempt == .submit { return current }

    func transport() throws -> any ProtocolOperationTransport {
      guard link.observing(owner.connectionId, thread, state.epoch) else { throw Self.operationRefusal }
      _ = try db.protocolOperation(state, intent: intent, admission: prepared.admission)
      return try operationTransport(staged, link)
    }
    func commit(_ resolution: ProtocolResolution) async throws -> ProtocolOperationState {
      guard !closing else { throw Self.operationRefusal }
      let result = try db.protocolOperation(
        state, intent: intent, admission: prepared.admission, resolution: resolution)
      try? await context.eventLog.publishProtocolProjection(
        database: db, state: state, admission: prepared.admission)
      return result
    }

    if case .stop(let run) = action {
      // Never retry a cancellation. Subsequent checks read the exact segment and current snapshot.
      let peer = try transport()
      guard let snapshot = try? await peer.thread(id: thread), snapshot.threadID == thread,
        let generation, let image = try? Self.recovery(snapshot, generation: generation, run: run)
      else { return current }
      if current.inserted {
        guard image.turn.state == .running || image.turn.state == .waiting else { return current }
        let sender = try transport()
        do { try await sender.cancelRun(id: run, wait: false) } catch { return current }
        return try await commit(ProtocolResolution(.stopping, run: run, root: image.turn.turnID.rawValue))
      }
      let reader = try transport()
      guard let segment = try? await reader.run(id: run),
        let outcome = Self.settlement(segment, thread: thread, image: image)
      else { return current }
      return try await commit(ProtocolResolution(outcome, run: run, root: image.turn.turnID.rawValue))
    }

    if !current.inserted {
      guard generation != nil,
        current.status == .unknown || current.status == .noMatch
          || (current.status == .accepted && outgoing.action.target != nil)
      else { return current }
      let peer = try transport()
      let matches: [AgentProtocol.B4Run]
      do {
        matches = try await peer.lookupOperation(outgoing.lookup)
      } catch {
        guard current.run == nil else { return current }
        return try await commit(Self.unresolved(error))
      }
      let ack: AgentProtocol.Acknowledgement?
      do {
        ack = try outgoing.reconcile(matches)
      } catch {
        guard current.run == nil else { return current }
        return try await commit(Self.unresolved(error))
      }
      if let ack { return try await commit(Self.resolution(ack)) }
      guard current.run == nil else { return current }
      guard attempt == .retry, current.replayPermitted, (link.receiptSeconds ?? 0) >= 604_800 else {
        return try await commit(ProtocolResolution(.noMatch))
      }
    }

    guard let command = outgoing.command else { throw Self.operationRefusal }
    let sender = try transport()
    let resolution: ProtocolResolution
    do {
      let frame = try await sender.command(threadID: owner.nativeThreadId, command: command)
      resolution = try Self.resolution(outgoing.acknowledge(frame))
    } catch {
      resolution = Self.unresolved(error)
    }
    // A failed local commit must escape. In particular it must never become an acknowledgement.
    return try await commit(resolution)
  }

  private static func unresolved(_ error: any Error) -> ProtocolResolution {
    let code = (error as? AgentProtocolRESTFailure)?.diagnostic ?? (error as? AgentProtocolDiagnostic)
    switch code {
    case .receiptExpired: return ProtocolResolution(.expired)
    case .submissionTargetGone: return ProtocolResolution(.gone)
    case .submissionConflict, .submissionAmbiguous: return ProtocolResolution(.conflict)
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

  private static func recovery(
    _ thread: AgentProtocol.Thread, generation: UUID, run: UUID
  ) throws -> CurrentSegment {
    let snapshot = try JSONDecoder().decode(AgentProtocol.B4Thread.self, from: JSONEncoder().encode(thread))
    let recovery = snapshot.recovery
    guard recovery.generation.rawValue == generation, recovery.maintenance == nil,
      let segment = recovery.run, let turn = recovery.turn,
      segment.runID.rawValue == run, turn.currentRunID == segment.runID, turn.turnID == segment.turnID
    else { throw operationRefusal }
    return CurrentSegment(generation: generation, run: segment, turn: turn)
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
