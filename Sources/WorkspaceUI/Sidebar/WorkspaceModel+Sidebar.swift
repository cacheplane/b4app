import Foundation
import WorkspaceProtocol

extension WorkspaceModel {
  /// What the Mac sidebar draws: the threads under the connection filter, arranged by the view
  /// settings, with the cards the owner hid left as rows and the held failed card kept. The quiet
  /// threads setting plays no part; the tiles' `filter` narrows the list and never the selection.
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
}
