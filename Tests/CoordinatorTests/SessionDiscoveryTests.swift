import Foundation
import NIOTransport
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

@Suite(.serialized) struct SessionDiscoveryTests {
  @Test(arguments: [ConnectionKind.codex, .claude])
  func browsingNeverAdoptsAndOwnershipTracksTheCurrentThread(_ kind: ConnectionKind) async throws {
    let slow = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: slow) }
    // The fake Codex starts two processes for a preview, which can pass the ordinary three seconds on a busy Mac.
    let h = try await Harness.start(extraEnvironment: [
      "FAKE_CLAUDE_SLOW_AUTH_FILE": slow.path, "B4APP_CODEX_PREVIEW_TIMEOUT": "60",
    ])
    do {
      let c = try await (kind == .codex ? h.addCodex() : h.addClaude())
      let db = h.coordinator.database
      let id = "external_1"
      try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
      let cwd = SessionService.canonicalDirectory(h.workDir)
      if kind == .claude {
        let dir = URL(fileURLWithPath: h.workDir).deletingLastPathComponent().appendingPathComponent(
          "claude-environments/project")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let row: JSONValue = [
          "type": "user", "uuid": "u1", "sessionId": .string(id), "cwd": .string(cwd),
          "message": ["role": "user", "content": "SECRET_SENTINEL"],
        ]
        try (JSONCoding.encoder.encode(row) + Data([10])).write(to: dir.appendingPathComponent(id + ".jsonl"))
      }
      let op = UUID().uuidString
      func browse() async throws -> SessionCandidate {
        let page = try await h.client.request(
          ThreadDiscover.self, .init(connectionId: c.id), options: .init(operationId: op))
        #expect(page.connectionId == c.id)
        #expect(page.profileRevision == c.profileRevision)
        #expect(page.items.map(\.nativeSessionId) == [id])
        #expect(
          !String(decoding: try JSONCoding.encoder.encode(page), as: UTF8.self).contains("SECRET_SENTINEL"))
        return try #require(page.items.first)
      }
      let before = try db.changes(after: 0).last?.seq ?? 0
      let row = try await browse()
      #expect(row.state == .candidate)
      #expect(row.workingDirectory == cwd)
      let preview = ThreadPreview.Params(
        connectionId: c.id, nativeSessionId: id, workingDirectory: cwd,
        expectedAccountId: h.coordinator.scope.account.id, expectedProfileRevision: c.profileRevision,
        expectedNativeScope: try #require(c.nativeScope))
      // Two successful scope probes can take longer than four seconds together.
      if kind == .claude { try Data().write(to: slow) }
      // The client waits longer than the preview may take, so its own limit never ends the read first.
      let result = try await h.client.request(
        ThreadPreview.self, preview, options: .init(timeout: .seconds(70)))
      if kind == .claude { try FileManager.default.removeItem(at: slow) }
      #expect(
        result
          == (kind == .codex
            ? PreviewText.pair("earlier question", "earlier answer")
            : PreviewText.pair("SECRET_SENTINEL", nil)))
      await #expect(throws: WorkspaceError.self) {
        try await h.client.request(ThreadPreview.self, preview, options: .init(operationId: op))
      }
      let wrong = ThreadPreview.Params(
        connectionId: c.id, nativeSessionId: id, workingDirectory: cwd, expectedAccountId: "wrong",
        expectedProfileRevision: c.profileRevision, expectedNativeScope: try #require(c.nativeScope))
      await #expect(throws: WorkspaceError.self) { try await h.client.request(ThreadPreview.self, wrong) }

      #expect(try db.listThreads().isEmpty)
      #expect(try db.listEnvironments().isEmpty)
      #expect(try db.changes(after: before).isEmpty)
      let thread = try await h.client.request(
        ThreadImport.self, .init(connectionId: c.id, nativeSessionId: id, workingDirectory: cwd),
        options: .init(operationId: op)
      ).thread
      await #expect(throws: WorkspaceError.self) { try await h.client.request(ThreadPreview.self, preview) }
      let listed = try #require(try db.listThreads().first)
      #expect(thread.activity == listed.activity)
      #expect(listed.activity?.latestTurnId == nil)
      #expect(listed.activity?.hasMessagesWithoutTurn == true)
      let owned = try await browse()
      #expect(owned.state == .owned && owned.ownerThreadId == thread.id)
      _ = try db.updateThread(id: thread.id) { $0.archived = true }
      #expect(try await browse().state == .archivedOwner)
      _ = try db.markThreadDeleted(id: thread.id, at: Timestamp.now())
      let deleted = try await browse()
      #expect(deleted.state == .deletedOwner && deleted.ownerThreadId == nil)
    } catch {
      await h.stop()
      throw error
    }
    await h.stop()
  }

  @Test func discoveryScreensNativeTitlesBeforeReplying() async throws {
    let h = try await Harness.start(extraEnvironment: ["FAKE_CODEX_DISCOVERY": "titles"])
    do {
      let c = try await h.addCodex()
      let page = try await h.client.request(ThreadDiscover.self, .init(connectionId: c.id))
      #expect(page.items.count == 2)
      #expect(page.items.compactMap(\.name) == ["Project"])
      let wire = try JSONCoding.encoder.encode(page)
      #expect(!String(decoding: wire, as: UTF8.self).contains("SECRET_SENTINEL"))
    } catch {
      await h.stop()
      throw error
    }
    await h.stop()
  }

  @Test func knownWriterSurvivesPreviewShutdownTimeout() async throws {
    // The limit starts just after the adapter is made. The fake says "active" 6 s later, however long it took to
    // start, and closing it then takes 10 s unless the limit cuts it short. So the starts have 6 s, the refusal is
    // known 4 s before the limit, and the limit comes 6 s before the close would end by itself.
    let limit = 10.0
    let h = try await Harness.start(
      extraEnvironment: ["B4APP_CODEX_PREVIEW_TIMEOUT": "\(limit)", "B4APP_CODEX_SHUTDOWN_GRACE": "10"],
      adapterFactory: { connection, environment, version, secrets in
        var environment = environment
        environment["FAKE_CODEX_SLOW_BUSY"] = "\(Date().timeIntervalSince1970 + limit - 4)"
        return try SessionService.defaultAdapterFactory(connection, environment, version, secrets)
      })
    do {
      let c = try await h.addCodex()
      try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
      let params = ThreadPreview.Params(
        connectionId: c.id, nativeSessionId: "external_1",
        workingDirectory: SessionService.canonicalDirectory(h.workDir),
        expectedAccountId: h.coordinator.scope.account.id, expectedProfileRevision: c.profileRevision,
        expectedNativeScope: try #require(c.nativeScope))
      let asked = ContinuousClock.now
      let error = await #expect(throws: WorkspaceError.self) {
        try await h.client.request(ThreadPreview.self, params, options: .init(timeout: .seconds(30)))
      }
      #expect(error?.details?["reason"] == "native_session_busy")
      // An earlier end means the close was over before the limit, which then cut nothing short.
      #expect(ContinuousClock.now - asked >= .seconds(limit))
    } catch {
      await h.stop()
      throw error
    }
    await h.stop()
  }

  /// The fake Claude answers an account check with an email it reads from a file, here a pipe nobody writes to, so
  /// its preview is still being read when the owner has moved on. Left alone it would end only at its time limit.
  @Test(arguments: ["preview", "list"])
  func movingOnStopsThePreviewBeingRead(_ next: String) async throws {
    let email = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: email) }
    try Data("owner@example.com".utf8).write(to: email)
    // Codex's ordinary 3 s can go by on a busy Mac while its fake only starts.
    let h = try await Harness.start(extraEnvironment: [
      "FAKE_CLAUDE_EMAIL_FILE": email.path, "B4APP_CODEX_PREVIEW_TIMEOUT": "60",
    ])
    let side = try await UnixSocketTransport.client(path: h.coordinator.paths.socketPath)
    do {
      let (claude, codex) = (try await h.addClaude(), try await h.addCodex())
      try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
      let cwd = SessionService.canonicalDirectory(h.workDir)
      let id = "external_1"
      let dir = URL(fileURLWithPath: h.workDir).deletingLastPathComponent()
        .appendingPathComponent("claude-environments/project")
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let row: JSONValue = [
        "type": "user", "uuid": "u1", "sessionId": .string(id), "cwd": .string(cwd),
        "message": ["role": "user", "content": "Left behind"],
      ]
      try (JSONCoding.encoder.encode(row) + Data([10])).write(to: dir.appendingPathComponent(id + ".jsonl"))
      let account = h.coordinator.scope.account.id
      func preview(_ c: Connection, with client: WorkspaceClient) async throws -> ThreadPreview.Result {
        try await client.request(
          ThreadPreview.self,
          .init(
            connectionId: c.id, nativeSessionId: id, workingDirectory: cwd, expectedAccountId: account,
            expectedProfileRevision: c.profileRevision, expectedNativeScope: try #require(c.nativeScope)),
          options: .init(timeout: .seconds(90)))
      }
      let sessions = h.coordinator.scope.sessions
      try FileManager.default.removeItem(at: email)
      try #require(mkfifo(email.path, 0o600) == 0)
      let began = ContinuousClock.now
      let left = Task { (try await preview(claude, with: side), ContinuousClock.now) }
      let deadline = began + .seconds(10)
      while await sessions.preview == nil {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
      }
      // One that is refused stops nothing.
      var changed = codex
      changed.profileRevision += 1
      await #expect(throws: SessionPreviewBudget.changed) { try await preview(changed, with: h.client) }
      // A stop is not waited for: it would have ended the read by now.
      try await Task.sleep(for: .milliseconds(500))
      #expect(await sessions.preview != nil)
      let busy = await #expect(throws: WorkspaceError.self) {
        if next == "preview" {
          _ = try await preview(codex, with: h.client)
        } else {
          _ = try await h.client.request(ThreadDiscover.self, .init(connectionId: claude.id))
        }
      }
      #expect(busy?.details?["reason"] == (next == "preview" ? "preview_busy" : "discovery_busy"))
      let (result, ended) = try await left.value
      #expect(result == .unavailable)
      // Its own time limit ends it with the same result, but no sooner than this.
      #expect(ended - began < SessionPreviewBudget.timeout(for: .claude))
      try FileManager.default.removeItem(at: email)
      try Data("owner@example.com".utf8).write(to: email)
      // Asked again, as the sheet does.
      if next == "preview" {
        #expect(
          try await preview(codex, with: h.client) == PreviewText.pair("earlier question", "earlier answer"))
      } else {
        let page = try await h.client.request(ThreadDiscover.self, .init(connectionId: claude.id))
        #expect(page.items.map(\.nativeSessionId) == [id])
      }
    } catch {
      await side.close()
      await h.stop()
      throw error
    }
    await side.close()
    await h.stop()
  }

  @Test(arguments: ["logout", "profile", "cancel"])
  func inFlightDiscoveryIsIsolated(_ action: String) async throws {
    let marker = NSTemporaryDirectory() + UUID().uuidString
    defer { try? FileManager.default.removeItem(atPath: marker) }
    let h = try await Harness.start(extraEnvironment: [
      "FAKE_CODEX_DISCOVERY": "pause", "FAKE_CODEX_SCAN_MARKER": marker,
    ])
    let c = try await h.addCodex()
    let scope = h.coordinator.scope
    let side = try await UnixSocketTransport.client(path: h.coordinator.paths.socketPath)
    do {
      let scan = Task { try await side.request(ThreadDiscover.self, .init(connectionId: c.id)) }
      let deadline = ContinuousClock.now + .seconds(8)
      while !FileManager.default.fileExists(atPath: marker) {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(25))
      }
      #expect(try await h.client.request(SystemPing.self, EmptyParams()).pong)
      let busy = await #expect(throws: WorkspaceError.self) {
        try await h.client.request(ThreadDiscover.self, .init(connectionId: c.id))
      }
      #expect(busy?.details?["reason"] == "discovery_busy")
      switch action {
      case "logout": scope.refuseNewWork()
      case "profile": _ = try scope.database.updateConnection(id: c.id) { $0.profileRevision += 1 }
      default: await scope.sessions.shutdown()
      }
      try FileManager.default.removeItem(atPath: marker)
      let error = await #expect(throws: WorkspaceError.self) { try await scan.value }
      #expect(error?.code == (action == "profile" ? .identityChanged : .signedOut))
      #expect(await scope.sessions.scans.isEmpty)
    } catch {
      await side.close()
      await h.stop()
      throw error
    }
    await side.close()
    await h.stop()
  }

  @Test func missingFolderAndDisabledConnection() async throws {
    let h = try await Harness.start(extraEnvironment: [
      "FAKE_CODEX_CWD": NSTemporaryDirectory() + UUID().uuidString
    ])
    let c = try await h.addCodex()
    let page = try await h.client.request(ThreadDiscover.self, .init(connectionId: c.id))
    #expect(page.items.first?.state == .missingFolder)
    _ = try h.coordinator.database.updateConnection(id: c.id) { $0.status = .incompatible }
    let incompatible = await #expect(throws: WorkspaceError.self) {
      try await h.client.request(ThreadDiscover.self, .init(connectionId: c.id))
    }
    #expect(incompatible?.code == .incompatibleVersion)
    _ = try h.coordinator.database.updateConnection(id: c.id) {
      $0.enabled = false; $0.status = .ready
    }
    let failure = await #expect(throws: WorkspaceError.self) {
      try await h.client.request(ThreadDiscover.self, .init(connectionId: c.id))
    }
    #expect(failure?.code == .authRequired)
    await h.stop()
  }
}
