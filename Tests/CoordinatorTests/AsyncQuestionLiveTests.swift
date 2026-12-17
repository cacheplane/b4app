import Foundation
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol

@testable import Coordinator

/// Opt-in live check of Codex 0.178.0's async question through the coordinator (the Codex async
/// questions design) against the installed `codex`: the question is stored as a pending `user_question`
/// request that does not hold the thread waiting, the owner's answer goes to Codex as a message and
/// resolves it with source `user`, and Codex follows the answer. The model is passed on the start
/// (`B4APP_LIVE_CODEX_MODEL`, default `gpt-6.2-sol`). Needs `codex login`. Enabled only with
/// `B4APP_LIVE_CODEX=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX"] == "1"))
struct AsyncQuestionLiveTests {
  static let model = ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX_MODEL"] ?? "gpt-6.2-sol"

  private func options(_ seconds: Double = 120) -> RequestOptions {
    RequestOptions(operationId: UUID().uuidString, timeout: .seconds(seconds))
  }

  @Test func theOwnersAnswerReachesCodex() async throws {
    let h = try await Harness.start()
    do {
      let connection = try await h.client.request(
        ConnectionAdd.self, ConnectionAdd.Params(kind: .codex, label: "Live Codex"), options: options(60)
      ).connection
      let started = try await h.client.request(
        ThreadStart.self,
        ThreadStart.Params(
          threadId: UUID().uuidString.lowercased(), connectionId: connection.id,
          text:
            "Use your request_user_input_async tool now to ask me one question: which colour I prefer, with "
            + "the options Red and Blue. Do not answer it yourself and do not guess. When I answer, reply "
            + "with exactly the colour I chose and nothing else.",
          model: Self.model),
        options: options())
      let thread = started.thread
      let opened = try await h.events.waitFor(timeout: .seconds(300)) {
        ($0.kind == .runtimeRequestOpened && $0.threadId == thread.id)
          || ($0.kind == .turnFinished && $0.turnId == started.turn.id)
      }
      try #require(opened.kind == .runtimeRequestOpened, "Codex did not ask")
      let request = try #require(try h.coordinator.database.pendingRuntimeRequests(threadId: thread.id).first)
      print("live async request:", request.payload["request"] ?? .null)
      #expect(request.kind == .userQuestion)
      #expect(AsyncQuestions.isAsync(request.payload))
      #expect(try h.coordinator.database.turn(id: started.turn.id)?.status != .waitingForUser)

      let question = try #require(AsyncQuestions.questions(request.payload).first)
      let blue = question.options.first { $0.lowercased() == "blue" } ?? "Blue"
      let answered = try await h.client.request(
        RequestRespond.self, RequestRespond.Params(requestId: request.id, answers: ["q0": [blue]]),
        options: options()
      ).request
      #expect(answered.state == .resolved)
      let resolved = try await h.events.waitFor(timeout: .seconds(60)) {
        $0.kind == .runtimeRequestResolved && $0.payload["runtimeRequest"]?["id"]?.stringValue == request.id
      }
      #expect(resolved.payload["source"]?.stringValue == "user")

      // The answer went as a steer of the running turn or, when Codex had gone on, as a new turn: wait
      // for every turn of the thread to end.
      var read = try await h.read(thread)
      let deadline = ContinuousClock.now + .seconds(300)
      while read.turns.contains(where: { $0.status != .terminal }) || read.turns.isEmpty {
        guard ContinuousClock.now < deadline else { break }
        try await Task.sleep(for: .seconds(1))
        read = try await h.read(thread)
      }
      let answer = read.items.last { $0.type == "agentMessage" }?.payload["text"]?.stringValue ?? ""
      print("live async turns:", read.turns.count, "answer:", answer)
      #expect(read.turns.allSatisfy { $0.outcome == .completed })
      #expect(answer.lowercased().contains("blue"), "Codex did not follow the owner's answer")
      #expect(read.requests.allSatisfy { $0.state != .pending })
    } catch {
      await h.stop()
      throw error
    }
    await h.stop()
  }
}
