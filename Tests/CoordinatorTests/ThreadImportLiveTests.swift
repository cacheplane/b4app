import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

/// Opt-in live check: a Claude Code session started outside the app (`claude -p`) is imported into a
/// coordinator that has nothing cached for it, shows its history, and takes a new message. Real
/// inference; needs `claude auth login`. Enabled only with `B4APP_LIVE_CLAUDE=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1"))
struct ThreadImportLiveTests {
  @Test func aClaudeSessionStartedOutsideTheAppIsImportedAndContinues() async throws {
    let cwd = NSTemporaryDirectory() + "b4app-import-live-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    let cli = Process()
    cli.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    cli.arguments = ["claude", "-p", "Reply with exactly the single word: pong", "--output-format", "json"]
    cli.currentDirectoryURL = URL(fileURLWithPath: cwd)
    var environment = ProcessInfo.processInfo.environment
    environment["ANTHROPIC_API_KEY"] = nil
    cli.environment = environment
    let out = Pipe()
    cli.standardOutput = out
    try cli.run()
    cli.waitUntilExit()
    let result = try JSONSerialization.jsonObject(with: out.fileHandleForReading.readDataToEndOfFile())
    let session = try #require((result as? [String: Any])?["session_id"] as? String)
    print("live session started outside the app:", session)

    let h = try await Harness.start()
    let claude = try await h.client.request(
      ConnectionAdd.self, ConnectionAdd.Params(kind: .claude, label: "Live Claude"),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(60))
    ).connection
    let thread = try await h.client.request(
      ThreadImport.self,
      ThreadImport.Params(connectionId: claude.id, nativeSessionId: session, workingDirectory: cwd),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(60))
    ).thread
    let read = try await h.read(thread)
    let said = read.items.map { "\($0.role.rawValue): \($0.payload["text"]?.stringValue ?? "-")" }
    print("imported rows:", said)
    #expect(read.thread.continuity == .available)
    #expect(
      read.items.contains { $0.role == .user && $0.payload["text"]?.stringValue?.contains("pong") == true })
    #expect(
      read.items.contains { $0.role == .assistant && $0.payload["text"]?.stringValue?.lowercased() == "pong" }
    )

    let turn = try await h.send(thread, "Reply with exactly the single word: ping")
    var answered = false
    for _ in 0..<180 where !answered {
      try await Task.sleep(for: .seconds(1))
      let now = try await h.read(thread)
      answered =
        now.turns.first { $0.id == turn.id }?.status == .terminal
        && now.items.contains {
          $0.turnId == turn.id && $0.role == .assistant
            && $0.payload["text"]?.stringValue?.lowercased().contains("ping") == true
        }
    }
    #expect(answered, "the imported thread's new turn ended with a reply")
    await h.stop()
  }
}
