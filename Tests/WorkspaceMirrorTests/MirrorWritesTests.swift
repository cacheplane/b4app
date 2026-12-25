import Foundation
import Synchronization
import Testing
import WorkspaceProtocol
import WorkspaceSync

@testable import WorkspaceMirror

private let phoneId = "phone-1"
private let macId = "mac-1"

private let link = MirrorLink(
  hubURL: "http://localhost:8080", deviceId: phoneId, deviceName: "Brian's iPhone",
  tokenRef: "secret:hub-token",
  orgSlug: "cacheplane", username: "blove")

/// The shared fixture's connection, thread, and turns, with the phone's link saved.
private func linkedStore(prefix: Int = 4) throws -> MirrorStore {
  let store = try MirrorStore.inMemory()
  try store.saveLink(link)
  _ = try store.apply(Array(try fixtureAsStored().prefix(prefix)))
  return store
}

private func clock(_ text: String?) throws -> HLC { try #require(text.flatMap(HLC.init(rawValue:))) }

/// A change pulled from the hub, stamped with `hlc`.
private func pulled(
  _ table: String, _ rowId: String, _ op: String, column: String? = nil, value: JSONValue? = nil,
  deviceId: String = macId, hlc: HLC
) -> StoredChange {
  StoredChange(
    hubSeq: 500, deviceId: deviceId, deviceSeq: 500, wall: Int(hlc.millis), table: table, rowId: rowId,
    op: op,
    column: column, value: value, hlc: hlc.rawValue)
}

@Suite struct MirrorWritesTests {
  /// thread-1 with one task that failed (exited) at 2026-12-14T10:00:00.000Z.
  private func storeWithFailedTask() throws -> MirrorStore {
    let store = try linkedStore()
    _ = try store.apply([
      change(
        "backgroundTasks", "task-1", "insert",
        value: try JSONValue(
          encoding: BackgroundTask(
            id: "task-1", threadId: "thread-1", runtime: "claude", nativeId: "native-1",
            status: "failed", endReason: "exited", startedAt: "2026-12-14T09:00:00.000Z",
            endedAt: "2026-12-14T10:00:00.000Z", updatedAt: "2026-12-14T10:00:00.000Z")))
    ])
    return store
  }

  @Test func tasksSeenAtIsWrittenQueuedAndClearsTheFailedCount() throws {
    let store = try storeWithFailedTask()
    #expect(try store.thread(id: "thread-1")?.activity?.failedTasks == 1)
    let seen = try store.updateThread(
      id: "thread-1", title: nil, pinned: nil, archived: nil, tasksSeenAt: "2026-12-14T10:05:00.000Z")
    #expect(seen?.tasksSeenAt == "2026-12-14T10:05:00.000Z" && seen?.activity?.failedTasks == 0)
    let queued = try store.outbox(limit: 10)
    #expect(queued.map(\.column) == ["tasksSeenAt"] && queued.first?.value == "2026-12-14T10:05:00.000Z")
  }

  @Test func tasksSeenAtNeverMovesBack() throws {
    let store = try storeWithFailedTask()
    _ = try store.updateThread(
      id: "thread-1", title: nil, pinned: nil, archived: nil, tasksSeenAt: "2026-12-14T10:05:00.000Z")
    let before = store.outboxCount
    let again = try store.updateThread(
      id: "thread-1", title: nil, pinned: nil, archived: nil, tasksSeenAt: "2026-12-14T10:01:00.000Z")
    #expect(again?.tasksSeenAt == "2026-12-14T10:05:00.000Z" && store.outboxCount == before)
    // A pulled write with an older clock loses to the phone's; one with a newer clock wins.
    // Stamps are taken from the phone's own, so neither can tie with it or fall outside the clamp.
    let local = try clock(
      try store.columnClock(table: "threads", rowId: "thread-1", column: "tasksSeenAt"))
    let olderStamp = HLC(millis: local.millis - 1, counter: 0, deviceId: macId)
    let newerStamp = HLC(millis: local.millis + 1, counter: 0, deviceId: macId)
    let older = try store.apply([
      change(
        "threads", "thread-1", "update", column: "tasksSeenAt", value: "2026-12-14T09:00:00.000Z",
        hlc: olderStamp.rawValue)
    ])
    #expect(older.touchedThreadIds.isEmpty)
    #expect(try store.thread(id: "thread-1")?.tasksSeenAt == "2026-12-14T10:05:00.000Z")
    let newer = try store.apply([
      change(
        "threads", "thread-1", "update", column: "tasksSeenAt", value: "2026-12-14T12:00:00.000Z",
        hlc: newerStamp.rawValue)
    ])
    #expect(newer.touchedThreadIds == ["thread-1"])
    #expect(try store.thread(id: "thread-1")?.tasksSeenAt == "2026-12-14T12:00:00.000Z")
  }

  @Test func tasksSeenAtIsStoredInTheShapeNowWrites() throws {
    let store = try storeWithFailedTask()
    let plain = try store.updateThread(
      id: "thread-1", title: nil, pinned: nil, archived: nil, tasksSeenAt: "2026-12-14T10:05:00Z")
    #expect(plain?.tasksSeenAt == "2026-12-14T10:05:00.000Z")
    #expect(try store.outbox(limit: 10).last?.value == "2026-12-14T10:05:00.000Z")
    let offset = try store.updateThread(
      id: "thread-1", title: nil, pinned: nil, archived: nil, tasksSeenAt: "2026-12-14T11:05:00+01:00")
    // The same instant as the stored one: nothing moves, nothing queues.
    #expect(offset?.tasksSeenAt == "2026-12-14T10:05:00.000Z" && store.outboxCount == 1)
    let fresh = try storeWithFailedTask()
    let shifted = try fresh.updateThread(
      id: "thread-1", title: nil, pinned: nil, archived: nil, tasksSeenAt: "2026-12-14T11:05:00+01:00")
    #expect(shifted?.tasksSeenAt == "2026-12-14T10:05:00.000Z")
    #expect(try fresh.outbox(limit: 10).first?.value == "2026-12-14T10:05:00.000Z")
  }

  @Test func tasksSeenAtThatIsNotATimeIsRefusedAndWritesNothing() throws {
    let store = try storeWithFailedTask()
    let before = store.outboxCount
    let error = #expect(throws: WorkspaceError.self) {
      try store.updateThread(
        id: "thread-1", title: "Renamed", pinned: nil, archived: nil, tasksSeenAt: "yesterday")
    }
    #expect(error?.code == .protocolInvalid && error?.details?["reason"] == "invalid_timestamp")
    #expect(store.outboxCount == before)
    #expect(try store.thread(id: "thread-1")?.title != "Renamed")
  }

  @Test func localEditAppliesAtOnceAndQueues() throws {
    let store = try linkedStore()
    let before = try #require(try store.thread(id: "thread-1"))
    let edited = try #require(
      try store.updateThread(id: "thread-1", title: "From phone", pinned: nil, archived: nil))
    #expect(edited.title == "From phone")
    #expect(edited.activity != nil)
    // A phone edit leaves the Mac-only `updatedAt` alone.
    #expect(edited.updatedAt == before.updatedAt)
    #expect(try store.thread(id: "thread-1")?.title == "From phone")

    let queued = try store.outbox(limit: 10)
    #expect(queued.count == 1)
    let first = try #require(queued.first)
    #expect(first.deviceSeq == 1)
    #expect(first.table == "threads" && first.rowId == "thread-1" && first.op == "update")
    #expect(first.column == "title" && first.value == "From phone")
    let stamp = try clock(first.hlc)
    #expect(stamp.deviceId == phoneId)
    #expect(first.wall == Int(stamp.millis))
    #expect(store.outboxCount == 1)
    #expect(try store.columnClock(table: "threads", rowId: "thread-1", column: "title") == stamp.rawValue)

    // Two columns in one write share one clock; an unchanged value queues nothing.
    _ = try store.updateThread(id: "thread-1", title: "From phone", pinned: true, archived: true)
    let all = try store.outbox(limit: 10)
    #expect(all.map(\.deviceSeq) == [1, 2, 3])
    #expect(all.dropFirst().map(\.column) == ["pinned", "archived"])
    #expect(all.dropFirst().map(\.value) == [true, true])
    #expect(all[1].hlc == all[2].hlc)
    #expect(try clock(all[1].hlc) > stamp)
    #expect(try store.outbox(limit: 2).map(\.deviceSeq) == [1, 2])

    // Nothing to change, or no such thread: no clock, no outbox row.
    _ = try store.updateThread(id: "thread-1", title: nil, pinned: true, archived: nil)
    #expect(try store.updateThread(id: "missing", title: "x", pinned: nil, archived: nil) == nil)
    #expect(store.outboxCount == 3)
  }

  @Test func permissionChangeQueuesAnUpdate() throws {
    let store = try linkedStore()
    let edited = try #require(
      try store.updateThread(
        id: "thread-1", title: nil, pinned: nil, archived: nil, model: nil, permission: "plan"))
    #expect(edited.permission == "plan")
    let queued = try store.outbox(limit: 10)
    #expect(queued.count == 1)
    let row = try #require(queued.first)
    #expect(row.table == "threads" && row.rowId == "thread-1" && row.op == "update")
    #expect(row.column == "permission" && row.value == "plan")

    // A model and the same permission again: one more row, for the model alone.
    _ = try store.updateThread(
      id: "thread-1", title: nil, pinned: nil, archived: nil, model: "opus", permission: "plan")
    let all = try store.outbox(limit: 10)
    #expect(all.count == 2)
    #expect(all[1].column == "model" && all[1].value == "opus")
    #expect(try store.thread(id: "thread-1")?.model == "opus")
  }

  @Test func deviceSequenceNumbersAreNeverReused() throws {
    let path = NSTemporaryDirectory() + "mirror-\(UUID().uuidString.prefix(8)).sqlite"
    defer { MirrorStoreTests.remove(path) }
    var three: HLC?
    do {
      let store = try MirrorStore(path: path)
      try store.saveLink(link)
      _ = try store.apply(Array(try fixtureAsStored().prefix(2)))
      _ = try store.updateThread(id: "thread-1", title: "One", pinned: nil, archived: nil)
      // Handed to a push, so the next title is a row of its own rather than collapsing into it.
      #expect(try store.nextUpload(rows: 10, bytes: .max).map(\.deviceSeq) == [1])
      _ = try store.updateThread(id: "thread-1", title: "Two", pinned: nil, archived: nil)
      try store.completeUpload(through: 1, refused: 0)
      #expect(try store.outbox(limit: 10).map(\.deviceSeq) == [2])
      try store.completeUpload(through: 2, refused: 0)
      #expect(store.outboxCount == 0)
      _ = try store.updateThread(id: "thread-1", title: "Three", pinned: nil, archived: nil)
      #expect(try store.outbox(limit: 10).map(\.deviceSeq) == [3])
      three = try clock(try store.outbox(limit: 1).first?.hlc)
      try store.completeUpload(through: 3, refused: 0)
    }
    let reopened = try MirrorStore(path: path)
    _ = try reopened.updateThread(id: "thread-1", title: "Four", pinned: nil, archived: nil)
    let queued = try #require(try reopened.outbox(limit: 10).first)
    #expect(queued.deviceSeq == 4)
    // The reopened clock starts after the clocks it stored.
    #expect(try clock(queued.hlc) > #require(three))
  }

  @Test func pulledOlderEditLosesToALocalEdit() throws {
    let store = try linkedStore()
    _ = try store.updateThread(id: "thread-1", title: "Phone", pinned: nil, archived: nil)
    let local = try clock(try store.outbox(limit: 1).first?.hlc)
    let older = HLC(millis: local.millis - 1, counter: 0, deviceId: macId)
    let batch = try store.apply([
      pulled("threads", "thread-1", "update", column: "title", value: "Older Mac", hlc: older)
    ])
    #expect(try store.thread(id: "thread-1")?.title == "Phone")
    #expect(batch.touchedThreadIds.isEmpty)
    #expect(batch.skipped == 0)
    #expect(try store.columnClock(table: "threads", rowId: "thread-1", column: "title") == local.rawValue)

    // A newer one wins, advances the clock, and the next local stamp sorts after it.
    let newer = HLC(millis: local.millis + 1, counter: 0, deviceId: macId)
    let won = try store.apply([
      pulled("threads", "thread-1", "update", column: "title", value: "Newer Mac", hlc: newer)
    ])
    #expect(won.touchedThreadIds == ["thread-1"])
    #expect(try store.thread(id: "thread-1")?.title == "Newer Mac")
    #expect(try store.columnClock(table: "threads", rowId: "thread-1", column: "title") == newer.rawValue)
    _ = try store.updateThread(id: "thread-1", title: nil, pinned: true, archived: nil)
    #expect(try clock(try store.outbox(limit: 10).last?.hlc) > newer)
  }

  @Test func macOnlyColumnsApplyWithoutAClock() throws {
    let store = try linkedStore()
    _ = try store.updateThread(id: "thread-1", title: "Phone", pinned: nil, archived: nil)
    let local = try clock(try store.outbox(limit: 1).first?.hlc)
    let older = HLC(millis: local.millis - 1, counter: 0, deviceId: macId)
    // An older clock on a column the phone never writes still applies, as in M8a.
    _ = try store.apply([
      pulled("threads", "thread-1", "update", column: "context", value: "/tmp/x", hlc: older)
    ])
    #expect(try store.thread(id: "thread-1")?.context == "/tmp/x")
    // An insert of the whole row keeps the newer local title and takes the rest.
    var row = try #require(try fixtureAsStored()[1].value?.objectValue)
    row["nativeThreadId"] = "native-renamed"
    _ = try store.apply([pulled("threads", "thread-1", "insert", value: .object(row), hlc: older)])
    let thread = try #require(try store.thread(id: "thread-1"))
    #expect(thread.title == "Phone")
    #expect(thread.nativeThreadId == "native-renamed")
  }

  /// As the Mac's `merge`: an update of a row this mirror does not hold writes nothing, touches
  /// nothing, keeps no clock, and is not counted as skipped.
  @Test func anUpdateOfAMissingRowIsANoOp() throws {
    let store = try linkedStore()
    let batch = try store.apply([
      change("threads", "missing", "update", column: "title", value: "x"),
      change("threads", "missing", "update", column: "context", value: "/tmp"),
      change("runtimeRequests", "missing", "update", column: "state", value: "resolved"),
      change("environmentFolders", "missing", "update", column: "environmentId", value: "p1"),
      change("connections", "missing", "update", column: "label", value: "x"),
    ])
    #expect(batch == AppliedBatch())
    #expect(try store.columnClock(table: "threads", rowId: "missing", column: "title") == nil)
  }

  @Test func ownChangeComingBackIsANoOp() throws {
    let store = try linkedStore()
    _ = try store.updateThread(id: "thread-1", title: "Phone", pinned: nil, archived: nil)
    let pushed = try #require(try store.outbox(limit: 1).first)
    let before = try store.thread(id: "thread-1")
    let echo = StoredChange(
      hubSeq: 77, deviceId: phoneId, deviceSeq: pushed.deviceSeq, wall: pushed.wall, table: pushed.table,
      rowId: pushed.rowId, op: pushed.op, column: pushed.column, value: pushed.value, hlc: pushed.hlc)
    let batch = try store.apply([echo])
    #expect(batch == AppliedBatch())
    #expect(try store.thread(id: "thread-1") == before)
    #expect(store.outboxCount == 1)
    #expect(try store.columnClock(table: "threads", rowId: "thread-1", column: "title") == pushed.hlc)
  }

  @Test func aPulledClockFarAheadIsClamped() throws {
    let wall = Mutex<UInt64>(1_800_000_000_000)
    let store = try MirrorStore(path: ":memory:", wall: { wall.withLock { $0 } })
    try store.saveLink(link)
    _ = try store.apply(Array(try fixtureAsStored().prefix(2)))
    let ahead = HLC(millis: 1_800_000_000_000 + 3_600_000, counter: 7, deviceId: macId)
    _ = try store.apply([
      pulled("threads", "thread-1", "update", column: "title", value: "Future", hlc: ahead)
    ])
    #expect(try store.thread(id: "thread-1")?.title == "Future")
    let stored = try clock(try store.columnClock(table: "threads", rowId: "thread-1", column: "title"))
    #expect(stored == HLC(millis: 1_800_000_000_000, counter: 0, deviceId: macId))

    // A minute later the phone's edit wins over it.
    wall.withLock { $0 += 60_000 }
    _ = try store.updateThread(id: "thread-1", title: "Phone", pinned: nil, archived: nil)
    #expect(try store.thread(id: "thread-1")?.title == "Phone")
    #expect(try clock(try store.outbox(limit: 1).first?.hlc).millis == 1_800_000_060_000)
  }

  @Test func markReadAcceptsOnlyATerminalTurnNoOlderThanTheMarker() throws {
    let store = try linkedStore()
    _ = try store.apply([
      change(
        "turns", "turn-3", "insert",
        value: try JSONValue(
          encoding: Turn(
            id: "turn-3", threadId: "thread-1", operationId: "op-3", status: .terminal, outcome: .failed,
            createdAt: "2026-10-31T13:00:00Z", updatedAt: "2026-10-31T13:00:00Z")))
    ])
    let turns = try store.turns(threadId: "thread-1")
    let terminal = turns.filter { $0.status == .terminal }.sorted {
      ($0.createdAt, $0.id) < ($1.createdAt, $1.id)
    }
    #expect(terminal.count == 2)
    let (older, newer) = (terminal[0].id, terminal[1].id)

    // turn-2 is still running.
    #expect(try store.markRead(threadId: "thread-1", turnId: "turn-2")?.readTurnId == nil)
    #expect(try store.markRead(threadId: "thread-1", turnId: "no-such-turn")?.readTurnId == nil)
    #expect(store.outboxCount == 0)
    #expect(try store.markRead(threadId: "thread-1", turnId: newer)?.readTurnId == newer)
    #expect(try store.markRead(threadId: "thread-1", turnId: older)?.readTurnId == newer)
    #expect(try store.markRead(threadId: "thread-1", turnId: newer)?.readTurnId == newer)
    #expect(try store.outbox(limit: 10).map(\.value) == [.string(newer)])
    #expect(try store.markRead(threadId: "missing", turnId: newer) == nil)

    // Nil marks it unread again, and then an older turn is acceptable.
    #expect(try store.markRead(threadId: "thread-1", turnId: nil)?.readTurnId == nil)
    #expect(try store.markRead(threadId: "thread-1", turnId: older)?.readTurnId == older)
    // Nothing was sent in between, so the three marks share one queued row holding the last.
    let queued = try store.outbox(limit: 10)
    #expect(queued.map(\.deviceSeq) == [1])
    #expect(queued.map(\.column) == ["readTurnId"])
    #expect(queued.map(\.value) == [.string(older)])
  }

  @Test func saveDraftInsertsThenUpdatesColumnByColumn() throws {
    let store = try linkedStore()
    let first = try store.saveDraft(threadId: "thread-1", text: "half a thought")
    #expect(try store.draft(threadId: "thread-1") == first)
    let insert = try #require(try store.outbox(limit: 10).first)
    #expect(insert.op == "insert" && insert.table == "drafts" && insert.rowId == "thread-1")
    #expect(insert.column == nil)
    #expect(
      insert.value
        == ["threadId": "thread-1", "text": "half a thought", "updatedAt": .string(first.updatedAt)])
    for column in ["threadId", "text", "updatedAt"] {
      #expect(try store.columnClock(table: "drafts", rowId: "thread-1", column: column) == insert.hlc)
    }

    let second = try store.saveDraft(threadId: "thread-1", text: "")
    #expect(second.text == "")
    #expect(try store.draft(threadId: "thread-1") == second)
    let updates = try store.outbox(limit: 10).dropFirst()
    #expect(updates.allSatisfy { $0.op == "update" && $0.table == "drafts" })
    #expect(updates.first { $0.column == "text" }?.value == "")
    #expect(Set(updates.map(\.hlc)).count == 1)

    #expect(throws: WorkspaceError.self) { try store.saveDraft(threadId: "missing", text: "x") }
  }

  @Test func repeatedDraftSavesOfflineQueueOneRowPerColumn() throws {
    let store = try linkedStore()
    _ = try store.saveDraft(threadId: "thread-1", text: "h")
    var typed = "h"
    for letter in "alf a thought" {
      typed.append(letter)
      _ = try store.saveDraft(threadId: "thread-1", text: typed)
    }
    _ = try store.updateThread(id: "thread-1", title: "One", pinned: nil, archived: nil)
    _ = try store.updateThread(id: "thread-1", title: "Two", pinned: true, archived: nil)
    _ = try store.updateThread(id: "thread-1", title: "Three", pinned: nil, archived: nil)

    // The new draft's insert, then one row per column, each keeping the number it was first given
    // and carrying the latest value and clock. (`updatedAt` is queued only if the clock ticked past the
    // insert's timestamp during the loop, and then once.)
    let queued = try store.outbox(limit: 100)
    let columns = queued.map { $0.column ?? $0.op }
    #expect(columns.filter { $0 != "updatedAt" } == ["insert", "text", "title", "pinned"])
    #expect(columns.filter { $0 == "updatedAt" }.count <= 1)
    #expect(queued.map(\.deviceSeq) == Array(1...queued.count))
    #expect(try store.lastDeviceSeq == queued.count)
    #expect(queued[0].value?["text"] == "h")
    let text = try #require(queued.first { $0.column == "text" })
    let title = try #require(queued.first { $0.column == "title" })
    #expect(text.deviceSeq == 2)
    #expect(text.value == .string("half a thought"))
    #expect(title.value == "Three")
    #expect(queued.allSatisfy { HLC(rawValue: $0.hlc ?? "") != nil })
    #expect(try clock(title.hlc) > clock(text.hlc))
    #expect(try store.columnClock(table: "threads", rowId: "thread-1", column: "title") == title.hlc)
    #expect(try store.columnClock(table: "drafts", rowId: "thread-1", column: "text") == text.hlc)
    #expect(try store.draft(threadId: "thread-1")?.text == "half a thought")
  }

  @Test func anEditNeverCollapsesIntoARowThatMayBeAtTheHub() throws {
    let path = NSTemporaryDirectory() + "mirror-\(UUID().uuidString.prefix(8)).sqlite"
    defer { MirrorStoreTests.remove(path) }
    do {
      let store = try MirrorStore(path: path)
      try store.saveLink(link)
      _ = try store.apply(Array(try fixtureAsStored().prefix(2)))
      _ = try store.updateThread(id: "thread-1", title: "One", pinned: nil, archived: nil)
      // A push is in flight with row 1: the next title queues behind it, untouched.
      #expect(try store.nextUpload(rows: 10, bytes: .max).map(\.deviceSeq) == [1])
      _ = try store.updateThread(id: "thread-1", title: "Two", pinned: nil, archived: nil)
      _ = try store.updateThread(id: "thread-1", title: "Three", pinned: nil, archived: nil)
      let queued = try store.outbox(limit: 10)
      #expect(queued.map(\.deviceSeq) == [1, 2])
      #expect(queued.map(\.value) == ["One", "Three"])
    }
    // Rows that were queued when the file was opened may have gone out before the app stopped.
    let reopened = try MirrorStore(path: path)
    _ = try reopened.updateThread(id: "thread-1", title: "Four", pinned: nil, archived: nil)
    let queued = try reopened.outbox(limit: 10)
    #expect(queued.map(\.deviceSeq) == [1, 2, 3])
    #expect(queued.map(\.value) == ["One", "Three", "Four"])
  }

  /// Review Focus 4, mirror side.
  @Test func renameEnvironmentToEmptyShowsFolderName() throws {
    let store = try linkedStore()
    _ = try store.apply([
      change("environments", "p1", "insert", value: environmentJSON("p1")),
      change(
        "environmentFolders", "f2", "insert",
        value: folderJSON(
          "f2", environmentId: "p1", path: "/Users/blove/repos/later", created: "2026-10-31T06:00:00Z")),
      change(
        "environmentFolders", "f1", "insert",
        value: folderJSON("f1", environmentId: "p1", path: "/Users/blove/repos/b4app")),
    ])
    let original = try #require(try store.environments().first)
    #expect(original.displayName == "b4app")
    #expect(original.folders.map(\.id) == ["f1", "f2"])

    let named = try #require(try store.renameEnvironment(id: "p1", name: "Agent Workspace"))
    #expect(named.displayName == "Agent Workspace")
    #expect(named.updatedAt == original.updatedAt)
    let cleared = try #require(try store.renameEnvironment(id: "p1", name: ""))
    #expect(cleared.name == "")
    #expect(cleared.displayName == "b4app")
    #expect(try store.environments().first?.displayName == "b4app")
    // Both renames are one queued row (nothing was sent in between), holding the last name.
    let queued = try store.outbox(limit: 10)
    #expect(queued.map(\.table) == ["environments"])
    #expect(queued.map(\.column) == ["name"])
    #expect(queued.map(\.value) == [""])
    #expect(try store.renameEnvironment(id: "missing", name: "x") == nil)
  }

  @Test func aPulledDraftTouchesItsThread() throws {
    let store = try linkedStore(prefix: 2)
    let draft = Draft(threadId: "thread-1", text: "from the Mac", updatedAt: "2026-10-31T12:05:00Z")
    let inserted = try store.apply([
      change("drafts", "thread-1", "insert", value: try JSONValue(encoding: draft))
    ])
    #expect(inserted.touchedThreadIds == ["thread-1"])
    let edited = try store.apply([change("drafts", "thread-1", "update", column: "text", value: "edited")])
    #expect(edited.touchedThreadIds == ["thread-1"])
    #expect(try store.draft(threadId: "thread-1")?.text == "edited")
  }

  @Test func turnsAndRequestsTouchTheirThread() throws {
    let store = try linkedStore(prefix: 2)
    let fixture = try fixtureAsStored()
    let turn = try store.apply([fixture[2], fixture[3]])
    #expect(turn.touchedThreadIds == ["thread-1"])
    #expect(turn.touchedConnectionIds.isEmpty && turn.touchedEnvironmentIds.isEmpty)
    let request = try store.apply([fixture[8]])
    #expect(request.touchedThreadIds == ["thread-1"])
    let resolved = try store.apply([
      change("runtimeRequests", "request-1", "update", column: "state", value: "resolved")
    ])
    #expect(resolved.touchedThreadIds == ["thread-1"])
    let gone = try store.apply([change("turns", "turn-1", "delete")])
    #expect(gone.touchedThreadIds == ["thread-1"])

    let environment = try store.apply([
      change("environments", "p1", "insert", value: environmentJSON("p1")),
      change(
        "environmentFolders", "f1", "insert", value: folderJSON("f1", environmentId: "p1", path: "/tmp/p")),
    ])
    #expect(environment.touchedEnvironmentIds == ["p1"])
    #expect(try store.apply([change("environmentFolders", "f1", "delete")]).touchedEnvironmentIds == ["p1"])
  }

  /// D-184: a Mac whose hub device changed re-announces its rows as inserts with the oldest clock.
  /// The owner moves to the new device; a column the phone edited keeps the phone's value.
  @Test func aReannouncedRowMovesItsOwnerAndKeepsAPhoneEdit() throws {
    let store = try linkedStore()
    _ = try store.updateThread(id: "thread-1", title: "From phone", pinned: nil, archived: nil)
    let fixture = try fixtureAsStored()
    let thread = try #require(fixture.first { $0.table == "threads" && $0.op == "insert" })
    let connection = try #require(fixture.first { $0.table == "connections" && $0.op == "insert" })
    let oldest = try clock("000000000000-0000-mac-new")
    _ = try store.apply([
      pulled(
        "connections", connection.rowId, "insert", value: connection.value, deviceId: "mac-new", hlc: oldest),
      pulled("threads", "thread-1", "insert", value: thread.value, deviceId: "mac-new", hlc: oldest),
    ])
    #expect(try store.ownerDeviceId(table: "threads", rowId: "thread-1") == "mac-new")
    #expect(try store.ownerDeviceId(table: "connections", rowId: connection.rowId) == "mac-new")
    #expect(try store.thread(id: "thread-1")?.title == "From phone")
  }

  @Test func ownerComesFromTheInsertAndItsNameFromDevices() throws {
    let store = try linkedStore(prefix: 2)
    try store.saveDevices([
      DeviceInfo(
        id: macId, name: "Brian's MacBook Pro", platform: "macos", lastSeenAt: "2026-10-31T12:00:00Z"),
      DeviceInfo(id: phoneId, name: "Brian's iPhone", platform: "ios"),
    ])
    #expect(try store.devices().map(\.id) == [macId, phoneId])
    #expect(try store.thread(id: "thread-1")?.ownerDeviceName == "Brian's MacBook Pro")
    // An update from another device does not change the owner.
    _ = try store.apply([
      change("threads", "thread-1", "update", column: "title", value: "x", deviceId: "other")
    ])
    #expect(try store.thread(id: "thread-1")?.ownerDeviceName == "Brian's MacBook Pro")
    #expect(try store.ownerDeviceId(table: "connections", rowId: "conn-1") == macId)
    // The phone reads the owner of a connection and of an environment, to send a new thread to the right Mac.
    #expect(try store.connections().first { $0.id == "conn-1" }?.ownerDeviceId == macId)
    _ = try store.apply([change("environments", "p1", "insert", value: environmentJSON("p1"))])
    #expect(try store.environments().first { $0.id == "p1" }?.ownerDeviceId == macId)
    // A change cannot set the owner directly.
    let refused = try store.apply([
      change("threads", "thread-1", "update", column: "ownerDeviceId", value: "other")
    ])
    #expect(refused.skipped == 1)
    // Replacing the device list drops a device no longer listed; the name then reads nil.
    try store.saveDevices([DeviceInfo(id: phoneId, name: "Brian's iPhone", platform: "ios")])
    #expect(try store.devices().count == 1)
    #expect(try store.thread(id: "thread-1")?.ownerDeviceName == nil)
  }

  @Test func snapshotKeepsTheOutbox() throws {
    let store = try linkedStore()
    _ = try store.updateThread(id: "thread-1", title: "Unsent phone title", pinned: nil, archived: nil)
    #expect(store.outboxCount == 1)
    let fixture = try fixtureAsStored()

    // The hub's view: the connection and thread (with an older title), an environment, no turns.
    var thread = try #require(fixture[1].value?.objectValue)
    thread["title"] = "Hub title"
    thread["pinned"] = true
    let hubClock = HLC(millis: 1_761_900_000_000, counter: 0, deviceId: macId)
    let snapshot = SnapshotResponse(
      changes: [
        StoredChange(
          hubSeq: 0, deviceId: macId, deviceSeq: 0, wall: 0, table: "connections", rowId: "conn-1",
          op: "insert",
          value: fixture[0].value, hlc: hubClock.rawValue),
        StoredChange(
          hubSeq: 0, deviceId: macId, deviceSeq: 0, wall: 0, table: "environments", rowId: "p1", op: "insert",
          value: environmentJSON("p1", name: "Hub environment"), hlc: hubClock.rawValue),
        StoredChange(
          hubSeq: 0, deviceId: macId, deviceSeq: 0, wall: 0, table: "threads", rowId: "thread-1",
          op: "insert",
          value: .object(thread), hlc: hubClock.rawValue),
      ],
      clocks: [
        ColumnClock(table: "threads", rowId: "thread-1", column: "title", hlc: hubClock.rawValue),
        ColumnClock(table: "threads", rowId: "thread-1", column: "pinned", hlc: hubClock.rawValue),
      ],
      next: 77)
    try store.applySnapshot(snapshot)

    #expect(store.cursor == 77)
    #expect(store.outboxCount == 1)
    #expect(try store.link() == link)
    let restored = try #require(try store.thread(id: "thread-1"))
    // The unsent edit still shows over the snapshot; the rest is the hub's.
    #expect(restored.title == "Unsent phone title")
    #expect(restored.pinned == true)
    #expect(try store.turns(threadId: "thread-1").isEmpty)
    #expect(try store.environments().map(\.name) == ["Hub environment"])
    #expect(try store.columnClock(table: "threads", rowId: "thread-1", column: "pinned") == hubClock.rawValue)
    #expect(
      try store.columnClock(table: "threads", rowId: "thread-1", column: "title")
        == store.outbox(limit: 1).first?.hlc)
    // The next write keeps counting from the high-water mark.
    _ = try store.updateThread(id: "thread-1", title: nil, pinned: false, archived: nil)
    #expect(try store.outbox(limit: 10).map(\.deviceSeq) == [1, 2])
  }

  @Test func aSnapshotClockNewerThanAnUnsentEditWins() throws {
    let store = try linkedStore()
    _ = try store.updateThread(id: "thread-1", title: "Unsent", pinned: nil, archived: nil)
    let local = try clock(try store.outbox(limit: 1).first?.hlc)
    let newer = HLC(millis: local.millis + 10, counter: 0, deviceId: macId)
    var thread = try #require(try fixtureAsStored()[1].value?.objectValue)
    thread["title"] = "Mac later"
    try store.applySnapshot(
      SnapshotResponse(
        changes: [
          StoredChange(
            hubSeq: 0, deviceId: macId, deviceSeq: 0, wall: 0, table: "connections", rowId: "conn-1",
            op: "insert",
            value: try fixtureAsStored()[0].value, hlc: newer.rawValue),
          StoredChange(
            hubSeq: 0, deviceId: macId, deviceSeq: 0, wall: 0, table: "threads", rowId: "thread-1",
            op: "insert",
            value: .object(thread), hlc: newer.rawValue),
        ],
        clocks: [ColumnClock(table: "threads", rowId: "thread-1", column: "title", hlc: newer.rawValue)],
        next: 5))
    #expect(try store.thread(id: "thread-1")?.title == "Mac later")
    #expect(store.outboxCount == 1)
  }
}

// MARK: - The cross-store conflict fixture

/// `Tests/Fixtures/sync/conflicts.json`, which `RemoteApplyTests` (the Mac) and the hub replay too.
private struct ConflictFixture: Decodable {
  struct Entry: Decodable {
    var platform: String
    var device: String
    var deviceSeq: Int
    var wall: Int
    var table: String
    var rowId: String
    var op: String
    var column: String?
    var value: JSONValue?
    var hlc: String
  }
  var changes: [Entry]
  var expected: [String: JSONValue]

  static func load(file: StaticString = #filePath) throws -> ConflictFixture {
    let url = URL(fileURLWithPath: "\(file)")
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sync/conflicts.json")
    return try JSONCoding.decoder.decode(ConflictFixture.self, from: Data(contentsOf: url))
  }

  /// The columns the mirror's `NOT NULL` schema needs and the fixture's short inserts leave out. The
  /// fixture's own values are laid over these, so every value it names (and every clock) is its own.
  static let required: [String: [String: JSONValue]] = [
    "connections": [
      "kind": "codex", "label": "", "target": "", "capabilities": [:], "status": "ready",
      "authStatus": "authenticated", "createdAt": "2026-10-31T12:00:00Z", "updatedAt": "2026-10-31T12:00:00Z",
    ],
    "threads": [
      "nativeThreadId": "native-thread-1", "createdAt": "2026-10-31T12:00:00Z",
      "updatedAt": "2026-10-31T12:00:00Z",
    ],
    "turns": [
      "operationId": "op-turn-1", "submission": "acknowledged", "outcome": "completed",
      "createdAt": "2026-10-31T12:00:00Z", "updatedAt": "2026-10-31T12:00:00Z",
    ],
  ]

  /// Each entry as the hub serves it: attributed to the device its clock names, at its own clock.
  func stored(_ entry: Entry, seq: Int) throws -> StoredChange {
    var value = entry.value
    if entry.op == "insert", let base = Self.required[entry.table], let row = entry.value?.objectValue {
      value = .object(base.merging(row) { _, own in own })
    }
    let deviceId = try #require(HLC(rawValue: entry.hlc)).deviceId
    return StoredChange(
      hubSeq: seq, deviceId: deviceId, deviceSeq: entry.deviceSeq, wall: entry.wall, table: entry.table,
      rowId: entry.rowId, op: entry.op, column: entry.column, value: value, hlc: entry.hlc)
  }
}

extension MirrorWritesTests {
  /// Every entry, Mac's and phone's, goes through the mirror's `apply` as a pulled change (the mirror
  /// is linked as the fixture's phone, so its own entries are its edits coming back). Two orders must
  /// agree with `expected`: as listed, and every insert first followed by the updates reversed.
  @Test(arguments: ["listed", "insertsFirstUpdatesReversed"])
  func conflictFixtureMergesToTheExpectedValues(order: String) throws {
    let fixture = try ConflictFixture.load()
    let phone = try #require(fixture.changes.first { $0.platform == "ios" })
    let store = try MirrorStore.inMemory()
    var phoneLink = link
    phoneLink.deviceId = try #require(HLC(rawValue: phone.hlc)).deviceId
    try store.saveLink(phoneLink)

    var entries = fixture.changes
    if order != "listed" {
      entries = entries.filter { $0.op == "insert" } + entries.filter { $0.op != "insert" }.reversed()
    }
    let changes = try entries.enumerated().map { try fixture.stored($1, seq: $0 + 1) }
    let batch = try store.apply(changes)
    #expect(batch.skipped == 0)

    let thread = try #require(try store.thread(id: "thread-1"))
    #expect(fixture.expected["threads.title"] == .string(thread.title))
    #expect(fixture.expected["threads.readTurnId"] == thread.readTurnId.map(JSONValue.string))
    #expect(
      fixture.expected["drafts.text"] == (try store.draft(threadId: "thread-1")).map { .string($0.text) })
  }
}
