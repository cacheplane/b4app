import Foundation
import Testing
import WorkspaceProtocol
import WorkspaceSync

@testable import WorkspaceMirror

/// The shared wire fixture (`Tests/Fixtures/sync/changes.json`, read in place as `WireTests` does) as
/// the hub would serve it: `hubSeq = index + 1`, every change from `mac-1`. Its `connections` insert
/// is unfiltered (`authReference`, an executable path), which is what the secret tests need.
func fixtureAsStored(name: String = "changes", file: StaticString = #filePath) throws -> [StoredChange] {
  let url = URL(fileURLWithPath: "\(file)")
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/sync/\(name).json")
  let wire = try JSONCoding.decoder.decode([SyncChange].self, from: Data(contentsOf: url))
  return wire.enumerated().map { index, change in
    StoredChange(
      hubSeq: index + 1, deviceId: "mac-1", deviceSeq: change.deviceSeq, wall: change.wall,
      table: change.table, rowId: change.rowId, op: change.op, column: change.column, value: change.value)
  }
}

func itemJSON(id: String = "x", threadId: String, sequence: Int = 1) -> JSONValue {
  [
    "id": .string(id), "threadId": .string(threadId), "turnId": nil, "nativeItemId": nil, "role": "assistant",
    "type": "message", "payload": ["text": "orphan"], "sequence": .number(Double(sequence)),
    "provenance": "live", "createdAt": "2026-10-31T12:00:00Z",
  ]
}

/// Stamps the helper's changes: each is newer than every change made before it (the fixture's clocks
/// are from 2025), as a Mac writing in order would stamp them.
let macClock = HybridClock(deviceId: "mac-1")

func change(
  _ table: String, _ rowId: String, _ op: String, column: String? = nil, value: JSONValue? = nil,
  seq: Int = 1000, deviceId: String = "mac-1", hlc: String? = nil
) -> StoredChange {
  StoredChange(
    hubSeq: seq, deviceId: deviceId, deviceSeq: seq, wall: 0, table: table, rowId: rowId, op: op,
    column: column, value: value, hlc: hlc ?? macClock.next().rawValue)
}

@Suite struct MirrorStoreTests {
  @Test func messagesCanArriveWithoutALocalTurn() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(fixtureAsStored().filter { ["connections", "threads"].contains($0.table) })
    func hasMessages() throws -> Bool? {
      let thread = try #require(try store.thread(id: "thread-1"))
      #expect(thread.activity?.latestTurnId == nil)
      return thread.activity?.hasMessagesWithoutTurn
    }
    #expect(try hasMessages() != true)
    _ = try store.apply([change("displayItems", "x", "insert", value: itemJSON(threadId: "thread-1"))])
    #expect(try hasMessages() == true)
    _ = try store.apply([change("displayItems", "x", "delete", seq: 1001)])
    #expect(try hasMessages() != true)
  }

  // MARK: - The hub's window

  private func withheld(_ id: String = "thread-1", hasTranscript: Bool = true) -> WindowEntry {
    WindowEntry(threadId: id, served: false, hasTranscript: hasTranscript)
  }
  private func available(_ id: String = "thread-1") -> WindowEntry {
    WindowEntry(threadId: id, served: true, hasTranscript: true)
  }

  @Test func withdrawnRemovesTheTranscriptAndWritesNoOutbox() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    // One item this build cannot read: it is no longer counted once its row is gone.
    var unreadable = itemJSON(threadId: "thread-1", sequence: 99).objectValue ?? [:]
    unreadable["role"] = "from-the-future"
    _ = try store.apply([change("displayItems", "x", "insert", value: .object(unreadable))])
    #expect(try store.undecodableRowCount() == 1)
    let turns = try store.turns(threadId: "thread-1")

    try store.applyWindow([withheld()])

    #expect(try store.items(threadId: "thread-1").isEmpty)
    #expect(try store.rowCount("displayItems") == 0 && store.undecodableRowCount() == 0)
    #expect(store.outboxCount == 0)
    #expect(try store.turns(threadId: "thread-1") == turns && !turns.isEmpty)
    let thread = try #require(try store.thread(id: "thread-1"))
    #expect(thread.userDeletedAt == nil)
    #expect(try store.historyState(threadId: "thread-1") == .onMac)
    #expect(try store.owedTranscripts().isEmpty)
  }

  @Test func availableMarksTheFetchOwed() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    try store.applyWindow([withheld()])
    try store.applyWindow([available()])
    #expect(try store.historyState(threadId: "thread-1") == .loading)
    #expect(try store.owedTranscripts() == ["thread-1"])
    // Withdrawn again before it was fetched: nothing is owed.
    try store.applyWindow([withheld()])
    #expect(try store.historyState(threadId: "thread-1") == .onMac)
    #expect(try store.owedTranscripts().isEmpty)
  }

  /// The phone may never have been told that the thread was withheld, so it is fetched all the same.
  @Test func anAvailableThreadIsOwedWithoutAStoredWithdrawal() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    try store.applyWindow([available()])
    #expect(try store.owedTranscripts() == ["thread-1"])
    try store.beginTranscript(threadId: "thread-1")
    #expect(try store.items(threadId: "thread-1").isEmpty)
    try store.finishTranscript(threadId: "thread-1")
    #expect(try store.historyState(threadId: "thread-1") == .local)
    #expect(try store.owedTranscripts().isEmpty && store.outboxCount == 0)
  }

  @Test func noStateMeansLocal() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    #expect(try store.historyState(threadId: "thread-1") == .local)
    #expect(try store.historyState(threadId: "missing") == .local)
  }

  @Test func aWithheldThreadWithNoTurnsStillHasMessages() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(fixtureAsStored().filter { ["connections", "threads"].contains($0.table) })
    _ = try store.apply([change("displayItems", "x", "insert", value: itemJSON(threadId: "thread-1"))])
    func hasMessages() throws -> Bool? {
      try store.threads(includeArchived: true, connectionId: nil, query: nil).first?.activity?
        .hasMessagesWithoutTurn
    }
    try store.applyWindow([withheld()])
    #expect(try store.rowCount("displayItems") == 0)
    #expect(try hasMessages() == true)
    try store.applyWindow([available()])
    #expect(try hasMessages() == true)
    try store.applyWindow([withheld(hasTranscript: false)])
    #expect(try hasMessages() == false)
  }

  /// The thread's row came in one push and its first item in a later one: the hub says so again.
  @Test func aWithheldThreadThatGetsItsFirstItemIsOnTheMac() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(fixtureAsStored().filter { ["connections", "threads"].contains($0.table) })
    #expect(try store.turns(threadId: "thread-1").isEmpty)
    try store.applyWindow([withheld(hasTranscript: false)])
    #expect(try store.historyState(threadId: "thread-1") == .local)

    try store.applyWindow([withheld()])
    #expect(try store.historyState(threadId: "thread-1") == .onMac)
    let thread = try #require(try store.thread(id: "thread-1"))
    #expect(thread.activity?.hasMessagesWithoutTurn == true)
    #expect(try store.owedTranscripts().isEmpty && store.outboxCount == 0)

    try store.applyWindow([withheld(hasTranscript: false)])
    #expect(try store.historyState(threadId: "thread-1") == .local)
  }

  /// An entry for a thread the mirror does not hold leaves nothing, and a row goes with its thread, so a
  /// thread that arrives later under that id is not taken for a withheld one.
  @Test func aWindowEntryForAThreadNotHeldLeavesNothing() throws {
    let store = try MirrorStore.inMemory()
    let fixture = try fixtureAsStored()
    _ = try store.apply([fixture[0]])
    try store.applyWindow([withheld(), available("missing")])
    #expect(try store.owedTranscripts().isEmpty)
    _ = try store.apply([fixture[1]])
    #expect(try store.historyState(threadId: "thread-1") == .local)

    try store.applyWindow([available()])
    _ = try store.apply([change("threads", "thread-1", "delete")])
    #expect(try store.owedTranscripts().isEmpty)
    _ = try store.apply([
      change("threads", "thread-1", "insert", value: fixture[1].value)
    ])
    #expect(try store.historyState(threadId: "thread-1") == .local)
  }

  @Test func aSnapshotReplacesTheWindow() throws {
    let store = try MirrorStore.inMemory()
    let fixture = try fixtureAsStored()
    var second = try #require(fixture[1].value?.objectValue)
    second["id"] = "thread-2"
    second["nativeThreadId"] = "native-2"
    let other = change("threads", "thread-2", "insert", value: .object(second))
    _ = try store.apply(fixture + [other])
    try store.applyWindow([available(), available("thread-2")])

    _ = try store.applySnapshot(
      SnapshotResponse(
        changes: Array(fixture.prefix(2)) + [other], clocks: [], next: 20,
        window: [withheld("thread-2"), withheld("missing")]))

    #expect(try store.historyState(threadId: "thread-1") == .local)
    #expect(try store.historyState(threadId: "thread-2") == .onMac)
    #expect(try store.historyState(threadId: "missing") == .local)
    // The snapshot holds every served transcript, so the fetches owed before it are dropped.
    #expect(try store.owedTranscripts().isEmpty)
    try store.forgetAccount()
    #expect(try store.historyState(threadId: "thread-2") == .local)
  }

  /// A page may name a turn the feed has not brought yet: the item is kept without it, and the feed's own
  /// change sets it.
  @Test func aTranscriptItemWaitsForItsTurnWithoutBeingLost() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(Array(try fixtureAsStored().prefix(2)))
    var item = try #require(itemJSON(threadId: "thread-1").objectValue)
    item["turnId"] = "turn-9"
    let page = [change("displayItems", "x", "insert", value: .object(item))]
    #expect(try store.applyTranscript(page, threadId: "thread-1") == nil)
    try store.applyWindow([available()])
    #expect(try store.applyTranscript(page, threadId: "thread-1")?.skipped == 0)
    #expect(try store.items(threadId: "thread-1").map(\.turnId) == [nil])
    try store.applyWindow([withheld()])
    #expect(try store.applyTranscript(page, threadId: "thread-1") == nil)
    #expect(try store.items(threadId: "thread-1").isEmpty)
  }

  @Test func protocolMirrorReceivesOnlyPublicPresentation() throws {
    let store = try MirrorStore.inMemory()
    let wire = try fixtureAsStored(name: "agent-protocol")
    let batch = try store.apply(wire)
    #expect(batch.skipped == 0)
    let connection = try #require(try store.connections().first)
    #expect(connection.kind == .agentProtocol && connection.peerProfile == .b4)
    #expect(connection.agentId == "/chat#agent" && connection.authReference == nil)
    let item = try #require(try store.items(threadId: "thread-1").first)
    #expect(item.payload == ["text": "partial 7", "partial": true, "live": true])
    let request = try #require(try store.requests(threadId: "thread-1").first)
    #expect(request.kind == .toolPermission && request.state == .pending)
    #expect(
      request.payload == [
        "kind": "bash", "detail": "echo ok", "allowedDecisions": ["once", "deny"],
        "allowAlways": false, "expired": false, "expiresAt": nil,
      ])
  }

  /// A batch's last change to a task decides what it announces: deleted and written again is a change,
  /// written and then deleted is a removal.
  @Test func aTasksLastChangeInABatchDecidesIt() throws {
    let store = try MirrorStore.inMemory()
    let fixture = try fixtureAsStored()
    _ = try store.apply(Array(fixture.prefix(16)))
    let readded = try store.apply([change("backgroundTasks", "task-1", "delete"), fixture[15]])
    #expect(readded.touchedTaskIds == ["task-1"] && readded.removedTasks.isEmpty)
    #expect(try store.backgroundTask(id: "task-1") != nil)
    let gone = try store.apply([fixture[16], change("backgroundTasks", "task-1", "delete")])
    #expect(gone.touchedTaskIds.isEmpty)
    #expect(gone.removedTasks == [.init(id: "task-1", threadId: "thread-1")])
    #expect(try store.backgroundTask(id: "task-1") == nil)
  }

  @Test func applyingTheFixtureMaterialisesAndSkipsOrphans() throws {
    let store = try MirrorStore.inMemory()
    let batch = try store.apply(try fixtureAsStored())

    let threads = try store.threads(includeArchived: true, connectionId: nil, query: nil)
    #expect(threads.count == 1)
    #expect(threads.first?.title == "Renamed")
    #expect(try store.thread(id: "thread-1")?.connectionId == "conn-1")
    let items = try store.items(threadId: "thread-1")
    #expect(items.map(\.id) == ["item-1", "item-2", "item-3", "item-4"])
    #expect(items[0].payload == ["text": "The login form rejects a valid password."])
    #expect(try store.draft(threadId: "thread-1") == nil)
    #expect(try store.turns(threadId: "thread-1").map(\.id) == ["turn-1", "turn-2"])
    #expect(try store.requests(threadId: "thread-1").first?.kind == .commandApproval)
    #expect(try store.connections().first?.capabilities[.permissionDecisions] == .supported)
    #expect(batch.touchedThreadIds == ["thread-1"])
    #expect(batch.touchedConnectionIds == ["conn-1"])
    #expect(batch.touchedItems.map(\.id) == ["item-1", "item-2", "item-3", "item-4"])
    #expect(batch.skipped == 0)

    let orphan = StoredChange(
      hubSeq: 99, deviceId: "d", deviceSeq: 99, wall: 0, table: "displayItems", rowId: "x", op: "insert",
      column: nil, value: itemJSON(threadId: "missing"))
    let orphaned = try store.apply([orphan])
    #expect(orphaned.skipped == 1)
    #expect(orphaned.touchedItems.isEmpty)
    #expect(try store.items(threadId: "missing").isEmpty)
  }

  @Test func taskRowsApplyOneByOneAndTouchTheirThread() throws {
    let store = try MirrorStore.inMemory()
    let fixture = try fixtureAsStored()
    _ = try store.apply(Array(fixture.prefix(15)))
    let inserted = try store.apply([fixture[15]])
    #expect(inserted.skipped == 0 && inserted.undecodableRows == 0)
    #expect(inserted.touchedTaskIds == ["task-1"] && inserted.touchedThreadIds == ["thread-1"])
    let updated = try store.apply([fixture[16]])
    #expect(updated.touchedTaskIds == ["task-1"] && updated.touchedThreadIds == ["thread-1"])
    let removed = try store.apply([change("backgroundTasks", "task-1", "delete")])
    #expect(removed.removedTasks == [.init(id: "task-1", threadId: "thread-1")])
    #expect(removed.touchedTaskIds.isEmpty && removed.touchedThreadIds == ["thread-1"])
    // A task whose thread is not here is skipped, as an orphan item is.
    var orphan = try #require(fixture[15].value?.objectValue)
    orphan["id"] = "task-2"
    orphan["threadId"] = "missing"
    #expect(
      try store.apply([change("backgroundTasks", "task-2", "insert", value: .object(orphan))]).skipped == 1)
  }

  @Test func applyIsIdempotentAndUpdatesOneColumn() throws {
    let store = try MirrorStore.inMemory()
    let changes = try fixtureAsStored()
    _ = try store.apply(changes)
    let again = try store.apply(changes)
    #expect(again.skipped == 0)
    #expect(try store.connections().count == 1)
    #expect(try store.threads(includeArchived: true, connectionId: nil, query: nil).count == 1)
    #expect(try store.turns(threadId: "thread-1").count == 2)
    #expect(try store.items(threadId: "thread-1").count == 4)
    #expect(try store.requests(threadId: "thread-1").count == 1)

    let before = try #require(try store.thread(id: "thread-1"))
    let renamed = try store.apply([change("threads", "thread-1", "update", column: "title", value: "Again")])
    #expect(renamed.touchedThreadIds == ["thread-1"])
    var expected = before
    expected.title = "Again"
    #expect(try store.thread(id: "thread-1") == expected)

    // A cleared column arrives as JSON null and sets NULL; an absent value is skipped.
    _ = try store.apply([change("threads", "thread-1", "update", column: "context", value: "notes")])
    #expect(try store.thread(id: "thread-1")?.context == "notes")
    _ = try store.apply([change("threads", "thread-1", "update", column: "context", value: .null)])
    #expect(try store.thread(id: "thread-1")?.context == nil)
    let absent = try store.apply([change("threads", "thread-1", "update", column: "title", value: nil)])
    #expect(absent.skipped == 1)
    #expect(try store.thread(id: "thread-1")?.title == "Again")

    // Booleans and deletes.
    _ = try store.apply([change("threads", "thread-1", "update", column: "pinned", value: true)])
    #expect(try store.thread(id: "thread-1")?.pinned == true)
    _ = try store.apply([change("displayItems", "item-4", "delete")])
    #expect(try store.items(threadId: "thread-1").count == 3)
  }

  /// A turn insert with only the ten keys an older Mac sends.
  private func oldTurnRow(_ id: String) throws -> JSONValue {
    let turn = Turn(
      id: id, threadId: "thread-1", operationId: "op-\(id)", status: .terminal, outcome: .completed,
      createdAt: "2026-11-01T09:00:00Z", updatedAt: "2026-11-01T09:00:00Z")
    guard case .object(var members) = try JSONValue(encoding: turn) else { return .null }
    members["openWork"] = nil
    members["origin"] = nil
    return .object(members)
  }

  @Test func aTurnInsertFromAnOlderMacReadsAsNoOpenWork() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let row = try oldTurnRow("turn-old")
    #expect(try store.apply([change("turns", "turn-old", "insert", value: row)]).skipped == 0)
    // The same row again: the conflict path sets the columns it does not carry to NULL.
    #expect(try store.apply([change("turns", "turn-old", "insert", value: row)]).skipped == 0)
    let stored = try #require(try store.turns(threadId: "thread-1").first { $0.id == "turn-old" })
    #expect(stored.openWork == 0)
    #expect(stored.origin == nil)
  }

  @Test func aTurnInsertCarriesOpenWorkAndOrigin() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    guard case .object(var members) = try oldTurnRow("turn-new") else { return }
    members["openWork"] = 2
    members["origin"] = "task-notification"
    _ = try store.apply([change("turns", "turn-new", "insert", value: .object(members))])
    func stored() throws -> Turn? { try store.turns(threadId: "thread-1").first { $0.id == "turn-new" } }
    #expect(try stored()?.openWork == 2)
    #expect(try stored()?.origin == "task-notification")
    _ = try store.apply([change("turns", "turn-new", "update", column: "openWork", value: 0)])
    #expect(try stored()?.openWork == 0)
    #expect(try stored()?.origin == "task-notification")
  }

  @Test func connectionRowsNeverCarrySecretsOrPaths() throws {
    let path = NSTemporaryDirectory() + "mirror-\(UUID().uuidString.prefix(8)).sqlite"
    defer { Self.remove(path) }
    let store = try MirrorStore(path: path)
    let fixture = try fixtureAsStored()
    #expect(fixture[0].value?["authReference"] == "secret:abc")  // the fixture is unfiltered
    let inserted = try store.apply([fixture[0]])
    #expect(inserted.touchedConnectionIds == ["conn-1"])
    _ = try store.apply([
      change("connections", "conn-1", "update", column: "authReference", value: "secret:def"),
      change("connections", "conn-1", "update", column: "target", value: "/opt/bin/codex"),
      change("connections", "conn-1", "update", column: "localServerId", value: "server-1"),
    ])

    let connection = try #require(try store.connections().first)
    #expect(connection.authReference == nil)
    #expect(connection.localServerId == nil)
    #expect(connection.target == "")
    #expect(connection.label == "Codex" && connection.status == .ready)

    // Nothing of either value reached the file (or its write-ahead log).
    for file in [path, path + "-wal"] {
      let bytes = (try? Data(contentsOf: URL(fileURLWithPath: file))) ?? Data()
      for secret in ["secret:abc", "secret:def", "/usr/local/bin/codex", "/opt/bin/codex", "server-1"] {
        #expect(bytes.range(of: Data(secret.utf8)) == nil, "\(secret) found in \(file)")
      }
    }
  }

  @Test func cursorAndLinkPersistAcrossReopenAndClearRowsKeepsTheLink() throws {
    let path = NSTemporaryDirectory() + "mirror-\(UUID().uuidString.prefix(8)).sqlite"
    defer { Self.remove(path) }
    let link = MirrorLink(
      hubURL: "http://localhost:8080", deviceId: "phone-1", deviceName: "Brian's iPhone",
      tokenRef: "secret:hub-token", orgSlug: "cacheplane", username: "blove", lastSyncAt: nil, lastError: nil)
    do {
      let store = try MirrorStore(path: path)
      #expect(store.cursor == 0)
      #expect(try store.link() == nil)
      _ = try store.apply(try fixtureAsStored())
      try store.setCursor(13)
      try store.saveLink(link)
    }
    let reopened = try MirrorStore(path: path)
    #expect(reopened.cursor == 13)
    #expect(try reopened.link() == link)
    #expect(try reopened.items(threadId: "thread-1").count == 4)

    try reopened.clearRows()
    #expect(reopened.cursor == 0)
    #expect(try reopened.connections().isEmpty)
    #expect(try reopened.threads(includeArchived: true, connectionId: nil, query: nil).isEmpty)
    #expect(try reopened.link() == link)

    try reopened.clearLink()
    #expect(try reopened.link() == nil)
  }

  @Test func threadListFiltersLikeTheMac() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(Array(try fixtureAsStored().prefix(2)))
    var second = try #require(try fixtureAsStored()[1].value?.objectValue)
    second["id"] = "thread-2"
    second["nativeThreadId"] = "native-thread-2"
    second["title"] = "Archived 100%_done"
    second["archived"] = true
    second["updatedAt"] = "2026-10-31T13:00:00Z"
    _ = try store.apply([change("threads", "thread-2", "insert", value: .object(second))])

    #expect(
      try store.threads(includeArchived: false, connectionId: nil, query: nil).map(\.id) == ["thread-1"])
    #expect(
      try store.threads(includeArchived: true, connectionId: nil, query: nil).map(\.id) == [
        "thread-2", "thread-1",
      ])
    #expect(try store.threads(includeArchived: true, connectionId: "other", query: nil).isEmpty)
    #expect(
      try store.threads(includeArchived: true, connectionId: nil, query: "LOGIN").map(\.id) == ["thread-1"])
    #expect(
      try store.threads(includeArchived: true, connectionId: nil, query: "100%_").map(\.id) == ["thread-2"])
    #expect(try store.threads(includeArchived: true, connectionId: nil, query: "0%_x").isEmpty)
  }

  @Test func protocolRowsRoundTripThroughTheirCodableTypes() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(Array(try fixtureAsStored().prefix(2)))
    let turn = Turn(
      id: "turn-9", threadId: "thread-1", operationId: "op-9", nativeTurnId: nil, status: .terminal,
      submission: .acknowledged, outcome: .completed, createdAt: "2026-10-31T12:02:00Z",
      updatedAt: "2026-10-31T12:03:00Z")
    let request = RuntimeRequest(
      id: "request-9", nativeRequestId: "n-9", threadId: "thread-1", turnId: "turn-9", adapterGeneration: 2,
      kind: .commandApproval, state: .pending, payload: ["command": "ls", "args": [1, true, nil]],
      createdAt: "2026-10-31T12:04:00Z", updatedAt: "2026-10-31T12:04:00Z")
    let draft = Draft(threadId: "thread-1", text: "keep going", updatedAt: "2026-10-31T12:05:00Z")
    _ = try store.apply([
      change("turns", turn.id, "insert", value: try JSONValue(encoding: turn)),
      change("runtimeRequests", request.id, "insert", value: try JSONValue(encoding: request)),
      change("drafts", "thread-1", "insert", value: try JSONValue(encoding: draft)),
    ])
    #expect(try store.turns(threadId: "thread-1") == [turn])
    #expect(try store.requests(threadId: "thread-1") == [request])
    #expect(try store.draft(threadId: "thread-1") == draft)

    // A JSON column keeps a scalar string as JSON, not as bare text.
    _ = try store.apply([change("runtimeRequests", request.id, "update", column: "payload", value: "plain")])
    #expect(try store.requests(threadId: "thread-1").first?.payload == "plain")
  }

  @Test func theSharedFixtureDecodesCompletelyThroughTheProtocolTypes() throws {
    let store = try MirrorStore.inMemory()
    let batch = try store.apply(try fixtureAsStored())
    #expect(batch.skipped == 0)
    #expect(batch.undecodableRows == 0)
    #expect(try store.connections().count == 1)
    #expect(try store.threads(includeArchived: true, connectionId: nil, query: nil).count == 1)
    #expect(try store.turns(threadId: "thread-1").count == 2)
    #expect(try store.items(threadId: "thread-1").count == 4)
    #expect(try store.requests(threadId: "thread-1").count == 1)
    #expect(try store.draft(threadId: "thread-1") == nil)
    let stored = [
      "connections": 1, "threads": 1, "turns": 2, "displayItems": 4, "runtimeRequests": 1, "drafts": 0,
      "viewSettings": 1,
    ]
    for (table, count) in stored { #expect(try store.rowCount(table) == count, "\(table)") }
    #expect(try store.undecodableRowCount() == 0)
    #expect(try store.viewSettings() == ViewSettings())
    // The fixture's `quietThreads` is kept in its column, which nothing reads.
    let view = try store.locked {
      try store.query(#"SELECT "quietThreads" FROM "viewSettings" WHERE "id" = 'view'"#).first
    }
    #expect(view?["quietThreads"] == .text("collapsed"))
  }

  @Test func aRowANewerMacWroteIsKeptLeftOutOfReadsAndCounted() throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(Array(try fixtureAsStored().prefix(3)))
    var future = try #require(try fixtureAsStored()[3].value?.objectValue)
    future["status"] = "teleporting"  // a TurnStatus this build does not define
    let batch = try store.apply([change("turns", "turn-2", "insert", value: .object(future))])
    #expect(batch.skipped == 0)
    #expect(batch.undecodableRows == 1)
    #expect(try store.rowCount("turns") == 2)
    #expect(try store.turns(threadId: "thread-1").map(\.id) == ["turn-1"])
    #expect(try store.undecodableRowCount() == 1)

    // Once the row becomes readable it is shown again and no longer counted.
    _ = try store.apply([change("turns", "turn-2", "update", column: "status", value: "running")])
    #expect(try store.turns(threadId: "thread-1").count == 2)
    #expect(try store.undecodableRowCount() == 0)
  }

  @Test func theUndecodableCountFollowsCascadesClearsAndReopens() throws {
    let path = NSTemporaryDirectory() + "mirror-\(UUID().uuidString.prefix(8)).sqlite"
    defer { Self.remove(path) }
    let fixture = try fixtureAsStored()
    var future = try #require(fixture[3].value?.objectValue)
    future["submission"] = "teleported"
    do {
      let store = try MirrorStore(path: path)
      _ = try store.apply(
        Array(fixture.prefix(3)) + [change("turns", "turn-2", "insert", value: .object(future))])
      #expect(try store.undecodableRowCount() == 1)
      // Writing it again does not count it twice.
      _ = try store.apply([change("turns", "turn-2", "update", column: "inputRef", value: "x")])
      #expect(try store.undecodableRowCount() == 1)
    }
    let store = try MirrorStore(path: path)
    #expect(try store.undecodableRowCount() == 1)
    // Deleting the thread cascades to the turn, and the count follows.
    _ = try store.apply([change("threads", "thread-1", "delete")])
    #expect(try store.rowCount("turns") == 0)
    #expect(try store.undecodableRowCount() == 0)

    _ = try store.apply(
      Array(fixture.prefix(3)) + [change("turns", "turn-2", "insert", value: .object(future))])
    #expect(try store.undecodableRowCount() == 1)
    _ = try store.apply([change("turns", "turn-2", "delete")])
    #expect(try store.undecodableRowCount() == 0)
    _ = try store.apply([change("turns", "turn-2", "insert", value: .object(future))])
    try store.clearRows()
    #expect(try store.undecodableRowCount() == 0)
  }

  static func remove(_ path: String) {
    for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
  }
}
