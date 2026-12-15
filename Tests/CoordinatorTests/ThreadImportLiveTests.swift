import Foundation
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol

@testable import Coordinator

/// Each test uses two real inference calls. The prompt after restart contains no copy of the
/// random word. A new session would be unable to answer from that prompt alone.
@Suite(.serialized) struct ThreadImportLiveTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1"))
  func aClaudeSessionStartedOutsideTheAppIsImportedAndContinues() async throws {
    try await exercise(.claude)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX"] == "1"))
  func aCodexSessionStartedOutsideTheAppIsImportedAndContinues() async throws {
    try await exercise(.codex)
  }

  private func exercise(_ kind: ConnectionKind) async throws {
    let cwd = NSTemporaryDirectory() + "b4app-import-live-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    let word = "plum" + UUID().uuidString.prefix(12).lowercased()
    let prompt = "Remember the word \(word). Reply with only the word ready. Do not use tools."
    let command =
      kind == .claude
      ? ["claude", "-p", prompt, "--output-format", "json"]
      : ["codex", "exec", "--json", "--skip-git-repo-check", "--sandbox", "read-only", prompt]
    var environment = ProcessInfo.processInfo.environment
    environment["ANTHROPIC_API_KEY"] = nil
    environment["OPENAI_API_KEY"] = nil
    let output = try await CommandRunner.run(
      "/usr/bin/env", command,
      options: CommandOptions(timeout: .seconds(180), environment: environment, workingDirectory: cwd))
    try #require(output.succeeded, "The external session did not finish")
    let session: String
    if kind == .claude {
      let json = try JSONCoding.decoder.decode(JSONValue.self, from: Data(output.stdout.utf8))
      session = try #require(json["session_id"]?.stringValue)
    } else {
      let events = try output.stdout.split(separator: "\n").map {
        try JSONCoding.decoder.decode(JSONValue.self, from: Data($0.utf8))
      }
      session = try #require(events.first { $0["type"] == "thread.started" }?["thread_id"]?.stringValue)
    }

    let h = try await Harness.start()
    let paths = h.coordinator.paths
    let thread: ConversationThread
    do {
      let connection = try await h.client.request(
        ConnectionAdd.self, ConnectionAdd.Params(kind: kind, label: "Live import"),
        options: mutation()
      ).connection
      thread = try await h.client.request(
        ThreadImport.self,
        .init(connectionId: connection.id, nativeSessionId: session, workingDirectory: cwd),
        options: mutation()
      ).thread
      #expect(thread.nativeThreadId == session)
      #expect(thread.context == cwd)
      let read = try await h.read(thread)
      #expect(read.thread.continuity == .available)
      #expect(read.turns.isEmpty)
      #expect(messages(read) == [prompt, "ready"])
    } catch {
      await h.stop()
      throw error
    }
    await h.stop()

    let restarted = try await Harness.start(paths: paths)
    do {
      let recall = "What word did I ask you to remember? Reply with that word only. Do not use tools."
      let turn = try await restarted.send(thread, recall)
      _ = try await restarted.events.waitFor(timeout: .seconds(180)) {
        $0.turnId == turn.id && $0.kind == .turnFinished
      }
      var previous: [String]?
      for _ in 0..<2 {
        let read = try await restarted.client.request(
          ThreadReconcile.self,
          .init(threadId: thread.id), options: mutation())
        #expect(read.thread.nativeThreadId == session)
        #expect(read.turns.map(\.id) == [turn.id])
        #expect(read.turns.first?.outcome == .completed)
        #expect(messages(read) == [prompt, "ready", recall, word])
        if let previous { #expect(read.items.map(\.id) == previous) }
        previous = read.items.map(\.id)
      }
    } catch {
      await restarted.stop()
      throw error
    }
    await restarted.stop()
  }

  private func mutation() -> RequestOptions {
    .init(operationId: UUID().uuidString, timeout: .seconds(60))
  }

  private func messages(_ result: ThreadRead.Result) -> [String] {
    result.items.compactMap { item in
      guard item.type == "userMessage" || item.type == "agentMessage" else { return nil }
      return item.payload["text"]?.stringValue
        ?? item.payload["content"]?.arrayValue?.first?["text"]?.stringValue
    }
  }
}
