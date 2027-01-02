import Foundation
import Testing
import WorkspaceProtocol

@testable import B4Adapter
@testable import Coordinator
@testable import WorkspaceStorage

/// A single linked account exercises both the A5 event writer and A6 receipt writer.
enum ProtocolOperationTests {
  /// Set around a Stop, so the peer can tell Stop's own reads from the observer's.
  @TaskLocal fileprivate static var isStopping = false

  @Test static func passiveObservationRespectsRetryAfterAndStopsAtItsLimit() {
    let retry = AgentProtocolTransportError.http(status: 503, retryAfter: .seconds(1))
    let excessive = AgentProtocolTransportError.http(status: 503, retryAfter: .seconds(6))
    let denied = AgentProtocolRESTFailure(status: 403, diagnostic: .permissionDenied)
    #expect(SessionService.reconnectDelay(for: retry, attempt: 0) == .seconds(1))
    #expect(SessionService.reconnectDelay(for: retry, attempt: 6) == .seconds(2))
    #expect(SessionService.reconnectDelay(for: retry, attempt: 7) == nil)
    #expect(SessionService.reconnectDelay(for: excessive, attempt: 0) == nil)
    #expect(SessionService.reconnectDelay(for: denied, attempt: 0) == nil)
    #expect(
      SessionService.reconnectDelay(for: AgentProtocolTransportError.http(status: 401), attempt: 0) == nil)
  }

  static func verifyCoordinator(in scope: AccountScope, finishFirst: Bool) async throws {
    let peer = OperationPeer()
    let id = UUID().uuidString.lowercased()
    let operation = peer.token.uuidString.lowercased()
    let params = ThreadStart.Params(threadId: id, connectionId: "recovery", text: "hello")
    await #expect(throws: WorkspaceError.self) {
      try await scope.sessions.threadStart(params, operationId: operation, fromAnotherDevice: false)
    }
    #expect(try scope.database.thread(id: id) == nil)

    var context = await scope.sessions.context
    // Exercise the same observation, receipt and cancellation rules through both paths.
    let relay = !finishFirst
    if relay {
      context.configureProtocolExecution(
        flavor: .prod, accountHubURL: "https://hub.b4.run",
        bundleID: "com.cacheplane.b4app.coordinator", bundleFlavor: "prod")
    }
    context.protocolTransport = { _ in peer }
    let sessions = SessionService(context: context)
    defer { Task { await sessions.shutdown() } }
    func start() async throws -> ThreadStart.Result {
      try await sessions.threadStart(params, operationId: operation, fromAnotherDevice: relay)
    }
    if !relay {
      await #expect(throws: WorkspaceError.self) {
        try await sessions.threadStart(params, operationId: operation, fromAnotherDevice: true)
      }
    }
    #expect(await peer.creations.isEmpty)
    // First create loses its reply. The next one succeeds but subscription is refused.
    await #expect(throws: WorkspaceError.self) { try await start() }
    await #expect(throws: WorkspaceError.self) { try await start() }
    #expect(await peer.commands.isEmpty)
    #expect(try scope.database.turns(threadId: id).isEmpty)
    await peer.allowObservation()
    let started = try await start()
    #expect(started.thread.id == id && started.thread.nativeThreadId == id)
    #expect(started.turn.submission == .unknown)
    do {
      _ = try await sessions.turnInterrupt(.init(threadId: id), operationId: UUID().uuidString)
      Issue.record("Stop requires an acknowledged turn")
    } catch let error as WorkspaceError {
      #expect(error.details == ["reason": "stop_unacknowledged"])
    }
    #expect(await peer.cancelled.isEmpty)
    let sent = try await sessions.turnSend(.init(threadId: id, text: "hello"), operationId: operation)
    #expect(sent.turn.id == started.turn.id)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.turnSend(.init(threadId: id, text: "changed"), operationId: operation)
    }
    #expect(await peer.commands.count == 1)
    #expect(await peer.creations.map { $0.uuidString.lowercased() } == [id, id])

    let other = UUID().uuidString.lowercased()
    await #expect(throws: WorkspaceError.self) {
      try await sessions.threadStart(
        .init(threadId: other, connectionId: "recovery", text: "hello"), operationId: operation,
        fromAnotherDevice: true)
    }
    #expect(try scope.database.thread(id: other) == nil)
    await peer.exposeReceipt()
    // The durable receipt can arrive before the observer sees the running segment.
    await peer.setHead(.empty)
    _ = await sessions.reconcileAll(reason: "reconnect")
    let active = try #require(try scope.database.activeTurn(threadId: id))
    #expect(active.nativeTurnId == peer.runID && active.submission == .acknowledged)
    let profile = try await sessions.recoveryProfile(connectionId: "recovery", threadId: id)
    if finishFirst {
      await #expect(throws: WorkspaceError.self) {
        try await sessions.turnSend(
          .init(threadId: id, text: "hello"), operationId: operation, fromAnotherDevice: true)
      }
      await #expect(throws: WorkspaceError.self) {
        try await sessions.turnInterrupt(
          .init(threadId: id, expectedTurnId: active.id), operationId: UUID().uuidString,
          fromAnotherDevice: true)
      }
      // The remote reply wins while the local observer still shows this turn as running.
      await peer.setHead(.completed)
      let reads = await peer.threadReads
      let target = TurnInterrupt.Params(threadId: id, expectedTurnId: active.id)
      for _ in 0..<2 {
        let result = try await sessions.turnInterrupt(target, operationId: UUID().uuidString)
        #expect(result.turn.id == active.id && result.turn.outcome == .completed)
      }
      #expect(try scope.database.activeTurn(threadId: id) == nil)
      #expect(await peer.threadReads == reads + 1)
      #expect(await peer.cancelled.isEmpty)
      return
    }
    func revision() throws -> String? {
      try scope.database.protocolRecoveryFence(
        profile: profile.profile, threadId: id, admission: profile.admission
      ).revision
    }
    let replay = try await sessions.turnSend(
      .init(threadId: id, text: "hello"), operationId: operation, fromAnotherDevice: true)
    #expect(replay.turn.id == active.id)
    #expect(await peer.commands.count == 1)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.turnInterrupt(
        .init(threadId: id), operationId: UUID().uuidString, fromAnotherDevice: true)
    }
    for (head, reason) in [
      (OperationPeer.Head.unreadable, "stop_snapshot_unavailable"),
      (.stale, "stop_snapshot_invalid"), (.empty, "stop_target_changed"),
    ] {
      await peer.setHead(head)
      do {
        _ = try await sessions.turnInterrupt(.init(threadId: id), operationId: UUID().uuidString)
        Issue.record("Stop must refuse an unverified target")
      } catch let error as WorkspaceError {
        #expect(error.details == ["reason": .string(reason)])
      }
    }
    #expect(await peer.cancelled.isEmpty)
    await peer.setHead(.running)
    // A clean EOF is also a lost subscription. Recovery must re-open it without replaying commands.
    let observations = await peer.observations
    let owner = try await sessions.observeProtocolConversation(started.thread)
    await peer.disconnect()
    let reconnectDeadline = ContinuousClock.now + .seconds(3)
    while owner.image != nil && ContinuousClock.now < reconnectDeadline {
      if await peer.observations != observations { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    // A Send during reconnection must wait for the same observer, then consult its receipt.
    let recovered = try await sessions.turnSend(.init(threadId: id, text: "hello"), operationId: operation)
    #expect(recovered.turn.id == started.turn.id)
    #expect(await peer.commands.count == 1)
    #expect(await peer.observations == observations + 1)
    // On the next disconnect both the replacement snapshot and subscription return 503.
    // Leave the thread open. Only the passive observer can restore the same owner.
    await peer.disconnect(owner: owner, refuseRead: .http(status: 503), refuseSubscription: true)
    let deadline503 = ContinuousClock.now + .seconds(10)
    while await peer.observations == observations + 1 && ContinuousClock.now < deadline503 {
      if await sessions.protocolObservers[Data(id.utf8)] == nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(await peer.observations == observations + 2)
    await owner.waitForSubscription()
    #expect(owner.image?.recovery?.run?.phase == .running)
    #expect(await peer.commands.count == 1)
    #expect(await peer.cancelled.isEmpty)
    // A long stream can starve thread snapshots while exact Run control is still available.
    await peer.setHead(.unreadable)
    let before = try revision()
    func stop(_ turn: String) async throws -> TurnInterrupt.Result {
      try await $isStopping.withValue(true) {
        try await sessions.turnInterrupt(
          .init(threadId: id, expectedTurnId: turn), operationId: UUID().uuidString, fromAnotherDevice: true)
      }
    }
    await #expect(throws: WorkspaceError.self) { try await stop("previous-turn") }
    #expect(await peer.cancelled.isEmpty)
    let stopping = try await stop(active.id)
    // The observer reads a quiet run by itself every four seconds, which a busy Mac can take to get here.
    #expect(await peer.stopReads == 0)
    #expect(await peer.cancelled.map { $0.uuidString.lowercased() } == [peer.runID])
    #expect(stopping.turn.status == .stopping && stopping.turn.outcome == nil)
    // Only now can that read find the end, and write it.
    #expect(try revision() == before)
    // Only the first settled Thread read succeeds. The matching Run receipt is
    // available, even if an immediate second full transcript read would fail.
    await peer.allowOneFinalSnapshot()
    // The peer completes normally but never emits the final lifecycle event.
    // Leave the original subscription open, with no thread read or manual reconcile.
    let deadline = ContinuousClock.now + .seconds(9)
    while try scope.database.turn(operationId: operation)?.outcome == nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    let completed = try #require(try scope.database.turn(operationId: operation))
    #expect(completed.outcome == .completed)
    #expect(await peer.finalSnapshots == 1)
    let replies = try scope.database.displayItems(threadId: id).filter { $0.role == .assistant }
    #expect(replies.map { $0.payload["text"]?.stringValue } == ["complete reply"])
    let creation = UUID().uuidString.lowercased()
    let create = ThreadCreate.Params(connectionId: "recovery")
    let first = try await sessions.threadCreate(create, operationId: creation)
    let duplicate = try await sessions.threadCreate(create, operationId: creation)
    #expect(first.thread.id == creation && duplicate.thread.id == creation)
    #expect(await peer.creations.count == 3)
    #expect(await peer.cancelled.map { $0.uuidString.lowercased() } == [peer.runID])
    #expect(await peer.commands.count == 1)

    // Closing the conversation during backoff cancels the observer before any further GET.
    let subscription = await sessions.protocolConversations[Data(id.utf8)]
    let observer = try #require(subscription?.task)
    let priorReads = await peer.threadReads
    await peer.disconnect(owner: owner, refuseRead: .http(status: 503, retryAfter: .seconds(5)))
    let refusalDeadline = ContinuousClock.now + .seconds(10)
    while await peer.threadReads == priorReads && ContinuousClock.now < refusalDeadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(await peer.threadReads == priorReads + 1)
    await sessions.closeProtocolConversation(Data(id.utf8))
    await observer.value
    #expect(observer.isCancelled)
    #expect(await peer.threadReads == priorReads + 1)
  }

  /// What the read of a quiet turn is answered with while the turn ends unannounced.
  enum QuietRefusal: CaseIterable {
    case unavailable, dropped, storage, later, muchLater, denied, result, resultNeverSaid

    /// The first refusals can meet a read that was already due, so one alone would prove nothing.
    var count: Int { self == .muchLater ? 1 : 3 }

    var error: any Error {
      switch self {
      case .unavailable, .result, .resultNeverSaid: AgentProtocolTransportError.http(status: 503)
      case .dropped: AgentProtocolTransportError.unavailable(code: nil)
      case .storage: AgentProtocolRESTFailure(status: 503, diagnostic: .storageUnavailable)
      case .later, .muchLater: AgentProtocolTransportError.http(status: 503, retryAfter: wait)
      case .denied: AgentProtocolRESTFailure(status: 403, diagnostic: .permissionDenied)
      }
    }

    /// The server's own wait; the last one is over the five seconds a lost subscription waits.
    var wait: Duration {
      switch self {
      case .later: .milliseconds(300)
      case .muchLater: .seconds(6)
      default: .zero
      }
    }
  }

  static func verifyQuietReads(in scope: AccountScope, _ refusal: QuietRefusal) async throws {
    let peer = OperationPeer()
    let id = UUID().uuidString.lowercased()
    let operation = peer.token.uuidString.lowercased()
    var context = await scope.sessions.context
    context.protocolTransport = { _ in peer }
    context.protocolQuietInterval = .milliseconds(20)
    let sessions = SessionService(context: context)
    defer { Task { await sessions.shutdown() } }
    let params = ThreadStart.Params(threadId: id, connectionId: "recovery", text: "hello")
    await peer.allowObservation()
    // The first create loses its reply.
    await #expect(throws: WorkspaceError.self) {
      try await sessions.threadStart(params, operationId: operation, fromAnotherDevice: false)
    }
    _ = try await sessions.threadStart(params, operationId: operation, fromAnotherDevice: false)
    await peer.exposeReceipt()
    _ = await sessions.reconcileAll(reason: "reconnect")
    #expect(try scope.database.activeTurn(threadId: id)?.submission == .acknowledged)

    func outcome(within limit: Duration) async throws -> TurnOutcome? {
      let deadline = ContinuousClock.now + limit
      while ContinuousClock.now < deadline {
        if let outcome = try scope.database.turn(operationId: operation)?.outcome { return outcome }
        try await Task.sleep(for: .milliseconds(10))
      }
      return nil
    }
    let began = ContinuousClock.now
    switch refusal {
    case .result:
      // The thread cannot be read either after the first lookup. That must not use up the lookups.
      await peer.finishUnannounced(refusingRuns: 3, then: Array(repeating: refusal.error, count: 10))
    case .resultNeverSaid: await peer.finishUnannounced(refusingRuns: .max)
    default:
      await peer.finishUnannounced(refusing: Array(repeating: refusal.error, count: refusal.count))
    }
    func wait(for met: () async -> Bool) async throws {
      let deadline = ContinuousClock.now + .seconds(20)
      while await !met() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }
    if refusal == .denied {
      try await wait { await peer.refusedReads.count < refusal.count }
      #expect(try await outcome(within: .seconds(1)) == nil)
      // One, or two if another read was already due. Never all three.
      #expect(await (1...2).contains(peer.refusedReads.count))
    } else if refusal == .resultNeverSaid {
      try await wait { await peer.runReads == 7 }
      #expect(try await outcome(within: .seconds(1)) == nil)
      #expect(await peer.runReads == 7)
    } else {
      #expect(try await outcome(within: .seconds(20)) == .completed)
      #expect(began.duration(to: .now) >= refusal.wait * refusal.count)
    }
    #expect(await peer.commands.count == 1)
    #expect(await peer.cancelled.isEmpty)
  }

  /// A thread whose run another client started: an open reply and no local turn.
  private struct LiveReplyHarness {
    let peer = OperationPeer()
    let db: WorkspaceDatabase
    let context: SessionService.Context
    let sessions: SessionService
    let thread: ConversationThread
    let runs: Bool

    /// `runs`: the observer follows the run's own stream, as the app does; else the thread's.
    init(_ scope: AccountScope, runs: Bool) async throws {
      self.runs = runs
      let peer = self.peer
      let transport: any ProtocolRecoveryTransport = runs ? RunPeer(peer: peer) : peer
      await peer.allowObservation()
      await peer.showReply("growing")
      var context = await scope.sessions.context
      context.protocolTransport = { _ in transport }
      // The scope's own session reads the servers' one event stream, which a second reader's end would close.
      context.servers = nil
      self.context = context
      db = scope.database
      sessions = SessionService(context: context)
      let profile = ProtocolPermissionTests.profile
      thread = try db.insertThread(
        ConversationThread(
          id: "live", connectionId: profile.id, nativeThreadId: UUID().uuidString.lowercased(),
          nativeScope: try #require(profile.nativeScope)))
    }

    func reply() throws -> DisplayItem {
      try #require(try db.displayItems(threadId: thread.id).last { $0.role == .assistant })
    }

    /// What this thread's clients were told after `sequence`. The scope shares the log for its own events.
    func told(since sequence: Int) async throws -> [EventKind] {
      let log = context.eventLog
      return try #require(await log.replay(epoch: log.epoch, afterSequence: sequence))
        .filter { $0.event.threadId == thread.id }.map(\.event.kind)
    }

    /// An ordinary read opens the observer. `observeRuns` shows its image before its reader has opened the
    /// run's stream, so this waits for that too: a `disconnect` before it would find no stream to end.
    func open(
      _ service: SessionService? = nil
    ) async throws -> (owner: ProtocolConversation, task: Task<Void, Never>) {
      let service = service ?? sessions
      let follows = await peer.follows
      _ = try await service.threadRead(.init(threadId: thread.id))
      let deadline = ContinuousClock.now + .seconds(20)
      while runs, await peer.follows == follows, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      if runs { try #require(await peer.follows > follows) }
      let held = await service.protocolConversations[Data(thread.id.utf8)]
      let owner = try #require(held?.owner)
      let task = try #require(held?.task)
      return (owner, task)
    }

    /// The task of a conversation that was closed before it began, run from its start to its end.
    func runClosedObserver() async throws {
      let peer = self.peer
      let sessions = self.sessions
      let thread = self.thread
      let coverage = try ProtocolPermissionTests.coverage()
      let closed = ProtocolConversation { _ in peer }
      let task = Task {
        while !Task.isCancelled { await Task.yield() }
        await sessions.runProtocolObserver(closed, thread: thread, coverage: coverage, reconcileOnOpen: true)
      }
      task.cancel()
      await task.value
    }

    func isObserved() async -> Bool {
      await sessions.protocolConversations[Data(thread.id.utf8)] != nil
    }
  }

  static func verifyEndedObserver(in scope: AccountScope, runs: Bool) async throws {
    let h = try await LiveReplyHarness(scope, runs: runs)
    defer { Task { await h.sessions.shutdown() } }
    let log = h.context.eventLog
    let first = try await h.open()
    #expect(try h.db.turns(threadId: h.thread.id).isEmpty)
    #expect(try h.reply().isLiveReply)

    // The end of an observer that another has replaced says nothing about the run.
    let peer = h.peer
    try await h.runClosedObserver()
    #expect(try h.reply().isLiveReply)
    let held = await h.sessions.protocolConversations[Data(h.thread.id.utf8)]
    #expect(held?.owner === first.owner)

    // A refusal ends the observer for good.
    let before = await log.sequence
    await peer.disconnect(owner: first.owner, refuseRead: .http(status: 403))
    await first.task.value
    let left = try h.reply()
    #expect(!left.isLiveReply)
    #expect(left.payload["partial"] == true)
    #expect(left.payload["text"] == "growing")
    #expect(try await h.told(since: before) == [.threadUpdated])
    #expect(await !h.isObserved())

    // An open client reads the thread again on that event. If its observer is refused at once there is
    // nothing to take back, so nothing is published and the client does not go round again.
    let quiet = await log.sequence
    let reads = await peer.threadReads
    await peer.disconnect(refuseRead: .http(status: 403))
    _ = try await h.sessions.threadRead(.init(threadId: h.thread.id))
    #expect(await peer.threadReads == reads + 1)
    #expect(try await h.told(since: quiet).isEmpty)
    #expect(await !h.isObserved())

    // The next ordinary read finds the run still going; closing the conversation ends it again.
    let second = try await h.open()
    #expect(try h.reply().isLiveReply)
    await h.sessions.closeProtocolConversation(Data(h.thread.id.utf8))
    await second.task.value
    #expect(try !h.reply().isLiveReply)

    // A flag that the replaced conversation left goes even if the one after it was closed before it began.
    _ = try await h.sessions.recoverStagedProtocolThread(
      connectionId: h.thread.connectionId, threadId: h.thread.id,
      coverage: ProtocolPermissionTests.coverage(), via: peer.link)
    #expect(try h.reply().isLiveReply)
    let last = await peer.threadReads
    try await h.runClosedObserver()
    #expect(try !h.reply().isLiveReply)
    #expect(await peer.threadReads == last)
  }

  static func verifyLiveReplyAtStartUp(in scope: AccountScope) async throws {
    let h = try await LiveReplyHarness(scope, runs: true)
    // Also when `open` throws: the observer must not outlive the test's database.
    defer { Task { await h.sessions.shutdown() } }
    let observer = try await h.open()
    await h.sessions.shutdown()
    await observer.task.value
    // A closing session writes nothing: its database is about to close.
    #expect(try h.reply().isLiveReply)

    let next = SessionService(context: h.context)
    defer { Task { await next.shutdown() } }
    await next.start()
    #expect(try !h.reply().isLiveReply)
    #expect(try h.reply().payload["partial"] == true)
    _ = try await h.open(next)
    #expect(try h.reply().isLiveReply)
  }

  static func verifyBusyStarts(in scope: AccountScope) async throws {
    let peer = OperationPeer()
    let db = scope.database
    let profile = ProtocolPermissionTests.profile
    let thread = try db.insertThread(
      ConversationThread(
        id: "busy", connectionId: profile.id, nativeThreadId: UUID().uuidString.lowercased(),
        nativeScope: try #require(profile.nativeScope)))
    let prepared = try await scope.sessions.prepareStagedProtocolProjection(
      connectionId: profile.id, threadId: thread.id, epoch: .b4(peer.generation),
      coverage: ProtocolPermissionTests.coverage())
    _ = try db.saveDraft(threadId: thread.id, text: "keep this")
    func send(_ id: UUID, _ attempt: ProtocolAttempt) async throws -> ProtocolOperationState {
      try await scope.sessions.stagedProtocolOperation(
        prepared, id: id, action: .start(message: id, text: "keep this"), attempt: attempt, via: peer.link)
    }

    // Another client owns the current turn. Even an idle top-level status cannot override recovery.
    for head in [OperationPeer.Head.busy, .interrupted, .running, .waiting] {
      await peer.setHead(head)
      let error = await #expect(throws: WorkspaceError.self) { try await send(UUID(), .submit) }
      #expect(error?.details?["reason"] == "turn_active")
    }
    for head in [OperationPeer.Head.unreadable, .stale] {
      await peer.setHead(head)
      await #expect(throws: WorkspaceError.self) { try await send(UUID(), .submit) }
    }
    let noOperations = try db.read {
      try $0.execute(#"SELECT 1 FROM "protocolOperations" WHERE "threadId"=$1"#, [thread.id]).rows.isEmpty
    }
    #expect(noOperations)
    #expect(try db.turns(threadId: thread.id).isEmpty)
    #expect(try db.displayItems(threadId: thread.id).isEmpty)
    #expect(await peer.commands.isEmpty)
    #expect(try db.draft(threadId: thread.id)?.text == "keep this")

    // A concurrent start can still win after the GET, and a peer can refuse for its own reasons
    // (b4run 0.15.16 takes nothing after a failed turn: `not_supported`). A definitive refusal
    // must not leave a reconciling turn, nor allow this ID to be dispatched again when the thread
    // becomes idle, and the message keeps why.
    let definitive: [AgentProtocolDiagnostic] = [
      .invalidArgument, .threadBusy, .notSupported, .staleGeneration, .capacityExceeded, .notFound,
      .permissionDenied, .authRequired,
    ]
    for code in definitive {
      let id = UUID()
      await peer.setHead(.empty)
      await peer.refuse(with: code)
      let result = try await send(id, .submit)
      #expect(result.status == .notApplied && result.run == nil)
      let turn = try #require(try db.turn(operationId: id.uuidString.lowercased()))
      #expect(turn.status == .terminal && turn.outcome == .failed && turn.submission == .prepared)
      let message = try #require(try db.displayItems(threadId: thread.id).first { $0.turnId == turn.id })
      #expect(
        message.payload == ["text": "keep this", "sendFailure": .string("protocol_" + code.rawValue)])
      #expect(try db.draft(threadId: thread.id)?.text == "keep this")
      await peer.setHead(.unreadable)
      #expect(try await send(id, .submit).status == .notApplied)
      #expect(try await send(id, .retry).status == .notApplied)
    }
    #expect(await peer.commands.count == definitive.count)

    // The peer could not say whether it took this one, so it is still checked, never called unsent.
    let id = UUID()
    await peer.setHead(.empty)
    await peer.refuse(with: .storageUnavailable)
    #expect(try await send(id, .submit).status == .unknown)
    let turn = try #require(try db.turn(operationId: id.uuidString.lowercased()))
    #expect(turn.status == .reconciling && turn.submission == .unknown)
    let message = try #require(try db.displayItems(threadId: thread.id).first { $0.turnId == turn.id })
    #expect(message.payload == ["text": "keep this"])
  }

  static func verify(in scope: AccountScope, coverage: ProtocolProjectionCoverage) async throws {
    let db = scope.database
    let sessions = scope.sessions
    let peer = OperationPeer()
    let link = peer.link
    let native = UUID()
    await #expect(throws: WorkspaceError.self) {
      try await sessions.createStagedProtocolThread(connectionId: "owned", id: native, via: link)
    }
    let thread = try await sessions.createStagedProtocolThread(connectionId: "owned", id: native, via: link)
    #expect(await peer.creations == [native, native])
    let epoch = ProtocolProjectionEpoch.b4(peer.generation)
    let prepared = try await sessions.prepareStagedProtocolProjection(
      connectionId: "owned", threadId: thread.id, epoch: epoch, coverage: coverage)
    let id = peer.token
    let message = UUID()
    let action = AgentProtocol.Action.start(message: message, text: "hello")
    func send(_ attempt: ProtocolAttempt) async throws -> ProtocolOperationState {
      try await sessions.stagedProtocolOperation(
        prepared, id: id, action: action, attempt: attempt, via: link)
    }
    await #expect(throws: WorkspaceError.self) {
      try await sessions.stagedProtocolOperation(
        prepared, id: id, action: action, attempt: .submit, via: peer.offline)
    }
    #expect(try db.turns(threadId: thread.id).isEmpty)
    _ = try db.write { c in
      try c.execute(
        """
        CREATE CONSTRAINT TRIGGER refuse_intent AFTER INSERT ON public."protocolOperations"
          DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.refuse_projection_commit()
        """)
    }
    await #expect(throws: WorkspaceError.self) { try await send(.submit) }
    #expect(try db.turns(threadId: thread.id).isEmpty)
    #expect(try db.displayItems(threadId: thread.id).isEmpty)
    #expect(await peer.commands.isEmpty)
    _ = try db.write { try $0.execute(#"DROP TRIGGER refuse_intent ON public."protocolOperations""#) }
    #expect(try await send(.submit).status == .unknown)
    // Our own start may now be the busy turn. A duplicate, lookup and exact replay still work.
    let reads = await peer.threadReads
    #expect(try await send(.submit).status == .unknown)
    #expect(try await send(.check).status == .noMatch)
    await peer.refuse(with: .invalidArgument)
    #expect(try await send(.retry).status == .unknown)
    await peer.refuse(with: nil)
    #expect(await peer.threadReads == reads)
    let commands = await peer.commands
    #expect(commands.count == 2 && commands.first == commands.last)
    #expect(commands.first?["metadata"]?["b4"]?["submissionId"] == .string(id.uuidString.lowercased()))
    #expect(try db.turns(threadId: thread.id).map(\.submission) == [.unknown])
    #expect(try db.displayItems(threadId: thread.id).count == 1)

    // The event arrives first. Its matching message must not acknowledge the operation.
    let segment = ProtocolProjectionSegment(
      namespace: [], nativeRunId: peer.runID, rootRunId: peer.runID,
      facts: try ProtocolProjectionJSON(utf8: Data(#"{"partial":true}"#.utf8)),
      presentation: [
        ProtocolProjectionPresentation(
          nativeItemId: message.uuidString.lowercased(), role: .user, content: .text("hello")),
        ProtocolProjectionPresentation(nativeItemId: "response", role: .assistant, content: .text("ready")),
      ])
    _ = try await sessions.applyStagedProtocolProjection(
      prepared, position: .b4(eventId: "b4e1.\(peer.generation).1", sequence: 1), segments: [segment])
    #expect(try db.turns(threadId: thread.id).first?.nativeTurnId == nil)
    _ = try db.write { c in
      try c.execute(
        """
        CREATE CONSTRAINT TRIGGER refuse_receipt AFTER UPDATE ON public."protocolOperations"
          DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.refuse_projection_commit()
        """)
    }
    await #expect(throws: WorkspaceError.self) { try await send(.retry) }
    #expect(try db.turns(threadId: thread.id).map(\.submission) == [.unknown])
    _ = try db.write { try $0.execute(#"DROP TRIGGER refuse_receipt ON public."protocolOperations""#) }
    #expect(try await send(.retry).status == .accepted)
    #expect(try await send(.retry).run == peer.runID)
    #expect(await peer.commands.count == 2)
    #expect(try db.turns(threadId: thread.id).map(\.nativeTurnId) == [peer.runID])
    let confirmed = try #require(try db.turn(operationId: id.uuidString.lowercased()))
    #expect(try db.displayItems(threadId: thread.id).map(\.turnId) == [confirmed.id, confirmed.id])
    await #expect(throws: WorkspaceError.self) {
      try await sessions.stagedProtocolOperation(
        prepared, id: id, action: .start(message: message, text: "different"), attempt: .retry, via: link)
    }
    let run = try #require(UUID(uuidString: peer.runID))
    let stop = UUID()
    func cancel(_ target: UUID, _ attempt: ProtocolAttempt) async throws -> ProtocolOperationState {
      try await sessions.stagedProtocolOperation(
        prepared, id: target == run ? stop : UUID(), action: .stop(run: target), attempt: attempt, via: link)
    }
    #expect(try await cancel(UUID(), .submit).status == .unknown)
    #expect(try await cancel(run, .submit).status == .stopping)
    #expect(try db.turns(threadId: thread.id).first?.outcome == nil)
    #expect(try await cancel(run, .check).status == .completed)
    #expect(try db.turns(threadId: thread.id).first?.outcome == .completed)
    #expect(await peer.cancelled == [run])
    await peer.advanceSegment()
    let staleStop = try await sessions.stagedProtocolOperation(
      prepared, id: UUID(), action: .stop(run: run), attempt: .submit, via: link)
    #expect(staleStop.status == .unknown)
    #expect(await peer.cancelled == [run])
    let outcome = try await sessions.checkStagedProtocolOperation(prepared, id: id, via: link)
    #expect(outcome.status == .completed)
    let nextID = UUID()
    let nextAction = AgentProtocol.Action.start(message: UUID(), text: "next")
    let next = try await sessions.stagedProtocolOperation(
      prepared, id: nextID, action: nextAction, attempt: .submit, via: link)
    #expect(next.status == .unknown)
    #expect(try db.turns(threadId: thread.id).count == 2)
    let nextTurn = try #require(try db.turn(operationId: nextID.uuidString.lowercased()))
    let beforeAbandon = await peer.commands.count
    await peer.onSearch {
      _ = try db.updateTurn(id: nextTurn.id) {
        $0.status = .terminal
        $0.outcome = .failed
      }
    }
    await #expect(throws: WorkspaceError.self) {
      try await sessions.stagedProtocolOperation(
        prepared, id: nextID, action: nextAction, attempt: .retry, via: link)
    }
    #expect(await peer.commands.count == beforeAbandon)
    try await verifyUncertainOperations(scope, peer, prepared, coverage)
  }

  /// A new steer or fork goes only to a host that offers it now (D-293): the descriptor is read before
  /// the submission, and a refused one is neither stored nor sent.
  private static func verifyControls(
    _ scope: AccountScope, _ peer: OperationPeer, _ prepared: StagedProtocolProjection, run: UUID
  ) async throws {
    let sessions = scope.sessions
    let link = peer.link
    let before = await peer.commands.count
    let reads = await peer.descriptorReads
    func refused(_ action: AgentProtocol.Action, control: String) async throws {
      let id = UUID()
      let error = await #expect(throws: WorkspaceError.self) {
        try await sessions.stagedProtocolOperation(
          prepared, id: id, action: action, attempt: .submit, via: link)
      }
      #expect(error?.code == .unsupportedCapability)
      #expect(error?.details?["control"] == .string(control))
      let stored = try scope.database.read {
        try $0.execute(
          #"SELECT COUNT(*) AS "n" FROM "protocolOperations" WHERE "operationId" = $1"#,
          [id.uuidString.lowercased()]
        ).rows.first?.int("n")
      }
      #expect(stored == 0)
    }
    // The corpus host forks nothing.
    try await refused(.fork(checkpoint: UUID()), control: "fork")
    // A host that stopped offering injection refuses a steer.
    await peer.advertise(.object(["injection": .bool(false)]))
    try await refused(.inject(run: run, text: "more"), control: "injection")
    // An unreadable descriptor refuses too.
    await peer.advertise(nil)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.stagedProtocolOperation(
        prepared, id: UUID(), action: .inject(run: run, text: "more"), attempt: .submit, via: link)
    }
    #expect(await peer.commands.count == before)
    #expect(await peer.descriptorReads == reads + 3)
    // Offered again: the steer is sent.
    await peer.advertise(.object(["injection": .bool(true)]))
    _ = try await sessions.stagedProtocolOperation(
      prepared, id: UUID(), action: .inject(run: run, text: "more"), attempt: .submit, via: link)
    #expect(await peer.commands.count == before + 1)
    #expect(await peer.descriptorReads == reads + 4)
  }

  static func verifyRevocation(in scope: AccountScope) async throws {
    let peer = OperationPeer()
    await #expect(throws: WorkspaceError.self) {
      try await scope.sessions.createStagedProtocolThread(connectionId: "owned", id: UUID(), via: peer.link)
    }
    #expect(await peer.creations.isEmpty)
  }

  private static func verifyUncertainOperations(
    _ scope: AccountScope, _ peer: OperationPeer, _ prepared: StagedProtocolProjection,
    _ coverage: ProtocolProjectionCoverage
  ) async throws {
    let sessions = scope.sessions
    let link = peer.link
    let run = try #require(UUID(uuidString: peer.runID))
    let injection = AgentProtocol.Action.inject(run: run, text: "more")
    let refusals: [(AgentProtocolDiagnostic, ProtocolOperationState.Status)] = [
      (.submissionConflict, .conflict), (.submissionTargetGone, .gone), (.receiptExpired, .expired),
    ]
    for (diagnostic, expected) in refusals {
      let id = UUID()
      await peer.refuse(with: diagnostic)
      let refusal = try await sessions.stagedProtocolOperation(
        prepared, id: id, action: injection, attempt: .submit, via: link)
      #expect(refusal.status == expected)
      let count = await peer.commands.count
      let retry = try await sessions.stagedProtocolOperation(
        prepared, id: id, action: injection, attempt: .retry, via: link)
      #expect(retry.status == expected)
      #expect(await peer.commands.count == count)
    }
    await peer.refuse(with: nil)
    try await verifyControls(scope, peer, prepared, run: run)
    let delayed = UUID()
    _ = try await sessions.stagedProtocolOperation(
      prepared, id: delayed, action: injection, attempt: .submit, via: link)
    let beforeLookup = await peer.commands.count
    let db = scope.database
    await peer.onSearch {
      _ = try db.write { c in
        try c.execute(
          #"UPDATE "protocolOperations" SET "createdAt"='2000-01-01T00:00:00.000000Z' WHERE "operationId"=$1"#,
          [delayed.uuidString.lowercased()])
      }
    }
    await #expect(throws: WorkspaceError.self) {
      try await sessions.stagedProtocolOperation(
        prepared, id: delayed, action: injection, attempt: .retry, via: link)
    }
    #expect(await peer.commands.count == beforeLookup)

    let generic = Connection(
      id: "generic", kind: .agentProtocol, label: "Generic", target: "https://example.invalid",
      nativeScope: #"["agent-protocol-v1","agentProtocol","https://example.invalid"]"#,
      peerProfile: .agentProtocol, agentId: "fixture", authMode: .some(.none))
    try await sessions.insertStagedProtocolProfile(generic)
    let thread = try await sessions.createStagedProtocolThread(
      connectionId: generic.id, id: UUID(), via: link)
    let local = try await sessions.prepareStagedProtocolProjection(
      connectionId: generic.id, threadId: thread.id, epoch: .local("local"), coverage: coverage)
    let token = UUID()
    let action = AgentProtocol.Action.start(message: UUID(), text: "generic")
    let reads = await peer.threadReads
    let first = try await sessions.stagedProtocolOperation(
      local, id: token, action: action, attempt: .submit, via: link)
    let count = await peer.commands.count
    let retry = try await sessions.stagedProtocolOperation(
      local, id: token, action: action, attempt: .retry, via: link)
    #expect(first.status == .unknown && retry.status == .unknown)
    #expect(await peer.threadReads == reads)
    #expect(await peer.commands.count == count)
  }
}

private actor OperationPeer: ProtocolRecoveryTransport {
  var mayObserve = false
  var receiptVisible = false

  func allowObservation() { mayObserve = true }
  func exposeReceipt() { receiptVisible = true }

  var observations = 0
  private var disconnectStream: (@Sendable () -> Void)?
  private weak var outageOwner: ProtocolConversation?
  private var refuseRead: AgentProtocolTransportError?
  private var refuseSubscription = false

  func disconnect(
    owner: ProtocolConversation? = nil, refuseRead: AgentProtocolTransportError? = nil,
    refuseSubscription: Bool = false
  ) {
    outageOwner = owner
    self.refuseRead = refuseRead
    self.refuseSubscription = refuseSubscription
    disconnectStream?()
  }

  func observe(threadID: String, body: AgentProtocol.Value) async throws -> AgentProtocolClient.Observation {
    if refuseSubscription {
      #expect(refuseRead == nil)
      refuseSubscription = false
      throw AgentProtocolRESTFailure(status: 503, diagnostic: .storageUnavailable)
    }
    guard mayObserve else { throw AgentProtocolTransportError.invalidResponse }
    #expect(body["b4"]?["generation"] == .string(generation))
    #expect(body["channels"] == .array([.string("messages"), .string("input"), .string("lifecycle")]))
    let pair = AsyncThrowingStream<AgentProtocolReceivedEvent, any Error>.makeStream()
    observations += 1
    disconnectStream = { pair.continuation.finish() }
    return AgentProtocolClient.Observation(events: pair.stream, cancel: { pair.continuation.finish() })
  }

  /// How often the run's own stream was opened (`RunPeer`).
  private(set) var follows = 0

  /// The run's stream: open until `disconnect`, which loses it.
  func follow() async throws {
    let ended = AsyncStream<Void>.makeStream()
    disconnectStream = { ended.continuation.finish() }
    follows += 1
    for await _ in ended.stream {}
    guard !Task.isCancelled else { return }
    throw AgentProtocolTransportError.unavailable(code: nil)
  }

  func history(thread: UUID, before: String) async throws -> [AgentProtocol.B4ThreadState] {
    throw AgentProtocolTransportError.invalidResponse
  }

  enum Head { case empty, busy, interrupted, running, waiting, unreadable, stale, completed }
  var head = Head.empty
  var threadReads = 0
  var stopReads = 0

  func setHead(_ head: Head) { self.head = head }

  private var growing: String?

  /// The run goes on and its reply reads `text`, in a record that is still open.
  func showReply(_ text: String) {
    head = .running
    growing = text
  }

  private var limitFinalReads = false
  private(set) var finalSnapshots = 0

  func allowOneFinalSnapshot() {
    head = .running
    limitFinalReads = true
  }

  private var endedUnannounced = false
  private(set) var refusedReads: [any Error] = []
  private var refusedRuns = 0
  private var refusedAfterRun: [any Error] = []
  var runReads = 0

  /// The run completes with no event, and the next reads of the thread, or of the run, are refused.
  func finishUnannounced(
    refusing errors: [any Error] = [], refusingRuns runs: Int = 0, then later: [any Error] = []
  ) {
    head = .completed
    endedUnannounced = true
    refusedReads = errors
    refusedRuns = runs
    refusedAfterRun = later
    runReads = 0
  }

  let generation = UUID().uuidString.lowercased()
  let token = UUID()
  let runID = UUID().uuidString.lowercased()
  var successor: String?
  var current: String { successor ?? runID }

  func advanceSegment() { successor = UUID().uuidString.lowercased() }

  var creations: [UUID] = []
  var commands: [AgentProtocol.Object] = []
  var cancelled: [UUID] = []
  var refusal: AgentProtocolDiagnostic?
  var pendingSearch: (@Sendable () throws -> Void)?

  func onSearch(_ action: @escaping @Sendable () throws -> Void) { pendingSearch = action }

  /// The `run.b4.controls` the agent's descriptor advertises (D-293); nil: the descriptor cannot be read.
  var controls: AgentProtocol.Value? = .object(["injection": .bool(true), "fork": .bool(false)])
  var descriptorReads = 0

  func advertise(_ controls: AgentProtocol.Value?) { self.controls = controls }

  private struct Corpus: Decodable {
    struct Entry: Decodable { let name: String; let value: AgentProtocol.Value }
    let b4: [Entry]
  }

  func agent(id: String) async throws -> AgentProtocol.Agent {
    descriptorReads += 1
    guard let controls else { throw AgentProtocolTransportError.unavailable(code: nil) }
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("B4AdapterTests/Fixtures/agent-protocol/agent-protocol.fixtures.json")
    let corpus = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: url))
    var row = try #require(corpus.b4.first { $0.name == "supported injection advertises schema and limits" })
      .value
    row["agent_id"] = .string(id)
    if case .object(let flags) = controls {
      for (key, value) in flags { row["capabilities"]?["run.b4.controls"]?[key] = value }
    }
    return try JSONDecoder().decode(AgentProtocol.Agent.self, from: JSONEncoder().encode(row))
  }

  func refuse(with diagnostic: AgentProtocolDiagnostic?) { refusal = diagnostic }

  /// The closed error code b4run sends beside each diagnostic.
  private static func wireCode(_ diagnostic: AgentProtocolDiagnostic) -> String {
    switch diagnostic {
    case .notSupported: "not_supported"
    case .notFound: "no_such_run"
    case .permissionDenied, .authRequired: "permission_denied"
    case .storageUnavailable: "unknown_error"
    default: "invalid_argument"
    }
  }

  nonisolated var link: StagedProtocolLink {
    StagedProtocolLink(
      online: { true }, observing: { _, _, _ in true }, receiptSeconds: 604_800, transport: { _ in self })
  }

  nonisolated var offline: StagedProtocolLink {
    StagedProtocolLink(
      online: { false }, observing: { _, _, _ in false }, receiptSeconds: nil, transport: { _ in self })
  }

  func createThread(_ request: AgentProtocol.ThreadCreateRequest) async throws -> AgentProtocol.Thread {
    creations.append(request.threadID)
    #expect(request.body["if_exists"] == .string("do_nothing"))
    if creations.count == 1 { throw AgentProtocolTransportError.invalidResponse }
    return try await thread(id: request.threadID)
  }

  func command(threadID: String, command: AgentProtocol.Command) async throws -> AgentProtocolFrame {
    commands.append(command.params)
    if command.method == .runStart {
      head = .running
      if let refusal {
        let body = """
          {"type":"error","id":1,"error":"\(Self.wireCode(refusal))","message":"refused",
           "meta":{"b4":{"v":1,"code":"\(refusal.rawValue)"}}}
          """
        return try AgentProtocolDecoder.decode(Data(body.utf8), policy: .negotiatedB4V1)
      }
    }
    if let refusal { throw refusal }
    throw AgentProtocolTransportError.invalidResponse
  }

  func cancelRun(id: UUID, wait: Bool) async throws {
    cancelled.append(id)
    #expect(!wait)
  }

  func lookupOperation(_ query: AgentProtocol.OperationLookupRequest) async throws -> [AgentProtocol.B4Run] {
    if let pendingSearch {
      self.pendingSearch = nil
      try pendingSearch()
      return []
    }
    #expect(query.submissionID.rawValue == token)
    #expect(query.operationThreadID.rawValue == creations.first)
    guard receiptVisible || commands.count >= 2 else { return [] }
    return [try JSONDecoder().decode(AgentProtocol.B4Run.self, from: runData())]
  }

  func run(id: UUID) async throws -> AgentProtocol.Run {
    runReads += 1
    guard runReads > refusedRuns else {
      if runReads == 1 { refusedReads = refusedAfterRun }
      throw AgentProtocolTransportError.http(status: 503)
    }
    #expect(id.uuidString.lowercased() == current)
    return try JSONDecoder().decode(AgentProtocol.Run.self, from: runData())
  }

  private func runData() throws -> Data {
    let native = try #require(creations.first).uuidString.lowercased()
    let operation = token.uuidString.lowercased()
    let running = cancelled.isEmpty && head != .completed
    let status = running ? "pending" : "success"
    let phase = running ? "running" : "settled"
    let reason = running ? "" : #","reason":"completed""#
    let body = """
      {"run_id":"\(current)","thread_id":"\(native)","status":"\(status)",
       "created_at":"2026-11-05T12:00:00Z","updated_at":"2026-11-05T12:00:00Z",
       "metadata":{"b4":{"v":1,"generation":"\(generation)","turnId":"\(runID)",
       "submissionId":"\(operation)","phase":"\(phase)","continuation":"none","effectsUncertain":false,
       "acceptedAt":"2026-11-05T12:00:00Z"\(reason),
       "lookup":{"state":"accepted","submissionKind":"b4","submissionId":"\(operation)",
       "receipt":{"submissionId":"\(operation)","submissionKind":"b4","runId":"\(runID)",
       "turnId":"\(runID)","acceptedAt":"2026-11-05T12:00:00Z","replayed":false,"disposition":"accepted"}}}}}
      """
    return Data(body.utf8)
  }

  func thread(id: UUID) async throws -> AgentProtocol.Thread {
    threadReads += 1
    if ProtocolOperationTests.isStopping { stopReads += 1 }
    if !refusedReads.isEmpty { throw refusedReads.removeFirst() }
    // Don't consume the simulated outage on a liveness read while the owner is still subscribed.
    if let refuseRead, outageOwner?.image == nil {
      self.refuseRead = nil
      throw refuseRead
    }
    if limitFinalReads && id == creations.first && !cancelled.isEmpty {
      finalSnapshots += 1
      guard finalSnapshots == 1 else { throw AgentProtocolTransportError.http(status: 503) }
    }
    guard head != .unreadable else { throw AgentProtocolTransportError.invalidResponse }
    let generation = head == .stale ? UUID().uuidString.lowercased() : self.generation
    let summary: String
    if head == .running || head == .waiting || head == .completed {
      let waiting = head == .waiting
      let running = head == .running && cancelled.isEmpty
      let status = waiting ? "interrupted" : (running ? "pending" : "success")
      let phase = running ? "running" : "settled"
      let state = waiting ? "waiting" : (running ? "running" : "completed")
      let continuation = waiting ? "waiting" : "none"
      let reason = running ? "" : #","reason":"\#(waiting ? "permission" : "completed")""#
      summary = """
        "turn":{"turnId":"\(runID)","currentRunId":"\(current)","state":"\(state)",
        "continuation":"\(continuation)"},
        "run":{"runId":"\(current)","turnId":"\(runID)","agentId":"fixture","status":"\(status)",
        "phase":"\(phase)","continuation":"\(continuation)","effectsUncertain":false\(reason)}
        """
    } else {
      summary = #""turn":null,"run":null"#
    }
    let status = head == .interrupted ? "interrupted" : (head == .busy ? "busy" : "idle")
    let recovered = observations > 1 && (endedUnannounced || !cancelled.isEmpty) && id == creations.first
    let seq = recovered ? 2 : 1
    let text = recovered ? "complete reply" : growing
    let reply =
      text.map { #""messages":[{"id":"reply","role":"assistant","content":"\#($0)"}],"# } ?? ""
    let activity =
      growing == nil
      ? ""
      : """
      {"id":"reply","namespace":[],"runId":"\(current)","turnId":"\(runID)","type":"message",
       "payload":{"messageId":"reply"},"state":"open","sourceSeq":1,"effectsUncertain":false}
      """
    let body = """
      {"thread_id":"\(id.uuidString.lowercased())","status":"\(status)",
       "created_at":"2026-11-05T12:00:00Z","updated_at":"2026-11-05T12:00:00Z",
       \(reply)"metadata":{"b4":{"v":1,"generation":"\(generation)","throughSeq":\(seq),
       "eventId":"b4e1.\(generation).\(seq)","revision":"r\(seq)","maintenance":null,"pending":[],"activity":[\(activity)],
       "history":{"anchor":"a","complete":true,"nextBefore":null},
       "retention":{"replaySeconds":1,"replayBytes":1,"oldestSeq":1,"latestSeq":\(seq),
       "receiptSecondsAfterSettlement":604800},\(summary)}}}
      """
    return try JSONDecoder().decode(AgentProtocol.Thread.self, from: Data(body.utf8))
  }
}

/// The same peer on the path the app takes: its observer follows the run's stream (D-430).
private struct RunPeer: ProtocolRecoveryTransport, ProtocolRunTransport {
  let peer: OperationPeer

  // ProtocolRunTransport
  func submitRun(_ submission: AgentProtocol.RunSubmission) async throws -> AgentProtocol.B4Run {
    Issue.record("Nothing here sends")
    throw AgentProtocolTransportError.invalidResponse
  }
  func followRun(_ run: UUID, changed: @Sendable () -> Void) async throws { try await peer.follow() }

  // ProtocolRecoveryTransport
  func history(thread: UUID, before: String) async throws -> [AgentProtocol.B4ThreadState] {
    try await peer.history(thread: thread, before: before)
  }
  func observe(threadID: String, body: AgentProtocol.Value) async throws -> AgentProtocolClient.Observation {
    try await peer.observe(threadID: threadID, body: body)
  }

  // ProtocolOperationTransport
  func agent(id: String) async throws -> AgentProtocol.Agent { try await peer.agent(id: id) }
  func createThread(_ request: AgentProtocol.ThreadCreateRequest) async throws -> AgentProtocol.Thread {
    try await peer.createThread(request)
  }
  func thread(id: UUID) async throws -> AgentProtocol.Thread { try await peer.thread(id: id) }
  func run(id: UUID) async throws -> AgentProtocol.Run { try await peer.run(id: id) }
  func lookupOperation(_ query: AgentProtocol.OperationLookupRequest) async throws -> [AgentProtocol.B4Run] {
    try await peer.lookupOperation(query)
  }
  func command(threadID: String, command: AgentProtocol.Command) async throws -> AgentProtocolFrame {
    try await peer.command(threadID: threadID, command: command)
  }
  func cancelRun(id: UUID, wait: Bool) async throws { try await peer.cancelRun(id: id, wait: wait) }
}
