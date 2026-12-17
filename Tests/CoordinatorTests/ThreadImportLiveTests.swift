import CodexAdapter
import CodexTestSupport
import Foundation
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol

@testable import ClaudeAdapter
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
    if kind == .claude {
      try #require(output.succeeded, "The external session did not finish")
      let json = try JSONCoding.decoder.decode(JSONValue.self, from: Data(output.stdout.utf8))
      let session = try #require(json["session_id"]?.stringValue)
      try await verify(session)
    } else {
      // exec can fail after creating a thread. Capture its ID before checking the exit status.
      let session = try #require(codexThreadId(in: output.stdout))
      try await withCodexTestThread(session, environment: environment) {
        try #require(output.succeeded, "The external session did not finish")
        try await verify(session)
      }
    }

    func verify(_ session: String) async throws {
      try await verifyImport(
        kind, session: session, cwd: cwd, environment: environment, word: word, prompt: prompt)
    }
  }

  private func codexThreadId(in output: String) -> String? {
    for line in output.split(separator: "\n") {
      let event = try? JSONCoding.decoder.decode(JSONValue.self, from: Data(line.utf8))
      if event?["type"] == "thread.started" { return event?["thread_id"]?.stringValue }
    }
    return nil
  }

  private func verifyImport(
    _ kind: ConnectionKind, session: String, cwd: String, environment: [String: String],
    word: String, prompt: String
  ) async throws {
    let h = try await Harness.start()
    let paths = h.coordinator.paths
    let thread: ConversationThread
    do {
      let connection = try await h.client.request(
        ConnectionAdd.self, ConnectionAdd.Params(kind: kind, label: "Live import"),
        options: mutation()
      ).connection
      var params = ThreadImport.Params(
        connectionId: connection.id, nativeSessionId: session, workingDirectory: cwd)
      if environment["B4APP_LIVE_DISCOVERY"] == "1" {
        // Discover before any resume, even the writer probe. Opening a session might index it.
        let (selection, revision) = try await discover(h, connection.id, session: session)
        guard selection.state == .candidate, let path = selection.workingDirectory,
          path == SessionService.canonicalDirectory(cwd), let scope = connection.nativeScope
        else {
          throw WorkspaceError(
            .notFound, "The disposable session was absent or unavailable in the local index.")
        }
        params = .init(
          connectionId: connection.id, nativeSessionId: selection.nativeSessionId, workingDirectory: path,
          expectedAccountId: h.coordinator.scope.account.id, expectedProfileRevision: revision,
          expectedNativeScope: scope)
        if environment["B4APP_LIVE_PREVIEW"] == "1" {
          let db = h.coordinator.database
          let before = try db.changes(after: 0).last?.seq ?? 0
          let preview = try await h.client.request(
            ThreadPreview.self,
            .init(
              connectionId: connection.id, nativeSessionId: session, workingDirectory: path,
              expectedAccountId: h.coordinator.scope.account.id, expectedProfileRevision: revision,
              expectedNativeScope: scope))
          let correct = preview == PreviewText.pair(prompt, "ready")
          try #require(correct, "Fresh local preview did not yield the expected pair.")
          #expect(try db.changes(after: before).isEmpty)
          #expect(try db.listThreads().isEmpty)
        }
      }
      let options = mutation()
      try await verifyContention(
        h, connection, params: params, options: options, cwd: cwd, environment: environment)
      thread = try await h.client.request(ThreadImport.self, params, options: options).thread
      #expect(thread.nativeThreadId == session)
      #expect(thread.context == params.workingDirectory)
      let read = try await h.read(thread)
      #expect(read.thread.continuity == .available)
      #expect(read.turns.isEmpty)
      #expect(messages(read) == [prompt, "ready"])
    } catch {
      await h.stop()
      throw error
    }
    await h.stop()

    let recall = "What word did I ask you to remember? Reply with that word only. Do not use tools."
    let restarted = try await Harness.start(paths: paths)
    let turn: Turn
    do {
      if environment["B4APP_LIVE_DISCOVERY"] == "1" {
        let (owner, _) = try await discover(restarted, thread.connectionId, session: session)
        #expect(owner.state == .owned)
        #expect(owner.ownerThreadId == thread.id)
      }
      let reopened = try await restarted.read(thread)
      #expect(reopened.thread.id == thread.id)
      #expect(reopened.thread.nativeThreadId == session)
      #expect(reopened.thread.context == thread.context)
      #expect(reopened.turns.isEmpty)
      #expect(messages(reopened) == [prompt, "ready"])
      turn = try await restarted.send(reopened.thread, recall)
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

    // Reconciliation keeps live rows even if native history omits them. Drop only this
    // throwaway workspace's display cache and read again with a fresh runtime process.
    let cold = try await Harness.start(paths: paths)
    do {
      let db = cold.coordinator.database
      let removed = try db.deleteDisplayItems(threadId: thread.id)
      try #require(removed >= 4)
      try #require(db.displayItems(threadId: thread.id).isEmpty)
      let restored = try await cold.read(thread)
      #expect(restored.thread.id == thread.id)
      #expect(restored.thread.nativeThreadId == session)
      #expect(restored.thread.context == thread.context)
      #expect(restored.thread.continuity == .available)
      #expect(restored.turns.map(\.id) == [turn.id])
      #expect(restored.items.allSatisfy { $0.provenance == .snapshot })
      #expect(messages(restored) == [prompt, "ready", recall, word])
    } catch {
      await cold.stop()
      throw error
    }
    await cold.stop()

    // A new unowned workspace can preview the newest exchange after continuation.
    if environment["B4APP_LIVE_DISCOVERY"] == "1", environment["B4APP_LIVE_PREVIEW"] == "1" {
      let observer = try await Harness.start()
      do {
        let connection = try await observer.client.request(
          ConnectionAdd.self, .init(kind: kind, label: "Live read"), options: mutation()
        ).connection
        let (row, revision) = try await discover(observer, connection.id, session: session)
        let directory = try #require(row.workingDirectory)
        let scope = try #require(connection.nativeScope)
        let pair = try await observer.client.request(
          ThreadPreview.self,
          .init(
            connectionId: connection.id, nativeSessionId: session, workingDirectory: directory,
            expectedAccountId: observer.coordinator.scope.account.id, expectedProfileRevision: revision,
            expectedNativeScope: scope))
        let latest = pair == PreviewText.pair(recall, word)
        try #require(latest, "The continued session did not show the latest exchange.")
        #expect(try observer.coordinator.database.listThreads().isEmpty)
      } catch {
        await observer.stop()
        throw error
      }
      await observer.stop()
    }
  }

  /// Keep unrelated metadata out of test diagnostics. Never fall back to the known ID.
  private func discover(
    _ h: Harness, _ connectionId: String, session: String
  ) async throws -> (SessionCandidate, Int) {
    let db = h.coordinator.database
    let before = try db.changes(after: 0).last?.seq ?? 0
    let page = try await h.client.request(ThreadDiscover.self, .init(connectionId: connectionId))
    #expect(try db.changes(after: before).isEmpty)
    guard let row = page.items.first(where: { $0.nativeSessionId == session }) else {
      throw WorkspaceError(
        .notFound,
        "Disposable session missing from discovery (limited: \(page.limited), skipped: \(page.skipped)).")
    }
    return (row, page.profileRevision)
  }

  /// A second native process owns this exact session. Release it before the real import
  /// in exercise(), so the same ID must be retryable with no failed adoption left behind.
  private func verifyContention(
    _ h: Harness, _ connection: Connection, params: ThreadImport.Params, options: RequestOptions,
    cwd: String, environment: [String: String]
  ) async throws {
    let session = params.nativeSessionId
    func checkBusy() async throws {
      if params.expectedAccountId != nil {
        let (held, _) = try await discover(h, connection.id, session: session)
        // An isolated app server may not see another server's lock until resume.
        if connection.kind == .claude {
          #expect(held.state == .busy)
        } else {
          #expect(held.state == .candidate || held.state == .busy)
        }
      }
      let failure = await #expect(throws: WorkspaceError.self) {
        _ = try await h.client.request(ThreadImport.self, params, options: options)
      }
      #expect(failure?.details?["reason"]?.stringValue == "native_session_busy")
      try #require(h.coordinator.database.listThreads().isEmpty)
    }
    if connection.kind == .codex {
      let server = CodexAppServer(
        options: .init(
          executablePath: connection.target, environment: environment, clientVersion: "test"))
      do {
        try await server.ensureStarted()
        _ = try await server.request(
          "thread/resume", CodexProtocol.threadResumeParams(threadId: session, cwd: nil))
        try await checkBusy()
      } catch {
        await server.close()
        throw error
      }
      await server.close()
    } else {
      let writer = ClaudeSession(
        options: .init(
          executablePath: connection.target, environment: environment, workingDirectory: cwd,
          sessionId: session, resume: true, clientVersion: "test"))
      do {
        try await writer.start()
        try await checkBusy()
      } catch {
        await writer.close()
        throw error
      }
      await writer.close()
    }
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
