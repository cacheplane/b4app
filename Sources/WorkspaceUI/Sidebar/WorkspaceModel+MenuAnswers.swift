import Foundation
import WorkspaceProtocol

/// The answers a hidden card's row offers in its menu, and the request they were drawn for. An open menu
/// keeps the one it opened with, whatever happens under it.
struct MenuAnswers: Equatable {
  let threadId: String
  /// The card's content, without its "and N more": another ask behind this one changes no answer to it.
  let content: CardContent
  let ask: WorkspaceModel.PendingRequestTarget

  var buttons: [CardButton] { content.buttons.filter(\.answers) }

  /// Whether this, worked out now, is the ask `drawn` was drawn for, in the same words. While no answer
  /// can reach the Mac the card offers Open in place of the same answers: the request has not changed.
  func asksTheSame(as drawn: MenuAnswers) -> Bool {
    var content = content
    if content.buttons == [.open] { content.buttons = drawn.content.buttons }
    return threadId == drawn.threadId && ask.isSameAsk(as: drawn.ask) && content == drawn.content
  }
}

extension WorkspaceModel {
  /// What the menu of a hidden card's row offers; nil when it offers no answer. An archived thread has no
  /// card to come back to, and a failed one asks nothing.
  func menuAnswers(for thread: ConversationThread, columns: Int) -> MenuAnswers? {
    guard isCardDismissed(thread), let answers = cardAsk(of: thread, columns: columns),
      !answers.buttons.isEmpty
    else { return nil }
    return answers
  }

  /// Answers from the menu of a hidden card's row. The menu may be older than what the thread asks, so
  /// the ask is worked out again: one that has gone or changed is not answered, and nothing is said.
  /// While it still stands the card comes back, to show how the answer goes, or that it was not sent: the
  /// list or the row holds its answers now (`held`), a thread covers the list, or it cannot be answered
  /// from the list (`canPressInList`, which `answerFromList` asks). An answer not sent is never kept.
  func answerFromMenu(_ button: CardButton, drawn: MenuAnswers, held: Bool) async {
    guard drawn.buttons.contains(button), let thread = threads.first(where: { $0.id == drawn.threadId }),
      let now = cardAsk(of: thread, columns: drawn.content.columns), now.asksTheSame(as: drawn)
    else { return }
    showCard(thread.id)
    guard !held, !listCovered, now.buttons.contains(button) else { return }
    await answerFromList(button)
  }

  /// What the thread's card asks now, hidden or not; nil when it has none, or when the request its brief
  /// holds is not the one the model would answer.
  private func cardAsk(of thread: ConversationThread, columns: Int) -> MenuAnswers? {
    guard SidebarLayout.isCard(thread, dismissed: [], heldCard: nil) else { return nil }
    var content = cardContent(for: thread, columns: columns)
    content.more = 0
    guard let id = content.requestId, let target = pendingRequestTargets[id],
      let shown = brief(for: thread.id)?.requests.first(where: { $0.id == id }),
      target.isSameAsk(as: PendingRequestTarget(shown))
    else { return nil }
    return MenuAnswers(threadId: thread.id, content: content, ask: target)
  }
}
