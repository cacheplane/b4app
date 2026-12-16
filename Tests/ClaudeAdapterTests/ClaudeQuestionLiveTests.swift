import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// Opt-in live check of Claude Code's `AskUserQuestion` through the adapter: the tool's `can_use_tool`
/// opens a `user_question` request whose questions carry the synthetic ids `q0`, `q1`, …; an answer by
/// those ids goes back to the CLI as the tool's answers, and the reply follows it. Needs
/// `claude auth login`. Enabled only with `B4APP_LIVE_CLAUDE=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1"))
struct ClaudeQuestionLiveTests {
  @Test func anAskUserQuestionIsAnswered() async throws {
    let adapter = ClaudeAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
    let events = EventCollector(adapter.events())
    let inspection = try await adapter.inspectConnection()
    try #require(inspection.status == .ready)
    try #require(inspection.authStatus == .authenticated, "Run `claude auth login` before the live test")
    let cwd = NSTemporaryDirectory() + "b4app-claude-question-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: cwd, model: "sonnet"))

    let receipt = try await adapter.sendTurn(
      ref,
      input: TurnInput(
        operationId: "question",
        text:
          "Use your AskUserQuestion tool to ask me one question: which colour I prefer, with the options "
          + "Red and Blue. Do not answer it yourself and do not guess. After I answer, reply with exactly the "
          + "colour I chose and nothing else.",
        workingDirectory: cwd, model: "sonnet"))
    let turnId = try #require(receipt.nativeTurnId)

    var seen = Set<String>()
    var answered = false
    while true {
      let handled = seen
      let event = try await events.waitFor(timeout: .seconds(240)) {
        ($0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId)
          || ($0.kind == .runtimeRequestOpened && !handled.contains($0.nativeIds["requestId"] ?? ""))
      }
      if event.kind == .turnFinished { break }
      let requestId = try #require(event.nativeIds["requestId"])
      seen.insert(requestId)
      let kind = event.payload["kind"]?.stringValue.flatMap(RuntimeRequestKind.init(rawValue:)) ?? .unknown
      print("live question request:", kind.rawValue, event.payload["method"]?.stringValue ?? "-")
      print("live question payload:", event.payload["request"] ?? .null)
      let request = RuntimeRequestRef(
        nativeRequestId: requestId, kind: kind, adapterGeneration: event.adapterGeneration)
      guard kind == .userQuestion, !answered else {
        try await adapter.respond(request, response: .decision(.deny))
        continue
      }
      #expect(event.payload["answerable"]?.boolValue == true)
      #expect(event.nativeIds["turnId"] == turnId, "the question belongs to the owner's turn")
      let questions = event.payload["request"]?["questions"]?.arrayValue ?? []
      try #require(!questions.isEmpty, "a question with no questions")
      var answers: [String: [String]] = [:]
      for question in questions {
        let id = try #require(question["id"]?.stringValue)
        #expect(id.hasPrefix("q"))
        let labels = (question["options"]?.arrayValue ?? []).compactMap { $0["label"]?.stringValue }
        answers[id] = [labels.first { $0.lowercased().contains("blue") } ?? "Blue"]
      }
      try await adapter.respond(request, response: .answers(answers))
      answered = true
    }
    let finished = try await events.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId }
    let reply = await events.events.last {
      $0.kind == .messageCompleted && $0.nativeIds["turnId"] == turnId
        && $0.payload["role"]?.stringValue != "user"
    }
    let said = reply?.payload["item"]?["text"]?.stringValue ?? ""
    print("live question outcome:", finished.payload["outcome"]?.stringValue ?? "-", "answer:", said)
    #expect(answered, "Claude Code did not ask a question")
    #expect(finished.payload["outcome"]?.stringValue == "completed", "\(finished.payload)")
    #expect(said.lowercased().contains("blue"), "the answer did not follow the owner's choice")
    await adapter.dispose()
  }
}
