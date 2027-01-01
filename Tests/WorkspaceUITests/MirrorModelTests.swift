import CryptoKit
import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing
import WorkspaceClient
import WorkspaceProtocol
import WorkspaceSync

@testable import WorkspaceMirror
@testable import WorkspaceUI

/// The shared wire fixture as the hub serves it (`hubSeq = index + 1`, from `mac-1`), read in place.
private func fixtureAsStored(file: StaticString = #filePath) throws -> [StoredChange] {
  let url = URL(fileURLWithPath: "\(file)")
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/sync/changes.json")
  let wire = try JSONCoding.decoder.decode([SyncChange].self, from: Data(contentsOf: url))
  return wire.enumerated().map { index, change in
    StoredChange(
      hubSeq: index + 1, deviceId: "mac-1", deviceSeq: change.deviceSeq, wall: change.wall,
      table: change.table, rowId: change.rowId, op: change.op, column: change.column, value: change.value)
  }
}

/// The real `WorkspaceModel` over a `MirrorTransport`: no coordinator, no socket.
@Suite(.serialized) @MainActor struct MirrorModelTests {
  @Test func openingDiagnosticsRefreshesACachedMirrorReport() async throws {
    let store = try MirrorStore.inMemory()
    try store.saveLink(
      MirrorLink(
        hubURL: "https://hub.example.com", deviceId: "phone-1", deviceName: "Test Phone",
        tokenRef: "secret:fixture", orgSlug: "test", username: "test"))
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let preferences = CountingPreferences()
    let model = WorkspaceModel(transportProvider: { transport }, preferences: preferences)
    model.inUse.isOn = false  // so that no timed write reads the numbers too
    model.connect()
    let link = await model.settledLink()
    try #require(link == .ready)
    await model.refreshDiagnostics()
    try #require(model.diagnostics?.sync?.cursor == 0)

    try store.setCursor(42)
    let window = SnapshotWindow(rootView: DiagnosticsView(model: model), untitled: true)
    defer { window.close() }
    try await waitUntil("fresh mirror diagnostics") { model.diagnostics?.sync?.cursor == 42 }
    // The numbers from use are read as the page opens, and not again for a new report.
    window.host.layoutSubtreeIfNeeded()
    await Task.yield()
    #expect(preferences.reads(of: "inUse") == 1)
    await model.disconnect()
  }

  @Test(arguments: [false, true])
  func tabTapPreparesBeforeLandingAndRestoresTheLatestDraft(changedDuringSlide: Bool) async throws {
    let store = try MirrorStore.inMemory()
    let fixture = try fixtureAsStored()
    _ = try store.apply(Array(fixture.prefix(8)))
    var second = try #require(fixture[1].value?.objectValue)
    second["id"] = "thread-2"
    second["nativeThreadId"] = "native-thread-2"
    _ = try store.apply([change("threads", "thread-2", "insert", value: .object(second))])
    _ = try store.saveDraft(threadId: "thread-1", text: "original")
    let transport = MirrorTransport(store: store, version: "test")
    let model = WorkspaceModel(transportProvider: { transport })
    model.tabsEnabled = true
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: "thread-1")
    await model.openThread(id: "thread-2")
    await model.neighbourRefresh?.value
    model.requestTab("thread-1")
    let preparation = try #require(model.tabPreparation)
    try #require(await preparation.task.value != nil)
    #expect(model.detail?.thread.id == "thread-2")
    #expect(model.composerText.isEmpty)
    if changedDuringSlide {
      _ = try store.saveDraft(threadId: "thread-1", text: "changed")
    }
    await model.settleTab("thread-1", dragged: false)
    #expect(model.detail?.thread.id == "thread-1")
    #expect(model.detail?.items.count == 4)
    #expect(model.composerText == (changedDuringSlide ? "changed" : "original"))
    #expect(model.tabPreparation == nil)
    await model.disconnect()
  }

  @Test func backgroundSyncRefreshesTargetsAndPendingSendsWithoutFetchingHistory() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let transport = MirrorTransport(store: store, version: "test")
    let model = WorkspaceModel(transportProvider: { transport }, accountSource: .host)
    model.connect()
    try #require(await model.settledLink() == .ready)
    model.refetchDelay = .zero
    let thread = try #require(try store.thread(id: "thread-1"))
    let request = try #require(try store.requests(threadId: thread.id).first { $0.state == .pending })
    let turn = try #require(try store.turns(threadId: thread.id).first)
    model.pendingSends[thread.id] = PendingSend(
      id: turn.operationId, threadId: thread.id, text: "hello", tappedAt: Date())
    store.recordStatements()
    model.apply(try .threadUpdated(thread))
    let task = try #require(model.refetchTasks[thread.id])
    await task.value
    let queries = store.recordedStatements()
    #expect(!queries.contains { $0.contains(#"SELECT * FROM "displayItems""#) })
    #expect(!queries.contains { $0.contains(#"SELECT * FROM "turns""#) && !$0.contains("operationId") })
    #expect(model.pendingRequestTargets[request.id]?.threadId == thread.id)
    #expect(model.pendingSends[thread.id]?.state.turnId == turn.id)
    #expect(model.detail == nil)
    #expect(transport.overlaidThreadIds.isEmpty)
    await model.disconnect()
  }

  @Test func modelShowsMirroredThreadsAndLiveItems() async throws {
    let store = try MirrorStore.inMemory()
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    let link = await model.settledLink()
    try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
    let fixture = try fixtureAsStored()

    transport.publish(try store.apply(Array(fixture.prefix(2))))  // connection + thread
    try await waitUntil("thread listed") { model.threads.count == 1 }
    try await waitUntil("connection listed") { model.connections.count == 1 }

    await model.openThread(id: "thread-1")
    try await waitUntil("detail") { model.detail != nil }
    #expect(model.detail?.items.isEmpty == true)

    transport.publish(try store.apply(Array(fixture[2..<8])))  // turns + items
    try await waitUntil("items") { model.detail?.items.count == 4 }
    #expect(model.detail?.items.map(\.id) == ["item-1", "item-2", "item-3", "item-4"])

    transport.publish(try store.apply([fixture[9]]))  // the title update
    try await waitUntil("renamed") { model.threads.first?.title == "Renamed" }
    #expect(model.detail?.thread.title == "Renamed")
    #expect(model.connections.first?.target == "")
    #expect(model.connections.first?.authReference == nil)

    await model.refreshDiagnostics()
    #expect(model.diagnostics?.coordinator.socketPath == "mirror")
    await model.disconnect()
  }

  // MARK: - Live progress through the relay (M8c)

  /// The model over a mirror of the fixture, with a relay on a fake hub, and thread-1 open.
  private func relayedModel(
    streams: MessageStreamStore = MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })
  ) async throws -> (
    WorkspaceModel, MirrorStore, MirrorTransport, FakeHubLinkSocket
  ) {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let connection = FakeHubLinkConnection()
    // A clock that never moves: the fake hub sends no pongs, and on the real clock the relay's 30 s
    // silence timer ended the link when a busy run kept the test going that long.
    let relay = MirrorRelay(
      url: URL(string: "https://hub.example.com")!, token: { "tok" }, connection: connection,
      clock: TestClock(), jitter: { 1.0 })
    await relay.start()
    let socket = try await connection.nextSocket()
    socket.deliver(
      .hello(
        protocol: 1, minClientProtocol: 1, deviceId: "phone-1", role: .client, heartbeatSeconds: 10,
        hubTime: Timestamp.now()))
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: relay)
    let model = WorkspaceModel(
      transportProvider: { transport },
      streams: streams)
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: "thread-1")
    try await waitUntil("detail") { model.detail?.items.count == 4 }
    return (model, store, transport, socket)
  }

  /// A model that connects over a relay already linked, whose presence was heard before the
  /// transport and the model existed (a model reconnect): the snapshot carries it.
  @Test func presenceHeardBeforeTheModelConnectsIsShown() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let connection = FakeHubLinkConnection()
    // A clock that never moves: the fake hub sends no pongs, and on the real clock the relay's 30 s
    // silence timer ended the link when a busy run kept the test going that long.
    let relay = MirrorRelay(
      url: URL(string: "https://hub.example.com")!, token: { "tok" }, connection: connection,
      clock: TestClock(), jitter: { 1.0 })
    await relay.start()
    let socket = try await connection.nextSocket()
    socket.deliver(
      .hello(
        protocol: 1, minClientProtocol: 1, deviceId: "phone-1", role: .client, heartbeatSeconds: 10,
        hubTime: Timestamp.now()))
    let mac = RelayHostPresence(deviceId: "mac-1", name: "Brian's MacBook Pro", online: true)
    socket.deliver(.presence(hosts: [mac]))
    for _ in 0..<500 where await relay.hosts != [mac] { try await Task.sleep(for: .milliseconds(2)) }
    try #require(await relay.hosts == [mac])

    let transport = MirrorTransport(store: store, version: "0.2.0", relay: relay)
    let model = WorkspaceModel(transportProvider: { transport })
    model.accountSource = .host
    model.connect()
    try #require(await model.settledLink() == .ready)
    try await waitUntil("presence") {
      model.hostPhase(deviceId: "mac-1") == .connected
    }
    #expect(model.hubLinkPhase == .connected)
    #expect(model.hostPresence["mac-1"]?.name == "Brian's MacBook Pro")
    await model.disconnect()
    await relay.stop()
  }

  /// Each presence frame is the whole set of the user's Macs: one that leaves it (revoked) is dropped,
  /// from the model and from the snapshot a reconnecting model reads.
  @Test func aMacMissingFromTheNextPresenceIsDropped() async throws {
    let (model, _, _, socket) = try await relayedModel()
    model.accountSource = .host
    let mac = RelayHostPresence(deviceId: "mac-1", name: "Brian's MacBook Pro", online: true)
    let studio = RelayHostPresence(deviceId: "mac-2", name: "Studio", online: true)
    socket.deliver(.presence(hosts: [mac, studio]))
    try await waitUntil("both Macs") {
      Set(model.hostPresence.keys) == ["mac-1", "mac-2"]
    }
    socket.deliver(.presence(hosts: [studio]))
    try await waitUntil("the revoked Mac dropped") {
      Set(model.hostPresence.keys) == ["mac-2"]
    }
    socket.deliver(.presence(hosts: []))
    try await waitUntil("no Macs") { model.hostPresence.isEmpty }
    await model.disconnect()
  }

  // MARK: - Answering a request the Mac answered first

  /// The Mac answers while the phone's answer is out: its "resolved" event comes first on the ordered
  /// link and takes the card away, then the hub refuses the phone's answer. Nothing is said (D-154):
  /// no state, no error, and the request stays gone, as it did live on 2026-11-03.
  @Test func theMacAnsweringFirstTakesTheCardAwayQuietly() async throws {
    let (model, store, transport, socket) = try await relayedModel()
    model.accountSource = .host
    socket.deliver(.presence(hosts: [RelayHostPresence(deviceId: "mac-1", name: "Mac", online: true)]))
    try await waitUntil("card") { model.detail?.requests.map(\.id) == ["request-1"] }
    let pending = try #require(model.detail?.requests.first)
    try await waitUntil("answerable") { model.canAnswer(pending) }

    let answer = Task { await model.respond(requestId: "request-1", decision: .allowOnce) }
    var commandId: String?
    while commandId == nil {
      if case .command(let id, .requestRespond, _, _, _) = try await socket.nextSent() { commandId = id }
    }
    #expect(model.answerStates["request-1"] == .waiting)

    var resolved = pending
    resolved.state = .resolved
    socket.deliver(
      .event(
        AdapterEvent(
          kind: .runtimeRequestResolved, connectionId: "conn-1", threadId: "thread-1", turnId: "turn-2",
          nativeIds: ["requestId": "native-request-1"],
          payload: ["runtimeRequest": try JSONValue(encoding: resolved)])))
    try await waitUntil("card gone") { model.detail?.requests.isEmpty == true }
    #expect(model.answerStates["request-1"] == .waiting)

    socket.deliver(
      .reply(
        id: try #require(commandId),
        error: RelayWireError(.staleRuntimeRequest, "Runtime request request-1 is already resolved.")))
    await answer.value
    #expect(model.answerStates.isEmpty)
    #expect(model.lastError == nil)

    // The answered row syncs: still no card.
    transport.publish(
      try store.apply([change("runtimeRequests", "request-1", "update", column: "state", value: "resolved")]))
    await model.openThread(id: "thread-1")
    #expect(model.detail?.requests.isEmpty == true)
    #expect(model.answerStates.isEmpty)
    await model.disconnect()
  }

  private func agent(_ text: String) -> DisplayItem {
    DisplayItem(
      id: "item-9", threadId: "thread-1", turnId: "turn-2", nativeItemId: "native-9", role: .assistant,
      type: "agentMessage", payload: ["text": .string(text)], sequence: 9, provenance: .live,
      createdAt: "2026-11-01T10:00:02.000Z")
  }

  private func itemEvent(_ kind: EventKind, _ item: DisplayItem) throws -> RelayMessage {
    .event(
      AdapterEvent(
        kind: kind, connectionId: "conn-1", threadId: "thread-1", turnId: "turn-2",
        nativeIds: ["itemId": "native-9"], payload: ["displayItem": try JSONValue(encoding: item)]))
  }

  private func delta(_ text: String) -> RelayMessage {
    .event(
      AdapterEvent(
        kind: .messageDelta, connectionId: "conn-1", threadId: "thread-1", nativeIds: ["itemId": "native-9"],
        payload: ["delta": .string(text)]))
  }

  private func count(_ model: WorkspaceModel, _ id: String) -> Int {
    model.detail?.items.filter { $0.id == id }.count ?? 0
  }

  /// The text the stream of `native` has shown; nil with no stream.
  private func live(_ model: WorkspaceModel, _ native: String = "native-9") -> String? {
    model.streams.stream(for: native)?.shown
  }

  /// What the row of the item `id` draws.
  private func drawn(_ model: WorkspaceModel, _ id: String = "item-9") -> String? {
    model.detail?.items.first { $0.id == id }.map(model.streams.text(for:))
  }

  /// A delta goes to the item's stream; the open thread's detail is not reassigned, so the transcript
  /// is not re-evaluated for a token.
  @Test func aDeltaDoesNotReassignTheOpenThreadsDetail() async throws {
    let (model, _, _, socket) = try await relayedModel()
    socket.deliver(try itemEvent(.messageStarted, agent("")))
    try await waitUntil("started") { count(model, "item-9") == 1 }
    let changed = Mutex(false)
    withObservationTracking {
      _ = model.detail
    } onChange: {
      changed.withLock { $0 = true }
    }
    socket.deliver(delta("the delta"))
    try await waitUntil("streamed") { live(model) == "the delta" }
    #expect(!changed.withLock { $0 })
    #expect(model.streams.text(for: agent("")) == "the delta")
    await model.disconnect()
  }

  @Test func relayedDeltaStreamsThenSyncedItemReplacesIt() async throws {
    let (model, store, transport, socket) = try await relayedModel()
    socket.deliver(try itemEvent(.messageStarted, agent("")))
    socket.deliver(delta("Hel"))
    socket.deliver(delta("lo"))
    try await waitUntil("streamed") { live(model) == "Hello" }
    #expect(count(model, "item-9") == 1)

    // The Mac uploads the started row mid-reply: the same item, and the live text keeps streaming.
    transport.publish(
      try store.apply([change("displayItems", "item-9", "insert", value: try JSONValue(encoding: agent("")))])
    )
    socket.deliver(delta(" there"))
    try await waitUntil("still streaming") {
      live(model) == "Hello there" && model.streams.isStreaming("native-9")
    }
    #expect(count(model, "item-9") == 1)

    socket.deliver(try itemEvent(.messageCompleted, agent("Hello there")))
    try await waitUntil("completed") { !model.streams.isStreaming("native-9") }
    #expect(model.detail?.items.first { $0.id == "item-9" }?.payload["text"] == "Hello there")
    #expect(drawn(model) == "Hello there")

    // The finished row syncs: one item, never two, and a refetch keeps it.
    transport.publish(
      try store.apply([
        change("displayItems", "item-9", "update", column: "payload", value: ["text": "Hello there"]),
        change("turns", "turn-2", "update", column: "status", value: "terminal"),
      ]))
    try await waitUntil("turn synced") {
      model.detail?.turns.first { $0.id == "turn-2" }?.status == .terminal
    }
    #expect(count(model, "item-9") == 1)
    #expect(model.detail?.items.count == 5)
    #expect(model.detail?.items.first { $0.id == "item-9" }?.payload["text"] == "Hello there")
    await model.disconnect()
  }

  /// Reloading the open thread mid-reply (a snapshot, a wake, opening it again) keeps the text streamed
  /// so far, and the next delta appends to it rather than starting over.
  @Test func reloadingTheOpenThreadMidReplyKeepsTheLiveText() async throws {
    let (model, _, _, socket) = try await relayedModel()
    socket.deliver(try itemEvent(.messageStarted, agent("")))
    socket.deliver(delta("Hel"))
    try await waitUntil("streamed") { live(model) == "Hel" }

    await model.openThread(id: "thread-1")
    #expect(live(model) == "Hel" && model.streams.isStreaming("native-9"))
    socket.deliver(delta("lo"))
    try await waitUntil("appended") { live(model) == "Hello" }

    socket.deliver(try itemEvent(.messageCompleted, agent("Hello")))
    try await waitUntil("completed") { !model.streams.isStreaming("native-9") }
    await model.openThread(id: "thread-1")
    #expect(!model.streams.isStreaming("native-9"))
    #expect(drawn(model) == "Hello")
    await model.disconnect()
  }

  /// A gap ends the item's stream with its stale stored text; the row keeps what it showed (never less
  /// than was shown) until the item completes or the turn ends.
  @Test func streamGapEndsTheStreamAndKeepsTheShownText() async throws {
    let (model, _, _, socket) = try await relayedModel()
    socket.deliver(try itemEvent(.messageStarted, agent("")))
    socket.deliver(delta("Hel"))
    try await waitUntil("streamed") { live(model) == "Hel" }

    socket.deliver(.streamGap(threadId: "thread-1"))
    try await waitUntil("stream ended") { !model.streams.isStreaming("native-9") }
    #expect(drawn(model) == "Hel")
    // Later deltas of that message wait for sync; a new message still streams.
    socket.deliver(delta("lo"))
    let next = DisplayItem(
      id: "item-10", threadId: "thread-1", turnId: "turn-2", nativeItemId: "native-10", role: .assistant,
      type: "agentMessage", payload: ["text": ""], sequence: 10, provenance: .live,
      createdAt: "2026-11-01T10:00:03.000Z")
    socket.deliver(
      .event(
        AdapterEvent(
          kind: .messageStarted, connectionId: "conn-1", threadId: "thread-1", turnId: "turn-2",
          nativeIds: ["itemId": "native-10"], payload: ["displayItem": try JSONValue(encoding: next)])))
    socket.deliver(
      .event(
        AdapterEvent(
          kind: .messageDelta, connectionId: "conn-1", threadId: "thread-1",
          nativeIds: ["itemId": "native-10"],
          payload: ["delta": "Next"])))
    try await waitUntil("the next message") { live(model, "native-10") == "Next" }
    #expect(!model.streams.isStreaming("native-9"))
    #expect(drawn(model) == "Hel")
    #expect(count(model, "item-9") == 1)

    socket.deliver(try itemEvent(.messageCompleted, agent("Hello")))
    try await waitUntil("completed") {
      model.detail?.items.first { $0.id == "item-9" }?.payload["text"] == "Hello"
    }
    #expect(drawn(model) == "Hello")
    await model.disconnect()
  }

  /// The Mac's catch-up: one delta carrying the whole text so far, marked `catchUp`.
  private func catchUp(_ text: String) -> RelayMessage {
    .event(
      AdapterEvent(
        kind: .messageDelta, connectionId: "conn-1", threadId: "thread-1", nativeIds: ["itemId": "native-9"],
        payload: ["delta": .string(text), "catchUp": true]))
  }

  /// With paced reveal (the app's), a catch-up that does not start with what the phone shows arrives
  /// as the clearing completion and the whole text back to back, while the old stream still drains.
  /// The row draws only a prefix of the old text or of the new one, and ends at the new text.
  @Test func aMismatchedCatchUpWhileTheStreamDrainsDrawsOnlyEitherText() async throws {
    let tickers = TickerLog()
    let (model, _, _, socket) = try await relayedModel(
      streams: MessageStreamStore(pacing: .paced, makeTicker: { tickers.make() }))
    socket.deliver(try itemEvent(.messageStarted, agent("")))
    socket.deliver(delta("Hello there"))
    try await waitUntil("streaming") { model.streams.stream(for: "native-9") != nil }
    var drew: [String] = []
    tickers.last?.fire(3)
    drew.append(drawn(model) ?? "")

    socket.deliver(catchUp("Howdy"))
    socket.deliver(delta("!"))
    // Waits on the relay, not on the reveal: each pass fires one frame and notes what is drawn.
    for _ in 0..<2_000 where drawn(model) != "Howdy!" {
      tickers.last?.fire()
      drew.append(drawn(model) ?? "")
      try await Task.sleep(for: .milliseconds(2))
    }
    #expect(drawn(model) == "Howdy!")
    for text in drew {
      #expect("Hello there".hasPrefix(text) || "Howdy!".hasPrefix(text), "drew \(text)")
    }
    await model.disconnect()
  }

  /// A turn that ends without its `turn.finished` reaching the model (a state change says it is
  /// terminal) ends its streams: the stored text wins and nothing draws as live.
  @Test func aTurnEndingWithoutTurnFinishedEndsItsStreams() async throws {
    let (model, _, _, socket) = try await relayedModel()
    socket.deliver(try itemEvent(.messageStarted, agent("")))
    socket.deliver(delta("Hel"))
    try await waitUntil("streamed") { live(model) == "Hel" }
    var turn = try #require(model.detail?.turns.first { $0.id == "turn-2" })
    turn.status = .terminal
    socket.deliver(
      .event(
        AdapterEvent(
          kind: .turnStateChanged, connectionId: "conn-1", threadId: "thread-1", turnId: "turn-2",
          payload: ["turn": try JSONValue(encoding: turn)])))
    try await waitUntil("stream ended") { model.streams.stream(for: "native-9") == nil }
    #expect(drawn(model) == "")
    await model.disconnect()
  }

  /// The same when the ended turn reaches the model only through sync (a re-read of the open thread).
  @Test func aTurnEndingThroughSyncEndsItsStreams() async throws {
    let (model, store, transport, socket) = try await relayedModel()
    socket.deliver(try itemEvent(.messageStarted, agent("")))
    socket.deliver(delta("Hel"))
    try await waitUntil("streamed") { live(model) == "Hel" }
    transport.publish(
      try store.apply([change("turns", "turn-2", "update", column: "status", value: "terminal")]))
    try await waitUntil("stream ended") { model.streams.stream(for: "native-9") == nil }
    #expect(model.detail?.activeTurn == nil)
    await model.disconnect()
  }

  /// The Mac relinked mid-reply: its catch-up repeats what the phone already shows, so only the rest is
  /// added, and nothing when there is no rest.
  @Test func aCatchUpAfterAMacRelinkResumesTheText() async throws {
    let (model, _, _, socket) = try await relayedModel()
    socket.deliver(try itemEvent(.messageStarted, agent("")))
    socket.deliver(delta("Hel"))
    try await waitUntil("streamed") { live(model) == "Hel" }

    socket.deliver(catchUp("Hello"))
    try await waitUntil("resumed") { live(model) == "Hello" }
    socket.deliver(catchUp("Hello"))
    socket.deliver(delta(" there"))
    try await waitUntil("streaming on") { live(model) == "Hello there" }
    #expect(count(model, "item-9") == 1)

    // A catch-up that does not start with what is shown replaces it.
    socket.deliver(catchUp("Howdy"))
    try await waitUntil("replaced") { live(model) == "Howdy" }
    socket.deliver(delta("!"))
    try await waitUntil("appended") { live(model) == "Howdy!" }
    #expect(model.streams.isStreaming("native-9"))
    #expect(count(model, "item-9") == 1)
    await model.disconnect()
  }

  /// After a gap (the phone's link dropped), the item's stream ended (the row keeps what it showed) and
  /// its deltas were muted; the catch-up that follows the rewatch continues from the shown text, and
  /// later deltas append to it.
  @Test func aCatchUpAfterAGapShowsTheTextAgain() async throws {
    let (model, _, _, socket) = try await relayedModel()
    socket.deliver(try itemEvent(.messageStarted, agent("")))
    socket.deliver(delta("Hel"))
    try await waitUntil("streamed") { live(model) == "Hel" }
    socket.deliver(.streamGap(threadId: "thread-1"))
    try await waitUntil("stream ended") { !model.streams.isStreaming("native-9") }
    #expect(drawn(model) == "Hel")

    socket.deliver(catchUp("Hello"))
    try await waitUntil("caught up") {
      live(model) == "Hello" && model.streams.isStreaming("native-9")
    }
    socket.deliver(delta(" there"))
    try await waitUntil("appended") { live(model) == "Hello there" }
    #expect(count(model, "item-9") == 1)
    await model.disconnect()
  }
}

/// Stamps changes after the fixture's clocks, as a Mac writing in order would.
private let macClock = HybridClock(deviceId: "mac-1")

private func change(
  _ table: String, _ rowId: String, _ op: String, column: String? = nil, value: JSONValue? = nil
) -> StoredChange {
  StoredChange(
    hubSeq: 1000, deviceId: "mac-1", deviceSeq: 1000, wall: 0, table: table, rowId: rowId, op: op,
    column: column, value: value, hlc: macClock.next().rawValue)
}

/// Makes a `ManualTicker` per stream and keeps them, so a test fires the newest stream's.
@MainActor private final class TickerLog {
  private(set) var made: [ManualTicker] = []
  var last: ManualTicker? { made.last }

  func make() -> ManualTicker {
    let ticker = ManualTicker()
    made.append(ticker)
    return ticker
  }
}

// MARK: - A thread whose history is on its Mac

extension MirrorModelTests {
  private static let macName = "Brian's MacBook Pro"
  private static let onMac =
    "This thread's history is on Brian's MacBook Pro. It will load when that Mac is online."

  private struct Older {
    let model: WorkspaceModel
    let store: MirrorStore
    let transport: MirrorTransport
    let socket: FakeHubLinkSocket

    /// The next request for history; every other frame is skipped.
    func request() async throws -> (id: String, params: ThreadHistoryChunk.Params) {
      while true {
        if case .command(let id, .threadHistory, let params, _, _) = try await socket.nextSent() {
          return (id, try params.decode(ThreadHistoryChunk.Params.self))
        }
      }
    }

    /// Answers the next request with items of these sequences; returns its `before`.
    @discardableResult func answer(_ sequences: [Int], next: Int? = nil) async throws -> Int? {
      let request = try await request()
      try answer(request.id, sequences, next: next)
      return request.params.before
    }

    func answer(_ id: String, _ sequences: [Int], next: Int? = nil) throws {
      try answer(id, items: sequences.map(MirrorModelTests.old), next: next)
    }

    func answer(_ id: String, items: [DisplayItem], next: Int?) throws {
      let page = ThreadHistoryPage(items: items, next: next)
      let bytes = try JSONCoding.encoder.encode(page)
      let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
      let answer = ThreadHistoryChunk.Result(
        total: bytes.count, offset: 0, chunk: bytes.base64EncodedString(), digest: digest)
      socket.deliver(.reply(id: id, result: try JSONValue(encoding: answer)))
    }

    func refuse(_ code: ErrorCode, _ details: JSONValue? = nil) async throws {
      let request = try await request()
      socket.deliver(.reply(id: request.id, error: RelayWireError(code, "Refused.", details: details)))
    }

    func presence(online: Bool) {
      let seen = online ? nil : "2026-10-01T10:00:00.000Z"
      socket.deliver(
        .presence(hosts: [
          RelayHostPresence(deviceId: "mac-1", name: macName, online: online, lastSeenAt: seen)
        ]))
    }

    var ids: [String]? { model.detail?.items.map(\.id) }
  }

  private nonisolated static func old(_ sequence: Int) -> DisplayItem {
    DisplayItem(
      id: "old-\(sequence)", threadId: "thread-1", nativeItemId: "native-old-\(sequence)", role: .assistant,
      type: "agentMessage", payload: ["text": .string("older \(sequence)")], sequence: sequence,
      provenance: .live, createdAt: "2026-10-01T10:00:00.000Z")
  }

  /// The phone's model with its Mac online, thread-1 withheld (unless `window` says otherwise), and
  /// nothing open. thread-2 is a thread of the same Mac with no turns.
  private func older(
    _ window: [WindowEntry] = [WindowEntry(threadId: "thread-1", served: false, hasTranscript: true)],
    through late: LateRead? = nil
  ) async throws -> Older {
    let store = try MirrorStore.inMemory()
    let fixture = try fixtureAsStored()
    _ = try store.apply(fixture)
    var second = try #require(fixture[1].value?.objectValue)
    second["id"] = "thread-2"
    second["nativeThreadId"] = "native-thread-2"
    _ = try store.apply([change("threads", "thread-2", "insert", value: .object(second))])
    try store.applyWindow(window)
    let connection = FakeHubLinkConnection()
    let relay = MirrorRelay(
      url: URL(string: "https://hub.example.com")!, token: { "tok" }, connection: connection,
      clock: TestClock(), jitter: { 1.0 })
    await relay.start()
    let socket = try await connection.nextSocket()
    socket.deliver(
      .hello(
        protocol: 1, minClientProtocol: 1, deviceId: "phone-1", role: .client, heartbeatSeconds: 10,
        hubTime: Timestamp.now()))
    let transport = MirrorTransport(store: store, version: "0.2.0", relay: relay)
    var reached: any WorkspaceTransport = transport
    if let late {
      late.wrap(transport)
      reached = late
    }
    let model = WorkspaceModel(transportProvider: { [reached] in reached }, accountSource: .host)
    model.refetchDelay = .milliseconds(5)
    model.connect()
    try #require(await model.settledLink() == .ready)
    let older = Older(model: model, store: store, transport: transport, socket: socket)
    older.presence(online: true)
    try await waitUntil("presence") { model.hostPhase(deviceId: "mac-1") == .connected }
    return older
  }

  private func thread(_ model: WorkspaceModel, _ id: String = "thread-1") throws -> ConversationThread {
    try #require(model.threads.first { $0.id == id })
  }

  @Test func openingAnOlderThreadLoadsFromTheMac() async throws {
    let older = try await older()
    let model = older.model
    await model.openThread(id: "thread-1")
    #expect(model.remoteHistory == .loading && older.ids == [])
    #expect(
      model.historyNotice(for: try thread(model))?.text == "Loading history from \(Self.macName)…")

    #expect(try await older.answer([5, 6], next: 5) == nil)
    try await waitUntil("the newest page") { model.remoteHistory == .loaded(more: true) }
    #expect(older.ids == ["old-5", "old-6"])
    #expect(model.historyNotice(for: try thread(model)) == nil)
    #expect(model.olderHistory?.isLoading == false)

    let next = Task { await model.loadOlderHistory() }
    #expect(try await older.answer([1, 2]) == 5)
    await next.value
    #expect(model.remoteHistory == .loaded(more: false))
    #expect(older.ids == ["old-1", "old-2", "old-5", "old-6"])
    #expect(model.olderHistory == nil)
    // A read of the thread again (a snapshot, an event) keeps them.
    await model.openThread(id: "thread-1")
    #expect(older.ids == ["old-1", "old-2", "old-5", "old-6"])
    #expect(try older.store.items(threadId: "thread-1").isEmpty)
    await model.disconnect()
  }

  @Test func closingTheThreadDiscardsLoadedHistory() async throws {
    let older = try await older()
    let model = older.model
    await model.openThread(id: "thread-1")
    try await older.answer([5])
    try await waitUntil("loaded") { older.ids == ["old-5"] }
    await model.openThread(id: "thread-2")
    #expect(model.remoteHistory == .none && model.loadedHistory == nil)
    await model.openThread(id: "thread-1")
    #expect(model.remoteHistory == .loading && older.ids == [])
    try await older.answer([5])
    try await waitUntil("loaded again") { older.ids == ["old-5"] }
    await model.disconnect()
  }

  /// A page that arrives for a thread no longer open is dropped.
  @Test func aPageForAThreadLeftMeanwhileIsDropped() async throws {
    let older = try await older()
    let model = older.model
    await model.openThread(id: "thread-1")
    let read = try #require(model.historyTask)
    await model.openThread(id: "thread-2")
    try await older.answer([5])
    await read.value
    #expect(older.ids == [] && model.remoteHistory == .none && model.loadedHistory == nil)
    await model.disconnect()
  }

  @Test(arguments: [ErrorCode.deviceOffline, .endpointUnavailable, .relayTimeout])
  func anOfflineMacShowsWhereTheHistoryIs(code: ErrorCode) async throws {
    let older = try await older()
    let model = older.model
    await model.openThread(id: "thread-1")
    try await older.refuse(code)
    try await waitUntil("unavailable") { model.remoteHistory == .unavailable(Self.onMac) }
    #expect(
      model.historyNotice(for: try thread(model)) == HostNoticeMessage(kind: .offline, text: Self.onMac))
    // Trying again reads it.
    let retry = Task { await model.loadOlderHistory() }
    try await older.answer([5])
    await retry.value
    #expect(older.ids == ["old-5"] && model.remoteHistory == .loaded(more: false))
    await model.disconnect()
  }

  @Test func historyLoadsOnceTheMacComesOnline() async throws {
    let older = try await older()
    let model = older.model
    older.presence(online: false)
    try await waitUntil("offline") { model.hostPhase(deviceId: "mac-1") != .connected }
    await model.openThread(id: "thread-1")
    try await older.refuse(.deviceOffline)
    try await waitUntil("unavailable") { model.remoteHistory == .unavailable(Self.onMac) }
    older.presence(online: true)
    try await older.answer([5])
    try await waitUntil("loaded") { older.ids == ["old-5"] }
    await model.disconnect()
  }

  /// A failure on the way to an older page keeps what is shown, and the next try goes on from there.
  @Test func aFailedOlderPageKeepsTheNewerOnes() async throws {
    let older = try await older()
    let model = older.model
    await model.openThread(id: "thread-1")
    try await older.answer([5], next: 5)
    try await waitUntil("loaded") { model.remoteHistory == .loaded(more: true) }
    let failed = Task { await model.loadOlderHistory() }
    try await older.refuse(.relayTimeout)
    await failed.value
    #expect(model.remoteHistory == .unavailable(Self.onMac) && older.ids == ["old-5"])
    let retry = Task { await model.loadOlderHistory() }
    #expect(try await older.answer([4]) == 5)
    await retry.value
    #expect(older.ids == ["old-4", "old-5"])
    await model.disconnect()
  }

  /// The Mac is online and answered, so waiting for it to come online would not help.
  @Test(arguments: [ErrorCode.rateLimited, .notFound, .protocolInvalid])
  func aRefusalFromAnOnlineMacIsAPlainFailure(code: ErrorCode) async throws {
    let older = try await older()
    let model = older.model
    await model.openThread(id: "thread-1")
    try await older.refuse(code)
    let text = "Couldn't load this thread's history."
    try await waitUntil("unavailable") { model.remoteHistory == .unavailable(text) }
    // Not the reconnecting line, so the notice has Retry.
    #expect(model.historyNotice(for: try thread(model)) == HostNoticeMessage(kind: .offline, text: text))
    let retry = Task { await model.loadOlderHistory() }
    try await older.answer([5])
    await retry.value
    #expect(older.ids == ["old-5"])
    await model.disconnect()
  }

  @Test func anOlderMacSaysItNeedsUpdating() async throws {
    let older = try await older()
    let model = older.model
    await model.openThread(id: "thread-1")
    try await older.refuse(.unsupportedCapability, ["reason": "unknown_method"])
    let text = "\(Self.macName) needs updating before it can show this thread's history."
    try await waitUntil("unavailable") { model.remoteHistory == .unavailable(text) }
    await model.disconnect()
  }

  /// thread-2 has no turns, so only the window says it has messages.
  @Test(arguments: [false, true])
  func anOlderThreadIsNeverCalledEmpty(served: Bool) async throws {
    let older = try await older([WindowEntry(threadId: "thread-2", served: served, hasTranscript: true)])
    let model = older.model
    await model.openThread(id: "thread-2")
    let detail = try #require(model.detail)
    #expect(detail.history == (served ? .loading : .onMac) && detail.items.isEmpty)
    #expect(!TranscriptContent.saysEmpty(detail, pending: nil))
    let row = try thread(model, "thread-2")
    #expect(model.reasonLine(for: row) == "Read")
    let popover = PopoverContent.of(
      PopoverContent.Input(
        thread: row, state: .quiet, needsOwner: false, card: nil,
        details: BriefDetails(turn: nil, steps: [], excerpt: nil), project: nil, agent: nil, now: Date()))
    #expect(popover.body == .none)
    #expect(
      model.historyNotice(for: row)?.text
        == (served ? "Loading history…" : "Loading history from \(Self.macName)…"))
    await model.disconnect()
  }

  #if os(macOS)
    /// thread-1 has turns and, by its window, no transcript: only the Mac can say that it has no messages.
    @Test func historyTheMacHoldsNothingOfSaysThereAreNoMessages() async throws {
      let older = try await older([WindowEntry(threadId: "thread-1", served: false, hasTranscript: false)])
      let model = older.model
      await model.openThread(id: "thread-1")
      #expect(model.detail?.history == .onMac && model.remoteHistory == .loading)
      let screen = HostedScreen(
        ThreadDetailView(model: model, thread: try thread(model)), size: CGSize(width: 700, height: 600))
      defer { screen.close() }
      func saysEmpty() -> Bool {
        screen.elements.contains {
          $0.label == "No messages yet. Say something below."
            || $0.value == "No messages yet. Say something below."
        }
      }
      try await screen.until("the notice") { screen.has("history-notice") }
      #expect(!saysEmpty())

      try await older.answer([])
      try await waitUntil("the empty page") { model.remoteHistory == .loaded(more: false) }
      #expect(older.ids == [])
      #expect(model.historyNotice(for: try thread(model)) == nil)
      try await screen.until("the empty text", timeout: .seconds(5)) { saysEmpty() }
      #expect(!screen.has("history-notice"))
      await model.disconnect()
    }
  #endif

  /// An empty page with older ones behind it is not an empty thread, and a hub that then has the transcript
  /// is waited for.
  @Test func anEmptyPageIsNotAnEmptyThreadWhileThereIsMoreToRead() async throws {
    let older = try await older()
    let model = older.model
    await model.openThread(id: "thread-1")
    try await older.answer([], next: 5)
    try await waitUntil("the empty page") { model.remoteHistory == .loaded(more: true) }
    #expect(!model.historyIsEmpty && model.olderHistory != nil)
    let next = Task { await model.loadOlderHistory() }
    try await older.answer([])
    await next.value
    #expect(model.historyIsEmpty)

    try older.store.applyWindow([WindowEntry(threadId: "thread-1", served: true, hasTranscript: true)])
    await model.openThread(id: "thread-1")
    #expect(model.detail?.history == .loading && !model.historyIsEmpty)
    #expect(model.historyNotice(for: try thread(model))?.text == "Loading history…")
    await model.disconnect()
  }

  @Test func aLocalThreadIsUnchanged() async throws {
    let older = try await older([])
    let model = older.model
    await model.openThread(id: "thread-1")
    #expect(model.detail?.items.count == 4 && model.remoteHistory == .none)
    await model.openThread(id: "thread-2")
    let detail = try #require(model.detail)
    #expect(model.remoteHistory == .none && detail.history == .local)
    #expect(TranscriptContent.saysEmpty(detail, pending: nil))
    let row = try thread(model, "thread-2")
    #expect(model.historyNotice(for: row) == nil && model.reasonLine(for: row) == "No messages yet")
    await model.disconnect()
  }

  @Test func liveEventsStillShowInAnOlderThread() async throws {
    let older = try await older()
    let model = older.model
    await model.openThread(id: "thread-1")
    try await older.answer([5, 6], next: 5)
    try await waitUntil("loaded") { model.remoteHistory == .loaded(more: true) }
    older.socket.deliver(try itemEvent(.messageCompleted, agent("live")))
    try await waitUntil("the live item") { older.ids == ["old-5", "old-6", "item-9"] }
    // Reading the thread again, and an older page, leave it at the end.
    await model.openThread(id: "thread-1")
    #expect(older.ids == ["old-5", "old-6", "item-9"])
    let next = Task { await model.loadOlderHistory() }
    try await older.answer([1])
    await next.value
    #expect(older.ids == ["old-1", "old-5", "old-6", "item-9"])
    await model.disconnect()
  }

  // MARK: Reading the newest page again

  /// thread-1 open with items 5 and 6 of its history read, and older ones left.
  private func loadedOlder(through late: LateRead? = nil) async throws -> Older {
    let older = try await older(through: late)
    await older.model.openThread(id: "thread-1")
    try await older.answer([5, 6], next: 5)
    try await waitUntil("loaded") { older.model.remoteHistory == .loaded(more: true) }
    return older
  }

  private func dropMac(_ older: Older) async throws {
    older.presence(online: false)
    try await waitUntil("offline") { older.model.hostPhase(deviceId: "mac-1") != .connected }
  }

  /// Reads that ended, so a read nobody asked for would show as a pending request.
  private func expectNoRead(_ older: Older) async throws {
    for _ in 0..<50 { await Task.yield() }
    try await Task.sleep(for: .milliseconds(50))
    #expect(older.model.historyTask == nil)
  }

  private func turn(_ status: TurnStatus, id: String = "turn-live") -> Turn {
    Turn(
      id: id, threadId: "thread-1", operationId: "op-\(id)", status: status,
      createdAt: "2026-10-01T10:00:00.000Z")
  }

  private func turnEvent(_ kind: EventKind, _ turn: Turn) throws -> RelayMessage {
    .event(
      AdapterEvent(
        kind: kind, connectionId: "conn-1", threadId: "thread-1", turnId: turn.id,
        payload: ["turn": try JSONValue(encoding: turn)]))
  }

  @Test func theNewestPageIsReadAgainWhenTheMacReturns() async throws {
    let older = try await loadedOlder()
    let model = older.model
    older.socket.deliver(try itemEvent(.messageCompleted, agent("live")))
    try await waitUntil("the live item") { older.ids == ["old-5", "old-6", "item-9"] }
    try await dropMac(older)
    older.presence(online: true)
    #expect(try await older.answer([6, 7, 8], next: 6) == nil)
    try await waitUntil("the missed items") {
      older.ids == ["old-5", "old-6", "old-7", "old-8", "item-9"]
    }
    // Still loaded, so nothing above the reader's place changed, and older pages go on from where they were.
    #expect(model.remoteHistory == .loaded(more: true) && model.loadedHistory?.next == 5)
    // Presence said again is not a return.
    older.presence(online: true)
    try await expectNoRead(older)
    let next = Task { await model.loadOlderHistory() }
    #expect(try await older.answer([1]) == 5)
    await next.value
    #expect(older.ids == ["old-1", "old-5", "old-6", "old-7", "old-8", "item-9"])
    await model.disconnect()
  }

  /// The phone's own link dropped (the app was suspended) and is back.
  @Test func theNewestPageIsReadAgainWhenTheLinkReturns() async throws {
    let older = try await loadedOlder()
    let model = older.model
    let link = { (state: HubLinkStatus.State, hosts: [HostPresence]) in
      model.apply(try AdapterEvent.hostPresence(hosts: hosts, link: state))
    }
    try link(.connecting, [])
    #expect(model.hostPhase(deviceId: "mac-1") == .unknown && model.historyTask == nil)
    try link(.connected, [HostPresence(deviceId: "mac-1", name: Self.macName, online: true)])
    #expect(try await older.answer([6, 7], next: 6) == nil)
    try await waitUntil("the missed item") { older.ids == ["old-5", "old-6", "old-7"] }
    try await expectNoRead(older)
    await model.disconnect()
  }

  @Test func theNewestPageIsReadAgainWhenATurnEnds() async throws {
    let older = try await loadedOlder()
    let model = older.model
    older.socket.deliver(try turnEvent(.turnStateChanged, turn(.running)))
    older.socket.deliver(try itemEvent(.messageCompleted, agent("live")))
    try await waitUntil("the live item") { older.ids == ["old-5", "old-6", "item-9"] }
    try await expectNoRead(older)
    older.socket.deliver(try turnEvent(.turnFinished, turn(.terminal)))
    #expect(try await older.answer([7], next: 7) == nil)
    try await waitUntil("the missed item") { older.ids == ["old-5", "old-6", "old-7", "item-9"] }
    // The same end told again, and the read that follows a turn's end, ask for nothing more.
    older.socket.deliver(try turnEvent(.turnFinished, turn(.terminal)))
    await model.openThread(id: "thread-1")
    try await expectNoRead(older)
    #expect(older.ids == ["old-5", "old-6", "old-7", "item-9"])
    await model.disconnect()
  }

  /// The same end told again by a read: one asked for while the turn ran lands after its end was heard, and
  /// the read after it says the turn ended. The page is read once.
  @Test func aLateReadOfTheThreadDoesNotAskForThePageAgain() async throws {
    let late = LateRead()
    let older = try await loadedOlder(through: late)
    older.socket.deliver(try turnEvent(.turnStateChanged, turn(.running)))
    func status() -> TurnStatus? { older.model.detail?.turns.first { $0.id == "turn-live" }?.status }
    try await waitUntil("the turn runs") { status() == .running }
    while let task = older.model.refetchTasks["thread-1"] { await task.value }

    late.holdNext()
    older.model.scheduleRefetch(threadId: "thread-1")
    try await waitUntil("the read is answered, and late") { late.isHolding }
    older.socket.deliver(try turnEvent(.turnFinished, turn(.terminal)))
    #expect(try await older.answer([7], next: 7) == nil)
    try await waitUntil("the missed item") { older.ids == ["old-5", "old-6", "old-7"] }
    late.release()
    while let task = older.model.refetchTasks["thread-1"] { await task.value }
    #expect(status() == .terminal)
    try await expectNoRead(older)
    await older.model.disconnect()
  }

  /// More was missed than one page holds: the pages between are read before any is shown.
  @Test func aGapOfSeveralPagesIsClosed() async throws {
    let older = try await loadedOlder()
    try await dropMac(older)
    older.presence(online: true)
    #expect(try await older.answer([11, 12], next: 11) == nil)
    #expect(try await older.answer([9, 10], next: 9) == 11)
    #expect(older.ids == ["old-5", "old-6"])
    #expect(try await older.answer([7, 8], next: 7) == 9)
    try await waitUntil("the missed items") { older.ids == (5...12).map { "old-\($0)" } }
    #expect(older.model.loadedHistory?.next == 5)
    try await expectNoRead(older)
    await older.model.disconnect()
  }

  /// One read at a time: what happens during one asks for one more after it, however often it happens.
  @Test func triggersDuringAReadAskForOneMore() async throws {
    let older = try await loadedOlder()
    try await dropMac(older)
    older.presence(online: true)
    let request = try await older.request()
    for id in ["turn-a", "turn-b"] {
      older.socket.deliver(try turnEvent(.turnFinished, turn(.terminal, id: id)))
    }
    try await waitUntil("the turns") {
      older.model.detail?.turns.filter { ["turn-a", "turn-b"].contains($0.id) }.count == 2
    }
    try older.answer(request.id, [6, 7], next: 6)
    #expect(try await older.answer([7, 8], next: 7) == nil)
    try await waitUntil("the second read") { older.ids == ["old-5", "old-6", "old-7", "old-8"] }
    try await expectNoRead(older)
    await older.model.disconnect()
  }

  /// A read again that fails keeps the pages, says so, and Retry reads the newest page, not an older one.
  @Test func aFailedReadAgainIsRetriedFromTheNewestPage() async throws {
    let older = try await loadedOlder()
    let model = older.model
    try await dropMac(older)
    older.presence(online: true)
    try await older.refuse(.rateLimited)
    try await waitUntil("the failure") { model.remoteHistory == .unavailable(RelayCopy.historyFailed) }
    #expect(older.ids == ["old-5", "old-6"])
    try await expectNoRead(older)
    let retry = Task { await model.loadOlderHistory() }
    #expect(try await older.answer([6, 7], next: 6) == nil)
    await retry.value
    #expect(older.ids == ["old-5", "old-6", "old-7"] && model.remoteHistory == .loaded(more: true))
    await model.disconnect()
  }

  /// An older page asked for during a read again comes after it.
  @Test func anOlderPageWaitsForAReadAgain() async throws {
    let older = try await loadedOlder()
    try await dropMac(older)
    older.presence(online: true)
    let request = try await older.request()
    let next = Task { await older.model.loadOlderHistory() }
    for _ in 0..<20 { await Task.yield() }
    try older.answer(request.id, [6, 7], next: 6)
    #expect(try await older.answer([4], next: 4) == 5)
    await next.value
    #expect(older.ids == ["old-4", "old-5", "old-6", "old-7"])
    await older.model.disconnect()
  }

  /// An item heard after a page was asked for is newer than the page's copy of it, ended or not.
  @Test func anItemHeardDuringAPageReadStands() async throws {
    let older = try await loadedOlder()
    let text = { older.model.detail?.items.last?.payload["text"]?.stringValue }
    try await dropMac(older)
    older.presence(online: true)
    let request = try await older.request()
    // Awaited, not polled: `historyTask` is not observed, so `waitUntil` would sit out its whole timeout.
    let page = try #require(older.model.historyTask)
    older.socket.deliver(try itemEvent(.messageStarted, agent("heard meanwhile")))
    try await waitUntil("the live item") { older.ids == ["old-5", "old-6", "item-9"] }
    try older.answer(request.id, items: [Self.old(6), agent("the page's older copy")], next: 6)
    await page.value
    await withKnownIssue("A3") { #expect(text() == "heard meanwhile") }
    // A page asked for after it began is the newer one.
    try await dropMac(older)
    older.presence(online: true)
    let next = try await older.request()
    try older.answer(next.id, items: [Self.old(6), agent("the whole message")], next: 6)
    try await waitUntil("the newer copy") { text() == "the whole message" }
    await older.model.disconnect()
  }

  /// A message that had only begun when the link dropped, and ended meanwhile: the Mac's copy is the whole
  /// one. A completed live item still wins over a page's.
  @Test(arguments: [false, true])
  func theMacsCopyEndsAMessageThatWasCutShort(whileStreaming: Bool) async throws {
    let older = try await loadedOlder()
    let model = older.model
    var begun = agent("beg")
    older.socket.deliver(try itemEvent(.messageStarted, begun))
    if whileStreaming { older.socket.deliver(delta("begun and")) }
    let done = DisplayItem(
      id: "item-10", threadId: "thread-1", nativeItemId: "native-10", role: .assistant,
      type: "agentMessage", payload: ["text": "live"], sequence: 10, provenance: .live)
    older.socket.deliver(try itemEvent(.messageCompleted, done))
    try await waitUntil("the live items") { older.ids == ["old-5", "old-6", "item-9", "item-10"] }
    if whileStreaming {
      older.socket.deliver(.streamGap(threadId: "thread-1"))
      try await waitUntil("the gap") { !model.streams.isStreaming("native-9") }
    }
    try await dropMac(older)
    older.presence(online: true)
    begun.payload = ["text": "begun and ended"]
    var stale = done
    stale.payload = ["text": "stale"]
    let request = try await older.request()
    try older.answer(request.id, items: [begun, stale], next: 9)
    #expect(try await older.answer([7, 8], next: 7) == 9)
    let texts = {
      model.detail?.items.suffix(2).map { $0.payload["text"]?.stringValue }
    }
    try await waitUntil("the whole message") { texts() == ["begun and ended", "live"] }
    // Reading the thread again keeps both.
    await model.openThread(id: "thread-1")
    #expect(texts() == ["begun and ended", "live"])
    await model.disconnect()
  }

  @Test func sendingInAnOlderThreadUsesTheExistingPath() async throws {
    let older = try await older()
    let model = older.model
    let local = try await self.older([])
    for each in [older, local] { await each.model.openThread(id: "thread-1") }
    #expect(
      model.sendBlockedReason(for: try thread(model))
        == local.model.sendBlockedReason(for: try thread(local.model)))
    #expect(model.sendBlockedReason(for: try thread(model)) == nil)
    model.composerText = "carry on"
    let send = Task { await model.send() }
    var sent: JSONValue?
    while sent == nil {
      if case .command(let id, .turnSend, let params, _, _) = try await older.socket.nextSent() {
        sent = params
        older.socket.deliver(.reply(id: id, error: RelayWireError(.rateLimited, "Slow down.")))
      }
    }
    #expect(sent?["threadId"] == "thread-1" && sent?["text"] == "carry on")
    await send.value
    for each in [older, local] {
      each.presence(online: false)
      try await waitUntil("offline") {
        each.model.controlsDisabledReason(for: each.model.threads[0]) != nil
      }
    }
    #expect(
      model.sendBlockedReason(for: try thread(model))
        == local.model.sendBlockedReason(for: try thread(local.model)))
    await model.disconnect()
    await local.model.disconnect()
  }

  /// The thread is recent again: what was read stays until the hub's transcript is here, then goes.
  @Test func aThreadServedAgainGoesBackToTheMirror() async throws {
    let older = try await older()
    let (model, store) = (older.model, older.store)
    await model.openThread(id: "thread-1")
    try await older.answer([5], next: 5)
    try await waitUntil("loaded") { older.ids == ["old-5"] }
    try store.applyWindow([WindowEntry(threadId: "thread-1", served: true, hasTranscript: true)])
    older.transport.publish(
      try store.apply([change("threads", "thread-1", "update", column: "title", value: "Again")]))
    try await waitUntil("served") { model.detail?.history == .loading }
    #expect(older.ids == ["old-5"] && model.olderHistory == nil)
    _ = try store.applyTranscript(
      [change("displayItems", "old-6", "insert", value: try JSONValue(encoding: Self.old(6)))],
      threadId: "thread-1")
    try store.finishTranscript(threadId: "thread-1")
    older.transport.publish(
      try store.apply([change("threads", "thread-1", "update", column: "title", value: "Here")]))
    try await waitUntil("local") { model.detail?.history == .local }
    #expect(older.ids == ["old-6"] && model.remoteHistory == .none && model.loadedHistory == nil)
    await model.disconnect()
  }

  @Test func aNeighbourPageCarriesWhereItsHistoryIs() async throws {
    let older = try await older()
    let model = older.model
    model.tabsEnabled = true
    await model.openThread(id: "thread-1")
    await model.openThread(id: "thread-2")
    await model.neighbourRefresh?.value
    let neighbour = try #require(model.neighbourDetails["thread-1"])
    #expect(neighbour.history == .onMac && !TranscriptContent.saysEmpty(neighbour, pending: nil))
    await model.disconnect()
  }
}

/// A phone transport that can keep back the answer to one `thread.read`, as its caller can be slower to take
/// it than the model is to hear the events that came after it.
private final class LateRead: WorkspaceTransport {
  let incoming: AsyncStream<Data>
  private let continuation: AsyncStream<Data>.Continuation
  private struct State {
    var inner: MirrorTransport?
    var pump: Task<Void, Never>?
    var armed = false
    var requestId: String?
    var line: Data?
  }
  private let state = Mutex(State())

  init() { (incoming, continuation) = AsyncStream.makeStream(of: Data.self) }

  func wrap(_ inner: MirrorTransport) {
    let pump = Task { [weak self] in
      for await line in inner.incoming { self?.pass(line) }
      self?.continuation.finish()
    }
    state.withLock { ($0.inner, $0.pump) = (inner, pump) }
  }

  /// The next `thread.read` is answered by `release`.
  func holdNext() { state.withLock { $0.armed = true } }

  var isHolding: Bool { state.withLock { $0.line != nil } }

  func release() {
    if let line = state.withLock({ $0.line.take() }) { continuation.yield(line) }
  }

  private func pass(_ line: Data) {
    let held = state.withLock { state -> Bool in
      guard let id = state.requestId, String(decoding: line, as: UTF8.self).contains(id) else { return false }
      (state.requestId, state.line) = (nil, line)
      return true
    }
    if held { ConditionNudge.post() } else { continuation.yield(line) }
  }

  func send(_ line: Data) async throws {
    let command = try JSONCoding.decoder.decode(CommandEnvelope.self, from: line)
    let inner = state.withLock { state in
      if state.armed, command.method == WorkspaceProtocol.Method.threadRead.rawValue {
        (state.armed, state.requestId) = (false, command.requestId)
      }
      return state.inner
    }
    try await inner?.send(line)
  }

  func close() async {
    await state.withLock { $0.inner }?.close()
    state.withLock { $0.pump }?.cancel()
  }
}
