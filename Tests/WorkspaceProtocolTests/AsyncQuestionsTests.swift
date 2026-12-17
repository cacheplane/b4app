import Testing
import WorkspaceProtocol

@Suite struct AsyncQuestionsTests {
  private let wire: [JSONValue] = [
    ["title": "Which language should the script use?", "options": ["POSIX shell", "Python"]],
    ["title": "What should it print?", "options": .null],
  ]

  private var stored: JSONValue {
    [
      "kind": "user_question", "method": "request_user_input_async", "answerable": true,
      "request": AsyncQuestions.requestPayload(itemId: "item_1", questions: wire),
    ]
  }

  @Test func payloadRoundTrips() {
    #expect(AsyncQuestions.isAsync(stored))
    #expect(
      AsyncQuestions.questions(stored) == [
        AsyncQuestion(
          id: "q0", title: "Which language should the script use?", options: ["POSIX shell", "Python"]),
        AsyncQuestion(id: "q1", title: "What should it print?", options: []),
      ])
    #expect(AsyncQuestions.requestPayload(itemId: "item_1", questions: wire)["itemId"] == "item_1")
  }

  @Test func answerTextComposesLines() {
    let text = AsyncQuestions.answerText(
      AsyncQuestions.questions(stored), answers: ["q0": ["POSIX shell"], "q1": ["Hello, world!"]])
    #expect(text == "Which language should the script use? POSIX shell\nWhat should it print? Hello, world!")
  }

  @Test func unansweredQuestionsAreLeftOut() {
    let questions = AsyncQuestions.questions(stored)
    #expect(AsyncQuestions.answerText(questions, answers: ["q1": ["Hi"]]) == "What should it print? Hi")
    #expect(AsyncQuestions.answerText(questions, answers: ["q0": ["  "]]) == nil)
    #expect(AsyncQuestions.answerText(questions, answers: [:]) == nil)
  }

  @Test func severalAnswersJoinWithComma() {
    let text = AsyncQuestions.answerText(
      AsyncQuestions.questions(stored), answers: ["q0": ["POSIX shell", "Python"]])
    #expect(text == "Which language should the script use? POSIX shell, Python")
  }

  @Test func isAsyncFalseForABlockingPayload() {
    let blocking: JSONValue = [
      "kind": "user_question", "method": "item/tool/requestUserInput", "answerable": true,
      "request": ["questions": [["id": "color", "question": "Which color?"]]],
    ]
    #expect(!AsyncQuestions.isAsync(blocking))
    #expect(AsyncQuestions.questions(blocking).isEmpty)
  }
}
