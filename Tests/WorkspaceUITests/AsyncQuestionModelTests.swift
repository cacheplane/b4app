import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

/// The model's side of Codex's async questions: which are open, the card's hidden state, the draft,
/// Dismiss, and whether Codex has moved on.
@Suite @MainActor struct AsyncQuestionModelTests {
  private let thread = ConversationThread(id: "th", connectionId: "c", nativeThreadId: "native")

  private func question(
    _ id: String, at: Double = 0, item: String = "item_ask", options: JSONValue = ["A", "B"]
  )
    -> RuntimeRequest
  {
    RuntimeRequest(
      id: id, nativeRequestId: item, threadId: "th", turnId: "t1", adapterGeneration: 1, kind: .userQuestion,
      payload: [
        "kind": "user_question", "method": "request_user_input_async", "answerable": true,
        "request": AsyncQuestions.requestPayload(
          itemId: item, questions: [["title": "Which one?", "options": options]]),
      ], createdAt: PhoneFixture.at(at), updatedAt: PhoneFixture.at(at))
  }

  private func turn(_ status: TurnStatus) -> Turn {
    Turn(id: "t1", threadId: "th", operationId: "op", nativeTurnId: "n1", status: status)
  }

  private func item(_ id: String, native: String?, sequence: Int) -> DisplayItem {
    DisplayItem(
      id: id, threadId: "th", turnId: "t1", nativeItemId: native, role: .assistant, type: "agentMessage",
      payload: ["text": "x"], sequence: sequence, provenance: .live)
  }

  private func model(
    _ transport: ScriptedTransport, requests: [RuntimeRequest], turns: [Turn]? = nil,
    items: [DisplayItem] = []
  ) async throws -> WorkspaceModel {
    transport.set(
      connections: [Connection(id: "c", kind: .codex, label: "Codex", target: "", status: .ready)],
      threads: [thread])
    transport.setRead(
      ThreadRead.Result(thread: thread, turns: turns ?? [turn(.running)], items: items, requests: requests))
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try #require(await model.settledLink() == .ready)
    model.refetchDelay = .seconds(3600)
    await model.openThread(id: thread.id)
    return model
  }

  @Test func onlyPendingAsyncQuestionsAreListed() async throws {
    let approval = RuntimeRequest(
      id: "ap", nativeRequestId: "7", threadId: "th", adapterGeneration: 1, kind: .commandApproval,
      payload: ["answerable": true], createdAt: PhoneFixture.at(0), updatedAt: PhoneFixture.at(0))
    let model = try await model(
      ScriptedTransport(), requests: [question("q2", at: 2, item: "i2"), approval, question("q1", at: 1)])
    #expect(model.asyncQuestions(threadId: "th").map(\.id) == ["q1", "q2"])
    #expect(model.questionCount(threadId: "th") == 2)
    #expect(model.asyncQuestions(threadId: "other").isEmpty)
    await model.disconnect()
  }

  @Test func firstOptionIsPreselected() {
    let questions = AsyncQuestions.questions(question("q1").payload)
    let draft = QuestionDraft(questions: questions)
    #expect(draft.answers(for: questions) == ["q0": ["A"]])
  }

  @Test func typedTextReplacesTheChoice() {
    let questions = AsyncQuestions.questions(question("q1").payload)
    var draft = QuestionDraft(questions: questions)
    draft.choice["q0"] = "B"
    #expect(draft.answers(for: questions) == ["q0": ["B"]])
    draft.typed["q0"] = "  Neither  "
    #expect(draft.answers(for: questions) == ["q0": ["Neither"]])
    draft.typed["q0"] = "   "
    #expect(draft.answers(for: questions) == ["q0": ["B"]])
  }

  @Test func aFreeTextQuestionWithNoTextIsUnanswered() {
    let questions = AsyncQuestions.questions(question("q1", options: .null).payload)
    var draft = QuestionDraft(questions: questions)
    #expect(draft.answers(for: questions).isEmpty)
    draft.typed["q0"] = "Hello"
    #expect(draft.answers(for: questions) == ["q0": ["Hello"]])
  }

  @Test func chipAndAlertWords() {
    #expect(WorkspaceModel.questionChipText(count: 1) == "Codex asked a question")
    #expect(WorkspaceModel.questionChipText(count: 3) == "Codex asked 3 questions")
    #expect(WorkspaceModel.stripAlertText(count: 1) == "Question")
    #expect(WorkspaceModel.stripAlertText(count: 3) == "3 Questions")
  }

  @Test func hideThenANewQuestionShowsAgain() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport, requests: [question("q1")])
    #expect(!model.isQuestionCardHidden(threadId: "th"))
    model.hideQuestionCard(threadId: "th")
    #expect(model.isQuestionCardHidden(threadId: "th"))
    model.apply(
      AdapterEvent(
        kind: .runtimeRequestOpened, connectionId: "c", threadId: "th",
        payload: ["runtimeRequest": try JSONValue(encoding: question("q2", at: 1, item: "i2"))]))
    #expect(!model.isQuestionCardHidden(threadId: "th"))
    model.hideQuestionCard(threadId: "th")
    model.showQuestionCard(threadId: "th")
    #expect(!model.isQuestionCardHidden(threadId: "th"))
    await model.disconnect()
  }

  @Test func hiddenClearsWhenTheThreadIsLeft() async throws {
    let model = try await model(ScriptedTransport(), requests: [question("q1")])
    model.hideQuestionCard(threadId: "th")
    model.selectedThreadId = nil
    model.selectedThreadId = "th"
    #expect(!model.isQuestionCardHidden(threadId: "th"))
    await model.disconnect()
  }

  /// The card's choice and typed text live on the model by request id, so hiding the card (which
  /// unmounts it) or leaving the thread and coming back keeps them; an ended question drops its draft.
  @Test func aDraftOutlivesHideAndLeavingTheThread() async throws {
    let transport = ScriptedTransport()
    var resolved = question("q1")
    resolved.state = .resolved
    transport.script(
      .requestRespond, [.result(try JSONValue(encoding: RequestRespond.Result(request: resolved)))])
    let model = try await model(transport, requests: [question("q1")])
    let request = try #require(model.asyncQuestions(threadId: "th").first)
    let id = try #require(AsyncQuestions.questions(request.payload).first?.id)
    #expect(model.questionDraft(request).choice[id] == "A")
    var draft = model.questionDraft(request)
    draft.choice[id] = "B"
    draft.typed[id] = "half typed"
    model.setQuestionDraft(draft, requestId: "q1")

    model.hideQuestionCard(threadId: "th")
    model.showQuestionCard(threadId: "th")
    #expect(model.questionDraft(request) == draft)
    model.selectedThreadId = nil
    model.selectedThreadId = "th"
    #expect(model.questionDraft(request) == draft)

    await model.dismissQuestion(requestId: "q1")
    #expect(model.questionDraft(request).typed.isEmpty, "an ended question keeps no draft")
    await model.disconnect()
  }

  @Test func dismissSendsDecline() async throws {
    let transport = ScriptedTransport()
    var resolved = question("q1")
    resolved.state = .resolved
    transport.script(
      .requestRespond, [.result(try JSONValue(encoding: RequestRespond.Result(request: resolved)))])
    let model = try await model(transport, requests: [question("q1")])
    await model.dismissQuestion(requestId: "q1")
    let sent = try #require(transport.recorded(.requestRespond).first)
    #expect(sent.params["decline"] == true)
    #expect(sent.params["requestId"] == "q1")
    #expect(model.asyncQuestions(threadId: "th").isEmpty)
    await model.disconnect()
  }

  @Test func movedOnAfterALaterItem() async throws {
    let asked = question("q1")
    let model = try await model(
      ScriptedTransport(), requests: [asked], items: [item("a", native: "item_ask", sequence: 1)])
    #expect(!model.movedOn(asked))
    model.apply(
      AdapterEvent(
        kind: .messageCompleted, connectionId: "c", threadId: "th", turnId: "t1",
        payload: ["displayItem": try JSONValue(encoding: item("b", native: "later", sequence: 2))]))
    #expect(model.movedOn(asked))
    await model.disconnect()
  }

  @Test func movedOnWhenTheTurnEnded() async throws {
    let asked = question("q1")
    let model = try await model(ScriptedTransport(), requests: [asked], turns: [turn(.terminal)])
    #expect(model.movedOn(asked))
    await model.disconnect()
  }
}

extension AsyncQuestionModelTests {
  @Test func aHiddenQuestionLeadsTheStrip() async throws {
    let model = try await model(ScriptedTransport(), requests: [question("q1")])
    #expect(model.stripAlerts(threadId: "th").isEmpty)
    model.hideQuestionCard(threadId: "th")
    #expect(model.stripAlerts(threadId: "th") == [StripAlert(id: "question", text: "Question")])
    await model.disconnect()
  }

  @Test func noAlertWhenTheCardShows() async throws {
    let model = try await model(ScriptedTransport(), requests: [question("q1")])
    model.showQuestionCard(threadId: "th")
    #expect(model.stripAlerts(threadId: "th").isEmpty)
    await model.disconnect()
  }
}
