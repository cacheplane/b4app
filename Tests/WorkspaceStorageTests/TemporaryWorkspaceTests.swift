import Foundation
import Testing

@testable import WorkspaceStorage

@Suite struct TemporaryWorkspaceTests {
  @Test func freshCopiesShareTheMigrationLedgerButNotWrites() throws {
    let first = try WorkspaceDatabase.temporary()
    defer { try? first.close() }
    _ = try first.write { try $0.execute("CREATE TABLE fixture_only (id integer)") }
    let second = try WorkspaceDatabase.temporary()
    defer { try? second.close() }
    #expect(first.endpoint.database != second.endpoint.database)
    func ledger(_ db: WorkspaceDatabase) throws -> [String] {
      try db.read {
        try $0.execute(#"SELECT "appliedAt" FROM "schemaMigrations" ORDER BY name"#)
          .rows.compactMap { $0.text("appliedAt") }
      }
    }
    let stamps = try ledger(first)
    #expect(!stamps.isEmpty)
    if ProcessInfo.processInfo.environment["B4APP_A3_NONCE"] == nil {
      #expect(try ledger(second) == stamps)
    }
    let missing = try second.read {
      try $0.execute("SELECT 1 WHERE to_regclass('public.fixture_only') IS NULL").rows.count
    }
    #expect(missing == 1)
  }

  @Test func rawEndpointsStillStartWithoutTheWorkspaceSchema() throws {
    let endpoint = try EphemeralPostgres.endpoint()
    #expect(
      try WorkspaceDatabase.preflightMigration(endpoint: endpoint, binDir: endpoint.binDir!) == .pending)
  }
}
