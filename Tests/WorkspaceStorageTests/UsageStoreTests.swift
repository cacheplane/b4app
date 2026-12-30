import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceStorage

private func seed(_ db: WorkspaceDatabase, _ id: String = "c1", kind: ConnectionKind = .codex) throws {
  _ = try db.insertConnection(Connection(id: id, kind: kind, label: id, target: "/x/\(id)"))
}

@Suite struct UsageStoreTests {
  @Test func usageReadingIsReplacedPerConnection() throws {
    let db = try WorkspaceDatabase.temporary()
    try seed(db)
    let first = UsageReading(
      fiveHour: UsageWindow(usedPercent: 10), observedAt: "2026-11-01T10:00:00.000Z")
    let second = UsageReading(
      fiveHour: UsageWindow(usedPercent: 62, windowMinutes: 300, resetsAt: "2026-11-01T15:00:00.000Z"),
      weekly: UsageWindow(usedPercent: 31), blocked: true, planType: "pro",
      observedAt: "2026-11-01T11:00:00.000Z")
    try db.saveUsage(connectionId: "c1", reading: first)
    try db.saveUsage(connectionId: "c1", reading: second)
    let readings = try db.usageReadings()
    #expect(readings.count == 1)
    #expect(readings["c1"] == second)
  }

  @Test func apiBillingClearsLocalAndSyncedSubscriptionReadings() throws {
    let db = try WorkspaceDatabase.temporary()
    try seed(db)
    try seed(db, "other")
    let reading = UsageReading(blocked: true, planType: "pro", observedAt: "2026-11-01T10:00:00.000Z")
    for id in ["c1", "other"] {
      try db.saveUsage(connectionId: id, reading: reading)
      try db.saveSyncedUsage(ConnectionUsage(connectionId: id, reading: reading))
    }
    _ = try db.updateConnection(id: "c1") { $0.nativeScope = "apiKey" }
    #expect(try db.usageReadings() == ["other": reading])
    #expect(try db.syncedUsage(connectionId: "c1") == ConnectionUsage(connectionId: "c1"))
    #expect(try db.syncedUsage(connectionId: "other")?.reading == reading)
    _ = try db.updateConnection(id: "c1") { $0.nativeScope = "owner@example.com" }
    #expect(try db.usageReadings()["c1"] == nil)
  }

  @Test func tokensSumSinceABoundaryAndCountATurnOnce() throws {
    let db = try WorkspaceDatabase.temporary()
    try seed(db, kind: .b4)
    try seed(db, "c2", kind: .b4)
    try db.recordTokens(turnId: "t1", connectionId: "c1", total: 100, at: "2026-11-01T09:00:00.000Z")
    try db.recordTokens(turnId: "t2", connectionId: "c1", total: 50, at: "2026-11-01T11:00:00.000Z")
    try db.recordTokens(turnId: "t2", connectionId: "c1", total: 50, at: "2026-11-01T11:05:00.000Z")
    try db.recordTokens(turnId: "t3", connectionId: "c2", total: 7, at: "2026-11-01T11:00:00.000Z")
    #expect(try db.tokenTotals(connectionId: "c1", since: "2026-11-01T10:00:00.000Z") == 50)
    #expect(try db.tokenTotals(connectionId: "c1", since: "2026-11-01T08:00:00.000Z") == 150)
    #expect(try db.tokenTotals(connectionId: "c2", since: "2026-11-01T08:00:00.000Z") == 7)
    #expect(try db.tokenTotals(connectionId: "none", since: "2026-11-01T08:00:00.000Z") == 0)
  }

  @Test func usageTablesAreNotInTheChangeLog() throws {
    let db = try WorkspaceDatabase.temporary()
    try seed(db)
    try db.saveUsage(connectionId: "c1", reading: UsageReading(observedAt: "2026-11-01T10:00:00.000Z"))
    try db.recordTokens(turnId: "t1", connectionId: "c1", total: 5, at: "2026-11-01T10:00:00.000Z")
    let tables = Set(try db.changes(after: 0).map(\.table))
    #expect(!tables.contains("usageReadings"))
    #expect(!tables.contains("tokenUsage"))
    #expect(tables.contains("connections"))
  }

  /// The phone sees usage through `connectionUsage`, a synced table: a change is logged when it moves,
  /// and saving the same usage again logs nothing.
  @Test func syncedUsageIsLoggedWhenItChanges() throws {
    let db = try WorkspaceDatabase.temporary()
    try seed(db)
    let reading = UsageReading(
      weekly: UsageWindow(usedPercent: 87, windowMinutes: 10080), planType: "promax",
      observedAt: "2026-11-02T10:00:00.000Z")
    let usage = ConnectionUsage(connectionId: "c1", reading: reading)
    let before = try db.changes(after: 0).count
    try db.saveSyncedUsage(usage)
    let logged = try db.changes(after: 0).dropFirst(before)
    #expect(logged.map(\.table) == ["connectionUsage"])
    #expect(logged.first?.op == "insert")
    #expect(logged.first?.value?["reading"]?["planType"]?.stringValue == "promax")
    try db.saveSyncedUsage(usage)
    #expect(try db.changes(after: 0).count == before + 1)
    var moved = usage
    moved.reading?.weekly?.usedPercent = 88
    try db.saveSyncedUsage(moved)
    #expect(try db.changes(after: 0).last?.op == "update")
    #expect(try db.syncedUsage(connectionId: "c1") == moved)
  }
}
