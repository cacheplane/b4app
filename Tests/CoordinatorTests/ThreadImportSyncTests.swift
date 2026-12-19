import Foundation
import NIOTransport
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// Scripts/test-import-sync.py runs the Rust hub and Scripts/ImportPhone.swift in a
/// disposable iOS Simulator. The transcript is synthetic. Both sync clients are real.
struct ThreadImportSyncTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_IMPORT_TEST_DIR"] != nil))
  func importedHistoryReachesAPairedPhone() async throws {
    let env = ProcessInfo.processInfo.environment
    let root = URL(fileURLWithPath: try #require(env["B4APP_IMPORT_TEST_DIR"]))
    let url = try #require(env["B4APP_IMPORT_TEST_URL"])
    let hub = try HubURL.validate(url)
    try #require(HubURL.isLoopback(hub))
    let work = root.appendingPathComponent("work")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    if let raw = env["B4APP_IMPORT_TEST_PID"] {
      let pid = try #require(Int32(raw))
      let client = try await UnixSocketTransport.client(path: root.path + "/rt/coordinator.sock")
      do {
        let hello = try await client.ready()
        try #require(hello.coordinator.pid == pid)
        let status = try await client.request(AccountStatus.self, EmptyParams())
        try #require(status.state == .signedOut)
        do {
          try await exercise(nil, client, root, work, url)
        } catch {
          _ = try? await client.request(HubLeave.self, EmptyParams(), options: mutation())
          throw error
        }
        _ = try await client.request(HubLeave.self, EmptyParams(), options: mutation())
        let after = try await client.request(AccountStatus.self, EmptyParams())
        #expect(after.state == .signedOut)
      } catch {
        await client.close()
        throw error
      }
      await client.close()
      return
    }
    let paths = try EphemeralPostgres.paths(runtimeDir: root.path + "/rt", dataDir: root.path + "/mac")
    var environment = env
    environment["FAKE_CLAUDE_PROJECTS"] = root.path + "/projects"
    environment["ANTHROPIC_API_KEY"] = nil
    guard
      case .running(let coordinator) = try await Coordinator.start(
        options: .init(
          paths: paths, environment: environment, secretStore: MemorySecretStore(), threadDeleteSweep: .zero))
    else { throw WorkspaceError(.internalError, "Test coordinator did not start") }
    do {
      let client = try await UnixSocketTransport.client(path: paths.socketPath)
      do {
        try await exercise(coordinator, client, root, work, url)
      } catch {
        await client.close()
        throw error
      }
      await client.close()
    } catch {
      await coordinator.close()
      throw error
    }
    await coordinator.close()
  }

  private func mutation() -> RequestOptions {
    RequestOptions(operationId: UUID().uuidString, timeout: .seconds(90))
  }

  private func wait(_ condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(120)
    while try await !condition() {
      guard ContinuousClock.now < deadline else {
        throw WorkspaceError(.internalError, "Timed out waiting for the paired phone")
      }
      try await Task.sleep(for: .milliseconds(200))
    }
  }

  private func exercise(
    _ coordinator: RunningCoordinator?, _ client: WorkspaceClient, _ root: URL, _ work: URL, _ url: String
  ) async throws {
    let code = try String(contentsOf: root.appendingPathComponent("enroll"), encoding: .utf8)
    _ = try await client.request(
      HubJoin.self, .init(url: url, code: code, deviceName: "Import Mac"), options: mutation())
    let pairing = try await client.request(HubPair.self, EmptyParams(), options: mutation())
    try Data(pairing.code.utf8).write(to: root.appendingPathComponent("pair"), options: .atomic)
    try await wait { FileManager.default.fileExists(atPath: root.path + "/ready") }
    try await waitForPhone(client)
    let executable = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("ClaudeAdapterTests/Fixtures/fake-claude.py")
    let connection = try await client.request(
      ConnectionAdd.self,
      .init(kind: .claude, label: "Import fixture", executablePath: executable.path), options: mutation()
    ).connection
    let session = UUID().uuidString.lowercased()
    let file = root.appendingPathComponent("projects/project/\(session).jsonl")
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let cwd = SessionService.canonicalDirectory(work.path)
    try writeHistory(1202, to: file, session: session, cwd: cwd)
    let status = try await client.request(AccountStatus.self, EmptyParams())
    let accountID = try #require(status.account?.id)
    let db = coordinator?.database
    let before = try db?.changes(after: 0).last?.seq ?? 0
    let page = try await client.request(ThreadDiscover.self, .init(connectionId: connection.id))
    let item = try #require(page.items.first)
    try #require(page.items.count == 1 && item.nativeSessionId == session && item.state == .candidate)
    let preview = try await client.request(
      ThreadPreview.self,
      .init(
        connectionId: connection.id, nativeSessionId: session, workingDirectory: cwd,
        expectedAccountId: accountID, expectedProfileRevision: page.profileRevision,
        expectedNativeScope: try #require(connection.nativeScope)))
    try #require(preview == PreviewText.pair("row-1200", "row-1201"))
    if let db { #expect(try db.changes(after: before).isEmpty) }
    _ = try await coordinator?.hub.pushNow()
    try Data().write(to: root.appendingPathComponent("preview-checked"), options: .atomic)
    try await wait { FileManager.default.fileExists(atPath: root.path + "/before-import") }

    func threads() async throws -> [ConversationThread] {
      try await client.request(ThreadList.self, .init(includeArchived: true)).threads
    }
    #expect(try await threads().isEmpty)
    let thread = try await client.request(
      ThreadImport.self,
      .init(
        connectionId: connection.id, nativeSessionId: item.nativeSessionId,
        workingDirectory: try #require(item.workingDirectory),
        expectedAccountId: accountID,
        expectedProfileRevision: page.profileRevision,
        expectedNativeScope: connection.nativeScope), options: mutation()
    ).thread
    func checkHistoryActivity() async throws {
      let rows = try await threads()
      let current = try #require(rows.first { $0.id == thread.id })
      #expect(current.activity?.hasMessagesWithoutTurn == true)
      #expect(current.activity?.latestTurnId == nil)
      #expect(Attention.state(of: current) == .quiet)
    }
    try await checkHistoryActivity()
    let original = try await client.request(ThreadRead.self, .init(threadId: thread.id)).items
    try #require(original.count == 1202)
    #expect(original[1001].payload["text"]?.stringValue?.utf8.count == 1_048_577)
    _ = try await coordinator?.hub.pushNow()
    // Exercise normal draft pushes without an explicit flush or another local write.
    _ = try await client.request(
      DraftSave.self, .init(threadId: thread.id, text: "from Mac"), options: mutation())
    try await wait {
      try await client.request(DraftRead.self, .init(threadId: thread.id)).draft?.text == "from phone"
    }
    _ = try await client.request(
      DraftSave.self, .init(threadId: thread.id, text: ""), options: mutation())
    try await wait { FileManager.default.fileExists(atPath: root.path + "/offline") }
    _ = try await client.request(
      DraftSave.self, .init(threadId: thread.id, text: "while phone offline"), options: mutation())
    _ = try await client.request(
      ThreadUpdate.self, .init(threadId: thread.id, title: "Edited on Mac"), options: mutation())
    try await wait { try await client.request(HubStatus.self, EmptyParams()).unsyncedChanges == 0 }
    try Data().write(to: root.appendingPathComponent("mac-edited"), options: .atomic)
    try await wait { FileManager.default.fileExists(atPath: root.path + "/recovered") }
    try await wait {
      try await client.request(DraftRead.self, .init(threadId: thread.id)).draft?.text == "after reopen"
    }
    try await wait { try await threads().first?.pinned == true }
    #expect(try await threads().first?.title == "Edited on Mac")
    _ = try await client.request(
      DraftSave.self, .init(threadId: thread.id, text: ""), options: mutation())
    try await wait { try await threads().first?.archived == true }
    #expect(try await threads().first?.title == "Verified on iOS")
    try #require(FileManager.default.fileExists(atPath: file.path))
    let seq = try db?.changes(after: 0).last?.seq ?? 0
    try writeHistory(1204, to: file, session: session, cwd: cwd)
    _ = try await client.request(ThreadReconcile.self, .init(threadId: thread.id), options: mutation())
    try await checkHistoryActivity()
    if let db {
      let delta = try db.changes(after: seq).filter { $0.table == "displayItems" }
      #expect(delta.map(\.op) == ["insert", "insert"])
    }
    _ = try await coordinator?.hub.pushNow()
    // Automatic sync can deliver the append before the Mac finishes checking it.
    try Data().write(to: root.appendingPathComponent("append-checked"), options: .atomic)
    try await checkDeviceLifecycle(client, root)
    try await wait { try await threads().isEmpty }
    if let coordinator {
      #expect(try coordinator.database.thread(id: thread.id)?.userDeletedAt != nil)
      await coordinator.sessions.sweepThreadDeletes()
      #expect(!FileManager.default.fileExists(atPath: file.path))
    }
  }

  private func checkDeviceLifecycle(_ client: WorkspaceClient, _ root: URL) async throws {
    func phones() async throws -> [AccountDevice] {
      let rows = try await client.request(AccountDevices.self, EmptyParams()).devices
      try #require(rows.filter { $0.isCurrent == true }.map(\.platform) == ["macos"])
      return rows.filter { $0.platform == "ios" && $0.revokedAt == nil }
    }
    func mint(_ file: String) async throws {
      let pair = try await client.request(HubPair.self, EmptyParams(), options: mutation())
      try Data(pair.code.utf8).write(to: root.appendingPathComponent(file), options: .atomic)
    }
    func remove(_ device: AccountDevice) async throws {
      let revision = try #require(device.revision)
      _ = try await client.request(
        AccountRevokeDevice.self,
        .init(deviceId: device.id, revision: revision), options: mutation())
    }
    let first = try await phones()
    try #require(first.count == 1)
    try await mint("returning")
    try await wait { FileManager.default.fileExists(atPath: root.path + "/previewed") }
    try #require(try await client.request(HubPairStatus.self, EmptyParams()).state == .waiting)
    try Data().write(to: root.appendingPathComponent("redeem"), options: .atomic)
    try await waitForPhone(client)
    let renewed = try await phones()
    try #require(renewed.count == 1 && renewed[0].id == first[0].id)
    try #require(renewed[0].revision != first[0].revision)
    do {
      try await remove(first[0])
      Issue.record("A stale confirmation was accepted")
    } catch let error as WorkspaceError {
      try #require(error.code == .notFound)
    }
    try await wait { FileManager.default.fileExists(atPath: root.path + "/restored") }
    try await remove(renewed[0])
    try #require(try await phones().isEmpty)
    try await mint("replacement")
    try await waitForPhone(client)
    let fresh = try await phones()
    try #require(fresh.count == 1 && fresh[0].id != first[0].id)
    try #require(
      try await client.request(AccountDevices.self, EmptyParams()).devices.contains {
        $0.id == first[0].id && $0.revokedAt != nil
      })
    // A second installation with the same name is independently removable from iOS.
    try await mint("second")
    try await waitForPhone(client)
    try #require(try await phones().count == 2)
    try Data().write(to: root.appendingPathComponent("second-ready"), options: .atomic)
    try await wait { FileManager.default.fileExists(atPath: root.path + "/retired") }
    try #require(try await phones().map(\.id) == [fresh[0].id])
  }

  private func waitForPhone(_ client: WorkspaceClient) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while try await client.request(HubPairStatus.self, EmptyParams()).state != .paired {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(200))
    }
  }

  private func writeHistory(_ count: Int, to file: URL, session: String, cwd: String) throws {
    var lines = Data()
    for index in 0..<count {
      let user = index.isMultiple(of: 2)
      let role = user ? "user" : "assistant"
      let text = index == 1001 ? String(repeating: "x", count: 1_048_577) : "row-\(index)"
      let content: JSONValue = user ? .string(text) : [["type": "text", "text": .string(text)]]
      let row: JSONValue = [
        "type": .string(role), "sessionId": .string(session), "cwd": .string(cwd),
        "parentUuid": index == 0 ? .null : .string("id-\(index-1)"),
        "uuid": .string("id-\(index)"), "message": ["role": .string(role), "content": content],
      ]
      lines.append(try JSONCoding.encoder.encode(row))
      lines.append(10)
    }
    try lines.write(to: file, options: .atomic)
  }
}
