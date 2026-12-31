import B4Adapter
import CryptoKit
import Foundation
import WorkspaceProtocol
import WorkspaceStorage

enum ProtocolAnswerResult: Equatable, Sendable {
  case draft
  case uncertain(UUID)
  case accepted(UUID)
}

extension SessionService {
  private static func digest(_ parts: [String]) throws -> String {
    let bytes = try JSONEncoder().encode(parts)
    return Data(SHA256.hash(data: bytes)).base64EncodedString()
  }

  /// Public references identify this complete set, including the proposal and pause, without
  /// exposing upstream identifiers, grants or server-selected hashes to the phone.
  static func prompts(
    _ recovery: AgentProtocol.Recovery?, policy: AgentProtocol.PermissionPolicy?, threadId: String,
    genericInterrupt: String?, fence: ProtocolRecoveryFence
  ) throws -> [ProtocolPrompt] {
    guard let recovery else {
      guard let genericInterrupt else { return [] }
      let key = try digest([threadId, "generic", genericInterrupt])
      return [
        ProtocolPrompt(
          id: "protocol.prompt." + key, pause: "", namespace: [], interrupt: genericInterrupt,
          proposal: "", run: "", root: "", choices: [], label: "Unsupported request",
          detail: "This response format is unavailable.", grant: nil)
      ]
    }
    let pending = recovery.pending.filter { $0.metadata.status == .waiting || $0.metadata.status == .expired }
    guard let first = pending.first else { return [] }
    guard let run = recovery.run, let turn = recovery.turn, turn.state == .waiting,
      run.turnID == turn.turnID, run.runID == turn.currentRunID
    else { throw recoveryRefusal }
    let now = Date()
    let grants = recovery.pending.compactMap { $0.metadata.grant }
    let proposals = pending.map { AgentProtocol.Proposal($0, policy: policy, now: now) }
    let actionable = run.reason == .permission && proposals.allSatisfy { !$0.choices.isEmpty }
    let pause = first.metadata.pausedGeneration.rawValue.uuidString.lowercased()
    let target = run.runID.rawValue.uuidString.lowercased()
    let root = turn.turnID.rawValue.uuidString.lowercased()
    var addresses = Set<String>()
    let keys = try proposals.map { proposal in
      let item = proposal.input
      let address = try digest(item.namespace + [item.data.interruptID])
      guard !grants.contains(where: { proposal.label.contains($0) || proposal.detail.contains($0) }),
        addresses.insert(address).inserted, item.runID == run.runID, item.turnID == run.turnID,
        item.metadata.pausedGeneration == first.metadata.pausedGeneration
      else { throw recoveryRefusal }
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let payload = try encoder.encode(item.data.payload)
      let choices = actionable ? proposal.choices.map(\.rawValue) : []
      return try digest(
        [
          address, item.metadata.proposalHash, Data(SHA256.hash(data: payload)).base64EncodedString(),
          item.metadata.expiresAt?.rawValue ?? "",
        ] + choices)
    }
    let set = try digest(
      [threadId, recovery.generation.rawValue.uuidString.lowercased(), target, root, pause] + keys.sorted())
    return try zip(proposals, keys).map { proposal, key in
      let item = proposal.input
      return ProtocolPrompt(
        id: fence.promptID(for: try digest([set, key])), pause: pause, namespace: item.namespace,
        interrupt: item.data.interruptID, proposal: item.metadata.proposalHash,
        run: target, root: root, choices: actionable ? proposal.choices.map(\.rawValue) : [],
        label: proposal.label, detail: proposal.detail, grant: item.metadata.grant,
        expired: item.metadata.status == .expired, expiresAt: item.metadata.expiresAt?.rawValue)
    }
  }

  /// Local and relayed choices share this owner path. Neither can supply a grant or mint a
  /// fresh submission on an uncertain outcome. Authorization is refreshed even for a draft.
  func answerStagedProtocolRequest(
    _ current: RecoveredProtocolThread, request: String, decision: AgentProtocol.Decision,
    via link: StagedProtocolLink
  ) async throws -> ProtocolAnswerResult {
    let state = current.projection.precondition
    let owner = state.owner
    let key = Data(owner.threadId.utf8)
    guard current.projection.session == ObjectIdentifier(self), !closing,
      let native = UUID(uuidString: owner.nativeThreadId), current.replay.generation != nil,
      link.online(), link.observing(owner.connectionId, native, state.epoch),
      protocolAnswersInFlight.insert(key).inserted
    else { throw Self.recoveryRefusal }
    defer { protocolAnswersInFlight.remove(key) }
    let fresh = try await recoverProtocolImage(
      connectionId: owner.connectionId, threadId: owner.threadId, coverage: state.coverage, via: link,
      expected: state)
    let prepared = fresh.thread.projection
    guard let recovery = fresh.recovery, let turn = recovery.turn, let policy = fresh.policy,
      prepared.precondition.epoch == state.epoch, !closing, !Task.isCancelled,
      link.online(), link.observing(owner.connectionId, native, state.epoch)
    else { throw Self.recoveryRefusal }
    let id = UUID()
    let peer = try recoveryTransport(fresh.thread, link)
    let batch = try db.claimProtocolAnswer(
      prepared.precondition, admission: prepared.admission, prompts: fresh.prompts, request: request,
      decision: decision.rawValue, operation: id
    ) { choices in
      guard !Task.isCancelled, link.online(), link.observing(owner.connectionId, native, state.epoch)
      else { throw Self.recoveryRefusal }
      return try AgentProtocol.response(
        recovery, policy: policy, id: id, choices: choices.compactMap(AgentProtocol.Decision.init(rawValue:)),
        now: Date())
    }
    guard let command = batch else { return .draft }
    if let runs = peer as? any ProtocolRunTransport, let run = recovery.run {
      let request = try AgentProtocol.RunSubmission(thread: native, agent: run.agentID, command: command)
      let result: AgentProtocol.B4Run
      do {
        result = try await runs.submitRun(request)
        try request.validate(result, root: turn.turnID.rawValue)
      } catch { return .uncertain(id) }
      return try await checkStagedProtocolAnswer(
        fresh.thread, id: id, via: link, expectedRun: result.run.runID)
    }
    let receipt: AgentProtocolFailureReceipt
    do {
      let frame = try await peer.command(threadID: owner.nativeThreadId, command: command)
      receipt = try AgentProtocol.responseReceipt(frame, command: command, id: id, root: turn.turnID.rawValue)
    } catch { return .uncertain(id) }
    return try await recordAnswer(prepared, id, receipt)
  }

  /// A lost command reply is reconciled only through the original literal lookup selectors.
  func checkStagedProtocolAnswer(
    _ current: RecoveredProtocolThread, id: UUID, via link: StagedProtocolLink, expectedRun: UUID? = nil
  ) async throws -> ProtocolAnswerResult {
    let prepared = current.projection
    let state = prepared.precondition
    let peer = try recoveryTransport(current, link)
    let target = try db.protocolAnswerTarget(state, admission: prepared.admission, operation: id)
    guard let native = UUID(uuidString: state.owner.nativeThreadId) else { throw Self.recoveryRefusal }
    let query = AgentProtocol.OperationLookupRequest(
      submissionID: .init(id), operationThreadID: .init(native), targetRunID: .init(target.run))
    guard let matches = try? await peer.lookupOperation(query), matches.count == 1,
      let match = matches.first, match.run.threadID == native,
      expectedRun == nil || expectedRun == match.run.runID,
      match.metadata.generation.rawValue == current.replay.generation,
      match.metadata.turnID.rawValue == target.root,
      let lookup = match.metadata.lookup, lookup.submission == .b4(.init(id)),
      let receipt = lookup.receipt, receipt.submission == lookup.submission,
      receipt.runID.rawValue == match.run.runID, receipt.turnID.rawValue == target.root
    else { return .uncertain(id) }
    return try await recordAnswer(prepared, id, AgentProtocolFailureReceipt(receipt))
  }

  private func recordAnswer(
    _ prepared: StagedProtocolProjection, _ id: UUID, _ receipt: AgentProtocolFailureReceipt
  ) async throws -> ProtocolAnswerResult {
    guard !closing, receipt.disposition != .notApplied else { return .uncertain(id) }
    do {
      try db.commitProtocolAnswer(
        prepared.precondition, admission: prepared.admission, operation: id, run: receipt.runID.rawValue,
        root: receipt.turnID.rawValue, receipt: JSONEncoder().encode(receipt))
    } catch { return .uncertain(id) }
    try? await context.eventLog.publishProtocolProjection(
      database: db, state: prepared.precondition, admission: prepared.admission)
    return .accepted(id)
  }
}
