import Foundation
import WorkspaceProtocol

/// TEMPORARY (the stall meter's control): the rows and cards tapped, and how many of the taps were held.
@MainActor enum StallControlCount {
  static var taps = 0
  static var held = 0
}

extension WorkspaceModel {
  /// What the sidebar draws: the threads under the connection filter, arranged by the view
  /// settings, with the cards the owner hid left as rows and the held failed card kept (none is held at
  /// a compact width), and this platform's gaps. The tiles' `filter` narrows the list and never the
  /// selection.
  func sidebarLayout(filter: SidebarFilter?, collapsed: Set<String>) -> SidebarLayout {
    SidebarLayout.build(
      SidebarLayout.Input(
        threads: threads.filter { connectionFilter == nil || $0.connectionId == connectionFilter },
        environments: environments, arrangement: viewSettings.arrangement,
        showArchived: viewSettings.showArchived, filter: filter,
        dismissed: dismissedCardIds, heldCard: heldCardThreadId,
        selection: listSelection, collapsed: collapsed))
  }

  /// Hides the thread's card until the thread has newer activity, releases the card hold if it is the
  /// held one, and ends its arrival, so the row it becomes neither counts as needing the owner nor laps.
  /// A thread with no activity never needs the owner, so it has no card to hide and this does nothing.
  func dismissCard(_ thread: ConversationThread) {
    guard let at = thread.activity?.lastActivityAt else { return }
    dismissedCards[thread.id] = at
    releaseHeldCard(thread.id)
    endArrival(thread.id)
  }

  /// Undoes `dismissCard`. Starts no arrival: the owner did it.
  func showCard(_ threadId: String) { dismissedCards[threadId] = nil }

  /// The threads whose card the owner hid at their current activity.
  var dismissedCardIds: Set<String> { Set(threads.filter(isCardDismissed).map(\.id)) }

  /// Whether the card was hidden at the thread's current last activity.
  func isCardDismissed(_ thread: ConversationThread) -> Bool {
    guard let at = thread.activity?.lastActivityAt else { return false }
    return dismissedCards[thread.id] == at
  }

  /// Whether the card's hairline still asks: until the thread has been opened since its latest
  /// activity (`isAcknowledged`).
  func cardAsksForAttention(_ thread: ConversationThread) -> Bool { !isAcknowledged(thread) }

  /// What the thread's card says and offers now, with a chip of `columns`.
  func cardContent(
    for thread: ConversationThread, columns: Int = CardContent.chipColumns
  ) -> CardContent {
    let requests = brief(for: thread.id).map { requestsToShow($0.requests) }
    let shown = requests.flatMap(CardContent.shown(in:))
    return CardContent.of(
      state: state(of: thread), reason: reasonLine(for: thread), requests: requests,
      runtime: cardRuntime(thread, shown: shown), canAnswer: shown.map(canAnswerFromList) ?? false,
      now: now(), columns: columns)
  }

  /// What the thread's popover, or its preview on the phone, says and offers now, with a chip of
  /// `columns`. Whether the thread needs the owner is the list's own rule, so a row and its popover agree.
  func popoverContent(
    for thread: ConversationThread, columns: Int = CardContent.chipColumns
  ) -> PopoverContent {
    let needsOwner = SidebarLayout.needsOwner(thread, heldCard: heldCardThreadId)
    return PopoverContent.of(
      PopoverContent.Input(
        thread: thread, state: state(of: thread), needsOwner: needsOwner,
        card: needsOwner ? cardContent(for: thread, columns: columns) : nil,
        details: brief(for: thread.id)?.details,
        project: environments.first { $0.id == thread.environmentId }?.displayName,
        agent: connection(id: thread.connectionId)?.label, now: now()))
  }

  /// The popover's Archive and Unarchive.
  func archiveFromList(_ thread: ConversationThread, archived: Bool) async {
    await updateThread(id: thread.id, archived: archived)
  }

  /// How the shown request's connection takes an answer, decided as the thread's own request card
  /// decides it.
  func cardRuntime(_ thread: ConversationThread, shown: RuntimeRequest?) -> CardRuntime {
    let connection = connection(id: thread.connectionId)
    if connection?.kind == .b4 { return .historical }
    // The connection's kind is asked by itself: with no request to show, the prompt rule has nothing to read.
    guard
      connection?.kind == .agentProtocol
        || shown.map({ RequestChoices.isProtocolPrompt($0, connection: connection) }) == true
    else { return .harness }
    return .prompt(
      supported: shown.map { RequestChoices.protocolPromptSupported($0, connection: connection) } ?? false)
  }

  /// Sends a card's answer. `.open`, `.review` and `.answer` do nothing here. An answer is the owner's
  /// own action and starts no arrival; a choice on an async question is sent as a message by the
  /// coordinator, as from the thread's card. Nothing is sent for a request that cannot be answered from
  /// the list any more (`canPressInList`), since the link or the row may have moved after the press.
  func answerFromList(_ button: CardButton) async {
    guard let requestId = button.requestId else { return }
    let sends = canPressInList(requestId: requestId)
    switch button {
    case .open, .review, .answer: return
    case .allowOnce: if sends { await respond(requestId: requestId, decision: .allowOnce) }
    case .deny: if sends { await respond(requestId: requestId, decision: .deny) }
    case .choice(_, let questionId, let label):
      if sends { await answer(requestId: requestId, answers: [questionId: [label]]) }
      // The answer ended the question, so what the owner had chosen and typed for it in the thread goes,
      // as after the thread's own card. A refused answer, or one that was not sent, keeps it. On the Mac
      // the question's routing identity is retired; on the phone the answer was accepted, while the open
      // thread's detail may still hold the question. One refused as already given keeps it while the
      // question is still asked: the thread's card may have to answer again (`isClosed`).
      if isSettled(requestId), settledAnswers[requestId]?.quiet == false {
        questionDrafts[requestId] = nil
      } else if pendingRequestTargets[requestId] == nil {
        dropDraftIfEnded(requestId)
      }
    }
  }

  /// Selects and opens the thread, as clicking its row or card (or a card's Open) does: after the
  /// click's own update, never in it. SwiftUI applies a button's press ending with no animation inside
  /// that button, so a list change made in the same pass (the held card turning back into a row as the
  /// selection moves) moved the clicked row without the list's easing, ahead of its neighbours. Selects
  /// before showing the detail, so the detail coming on screen cannot mark the thread that was open
  /// before (still loaded until `openThread` replaces it) read.
  func openFromSidebar(_ thread: ConversationThread, showDetail: @escaping @MainActor () -> Void) {
    // TEMPORARY (the stall meter's control): before the `Task`, so that it holds the tap itself, from the
    // sixth tap on. The first five are what opening a thread costs by itself.
    if ProcessInfo.processInfo.environment["LAYOUT_STALL_CONTROL"] == "1" {
      StallControlCount.taps += 1
      if StallControlCount.taps > 5 {
        usleep(100_000)
        StallControlCount.held += 1
      }
    }
    Task {
      selectedThreadId = thread.id
      showDetail()
      await openThread(id: thread.id)
    }
  }

  /// The display name of the environment a thread belongs to; nil for "No folder".
  func environmentName(for thread: ConversationThread) -> String? {
    guard let id = thread.environmentId else { return nil }
    return environments.first { $0.id == id }?.displayName
  }

  /// A read reply exists to un-read only when the thread has a latest turn, it ended, and it was read:
  /// quiet, or failed and read (a failure stays failed once read, but un-reading it puts it back in
  /// the badge).
  func canMarkUnread(_ thread: ConversationThread) -> Bool {
    guard let latest = thread.activity?.latestTurnId else { return false }
    let state = state(of: thread)
    return state == .quiet || (state == .failed && thread.readTurnId == latest)
  }

  /// Environments for menus (the phone's "Edit Environment", the composer's places): the one with the
  /// newest thread activity first, environments without threads last by name.
  var filterEnvironments: [WorkEnvironment] {
    var newest: [String: String] = [:]
    for thread in threads {
      guard let id = thread.environmentId else { continue }
      let at = thread.activity?.lastActivityAt ?? thread.createdAt
      if at > (newest[id] ?? "") { newest[id] = at }
    }
    return environments.sorted { lhs, rhs in
      switch (newest[lhs.id], newest[rhs.id]) {
      case (let l?, let r?) where l != r: return l > r
      case (_?, nil): return true
      case (nil, _?): return false
      default: return (lhs.displayName, lhs.id) < (rhs.displayName, rhs.id)
      }
    }
  }
}
