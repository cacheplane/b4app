import B4Adapter
import Foundation
import Synchronization
import WorkspaceProtocol
import WorkspaceStorage

/// One live subscription, owned by the account's session. Opening HTTP and installing the
/// initial image must both succeed before a command can pass the synchronous storage checks.
final class ProtocolConversation: Sendable {
  typealias Transport = @Sendable (AgentProtocolClient) -> any ProtocolRecoveryTransport

  private let transport: Transport
  private struct Subscription {
    var image: SessionService.RecoveryResult?
    var closed = false
    var waiters: [AsyncStream<Void>.Continuation] = []
  }

  private let subscription = Mutex(Subscription())
  let progress = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

  // A submit can finish before the observer starts waiting. Keep one wakeup across that gap.
  let runChanges = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

  func submitted() {
    runChanges.continuation.yield(())
    progress.continuation.yield(())
  }

  init(_ transport: @escaping Transport) {
    self.transport = transport
  }

  var image: SessionService.RecoveryResult? { subscription.withLock { $0.image } }

  func update(_ image: SessionService.RecoveryResult?) {
    setImage(image, closing: false)
    if image?.recovery?.turn?.state == .running { progress.continuation.yield(()) }
  }

  private func setImage(_ image: SessionService.RecoveryResult?, closing: Bool) {
    let waiting = subscription.withLock { state -> [AsyncStream<Void>.Continuation] in
      guard !state.closed else { return [] }
      state.image = image
      state.closed = closing
      guard closing || image != nil else { return [] }
      defer { state.waiters.removeAll() }
      return state.waiters
    }
    for waiter in waiting { waiter.finish() }
  }

  func close() {
    setImage(nil, closing: true)
    progress.continuation.finish()
    runChanges.continuation.finish()
  }

  /// A lost subscription clears the image during bounded recovery. Give each caller its
  /// own cancellation scope and wake it on either a verified replacement or final close.
  func waitForSubscription() async {
    let stream = subscription.withLock { state -> AsyncStream<Void>? in
      guard state.image == nil, !state.closed else { return nil }
      let pair = AsyncStream<Void>.makeStream()
      state.waiters.append(pair.continuation)
      return pair.stream
    }
    if let stream { for await _ in stream {} }
  }

  var link: StagedProtocolLink {
    StagedProtocolLink(
      online: { !Task.isCancelled },
      observing: { connection, thread, epoch in
        guard let state = self.image?.thread.projection.precondition else { return false }
        return state.owner.connectionId.utf8.elementsEqual(connection.utf8)
          && state.owner.nativeThreadId == thread.uuidString.lowercased() && state.epoch == epoch
      },
      receiptSeconds: image?.recovery?.retention.receiptSecondsAfterSettlement.rawValue,
      transport: { [transport] client in transport(client) })
  }
}

extension SessionService {
  func protocolConversationThread(_ id: String) throws -> ConversationThread? {
    guard context.protocolTransport != nil, let thread = try db.thread(id: id),
      try db.connection(id: thread.connectionId)?.kind == .agentProtocol
    else { return nil }
    guard thread.userDeletedAt == nil else {
      throw Self.protocolUnavailableError
    }
    return thread
  }

  private func authorizedTransport(_ connection: Connection) async throws -> ProtocolConversation.Transport {
    guard let transport = context.protocolTransport, !closing, connection.enabled,
      connection.kind == .agentProtocol, connection.peerProfile == .b4
    else { throw Self.protocolUnavailableError }
    if connection.b4Mode == .managedLocal {
      guard let servers = context.servers, let id = connection.localServerId,
        try await servers.catalogTarget(id: id) == connection.target
      else { throw Self.settingsRefusal }
    }
    return transport
  }

  func createProtocolConversation(
    _ connection: Connection, id: String, title: String?
  ) async throws -> ConversationThread {
    guard Self.isLowercaseUUID(id), let native = UUID(uuidString: id) else { throw Self.settingsRefusal }
    let transport = try await authorizedTransport(connection)
    _ = try await recoveryProfile(connectionId: connection.id, threadId: nil)
    return try await createStagedProtocolThread(
      connectionId: connection.id, id: native, localID: id, title: title,
      via: ProtocolConversation(transport).link)
  }

  func startProtocolConversation(
    _ params: ThreadStart.Params, connection: Connection, operationId: String
  ) async throws -> ThreadStart.Result {
    let text = params.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard context.protocolTransport != nil, params.model == nil, params.permission == nil,
      params.folder == nil, params.environmentId == connection.environmentId,
      !text.isEmpty, let operation = UUID(uuidString: operationId),
      operation.uuidString.lowercased() != params.threadId
    else { throw Self.protocolUnavailableError }
    if let prior = try db.turn(operationId: operation.uuidString.lowercased()),
      prior.threadId != params.threadId
    {
      throw Self.recoveryRefusal
    }
    let thread = try await createProtocolConversation(
      connection, id: params.threadId, title: ThreadTitle.fromFirstMessage(text))
    let result = try await sendProtocolMessage(thread, text: text, operationId: operationId)
    return ThreadStart.Result(thread: thread, turn: result.turn)
  }

  func closeProtocolConversation(_ key: Data) {
    if let conversation = protocolConversations.removeValue(forKey: key) {
      conversation.owner.close()
      conversation.task.cancel()
    }
    protocolObservers[key] = nil
    protocolObserverCancellations.removeValue(forKey: key)?()
  }

  /// Never share an observer between accounts, credential revisions or native threads.
  func observeProtocolConversation(
    _ thread: ConversationThread, reconcileOnOpen: Bool = true
  ) async throws -> ProtocolConversation {
    let key = Data(thread.id.utf8)
    guard let connection = try db.connection(id: thread.connectionId), thread.userDeletedAt == nil else {
      throw Self.recoveryRefusal
    }
    let transport = try await authorizedTransport(connection)
    guard !closing, !Task.isCancelled else { throw Self.recoveryRefusal }
    let owner: ProtocolConversation
    if let existing = protocolConversations[key] {
      owner = existing.owner
    } else {
      let conversation = ProtocolConversation(transport)
      owner = conversation
      let coverage = ProtocolProjectionCoverage(
        // Stop can settle without emitting another message or permission prompt.
        channels: ["messages", "input", "lifecycle"], namespaces: [[]],
        descriptor: try ProtocolProjectionJSON(utf8: Data("{}".utf8)))
      let task = Task<Void, Never> {
        await runProtocolObserver(
          conversation, thread: thread, coverage: coverage, reconcileOnOpen: reconcileOnOpen)
      }
      protocolConversations[key] = (conversation, task)
    }
    if owner.image == nil { await owner.waitForSubscription() }
    guard !closing, !Task.isCancelled, protocolConversations[key]?.owner === owner,
      let state = owner.image?.thread.projection,
      state.precondition.owner.connectionId == connection.id,
      state.precondition.owner.nativeThreadId == thread.nativeThreadId
    else { throw Self.recoveryRefusal }
    try state.admission.requireAccount()
    return owner
  }

  /// The whole work of a conversation's task. One cancelled before it began observes nothing, but it still
  /// ends like the others: the conversation it replaced left the live flag to it.
  func runProtocolObserver(
    _ conversation: ProtocolConversation, thread: ConversationThread, coverage: ProtocolProjectionCoverage,
    reconcileOnOpen: Bool
  ) async {
    if !Task.isCancelled {
      // Cancelled before the flag is taken back, or a reread still waiting could put it there again.
      let refresh = Task { await refreshQuietTurns(conversation, thread: thread, coverage: coverage) }
      defer { refresh.cancel() }
      try? await observeStagedProtocolThread(
        connectionId: thread.connectionId, threadId: thread.id, coverage: coverage, via: conversation.link,
        conversation: conversation, reconcileOnOpen: reconcileOnOpen)
    }
    // Gone before anyone hears of the end, so that a client's read then opens an observer of its own.
    conversation.close()
    let key = Data(thread.id.utf8)
    if protocolConversations[key]?.owner === conversation { protocolConversations[key] = nil }
    await endLiveReplies(threadId: thread.id)
  }

  /// With no conversation left for the thread, this Mac no longer knows that its reply grows: the live flag
  /// goes, and the open clients read the thread again. A conversation that is there answers for the flag
  /// itself, and a closing session leaves it to the next start-up.
  func endLiveReplies(threadId: String) async {
    guard !closing, protocolConversations[Data(threadId.utf8)] == nil else { return }
    do {
      guard try db.clearLiveReplies(threadId: threadId) > 0, let thread = try db.thread(id: threadId) else {
        return
      }
      await publishVisibleEvent(try AdapterEvent.threadUpdated(thread))
    } catch {
      logger.error("taking back a live reply failed: \(String(describing: error), privacy: .public)")
    }
  }

  func sendProtocolMessage(
    _ thread: ConversationThread, text: String, operationId: String
  ) async throws -> TurnSend.Result {
    try Self.requireStorableText(text)
    guard let id = UUID(uuidString: operationId) else { throw Self.recoveryRefusal }
    let owner = try await observeProtocolConversation(thread)
    guard let image = owner.image else { throw Self.recoveryRefusal }
    defer { owner.submitted() }
    _ = try await stagedProtocolOperation(
      image.thread.projection, id: id, action: .start(message: id, text: text), attempt: .submit,
      via: owner.link)
    guard let turn = try db.turn(operationId: id.uuidString.lowercased()), turn.threadId == thread.id else {
      throw Self.recoveryRefusal
    }
    return TurnSend.Result(turn: turn)
  }

  /// Only the account-bound conversation can supply a validated target to the receipt writer.
  struct VerifiedSnapshot {
    let thread: UUID
    let image: AgentProtocol.Recovery
    let deadline: TimeInterval?

    fileprivate init(thread: UUID, image: AgentProtocol.Recovery, deadline: TimeInterval? = nil) {
      self.thread = thread
      self.image = image
      self.deadline = deadline
    }
  }

  func stopProtocolTurn(
    _ thread: ConversationThread, expectedTurnId: String?, operationId: String?
  ) async throws -> TurnSend.Result {
    // Leave time to persist and return within the Mac's 30-second mutation deadline.
    let deadline = ProcessInfo.processInfo.systemUptime + 25
    guard let operationId, let id = UUID(uuidString: operationId) else { throw Self.recoveryRefusal }
    let changed = WorkspaceError(
      .protocolInvalid, "The active run changed or finished. Refresh this thread.",
      details: ["reason": "stop_target_changed"])
    guard let active = try db.activeTurn(threadId: thread.id) else {
      if let expectedTurnId, let saved = try db.turn(id: expectedTurnId),
        saved.threadId == thread.id, saved.status == .terminal
      {
        return TurnSend.Result(turn: saved)
      }
      throw WorkspaceError(
        .notFound, "No turn is active on this thread.", details: ["reason": "stop_inactive"])
    }
    guard expectedTurnId == nil || expectedTurnId == active.id else { throw changed }
    guard let root = active.nativeTurnId else {
      throw WorkspaceError(
        .cancellationUnconfirmed,
        "The runtime hasn't acknowledged this turn yet. Try Stop again in a moment.",
        details: ["reason": "stop_unacknowledged"])
    }
    let unavailable = WorkspaceError(
      .protocolInvalid, "Reconnect to this thread before trying Stop again.",
      details: ["reason": "stop_observer_unavailable"])
    let owner: ProtocolConversation
    do {
      owner = try await observeProtocolConversation(thread)
    } catch let error as WorkspaceError where error == Self.recoveryRefusal {
      throw unavailable
    }
    defer { owner.submitted() }
    guard let current = owner.image else { throw unavailable }
    let state = current.thread.projection.precondition
    guard case .b4(let epoch) = state.epoch, let generation = UUID(uuidString: epoch),
      let native = UUID(uuidString: state.owner.nativeThreadId),
      let profile = stagedProtocolProfiles[Data(thread.connectionId.utf8)]
    else { throw unavailable }
    let link = owner.link
    let fence = try db.protocolRecoveryFence(
      profile: profile.profile, threadId: thread.id, admission: current.thread.projection.admission,
      expected: state)

    // A full transcript read can time out during streaming. Use the live observer's exact
    // running segment. A new acknowledgement or permission continuation can precede observation.
    let image: AgentProtocol.Recovery
    if let observed = current.recovery, observed.turn?.turnID.rawValue.uuidString.lowercased() == root,
      observed.turn?.state == .running, fence.revision == state.revision
    {
      image = observed
    } else {
      let peer = try operationTransport(profile, link)
      let snapshot: AgentProtocol.Thread
      do { snapshot = try await peer.thread(id: native) } catch {
        throw WorkspaceError(
          .cancellationUnconfirmed,
          "Couldn't check the current run. Refresh this thread before trying Stop again.",
          details: ["reason": "stop_snapshot_unavailable"])
      }
      guard snapshot.threadID == native, let fresh = try? Self.recovery(snapshot, generation: generation),
        let latest = owner.image, fresh.throughSeq.rawValue >= latest.thread.replay.through
      else {
        throw WorkspaceError(
          .protocolInvalid, "Couldn't verify the current thread. Refresh it before trying Stop again.",
          details: ["reason": "stop_snapshot_invalid"])
      }
      image = fresh
    }
    let target = VerifiedSnapshot(thread: native, image: image, deadline: deadline)
    guard try db.activeTurn(threadId: thread.id)?.id == active.id,
      image.generation.rawValue == generation, image.maintenance == nil,
      let turn = image.turn, turn.turnID.rawValue.uuidString.lowercased() == root,
      let run = image.run, run.runID == turn.currentRunID, run.turnID == turn.turnID,
      turn.state == .running || turn.state == .waiting
    else {
      // The observer may have committed the end during the read. If only the peer saw it,
      // reconcile the original submission through its receipt. Never cancel a successor.
      if image.maintenance == nil, image.turn?.turnID.rawValue.uuidString.lowercased() == root,
        image.turn?.state == .completed, let submission = UUID(uuidString: active.operationId),
        try db.activeTurn(threadId: thread.id)?.id == active.id
      {
        _ = try await checkStagedProtocolOperation(
          current.thread.projection, id: submission, via: link, verifiedSnapshot: target)
      }
      guard let saved = try db.turn(id: active.id), saved.status == .terminal else { throw changed }
      return TurnSend.Result(turn: saved)
    }
    let result = try await stagedProtocolOperation(
      current.thread.projection, id: id, action: .stop(run: run.runID.rawValue), attempt: .submit,
      via: link, verifiedSnapshot: target)
    guard result.status == .stopping, let saved = try db.turn(id: active.id) else {
      throw WorkspaceError(
        .cancellationUnconfirmed, "Refresh this thread to check whether the turn stopped.",
        details: ["reason": "stop_unconfirmed"])
    }
    return TurnSend.Result(turn: saved)
  }

  func respondToProtocolPrompt(
    _ thread: ConversationThread, params: RequestRespond.Params
  ) async throws -> RequestRespond.Result {
    // The CLI declines by request ID. Only a protocol approval translates that into a denial.
    guard params.answers == nil else { throw Self.recoveryRefusal }
    let decision: AgentProtocol.Decision
    switch (params.decision, params.decline == true) {
    case (.allowOnce, false): decision = .once
    case (.allowAlways, false): decision = .always
    case (.deny, false), (nil, true): decision = .deny
    default: throw Self.recoveryRefusal
    }
    let owner = try await observeProtocolConversation(thread)
    guard let image = owner.image else { throw Self.recoveryRefusal }
    defer { owner.submitted() }
    let result: ProtocolAnswerResult
    do {
      result = try await answerStagedProtocolRequest(
        image.thread, request: params.requestId, decision: decision, via: owner.link)
    } catch {
      // The answer reads the thread by itself. An observer that ended during that read has already taken the
      // live flag back, and the image it brings can hold the flag again.
      await endLiveReplies(threadId: thread.id)
      throw error
    }
    // An accepted batch was published with its receipt. Of an answer that is only kept, or whose receipt
    // was lost, the other surfaces hear here that the prompt takes no other.
    switch result {
    case .accepted: break
    case .draft, .uncertain:
      let state = image.thread.projection
      try? await context.eventLog.publishProtocolProjection(
        database: db, state: state.precondition, admission: state.admission)
    }
    guard let saved = try db.runtimeRequest(id: params.requestId) else { throw Self.recoveryRefusal }
    return RequestRespond.Result(request: saved)
  }

  /// A successful subscription can go quiet before the terminal lifecycle event.
  /// Only check a locally active turn after a full interval without cursor progress.
  private func refreshQuietTurns(
    _ owner: ProtocolConversation, thread: ConversationThread, coverage: ProtocolProjectionCoverage
  ) async {
    let key = Data(thread.id.utf8)
    var asked = Duration.zero
    var lookups = (run: "", count: 0)
    for await _ in owner.progress.stream {
      guard let prior = owner.image else {
        asked = .zero
        continue
      }
      do { try await Task.sleep(for: max(context.protocolQuietInterval, asked)) } catch { return }
      asked = .zero
      guard !closing, protocolConversations[key]?.owner === owner, let token = protocolObservers[key],
        let current = owner.image, current.thread.replay.through == prior.thread.replay.through,
        let active = try? db.activeTurn(threadId: thread.id), active.status != .waitingForUser
      else { continue }
      do {
        let image = try await recoverProtocolImage(
          connectionId: thread.connectionId, threadId: thread.id, coverage: coverage, via: owner.link,
          minimum: current.thread.replay.through, expected: current.thread.projection.precondition,
          observer: token, quietImage: current)
        guard !Task.isCancelled, protocolObservers[key] == token,
          owner.image?.thread.replay.through == current.thread.replay.through
        else { continue }
        owner.update(image)
        if current.recovery?.run?.runID != image.recovery?.run?.runID
          || current.recovery?.run?.phase != image.recovery?.run?.phase
        {
          owner.runChanges.continuation.yield(())
        }
        if let run = image.recovery?.run, run.phase == .settled {
          // Only the result is missing, and nothing says why a lookup of it failed, so there is an end to them.
          let ended = active.id + run.runID.rawValue.uuidString
          if lookups.run != ended { lookups = (ended, 0) }
          guard lookups.count < 7 else { continue }
          lookups.count += 1
          try await reconcileProtocolReceipts(image, via: owner)
        }
      } catch {
        // A concurrent observation or account change supersedes this read, and a refusal ends it.
        guard let wait = Self.outageWait(for: error) else { continue }
        // The subscription is still open, so nothing else would ask again. The server can name any wait.
        asked = min(wait, .seconds(300))
        owner.progress.continuation.yield(())
      }
    }
  }

  func reconcileProtocolConversation(_ thread: ConversationThread) async throws {
    closeProtocolConversation(Data(thread.id.utf8))
    // This caller owns the first receipt check. Starting a second one in the observer
    // would race the same operation while a permission is still pending.
    let owner = try await observeProtocolConversation(thread, reconcileOnOpen: false)
    guard let image = owner.image else { throw Self.recoveryRefusal }
    try await reconcileProtocolReceipts(image, via: owner)
  }

  /// Only lookups. A reconnect cannot submit a command or repeat a cancellation.
  func reconcileProtocolReceipts(_ image: RecoveryResult, via owner: ProtocolConversation) async throws {
    // A lookup that fails leaves an ended turn open, and no event will follow.
    defer { if image.recovery?.run?.phase == .settled { owner.progress.continuation.yield(()) } }
    let state = image.thread.projection
    let thread = state.precondition.owner.threadId
    if let turn = try db.activeTurn(threadId: thread), let id = UUID(uuidString: turn.operationId) {
      let snapshot: VerifiedSnapshot?
      if let recovery = image.recovery, recovery.run?.phase == .settled,
        let native = UUID(uuidString: state.precondition.owner.nativeThreadId)
      {
        snapshot = VerifiedSnapshot(thread: native, image: recovery)
      } else {
        snapshot = nil
      }
      _ = try await checkStagedProtocolOperation(state, id: id, via: owner.link, verifiedSnapshot: snapshot)
    }
    let pending = try db.unresolvedProtocolAnswers(state.precondition, admission: state.admission)
    for id in pending {
      _ = try await checkStagedProtocolAnswer(image.thread, id: id, via: owner.link)
    }
  }
}
