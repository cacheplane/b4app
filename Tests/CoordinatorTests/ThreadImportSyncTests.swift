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

  private func wait(_ condition: () throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(120)
    while try !condition() {
      guard ContinuousClock.now < deadline else {
        throw WorkspaceError(.internalError, "Timed out waiting for the paired phone")
      }
      try await Task.sleep(for: .milliseconds(200))
    }
  }

  private func exercise(
    _ coordinator: RunningCoordinator, _ client: WorkspaceClient, _ root: URL, _ work: URL, _ url: String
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
    let db = coordinator.database
    let before = try db.changes(after: 0).last?.seq ?? 0
    let page = try await client.request(ThreadDiscover.self, .init(connectionId: connection.id))
    let item = try #require(page.items.first)
    try #require(page.items.count == 1 && item.nativeSessionId == session && item.state == .candidate)
    let preview = try await client.request(
      ThreadPreview.self,
      .init(
        connectionId: connection.id, nativeSessionId: session, workingDirectory: cwd,
        expectedAccountId: coordinator.scope.account.id, expectedProfileRevision: page.profileRevision,
        expectedNativeScope: try #require(connection.nativeScope)))
    try #require(preview == PreviewText.pair("row-1200", "row-1201"))
    #expect(try db.changes(after: before).isEmpty)
    _ = try await coordinator.hub.pushNow()
    try Data().write(to: root.appendingPathComponent("preview-checked"), options: .atomic)
    try await wait { FileManager.default.fileExists(atPath: root.path + "/before-import") }

    #expect(try db.listThreads().isEmpty)
    let thread = try await client.request(
      ThreadImport.self,
      .init(
        connectionId: connection.id, nativeSessionId: item.nativeSessionId,
        workingDirectory: try #require(item.workingDirectory),
        expectedAccountId: coordinator.scope.account.id,
        expectedProfileRevision: page.profileRevision,
        expectedNativeScope: connection.nativeScope), options: mutation()
    ).thread
    let original = try db.displayItems(threadId: thread.id)
    try #require(original.count == 1202)
    #expect(original[1001].payload["text"]?.stringValue?.utf8.count == 1_048_577)
    _ = try await coordinator.hub.pushNow()
    try await wait { try db.thread(id: thread.id)?.archived == true }
    #expect(try db.thread(id: thread.id)?.title == "Verified on iOS")
    try #require(FileManager.default.fileExists(atPath: file.path))
    let seq = try db.changes(after: 0).last?.seq ?? 0
    try writeHistory(1204, to: file, session: session, cwd: cwd)
    _ = try await client.request(ThreadReconcile.self, .init(threadId: thread.id), options: mutation())
    let delta = try db.changes(after: seq).filter { $0.table == "displayItems" }
    #expect(delta.map(\.op) == ["insert", "insert"])
    _ = try await coordinator.hub.pushNow()
    try await wait { try db.thread(id: thread.id)?.userDeletedAt != nil }
    await coordinator.sessions.sweepThreadDeletes()
    #expect(!FileManager.default.fileExists(atPath: file.path))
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
