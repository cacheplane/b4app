import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The async question card's words, and the docked list leaving async questions to the card.
@Suite struct AsyncQuestionCardTests {
  private func request(_ id: String, kind: RuntimeRequestKind, async: Bool) -> RuntimeRequest {
    var payload: [String: JSONValue] = ["kind": .string(kind.rawValue), "answerable": true]
    payload["request"] =
      async ? AsyncQuestions.requestPayload(itemId: id, questions: [["title": "Which?"]]) : [:]
    return RuntimeRequest(
      id: id, nativeRequestId: id, threadId: "th", adapterGeneration: 1, kind: kind, payload: .object(payload)
    )
  }

  @Test func requestListExcludesAsync() {
    let requests = [
      request("ap", kind: .commandApproval, async: false), request("bq", kind: .userQuestion, async: false),
      request("aq", kind: .userQuestion, async: true),
    ]
    #expect(RuntimeRequestList.docked(requests).map(\.id) == ["ap", "bq"])
  }

  @Test func cardHeaderWords() {
    #expect(AsyncQuestionCard.header(movedOn: false) == "Codex is asking")
    #expect(AsyncQuestionCard.header(movedOn: true) == "Codex asked, then went on")
    #expect(
      AsyncQuestionCard.movedOnNote == "Codex carried on without an answer. Your answer still reaches it.")
  }
}
