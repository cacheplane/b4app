import Darwin
import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

@Suite struct ClaudeFakeControlTests {
  @Test func closeTerminatesAProcessThatIgnoresInputEOF() async throws {
    let work = NSTemporaryDirectory() + "b4fake-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: work) }
    var env = ProcessInfo.processInfo.environment
    for key in env.keys where key.hasPrefix("FAKE_CLAUDE_") { env[key] = nil }
    env["CLAUDE_CONFIG_DIR"] = work + "/config"
    env["FAKE_CLAUDE_IGNORE_EOF"] = "1"
    let session = ClaudeSession(
      options: ClaudeSession.Options(
        executablePath: fakeClaudePath(), environment: env, workingDirectory: work,
        sessionId: UUID().uuidString.lowercased(), resume: false, clientVersion: "test",
        model: nil, permissionMode: nil))
    try await session.start()
    let pid = try #require(await session.processIdentifier)
    // Release a broken close without depending on a narrow wall-clock bound under suite load.
    let breaker = Task<Bool, Never> {
      do {
        try await Task.sleep(for: .seconds(15))
      } catch {
        return false
      }
      if await session.isRunning {
        _ = kill(pid, SIGTERM)
        return true
      }
      return false
    }
    defer { breaker.cancel() }

    await session.close()
    breaker.cancel()
    let neededBreaker = await breaker.value
    #expect(!neededBreaker, "close needed the emergency breaker for a child that ignored EOF")
  }
}
