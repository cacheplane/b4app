import CodexAdapter
import CodexTestSupport
import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol

/// Exercise the installed server without a login, inference or changes to the owner's chat history.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX"] == "1"))
struct CodexArchiveLiveTests {
  @Test func archivesPersistedThreadAfterServerExit() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let codex = try #require(ExecutableLocator.find("codex"))
    let env = [
      "CODEX_HOME": home.path, "HOME": home.path, "TMPDIR": home.path,
      "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
    ]
    let options = CodexAppServer.Options(
      executablePath: codex.path, environment: env, clientVersion: "live-test")
    let writer = CodexAppServer(options: options)
    try await writer.ensureStarted()
    let start = try await writer.request("thread/start", ["cwd": .string(home.path), "sandbox": "read-only"])
    let id = try #require(start["thread"]?["id"]?.stringValue)
    try await withCodexTestThread(
      id, executablePath: codex.path, environment: env, tearDown: { await writer.close() }
    ) {
      _ = try await writer.request(
        "thread/inject_items",
        [
          "threadId": .string(id),
          "items": [
            ["type": "message", "role": "user", "content": [["type": "input_text", "text": "test"]]]
          ],
        ])
    }

    let reader = CodexAppServer(options: options)
    try await reader.ensureStarted()
    do {
      for archived in [true, false] {
        let list = try await reader.request("thread/list", ["archived": .bool(archived)])
        let ids = try #require(list["data"]?.arrayValue).compactMap { $0["id"]?.stringValue }
        #expect(ids.contains(id) == archived)
      }
    } catch {
      await reader.close()
      throw error
    }
    await reader.close()
  }
}
