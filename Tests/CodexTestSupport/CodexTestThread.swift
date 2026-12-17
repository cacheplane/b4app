import CodexAdapter
import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol

/// Only pass an ID returned by this test's thread/start or codex exec. Release all writers before
/// archiving. Some tests deliberately close the original server or reopen the thread partway through.
package func withCodexTestThread(
  _ id: String, executablePath: String? = nil,
  environment: [String: String] = ProcessInfo.processInfo.environment,
  tearDown: () async -> Void = {}, _ body: () async throws -> Void
) async throws {
  var failure: (any Error)?
  do {
    try await body()
  } catch {
    failure = error
  }
  await tearDown()

  // Await cleanup even if the test task was cancelled. Report its errors alongside any test failure.
  await Task {
    guard let codex = ExecutableLocator.find("codex", explicitPath: executablePath, environment: environment)
    else {
      Issue.record("Could not find Codex to archive test thread \(id)")
      return
    }
    let server = CodexAppServer(
      options: .init(executablePath: codex.path, environment: environment, clientVersion: "live-test"))
    do {
      try await server.ensureStarted()
      _ = try await server.request("thread/archive", ["threadId": .string(id)])
    } catch {
      Issue.record(error, "Could not archive Codex test thread \(id)")
    }
    await server.close()
  }.value
  if let failure { throw failure }
}
