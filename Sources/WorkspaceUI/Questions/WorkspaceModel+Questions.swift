import Foundation
import WorkspaceProtocol

/// What the owner has chosen and typed on an async question card: a choice per question (its first
/// option to start) and free text, which replaces the choice when it is not blank.
struct QuestionDraft: Equatable {
  var choice: [String: String] = [:]
  var typed: [String: String] = [:]

  init(questions: [AsyncQuestion]) {
    for question in questions {
      if let first = question.options.first { choice[question.id] = first }
    }
  }

  func answers(for questions: [AsyncQuestion]) -> [String: [String]] {
    var answers: [String: [String]] = [:]
    for question in questions {
      let text = (typed[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty {
        answers[question.id] = [text]
      } else if let picked = choice[question.id] {
        answers[question.id] = [picked]
      }
    }
    return answers
  }
}

/// Something in the open thread that needs the owner, leading the iPhone's tab strip: today the hidden
/// question card ("question"); its tap shows the card again.
struct StripAlert: Equatable, Identifiable {
  var id: String
  var text: String
}

/// Codex's async questions in the open thread (the Codex async questions design): the floating card,
/// its Hide, the Mac's chip and the iPhone strip's alert read these.
extension WorkspaceModel {
  /// The open thread's pending async questions, oldest first; empty for any other thread.
  func asyncQuestions(threadId: String) -> [RuntimeRequest] {
    guard let detail, detail.thread.id == threadId else { return [] }
    return detail.requests
      .filter { $0.state == .pending && AsyncQuestions.isAsync($0.payload) }
      .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
  }

  /// The questions inside them (one request may ask several).
  func questionCount(threadId: String) -> Int {
    asyncQuestions(threadId: threadId).reduce(0) { $0 + max(1, AsyncQuestions.questions($1.payload).count) }
  }

  /// Hidden until a question arrives that was not open when the owner hid the card, or the thread is left.
  func isQuestionCardHidden(threadId: String) -> Bool {
    let open = Set(asyncQuestions(threadId: threadId).map(\.id))
    guard let hidden = hiddenQuestions[threadId], !open.isEmpty else { return false }
    return open.isSubset(of: hidden)
  }

  func hideQuestionCard(threadId: String) {
    hiddenQuestions[threadId] = Set(asyncQuestions(threadId: threadId).map(\.id))
  }

  func showQuestionCard(threadId: String) { hiddenQuestions[threadId] = nil }

  /// What the owner has chosen and typed on the question so far: kept on the model by request id, not
  /// in the card, which Hide and leaving the thread unmount.
  func questionDraft(_ request: RuntimeRequest) -> QuestionDraft {
    questionDrafts[request.id] ?? QuestionDraft(questions: AsyncQuestions.questions(request.payload))
  }

  func setQuestionDraft(_ draft: QuestionDraft, requestId: String) { questionDrafts[requestId] = draft }

  /// Send answer: the draft's answers, and the draft goes once the question has ended.
  func sendQuestionAnswer(_ request: RuntimeRequest) async {
    let answers = questionDraft(request).answers(for: AsyncQuestions.questions(request.payload))
    await answer(requestId: request.id, answers: answers)
    dropDraftIfEnded(request.id)
  }

  /// Dismiss: the question ends and Codex is sent nothing.
  func dismissQuestion(requestId: String) async {
    await decline(requestId: requestId)
    dropDraftIfEnded(requestId)
  }

  /// Drops the draft of a question no longer open in the thread on screen (a refused answer keeps it).
  private func dropDraftIfEnded(_ requestId: String) {
    let open = detail?.requests.contains { $0.id == requestId && $0.state == .pending } == true
    if !open { questionDrafts[requestId] = nil }
  }

  /// Codex carried on after asking: its turn ended, or something came after the question in it.
  func movedOn(_ request: RuntimeRequest) -> Bool {
    guard let detail, let turnId = request.turnId else { return false }
    if detail.turns.first(where: { $0.id == turnId })?.status == .terminal { return true }
    let itemId = request.payload["request"]?["itemId"]?.stringValue ?? request.nativeRequestId
    guard let asked = detail.items.first(where: { $0.nativeItemId == itemId }) else { return false }
    return detail.items.contains { $0.turnId == turnId && $0.sequence > asked.sequence }
  }

  /// The strip's alerts for the thread on screen: a question card hidden into the strip.
  func stripAlerts(threadId: String) -> [StripAlert] {
    guard isQuestionCardHidden(threadId: threadId) else { return [] }
    return [StripAlert(id: "question", text: Self.stripAlertText(count: questionCount(threadId: threadId)))]
  }

  static func questionChipText(count: Int) -> String {
    count == 1 ? "Codex asked a question" : "Codex asked \(count) questions"
  }

  static func stripAlertText(count: Int) -> String { count == 1 ? "Question" : "\(count) Questions" }
}
