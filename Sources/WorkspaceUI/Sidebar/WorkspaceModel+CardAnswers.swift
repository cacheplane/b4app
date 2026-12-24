import Foundation
import WorkspaceProtocol

/// Whether an answer from the list can reach the thread's Mac now.
enum AnswerLink {
  case up
  /// The phone's own link is on its way, or is up and the hub has not said yet which Macs are online: a
  /// card keeps its buttons, disabled, until both are in.
  case comingUp
  /// Nothing the owner can wait for in the list: a card offers Open.
  case none
}

/// An answer the Mac took, or was told was already given: its request is not answered again.
struct SettledAnswer {
  /// The ask it answered. The same request id asked again has another target, and is open.
  let target: WorkspaceModel.PendingRequestTarget
  /// The request was answered elsewhere first, so nothing is said about this answer.
  let quiet: Bool
  /// The Mac took it and the request, an Agent Protocol prompt, is still pending: the Mac sends a turn's
  /// answers together, once every prompt has one, and this one waits for the others'; or they were sent
  /// and the Mac does not know whether they arrived.
  var drafted = false
  /// Its place among the settled answers, the first given first.
  var order = 0
  /// `WorkspaceModel.settledWait` has passed since.
  var late = false
}

extension WorkspaceModel {
  /// How long the thread's row may take to follow a settled answer before its card offers Open.
  static let settledWait: Duration = .seconds(10)

  /// Always `.up` on the Mac. A Mac that is reconnecting may still take the answer. One that the hub's
  /// presence leaves out has left the hub, since presence names every Mac still on it.
  func answerLink(for thread: ConversationThread) -> AnswerLink {
    guard relaysThroughHub else { return .up }
    guard !hostDisconnected, !hubLinkRefused, let link = hubLinkPhase else { return .none }
    guard link == .connected, hostPresenceIsIn else { return .comingUp }
    switch hostPhase(for: thread) {
    case .connected, .reconnecting: return .up
    case .disconnected, .unknown: return .none
    }
  }

  /// Whether the request, as it is asked now, was answered and its row has not caught up. Only the
  /// phone settles answers this way; the Mac retires the request's target with the reply.
  func isSettled(_ requestId: String) -> Bool {
    guard let settled = settledAnswers[requestId] else { return false }
    return pendingRequestTargets[requestId]?.isSameAsk(as: settled.target) ?? true
  }

  /// Whether the request was answered so long ago that its card offers Open in place of its answers.
  func isSettledLate(_ requestId: String) -> Bool {
    isSettled(requestId) && settledAnswers[requestId]?.late == true
  }

  /// Whether a settled request takes no answer at all. An accepted answer closes it for good. One refused
  /// as already given closes it only for `settledWait`: whoever answered first may have failed since, and
  /// the owner must have a way to answer, which is then the thread's own card.
  func isClosed(_ requestId: String) -> Bool {
    guard isSettled(requestId), let settled = settledAnswers[requestId] else { return false }
    return !(settled.quiet && settled.late)
  }

  /// Whether the thread has a request pending that has no answer yet, from here or elsewhere.
  func asksMore(_ threadId: String) -> Bool {
    pendingRequestTargets.contains {
      $0.value.threadId == threadId && !$0.value.isAnswerKept && !isSettled($0.key)
    }
  }

  /// Whether the Mac holds an answer to this prompt until the turn's others have theirs, or the agent
  /// confirms them. Its row says so; on the phone the reply to an answer given there can come first.
  func isAnswerKept(_ request: RuntimeRequest) -> Bool {
    request.isAnswerKept || (isSettled(request.id) && settledAnswers[request.id]?.drafted == true)
  }

  /// The requests of `requests`, a thread's pending ones, that its card is about. A kept answer leaves its
  /// prompt out, so the next one comes up as a new ask. Once every prompt has an answer the last one
  /// answered stays, closed, until the thread's row moves.
  func requestsToShow(_ requests: [RuntimeRequest]) -> [RuntimeRequest] {
    let open = requests.filter { !isAnswerKept($0) }
    guard open.isEmpty else { return open }
    func place(_ request: RuntimeRequest) -> (Int, String) {
      (settledAnswers[request.id]?.order ?? 0, request.updatedAt)
    }
    return requests.max { place($0) < place($1) }.map { [$0] } ?? []
  }

  /// Ends the wait for an answer to `target`: its request stays closed, and after `settledWait` its
  /// card offers Open. The mark and the end of the wait are one update, so no card is drawn between.
  func settleAnswer(requestId id: String, target: PendingRequestTarget, quiet: Bool, drafted: Bool = false) {
    settledAnswers[id] = SettledAnswer(
      target: target, quiet: quiet, drafted: drafted,
      order: (settledAnswers.values.map(\.order).max() ?? 0) + 1)
    answerStates[id] = nil
    settledTimers[id]?.cancel()
    let sleep = sleeper(Self.settledWait)
    settledTimers[id] = Task { [weak self] in
      guard (try? await sleep()) != nil, !Task.isCancelled, let self else { return }
      self.settledAnswers[id]?.late = true
      self.settledTimers[id] = nil
    }
  }

  func forgetSettledAnswers() {
    for timer in settledTimers.values { timer.cancel() }
    settledTimers = [:]
    settledAnswers = [:]
  }

  /// Whether an answer to the request can be pressed in the list. On the phone the link must be up and
  /// the thread's brief must be what its row says now, holding the very ask the answer would go to: an
  /// ask the row has moved past is never answered while the next one is being read. A settled request is
  /// never answered here again: once `isClosed` lets go of it, only from the thread's own card.
  func canPressInList(requestId: String) -> Bool {
    guard canRespond(requestId: requestId) else { return false }
    guard relaysThroughHub else { return true }
    guard let target = pendingRequestTargets[requestId], let thread = actionThread(id: target.threadId),
      answerLink(for: thread) == .up, isBriefCurrent(thread.id), !isSettled(requestId),
      let shown = brief(for: thread.id)?.requests.first(where: { $0.id == requestId })
    else { return false }
    return canAnswer(shown)
  }
}

/// How long the phone's link has been down while the owner could see it.
struct LinkWait: Equatable {
  /// A link that comes up within this says nothing.
  static let wait: TimeInterval = 5

  private var since: Date?

  /// `active` is false in the background, where the link is closed on purpose: that time never counts.
  mutating func update(down: Bool, active: Bool, now: Date) {
    guard down, active else {
      since = nil
      return
    }
    if since == nil { since = now }
  }

  /// When the wait has been long enough to say so; nil while nothing is waited for.
  var until: Date? { since?.addingTimeInterval(Self.wait) }

  func shows(now: Date) -> Bool { until.map { now >= $0 } ?? false }
}
