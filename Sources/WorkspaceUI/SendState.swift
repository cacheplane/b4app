import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// Where one of the phone's sends stands (M8c spec, "Sending and its states"). The Mac keeps these
/// only for a new thread's start (settled by its coordinator's reply, never "not confirmed"); its
/// other sends go over its own socket and show the turn as they always have.
public enum SendState: Sendable, Equatable {
  /// Sent, no answer yet. The draft stays.
  case sending
  /// The Mac made the turn; the draft is cleared (the Mac clears it everywhere, M8b).
  case accepted(turnId: String)
  /// The Mac made the turn, then failed it (its error carries `details.turnId`). Shown as the turn.
  case acceptedWithError(turnId: String, WorkspaceError)
  /// Nothing was made (`device_offline`, `rate_limited`, a Mac error without a `turnId`): the
  /// message is removed, the reason shown, the draft kept.
  case refused(WorkspaceError)
  /// The Mac may have it (`relay_timeout`, the link dropped, no answer in time). Settled only by a
  /// synced turn with this send's id or by `turn.lookup`.
  case notConfirmed
  /// `turn.lookup` answered `none`: the Mac never ran it. The draft is there to send again.
  case didNotReach

  /// Still open: the Mac may yet run it, so no second send is offered.
  public var isUnsettled: Bool {
    switch self {
    case .sending, .notConfirmed: return true
    default: return false
    }
  }

  /// The turn the Mac made, once accepted.
  public var turnId: String? {
    switch self {
    case .accepted(let id), .acceptedWithError(let id, _): return id
    default: return nil
    }
  }
}

/// One send from the phone: a turn on an existing thread, or `thread.start` (when `start` is set,
/// `threadId` is the thread the phone, or the Mac, minted). `id` is the operationId and the relay id,
/// the same on every retry, so the Mac makes at most one turn.
public struct PendingSend: Sendable, Equatable, Identifiable {
  public let id: String
  public let threadId: String
  public let text: String
  public let tappedAt: Date
  public internal(set) var state: SendState
  public let start: ThreadStart.Params?
  /// The owner agreed to restart Claude Code for this send; every retry of it carries that.
  public let allowRestart: Bool
  /// Commands sent for it so far; any after the first is a retry.
  public internal(set) var attempts = 0
  /// A send or retry is waiting for its reply.
  public internal(set) var inFlight = false
  /// The last attempt was lost with the phone's link: resend when it returns, within 30 s of the tap.
  public internal(set) var retryable = false
  /// A `turn.lookup` is waiting for its reply.
  public internal(set) var lookupInFlight = false
  /// The user item the Mac stored this send as, when it joined a running turn (it steered it) rather
  /// than making one; from the reply, or from the synced item carrying this send's id.
  public internal(set) var itemId: String?
  /// No `turn.lookup` before this: 30 s after the tap and past every attempt's deadline, then 5 s
  /// after an `in_flight`, and longer after lookups that got no answer.
  public internal(set) var nextLookupAt: Date
  /// When the latest attempt went out; its hub deadline is at most 10 s later.
  public internal(set) var lastSentAt: Date?
  /// Lookups in a row that got no usable answer, for the backoff.
  public internal(set) var unansweredLookups = 0
  /// The model's `linkGeneration` when the last attempt went out, so a link that dropped and came
  /// back before that attempt's reply still gets its retry.
  var linkGeneration = 0

  init(
    id: String, threadId: String, text: String, tappedAt: Date, start: ThreadStart.Params? = nil,
    allowRestart: Bool = false
  ) {
    self.id = id
    self.threadId = threadId
    self.text = text
    self.tappedAt = tappedAt
    self.state = .sending
    self.start = start
    self.allowRestart = allowRestart
    self.nextLookupAt = tappedAt.addingTimeInterval(SendRules.lookupAfter)
  }
}

/// Stop and an approval's answer from the phone (spec "Stop and approvals"). Never retried.
public enum ControlState: Sendable, Equatable {
  case waiting, notConfirmed
  case failed(String)

  public var label: String {
    switch self {
    case .waiting: return RelayCopy.waiting
    case .notConfirmed: return RelayCopy.notConfirmed
    case .failed(let reason): return reason
    }
  }
}

/// The relay's words, verbatim from the spec unless marked.
public enum RelayCopy {
  public static let sending = "Sending…"
  public static let starting = "Starting…"
  public static let startPending = "Waiting to hear whether your last new thread started."
  public static let startRefused = "Couldn't start this thread. Try again."
  /// Not in the spec (D-087): a start the Mac confirmed whose row has not synced yet.
  public static let startNotSynced = "Your Mac started this thread. It hasn't reached this phone yet."
  public static let notConfirmed = "Not confirmed: your Mac may not have received this."
  public static let didNotReach = "Didn't reach your Mac"
  public static let offlineTurn = "Not confirmed while your Mac is offline"
  public static let waiting = "Waiting for your Mac…"
  public static let connecting = "Connecting to the hub…"
  public static let reconnecting = "Reconnecting to your Mac…"
  public static let leftHub = "Your Mac has left the hub. Its threads come back when it joins again."
  /// An older thread's history, which the hub does not serve: on its way from the hub again, read from the
  /// Mac, or not to be had from it now.
  public static let loadingHistory = "Loading history…"
  public static func loadingHistory(from name: String) -> String { "Loading history from \(name)…" }
  public static func historyOnMac(_ name: String) -> String {
    "This thread's history is on \(name). It will load when that Mac is online."
  }
  public static let historyFailed = "Couldn't load this thread's history."
  public static func historyNeedsUpdate(_ name: String) -> String {
    "\(name) needs updating before it can show this thread's history."
  }
  /// An environment edit from the phone with no Mac to send it to.
  public static let noEnvironments = "No environments yet. Make one with New Environment in the filter menu."
  public static let noMacForEnvironment = "No Mac is linked to this account yet."
  /// An environment the phone made whose row has not synced back yet, so the hub cannot route to it.
  public static let environmentNotSynced = "Your Mac made this environment. It hasn't reached this phone yet."
}

/// The send table's rules, apart from the model so they read as the spec does.
enum SendRules {
  /// A send is retried with the same id only this long after the tap.
  static let resendWindow: TimeInterval = 30
  /// `turn.lookup` no sooner than this after the tap: the command's deadline has then passed.
  static let lookupAfter: TimeInterval = 30
  /// After `in_flight`, ask again this much later.
  static let lookupAgain: TimeInterval = 5
  /// A command's hub deadline (10 s) plus a margin: no lookup before this long after an attempt, so
  /// a late retry cannot still run after the Mac has answered `none`.
  static let attemptDeadline: TimeInterval = 12

  /// After `count` lookups in a row with no usable answer: 5, 10, 20, then 30 s.
  static func lookupBackoff(_ count: Int) -> TimeInterval {
    min(lookupAgain * pow(2, Double(max(count, 1) - 1)), 30)
  }

  /// The state a reply leaves a send in, and whether a lost link may be retried. A retry's refusal
  /// does not undo the first attempt, which may have reached the Mac: only success, a turn, or
  /// `turn.lookup` settle it.
  static func settle(_ result: Result<String, WorkspaceError>, retry: Bool) -> (SendState, retryable: Bool) {
    switch result {
    case .success(let turnId):
      return (.accepted(turnId: turnId), false)
    case .failure(let error):
      if let turnId = error.details?["turnId"]?.stringValue {
        return (.acceptedWithError(turnId: turnId, error), false)
      }
      if notSent(error) { return retry ? (.notConfirmed, true) : (.refused(error), false) }
      if mayHaveArrived(error) { return (.notConfirmed, linkLost(error)) }
      return retry ? (.notConfirmed, false) : (.refused(error), false)
    }
  }

  /// The state the Mac's own coordinator leaves a start in, answering over its socket: a failure with
  /// no turn is final, since no lookup could settle it later.
  static func settleLocal(_ result: Result<String, WorkspaceError>) -> (SendState, retryable: Bool) {
    switch result {
    case .success(let turnId):
      return (.accepted(turnId: turnId), false)
    case .failure(let error):
      if let turnId = error.details?["turnId"]?.stringValue {
        return (.acceptedWithError(turnId: turnId, error), false)
      }
      return (.refused(error), false)
    }
  }

  /// The turn a message made and that ended with this error. Not the turn in the message's way
  /// (`turn_active`), nor one the runtime may have taken: those have an end of their own to come.
  static func failedTurn(of error: WorkspaceError) -> String? {
    guard error.code != .submissionUnknown, error.details?["reason"]?.stringValue != "turn_active"
    else { return nil }
    return error.details?["turnId"]?.stringValue
  }

  /// The phone's link was down: nothing left the phone.
  static func notSent(_ error: WorkspaceError) -> Bool {
    error.code == .endpointUnavailable && error.details?["reason"]?.stringValue == "not_connected"
  }

  /// Sent, and no answer: the relay's or the hub's `relay_timeout`, or the client giving up.
  static func mayHaveArrived(_ error: WorkspaceError) -> Bool {
    error.code == .relayTimeout || (error.code == .endpointUnavailable && !notSent(error))
  }

  /// Lost with the phone's link (the app went to the background, the socket failed).
  static func linkLost(_ error: WorkspaceError) -> Bool {
    guard error.code == .relayTimeout, error.details?["local"]?.boolValue == true else { return false }
    let reason = error.details?["reason"]?.stringValue
    return reason == "link_dropped" || reason == "send_failed"
  }

  static func control(_ error: WorkspaceError, now: Date) -> ControlState {
    if mayHaveArrived(error) { return .notConfirmed }
    return .failed(reason(error, now: now))
  }

  /// A refusal in words: the Mac's name and last-seen time for `device_offline`, a thread whose folder is
  /// gone in its own words, else the message.
  static func reason(_ error: WorkspaceError, now: Date) -> String {
    if error.code == .protocolInvalid, error.details?["reason"]?.stringValue == "folder_gone" {
      return "This thread's folder is no longer on your Mac. Start a new thread to continue."
    }
    if error.code == .deviceOffline, let name = error.details?["deviceName"]?.stringValue {
      if let seen = error.details?["lastSeenAt"]?.stringValue.flatMap(Timestamp.date(from:)) {
        return HostNoticeMessage.offline(name: name, lastSeen: seen, now: now)
      }
      return "\(name) is offline"
    }
    return error.message
  }
}

// MARK: - The model's sends through the hub (the phone)

extension WorkspaceModel {
  /// How long the client waits for a relayed command: past the relay's own answer (90 s for Stop and
  /// answers, 30 s for the rest), so the phone's "not confirmed" is what shows, never a client timeout. A
  /// page of history is several commands, one after another.
  public static func relayTimeout(for method: WorkspaceProtocol.Method) -> Duration {
    switch method {
    case .turnInterrupt, .requestRespond, .backgroundTaskStop, .threadHistory: return .seconds(100)
    default: return .seconds(40)
    }
  }

  /// A sleep of `wait` on the model's clock from this moment. The deadline is fixed now, not when the
  /// task starts, so a clock that moves before the sleeper runs still wakes it on time.
  func sleeper(_ wait: Duration) -> @Sendable () async throws -> Void {
    let clock: any Clock<Duration> = self.clock
    return Self.sleeper(on: clock, wait)
  }

  private static func sleeper<C: Clock<Duration>>(
    on clock: C, _ wait: Duration
  )
    -> @Sendable () async throws -> Void
  {
    let deadline = clock.now.advanced(by: wait)
    return { try await clock.sleep(until: deadline, tolerance: nil) }
  }

  /// The phone sends through the hub; the Mac, whose coordinator owns its account, does not.
  var relaysThroughHub: Bool { accountSource == .host }

  /// The user's message as the transcript shows it until its turn's own message arrives: while
  /// sending, not confirmed, or not delivered. A refused one is removed (its reason shows instead).
  public func pendingMessage(for threadId: String) -> PendingSend? {
    guard let send = pendingSends[threadId] else { return nil }
    switch send.state {
    case .refused: return nil
    case .accepted(let turnId), .acceptedWithError(let turnId, _):
      return transcriptShows(send, turnId: turnId) ? nil : send
    default: return send
    }
  }

  /// What the send says under its message, or in place of it when refused; nil once accepted.
  public func sendStatus(for threadId: String) -> String? {
    switch pendingSends[threadId]?.state {
    case .sending?: return RelayCopy.sending
    case .notConfirmed?: return RelayCopy.notConfirmed
    case .didNotReach?: return RelayCopy.didNotReach
    case .refused(let error)?: return SendRules.reason(error, now: now())
    default: return nil
    }
  }

  /// The phone: the open thread's last send was refused because Claude Code must restart, so a second
  /// send, with consent, is offered.
  public func canRestartAndSend(threadId: String) -> Bool {
    guard case .refused(let error)? = pendingSends[threadId]?.state else { return false }
    return error.code == .protocolInvalid && error.details?["reason"]?.stringValue == "restart_required"
  }

  /// Runtime availability is separate from the phone's network presence. Disabled current
  /// connections can still stop or answer work that already exists.
  public func runtimeUnavailableReason(for thread: ConversationThread) -> String? {
    guard let connection = connection(id: thread.connectionId) else {
      return "This thread's runtime is unavailable."
    }
    switch connection.kind {
    case .b4: return "This historical conversation is read-only."
    case .agentProtocol:
      if relaysThroughHub && thread.ownerDeviceId != connection.ownerDeviceId {
        return "This conversation’s Mac could not be verified."
      }
      return canUseProtocol(connection) ? nil : "Connection inactive."
    case .codex, .claude: return nil
    }
  }

  func actionThread(id: String) -> ConversationThread? {
    threads.first { $0.id == id } ?? (detail?.thread.id == id ? detail?.thread : nil)
  }

  public func canAbandon(_ thread: ConversationThread) -> Bool {
    guard let connection = connection(id: thread.connectionId) else { return false }
    return connection.kind != .b4
  }

  /// Why Send is not offered for this thread right now, in words.
  public func sendBlockedReason(for thread: ConversationThread) -> String? {
    if let reason = runtimeUnavailableReason(for: thread) { return reason }
    if let reason = controlsDisabledReason(for: thread) { return reason }
    guard relaysThroughHub else { return nil }
    if let send = pendingSends[thread.id], send.state.isUnsettled { return sendStatus(for: thread.id) }
    return hubLinkNotice
  }

  /// Stop is offered: its runtime is available, the Mac is reachable and no stop is waiting.
  public func canStop(_ thread: ConversationThread) -> Bool {
    runtimeUnavailableReason(for: thread) == nil
      && controlsDisabledReason(for: thread) == nil && stopStates[thread.id] != .waiting
  }

  /// The answer state a request's card draws under it, if any. On the phone every state, its
  /// "Waiting for your Mac…" included; on the Mac only a refusal, since a waiting local answer only
  /// disables the buttons. An answer the phone's Mac took still waits, for the row to follow; one it only
  /// keeps until the thread's other prompts have theirs does not, since the owner is waited for.
  func shownAnswerState(requestId: String) -> ControlState? {
    if let state = answerStates[requestId] { return state == .waiting && !relaysThroughHub ? nil : state }
    guard isSettled(requestId), let settled = settledAnswers[requestId], !settled.quiet else { return nil }
    return settled.drafted && asksMore(settled.target.threadId) ? nil : .waiting
  }

  /// Whether a prompt's card in its thread says that the Mac must verify access first: it cannot be
  /// answered. Not for one whose answer is kept, and on the phone not for one whose answer was given here,
  /// or has words of its own.
  func saysAccessIsUnverified(_ request: RuntimeRequest) -> Bool {
    guard !canAnswer(request), !request.isAnswerKept else { return false }
    return !relaysThroughHub || (shownAnswerState(requestId: request.id) == nil && !isSettled(request.id))
  }

  /// Why a prompt whose answer is kept takes no other, for its card in its thread. Nil for any other
  /// request, and on the phone while the answer given there still waits for the Mac, which has words of
  /// its own.
  func keptAnswerNote(_ request: RuntimeRequest) -> String? {
    guard isAnswerKept(request), shownAnswerState(requestId: request.id) != .waiting else { return nil }
    return asksMore(request.threadId)
      ? "Your answer is saved. It is sent once every request here has one."
      : "Your answer is saved. Waiting for the agent to confirm it."
  }

  /// An approval's buttons use the request's own thread, even across selection changes.
  public func canAnswer(_ request: RuntimeRequest) -> Bool {
    canAnswer(request, whileSending: false)
  }

  /// As `canAnswer`, but true while the model is busy or this request's answer is on its way: what
  /// decides which buttons a card has, so they do not change while they are disabled. Also true for a
  /// request the model no longer has a routing identity for when its thread's brief is stale and its
  /// runtime is available: the request was answered, here or elsewhere, and the thread's row has not
  /// caught up, so the card keeps the buttons it had, which `canPressInList` disables, in place of Open.
  /// On the phone the same goes for a brief its row has moved past, until the next read lands. False,
  /// whatever the brief says, when no link will carry the answer, it was taken long ago (`settledWait`),
  /// or the coordinator keeps one that did not just come from here.
  func canAnswerFromList(_ request: RuntimeRequest) -> Bool {
    guard let thread = actionThread(id: request.threadId), answerLink(for: thread) != .none,
      !isSettledLate(request.id), !request.isAnswerKept || isAnswering(request.id)
    else { return false }
    if canAnswer(request, whileSending: true) { return true }
    guard request.state == .pending, keepsAnswers(request) else { return false }
    return runtimeUnavailableReason(for: thread) == nil && controlsDisabledReason(for: thread) == nil
  }

  /// Whether the card of a request that cannot be answered as it is shown keeps its buttons until the
  /// thread's brief is replaced.
  private func keepsAnswers(_ request: RuntimeRequest) -> Bool {
    guard let brief = brief(for: request.threadId) else { return false }
    if relaysThroughHub { return brief.stale || !isBriefCurrent(request.threadId) }
    return brief.stale && pendingRequestTargets[request.id] == nil
  }

  /// This request's answer is on its way from here, or was taken and its row has not caught up.
  private func isAnswering(_ requestId: String) -> Bool {
    answerStates[requestId] == .waiting || isSettled(requestId)
  }

  private func canAnswer(_ request: RuntimeRequest, whileSending: Bool) -> Bool {
    guard request.state == .pending, let target = pendingRequestTargets[request.id],
      target.isSameAsk(as: WorkspaceModel.PendingRequestTarget(request)),
      !request.isAnswerKept || (whileSending && isAnswering(request.id))
    else { return false }
    return canRespond(requestId: request.id, whileSending: whileSending)
  }

  /// Resolve only an identity learned from an authoritative read or request event. No selected
  /// thread fallback: a captured id may belong to a different, historical conversation.
  /// `whileSending` leaves out the model being busy and this request's own answer being on its way or
  /// taken. A request whose answer was refused as already given can be answered again once that is
  /// `settledWait` ago: the answer that came first may still have been on its way, and failed. One whose
  /// answer the coordinator keeps never can.
  func canRespond(requestId: String, whileSending: Bool = false) -> Bool {
    if !whileSending {
      guard !busy, answerStates[requestId] != .waiting, !isClosed(requestId) else { return false }
    }
    guard let target = pendingRequestTargets[requestId], let thread = actionThread(id: target.threadId),
      !target.isAnswerKept || (whileSending && isAnswering(requestId))
    else { return false }
    return runtimeUnavailableReason(for: thread) == nil && controlsDisabledReason(for: thread) == nil
  }

  /// The send's own message is in the open transcript: the item carrying its id, or for a send that
  /// made its turn, any user message of that turn. A send that joined a running turn (it steered it)
  /// shares its turn with the message that started it, so only its own item counts.
  private func transcriptShows(_ send: PendingSend, turnId: String) -> Bool {
    guard let detail, detail.thread.id == send.threadId else { return false }
    let turn = detail.turns.first { $0.id == turnId }
    let joined = send.itemId != nil || turn.map { $0.operationId != send.id } == true
    return detail.items.contains { item in
      guard item.role == .user else { return false }
      if item.id == send.itemId || Self.carries(item, send.id) { return true }
      return !joined && item.turnId == turnId
    }
  }

  /// A user item stored with `operationId` in its payload (a send that joined a running turn).
  private static func carries(_ item: DisplayItem, _ operationId: String) -> Bool {
    item.role == .user && item.payload["operationId"]?.stringValue == operationId
  }

  // MARK: Sending

  /// The phone's Send: the message shows as sending, the draft stays until the Mac accepts.
  func relaySend(threadId: String, allowRestart: Bool = false) async {
    guard let thread = detail?.thread, thread.id == threadId,
      sendBlockedReason(for: thread) == nil
    else { return }
    let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    let send = PendingSend(
      id: UUID().uuidString.lowercased(), threadId: threadId, text: text, tappedAt: now(),
      allowRestart: allowRestart)
    pendingSends[threadId] = send
    inUse.sendPressed(send.id, threadId: threadId, kind: connection(id: thread.connectionId)?.kind)
    countOwnSend(in: threadId)
    await attempt(threadId: threadId, id: send.id)
  }

  /// Start a thread and its first turn (`thread.start`), from the Mac over its socket or from the phone
  /// through the hub: the client mints the thread id and tracks the send on it (on the phone with
  /// `turn.lookup` on that id). Accepted at once, the thread is listed and opened. Returns the send as
  /// its reply left it (nil when nothing was sent).
  ///
  /// Only a connection the place offers is sent: in an environment, one that `startConnections(for:)`
  /// offers, and the environment's own Mac decides whether it can start, not the primary Mac; with no
  /// environment, one of `startConnectionsWithoutEnvironment`: a Codex or Claude connection with no folder
  /// (the Mac makes one; from the phone the start names the connection's Mac, `deviceId`, and that Mac
  /// decides whether it can start) or, on the Mac only, in a chosen folder, or a remote B4. While one start
  /// is out, another is refused, so a second tap never mints a second thread. A folder, model, and
  /// permission are sent only for Codex and Claude: the folder the caller chose, or the environment's only
  /// folder.
  @discardableResult
  public func startThread(
    environmentId: String?, connectionId: String, folder: String?, model: String? = nil,
    permission: String? = nil, text: String
  ) async
    -> PendingSend?
  {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, client != nil, !isStartingThread, unsettledStartReason == nil else { return nil }
    let environment = environmentId.flatMap { id in environments.first { $0.id == id } }
    if environmentId != nil, environment == nil { return nil }
    if let environment, startBlockedReason(for: environment) != nil { return nil }
    let offered = environment.map { startConnections(for: $0) } ?? startConnectionsWithoutEnvironment
    guard let connection = offered.first(where: { $0.id == connectionId }) else { return nil }
    // The phone's start with no environment goes to the connection's own Mac, with no folder.
    let device = relaysThroughHub && environment == nil ? connection.ownerDeviceId : nil
    if environment == nil, relaysThroughHub {
      guard folder == nil, startBlockedReason(forDevice: device) == nil else { return nil }
    }
    var chosen: String?
    if connection.kind.usesHarnessControls {
      chosen = folder ?? (environment?.folders.count == 1 ? environment?.folders.first?.path : nil)
      // With no environment and no folder, the Mac makes one.
      guard chosen != nil || environment == nil else { return nil }
    }
    isStartingThread = true
    defer { isStartingThread = false }
    // A start that was refused, or never reached the Mac, left nothing behind: forget it.
    pendingSends = pendingSends.filter { _, send in
      guard send.start != nil else { return true }
      switch send.state {
      case .refused, .didNotReach: return false
      default: return true
      }
    }
    let threadId = UUID().uuidString.lowercased()
    let b4 = !connection.kind.usesHarnessControls
    let params = ThreadStart.Params(
      threadId: threadId, environmentId: environment?.id, connectionId: connectionId, folder: chosen,
      text: text,
      model: b4 ? nil : model, permission: b4 ? nil : permission, deviceId: device)
    let send = PendingSend(
      id: UUID().uuidString.lowercased(), threadId: threadId, text: text, tappedAt: now(), start: params)
    pendingSends[threadId] = send
    inUse.sendPressed(send.id, threadId: threadId, kind: connection.kind)
    await attempt(threadId: threadId, id: send.id)
    let settled = pendingSends[threadId]
    if settled?.state.turnId != nil, threads.contains(where: { $0.id == threadId }) {
      await openThread(id: threadId)
    }
    return settled
  }

  /// One send of a pending message (the first, or a retry with the same id).
  private func attempt(threadId: String, id: String) async {
    guard var send = pendingSends[threadId], send.id == id, !send.inFlight, let client else { return }
    let retry = send.attempts > 0
    send.attempts += 1
    send.inFlight = true
    send.state = .sending
    send.linkGeneration = linkGeneration
    let sentAt = now()
    send.lastSentAt = sentAt
    send.nextLookupAt = max(send.nextLookupAt, sentAt.addingTimeInterval(SendRules.attemptDeadline))
    pendingSends[threadId] = send
    let result: Result<String, WorkspaceError>
    do {
      if let start = send.start {
        // The Mac's own start makes a runtime session before its turn, as `turn.send` does.
        let timeout = relaysThroughHub ? Self.relayTimeout(for: .threadStart) : .seconds(90)
        let started = try await client.request(
          ThreadStart.self, start, options: RequestOptions(operationId: id, timeout: timeout))
        var thread = started.thread
        // The Mac's reply knows no owner; the thread belongs to the Mac that owns its environment, or with
        // none to the Mac the start named.
        if thread.ownerDeviceId == nil {
          thread.ownerDeviceId =
            environments.first { $0.id == start.environmentId }?.ownerDeviceId ?? start.deviceId
        }
        store(thread)
        result = .success(started.turn.id)
      } else {
        let sent = try await client.request(
          TurnSend.self,
          TurnSend.Params(
            threadId: threadId, text: send.text, allowRestart: send.allowRestart ? true : nil),
          options: RequestOptions(operationId: id, timeout: Self.relayTimeout(for: .turnSend)))
        if let itemId = sent.itemId, pendingSends[threadId]?.id == id {
          pendingSends[threadId]?.itemId = itemId
        }
        result = .success(sent.turn.id)
      }
    } catch {
      result = .failure(WorkspaceError.from(error))
    }
    guard var current = pendingSends[threadId], current.id == id else { return }
    current.inFlight = false
    pendingSends[threadId] = current
    // A synced turn may have settled it while the reply was on its way.
    if current.state.turnId != nil { return }
    let (state, retryable) =
      relaysThroughHub ? SendRules.settle(result, retry: retry) : SendRules.settleLocal(result)
    if let turnId = state.turnId {
      accept(threadId: threadId, id: id, as: state, turnId: turnId)
      return
    }
    current.state = state
    current.retryable = retryable
    pendingSends[threadId] = current
    // One not confirmed stays timed: a lookup can still find its turn.
    if case .refused = state { inUse.sendRefused(id) }
    if state == .notConfirmed {
      // Its item may already be in the transcript, having arrived while the reply was awaited (when
      // items settle nothing): it settles the send now, since no event will bring it again.
      prunePendingSends()
      guard pendingSends[threadId]?.state == .notConfirmed else { return }
      // The link came back while this attempt was out: the return already passed it by.
      if retryable, hubLinkPhase == .connected, linkGeneration > current.linkGeneration { retryLostSends() }
      advancePendingSends()
    }
  }

  /// The Mac has the turn: clear the composer when it still holds what was sent. `joined`: another send, or
  /// the runtime, made the turn. One that an item settled, or whose reply named an item, says so by that.
  private func accept(
    threadId: String, id: String, as state: SendState, turnId: String, joined: Bool = false
  ) {
    guard var send = pendingSends[threadId], send.id == id else { return }
    inUse.sendAccepted(id, turnId: turnId, joined: joined || send.itemId != nil)
    send.state = state
    send.retryable = false
    pendingSends[threadId] = send
    if let start = send.start { newThreadStarted(start, text: send.text) }
    if detail?.thread.id == threadId,
      composerText.trimmingCharacters(in: .whitespacesAndNewlines) == send.text
    {
      composerText = ""
    }
  }

  /// A thread this phone started whose row has not reached the mirror and whose placeholder has expired
  /// (2 minutes), or never had the thread (a lost reply a lookup settled): its read answers `not_found`.
  /// A start the Mac confirmed (its reply, or a lookup that found the turn) stays accepted and says the
  /// thread has not reached the phone yet, since only the row is late (D-087). An unconfirmed one shows
  /// "Not confirmed", per the spec, settled by `turn.lookup` or the synced turn; one settled as not made
  /// shows why. Never the raw not-found text. True when `error` was this; false (nothing changed)
  /// otherwise, and always on the Mac.
  func startedThreadMissing(threadId: String, error: any Error) -> Bool {
    guard relaysThroughHub, WorkspaceError.from(error).code == .notFound,
      var send = pendingSends[threadId], send.start != nil
    else { return false }
    switch send.state {
    case .refused, .didNotReach:
      lastError = sendStatus(for: threadId)
      return true
    case .accepted, .acceptedWithError:
      lastError = RelayCopy.startNotSynced
      return true
    case .sending, .notConfirmed:
      break
    }
    if !send.inFlight, send.state != .notConfirmed {
      send.state = .notConfirmed
      send.retryable = false
      pendingSends[threadId] = send
      advancePendingSends()
    }
    lastError = RelayCopy.notConfirmed
    return true
  }

  /// Set while any thread start is open (sending, or not confirmed: the Mac may still run it). A new
  /// start would mint a second thread from the same intent, whichever sheet it comes from. Only the
  /// Mac's answer settles it: `turn.lookup` finds the turn (`found`) or says it never ran (`none`), or
  /// the thread's turn syncs. While the environment's Mac stays offline it stays open, which is the truth.
  var unsettledStartReason: String? {
    pendingSends.values.contains { $0.start != nil && $0.state.isUnsettled } ? RelayCopy.startPending : nil
  }

  /// A synced or relayed turn carrying a pending send's id settles it as accepted, and so does a user
  /// item carrying it (a send that joined a running turn made no turn of its own), whatever its turn.
  func resolvePendingSends(with turns: [Turn], items: [DisplayItem] = []) {
    guard !pendingSends.isEmpty else { return }
    for turn in turns {
      guard let send = pendingSends[turn.threadId], send.id == turn.operationId, send.state.turnId == nil
      else { continue }
      accept(threadId: turn.threadId, id: send.id, as: .accepted(turnId: turn.id), turnId: turn.id)
    }
    // One the runtime refused (`notSent`) was not taken: it settles nothing; the reply or a lookup does.
    // Nor does any item while the send's reply is awaited, or after a refusal: the Mac stores the item
    // before the runtime takes it, and its event can arrive on either side of the refusal's reply. Only a
    // send whose reply was lost (not confirmed) settles here.
    for item in items where item.payload["notSent"]?.boolValue != true {
      guard let send = pendingSends[item.threadId], !send.inFlight, Self.carries(item, send.id) else {
        continue
      }
      if send.itemId == nil { pendingSends[item.threadId]?.itemId = item.id }
      guard send.state == .notConfirmed, let turnId = item.turnId else { continue }
      accept(threadId: item.threadId, id: send.id, as: .accepted(turnId: turnId), turnId: turnId)
    }
  }

  /// The phone's link is back: resend what the link lost, only within 30 s of the tap.
  func retryLostSends() {
    for send in pendingSends.values
    where send.retryable && !send.inFlight && send.state == .notConfirmed
      && now().timeIntervalSince(send.tappedAt) < SendRules.resendWindow
    {
      Task { await attempt(threadId: send.threadId, id: send.id) }
    }
  }

  // MARK: Settling "not confirmed"

  /// Ask the Mac about every not-confirmed send that is due, once its Mac is online and the phone's
  /// link is up; then sleep until the next one is due. Only the Mac's answer declares a send lost.
  func advancePendingSends() {
    let current = now()
    for send in pendingSends.values
    where send.state == .notConfirmed && !send.inFlight && !send.lookupInFlight
      && send.nextLookupAt <= current && canLookUp(send)
    {
      pendingSends[send.threadId]?.lookupInFlight = true
      Task { await lookUp(threadId: send.threadId, id: send.id) }
    }
    scheduleSendTimer()
  }

  private func canLookUp(_ send: PendingSend) -> Bool {
    guard hubLinkPhase == .connected else { return false }
    // A thread's own Mac; a start not yet listed asks the Mac that owns its environment, or the Mac it named.
    let owner =
      threads.first { $0.id == send.threadId }?.ownerDeviceId
      ?? send.start.flatMap { start in
        environments.first { $0.id == start.environmentId }?.ownerDeviceId ?? start.deviceId
      }
    return hostPhase(deviceId: owner ?? primaryHostId) == .connected
  }

  /// Wakes `advancePendingSends` when the next lookup falls due. Ones already due wait for presence.
  private func scheduleSendTimer() {
    sendTimer?.cancel()
    sendTimer = nil
    let current = now()
    guard
      let due = pendingSends.values.filter({
        $0.state == .notConfirmed && !$0.lookupInFlight && $0.nextLookupAt > current
      }).map(\.nextLookupAt).min()
    else { return }
    let sleep = sleeper(Duration.seconds(due.timeIntervalSince(current)))
    sendTimer = Task { [weak self] in
      guard (try? await sleep()) != nil, !Task.isCancelled else { return }
      self?.advancePendingSends()
    }
  }

  private func lookUp(threadId: String, id: String) async {
    let found: TurnLookup.Result?
    if let client {
      found = try? await client.request(
        TurnLookup.self, TurnLookup.Params(operationId: id, threadId: threadId),
        options: RequestOptions(timeout: Self.relayTimeout(for: .turnLookup)))
    } else {
      found = nil
    }
    guard var send = pendingSends[threadId], send.id == id else { return }
    send.lookupInFlight = false
    pendingSends[threadId] = send
    guard send.state == .notConfirmed else { return }
    switch found?.state {
    case .found? where found?.turn != nil:
      let turnId = found?.turn?.id ?? ""
      accept(
        threadId: threadId, id: id, as: .accepted(turnId: turnId), turnId: turnId,
        joined: found?.turn?.operationId != id)
      return
    case .none?:
      send.state = .didNotReach
      send.retryable = false
      inUse.sendRefused(id)
    case .inFlight?:
      // Still running on the Mac: ask again in 5 s.
      send.unansweredLookups = 0
      send.nextLookupAt = max(send.nextLookupAt, now().addingTimeInterval(SendRules.lookupAgain))
    case .found?, nil:
      // No usable answer (no reply, an error, or `found` without its turn): still unsettled; ask
      // again, backing off.
      send.unansweredLookups += 1
      send.nextLookupAt = max(
        send.nextLookupAt, now().addingTimeInterval(SendRules.lookupBackoff(send.unansweredLookups)))
    }
    pendingSends[threadId] = send
    scheduleSendTimer()
  }

  /// Ends the phone's relay state with the client: no timer survives, and no send or presence carries
  /// over to the next connection, which may be another hub after a log-out and a new pairing.
  func endRelayState() {
    sendTimer?.cancel()
    sendTimer = nil
    phaseTimer?.cancel()
    phaseTimer = nil
    // No answer can come to one that is not accepted.
    for send in pendingSends.values where send.state.turnId == nil { inUse.sendRefused(send.id) }
    pendingSends = [:]
    stopStates = [:]
    answerStates = [:]
    forgetSettledAnswers()
    relayGeneration += 1
    hostPresence = [:]
    hostPresenceIsIn = false
    hubLinkPhase = nil
    presenceRevision += 1
  }

  /// Settle sends whose item is in the open transcript, then drop accepted sends whose own message is
  /// now there.
  func prunePendingSends() {
    guard let detail else { return }
    resolvePendingSends(with: [], items: detail.items)
    guard let send = pendingSends[detail.thread.id], let turnId = send.state.turnId else { return }
    if transcriptShows(send, turnId: turnId) { pendingSends[detail.thread.id] = nil }
  }

  // MARK: Stop and answers

  /// The phone's Stop: "Waiting for your Mac…" up to 90 s, then the reply or "Not confirmed".
  func relayStop(threadId: String) async {
    guard let thread = actionThread(id: threadId), canStop(thread),
      let client
    else { return }
    let target: String?
    if connection(id: thread.connectionId)?.kind == .agentProtocol {
      guard let detail, detail.thread.id == threadId, let active = detail.activeTurn else { return }
      target = active.id
    } else {
      target = nil
    }
    stopStates[threadId] = .waiting
    do {
      let result = try await client.request(
        TurnInterrupt.self, TurnInterrupt.Params(threadId: threadId, expectedTurnId: target),
        options: RequestOptions(
          operationId: UUID().uuidString.lowercased(), timeout: Self.relayTimeout(for: .turnInterrupt)))
      stopStates[threadId] = nil
      resolvePendingSends(with: [result.turn])
    } catch {
      stopStates[threadId] = SendRules.control(WorkspaceError.from(error), now: now())
    }
  }

  /// The phone's answer to a runtime request. Another surface answering first says nothing (D-154):
  /// its "resolved" event reaches the phone before the refusal, on the same ordered link, and has
  /// already taken the card away. An answer that was taken, here or first elsewhere, is settled, which
  /// keeps its request closed until the synced row moves on: the reply can come before the row does.
  func relayRespond(_ params: RequestRespond.Params) async {
    let id = params.requestId
    guard canRespond(requestId: id), let target = pendingRequestTargets[id], let client else { return }
    let generation = relayGeneration
    answerStates[id] = .waiting
    do {
      let answered = try await client.request(
        RequestRespond.self, params,
        options: RequestOptions(
          operationId: UUID().uuidString.lowercased(), timeout: Self.relayTimeout(for: .requestRespond))
      ).request
      // A reply for a connection or an account that has ended says nothing about the one there is now.
      guard generation == relayGeneration else { return }
      let connection = actionThread(id: target.threadId).flatMap { self.connection(id: $0.connectionId) }
      settleAnswer(
        requestId: id, target: target, quiet: false,
        drafted: answered.state == .pending
          && RequestChoices.isProtocolPrompt(answered, connection: connection))
    } catch {
      guard generation == relayGeneration else { return }
      let error = WorkspaceError.from(error)
      if error.code == .staleRuntimeRequest {
        settleAnswer(requestId: id, target: target, quiet: true)
      } else {
        let state = SendRules.control(error, now: now())
        // The request may have ended meanwhile, by this very answer if its reply was lost with the link:
        // its card is gone, and nothing is said.
        if pendingRequestTargets[id]?.isSameAsk(as: target) == true {
          refuseAnswer(requestId: id, state, for: error)
        } else {
          answerStates[id] = state
        }
      }
    }
  }

  /// Keeps on the request why the owner's answer was not taken, and speaks the words its cards draw. No
  /// view posts them, so however many cards show them they are heard once. An async question's answer is
  /// sent as a message, which can leave a failed turn whose end is spoken too (`applyToDetail`): of that
  /// end and the refusal only the first to arrive is.
  func refuseAnswer(requestId id: String, _ state: ControlState, for error: WorkspaceError) {
    answerStates[id] = state
    if let turnId = SendRules.failedTurn(of: error),
      !announced.insert(Announcement.key(ofTurn: turnId)).inserted
    {
      return
    }
    announce(state.label)
  }
}
