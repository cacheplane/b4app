import B4Adapter
import CryptoKit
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

  struct RecoveryResult {
    let thread: RecoveredProtocolThread
    let recovery: AgentProtocol.Recovery?
    let prompts: [ProtocolPrompt]
  }

  func recoverProtocolImage(
    connectionId: String, threadId: String, coverage: ProtocolProjectionCoverage,
    via link: StagedProtocolLink, minimum: UInt64 = 0, invalidateHistory: Bool = false, observer: UUID? = nil,
    genericInterrupt: String? = nil
  ) async throws -> RecoveryResult {
    let profile = try await recoveryProfile(connectionId: connectionId, threadId: threadId)
    let admission = profile.admission
    let fence = try db.protocolRecoveryFence(
      profile: profile.profile, threadId: threadId, admission: admission)
    guard let native = UUID(uuidString: fence.owner.nativeThreadId),
      native.uuidString.lowercased() == fence.owner.nativeThreadId
    else { throw Self.recoveryRefusal }
    let peer = try operationTransport(profile, link)
    guard let image = try? await peer.thread(id: native), image.threadID == native, !closing,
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
    let prompts = try Self.prompts(recovery, threadId: threadId, genericInterrupt: genericInterrupt)
    let messages = try Self.recoveryMessages(image.messages ?? [], coverage)
    let page = ProtocolHistoryPage(
      anchor: anchor, revision: revision, before: nil, next: recovery?.history.nextBefore,
      image: try Self.privateImage(image, recovery), messages: messages)
    let segments =
      coverage.namespaces.contains([]) ? try Self.recoverySegments(recovery, messages: messages) : []
    let state = try db.installProtocolRecovery(
      fence, admission: admission, epoch: epoch, coverage: coverage, through: replay.through, page: page,
      segments: segments, prompts: prompts, invalidateHistory: invalidateHistory)
    let prepared = StagedProtocolProjection(
      precondition: state, session: ObjectIdentifier(self), admission: admission)
    let result = RecoveredProtocolThread(
      projection: prepared, replay: replay, anchor: anchor, revision: revision)
    try? await context.eventLog.publishProtocolProjection(database: db, state: state, admission: admission)
    return RecoveryResult(thread: result, recovery: recovery, prompts: prompts)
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
    _ messages: [AgentProtocol.Message], _ coverage: ProtocolProjectionCoverage
  ) throws -> [ProtocolProjectionPresentation] {
    guard coverage.channels.contains("messages"), coverage.namespaces.contains([]) else { return [] }
    var seen = Set<Data>()
    var result: [ProtocolProjectionPresentation] = []
    for message in messages {
      // Id-less messages are preserved in the private snapshot without guessing a durable identity.
      guard let id = message.id else { continue }
      guard !id.isEmpty, seen.insert(Data(id.utf8)).inserted else { throw recoveryRefusal }
      let role = DisplayItemRole(rawValue: message.role) ?? .system
      let content: ProtocolProjectionPresentation.Content
      if case .text(let body) = message.content, role == .assistant || role == .user {
        content = .text(body)
      } else {
        content = .unknown
      }
      result.append(ProtocolProjectionPresentation(nativeItemId: id, role: role, content: content))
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
    _ current: RecoveredProtocolThread, _ link: StagedProtocolLink
  ) throws -> any ProtocolRecoveryTransport {
    let prepared = current.projection
    let owner = prepared.precondition.owner
    guard !closing, prepared.session == ObjectIdentifier(self),
      let staged = stagedProtocolProfiles[Data(owner.connectionId.utf8)]
    else { throw Self.recoveryRefusal }
    try db.requireRecovery(prepared.precondition, admission: prepared.admission)
    guard let peer = try operationTransport(staged, link) as? any ProtocolRecoveryTransport else {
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
    let rows = try await peer.history(thread: native, before: before)
    guard !closing, !Task.isCancelled, let last = rows.last else { throw Self.recoveryRefusal }
    var fragments = Set<String>()
    var messages: [ProtocolProjectionPresentation] = []
    for row in rows {
      let page = row.history
      let fragment = "\(row.state.checkpoint.checkpointID).\(page.lineage.fragmentIndex.rawValue)"
      guard page.generation.rawValue == generation, page.revision.utf8.elementsEqual(current.revision.utf8),
        page.history.anchor.utf8.elementsEqual(current.anchor.utf8),
        page.history.complete == (page.history.nextBefore == nil),
        page.lineage.checkpointID.rawValue == row.state.checkpoint.checkpointID,
        page.namespace.map({ Data($0.utf8) }) == page.lineage.namespace.map({ Data($0.utf8) }),
        page.throughSeq.rawValue <= current.replay.through,
        fragments.insert(fragment).inserted
      else { throw Self.recoveryRefusal }
      if page.namespace.isEmpty {
        messages += try Self.recoveryMessages(row.state.messages ?? [], state.coverage)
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
    connectionId: String, threadId: String, coverage: ProtocolProjectionCoverage, via link: StagedProtocolLink
  ) async throws {
    let key = Data(threadId.utf8)
    let token = UUID()
    guard protocolObservers[key] == nil else { throw Self.recoveryRefusal }
    protocolObservers[key] = token
    defer { protocolObservers[key] = nil }
    for attempt in 0...1 {
      var current = try await recoverProtocolImage(
        connectionId: connectionId, threadId: threadId, coverage: coverage, via: link, observer: token
      ).thread
      let replay = current.replay
      let peer = try recoveryTransport(current, link)
      do {
        let stream = try await peer.observe(
          threadID: current.projection.precondition.owner.nativeThreadId, body: replay.body)
        defer { stream.cancel() }
        guard !closing, protocolObservers[key] == token else { throw Self.recoveryRefusal }
        for try await event in stream.events {
          try Task.checkCancellation()
          guard let minimum = try replay.next(event.frame, after: current.replay.through) else { continue }
          var reset = false
          var interrupt: String?
          if case .event(let signal) = event.frame {
            reset = signal.method == "custom" && signal.params["data"]?["name"] == .string("b4.history")
            if replay.generation == nil, signal.method == "input.requested",
              case .string(let id) = signal.params["data"]?["interruptId"]
            {
              interrupt = id
            }
          }
          current = try await recoverProtocolImage(
            connectionId: connectionId, threadId: threadId, coverage: coverage, via: link,
            minimum: minimum, invalidateHistory: reset, observer: token, genericInterrupt: interrupt
          ).thread
          if current.replay.generation != replay.generation { throw AgentProtocolDiagnostic.resyncRequired }
        }
        return
      } catch AgentProtocolTransportError.http(status: 409) where replay.generation != nil && attempt == 0 {
        continue
      } catch AgentProtocolDiagnostic.resyncRequired where attempt == 0 {
        continue
      }
    }
  }
}
