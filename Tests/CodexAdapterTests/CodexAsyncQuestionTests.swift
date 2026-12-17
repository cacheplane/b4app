import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

/// Codex 0.178.0's async questions (`request_user_input_async`): an `agentMessage` item with
/// `delivery: "async"` and `questions` opens one `user_question` request when it completes.
@Suite struct CodexAsyncQuestionTests {
  private func adapter() -> CodexAdapter {
    CodexAdapter(connectionId: "c1", executablePath: fakeCodexPath(), clientVersion: "test")
  }

  private func asyncItem(_ id: String) -> JSONValue {
    [
      "id": .string(id), "type": "agentMessage", "text": "Which language?", "phase": "final_answer",
      "delivery": "async",
      "questions": [
        ["title": "Which language should the script use?", "options": ["POSIX shell", "Python"]]
      ],
    ]
  }

  private func translate(_ method: String, item: JSONValue) -> [AdapterEvent] {
    CodexEventTranslator.translate(
      .notification(method: method, params: ["threadId": "thr_1", "turnId": "turn_1", "item": item]),
      connectionId: "c1", generation: 1)
  }

  @Test func anAsyncQuestionOpensOneRequest() async throws {
    let adapter = adapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "async ask"))
    let opened = try await collector.waitFor { $0.kind == .runtimeRequestOpened }
    let message = try await collector.waitFor {
      $0.kind == .messageCompleted && $0.nativeIds["itemId"] != nil
    }
    #expect(opened.nativeIds["requestId"] == message.nativeIds["itemId"])
    #expect(opened.nativeIds["itemId"] == message.nativeIds["itemId"])
    #expect(opened.nativeIds["turnId"] != nil)
    #expect(opened.payload["kind"] == "user_question")
    #expect(opened.payload["method"] == "request_user_input_async")
    #expect(opened.payload["answerable"] == true)
    #expect(AsyncQuestions.isAsync(opened.payload))
    #expect(
      AsyncQuestions.questions(opened.payload).map(\.title) == ["Which language should the script use?"])
    let opens = await collector.events.filter { $0.kind == .runtimeRequestOpened }
    #expect(opens.count == 1)
    await adapter.dispose()
  }

  @Test func itemStartedOpensNone() {
    let events = translate("item/started", item: asyncItem("item_a"))
    #expect(!events.contains { $0.kind == .runtimeRequestOpened })
  }

  @Test func aPlainMessageOpensNone() {
    let plain: JSONValue = ["id": "item_p", "type": "agentMessage", "text": "Done.", "phase": "final_answer"]
    #expect(!translate("item/completed", item: plain).contains { $0.kind == .runtimeRequestOpened })
    var empty = asyncItem("item_e").objectValue!
    empty["questions"] = []
    #expect(!translate("item/completed", item: .object(empty)).contains { $0.kind == .runtimeRequestOpened })
  }

  @Test func theCompletedItemComesFirst() {
    let events = translate("item/completed", item: asyncItem("item_a"))
    #expect(events.map(\.kind) == [.messageCompleted, .runtimeRequestOpened])
  }

  @Test func historyOpensNone() {
    let page: JSONValue = ["data": [["id": "turn_1", "items": [asyncItem("item_h")]]]]
    let items = CodexEventTranslator.snapshotItems(turnsListResult: page)
    #expect(items.map(\.type) == ["agentMessage"])
  }

  @Test func respondToAnAsyncRequestThrows() async throws {
    let adapter = adapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "async ask"))
    let opened = try await collector.waitFor { $0.kind == .runtimeRequestOpened }
    await #expect(throws: WorkspaceError.self) {
      try await adapter.respond(
        RuntimeRequestRef(
          nativeRequestId: opened.nativeIds["requestId"]!, kind: .userQuestion,
          adapterGeneration: opened.adapterGeneration),
        response: .answers(["q0": ["Python"]]))
    }
    do {
      try await adapter.respond(
        RuntimeRequestRef(
          nativeRequestId: opened.nativeIds["requestId"]!, kind: .userQuestion,
          adapterGeneration: opened.adapterGeneration),
        response: .answers(["q0": ["Python"]]))
    } catch {
      #expect(WorkspaceError.from(error).code == .unsupportedCapability)
    }
    await adapter.dispose()
  }
}
