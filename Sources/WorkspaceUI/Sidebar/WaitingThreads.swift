import WorkspaceProtocol

/// The threads besides the open one that have a card in the sidebar, as the Mac's sidebar toggle says them
/// while the sidebar is hidden: how many, the most pressing one's state, and in words what it wants.
struct WaitingThreads: Equatable {
  var count: Int
  /// Approval, then question, then failure (`ThreadState`'s order).
  var state: ThreadState
  /// "Release checklist wants to run a command, and 2 more".
  var words: String

  /// Nil when no other thread has a card. `threads` are the ones the list draws from, `open` is the thread
  /// on screen, and `kind` gives the request a thread's card shows, once it has been read.
  static func of(
    _ threads: [ConversationThread], open: String?, dismissed: Set<String>, heldCard: String?,
    kind: (ConversationThread) -> RuntimeRequestKind?
  ) -> WaitingThreads? {
    let waiting = Attention.ordered(
      threads.filter {
        $0.id != open && SidebarLayout.isCard($0, dismissed: dismissed, heldCard: heldCard)
      })
    guard let first = waiting.first else { return nil }
    let state = Attention.state(of: first)
    let more = waiting.count - 1
    return WaitingThreads(
      count: waiting.count, state: state,
      words: "\(first.title) \(wants(state, kind: kind(first)))" + (more > 0 ? ", and \(more) more" : ""))
  }

  /// What the thread wants, to follow its title. Never a command or a path.
  static func wants(_ state: ThreadState, kind: RuntimeRequestKind?) -> String {
    if state == .failed { return "failed" }
    switch kind {
    case .commandApproval: return "wants to run a command"
    case .fileChangeApproval: return "wants to change files"
    case .toolPermission: return "wants to use a tool"
    case .userQuestion: return "has a question for you"
    case .elicitation, .unknown, nil:
      return state == .approve ? "needs your approval" : "needs your reply"
    }
  }
}

extension WorkspaceModel {
  /// The threads besides the open one that have a card in the sidebar, under its connection filter.
  var waitingThreads: WaitingThreads? {
    WaitingThreads.of(
      threads.filter { connectionFilter == nil || $0.connectionId == connectionFilter },
      open: selectedThreadId, dismissed: dismissedCardIds, heldCard: heldCardThreadId
    ) { thread in
      askedKind(thread.id)
    }
  }

  /// The kind of the request a thread's card shows, once that has been read.
  func askedKind(_ threadId: String) -> RuntimeRequestKind? {
    brief(for: threadId).flatMap { CardContent.shown(in: requestsToShow($0.requests)) }?.kind
  }
}
