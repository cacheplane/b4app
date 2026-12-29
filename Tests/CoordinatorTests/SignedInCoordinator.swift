import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

// Since the per-account split (sign-in plan, Task 9) a coordinator with nobody signed in answers
// `signed_out` to every store command. The suites that predate it start signed in to a local test
// account whose database is the coordinator's own and which has joined no hub, restored the way a
// restart restores any account, and reach its services through the accessors below.

enum TestAccount {
  /// Register an active account for `paths`' store, unless one is active already (a restart).
  /// `database` names another database for the account (one that does not exist, to fail its restore).
  static func register(
    _ paths: PlatformPaths, database: String? = nil, hubURL: String = "http://localhost:8080"
  ) throws {
    let endpoint = paths.postgres
    let registry = try AccountRegistry(
      endpoint: endpoint, binDir: endpoint.binDir!,
      databaseName: AccountManager.registryDatabaseName(for: endpoint))
    defer { registry.close() }
    guard try registry.active() == nil else { return }
    let row = AccountRow(
      id: AccountRegistry.newId(), hubURL: hubURL,
      hubUserId: "o-test/u-\(UUID().uuidString.prefix(8).lowercased())", deviceId: "local",
      database: database ?? endpoint.database, displayName: "Test", orgName: "Test Org")
    try registry.insert(row)
    try registry.activate(id: row.id, tokenRef: SecretRef.make().rawValue)
  }
}

extension Coordinator {
  /// `start`, signed in to a test account (`TestAccount.register`).
  ///
  /// A start that cannot open the account's database (the shared cluster refusing a connection with
  /// "too many clients already", say) logs it and runs signed out, as a Mac's would. That throws here,
  /// failing the one test: the accessors below would otherwise stop the whole test process on their
  /// precondition, and with it every other test in the run.
  static func startSignedIn(options: CoordinatorOptions) async throws -> StartOutcome {
    try TestAccount.register(options.paths)
    let outcome = try await start(options: options)
    if case .running(let coordinator) = outcome, coordinator.accounts.current == nil {
      await coordinator.close()
      throw WorkspaceError(
        .internalError,
        "the coordinator started signed out: it could not restore the test account (see its log)")
    }
    return outcome
  }
}

extension RunningCoordinator {
  /// The signed-in account's scope; a test that reaches for it while signed out has gone wrong.
  var scope: AccountScope {
    guard let scope = accounts.current else { preconditionFailure("nobody is signed in") }
    return scope
  }
  var database: WorkspaceDatabase { scope.database }
  var sessions: SessionService { scope.sessions }
  var servers: LocalServerService { scope.servers }
  var environments: EnvironmentService { scope.environments }
  var hub: HubSync { scope.hub }
}
