import Foundation
import WorkspaceProtocol

/// Whether what is in the field answers the question in view. A draft that was begun before the question came stays
/// a message, until the field has been emptied.
struct DraftRole: Equatable, Sendable {
  private var noted: FieldAsk.Target?
  /// The question this draft will not answer.
  private(set) var passesBy: FieldAsk.Target?

  /// Notes the question in view, and whether the field has any text.
  mutating func note(_ target: FieldAsk.Target?, hasText: Bool) {
    if !hasText || target == nil {
      passesBy = nil
    } else if target != noted {
      passesBy = target
    }
    noted = target
  }

  /// One that was never noted is not answered either.
  func answers(_ target: FieldAsk.Target?) -> Bool {
    guard let target else { return false }
    return noted == target && passesBy == nil
  }
}

/// What the Mac's card needs of the model to ask and to answer.
extension WorkspaceModel {
  func asking(in thread: ConversationThread) -> WorkCard.Asking {
    WorkCard.Asking(
      runtime: { [weak self] request in self?.cardRuntime(thread, shown: request) ?? .harness },
      folder: thread.context, progress: questionProgress, now: now())
  }

  /// Answers one question of a request, and sends them all after its last. False while there are more, and when
  /// they did not arrive: the last question then stays in view with the reason under it.
  @discardableResult func give(
    _ answer: [String], to question: CardQuestion, requestId: String
  ) async -> Bool {
    guard !answer.isEmpty, canRespond(requestId: requestId) else { return false }
    var progress = questionProgress[requestId] ?? QuestionProgress()
    let all = progress.give(answer, to: question.id, of: question.count)
    questionProgress[requestId] = progress
    guard let all else { return false }
    let arrived = await self.answer(requestId: requestId, answers: all)
    if arrived { questionProgress[requestId] = nil }
    return arrived
  }

  func toggle(_ option: Int, of question: CardQuestion, requestId: String) {
    questionProgress[requestId, default: QuestionProgress()].ticked[question.id, default: []]
      .formSymmetricDifference([option])
  }

  func goBack(requestId: String) { questionProgress[requestId]?.back() }

  /// What the field holds for `question`: nothing when that is a message.
  func typed(for question: CardQuestion, requestId: String) -> String {
    guard draftRole.answers(FieldAsk.Target(requestId: requestId, questionId: question.id)) else { return "" }
    return composerText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// What is typed answers `question`, with what is ticked where several may be picked. The text leaves the field
  /// once it is taken: a request that has gone meanwhile leaves it there.
  func giveTyped(_ question: CardQuestion, requestId: String) async {
    let draft = composerText
    let threadId = detail?.thread.id
    let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    let answer =
      question.isMulti
      ? RequestChoices.answer(options: question.options.map(\.label), chosen: question.ticked, other: typed)
      : [typed]
    guard !typed.isEmpty, canRespond(requestId: requestId) else { return }
    let arrived = await give(answer, to: question, requestId: requestId)
    guard arrived || !question.isLast, composerText == draft, detail?.thread.id == threadId else { return }
    composerText = ""
  }
}
