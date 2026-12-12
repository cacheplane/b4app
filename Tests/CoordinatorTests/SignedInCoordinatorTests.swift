import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// The test harness's own sign-in (`Coordinator.startSignedIn`).
@Suite struct SignedInCoordinatorTests {
  /// A coordinator that cannot restore its account runs signed out. `startSignedIn` throws for it, so
  /// the test fails alone: before, the first `sessions` or `database` read stopped the whole test
  /// process on `scope`'s precondition (CI on 2026-12-11, when the shared cluster ran out of connections).
  @Test func aStartThatCannotRestoreTheAccountThrowsInsteadOfRunningSignedOut() async throws {
    let base = NSTemporaryDirectory() + "b4s-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: base) }
    let paths = try EphemeralPostgres.paths(runtimeDir: base + "/rt", dataDir: base + "/data")
    try TestAccount.register(paths, database: "workspace_missing_\(UUID().uuidString.prefix(8).lowercased())")
    var env = ProcessInfo.processInfo.environment
    env["B4APP_NODE_PATH"] = "/nonexistent/node"
    let options = CoordinatorOptions(paths: paths, environment: env, secretStore: MemorySecretStore())
    await #expect(throws: WorkspaceError.self) {
      _ = try await Coordinator.startSignedIn(options: options)
    }
    // The failed start let go of the coordinator lock: a plain start runs, signed out.
    guard case .running(let coordinator) = try await Coordinator.start(options: options) else {
      Issue.record("expected running")
      return
    }
    #expect(coordinator.accounts.current == nil)
    await coordinator.close()
  }
}
