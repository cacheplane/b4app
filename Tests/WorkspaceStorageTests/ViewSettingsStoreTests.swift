import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceStorage

private let mac = "dev-mac"
private let phone = "dev-phone"

private func stamp(_ millis: UInt64, _ device: String) -> String {
  HLC(millis: millis, counter: 0, deviceId: device).rawValue
}

/// A Mac joined to a hub as `mac`, so changes from `phone` merge.
private func joined() throws -> WorkspaceDatabase {
  let db = try WorkspaceDatabase.temporary()
  try db.saveHubLink(
    WorkspaceDatabase.HubLink(
      url: "http://localhost:8080", deviceId: mac, deviceName: "Mac", tokenRef: "ref", orgSlug: "acme",
      username: "brian", joinedAt: "2026-10-31T12:00:00.000Z"))
  db.deviceId = mac
  return db
}

/// The stored row's raw columns (nil when there is no row), so a value this build does not know shows.
private func storedRow(_ db: WorkspaceDatabase) throws -> [String: String?]? {
  try db.read {
    try $0.execute("SELECT * FROM \"viewSettings\" WHERE \"id\" = 'view'").rows.first.map { row in
      row.cells.mapValues(\.text)
    }
  }
}

private func viewChanges(_ db: WorkspaceDatabase) throws -> [ChangeRecord] {
  try db.changes(after: 0).filter { $0.table == "viewSettings" }
}

private let initialViewTime = "2020-01-01T00:00:00.000Z"

private func seedViewSettings(_ db: WorkspaceDatabase) throws {
  _ = try db.write { c in
    try c.execute(
      #"INSERT INTO "viewSettings" ("id", "arrangement", "updatedAt") VALUES ('view', 'byEnvironment', $1)"#,
      [initialViewTime])
  }
}

/// The trigger logs only distinct values. Two writes can share the same millisecond.
func expectViewSettingsUpdate(_ db: WorkspaceDatabase, column: String, value: JSONValue) throws {
  let changes = try viewChanges(db)
  let insert = try #require(changes.first)
  #expect(insert.op == "insert")
  let before = try #require(insert.value?["updatedAt"]?.stringValue)
  let row = try #require(try storedRow(db))
  let after = try #require(row["updatedAt"] ?? nil)

  let updates = changes.dropFirst()
  #expect(updates.allSatisfy { $0.op == "update" && $0.rowId == "view" })
  #expect(updates.filter { $0.column == column }.map(\.value) == [value])
  let timestamps = updates.filter { $0.column == "updatedAt" }.map(\.value)
  #expect(timestamps == (before == after ? [] : [.string(after)]))
  #expect(updates.count == 1 + timestamps.count)
}

@Suite struct ViewSettingsStoreTests {
  @Test func readingWithNoRowGivesDefaultsAndWritesNothing() throws {
    let db = try WorkspaceDatabase.temporary()
    #expect(try db.viewSettings() == ViewSettings())
    #expect(try storedRow(db) == nil)
    #expect(try db.changes(after: 0).isEmpty)
    // A set with nothing in it writes nothing either.
    #expect(try db.setViewSettings() == ViewSettings())
    #expect(try storedRow(db) == nil)
    #expect(try db.changes(after: 0).isEmpty)
  }

  @Test func settingOneFieldWritesOnlyThatColumn() throws {
    let db = try WorkspaceDatabase.temporary()
    let first = try db.setViewSettings(arrangement: .byEnvironment)
    #expect(first == ViewSettings(arrangement: .byEnvironment))
    let inserted = try viewChanges(db)
    #expect(inserted.count == 1)
    let insert = try #require(inserted.first)
    #expect(insert.op == "insert" && insert.rowId == "view")
    #expect(insert.value?["arrangement"] == "byEnvironment")
    // A column it did not set is neither carried nor clocked, so it never claims another device's value.
    #expect(insert.value?["quietThreads"] == nil && insert.value?["showArchived"] == nil)
    #expect(insert.value?.objectValue.map { Set($0.keys) } == ["id", "arrangement", "updatedAt"])
    #expect(insert.value?["updatedAt"]?.stringValue != nil)
    for column in ["quietThreads", "showArchived"] {
      #expect(try db.columnClock(table: "viewSettings", rowId: "view", column: column) == nil)
    }
    for column in ["id", "arrangement", "updatedAt"] {
      #expect(try db.columnClock(table: "viewSettings", rowId: "view", column: column) == insert.hlc)
    }

    let second = try db.setViewSettings(showArchived: true)
    #expect(second == ViewSettings(arrangement: .byEnvironment, showArchived: true))
    try expectViewSettingsUpdate(db, column: "showArchived", value: .bool(true))
    #expect(try db.viewSettings() == second)
    #expect(try storedRow(db)?["quietThreads"] == .some(nil))
    // The later write clocks its own column.
    let archived = try #require(try viewChanges(db).first { $0.column == "showArchived" })
    #expect(try db.columnClock(table: "viewSettings", rowId: "view", column: "showArchived") == archived.hlc)
    #expect(try db.columnClock(table: "viewSettings", rowId: "view", column: "quietThreads") == nil)

    // Replaying the log rebuilds the row from an insert that omits keys.
    let target = try WorkspaceDatabase.temporary()
    #expect(try target.replay(try db.changes(after: 0)) == viewChanges(db).count)
    #expect(try storedRow(target) == storedRow(db))
  }

  // Exercise both timestamp outcomes without relying on the wall clock between statements.
  @Test(arguments: [initialViewTime, "2020-01-01T00:00:00.001Z"])
  func viewSettingsReplayWithinAndAcrossMilliseconds(updatedAt: String) throws {
    let source = try WorkspaceDatabase.temporary()
    try seedViewSettings(source)
    _ = try source.write { c in
      try c.execute(
        #"UPDATE "viewSettings" SET "showArchived" = true, "updatedAt" = $1 WHERE "id" = 'view'"#,
        [updatedAt])
    }
    try expectViewSettingsUpdate(source, column: "showArchived", value: .bool(true))
    let target = try WorkspaceDatabase.temporary()
    let changes = try source.changes(after: 0)
    #expect(try target.replay(changes) == changes.count)
    #expect(try storedRow(target) == storedRow(source))
    #expect(try target.changes(after: 0).isEmpty)
  }

  @Test func aRemoteChangeToOneColumnKeepsTheOther() throws {
    let db = try joined()
    _ = try db.setViewSettings(arrangement: .byEnvironment)
    let local = try #require(
      try db.columnClock(table: "viewSettings", rowId: "view", column: "arrangement").flatMap(
        HLC.init(rawValue:)))
    let applied = try db.applyRemote(
      [
        RemoteChange(
          deviceId: phone, hlc: stamp(local.millis + 1, phone), table: "viewSettings", rowId: "view",
          op: "update", column: "showArchived", value: true)
      ], ownDeviceId: mac, macDeviceIds: [mac], cursor: 1)
    #expect(applied.applied == 1 && applied.touchedViewSettings)
    #expect(try db.viewSettings() == ViewSettings(arrangement: .byEnvironment, showArchived: true))
    #expect(
      try db.columnClock(table: "viewSettings", rowId: "view", column: "arrangement") == local.rawValue)
  }

  @Test func anOlderRemoteClockLoses() throws {
    let db = try joined()
    _ = try db.setViewSettings(showArchived: true)
    let local = try #require(
      try db.columnClock(table: "viewSettings", rowId: "view", column: "showArchived").flatMap(
        HLC.init(rawValue:)))
    let applied = try db.applyRemote(
      [
        RemoteChange(
          deviceId: phone, hlc: stamp(local.millis - 1, phone), table: "viewSettings", rowId: "view",
          op: "update", column: "showArchived", value: false)
      ], ownDeviceId: mac, macDeviceIds: [mac], cursor: 1)
    #expect(applied.applied == 0 && applied.skipped == 1 && !applied.touchedViewSettings)
    #expect(try db.viewSettings().showArchived)
  }

  @Test func anUnknownStoredValueSurvivesALocalWriteToAnotherField() throws {
    let db = try WorkspaceDatabase.temporary()
    try db.write {
      _ = try $0.execute(
        "INSERT INTO \"viewSettings\" (\"id\", \"arrangement\", \"quietThreads\") VALUES ('view', 'spiral', 'micro')"
      )
    }
    #expect(try db.viewSettings() == ViewSettings())
    let after = try db.setViewSettings(showArchived: true)
    #expect(after == ViewSettings(showArchived: true))
    #expect(try storedRow(db)?["arrangement"] == .some("spiral"))
    #expect(try storedRow(db)?["quietThreads"] == .some("micro"))
    #expect(
      try viewChanges(db).filter { $0.op == "update" }.compactMap(\.column).sorted() == [
        "showArchived", "updatedAt",
      ])
  }

  /// A row an older build wrote (`tiny`, no density) that the migration has not seen, such as one a
  /// remote change brought in: a set writes no density, and keeps one that is there.
  @Test func aSetWritesNoDensity() throws {
    let db = try WorkspaceDatabase.temporary()
    try db.write { c in
      try c.execute("SET LOCAL b4app.replaying = 'on'")
      try c.execute("INSERT INTO \"viewSettings\" (\"id\", \"quietThreads\") VALUES ('view', 'tiny')")
    }
    #expect(try db.viewSettings() == ViewSettings())
    #expect(try db.setViewSettings(showArchived: true) == ViewSettings(showArchived: true))
    #expect(try storedRow(db)?["density"] == .some(nil))
    #expect(try storedRow(db)?["quietThreads"] == .some("tiny"))
    #expect(try viewChanges(db).filter { $0.column == "density" }.isEmpty)
    // A density that is stored is kept.
    let newer = try WorkspaceDatabase.temporary()
    try newer.write { c in
      try c.execute("SET LOCAL b4app.replaying = 'on'")
      try c.execute(
        "INSERT INTO \"viewSettings\" (\"id\", \"quietThreads\", \"density\") VALUES ('view', 'tiny', 'huge')"
      )
    }
    #expect(try newer.setViewSettings(showArchived: true) == ViewSettings(showArchived: true))
    #expect(try storedRow(newer)?["density"] == .some("huge"))
    #expect(try storedRow(newer)?["quietThreads"] == .some("tiny"))
  }

  /// Nothing here reads or sets `quietThreads` now, but an older build on another device may: a synced
  /// value lands in its column, stays there, clocked, through a set of another field, and is never
  /// logged for pushing back.
  @Test func settingAnotherFieldLeavesTheStoredColumn() throws {
    let db = try joined()
    let at = stamp(epochMillis() - 10_000, phone)
    let applied = try db.applyRemote(
      [
        RemoteChange(
          deviceId: phone, hlc: at, table: "viewSettings", rowId: "view", op: "insert", column: nil,
          value: ["id": "view", "arrangement": "byEnvironment", "quietThreads": "hidden"])
      ], ownDeviceId: mac, macDeviceIds: [mac], cursor: 1)
    #expect(applied.applied == 1 && applied.touchedViewSettings)
    #expect(try storedRow(db)?["quietThreads"] == .some("hidden"))
    #expect(try db.viewSettings() == ViewSettings(arrangement: .byEnvironment))

    let set = try db.setViewSettings(showArchived: true)
    #expect(set == ViewSettings(arrangement: .byEnvironment, showArchived: true))
    #expect(try storedRow(db)?["quietThreads"] == .some("hidden"))
    #expect(try db.columnClock(table: "viewSettings", rowId: "view", column: "quietThreads") == at)
    let logged = try viewChanges(db)
    #expect(logged.allSatisfy { $0.op == "update" })
    #expect(Set(logged.compactMap(\.column)) == ["showArchived", "updatedAt"])
  }

  /// Migration 0015 rewrites the old sidebar values into `quietThreads` and `density`, logging and
  /// clocking nothing.
  @Test(arguments: [
    (old: "small" as String?, quietThreads: "shown" as String?, density: "normal" as String?),
    (old: "tiny", quietThreads: "shown", density: "dense"),
    (old: "collapsed", quietThreads: "collapsed", density: "normal"),
    (old: "hidden", quietThreads: "hidden", density: "normal"),
    (old: nil, quietThreads: nil, density: nil),
  ])
  func theMigrationConvertsEachOldValue(
    _ row: (old: String?, quietThreads: String?, density: String?)
  ) throws {
    let root =
      try AgentProtocolResourceFixture.physicalTemporaryDirectory()
      + "view-density-migration-" + UUID().uuidString
    try FileManager.default.createDirectory(
      atPath: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(atPath: root) }
    let endpoint = try EphemeralPostgres.endpoint()
    let lib = try LibPQ.load(binDir: endpoint.binDir!)
    let raw = try PostgresConnection(
      lib: lib,
      connectionString:
        "host=\(endpoint.socketDir) port=\(endpoint.port) dbname=\(endpoint.database) user=\(NSUserName())")
    _ = try Migrator.applied(raw)
    for file in try Migrator.files() where file.name < "0015" {
      try raw.execute(file.sql)
      try raw.execute(
        "INSERT INTO \"schemaMigrations\" (\"name\", \"appliedAt\") VALUES ($1, 'then')", [file.name])
    }
    // The row an older build wrote, logged and clocked as it would have been.
    try raw.execute(
      "INSERT INTO \"viewSettings\" (\"id\", \"arrangement\", \"quietThreads\") VALUES ('view', 'byEnvironment', $1)",
      [row.old])
    func state() throws -> (changes: String?, clocks: String?) {
      let changes = try raw.execute("SELECT count(*)::text AS n FROM \"changes\"").rows.first?.text("n")
      let clocks = try raw.execute(
        "SELECT string_agg(\"table\" || '.' || \"rowId\" || '.' || \"column\" || '=' || \"hlc\", ',' ORDER BY \"table\", \"rowId\", \"column\") AS c FROM \"columnClocks\""
      ).rows.first?.text("c")
      return (changes, clocks)
    }
    let before = try state()
    #expect(before.changes == "1")

    let db = try WorkspaceDatabase(
      endpoint: endpoint, binDir: endpoint.binDir!, backupDirectory: root + "/backups")
    let outcome = Result<Void, any Error> { () throws -> Void in
      let ledger = try db.appliedMigrations()
      #expect(ledger.contains("0015_density") && ledger.last == "0018_background_tasks")
      #expect(ledger == AgentProtocolFoundationFixture.migrations)
      let stored = try #require(try storedRow(db))
      #expect(stored["quietThreads"] == .some(row.quietThreads))
      #expect(stored["density"] == .some(row.density))
      #expect(stored["arrangement"] == .some("byEnvironment"))
      let after = try state()
      #expect(after.changes == before.changes && after.clocks == before.clocks)
      // The migration leaves replaying off: a later write is logged.
      _ = try db.setViewSettings(showArchived: true)
      #expect(try viewChanges(db).contains { $0.op == "update" && $0.column == "showArchived" })
    }
    switch outcome {
    case .success: try db.close()
    case .failure: try? db.close()
    }
    try outcome.get()
  }

  @Test func viewSettingsSurviveBackupAndRestore() throws {
    let source = try WorkspaceDatabase.temporary()
    let set = try source.setViewSettings(arrangement: .byEnvironment, showArchived: true)
    // The columns this build does not read, `quietThreads` logged and clocked as an older build's set was.
    try source.write { _ = try $0.execute("UPDATE \"viewSettings\" SET \"quietThreads\" = 'hidden'") }
    #expect(try source.columnClock(table: "viewSettings", rowId: "view", column: "quietThreads") != nil)
    let path =
      try AgentProtocolResourceFixture.physicalTemporaryDirectory()
      + "b4export-\(UUID().uuidString.prefix(6)).jsonl"
    defer { try? FileManager.default.removeItem(atPath: path) }
    try source.write { c in
      try c.execute("SET LOCAL b4app.replaying = 'on'")
      try c.execute("UPDATE \"viewSettings\" SET \"density\" = 'dense'")
    }
    let summary = try source.export(to: path)
    #expect(try source.tableCounts()["viewSettings"] == 1)

    let target = try WorkspaceDatabase.temporary()
    #expect(try target.restore(from: path).rows == summary.rows)
    #expect(try target.viewSettings() == set)
    #expect(try storedRow(target) == storedRow(source))
    #expect(try storedRow(target)?["quietThreads"] == .some("hidden"))
    #expect(try storedRow(target)?["density"] == .some("dense"))
    #expect(try target.changes(after: 0) == source.changes(after: 0))
    for column in ["arrangement", "quietThreads", "showArchived", "updatedAt"] {
      #expect(
        try target.columnClock(table: "viewSettings", rowId: "view", column: column)
          == source.columnClock(table: "viewSettings", rowId: "view", column: column))
    }
  }

  /// A store whose only row is its view settings counts as empty to a restore (it has no connections),
  /// so the archive's `view` row replaces the local one instead of colliding with it.
  @Test func aRestoreOntoAStoreWithOnlyViewSettingsTakesTheArchivedRow() throws {
    let source = try WorkspaceDatabase.temporary()
    _ = try source.insertConnection(Connection(id: "c1", kind: .codex, label: "Codex", target: "/bin/codex"))
    let archived = try source.setViewSettings(arrangement: .byEnvironment)
    let path =
      try AgentProtocolResourceFixture.physicalTemporaryDirectory()
      + "b4export-\(UUID().uuidString.prefix(6)).jsonl"
    defer { try? FileManager.default.removeItem(atPath: path) }
    let summary = try source.export(to: path)

    let target = try WorkspaceDatabase.temporary()
    _ = try target.setViewSettings(showArchived: true)
    #expect(try target.restore(from: path).rows == summary.rows)
    #expect(try target.viewSettings() == archived)
    #expect(try storedRow(target) == storedRow(source))
    #expect(try target.listConnections().map(\.id) == ["c1"])
  }

  /// An archive with no view settings (written before any were set) leaves the local row, its clocks and
  /// its changes in place (D-208's follow-up): the changes move after the archive's, so they still push.
  @Test func aRestoreOfAnArchiveWithoutViewSettingsKeepsTheLocalRow() throws {
    let source = try WorkspaceDatabase.temporary()
    _ = try source.insertConnection(Connection(id: "c1", kind: .codex, label: "Codex", target: "/bin/codex"))
    let path =
      try AgentProtocolResourceFixture.physicalTemporaryDirectory()
      + "b4export-\(UUID().uuidString.prefix(6)).jsonl"
    defer { try? FileManager.default.removeItem(atPath: path) }
    let summary = try source.export(to: path)
    #expect(try source.tableCounts()["viewSettings"] == 0)

    let target = try WorkspaceDatabase.temporary()
    let local = try target.setViewSettings(arrangement: .byEnvironment, showArchived: true)
    let localRow = try storedRow(target)
    let localChanges = try viewChanges(target)
    #expect(!localChanges.isEmpty)
    var clocks: [String: String] = [:]
    for column in ["arrangement", "showArchived", "updatedAt"] {
      clocks[column] = try #require(
        try target.columnClock(table: "viewSettings", rowId: "view", column: column))
    }
    #expect(try target.restore(from: path).rows == summary.rows)
    #expect(try target.viewSettings() == local)
    #expect(try storedRow(target) == localRow)
    #expect(try target.listConnections().map(\.id) == ["c1"])
    for column in ["arrangement", "showArchived", "updatedAt"] {
      #expect(try target.columnClock(table: "viewSettings", rowId: "view", column: column) == clocks[column])
    }
    // The kept changes follow the archive's, in their order, unsynced, and the sequence continues after.
    let all = try target.changes(after: 0)
    let kept = all.filter { $0.table == "viewSettings" }
    let restored = all.filter { $0.table != "viewSettings" }
    #expect(kept.map(\.hlc) == localChanges.map(\.hlc))
    #expect(kept.allSatisfy { !$0.synced })
    let lastRestored = try #require(restored.map(\.seq).max())
    #expect(try #require(kept.first).seq > lastRestored)
    _ = try target.setViewSettings(arrangement: .needsYouFirst)
    #expect(try target.changes(after: 0).last?.seq ?? 0 > kept.last?.seq ?? 0)
  }

  /// A set of an equal value stamps `updatedAt` and logs only that column; the phone's mirror does the
  /// same (`MirrorViewSettingsTests`).
  @Test func anEqualValueSetStampsOnlyUpdatedAt() throws {
    let db = try WorkspaceDatabase.temporary()
    try seedViewSettings(db)
    let before = try viewChanges(db).count
    #expect(try db.setViewSettings(arrangement: .byEnvironment) == ViewSettings(arrangement: .byEnvironment))
    let logged = try viewChanges(db).dropFirst(before)
    #expect(logged.map(\.column) == ["updatedAt"])
    #expect(logged.allSatisfy { $0.op == "update" })
  }
}
