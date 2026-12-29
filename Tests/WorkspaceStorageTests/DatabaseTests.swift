import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceStorage

private func connection(_ id: String, kind: ConnectionKind = .codex) -> Connection {
  Connection(id: id, kind: kind, label: id, target: "/usr/local/bin/codex")
}

private func thread(
  _ id: String, _ connectionId: String, native: String, scope: String = "acct"
) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: connectionId, nativeThreadId: native, nativeScope: scope,
    title: "ConversationThread \(id)", context: "/tmp/project")
}

@Suite struct DatabaseTests {
  @Test func appliesTheBundledMigrationsOnce() throws {
    let db = try WorkspaceDatabase.temporary()
    let expectedMigrations = [
      "0001_init", "0002_changes", "0003_hub", "0004_organisation", "0005_relay", "0006_usage",
      "0007_connection_usage", "0008_thread_delete", "0009_thread_runtime_choice", "0010_owned_rows",
      "0011_environments", "0012_app_folders", "0013_view_settings",
      "0014_connection_commands", "0015_density", "0016_turn_open_work", "0017_agent_protocol",
      "0018_background_tasks", "0019_deployments",
    ]
    #expect(try db.appliedMigrations() == expectedMigrations)
    // Reopening the same database applies nothing further and keeps the data.
    _ = try db.insertConnection(connection("c1"))
    try db.close()
    let again = try WorkspaceDatabase(endpoint: db.endpoint, binDir: db.endpoint.binDir!)
    #expect(try again.appliedMigrations() == expectedMigrations)
    #expect(try again.connection(id: "c1")?.label == "c1")
    try again.close()
  }

  @Test func standaloneRemovalPreservesHistoryAndRefusesBusyOrManagedConnections() throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let profile = Connection(
      id: "standalone", kind: .agentProtocol, label: "Local fixture", target: "http://127.0.0.1:8000",
      b4Mode: .attachedLocal, nativeScope: "fixture", peerProfile: .b4, agentId: "/chat#agent",
      authMode: ConnectionAuthMode.none)
    _ = try db.insertConnection(profile)
    let retired = try db.retireConnection(.init(connectionId: profile.id, profileRevision: 0))
    #expect(!retired.0.enabled && retired.1.isEmpty)
    #expect(try db.connection(id: profile.id) == retired.0)
    var managed = connection("managed", kind: .b4)
    managed.b4Mode = .managedLocal
    _ = try db.insertConnection(managed)
    #expect(throws: WorkspaceError.self) {
      try db.retireConnection(.init(connectionId: "managed", profileRevision: 0))
    }
    _ = try db.insertConnection(connection("busy"))
    var archived = thread("t", "busy", native: "native")
    archived.archived = true
    _ = try db.insertThread(archived)
    _ = try db.insertTurn(Turn(id: "u", threadId: "t", operationId: "op"))
    #expect(throws: WorkspaceError.self) {
      try db.retireConnection(.init(connectionId: "busy", profileRevision: 0))
    }
    #expect(try db.listConnections().map(\.id).sorted() == ["busy", "managed"])
  }

  @Test func allowsSameNativeIdUnderDifferentConnections() throws {
    let db = try WorkspaceDatabase.temporary()
    _ = try db.insertConnection(connection("c1"))
    _ = try db.insertConnection(connection("c2"))
    _ = try db.insertThread(thread("t1", "c1", native: "thr_1"))
    _ = try db.insertThread(thread("t2", "c2", native: "thr_1"))
    #expect(try db.listThreads(ThreadFilter(includeArchived: true)).count == 2)
  }

  @Test func rejectsDuplicateNativeIdWithinConnectionAndScope() throws {
    let db = try WorkspaceDatabase.temporary()
    _ = try db.insertConnection(connection("c1"))
    _ = try db.insertThread(thread("t1", "c1", native: "thr_1"))
    #expect(throws: (any Error).self) { try db.insertThread(thread("t2", "c1", native: "thr_1")) }
    _ = try db.insertThread(thread("t3", "c1", native: "thr_1", scope: "other-account"))
  }

  @Test func rejectsThreadForUnknownConnection() throws {
    let db = try WorkspaceDatabase.temporary()
    #expect(throws: (any Error).self) { try db.insertThread(thread("t1", "missing", native: "thr_1")) }
  }

  @Test func listsPinnedFirstFiltersArchivedAndSearchesTitles() throws {
    let db = try WorkspaceDatabase.temporary()
    _ = try db.insertConnection(connection("c1"))
    _ = try db.insertThread(thread("a", "c1", native: "1"))
    _ = try db.insertThread(thread("b", "c1", native: "2"))
    _ = try db.insertThread(thread("c", "c1", native: "3"))
    _ = try db.updateThread(id: "b") { $0.title = "Release notes" }
    _ = try db.updateThread(id: "c") { $0.pinned = true }
    _ = try db.updateThread(id: "a") { $0.archived = true }
    #expect(try db.listThreads().map(\.id) == ["c", "b"])
    #expect(Set(try db.listThreads(ThreadFilter(includeArchived: true)).map(\.id)) == ["a", "b", "c"])
    #expect(try db.listThreads(ThreadFilter(includeArchived: true)).first?.id == "c")
    #expect(try db.listThreads(ThreadFilter(query: "release")).map(\.id) == ["b"])
    #expect(try db.listThreads(ThreadFilter(query: "%")).isEmpty)
  }

  @Test func savesDraftsWithoutTouchingThreads() throws {
    let db = try WorkspaceDatabase.temporary()
    _ = try db.insertConnection(connection("c1"))
    _ = try db.insertThread(thread("t1", "c1", native: "thr_1"))
    _ = try db.saveDraft(threadId: "t1", text: "unsent")
    #expect(try db.draft(threadId: "t1")?.text == "unsent")
    _ = try db.saveDraft(threadId: "t1", text: "edited")
    #expect(try db.draft(threadId: "t1")?.text == "edited")
    #expect(try db.draft(threadId: "nope") == nil)
    #expect(throws: (any Error).self) { try db.saveDraft(threadId: "missing", text: "x") }
  }

  @Test func transitionsRuntimeRequestsOnceAndExpiresOlderGenerations() throws {
    let db = try WorkspaceDatabase.temporary()
    _ = try db.insertConnection(connection("c1"))
    _ = try db.insertThread(thread("t1", "c1", native: "thr_1"))
    let request = try db.insertRuntimeRequest(
      RuntimeRequest(
        id: "r1", nativeRequestId: "n1", threadId: "t1", adapterGeneration: 1, kind: .commandApproval,
        payload: ["command": "ls"]))
    #expect(request.payload["command"]?.stringValue == "ls")
    #expect(try db.transitionRuntimeRequest(id: "r1", to: .resolved) == true)
    #expect(try db.transitionRuntimeRequest(id: "r1", to: .resolved) == false)
    _ = try db.insertRuntimeRequest(
      RuntimeRequest(
        id: "r2", nativeRequestId: "n2", threadId: "t1", adapterGeneration: 1, kind: .userQuestion,
        payload: [:]))
    #expect(try db.expireRuntimeRequests(threadId: "t1", olderThanGeneration: 2) == 1)
    #expect(try db.pendingRuntimeRequests(threadId: "t1").isEmpty)
  }

  @Test func storesCapabilitiesAndTurnsAsTypedRecords() throws {
    let db = try WorkspaceDatabase.temporary()
    var c = connection("c1", kind: .claude)
    c.capabilities[.streaming] = .supported
    _ = try db.insertConnection(c)
    #expect(try db.connection(id: "c1")?.capabilities[.streaming] == .supported)
    _ = try db.insertThread(thread("t1", "c1", native: "s1"))
    _ = try db.insertTurn(Turn(id: "u1", threadId: "t1", operationId: "op1"))
    #expect(try db.turn(operationId: "op1")?.status == .submitting)
    #expect(try db.unresolvedTurns().count == 1)
    _ = try db.updateTurn(id: "u1") {
      $0.status = .terminal
      $0.outcome = .completed
    }
    #expect(try db.unresolvedTurns().isEmpty)
  }

  @Test func localServersRoundTripUpdateAndUniqueName() throws {
    let db = try WorkspaceDatabase.temporary()
    let route = LocalServerRoute(id: "/chat", kind: "agent", entryFile: "src/app/chat/index.ts")
    let server = try db.insertLocalServer(
      LocalServer(
        id: "s1", name: "research", projectPath: "/p", nodePath: "/n", cliPath: "/p/cli.js",
        launchMode: .source, requestedPort: 3101, routes: [route]))
    #expect(try db.localServer(name: "research") == server)
    #expect(try db.localServer(projectPath: "/p")?.routes == [route])
    let updated = try db.updateLocalServer(id: "s1") {
      $0.pid = 42
      $0.health = .ready
    }
    #expect(updated?.pid == 42)
    #expect(try db.localServer(id: "s1")?.health == .ready)
    #expect(updated!.updatedAt >= server.updatedAt)
    #expect(throws: (any Error).self) {
      try db.insertLocalServer(
        LocalServer(
          id: "s2", name: "research", projectPath: "/q", nodePath: "/n", cliPath: "/q/cli.js",
          launchMode: .source))
    }
    _ = try db.insertConnection(
      Connection(
        id: "c1", kind: .b4, label: "chat", target: "http://127.0.0.1:3101", routeKey: "/chat#agent",
        b4Mode: .managedLocal, localServerId: "s1"))
    #expect(try db.connections(localServerId: "s1").map(\.id) == ["c1"])
    try db.close()
  }
}
