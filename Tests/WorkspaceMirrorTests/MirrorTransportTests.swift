import CryptoKit
import Foundation
import Synchronization
import Testing
import WorkspaceClient
import WorkspaceProtocol
import WorkspaceSync

@testable import WorkspaceMirror

private let syncedLink = MirrorLink(
  hubURL: "http://localhost:8080", deviceId: "phone-1", deviceName: "Test Phone", tokenRef: "secret:t",
  orgSlug: "o", username: "u")

/// Counts `onLocalWrite` calls.
private final class WriteCounter: Sendable {
  private let value = Mutex(0)
  var count: Int { value.withLock { $0 } }
  func bump() { value.withLock { $0 += 1 } }
}

@Suite(.timeLimit(.minutes(1))) struct MirrorTransportTests {
  @Test func archivedRefusalReachesAReopenedPhoneThread() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let payload: JSONValue = ["text": "continue", "sendFailure": "native_session_archived"]
    _ = try store.apply([
      change("displayItems", "item-1", "update", column: "payload", value: payload)
    ])
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0"))
    _ = try await client.ready()
    let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(read.items.first { $0.id == "item-1" }?.payload == payload)
    await client.close()
  }

  @Test func transportAnswersReadsAndRefusesWrites() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let client = WorkspaceClient(transport: transport)
    let hello = try await client.ready()
    #expect(hello.sequence == 0 && hello.coordinator.version == "0.2.0")
    #expect(hello.coordinator.pid == ProcessInfo.processInfo.processIdentifier)

    #expect(try await client.request(ThreadList.self, .init()).threads.count == 1)
    let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(read.items.count == 4)
    #expect(read.thread.title == "Renamed")
    #expect(read.turns.count == 2 && read.requests.count == 1)
    #expect(try await client.request(ConnectionList.self, .init()).connections.first?.target == "")
    #expect(try await client.request(DraftRead.self, .init(threadId: "thread-1")).draft == nil)
    #expect(try await client.request(ServerList.self, EmptyParams()).servers.isEmpty)
    let work = try await client.request(WorkspaceActiveWork.self, EmptyParams())
    #expect(work.turns.isEmpty && work.servers.isEmpty)
    let ping = try await client.request(SystemPing.self, EmptyParams())
    #expect(ping.epoch == hello.epoch && ping.coordinator.version == "0.2.0")

    let missing = await #expect(throws: WorkspaceError.self) {
      try await client.request(ThreadRead.self, .init(threadId: "nope"))
    }
    #expect(missing?.code == .notFound)

    let refused = await #expect(throws: WorkspaceError.self) {
      try await client.request(TurnSend.self, TurnSend.Params(threadId: "thread-1", text: "hi"))
    }
    #expect(refused?.code == .unsupportedCapability)
    #expect(
      refused?.message == "Until this iPhone is paired with your Mac's hub, chatting is done on the Mac.")
    let discovery = await #expect(throws: WorkspaceError.self) {
      try await client.request(ThreadDiscover.self, .init(connectionId: "conn-1"))
    }
    #expect(discovery?.code == .unsupportedCapability)
    let preview = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        ThreadPreview.self,
        .init(
          connectionId: "c", nativeSessionId: "s", workingDirectory: "/tmp", expectedAccountId: "a",
          expectedProfileRevision: 1, expectedNativeScope: "n"))
    }
    #expect(preview?.code == .unsupportedCapability)
    let adoption = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        ThreadImport.self, .init(connectionId: "conn-1", nativeSessionId: "s", workingDirectory: "/tmp"),
        options: .init(operationId: "adopt"))
    }
    #expect(adoption?.code == .unsupportedCapability)
    let refusedWithOperation = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        ThreadCreate.self, .init(connectionId: "conn-1", workingDirectory: "/tmp"),
        options: RequestOptions(operationId: "op-1"))
    }
    #expect(refusedWithOperation?.code == .unsupportedCapability)
    #expect(refusedWithOperation?.message.hasSuffix("is done on the Mac.") == true)
    await client.close()
  }

  @Test func deploymentInspectionIsNeverServedOrRelayedByThePhone() async throws {
    for method in WorkspaceProtocol.Method.allCases where method.rawValue.hasPrefix("deployment.") {
      #expect(!MirrorTransport.served.contains(method))
      #expect(MirrorTransport.relayed[method] == nil)
    }
    #expect(MirrorTransport.relayed[.deploymentInspect] == nil)
    let client = WorkspaceClient(
      transport: MirrorTransport(store: try MirrorStore.inMemory(), version: "0.2.0"))
    _ = try await client.ready()
    let refused = await #expect(throws: WorkspaceError.self) {
      try await client.request(DeploymentInspect.self, .init(stage: "/private", report: "/private/report"))
    }
    #expect(refused?.code == .unsupportedCapability)
    #expect(refused?.message.contains("the Mac") == true)
    await client.close()
  }

  @Test func transportRefusesEnvironmentCreateNamingTheMac() async throws {
    let client = WorkspaceClient(
      transport: MirrorTransport(store: try MirrorStore.inMemory(), version: "0.2.0"))
    _ = try await client.ready()
    let options = RequestOptions(operationId: "op-1")
    let create = await #expect(throws: WorkspaceError.self) {
      try await client.request(EnvironmentCreate.self, .init(name: "x", folders: ["/tmp"]), options: options)
    }
    #expect(create?.code == .unsupportedCapability)
    #expect(create?.message.contains("the Mac") == true)
    let update = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        EnvironmentUpdate.self, .init(environmentId: "p1", name: "x"), options: options)
    }
    #expect(update?.code == .unsupportedCapability && update?.message.contains("the Mac") == true)
    let delete = await #expect(throws: WorkspaceError.self) {
      try await client.request(EnvironmentDelete.self, .init(environmentId: "p1"), options: options)
    }
    #expect(delete?.code == .unsupportedCapability && delete?.message.contains("the Mac") == true)
    await client.close()
  }

  @Test func threadUpdateSetsTasksSeenAtAndAnnouncesTheThread() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(syncedLink)
    _ = try store.apply(try fixtureAsStored())
    let writes = WriteCounter()
    let transport = MirrorTransport(store: store, version: "0.2.0", onLocalWrite: { writes.bump() })
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    let events = await client.events()
    let updated = try await client.request(
      ThreadUpdate.self, .init(threadId: "thread-1", tasksSeenAt: "2026-12-14T10:05:00Z"),
      options: RequestOptions(operationId: "op-seen"))
    #expect(updated.thread.tasksSeenAt == "2026-12-14T10:05:00.000Z")
    #expect(writes.count == 1)
    var received: [AdapterEvent] = []
    for await envelope in events {
      received.append(envelope.event)
      if envelope.event.kind == .threadUpdated { break }
    }
    #expect(received.map(\.kind) == [.threadUpdated])
    #expect(received.first?.threadId == "thread-1")
    let bad = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        ThreadUpdate.self, .init(threadId: "thread-1", tasksSeenAt: "yesterday"),
        options: RequestOptions(operationId: "op-bad"))
    }
    #expect(bad?.code == .protocolInvalid && bad?.details?["reason"] == "invalid_timestamp")
    #expect(writes.count == 1)
    await client.close()
  }

  @Test func transportRenamesAndPublishes() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(syncedLink)
    _ = try store.apply(try fixtureAsStored())
    _ = try store.apply([
      change("environments", "p1", "insert", value: environmentJSON("p1")),
      change(
        "environmentFolders", "f1", "insert",
        value: folderJSON("f1", environmentId: "p1", path: "/Users/blove/repos/b4app")),
    ])
    let writes = WriteCounter()
    let transport = MirrorTransport(store: store, version: "0.2.0", onLocalWrite: { writes.bump() })
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    let events = await client.events()
    var n = 0
    func options() -> RequestOptions {
      n += 1
      return RequestOptions(operationId: "op-\(n)")
    }

    let listed = try await client.request(EnvironmentList.self, EmptyParams())
    #expect(listed.environments.map(\.id) == ["p1"] && listed.environments.first?.displayName == "b4app")
    #expect(writes.count == 0)

    let renamed = try await client.request(
      EnvironmentRename.self, .init(environmentId: "p1", name: "Agent Workspace"), options: options())
    #expect(renamed.environment.displayName == "Agent Workspace")
    let updated = try await client.request(
      ThreadUpdate.self, .init(threadId: "thread-1", title: "From phone", pinned: true), options: options())
    #expect(updated.thread.title == "From phone" && updated.thread.pinned)
    let draft = try await client.request(
      DraftSave.self, .init(threadId: "thread-1", text: "later"), options: options())
    #expect(draft.draft.text == "later")
    #expect(try await client.request(DraftRead.self, .init(threadId: "thread-1")).draft?.text == "later")
    let read = try await client.request(
      ThreadMarkRead.self, .init(threadId: "thread-1", turnId: "turn-1"), options: options())
    #expect(read.thread.readTurnId == "turn-1")
    #expect(writes.count == 4)
    #expect(store.outboxCount == 5)

    let missing = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        EnvironmentRename.self, .init(environmentId: "nope", name: "x"), options: options())
    }
    #expect(missing?.code == .notFound)
    let missingThread = await #expect(throws: WorkspaceError.self) {
      try await client.request(ThreadUpdate.self, .init(threadId: "nope", title: "x"), options: options())
    }
    #expect(missingThread?.code == .notFound)
    #expect(writes.count == 4)  // a refused write is not a local write

    // A pulled batch announces the environments it touched, and the threads its turns belong to.
    transport.publish(AppliedBatch(touchedThreadIds: ["thread-1"], touchedEnvironmentIds: ["p1"]))

    var received: [AdapterEvent] = []
    for await envelope in events {
      received.append(envelope.event)
      if received.count == 5 { break }
    }
    guard received.count == 5 else {
      Issue.record("Expected all five transport events before checking their order and payloads.")
      await client.close()
      return
    }
    // Rename, update, and mark-read each announce themselves (a draft is not part of the thread row),
    // in the order the writes were made, before the pulled batch's.
    #expect(received.prefix(3).map(\.kind) == [.environmentChanged, .threadUpdated, .threadUpdated])
    #expect(received[0].payload["environmentId"] == "p1")
    #expect(received[1].threadId == "thread-1" && received[2].threadId == "thread-1")
    #expect(Set(received.suffix(2).map(\.kind)) == [.environmentChanged, .threadUpdated])
    await client.close()
  }

  @Test func anUnavailableMirrorRefusesWritesAndSaysWhyInDiagnostics() async throws {
    let reason = "The mirror database needs rebuilding, but it holds edits not yet uploaded, so it was kept."
    let writes = WriteCounter()
    let transport = MirrorTransport(
      store: try MirrorStore.inMemory(), version: "0.2.0", onLocalWrite: { writes.bump() },
      unavailable: reason)
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    #expect(try await client.request(ThreadList.self, .init()).threads.isEmpty)
    let refused = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        DraftSave.self, .init(threadId: "thread-1", text: "x"), options: RequestOptions(operationId: "op-1"))
    }
    #expect(refused?.code == .endpointUnavailable && refused?.message == reason)
    #expect(writes.count == 0)
    let report = try await client.request(DiagnosticsRead.self, EmptyParams())
    #expect(report.recentErrors.first?.message == reason)
    await client.close()
  }

  @Test func diagnosticsCountsPendingUploads() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(syncedLink)
    _ = try store.apply(try fixtureAsStored())
    _ = try store.updateThread(id: "thread-1", title: "A", pinned: true, archived: nil)
    _ = try store.saveDraft(threadId: "thread-1", text: "x")
    try store.addRefusedUploads(3)
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0"))
    _ = try await client.ready()
    let report = try await client.request(DiagnosticsRead.self, EmptyParams())
    #expect(report.sync?.pendingUploads == 3)
    #expect(report.sync?.refusedUploads == 3)
    try store.completeUpload(through: 2, refused: 0)
    #expect(try await client.request(DiagnosticsRead.self, EmptyParams()).sync?.pendingUploads == 1)

    // An older sync section, from before uploads, reads as zero.
    let older = Data(#"{"hubURL":"h","deviceName":"d","cursor":1}"#.utf8)
    let sync = try JSONCoding.decoder.decode(SyncDiagnostic.self, from: older)
    #expect(sync.pendingUploads == 0 && sync.refusedUploads == 0)
    await client.close()
  }

  @Test func snapshotAndReplayFollowTheTransportsEpoch() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    var disabled = try #require(try fixtureAsStored()[0].value?.objectValue)
    disabled["id"] = "conn-2"
    disabled["enabled"] = false
    disabled["createdAt"] = "2026-10-31T12:30:00Z"
    _ = try store.apply([change("connections", "conn-2", "insert", value: .object(disabled))])
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0"))
    let hello = try await client.ready()

    let snapshot = try await client.request(EventsSnapshot.self, EmptyParams())
    #expect(snapshot.epoch == hello.epoch && snapshot.sequence == 0)
    #expect(snapshot.connections.map(\.id) == ["conn-1", "conn-2"])
    #expect(snapshot.threads.map(\.id) == ["thread-1"])
    #expect(snapshot.activeTurns.isEmpty)
    // Without a relay there is no presence to carry.
    #expect(snapshot.presence == nil)
    #expect(try await client.request(ConnectionList.self, .init()).connections.map(\.id) == ["conn-1"])
    #expect(
      try await client.request(ConnectionList.self, .init(includeDisabled: true)).connections.count == 2)

    let replay = try await client.request(EventsReplay.self, .init(epoch: hello.epoch, afterSequence: 0))
    #expect(replay.events.isEmpty)
    let desync = await #expect(throws: WorkspaceError.self) {
      try await client.request(EventsReplay.self, .init(epoch: "another", afterSequence: 0))
    }
    #expect(desync?.code == .snapshotRequired)
    await client.close()
  }

  /// Every way of reading a thread says where the event stream was when it was taken.
  @Test func readsSayWhereTheEventStreamWas() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    let start = try await client.peekThread(id: "thread-1", scope: .init()).position
    let hello = try await client.request(EventsSnapshot.self, EmptyParams())
    #expect(start == EventPosition(epoch: hello.epoch, sequence: 0))

    transport.publish(
      try store.apply([change("threads", "thread-1", "update", column: "title", value: "Renamed")]))
    let now = try await client.request(EventsSnapshot.self, EmptyParams())
    #expect(now.sequence > 0)
    let position = EventPosition(epoch: now.epoch, sequence: now.sequence)
    #expect(try await client.peekThread(id: "thread-1", scope: .init()).position == position)
    // Before the plain read: a thread already in front is not prepared.
    let prepared = try #require(await transport.prepareThread(id: "thread-1")?.activate(id: "thread-1"))
    #expect(prepared.read.position == position)
    #expect(try await client.request(ThreadRead.self, .init(threadId: "thread-1")).position == position)
    await client.close()
  }

  @Test func publishEmitsThreadConnectionAndItemEventsInSequence() async throws {
    let store = try MirrorStore.inMemory()
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let client = WorkspaceClient(transport: transport)
    var failure: (any Error)?
    do {
      let hello = try await client.ready()
      let events = await client.events()
      let fixture = try fixtureAsStored()

      transport.publish(try store.apply(Array(fixture.prefix(2))))
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      transport.publish(try store.apply(Array(fixture[2..<8])))

      var received: [EventEnvelope] = []
      for await envelope in events {
        received.append(envelope)
        if received.count == 7 { break }
      }
      try #require(received.map(\.sequence) == [1, 2, 3, 4, 5, 6, 7])
      #expect(received.allSatisfy { $0.epoch == hello.epoch })
      let kinds = received.map(\.event.kind)
      #expect(Set(kinds.prefix(2)) == [.threadUpdated, .connectionChanged])
      // The second batch's turns touch their thread (M8b), so it is published again before its items.
      #expect(kinds[2] == .threadUpdated)
      #expect(Array(kinds.suffix(4)) == Array(repeating: .messageCompleted, count: 4))

      let connection = try #require(received.first { $0.event.kind == .connectionChanged }?.event)
      #expect(connection.connectionId == "conn-1")
      #expect(connection.payload["status"] == "ready" && connection.payload["authStatus"] == "authenticated")
      let thread = try #require(received.first { $0.event.kind == .threadUpdated }?.event)
      #expect(try thread.payload["thread"]?.decode(ConversationThread.self).title == "Fix the login bug")
      let items = try received.suffix(4).map {
        try #require($0.event.payload["displayItem"]).decode(DisplayItem.self)
      }
      #expect(items.map(\.id) == ["item-1", "item-2", "item-3", "item-4"])
      #expect(received.suffix(4).allSatisfy { $0.event.threadId == "thread-1" })

      let ping = try await client.request(SystemPing.self, EmptyParams())
      #expect(ping.sequence == 7)
    } catch { failure = error }
    await client.close()
    if let failure { throw failure }
  }

  @Test func threadReadCarriesOpenAndRecentlyEndedTasks() async throws {
    let store = try MirrorStore.inMemory()
    let fixture = try fixtureAsStored()
    _ = try store.apply(Array(fixture.prefix(16)))
    func row(_ id: String, endedAt: String) throws -> StoredChange {
      change(
        "backgroundTasks", id, "insert",
        value: try JSONValue(
          encoding: BackgroundTask(
            id: id, threadId: "thread-1", runtime: "claude", nativeId: "native-\(id)",
            status: "completed", endReason: "exited", startedAt: "2026-12-13T10:00:00.000Z",
            endedAt: endedAt, updatedAt: endedAt)))
    }
    _ = try store.apply([
      try row("task-a", endedAt: "2026-12-14T11:00:00.000Z"),
      try row("task-b", endedAt: "2026-12-13T11:00:00.000Z"),
    ])
    let noon = try #require(Timestamp.date(from: "2026-12-14T12:00:00.000Z"))
    let transport = MirrorTransport(store: store, version: "0.2.0", wallNow: { noon })
    let client = WorkspaceClient(transport: transport)
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(read.backgroundTasks.map(\.id) == ["task-1", "task-a"])
      let peek = try await client.request(ThreadRead.self, .init(threadId: "thread-1", peek: true))
      #expect(peek.backgroundTasks.map(\.id) == ["task-1", "task-a"])
    } catch { failure = error }
    await client.close()
    if let failure { throw failure }
  }

  @Test func aSyncedTaskIsAnnouncedAndARemovedOneIsToo() async throws {
    let store = try MirrorStore.inMemory()
    let fixture = try fixtureAsStored()
    _ = try store.apply(Array(fixture.prefix(15)))
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let client = WorkspaceClient(transport: transport)
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      let events = await client.events()
      transport.publish(try store.apply([fixture[15]]))
      transport.publish(try store.apply([change("backgroundTasks", "task-1", "delete")]))
      var received: [AdapterEvent] = []
      for await envelope in events {
        received.append(envelope.event)
        if received.count == 4 { break }
      }
      #expect(
        received.map(\.kind) == [
          .threadUpdated, .backgroundTaskChanged, .threadUpdated, .backgroundTaskRemoved,
        ])
      let changed = received[1]
      #expect(changed.payload["backgroundTask"]?["id"] == "task-1")
      #expect(changed.threadId == "thread-1" && changed.connectionId == "conn-1")
      let removed = received[3]
      #expect(removed.payload["id"] == "task-1" && removed.payload["threadId"] == "thread-1")
      #expect(removed.threadId == "thread-1" && removed.connectionId == "conn-1")
    } catch { failure = error }
    await client.close()
    if let failure { throw failure }
  }

  /// A connection's change carries the whole row, so a client sees its new owner (a Mac that
  /// re-announced its rows, D-184), label, or models, not only its status. Without the row the phone
  /// kept the old owner until relaunched and offered no connection for the Mac's environments.
  @Test func aConnectionChangeCarriesTheWholeRow() async throws {
    let store = try MirrorStore.inMemory()
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    let events = await client.events()
    let fixture = try fixtureAsStored()
    transport.publish(try store.apply(Array(fixture.prefix(2))))

    let insert = try #require(fixture.first { $0.table == "connections" && $0.op == "insert" })
    transport.publish(
      try store.apply([
        change(
          "connections", insert.rowId, "insert", value: insert.value, deviceId: "mac-new",
          hlc: "000000000000-0000-mac-new")
      ]))

    var changes: [AdapterEvent] = []
    for await envelope in events where envelope.event.kind == .connectionChanged {
      changes.append(envelope.event)
      if changes.count == 2 { break }
    }
    let carried = try changes.map { try #require($0.payload["connection"]).decode(Connection.self) }
    #expect(carried.map(\.id) == [insert.rowId, insert.rowId])
    #expect(carried.map(\.ownerDeviceId) == ["mac-1", "mac-new"])
    #expect(changes.allSatisfy { $0.payload["status"] == "ready" })
    await client.close()
  }

  @Test func itemsOfAThreadNotReadAreNotPublished() async throws {
    let store = try MirrorStore.inMemory()
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    let events = await client.events()
    let fixture = try fixtureAsStored()
    transport.publish(try store.apply(Array(fixture.prefix(8))))
    transport.publish(try store.apply([fixture[9]]))  // the title update

    var kinds: [EventKind] = []
    for await envelope in events {
      kinds.append(envelope.event.kind)
      if kinds.count == 3 { break }
    }
    #expect(kinds.filter { $0 == .threadUpdated }.count == 2)
    #expect(!kinds.contains(.messageCompleted))
    await client.close()
  }

  @Test func diagnosticsDescribeTheMirrorAndItsLink() async throws {
    let path = NSTemporaryDirectory() + "mirror-\(UUID().uuidString.prefix(8)).sqlite"
    defer { MirrorStoreTests.remove(path) }
    let store = try MirrorStore(path: path)
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0"))
    let hello = try await client.ready()

    let unlinked = try await client.request(DiagnosticsRead.self, EmptyParams())
    #expect(unlinked.sync == nil)
    #expect(unlinked.coordinator.version == "0.2.0")
    #expect(unlinked.coordinator.epoch == hello.epoch)
    #expect(unlinked.coordinator.socketPath == "mirror")
    #expect(unlinked.coordinator.databasePath == path)
    #expect(unlinked.coordinator.dataDir == (path as NSString).deletingLastPathComponent)
    #expect(unlinked.coordinator.host == "iPhone")
    #expect(unlinked.host.platform == "macOS")
    #expect(unlinked.runtimes.isEmpty && unlinked.recentErrors.isEmpty)

    // A row this build cannot read is counted in the sync section.
    _ = try store.apply(Array(try fixtureAsStored().prefix(3)))
    var future = try #require(try fixtureAsStored()[3].value?.objectValue)
    future["submission"] = "teleported"
    _ = try store.apply([change("turns", "turn-2", "insert", value: .object(future))])

    try store.saveLink(
      MirrorLink(
        hubURL: "http://localhost:8080", deviceId: "phone-1", deviceName: "Test Phone", tokenRef: "secret:t",
        orgSlug: "o", username: "u", lastSyncAt: "2026-10-31T12:00:00Z",
        lastError: "Hub error 503 shutting_down"))
    try store.setCursor(7)
    let linked = try await client.request(DiagnosticsRead.self, EmptyParams())
    #expect(
      linked.sync
        == SyncDiagnostic(
          hubURL: "http://localhost:8080", deviceName: "Test Phone", cursor: 7,
          lastSyncAt: "2026-10-31T12:00:00Z",
          lastError: "Hub error 503 shutting_down", undecodableRows: 1, pendingUploads: 0,
          refusedUploads: 0))
    #expect(linked.coordinator.host == "Test Phone")
    #expect(linked.recentErrors.map(\.message) == ["Hub error 503 shutting_down"])
    // The token reference never leaves the store.
    let encoded = String(decoding: try JSONCoding.encoder.encode(linked), as: UTF8.self)
    #expect(!encoded.contains("secret:t"))
    await client.close()
  }

  /// Usage comes from the Mac through the hub (`connectionUsage`), so the phone's cards show it.
  @Test func usageReadServesTheMacsUsage() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let reading: JSONValue = [
      "weekly": ["usedPercent": 87, "windowMinutes": 10080], "blocked": false, "planType": "promax",
      "observedAt": "2026-11-02T10:00:00.000Z",
    ]
    _ = try store.apply([
      StoredChange(
        hubSeq: 20, deviceId: "mac-1", deviceSeq: 20, wall: 20, table: "connectionUsage", rowId: "conn-1",
        op: "insert", column: nil,
        value: ["connectionId": "conn-1", "reading": reading, "updatedAt": "2026-11-02T10:00:01.000Z"])
    ])
    let tokens: JSONValue = ["today": 7, "week": 22, "day": "2026-11-02", "weekStart": "2026-10-26"]
    _ = try store.apply([
      StoredChange(
        hubSeq: 21, deviceId: "mac-1", deviceSeq: 21, wall: 21, table: "connectionUsage", rowId: "conn-1",
        op: "update", column: "tokens", value: tokens)
    ])
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0"))
    _ = try await client.ready()
    let usage = try #require(try await client.request(UsageRead.self, EmptyParams()).usage.first)
    #expect(usage.connectionId == "conn-1")
    #expect(usage.reading?.planType == "promax")
    #expect(usage.reading?.weekly?.usedPercent == 87)
    #expect(usage.tokens == TokenTotals(today: 7, week: 22, day: "2026-11-02", weekStart: "2026-10-26"))
    await client.close()
  }

  /// A usage row from the Mac is announced, so an open Connections page updates without a reload.
  @Test func publishAnnouncesUsage() async throws {
    let store = try MirrorStore.inMemory()
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    let events = await client.events()
    _ = try store.apply(Array(try fixtureAsStored().prefix(1)))
    transport.publish(
      try store.apply([
        StoredChange(
          hubSeq: 20, deviceId: "mac-1", deviceSeq: 20, wall: 20, table: "connectionUsage", rowId: "conn-1",
          op: "insert", column: nil,
          value: [
            "connectionId": "conn-1", "tokens": ["today": 7, "week": 22],
            "updatedAt": "2026-11-02T10:00:01.000Z",
          ])
      ]))
    var usage: ConnectionUsage?
    for await envelope in events where envelope.event.kind == .usageChanged {
      usage = try envelope.event.payload["usage"]?.decode(ConnectionUsage.self)
      break
    }
    #expect(usage == ConnectionUsage(connectionId: "conn-1", tokens: TokenTotals(today: 7, week: 22)))
    await client.close()
  }

  @Test func diagnosticsCountUndecodableRowsWithoutReadingTheRowTables() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    var future = try #require(try fixtureAsStored()[3].value?.objectValue)
    future["status"] = "teleporting"
    _ = try store.apply([change("turns", "turn-2", "insert", value: .object(future))])
    try store.saveLink(
      MirrorLink(
        hubURL: "http://localhost:8080", deviceId: "phone-1", deviceName: "Test Phone", tokenRef: "secret:t",
        orgSlug: "o", username: "u"))
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0"))
    _ = try await client.ready()

    store.recordStatements()
    let report = try await client.request(DiagnosticsRead.self, EmptyParams())
    #expect(report.sync?.undecodableRows == 1)
    let statements = store.recordedStatements()
    #expect(statements.contains { $0.contains(#""undecodableRows""#) })
    for table in ["connections", "threads", "turns", "displayItems", "runtimeRequests", "drafts"] {
      #expect(!statements.contains { $0.contains("\"\(table)\"") }, "diagnostics read \(table)")
    }
    await client.close()
  }

  @Test func closeEndsTheStreamAndPublishAfterCloseIsANoOp() async throws {
    let store = try MirrorStore.inMemory()
    let transport = MirrorTransport(store: store, version: "0.2.0")
    var lines = transport.incoming.makeAsyncIterator()
    let hello = try #require(await lines.next())
    #expect(ServerEnvelope.decode(hello).map { if case .hello = $0 { true } else { false } } == true)
    await transport.close()
    transport.publish(try store.apply(Array(try fixtureAsStored().prefix(2))))
    #expect(await lines.next() == nil)
    let refused = await #expect(throws: WorkspaceError.self) { try await transport.send(Data("{}".utf8)) }
    #expect(refused?.code == .endpointUnavailable)
  }

  @Test func malformedAndUnknownCommandsAreAnswered() async throws {
    let transport = MirrorTransport(store: try MirrorStore.inMemory(), version: "0.2.0")
    var lines = transport.incoming.makeAsyncIterator()
    _ = await lines.next()  // hello
    try await transport.send(
      Data(#"{"protocolVersion":1,"kind":"command","requestId":"r1","method":"nope.nope"}"#.utf8))
    let unknown = try JSONCoding.decoder.decode(ResponseEnvelope.self, from: try #require(await lines.next()))
    #expect(unknown.requestId == "r1" && unknown.error?.code == .methodUnknown)
    try await transport.send(Data("not json".utf8))
    let malformed = try JSONCoding.decoder.decode(
      ResponseEnvelope.self, from: try #require(await lines.next()))
    #expect(malformed.requestId == "unknown" && malformed.error?.code == .protocolInvalid)
    await transport.close()
  }

  @Test func unservedCommandsSayDoneOnTheMac() async throws {
    let h = RelayHarness()
    let client = WorkspaceClient(
      transport: MirrorTransport(store: try MirrorStore.inMemory(), version: "0.2.0", relay: h.relay))
    _ = try await client.ready()
    let options = RequestOptions(operationId: "op-1")
    var refusals: [WorkspaceError?] = []
    refusals.append(
      await #expect(throws: WorkspaceError.self) {
        try await client.request(ThreadDiscover.self, .init(connectionId: "conn-1"))
      })
    refusals.append(
      await #expect(throws: WorkspaceError.self) {
        try await client.request(
          ThreadImport.self, .init(connectionId: "conn-1", nativeSessionId: "s", workingDirectory: "/tmp"),
          options: options)
      })
    refusals.append(
      await #expect(throws: WorkspaceError.self) {
        try await client.request(
          ThreadCreate.self, .init(connectionId: "conn-1", workingDirectory: "/tmp"), options: options)
      })
    refusals.append(
      await #expect(throws: WorkspaceError.self) {
        try await client.request(TurnAbandon.self, .init(threadId: "thread-1"), options: options)
      })
    refusals.append(
      await #expect(throws: WorkspaceError.self) {
        try await client.request(ServerStart.self, .init(serverId: "s1"), options: options)
      })
    refusals.append(
      await #expect(throws: WorkspaceError.self) {
        try await client.request(HubLeave.self, EmptyParams(), options: options)
      })
    for refusal in refusals {
      #expect(refusal?.code == .unsupportedCapability)
      #expect(refusal?.message.hasSuffix("is done on the Mac.") == true, "\(refusal?.message ?? "")")
      #expect(refusal?.message.contains("M8c") == false)
    }
    await client.close()
  }

  // MARK: - Through the relay

  @Test func watchesTheMostRecentlyReadThread() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    _ = try await client.ready()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-1"))
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-2"))
    #expect(try await RelayHarness.nextFrame(socket) == .unwatch(threadId: "thread-1"))
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-2"))
    #expect(await h.relay.watched == ["thread-2"])
    await client.close()
    await h.relay.stop()
  }

  @Test func boundedPeeksKeepTheTailAndNeverTruncateTheLiveRead() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let transport = MirrorTransport(store: store, version: "test")
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    let summary = try await client.peekThread(id: "thread-1", scope: .init())
    #expect(summary.items.isEmpty && summary.turns.isEmpty && summary.backgroundTasks.isEmpty)
    #expect(summary.requests.count == 1)
    let preview = try await client.peekThread(id: "thread-1", scope: .init(itemLimit: 1))
    #expect(preview.items.map(\.id) == ["item-4"])
    #expect(preview.requests == summary.requests)
    #expect(transport.overlaidThreadIds.isEmpty)
    let live = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(live.items.count == 4)
    #expect(live.items.last == preview.items.last)
    #expect(live.turns.last == preview.turns.last)
    await client.close()
  }

  @Test func preparingKeepsTheWatchAndActivatingUsesNoSQLiteReads() async throws {
    let (store, h, socket) = try await relayedMirror()
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: h.relay)
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-2"))
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-2"))
    let draft = try store.saveDraft(threadId: "thread-1", text: "unsent")
    let preview = try #require(await client.prepareThread(id: "thread-1"))
    // A draft flush on departure and a synced rename on the other thread
    // do not force a second full read of the destination.
    _ = try store.saveDraft(threadId: "thread-2", text: "leaving")
    _ = try store.apply([change("threads", "thread-2", "update", column: "title", value: "other")])
    #expect(preview.activate(id: "thread-2") == nil)
    #expect(transport.overlaidThreadIds == ["thread-2"])
    #expect(await h.relay.watched == ["thread-2"])
    store.recordStatements()
    let ready = try #require(preview.activate(id: "thread-1"))
    #expect(store.recordedStatements().isEmpty)
    #expect(ready.draft == draft)
    #expect(ready.read.items.count == 4)
    #expect(try await RelayHarness.nextFrame(socket) == .unwatch(threadId: "thread-2"))
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-1"))
    #expect(transport.overlaidThreadIds == ["thread-1"])
    var live = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    // The stream can have moved on between the two.
    live.position = ready.read.position
    #expect(ready.read == live)
    await client.close()
    await h.relay.stop()
  }

  @Test func aSyncOrCloseInvalidatesThePreparedThreadWithoutChangingFocus() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    let before = try #require(await client.prepareThread(id: "thread-1"))
    _ = try store.apply([
      change("displayItems", "item-1", "update", column: "payload", value: ["text": "new"])
    ])
    #expect(before.activate(id: "thread-1") == nil)
    #expect(transport.overlaidThreadIds.isEmpty)
    let after = try #require(await client.prepareThread(id: "thread-1"))
    await client.close()
    #expect(after.activate(id: "thread-1") == nil)
    #expect(transport.overlaidThreadIds.isEmpty)
  }

  @Test func aPeekReadKeepsTheWatchAndTheOverlayOnTheOpenThread() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-1"))
    let started = agent("item-9", native: "native-item-9", text: "", sequence: 9)
    socket.deliver(.event(try itemEvent(.messageStarted, started)))
    _ = try await collect(&events, until: .messageStarted)

    // A neighbour's read is a peek: it answers from the store and moves neither the watch nor the overlay.
    let peeked = try await client.request(ThreadRead.self, .init(threadId: "thread-2", peek: true))
    #expect(peeked.thread.id == "thread-2")
    #expect(await h.relay.watched == ["thread-1"])
    let reread = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(reread.items.map(\.id) == ["item-1", "item-2", "item-3", "item-4", "item-9"])
    // Reading thread-1 again sends nothing: the next frame is thread-2's watch, from an ordinary read.
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-2"))
    #expect(try await RelayHarness.nextFrame(socket) == .unwatch(threadId: "thread-1"))
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-2"))
    await client.close()
    await h.relay.stop()
  }

  @Test func lateDeltaForACompletedItemIsIgnored() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))

    // item-2 is stored and its turn has finished; item-4 is stored but its turn still runs.
    socket.deliver(.event(delta("stale", native: "native-item-2")))
    socket.deliver(.event(delta(" more", native: "native-item-4")))
    let item = agent("item-9", native: "native-item-9", text: "Done", sequence: 9)
    socket.deliver(.event(try itemEvent(.messageCompleted, item)))
    socket.deliver(.event(delta("late", native: "native-item-9")))
    socket.deliver(.event(marker()))

    let seen = try await collect(&events, until: .turnStateChanged)
    #expect(seen.map(\.kind) == [.messageDelta, .messageCompleted, .turnStateChanged])
    #expect(seen[0].nativeIds["itemId"] == "native-item-4" && seen[0].payload["delta"] == " more")
    await client.close()
    await h.relay.stop()
  }

  /// A start that comes after its message's end, relayed or brought by sync, is not passed on: the model takes
  /// a later event to be the newer.
  @Test func aLateStartIsNotAnnounced() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    let before = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))

    // item-2 is stored and its turn has finished; item-4's turn still runs.
    for stored in before.items where ["item-2", "item-4"].contains(stored.id) {
      var start = stored
      start.payload = ["text": ""]
      socket.deliver(.event(try itemEvent(.messageStarted, start)))
    }
    let item = agent("item-9", native: "native-item-9", text: "Done", sequence: 9)
    socket.deliver(.event(try itemEvent(.messageCompleted, item)))
    var start = item
    start.payload = ["text": ""]
    socket.deliver(.event(try itemEvent(.messageStarted, start)))
    // A tool's row can go on after its turn.
    var agentRow = agent("item-10", native: "native-item-10", turnId: "turn-1", text: "", sequence: 10)
    agentRow.role = .tool
    socket.deliver(.event(try itemEvent(.toolStarted, agentRow)))
    socket.deliver(.event(marker()))

    let seen = try await collect(&events, until: .turnStateChanged)
    #expect(seen.map(\.kind) == [.messageStarted, .messageCompleted, .toolStarted, .turnStateChanged])
    #expect(seen[0].nativeIds["itemId"] == "native-item-4")
    let after = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(after.items.first { $0.id == "item-2" } == before.items.first { $0.id == "item-2" })
    #expect(after.items.first { $0.id == "item-9" } == item)
    await client.close()
    await h.relay.stop()
  }

  @Test func aStreamGapCompletesOpenItemsAndMutesThem() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))

    let started = agent("item-9", native: "native-item-9", text: "", sequence: 9)
    socket.deliver(.event(try itemEvent(.messageStarted, started)))
    socket.deliver(.event(delta("Hel", native: "native-item-9")))
    socket.deliver(.streamGap(threadId: "thread-1"))
    socket.deliver(.event(delta("lo", native: "native-item-9")))
    let done = agent("item-9", native: "native-item-9", text: "Hello", sequence: 9)
    socket.deliver(.event(try itemEvent(.messageCompleted, done)))
    socket.deliver(.event(delta("!", native: "native-item-9")))
    socket.deliver(.event(marker()))

    let seen = try await collect(&events, until: .turnStateChanged)
    #expect(
      seen.map(\.kind) == [
        .messageStarted, .messageDelta, .messageCompleted, .messageCompleted, .turnStateChanged,
      ])
    // The gap ends the open item's live text (as its last known state), and its later deltas are dropped.
    #expect(try seen[2].payload["displayItem"]?.decode(DisplayItem.self) == started)
    #expect(try seen[3].payload["displayItem"]?.decode(DisplayItem.self) == done)

    // A dropped link is a gap too.
    socket.deliver(
      .event(
        try itemEvent(.messageStarted, agent("item-10", native: "native-item-10", text: "", sequence: 10))))
    socket.deliver(.event(delta("Hi", native: "native-item-10")))
    _ = try await collect(&events, until: .messageDelta)
    socket.closeFromHub(code: 1001)
    let afterDrop = try await collect(&events, until: .messageCompleted)
    #expect(afterDrop.last?.nativeIds["itemId"] == "native-item-10")
    await client.close()
    await h.relay.stop()
  }

  @Test func aSyncedRowOfAStreamingItemKeepsItsLiveText() async throws {
    let (store, h, socket) = try await relayedMirror()
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: h.relay)
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))

    let started = agent("item-9", native: "native-item-9", text: "", sequence: 9)
    socket.deliver(.event(try itemEvent(.messageStarted, started)))
    socket.deliver(.event(delta("Hel", native: "native-item-9")))
    _ = try await collect(&events, until: .messageDelta)

    // A relayed item not yet synced is part of the thread when it is read again.
    let reread = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(reread.items.map(\.id) == ["item-1", "item-2", "item-3", "item-4", "item-9"])

    // The Mac's started row arrives first: announced as started, so the live text stays.
    transport.publish(
      try store.apply([change("displayItems", "item-9", "insert", value: try JSONValue(encoding: started))]))
    #expect(try await collect(&events, until: .messageStarted).last?.nativeIds["itemId"] == "native-item-9")
    let done = agent("item-9", native: "native-item-9", text: "Hello", sequence: 9)
    socket.deliver(.event(try itemEvent(.messageCompleted, done)))
    _ = try await collect(&events, until: .messageCompleted)
    // A started row synced after the relayed completion does not take the finished text back.
    transport.publish(
      try store.apply([change("displayItems", "item-9", "update", column: "role", value: "assistant")]))
    let late = try await collect(&events, until: .messageCompleted)
    #expect(try late.last?.payload["displayItem"]?.decode(DisplayItem.self) == done)
    // Until the synced row catches up, the relayed completed item is what a read shows.
    #expect(try await client.request(ThreadRead.self, .init(threadId: "thread-1")).items.last == done)

    // Once complete, a synced row is an ordinary completed item, and the read is the store's alone.
    transport.publish(
      try store.apply([
        change("displayItems", "item-9", "update", column: "payload", value: ["text": "Hello"]),
        change("turns", "turn-2", "update", column: "status", value: "terminal"),
      ]))
    let synced = try await collect(&events, until: .messageCompleted)
    #expect(try synced.last?.payload["displayItem"]?.decode(DisplayItem.self).payload["text"] == "Hello")
    let final = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(final.items.map(\.id) == ["item-1", "item-2", "item-3", "item-4", "item-9"])
    #expect(final.items.last?.payload["text"] == "Hello")
    await client.close()
    await h.relay.stop()
  }

  @Test func threadStartPlaceholderBuffersAndIsReplacedByTheRow() async throws {
    let (store, h, socket) = try await relayedMirror()
    let now = ManualNow()
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: h.relay, now: now.now)
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()

    let params = ThreadStart.Params(
      threadId: "thread-new", environmentId: "p1", connectionId: "conn-1", folder: "/Users/brian/project",
      text: "Hi")
    async let started = client.request(ThreadStart.self, params, options: RequestOptions(operationId: "op-s"))
    #expect(
      try await RelayHarness.nextFrame(socket)
        == .command(id: "op-s", method: .threadStart, params: try JSONValue(encoding: params)))

    // The hub watches the new thread for the phone at once, so its events can beat the reply.
    let turn = relayTurn("turn-new", threadId: "thread-new", operationId: "op-s")
    let user = DisplayItem(
      id: "item-u", threadId: "thread-new", turnId: "turn-new", role: .user, type: "userMessage",
      payload: ["text": "Hi"], sequence: 1, provenance: .live, createdAt: "2026-11-01T10:00:00.000Z")
    let reply = agent(
      "item-a", native: "native-a", turnId: "turn-new", text: "", sequence: 2, threadId: "thread-new")
    socket.deliver(.event(try itemEvent(.messageStarted, user)))
    socket.deliver(
      .event(
        AdapterEvent(
          kind: .turnAcknowledged, connectionId: "conn-1", threadId: "thread-new", turnId: "turn-new",
          payload: ["turn": try JSONValue(encoding: turn)])))
    socket.deliver(.event(try itemEvent(.messageStarted, reply)))
    socket.deliver(.event(delta("Hel", native: "native-a", threadId: "thread-new")))
    socket.deliver(.event(delta("lo", native: "native-a", threadId: "thread-new")))
    // Replies and the transport's event subscription progress independently. Drain through a
    // marker on another thread so both deltas really precede the first read of the placeholder.
    socket.deliver(.event(marker()))
    let beforeRead = try await collect(&events, until: .turnStateChanged)
    #expect(beforeRead.map(\.kind) == [.turnStateChanged])
    let thread = ConversationThread(
      id: "thread-new", connectionId: "conn-1", nativeThreadId: "native-new",
      nativeScope: "/Users/brian/project",
      title: "Hi", context: "/Users/brian/project", createdAt: "2026-11-01T10:00:00.000Z",
      updatedAt: "2026-11-01T10:00:00.000Z", environmentId: "p1")
    socket.deliver(
      .reply(id: "op-s", result: try JSONValue(encoding: ThreadStart.Result(thread: thread, turn: turn))))
    #expect(try await started.thread == thread)

    // Not in the mirror yet: the read answers with the placeholder and what its events said.
    let read = try await client.request(ThreadRead.self, .init(threadId: "thread-new"))
    #expect(read.thread == thread)
    #expect(read.turns == [turn])
    #expect(read.items.map(\.id) == ["item-u", "item-a"])
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-new"))

    let summary = try await client.peekThread(id: "thread-new", scope: .init())
    #expect(summary.turns.isEmpty && summary.items.isEmpty)
    let pending = try await client.peekThread(id: "thread-new", scope: .init(pendingOperationId: "op-s"))
    #expect(pending.turns == [turn] && pending.items.isEmpty)

    // The buffered text reaches the model with the next delta, so nothing streamed is lost.
    socket.deliver(.event(delta("!", native: "native-a", threadId: "thread-new")))
    let first = try await collect(&events, until: .messageDelta)
    #expect(first.count == 1 && first[0].payload["delta"] == "Hello!")

    // The synced row replaces the placeholder, and outlives its two minutes.
    var row = try #require(try fixtureAsStored()[1].value?.objectValue)
    row["id"] = "thread-new"
    row["nativeThreadId"] = "native-new"
    row["title"] = "From the Mac"
    store.recordStatements()
    transport.publish(try store.apply([change("threads", "thread-new", "insert", value: .object(row))]))
    #expect(store.recordedStatements().contains { $0.contains(#""updatedAt" AS value FROM "turns""#) })
    #expect(!store.recordedStatements().contains { $0.contains(#"SELECT * FROM "turns""#) })
    let updated = try await collect(&events, until: .threadUpdated)
    #expect(updated.last?.threadId == "thread-new")
    now.advance(by: .seconds(180))
    let synced = try await client.request(ThreadRead.self, .init(threadId: "thread-new"))
    #expect(synced.thread.title == "From the Mac")
    #expect(synced.items.map(\.id) == ["item-u", "item-a"])
    await client.close()
    await h.relay.stop()
  }

  /// A started thread the phone never opened: once its row arrives, nothing of it stays in memory, and
  /// the hub's auto-watch cannot grow it again.
  @Test func theRowOfAnUnreadStartedThreadDropsItsRelayedState() async throws {
    let (store, h, socket) = try await relayedMirror()
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: h.relay)
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))

    let params = ThreadStart.Params(
      threadId: "thread-new", environmentId: "p1", connectionId: "conn-1", text: "Hi")
    async let started = client.request(ThreadStart.self, params, options: RequestOptions(operationId: "op-s"))
    _ = try await RelayHarness.nextCommand(socket)
    let turn = relayTurn("turn-new", threadId: "thread-new", operationId: "op-s")
    let thread = ConversationThread(id: "thread-new", connectionId: "conn-1", nativeThreadId: "native-new")
    socket.deliver(
      .reply(id: "op-s", result: try JSONValue(encoding: ThreadStart.Result(thread: thread, turn: turn))))
    _ = try await started
    #expect(transport.overlaidThreadIds == ["thread-1", "thread-new"])

    var row = try #require(try fixtureAsStored()[1].value?.objectValue)
    row["id"] = "thread-new"
    row["nativeThreadId"] = "native-new"
    transport.publish(try store.apply([change("threads", "thread-new", "insert", value: .object(row))]))
    _ = try await collect(&events, until: .threadUpdated)
    #expect(transport.overlaidThreadIds == ["thread-1"])

    // Later relayed events for it pass through without being kept.
    let item = agent(
      "item-n", native: "native-n", turnId: "turn-new", text: "", sequence: 1, threadId: "thread-new")
    socket.deliver(.event(try itemEvent(.messageStarted, item)))
    _ = try await collect(&events, until: .messageStarted)
    #expect(transport.overlaidThreadIds == ["thread-1"])
    await client.close()
    await h.relay.stop()
  }

  @Test func placeholderExpiresAfterTwoMinutes() async throws {
    let (store, h, socket) = try await relayedMirror()
    let now = ManualNow()
    let client = WorkspaceClient(
      transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay, now: now.now))
    _ = try await client.ready()
    let params = ThreadStart.Params(
      threadId: "thread-new", environmentId: "p1", connectionId: "conn-1", text: "Hi")
    async let started = client.request(ThreadStart.self, params, options: RequestOptions(operationId: "op-s"))
    _ = try await RelayHarness.nextFrame(socket)
    let turn = relayTurn("turn-new", threadId: "thread-new", operationId: "op-s")
    let thread = ConversationThread(
      id: "thread-new", connectionId: "conn-1", nativeThreadId: "n", title: "Hi")
    socket.deliver(
      .reply(id: "op-s", result: try JSONValue(encoding: ThreadStart.Result(thread: thread, turn: turn))))
    _ = try await started

    now.advance(by: .seconds(119))
    #expect(try await client.request(ThreadRead.self, .init(threadId: "thread-new")).thread == thread)
    now.advance(by: .seconds(2))
    let gone = await #expect(throws: WorkspaceError.self) {
      try await client.request(ThreadRead.self, .init(threadId: "thread-new"))
    }
    #expect(gone?.code == .notFound)

    // A refused start leaves no placeholder behind.
    let other = ThreadStart.Params(
      threadId: "thread-other", environmentId: "p1", connectionId: "conn-1", text: "Hi")
    let refused = Task {
      try await client.request(ThreadStart.self, other, options: RequestOptions(operationId: "op-t"))
    }
    #expect(
      try await RelayHarness.nextCommand(socket)
        == .command(id: "op-t", method: .threadStart, params: try JSONValue(encoding: other)))
    socket.deliver(.reply(id: "op-t", error: RelayWireError(.deviceOffline, "offline")))
    let refusal = await #expect(throws: WorkspaceError.self) { try await refused.value }
    #expect(refusal?.code == .deviceOffline)
    await #expect(throws: WorkspaceError.self) {
      try await client.request(ThreadRead.self, .init(threadId: "thread-other"))
    }
    await client.close()
    await h.relay.stop()
  }

  /// The hub watches a started thread for the phone; a start refused before its turn was made gives
  /// that watch back, so refusals never use up the link's four. One whose turn exists keeps it.
  @Test func environmentEditsGoToTheMacAndKeepTheOwnerTheMirrorKnows() async throws {
    let (store, h, socket) = try await relayedMirror()
    _ = try store.apply([
      change("environments", "p1", "insert", value: environmentJSON("p1")),
      change(
        "environmentFolders", "f1", "insert", value: folderJSON("f1", environmentId: "p1", path: "/work/app")),
    ])
    let owner = try #require(try store.environments().first?.ownerDeviceId)
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    _ = try await client.ready()
    let options = RequestOptions(operationId: "op-1")

    // An update goes to the Mac as it is; the environment it returns (the Mac sends no owner) gets the
    // mirror's owner back, so the phone keeps routing to that Mac.
    let update = EnvironmentUpdate.Params(environmentId: "p1", addFolders: ["~/work/docs"])
    let updating = Task { try await client.request(EnvironmentUpdate.self, update, options: options) }
    guard
      case .command(let id, .environmentUpdate, let params, _, _) = try await RelayHarness.nextCommand(socket)
    else {
      Issue.record("expected environment.update")
      return
    }
    #expect(params == (try JSONValue(encoding: update)))
    var edited = WorkEnvironment(id: "p1", name: "", manual: true, folders: [])
    socket.deliver(
      .reply(id: id, result: try JSONValue(encoding: EnvironmentUpdate.Result(environment: edited))))
    #expect(try await updating.value.environment.ownerDeviceId == owner)

    // A new environment is not in the mirror yet: it has no owner until its row syncs.
    let create = EnvironmentCreate.Params(
      name: "New", folders: ["/work/new"], environmentId: "p-new", deviceId: owner)
    let creating = Task { try await client.request(EnvironmentCreate.self, create, options: options) }
    guard
      case .command(let createId, .environmentCreate, let createParams, _, _) =
        try await RelayHarness.nextCommand(socket)
    else {
      Issue.record("expected environment.create")
      return
    }
    #expect(createParams["deviceId"] == .string(owner) && createParams["environmentId"] == "p-new")
    edited.id = "p-new"
    socket.deliver(
      .reply(id: createId, result: try JSONValue(encoding: EnvironmentCreate.Result(environment: edited))))
    #expect(try await creating.value.environment.ownerDeviceId == nil)

    // The Mac's refusal is the phone's answer, word for word, and the mirror is untouched.
    let deleting = Task {
      try await client.request(
        EnvironmentDelete.self, EnvironmentDelete.Params(environmentId: "p1"), options: options)
    }
    guard
      case .command(let deleteId, .environmentDelete, _, _, _) = try await RelayHarness.nextCommand(socket)
    else {
      Issue.record("expected environment.delete")
      return
    }
    socket.deliver(
      .reply(
        id: deleteId,
        error: RelayWireError(
          .protocolInvalid, "Environment app is automatic; only manual environments can be deleted.")
      ))
    let refused = await #expect(throws: WorkspaceError.self) { try await deleting.value }
    #expect(
      refused?.code == .protocolInvalid && refused?.message.hasPrefix("Environment app is automatic") == true)
    #expect(try store.environments().map(\.id) == ["p1"])
    await client.close()
    await h.relay.stop()
  }

  @Test func aRefusedStartLetsGoOfItsAutoWatch() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    _ = try await client.ready()
    let refused = ThreadStart.Params(
      threadId: "thread-refused", environmentId: "p1", connectionId: "conn-1", text: "Hi")
    let first = Task {
      try await client.request(ThreadStart.self, refused, options: RequestOptions(operationId: "op-r"))
    }
    #expect(
      try await RelayHarness.nextCommand(socket)
        == .command(id: "op-r", method: .threadStart, params: try JSONValue(encoding: refused)))
    socket.deliver(
      .reply(
        id: "op-r",
        error: RelayWireError(
          .protocolInvalid, "locked", details: ["reason": "turn_active", "blockingTurnId": "turn-9"])))
    await #expect(throws: WorkspaceError.self) { try await first.value }
    // Sent before the refusal is answered, so ahead of the watch of the thread read next.
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-2"))
    #expect(try await RelayHarness.nextFrame(socket) == .unwatch(threadId: "thread-refused"))
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-2"))

    let failed = ThreadStart.Params(
      threadId: "thread-failed", environmentId: "p1", connectionId: "conn-1", text: "Hi")
    let second = Task {
      try await client.request(ThreadStart.self, failed, options: RequestOptions(operationId: "op-f"))
    }
    #expect(
      try await RelayHarness.nextCommand(socket)
        == .command(id: "op-f", method: .threadStart, params: try JSONValue(encoding: failed)))
    socket.deliver(
      .reply(id: "op-f", error: RelayWireError(.internalError, "failed", details: ["turnId": "turn-f"])))
    await #expect(throws: WorkspaceError.self) { try await second.value }
    // Nothing more is sent: the next frames are the move from thread-2 to the thread read next.
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(try await RelayHarness.nextFrame(socket) == .unwatch(threadId: "thread-2"))
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-1"))
    await client.close()
    await h.relay.stop()
  }

  // MARK: - Stopping a background task

  /// A question relayed before its synced row, then swiped: the dismissal hides the relayed copy too,
  /// and once the row arrives (and later resolves) the relayed copy never brings it back.
  @Test func aSwipedQuestionStaysHiddenInTheRelayedOverlay() async throws {
    let (store, h, socket) = try await relayedMirror()
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: h.relay)
    let client = WorkspaceClient(transport: transport)
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      var events = (await client.events()).makeAsyncIterator()
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      let question = asyncQuestion("q-late")
      socket.deliver(
        .event(
          AdapterEvent(
            kind: .runtimeRequestOpened, connectionId: "conn-1", threadId: "thread-1",
            payload: ["runtimeRequest": try JSONValue(encoding: question)])))
      _ = try await collect(&events, until: .runtimeRequestOpened)
      let shown = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(shown.requests.map(\.id).contains("q-late"))

      #expect(try store.queueQuestionDismissal(notificationKey: "request:q-late"))
      let swiped = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(!swiped.requests.map(\.id).contains("q-late"), "the relayed copy of a swiped question")

      transport.publish(
        try store.apply([
          change("runtimeRequests", "q-late", "insert", value: try JSONValue(encoding: question))
        ]))
      let synced = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(!synced.requests.map(\.id).contains("q-late"))
      #expect(try store.queuedQuestionDismissals().map(\.requestId) == ["q-late"])

      // The Mac takes the dismissal: the row resolves and the queue lets go of it.
      transport.publish(
        try store.apply([change("runtimeRequests", "q-late", "update", column: "state", value: "resolved")]))
      #expect(try store.queuedQuestionDismissals().isEmpty)
      let after = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(!after.requests.map(\.id).contains("q-late"), "the relayed copy came back")
    } catch { failure = error }
    await client.close()
    await h.relay.stop()
    if let failure { throw failure }
  }

  @Test func stoppingATaskGoesToTheMacAndTheReplyShowsAtOnce() async throws {
    let (store, h, socket) = try await runningTaskMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      var events = (await client.events()).makeAsyncIterator()
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      let stopped = try await stop(client, socket, .init(taskId: "task-1"), reply: [stoppingTask1()])
      #expect(stopped.tasks == [stoppingTask1()])
      let changed = try await collect(&events, until: .backgroundTaskChanged)
      #expect(changed.map(\.kind) == [.backgroundTaskChanged])
      #expect(changed.last?.payload["backgroundTask"]?["status"] == "stopping")
      #expect(changed.last?.threadId == "thread-1" && changed.last?.connectionId == "conn-1")

      let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(read.backgroundTasks.map(\.status) == ["stopping"])
      #expect(try store.backgroundTask(id: "task-1")?.status == "running")
      #expect(read.thread.activity?.runningTasks == 1)
    } catch { failure = error }
    await client.close()
    await h.relay.stop()
    if let failure { throw failure }
  }

  @Test func theSyncedRowReplacesTheReply() async throws {
    let (store, h, socket) = try await runningTaskMirror()
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: h.relay)
    let client = WorkspaceClient(transport: transport)
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      _ = try await stop(client, socket, .init(taskId: "task-1"), reply: [stoppingTask1()])
      transport.publish(
        try store.apply([
          change("backgroundTasks", "task-1", "update", column: "status", value: "stopped"),
          change(
            "backgroundTasks", "task-1", "update", column: "updatedAt", value: "2026-10-31T10:05:02.000Z"),
        ]))
      let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(read.backgroundTasks.map(\.status) == ["stopped"])
      // The held reply is gone: nothing can bring `stopping` back.
      let again = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(again.backgroundTasks.map(\.status) == ["stopped"])
    } catch { failure = error }
    await client.close()
    await h.relay.stop()
    if let failure { throw failure }
  }

  @Test func anOlderSyncedRowDoesNotTakeStoppingBack() async throws {
    let (store, h, socket) = try await runningTaskMirror()
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: h.relay)
    let client = WorkspaceClient(transport: transport)
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      var events = (await client.events()).makeAsyncIterator()
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      _ = try await stop(client, socket, .init(taskId: "task-1"), reply: [stoppingTask1()])
      _ = try await collect(&events, until: .backgroundTaskChanged)
      let details: JSONValue = ["v": 1, "command": "npm run dev", "url": "http://localhost:5174"]
      transport.publish(
        try store.apply([change("backgroundTasks", "task-1", "update", column: "details", value: details)]))
      #expect(try store.backgroundTask(id: "task-1")?.updatedAt == "2026-10-31T10:00:16.000Z")
      // The event says what the read says: the held row, not the older synced one.
      let announced = try await collect(&events, until: .backgroundTaskChanged)
      #expect(announced.last?.payload["backgroundTask"]?["status"] == "stopping")
      let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(read.backgroundTasks.map(\.status) == ["stopping"])
    } catch { failure = error }
    await client.close()
    await h.relay.stop()
    if let failure { throw failure }
  }

  @Test func aLateStopReplyNeverUndoesANewerSyncedRow() async throws {
    let (store, h, socket) = try await runningTaskMirror()
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: h.relay)
    let client = WorkspaceClient(transport: transport)
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      var events = (await client.events()).makeAsyncIterator()
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      let stopping = Task {
        try await client.request(
          BackgroundTaskStop.self, .init(taskId: "task-1"), options: RequestOptions(operationId: "op-stop"))
      }
      guard case .command(let id, .backgroundTaskStop, _, _, _) = try await RelayHarness.nextCommand(socket)
      else {
        Issue.record("expected backgroundTask.stop")
        return
      }
      // Sync brings the stopped row before the Mac's reply arrives.
      transport.publish(
        try store.apply([
          change("backgroundTasks", "task-1", "update", column: "status", value: "stopped"),
          change(
            "backgroundTasks", "task-1", "update", column: "updatedAt", value: "2026-10-31T10:05:02.000Z"),
        ]))
      let synced = try await collect(&events, until: .backgroundTaskChanged)
      #expect(synced.last?.payload["backgroundTask"]?["status"] == "stopped")
      socket.deliver(
        .reply(id: id, result: try JSONValue(encoding: BackgroundTaskStop.Result(tasks: [stoppingTask1()]))))
      // The caller still gets the Mac's reply as it is.
      #expect(try await stopping.value.tasks == [stoppingTask1()])
      // No task event for the reply: the next one is the marker the Mac relays after it.
      socket.deliver(.event(marker()))
      let seen = try await collect(&events, until: .turnStateChanged)
      #expect(seen.map(\.kind) == [.turnStateChanged])
      let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(read.backgroundTasks.map(\.status) == ["stopped"])
    } catch { failure = error }
    await client.close()
    await h.relay.stop()
    if let failure { throw failure }
  }

  @Test func aRemovedTaskDropsItsHeldReply() async throws {
    let (store, h, socket) = try await runningTaskMirror()
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: h.relay)
    let client = WorkspaceClient(transport: transport)
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      _ = try await stop(client, socket, .init(taskId: "task-1"), reply: [stoppingTask1()])
      transport.publish(try store.apply([change("backgroundTasks", "task-1", "delete")]))
      let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(read.backgroundTasks.isEmpty)
    } catch { failure = error }
    await client.close()
    await h.relay.stop()
    if let failure { throw failure }
  }

  @Test func leavingTheThreadDiscardsItsHeldReply() async throws {
    let (store, h, socket) = try await runningTaskMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      _ = try await stop(client, socket, .init(taskId: "task-1"), reply: [stoppingTask1()])
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-2"))
      let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(read.backgroundTasks.map(\.status) == ["running"])
    } catch { failure = error }
    await client.close()
    await h.relay.stop()
    if let failure { throw failure }
  }

  @Test func stopAllSendsTheThreadAndOverlaysEveryRow() async throws {
    let (store, h, socket) = try await runningTaskMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      var second = stoppingTask1()
      second.id = "task-2"
      second.nativeId = "bash-8"
      second.startedAt = "2026-10-31T10:01:00.000Z"
      let params = BackgroundTaskStop.Params(threadId: "thread-1", all: true)
      let stopped = try await stop(client, socket, params, reply: [stoppingTask1(), second])
      #expect(stopped.tasks.map(\.id) == ["task-1", "task-2"])
      let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(read.backgroundTasks.map(\.id) == ["task-1", "task-2"])
      #expect(read.backgroundTasks.map(\.status) == ["stopping", "stopping"])
    } catch { failure = error }
    await client.close()
    await h.relay.stop()
    if let failure { throw failure }
  }

  /// A held reply keeps to the read's day of ended tasks: a row it holds that ended before the window is
  /// not added to the read.
  @Test func aHeldReplyThatEndedBeforeTheWindowIsNotRead() async throws {
    let (store, h, socket) = try await runningTaskMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      var old = stoppingTask1()
      old.id = "task-old"
      old.nativeId = "bash-old"
      old.status = "stopped"
      old.endReason = "userStop"
      old.startedAt = "2020-01-01T00:00:00.000Z"
      old.endedAt = "2020-01-01T00:01:00.000Z"
      let params = BackgroundTaskStop.Params(threadId: "thread-1", all: true)
      let stopped = try await stop(client, socket, params, reply: [stoppingTask1(), old])
      #expect(stopped.tasks.map(\.id) == ["task-1", "task-old"])
      let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(read.backgroundTasks.map(\.id) == ["task-1"])
    } catch { failure = error }
    await client.close()
    await h.relay.stop()
    if let failure { throw failure }
  }

  @Test func aRefusedStopChangesNothing() async throws {
    let (store, h, socket) = try await runningTaskMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    var failure: (any Error)?
    do {
      _ = try await client.ready()
      var events = (await client.events()).makeAsyncIterator()
      _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      let stopping = Task {
        try await client.request(
          BackgroundTaskStop.self, .init(taskId: "task-1"), options: RequestOptions(operationId: "op-stop"))
      }
      guard case .command(let id, .backgroundTaskStop, _, _, _) = try await RelayHarness.nextCommand(socket)
      else {
        Issue.record("expected backgroundTask.stop")
        return
      }
      socket.deliver(.reply(id: id, error: RelayWireError(.deviceOffline, "The Mac is offline.")))
      let refused = await #expect(throws: WorkspaceError.self) { try await stopping.value }
      #expect(refused?.code == .deviceOffline)
      // No task event: the next one is the marker the Mac relays after it.
      socket.deliver(.event(marker()))
      let seen = try await collect(&events, until: .turnStateChanged)
      #expect(seen.map(\.kind) == [.turnStateChanged])
      let read = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
      #expect(read.backgroundTasks.map(\.status) == ["running"])
    } catch { failure = error }
    await client.close()
    await h.relay.stop()
    if let failure { throw failure }
  }

  @Test func withoutARelayStoppingATaskIsDoneOnTheMac() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0"))
    _ = try await client.ready()
    let refused = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        BackgroundTaskStop.self, .init(taskId: "task-1"), options: RequestOptions(operationId: "op-stop"))
    }
    #expect(refused?.code == .unsupportedCapability)
    #expect(refused?.message.hasSuffix("is done on the Mac.") == true, "\(refused?.message ?? "")")
    await client.close()
  }
}

// MARK: - Relay helpers

/// `relayedMirror()` with `task-1` running: the fixture's last change makes it `stopping`, which a
/// newer status change undoes without moving its `updatedAt`.
private func runningTaskMirror() async throws -> (MirrorStore, RelayHarness, FakeHubLinkSocket) {
  let (store, h, socket) = try await relayedMirror()
  _ = try store.apply([change("backgroundTasks", "task-1", "update", column: "status", value: "running")])
  return (store, h, socket)
}

/// `task-1` as the Mac answers a stop: `stopping`, asked at 10:05.
private func stoppingTask1() -> BackgroundTask {
  BackgroundTask(
    id: "task-1", threadId: "thread-1", turnId: "turn-2", displayItemId: "item-4", runtime: "claude",
    nativeId: "bash-7", status: "stopping", title: "npm run dev",
    details: ["v": 1, "command": "npm run dev", "url": "http://localhost:5173"],
    stopRequestedAt: "2026-10-31T10:05:00.000Z", startedAt: "2026-10-31T10:00:16.000Z",
    updatedAt: "2026-10-31T10:05:00.000Z")
}

/// Sends `backgroundTask.stop`, checks the command the Mac gets, and answers it with `reply`.
private func stop(
  _ client: WorkspaceClient, _ socket: FakeHubLinkSocket, _ params: BackgroundTaskStop.Params,
  reply: [BackgroundTask]
) async throws -> BackgroundTaskStop.Result {
  let stopping = Task {
    try await client.request(BackgroundTaskStop.self, params, options: RequestOptions(operationId: "op-stop"))
  }
  let frame = try await RelayHarness.nextCommand(socket)
  guard case .command(let id, .backgroundTaskStop, let sent, _, _) = frame else {
    stopping.cancel()
    throw WorkspaceError(.internalError, "expected backgroundTask.stop, got \(frame)")
  }
  #expect(sent == (try JSONValue(encoding: params)))
  socket.deliver(
    .reply(id: id, result: try JSONValue(encoding: BackgroundTaskStop.Result(tasks: reply))))
  return try await stopping.value
}

/// The fixture plus a second thread, and a relay connected to a fake hub.
func relayedMirror() async throws -> (MirrorStore, RelayHarness, FakeHubLinkSocket) {
  let store = try MirrorStore.inMemory()
  _ = try store.apply(try fixtureAsStored())
  var second = try #require(try fixtureAsStored()[1].value?.objectValue)
  second["id"] = "thread-2"
  second["nativeThreadId"] = "native-thread-2"
  _ = try store.apply([change("threads", "thread-2", "insert", value: .object(second))])
  let h = RelayHarness()
  let socket = try await h.connect()
  return (store, h, socket)
}

func agent(
  _ id: String, native: String, turnId: String = "turn-2", text: String, sequence: Int,
  threadId: String = "thread-1"
) -> DisplayItem {
  DisplayItem(
    id: id, threadId: threadId, turnId: turnId, nativeItemId: native, role: .assistant, type: "agentMessage",
    payload: ["text": .string(text)], sequence: sequence, provenance: .live,
    createdAt: "2026-11-01T10:00:02.000Z")
}

/// A relayed item event as the Mac's coordinator emits it.
func itemEvent(_ kind: EventKind, _ item: DisplayItem) throws -> AdapterEvent {
  AdapterEvent(
    kind: kind, connectionId: "conn-1", threadId: item.threadId, turnId: item.turnId,
    nativeIds: item.nativeItemId.map { ["itemId": $0] } ?? [:],
    payload: ["displayItem": try JSONValue(encoding: item)])
}

private func delta(_ text: String, native: String, threadId: String = "thread-1") -> AdapterEvent {
  AdapterEvent(
    kind: .messageDelta, connectionId: "conn-1", threadId: threadId, nativeIds: ["itemId": native],
    payload: ["delta": .string(text)])
}

/// An event that ends a test's batch.
private func marker() -> AdapterEvent {
  AdapterEvent(
    kind: .turnStateChanged, connectionId: "conn-1", threadId: "thread-1", payload: ["status": "running"])
}

/// Events up to and including the first of `kind`, skipping `host.presence`.
func collect(
  _ events: inout AsyncStream<EventEnvelope>.Iterator, until kind: EventKind,
  isolation: isolated (any Actor)? = #isolation
) async throws -> [AdapterEvent] {
  var seen: [AdapterEvent] = []
  while let envelope = await events.next(isolation: isolation) {
    if envelope.event.kind == .hostPresence { continue }
    seen.append(envelope.event)
    if envelope.event.kind == kind { return seen }
  }
  throw WorkspaceError(.internalError, "the event stream ended")
}

/// A Codex async question on thread-1.
func asyncQuestion(_ id: String) -> RuntimeRequest {
  RuntimeRequest(
    id: id, nativeRequestId: "n-\(id)", threadId: "thread-1", turnId: nil, adapterGeneration: 1,
    kind: .userQuestion, state: .pending,
    payload: [
      "kind": .string(RuntimeRequestKind.userQuestion.rawValue), "answerable": true,
      "request": AsyncQuestions.requestPayload(
        itemId: "item-\(id)", questions: [["title": "Which?", "options": ["A"]]]),
    ],
    createdAt: "2026-10-31T13:00:00Z", updatedAt: "2026-10-31T13:00:00Z")
}

extension MirrorTransportTests {
  @Test func projectHistoryAndRestoreRemainOnTheMac() async throws {
    for method in WorkspaceProtocol.Method.allCases where method.rawValue.hasPrefix("projectSync.") {
      #expect(!MirrorTransport.served.contains(method))
      #expect(MirrorTransport.relayed[method] == nil)
    }
    let client = WorkspaceClient(
      transport: MirrorTransport(store: try MirrorStore.inMemory(), version: "0.2.0"))
    _ = try await client.ready()
    let id = UUID()
    let browse = await #expect(throws: WorkspaceError.self) {
      try await client.request(ProjectSyncBackups.self, .init())
    }
    #expect(browse?.code == .unsupportedCapability)
    let read = await #expect(throws: WorkspaceError.self) {
      try await client.request(ProjectSyncHistory.self, .init(id: id))
    }
    let copy = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        ProjectSyncRestore.self,
        .init(id: id, generation: 5, treeSha256: String(repeating: "a", count: 64), destination: "/copy"),
        options: .init(operationId: "restore"))
    }
    #expect(read?.code == .unsupportedCapability)
    #expect(copy?.code == .unsupportedCapability)
    await client.close()
  }
}

// MARK: - A thread whose history is on its Mac

/// A page of `count` items as its Mac encodes it, with their sequences from `first`.
private func historyPage(
  _ count: Int, from first: Int = 1, text: String = "older", next: Int? = nil
) throws
  -> (page: ThreadHistoryPage, bytes: Data)
{
  let items = (first..<first + count).map {
    agent("old-\($0)", native: "native-old-\($0)", turnId: "turn-1", text: text, sequence: $0)
  }
  let page = ThreadHistoryPage(items: items, next: next)
  return (page, try JSONCoding.encoder.encode(page))
}

private func sha256(_ bytes: Data) -> String {
  SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

/// The Mac's side of `thread.history`: hands over each request, and answers it.
private struct HistoryMac {
  let socket: FakeHubLinkSocket

  func next() async throws -> (id: String, params: ThreadHistoryChunk.Params) {
    while true {
      let command = try await RelayHarness.nextCommand(socket)
      if case .command(let id, .threadHistory, let params, _, _) = command {
        return (id, try params.decode(ThreadHistoryChunk.Params.self))
      }
    }
  }

  /// Answers with `size` of `bytes` from `offset`.
  func answer(_ id: String, _ bytes: Data, offset: Int, size: Int, digest: String? = nil) throws {
    let answer = ThreadHistoryChunk.Result(
      total: bytes.count, offset: offset,
      chunk: bytes.dropFirst(offset).prefix(size).base64EncodedString(), digest: digest ?? sha256(bytes))
    socket.deliver(.reply(id: id, result: try JSONValue(encoding: answer)))
  }

  func refuse(_ id: String, _ code: ErrorCode, _ details: JSONValue? = nil) {
    socket.deliver(.reply(id: id, error: RelayWireError(code, "Refused.", details: details)))
  }

  var requests: Int { RelayHarness.commands(socket).count }
}

extension MirrorTransportTests {
  /// thread-1 withheld by the hub, and a client over a relay.
  private func withheldThread() async throws -> (MirrorStore, WorkspaceClient, HistoryMac, RelayHarness) {
    let (store, h, socket) = try await relayedMirror()
    try store.applyWindow([WindowEntry(threadId: "thread-1", served: false, hasTranscript: true)])
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0", relay: h.relay))
    _ = try await client.ready()
    return (store, client, HistoryMac(socket: socket), h)
  }

  private func readHistory(
    _ client: WorkspaceClient, before: Int? = nil
  ) -> Task<
    ThreadHistoryPage, any Error
  > {
    Task { try await client.request(ThreadHistory.self, .init(threadId: "thread-1", before: before)) }
  }

  @Test func readReportsTheHistoryState() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "0.2.0"))
    _ = try await client.ready()
    func read() async throws -> ThreadRead.Result {
      try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    }
    let local = try await read()
    #expect(local.history == .local && local.items.count == 4)

    try store.applyWindow([WindowEntry(threadId: "thread-1", served: false, hasTranscript: true)])
    let withheld = try await read()
    #expect(withheld.history == .onMac && withheld.items == [] && withheld.turns.count == 2)
    let peeked = try await client.peekThread(id: "thread-1", scope: .init(itemLimit: 5))
    #expect(peeked.history == .onMac)

    try store.applyWindow([WindowEntry(threadId: "thread-1", served: true, hasTranscript: true)])
    #expect(try await read().history == .loading)
    await client.close()
  }

  @Test func aWithheldThreadThatNeverHadMessagesIsNotOnTheMac() async throws {
    let (store, h, _) = try await relayedMirror()
    try store.applyWindow([
      WindowEntry(threadId: "thread-1", served: false, hasTranscript: false),
      WindowEntry(threadId: "thread-2", served: false, hasTranscript: false),
    ])
    #expect(try store.historyState(threadId: "thread-2") == .local)
    // The flag is as old as the withdrawal; this thread has turns, so it has had messages since.
    #expect(try store.historyState(threadId: "thread-1") == .onMac)
    await h.relay.stop()
  }

  @Test func historyAssemblesChunks() async throws {
    let (store, client, mac, h) = try await withheldThread()
    let (page, bytes) = try historyPage(6, from: 4, next: 4)
    let size = bytes.count / 3 + 1
    let read = readHistory(client, before: 10)
    for index in 0..<3 {
      let request = try await mac.next()
      #expect(
        request.params
          == .init(
            threadId: "thread-1", before: 10, offset: index * size, digest: index == 0 ? nil : sha256(bytes)))
      // One at a time: the next chunk is not asked for before this one is answered.
      #expect(mac.requests == index + 1)
      try mac.answer(request.id, bytes, offset: index * size, size: size)
    }
    #expect(try await read.value == page)
    #expect(try store.items(threadId: "thread-1").isEmpty)
    await client.close()
    await h.relay.stop()
  }

  @Test func historyIsNeverWrittenToTheMirror() async throws {
    let (store, client, mac, h) = try await withheldThread()
    let before = try store.rowCount("displayItems")
    store.recordStatements()
    let (page, bytes) = try historyPage(2)
    let read = readHistory(client)
    try mac.answer(try await mac.next().id, bytes, offset: 0, size: bytes.count)
    #expect(try await read.value == page)
    #expect(store.recordedStatements().isEmpty)
    #expect(try store.items(threadId: "thread-1").isEmpty)
    #expect(try store.rowCount("displayItems") == before)
    await client.close()
    await h.relay.stop()
  }

  /// The page changed between two chunks, to one of the same length: the chunks are never joined.
  @Test func aPageThatChangesIsReadAgainFromItsStart() async throws {
    let (_, client, mac, h) = try await withheldThread()
    let old = try historyPage(3, text: "aaaa").bytes
    let (page, new) = try historyPage(3, text: "bbbb")
    try #require(old.count == new.count)
    let read = readHistory(client)
    try mac.answer(try await mac.next().id, old, offset: 0, size: 100)
    let second = try await mac.next()
    #expect(second.params.offset == 100 && second.params.digest == sha256(old))
    try mac.answer(second.id, new, offset: 100, size: 100)
    let third = try await mac.next()
    #expect(third.params.offset == 0 && third.params.digest == sha256(new))
    try mac.answer(third.id, new, offset: 0, size: new.count)
    #expect(try await read.value == page)
    await client.close()
    await h.relay.stop()
  }

  enum Upset: CaseIterable { case offsetPastTheEnd, wrongBytes, emptyChunk }

  /// What names no other version begins again without one.
  @Test(arguments: Upset.allCases)
  func anUpsetReadBeginsAgainWithoutADigest(upset: Upset) async throws {
    let (_, client, mac, h) = try await withheldThread()
    let (page, bytes) = try historyPage(3)
    let read = readHistory(client)
    try mac.answer(try await mac.next().id, bytes, offset: 0, size: 100)
    let second = try await mac.next()
    switch upset {
    case .offsetPastTheEnd:
      mac.refuse(second.id, .protocolInvalid, ["reason": "offset_out_of_range", "total": 5, "digest": "d"])
    case .wrongBytes:
      let wrong = Data(repeating: 0x20, count: bytes.count)
      try mac.answer(second.id, wrong, offset: 100, size: bytes.count, digest: sha256(bytes))
    case .emptyChunk:
      try mac.answer(second.id, bytes, offset: 100, size: 0)
    }
    let third = try await mac.next()
    #expect(third.params == .init(threadId: "thread-1", before: nil, offset: 0))
    try mac.answer(third.id, bytes, offset: 0, size: bytes.count)
    #expect(try await read.value == page)
    await client.close()
    await h.relay.stop()
  }

  @Test func aPageThatKeepsChangingFailsAfterThreeRestarts() async throws {
    let (_, client, mac, h) = try await withheldThread()
    let read = readHistory(client)
    // The first answer, then one from another version for each of the three restarts, and the last straw.
    for version in 0..<5 {
      let bytes = try historyPage(3, text: "version \(version)").bytes
      try mac.answer(try await mac.next().id, bytes, offset: 0, size: 100)
    }
    let error = await #expect(throws: WorkspaceError.self) { try await read.value }
    #expect(error?.code == .relayTimeout)
    #expect(mac.requests == 5)
    await client.close()
    await h.relay.stop()
  }

  @Test func anOfflineMacSurfacesDeviceOffline() async throws {
    let (_, client, mac, h) = try await withheldThread()
    let read = readHistory(client)
    mac.refuse(try await mac.next().id, .deviceOffline)
    let error = await #expect(throws: WorkspaceError.self) { try await read.value }
    #expect(error?.code == .deviceOffline)
    #expect(mac.requests == 1)
    await client.close()
    await h.relay.stop()
  }

  @Test func anOlderMacSurfacesUnsupported() async throws {
    let (_, client, mac, h) = try await withheldThread()
    let read = readHistory(client)
    mac.refuse(try await mac.next().id, .unsupportedCapability, ["reason": "unknown_method"])
    let error = await #expect(throws: WorkspaceError.self) { try await read.value }
    #expect(error?.code == .unsupportedCapability && error?.details?["reason"] == "unknown_method")
    #expect(mac.requests == 1)
    await client.close()
    await h.relay.stop()
  }

  /// The largest reply the Mac sends, as the hub passes it on, fits what the phone's socket takes in
  /// (`URLSessionHubLinkConnection`: 1 MiB). Question marks give the most slashes, which JSON escapes.
  @Test func aFullChunkFitsThePhonesSocket() throws {
    let answer = ThreadHistoryChunk.Result(
      total: Int.max, offset: Int.max,
      chunk: Data(repeating: UInt8(ascii: "?"), count: ThreadHistoryChunk.chunkBytes).base64EncodedString(),
      digest: String(repeating: "f", count: 64))
    let frame = RelayMessage.reply(id: UUID().uuidString, result: try JSONValue(encoding: answer))
    let size = try JSONEncoder().encode(frame).count
    #expect(size > 200_000 && size <= RelayLimits.hostFrameMax)
    #expect(RelayLimits.hostFrameMax < 1_048_576)
  }
}
