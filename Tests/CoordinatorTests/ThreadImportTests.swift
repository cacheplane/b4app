import Foundation
import NIOTransport
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

/// `thread.import`: a session the runtime already has becomes a thread read from its history alone,
/// with no rows cached before it.
@Suite(.serialized) struct ThreadImportTests {
  private func importing(
    _ h: Harness, _ connection: Connection, session: String, directory: String? = nil
  ) async throws -> ConversationThread {
    try await h.client.request(
      ThreadImport.self,
      ThreadImport.Params(
        connectionId: connection.id, nativeSessionId: session, workingDirectory: directory ?? h.workDir),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
    ).thread
  }

  @Test func anExistingSessionBecomesAThreadWithItsHistory() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
    let thread = try await importing(h, codex, session: "thr_elsewhere")
    #expect(thread.nativeThreadId == "thr_elsewhere")
    #expect(thread.connectionId == codex.id)
    #expect(thread.context == h.workDir)
    #expect(thread.title == "Resumed thread")
    let read = try await h.read(thread)
    #expect(read.thread.continuity == .available)
    let texts = read.items.compactMap {
      $0.payload["text"]?.stringValue ?? $0.payload["content"]?.arrayValue?.first?["text"]?.stringValue
    }
    #expect(texts == ["earlier question", "earlier answer"])
    // The imported thread takes a new message like any other.
    let turn = try await h.send(thread, "and now")
    #expect(turn.threadId == thread.id)
    await h.stop()
  }

  @Test func aSessionImportedTwiceIsRefusedTheSecondTime() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
    let first = try await importing(h, codex, session: "thr_twice")
    do {
      _ = try await importing(h, codex, session: "thr_twice")
      Issue.record("a session already imported must be refused")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
      #expect(error.details?["threadId"]?.stringValue == first.id)
    }
    #expect(try h.coordinator.database.listThreads().count == 1)
    await h.stop()
  }

  /// A deleted thread keeps its row, so its session is refused plainly rather than by the database.
  @Test func theSessionOfADeletedThreadIsRefused() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
    let first = try await importing(h, codex, session: "thr_deleted")
    _ = try h.coordinator.database.updateThread(id: first.id) { $0.userDeletedAt = Timestamp.now() }
    do {
      _ = try await importing(h, codex, session: "thr_deleted")
      Issue.record("the session of a deleted thread must be refused")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
      #expect(error.details?["threadId"]?.stringValue == first.id)
      #expect(error.message.contains("deleted"))
    }
    await h.stop()
  }

  @Test func aSessionTheRuntimeDoesNotHaveMakesNoThread() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
    do {
      _ = try await importing(h, codex, session: "thr_missing")
      Issue.record("a missing session must be refused")
    } catch let error as WorkspaceError {
      #expect(error.code == .nativeSessionMissing)
    }
    do {
      _ = try await importing(h, codex, session: "thr_any", directory: h.workDir + "/never-made")
      Issue.record("the folder must exist")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
    }
    #expect(try h.coordinator.database.listThreads().isEmpty)
    await h.stop()
  }

  private func reconcile(_ h: Harness, _ thread: ConversationThread) async throws -> ThreadRead.Result {
    try await h.client.request(
      ThreadReconcile.self, .init(threadId: thread.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
  }

  /// The fake CLI keeps each transcript in a per-project folder, just like the real reader expects.
  private func transcript(_ h: Harness, id: String, answer: String = "second") throws -> URL {
    let directory = SessionService.canonicalDirectory(h.workDir)
    let project = "-" + directory.dropFirst().replacingOccurrences(of: "/", with: "-")
    let root = URL(fileURLWithPath: h.workDir).deletingLastPathComponent()
      .appendingPathComponent("claude-environments").appendingPathComponent(project)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("\(id).jsonl")
    let rows: [[String: Any]] = [
      [
        "sessionId": id, "cwd": directory, "type": "user", "uuid": "u1",
        "message": ["role": "user", "content": "first"],
      ],
      [
        "sessionId": id, "cwd": directory, "type": "assistant", "uuid": "a1",
        "message": ["role": "assistant", "id": "msg1", "content": [["type": "text", "text": answer]]],
      ],
    ]
    try rows.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
      .joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    return file
  }

  @Test func reviewedSelectionRechecksTheSourceOnEveryAttempt() async throws {
    let h = try await Harness.start()
    do {
      let connection = try await h.addClaude()
      let db = h.coordinator.database
      let id = UUID().uuidString.lowercased()
      let file = try transcript(h, id: id)
      let original = try Data(contentsOf: file)
      let page = try await h.client.request(ThreadDiscover.self, .init(connectionId: connection.id))
      let row = try #require(page.items.first)
      try #require(row.state == .candidate && row.nativeSessionId == id)
      let cwd = try #require(row.workingDirectory)
      let params = ThreadImport.Params(
        connectionId: connection.id, nativeSessionId: id,
        workingDirectory: cwd, expectedAccountId: h.coordinator.scope.account.id,
        expectedProfileRevision: page.profileRevision, expectedNativeScope: connection.nativeScope)
      let options = RequestOptions(operationId: UUID().uuidString)
      let before = try db.changes(after: 0).last?.seq ?? 0
      func refused() async throws -> WorkspaceError? {
        let failure = await #expect(throws: WorkspaceError.self) {
          try await h.client.request(ThreadImport.self, params, options: options)
        }
        #expect(try db.listThreads().isEmpty)
        #expect(try db.listEnvironments().isEmpty)
        #expect(try db.changes(after: before).isEmpty)
        return failure
      }

      // Moving the original directory aside and installing a symlink at the
      // same path cannot silently change the environment the user reviewed.
      let originalDirectory = cwd + "-original"
      try FileManager.default.moveItem(atPath: cwd, toPath: originalDirectory)
      try FileManager.default.createSymbolicLink(atPath: cwd, withDestinationPath: originalDirectory)
      #expect(try await refused()?.details?["reason"] == "native_project_mismatch")
      try FileManager.default.removeItem(atPath: cwd)
      try FileManager.default.moveItem(atPath: originalDirectory, toPath: cwd)

      let pid = ProcessInfo.processInfo.processIdentifier
      let registrations = URL(fileURLWithPath: h.workDir).deletingLastPathComponent().appendingPathComponent(
        "sessions")
      try FileManager.default.createDirectory(at: registrations, withIntermediateDirectories: true)
      let writer = registrations.appendingPathComponent(String(pid) + ".json")
      try JSONSerialization.data(withJSONObject: ["pid": pid, "sessionId": id]).write(to: writer)
      #expect(try await refused()?.details?["reason"] == "native_session_busy")
      try FileManager.default.removeItem(at: writer)
      try FileManager.default.removeItem(at: file)
      #expect(try await refused()?.code == .nativeSessionMissing)
      var other = try #require(
        try JSONSerialization.jsonObject(with: original.prefix { $0 != 10 }) as? [String: Any])
      other["cwd"] = "/"
      try JSONSerialization.data(withJSONObject: other).write(to: file)
      _ = try await refused()
      try (original + Data([10, 123])).write(to: file)
      _ = try await refused()
      try original.write(to: file)
      let imported = try await h.client.request(ThreadImport.self, params, options: options)
      #expect(imported.thread.nativeThreadId == id)
      #expect(try db.listThreads().count == 1)
    } catch {
      await h.stop()
      throw error
    }
    await h.stop()
  }

  @Test func rejectedSecondRowRollsBackTheWholeImportAndCanBeRetried() async throws {
    let h = try await Harness.start()
    let c = try await h.addClaude()
    let db = h.coordinator.database
    let id = UUID().uuidString.lowercased()
    // JSON accepts a NUL, PostgreSQL jsonb rejects it. The first display item is valid.
    _ = try transcript(h, id: id, answer: "bad\u{0}output")
    let before = try db.changes(after: 0).last?.seq ?? 0
    let rejected = await #expect(throws: WorkspaceError.self) { _ = try await importing(h, c, session: id) }
    #expect(rejected?.code == .protocolInvalid)
    #expect(rejected?.message.contains("PostgreSQL") == false)
    #expect(try db.listThreads().isEmpty)
    #expect(try db.listEnvironments().isEmpty)
    let leaked = try db.changes(after: before).filter {
      ["threads", "displayItems", "environments", "environmentFolders"].contains($0.table)
    }
    #expect(leaked.isEmpty)
    _ = try transcript(h, id: id)
    let t = try await importing(h, c, session: id)
    #expect(t.environmentId != nil)
    let read = try await h.read(t)
    #expect(read.turns.isEmpty)
    #expect(read.items.map(\.role) == [.user, .assistant])
    let outbound = try db.changes(after: before).compactMap(SyncFilter.outbound)
    #expect(outbound.filter { $0.table == "displayItems" && $0.op == "insert" }.count == 2)
    #expect(!outbound.contains { $0.table == "settings" || $0.table == "turns" })
    await h.stop()
  }

  @Test func recoveryBeforeFirstSendSurvivesRestartAndPreservesLastGoodHistory() async throws {
    let h = try await Harness.start()
    let c = try await h.addClaude()
    let id = UUID().uuidString.lowercased()
    let file = try transcript(h, id: id)
    let t = try await importing(h, c, session: id)
    let original = try await h.read(t)
    let paths = h.coordinator.paths
    await h.stop()
    let next = try await Harness.start(paths: paths)
    let reopened = try await reconcile(next, t)
    #expect(reopened.items.map(\.id) == original.items.map(\.id))
    _ = try next.coordinator.database.deleteDisplayItems(threadId: t.id)
    let restored = try await next.read(t)
    #expect(restored.items.map(\.role) == [.user, .assistant])
    #expect(restored.turns.isEmpty)
    for _ in 0..<2 {
      let refreshed = try await reconcile(next, t)
      #expect(refreshed.items.map(\.id) == restored.items.map(\.id))
    }
    // A concurrent truncate can end on a valid line boundary and still lose the last answer.
    let prefix = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")[0]
    try String(prefix).write(to: file, atomically: true, encoding: .utf8)
    await #expect(throws: WorkspaceError.self) { _ = try await reconcile(next, t) }
    #expect(try await next.read(t).items == restored.items)
    try "{incomplete".write(to: file, atomically: true, encoding: .utf8)
    await #expect(throws: WorkspaceError.self) { _ = try await reconcile(next, t) }
    let cached = try await next.read(t)
    #expect(cached.items.count == 2)
    #expect(cached.thread.continuity == .available)
    try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("gone"))
    let missing = try await reconcile(next, t)
    #expect(missing.thread.continuity == .missing)
    #expect(missing.items == cached.items)
    let failure = await #expect(throws: WorkspaceError.self) { _ = try await next.send(t, "must stay local") }
    #expect(failure?.code == .nativeSessionMissing)
    #expect(try next.coordinator.database.turns(threadId: t.id).isEmpty)
    await next.stop()
  }

  @Test func longHistorySurvivesPagingAndAnIdenticalRefreshWithoutNewChanges() async throws {
    let h = try await Harness.start()
    let c = try await h.addCodex()
    let count = 1201
    let thread = try await importing(h, c, session: "thr_count_\(count)")
    let read = try await h.read(thread)
    #expect(read.items.compactMap(\.nativeItemId) == (0..<count).map { "msg_\($0)" })
    #expect(read.items.map(\.sequence) == Array(0..<count))
    #expect(read.turns.isEmpty)
    let db = h.coordinator.database
    let seq = try db.changes(after: 0).last?.seq ?? 0
    let checked = try await reconcile(h, thread)
    #expect(checked.items.map(\.id) == read.items.map(\.id))
    #expect(try !db.changes(after: seq).contains { $0.table == "displayItems" })
    await h.stop()
  }

  @Test func initialReadsReleaseTheirWriterOnFailureAndSuccess() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let h = try await Harness.start(extraEnvironment: ["FAKE_CODEX_PIDFILE": file.path])
    let c = try await h.addCodex()
    await #expect(throws: WorkspaceError.self) { _ = try await importing(h, c, session: "thr_loop") }
    let failed = try #require(Int32(String(contentsOf: file, encoding: .utf8)))
    #expect(kill(failed, 0) != 0)
    _ = try await importing(h, c, session: "thr_release")
    let success = try #require(Int32(String(contentsOf: file, encoding: .utf8)))
    #expect(kill(success, 0) != 0)
    await h.stop()
  }

  @Test func wrongFolderActiveSessionAndUnverifiedScopeMakeNoThread() async throws {
    let h = try await Harness.start()
    let c = try await h.addCodex()
    let wrong = h.workDir + "/other"
    try FileManager.default.createDirectory(atPath: wrong, withIntermediateDirectories: true)
    for (id, path) in [
      ("thr_active", h.workDir), ("thr_other", wrong), ("../bad", h.workDir), ("relative", "."),
    ] {
      await #expect(throws: WorkspaceError.self) {
        _ = try await importing(h, c, session: id, directory: path)
      }
    }
    _ = try h.coordinator.database.updateConnection(id: c.id) { $0.nativeScope = nil }
    let missing = await #expect(throws: WorkspaceError.self) {
      _ = try await importing(h, c, session: "thr_unknown")
    }
    #expect(missing?.code == .authRequired)
    _ = try h.coordinator.database.updateConnection(id: c.id) { $0.nativeScope = "changed@example.com" }
    let changed = await #expect(throws: WorkspaceError.self) {
      _ = try await importing(h, c, session: "thr_changed")
    }
    #expect(changed?.code == .identityChanged)
    #expect(try h.coordinator.database.listThreads().isEmpty)
    await h.stop()
  }

  @Test func overlappingClientsLearnTheSameOwner() async throws {
    let h = try await Harness.start()
    let c = try await h.addCodex()
    let second = try await UnixSocketTransport.client(path: h.coordinator.paths.socketPath)
    let other = Harness(coordinator: h.coordinator, client: second, workDir: h.workDir, events: h.events)
    @Sendable func attempt(_ client: Harness) async throws -> (Bool, String?) {
      do { return (true, try await importing(client, c, session: "thr_race").id) } catch let error
        as WorkspaceError
      {
        #expect(error.code == .protocolInvalid)
        return (false, error.details?["threadId"]?.stringValue)
      }
    }
    async let first = attempt(h)
    async let secondAttempt = attempt(other)
    let results = try await [first, secondAttempt]
    let threads = try h.coordinator.database.listThreads()
    #expect(threads.count == 1)
    #expect(results.filter { $0.0 }.count == 1)
    #expect(results.allSatisfy { $0.1 == threads.first?.id })
    await second.close()
    await h.stop()
  }

  @Test func aShortenedTranscriptCannotReopenAFinishedToolOrResyncUnchangedRows() async throws {
    let h = try await Harness.start()
    let c = try await h.addClaude()
    let id = UUID().uuidString.lowercased()
    let file = try transcript(h, id: id)
    func line(_ uuid: String, _ role: String, _ block: [String: Any]) throws -> String {
      let row: [String: Any] = [
        "sessionId": id, "cwd": SessionService.canonicalDirectory(h.workDir), "type": role,
        "uuid": uuid, "message": ["role": role, "content": [block]],
      ]
      return "\n" + String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
    }
    let prefix =
      try String(contentsOf: file, encoding: .utf8)
      + line(
        "call", "assistant",
        ["type": "tool_use", "id": "tool", "name": "Read", "input": [:] as [String: String]])
    let full =
      try prefix + line("result", "user", ["type": "tool_result", "tool_use_id": "tool", "content": "done"])
    try full.write(to: file, atomically: true, encoding: .utf8)
    let thread = try await importing(h, c, session: id)
    let db = h.coordinator.database
    let seq = try db.changes(after: 0).last?.seq ?? 0
    let read = try await reconcile(h, thread)
    #expect(read.items.last?.payload["output"]?.stringValue == "done")
    #expect(try !db.changes(after: seq).contains { $0.table == "displayItems" })
    try prefix.write(to: file, atomically: true, encoding: .utf8)
    let error = await #expect(throws: WorkspaceError.self) { _ = try await reconcile(h, thread) }
    #expect(error?.details?["reason"]?.stringValue == "incomplete_history")
    #expect(try await h.read(thread).items == read.items)
    await h.stop()
  }

  @Test func aRetryCannotClearAnUnresolvedRuntimeIdentityChange() async throws {
    let email = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try "owner@example.com".write(to: email, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: email) }
    let h = try await Harness.start(extraEnvironment: ["FAKE_CLAUDE_EMAIL_FILE": email.path])
    let c = try await h.addClaude()
    let id = UUID().uuidString.lowercased()
    _ = try transcript(h, id: id)
    let thread = try await importing(h, c, session: id)
    try "other@example.com".write(to: email, atomically: true, encoding: .utf8)
    #expect(try await reconcile(h, thread).thread.continuity == .identityChanged)
    let error = await #expect(throws: WorkspaceError.self) { _ = try await h.send(thread, "try again") }
    #expect(error?.code == .identityChanged)
    #expect(try h.coordinator.database.thread(id: thread.id)?.continuity == .identityChanged)
    #expect(try h.coordinator.database.turns(threadId: thread.id).isEmpty)
    try "owner@example.com".write(to: email, atomically: true, encoding: .utf8)
    #expect(try await reconcile(h, thread).thread.continuity == .available)
    await h.stop()
  }

  @Test func recoveryCannotSettleAnImportedTurnUnderADifferentIdentity() async throws {
    let h = try await Harness.start()
    let c = try await h.addCodex()
    let thread = try await importing(h, c, session: "thr_recovery")
    let db = h.coordinator.database
    // The fixture would report this turn completed. Once the account changes, a plain read
    // must not consult that other account to decide our unresolved turn's outcome.
    _ = try db.insertTurn(
      Turn(
        id: "unknown", threadId: thread.id, operationId: "op",
        nativeTurnId: "turn_h1", status: .reconciling, submission: .unknown))
    _ = try db.updateConnection(id: c.id) { $0.nativeScope = "different@example.com" }
    let read = try await h.read(thread)
    #expect(read.turns.first?.status == .reconciling)
    #expect(read.thread.continuity == .identityChanged)
    await h.stop()
  }

  @Test func ambiguousSourceAfterImportCannotBeDeletedByTheSweep() async throws {
    let h = try await Harness.start()
    let c = try await h.addClaude()
    let id = UUID().uuidString.lowercased()
    let file = try transcript(h, id: id)
    let thread = try await importing(h, c, session: id)
    let other = file.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("-other")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let copy = other.appendingPathComponent(file.lastPathComponent)
    try FileManager.default.copyItem(at: file, to: copy)
    _ = try h.coordinator.database.markThreadDeleted(id: thread.id, at: Timestamp.now())
    await h.coordinator.sessions.sweepThreadDeletes()
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(FileManager.default.fileExists(atPath: copy.path))
    await h.stop()
  }

  @Test func reviewedImportsCheckAccountAndProfileEvenOnReplay() async throws {
    let h = try await Harness.start()
    do {
      let c = try await h.addCodex()
      let account = h.coordinator.scope.account.id
      let db = h.coordinator.database
      let scope = try #require(c.nativeScope)
      try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
      let hello = try await h.client.ready()
      #expect(try JSONValue(encoding: hello)["guardedSessionImportVersion"] == 1)
      func send(
        _ op: String, user: String? = nil, title: String = "Original", revision: Int? = nil,
        omitScope: Bool = false
      ) async throws -> ResponseEnvelope {
        var fields: [String: JSONValue] = [
          "connectionId": .string(c.id), "nativeSessionId": "external_1",
          "workingDirectory": .string(h.workDir), "title": .string(title),
          "expectedAccountId": .string(user ?? account),
          "expectedProfileRevision": .number(Double(revision ?? c.profileRevision)),
        ]
        if !omitScope { fields["expectedNativeScope"] = .string(scope) }
        let request = CommandEnvelope(
          requestId: UUID().uuidString, method: Method.threadImport.rawValue, params: .object(fields),
          operationId: op)
        return try await h.coordinator.router.dispatch(line: JSONCoding.encoder.encode(request))
      }
      #expect(try await send("wrong-user", user: "unrelated").error?.code == .identityChanged)
      #expect(
        try await send("wrong-revision", revision: c.profileRevision + 1).error?.code == .identityChanged)
      #expect(try await send("partial", omitScope: true).error?.code == .protocolInvalid)
      #expect(try db.listThreads().isEmpty)
      let op = UUID().uuidString
      let accepted = try await send(op)
      try #require(accepted.ok)
      let id = try #require(db.listThreads().first?.id)
      _ = try db.updateThread(id: id) { $0.archived = true }
      let replay = try await send(op)
      #expect(replay.result?["thread"]?["id"] == .string(id))
      #expect(replay.result?["thread"]?["archived"] == true)
      #expect(try await send(op, user: "other").error?.code == .identityChanged)
      #expect(try await send(op, title: "Different").error?.code == .protocolInvalid)
      #expect(try await send("different").error?.details?["reason"] == "already_imported")
      _ = try db.markThreadDeleted(id: id, at: Timestamp.now())
      #expect(try await send(op).error?.details?["reason"] == "previously_deleted")
      _ = try db.updateConnection(id: c.id) { $0.profileRevision += 1 }
      #expect(try await send(op).error?.code == .identityChanged)
    } catch {
      await h.stop()
      throw error
    }
    await h.stop()
  }

  @Test func aStaleProfileCannotCommitAnImport() async throws {
    let h = try await Harness.start()
    let c = try await h.addCodex()
    let db = h.coordinator.database
    _ = try db.updateConnection(id: c.id) { $0.profileRevision += 1 }
    let thread = ConversationThread(
      id: "stale", connectionId: c.id, nativeThreadId: "native",
      nativeScope: try #require(c.nativeScope), context: h.workDir)
    let failure = #expect(throws: WorkspaceError.self) {
      _ = try db.commitImport(
        thread, connection: c, directory: SessionService.canonicalDirectory(h.workDir),
        groupByFolder: true,
        items: [
          SnapshotItem(nativeItemId: "one", role: "user", type: "userMessage", payload: ["text": "hello"])
        ])
    }
    #expect(failure?.code == .identityChanged)
    #expect(try db.listEnvironments().isEmpty)
    #expect(try db.importDirectory(threadId: thread.id) == nil)
    await h.stop()
  }
}
