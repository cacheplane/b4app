import Foundation
import Synchronization
import Testing
import WorkspaceClient
import WorkspaceProtocol
import WorkspaceSync

@testable import WorkspaceMirror

private let phoneId = "phone-1"
private let macId = "mac-1"

private let link = MirrorLink(
  hubURL: "http://localhost:8080", deviceId: phoneId, deviceName: "Brian's iPhone",
  tokenRef: "secret:hub-token", orgSlug: "cacheplane", username: "blove")

private func linkedStore() throws -> MirrorStore {
  let store = try MirrorStore.inMemory()
  try store.saveLink(link)
  return store
}

/// A view settings change pulled from the hub, from the Mac unless `deviceId` says otherwise.
private func pulled(
  _ op: String, column: String? = nil, value: JSONValue?, hlc: String, deviceId: String = macId
) -> StoredChange {
  StoredChange(
    hubSeq: 700, deviceId: deviceId, deviceSeq: 700, wall: Int(HLC(rawValue: hlc)?.millis ?? 0),
    table: "viewSettings", rowId: ViewSettings.rowId, op: op, column: column, value: value, hlc: hlc)
}

/// The Mac's clock at `millis`.
private func hlc(_ millis: UInt64) -> String { HLC(millis: millis, counter: 0, deviceId: macId).rawValue }

/// The row's stored cell for `column`, as text, exactly as the mirror holds it (nil for NULL).
private func stored(_ store: MirrorStore, _ column: String) throws -> String? {
  let cell = try store.locked {
    try store.query(
      "SELECT \(MirrorStore.quote(column)) AS \"v\" FROM \"viewSettings\" WHERE \"id\" = 'view'"
    ).first?["v"]
  }
  switch cell {
  case .text(let text)?: return text
  case .integer(let value)?: return String(value)
  default: return nil
  }
}

private func settingsEvent(_ events: AsyncStream<EventEnvelope>) async throws -> ViewSettings? {
  for await envelope in events where envelope.event.kind == .viewSettingsChanged {
    return try envelope.event.payload["settings"]?.decode(ViewSettings.self)
  }
  return nil
}

@Suite(.timeLimit(.minutes(1))) struct MirrorViewSettingsTests {
  @Test func aFreshMirrorReadsDefaults() async throws {
    let store = try MirrorStore.inMemory()
    #expect(try store.viewSettings() == ViewSettings())
    #expect(try store.rowCount("viewSettings") == 0)

    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0"))
    _ = try await client.ready()
    #expect(try await client.request(ViewSettingsGet.self, EmptyParams()) == ViewSettings())
    // Reading writes nothing.
    #expect(try store.rowCount("viewSettings") == 0)
    #expect(store.outboxCount == 0)
    await client.close()
  }

  @Test func settingOnThePhoneQueuesOneOutboxChangePerColumn() throws {
    let store = try linkedStore()
    let first = try store.setViewSettings(showArchived: true)
    #expect(first == ViewSettings(showArchived: true))
    #expect(try store.viewSettings() == first)

    // The row is missing, so the first write is one insert of the key and what it set.
    let insert = try #require(try store.outbox(limit: 10).first)
    #expect(store.outboxCount == 1)
    #expect(insert.op == "insert" && insert.table == "viewSettings" && insert.rowId == "view")
    #expect(insert.column == nil)
    let row = try #require(insert.value?.objectValue)
    #expect(Set(row.keys) == ["id", "showArchived", "updatedAt"])
    #expect(row["id"] == "view" && row["showArchived"] == .bool(true))
    #expect(try stored(store, "showArchived") == "1")
    for column in ["id", "showArchived", "updatedAt"] {
      #expect(try store.columnClock(table: "viewSettings", rowId: "view", column: column) == insert.hlc)
    }
    for column in ["arrangement", "quietThreads", "density"] {
      #expect(try store.columnClock(table: "viewSettings", rowId: "view", column: column) == nil)
      #expect(try stored(store, column) == nil)
    }

    // Then one update per changed column, all at one clock.
    let second = try store.setViewSettings(arrangement: .byEnvironment, showArchived: false)
    #expect(second == ViewSettings(arrangement: .byEnvironment, showArchived: false))
    let updates = Array(try store.outbox(limit: 10).dropFirst())
    #expect(updates.allSatisfy { $0.op == "update" && $0.table == "viewSettings" && $0.rowId == "view" })
    #expect(updates.compactMap(\.column).filter { $0 != "updatedAt" } == ["arrangement", "showArchived"])
    #expect(updates.filter { $0.column == "updatedAt" }.count <= 1)
    #expect(updates.first { $0.column == "arrangement" }?.value == "byEnvironment")
    #expect(updates.first { $0.column == "showArchived" }?.value == .bool(false))
    #expect(Set(updates.map(\.hlc)).count == 1)
    #expect(try stored(store, "showArchived") == "0")

    // A write of an equal value stamps `updatedAt` only, as the Mac's does (D-208's follow-up). The
    // outbox folds it into an `updatedAt` update still queued, so the queued value is what is checked.
    let before = try stored(store, "updatedAt")
    let columns = try store.outbox(limit: 20).map(\.column)
    usleep(2000)  // `updatedAt` is in milliseconds: let it move.
    #expect(try store.setViewSettings(arrangement: .byEnvironment) == second)
    let after = try #require(try stored(store, "updatedAt"))
    #expect(after != before)
    let queued = try store.outbox(limit: 20)
    #expect(queued.last { $0.column == "updatedAt" }?.value == .string(after))
    #expect(Set(queued.map(\.column)) == Set(columns + ["updatedAt"]))
    #expect(queued.filter { $0.column == "arrangement" }.count == 1)
    // A write with no field queues nothing.
    let count = store.outboxCount
    #expect(try store.setViewSettings() == second)
    #expect(store.outboxCount == count)
    #expect(try stored(store, "updatedAt") == after)
  }

  @Test func aPulledChangeUpdatesTheMirrorAndEmitsChanged() async throws {
    let store = try MirrorStore.inMemory()
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    let events = await client.events()

    // The shared fixture: an insert of the row, then an update of `quietThreads`, which is stored and
    // read by nothing.
    let batch = try store.apply(Array(try fixtureAsStored().filter { $0.table == "viewSettings" }))
    #expect(batch.touchedViewSettings)
    #expect(batch.skipped == 0)
    #expect(try stored(store, "quietThreads") == "collapsed")
    #expect(try store.viewSettings() == ViewSettings())
    transport.publish(batch)
    #expect(try await settingsEvent(events) == ViewSettings())

    let changed = try store.apply([
      pulled("update", column: "showArchived", value: true, hlc: macClock.next().rawValue)
    ])
    #expect(changed.touchedViewSettings)
    #expect(try store.viewSettings() == ViewSettings(showArchived: true))
    transport.publish(changed)
    #expect(try await settingsEvent(events) == ViewSettings(showArchived: true))
    #expect(store.outboxCount == 0)

    // A pulled update to null is an update: the field reads as its default again.
    let cleared = try store.apply([
      pulled("update", column: "showArchived", value: .null, hlc: macClock.next().rawValue)
    ])
    #expect(cleared.touchedViewSettings)
    #expect(try store.viewSettings() == ViewSettings())

    // A batch that does not touch the row says so.
    #expect(!(try store.apply(Array(try fixtureAsStored().prefix(2)))).touchedViewSettings)
    await client.close()
  }

  /// A snapshot or resync may deliver the row as updates with no insert; the row is created then.
  @Test func aPulledUpdateWithoutAnInsertCreatesTheRow() throws {
    let store = try MirrorStore.inMemory()
    let hlc = macClock.next().rawValue
    let batch = try store.apply([pulled("update", column: "arrangement", value: "byEnvironment", hlc: hlc)])
    #expect(batch.touchedViewSettings && batch.skipped == 0)
    #expect(try store.viewSettings() == ViewSettings(arrangement: .byEnvironment))
    #expect(try store.columnClock(table: "viewSettings", rowId: "view", column: "arrangement") == hlc)
    #expect(try store.columnClock(table: "viewSettings", rowId: "view", column: "showArchived") == nil)

    // Only the one row, and never its key.
    let other = try store.apply([
      StoredChange(
        hubSeq: 701, deviceId: macId, deviceSeq: 701, wall: 0, table: "viewSettings", rowId: "other",
        op: "update", column: "arrangement", value: "byEnvironment", hlc: macClock.next().rawValue),
      pulled("update", column: "id", value: "other", hlc: macClock.next().rawValue),
    ])
    #expect(other.skipped == 2 && !other.touchedViewSettings)
    #expect(try store.rowCount("viewSettings") == 1)
  }

  /// A `quietThreads` an older build wrote, whichever value, is stored as it came and read by nothing.
  @Test(arguments: ["tiny", "hidden"])
  func aPulledQuietThreadsIsStoredAndReadByNothing(_ value: String) async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply([
      pulled("update", column: "quietThreads", value: .string(value), hlc: macClock.next().rawValue)
    ])
    #expect(try store.viewSettings() == ViewSettings())
    #expect(try stored(store, "quietThreads") == value)

    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0"))
    _ = try await client.ready()
    #expect(try await client.request(ViewSettingsGet.self, EmptyParams()) == ViewSettings())
    // Reading the settings writes nothing back.
    #expect(store.outboxCount == 0)
    #expect(try stored(store, "quietThreads") == value)
    await client.close()
  }

  /// Nothing here reads or sets `quietThreads` now, but an older build on another device may: a pulled
  /// value lands in its column, stays there, clocked, through a set of another field, and is never
  /// queued for pushing back.
  @Test func settingAnotherFieldLeavesTheStoredColumn() throws {
    let store = try linkedStore()
    let at = macClock.next().rawValue
    let batch = try store.apply([
      pulled(
        "insert", value: ["id": "view", "arrangement": "byEnvironment", "quietThreads": "hidden"], hlc: at)
    ])
    #expect(batch.touchedViewSettings && batch.skipped == 0)
    #expect(try stored(store, "quietThreads") == "hidden")
    #expect(try store.viewSettings() == ViewSettings(arrangement: .byEnvironment))

    let set = try store.setViewSettings(showArchived: true)
    #expect(set == ViewSettings(arrangement: .byEnvironment, showArchived: true))
    #expect(try stored(store, "quietThreads") == "hidden")
    #expect(try store.columnClock(table: "viewSettings", rowId: "view", column: "quietThreads") == at)
    let queued = try store.outbox(limit: 10)
    #expect(queued.allSatisfy { $0.op == "update" })
    #expect(Set(queued.compactMap(\.column)) == ["showArchived", "updatedAt"])
  }

  @Test func changingShowArchivedOnThePhoneLeavesTinyStored() async throws {
    let store = try linkedStore()
    _ = try store.apply([
      pulled("update", column: "quietThreads", value: "tiny", hlc: macClock.next().rawValue),
      pulled("update", column: "arrangement", value: "grid", hlc: macClock.next().rawValue),
    ])
    let writes = Mutex(0)
    let transport = MirrorTransport(
      store: store, version: "0.2.0", onLocalWrite: { writes.withLock { $0 += 1 } })
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    let events = await client.events()
    var n = 0
    func options() -> RequestOptions {
      n += 1
      return RequestOptions(operationId: "op-\(n)")
    }

    let result = try await client.request(
      ViewSettingsSet.self, .init(showArchived: true), options: options())
    // An unknown arrangement reads as the default; the stored tiny is not read.
    #expect(result == ViewSettings(showArchived: true))
    #expect(try await settingsEvent(events) == result)
    #expect(writes.withLock { $0 } == 1)

    let queued = try store.outbox(limit: 10)
    #expect(queued.allSatisfy { $0.op == "update" })
    #expect(queued.compactMap(\.column).filter { $0 != "updatedAt" } == ["showArchived"])
    #expect(try stored(store, "quietThreads") == "tiny")
    #expect(try stored(store, "density") == nil)
    #expect(try stored(store, "arrangement") == "grid")

    // A write that changes nothing announces nothing: the next event is the next real change.
    _ = try await client.request(ViewSettingsSet.self, .init(showArchived: true), options: options())
    let changed = try await client.request(
      ViewSettingsSet.self, .init(arrangement: .byEnvironment), options: options())
    #expect(try await settingsEvent(events) == changed)
    #expect(changed == ViewSettings(arrangement: .byEnvironment, showArchived: true))
    await client.close()
  }

  /// A density a device pulled is stored, still clocked and merged, and read by nothing.
  @Test func aPulledDensityIsStoredAndReadByNothing() throws {
    let store = try linkedStore()
    _ = try store.apply([
      pulled("update", column: "density", value: "dense", hlc: macClock.next().rawValue)
    ])
    #expect(try stored(store, "density") == "dense")
    #expect(try store.viewSettings() == ViewSettings())
    #expect(try store.setViewSettings(showArchived: true) == ViewSettings(showArchived: true))
    #expect(try stored(store, "density") == "dense")
    #expect(!(try store.outbox(limit: 10)).contains { $0.column == "density" })
  }

  @Test func anUnavailableMirrorRefusesViewSettingsWrites() async throws {
    let store = try MirrorStore.inMemory()
    let client = WorkspaceClient(
      transport: MirrorTransport(store: store, version: "0.2.0", unavailable: "Kept for its edits."))
    _ = try await client.ready()
    #expect(try await client.request(ViewSettingsGet.self, EmptyParams()) == ViewSettings())
    let refused = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        ViewSettingsSet.self, .init(showArchived: true), options: RequestOptions(operationId: "op-1"))
    }
    #expect(refused?.code == .endpointUnavailable)
    #expect(store.outboxCount == 0)
    await client.close()
  }

  enum Order: String, CaseIterable { case phoneFirst, macFirst }

  /// Two devices each create the row before seeing the other's, each setting a different field. The
  /// phone's insert carries and clocks only what it set, and a pulled insert's null or absent column is
  /// "not set", so neither overwrites the other's setting, whichever clock is newer and whichever
  /// arrives first, and whether the Mac's insert names the unset field as null or leaves it out.
  @Test(arguments: Order.allCases, [(false, false), (false, true), (true, false), (true, true)])
  func firstInsertsOnTwoDevicesKeepBothSettings(order: Order, mac: (isNewer: Bool, sendsNull: Bool)) throws {
    let macIsNewer = mac.isNewer
    let store = try linkedStore()
    var macRow: [String: JSONValue] = [
      "id": "view", "arrangement": "byEnvironment", "updatedAt": "2026-11-11T12:00:00.000Z",
    ]
    if mac.sendsNull {
      macRow["quietThreads"] = .null
      macRow["showArchived"] = .null
    }
    let macInsert: (String) -> StoredChange = { hlc in pulled("insert", value: .object(macRow), hlc: hlc) }
    var macHLC = ""
    switch order {
    case .phoneFirst:
      // Offline: the phone has never seen the Mac's row.
      _ = try store.setViewSettings(showArchived: true)
      let phoneHLC = try store.outbox(limit: 1).first?.hlc ?? ""
      let phone = try #require(HLC(rawValue: phoneHLC))
      macHLC =
        HLC(millis: macIsNewer ? phone.millis + 10 : phone.millis - 10, counter: 0, deviceId: macId).rawValue
      #expect(try store.apply([macInsert(macHLC)]).touchedViewSettings)
    case .macFirst:
      let now = UInt64(Date().timeIntervalSince1970 * 1000)
      macHLC = HLC(millis: macIsNewer ? now + 10_000 : now - 10_000, counter: 0, deviceId: macId).rawValue
      _ = try store.apply([macInsert(macHLC)])
      _ = try store.setViewSettings(showArchived: true)
    }

    #expect(try store.viewSettings() == ViewSettings(arrangement: .byEnvironment, showArchived: true))
    #expect(try store.columnClock(table: "viewSettings", rowId: "view", column: "arrangement") == macHLC)
    #expect(try store.columnClock(table: "viewSettings", rowId: "view", column: "quietThreads") == nil)
    let own = try #require(try store.outbox(limit: 10).first)
    #expect(try store.columnClock(table: "viewSettings", rowId: "view", column: "showArchived") == own.hlc)
    if order == .phoneFirst {
      #expect(own.op == "insert")
      let keys = Set(try #require(own.value?.objectValue).keys)
      #expect(!keys.contains("arrangement") && !keys.contains("quietThreads"))
    } else {
      #expect(own.op == "update" && own.column == "showArchived")
    }

    // The phone's own change coming back from the hub, and a snapshot that replays the unsent edit
    // over the Mac's row, leave both settings in place.
    _ = try store.apply([
      StoredChange(
        hubSeq: 800, deviceId: phoneId, deviceSeq: own.deviceSeq, wall: own.wall, table: own.table,
        rowId: own.rowId, op: own.op, column: own.column, value: own.value, hlc: own.hlc)
    ])
    try store.applySnapshot(
      SnapshotResponse(
        changes: [macInsert(macHLC)],
        clocks: [
          ColumnClock(table: "viewSettings", rowId: "view", column: "id", hlc: macHLC),
          ColumnClock(table: "viewSettings", rowId: "view", column: "arrangement", hlc: macHLC),
          ColumnClock(table: "viewSettings", rowId: "view", column: "updatedAt", hlc: macHLC),
        ], next: 900))
    #expect(try store.viewSettings() == ViewSettings(arrangement: .byEnvironment, showArchived: true))
  }
}
