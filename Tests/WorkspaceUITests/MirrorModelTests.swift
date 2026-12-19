import Foundation
import Observation
import Synchronization
import Testing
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
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    let link = await model.settledLink()
    try #require(link == .ready)
    await model.refreshDiagnostics()
    try #require(model.diagnostics?.sync?.cursor == 0)

    try store.setCursor(42)
    let window = SnapshotWindow(rootView: DiagnosticsView(model: model), untitled: true)
    defer { window.close() }
    try await waitUntil("fresh mirror diagnostics") { model.diagnostics?.sync?.cursor == 42 }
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
    try await waitUntil("presence", timeout: .seconds(10)) {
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
    try await waitUntil("both Macs", timeout: .seconds(10)) {
      Set(model.hostPresence.keys) == ["mac-1", "mac-2"]
    }
    socket.deliver(.presence(hosts: [studio]))
    try await waitUntil("the revoked Mac dropped", timeout: .seconds(10)) {
      Set(model.hostPresence.keys) == ["mac-2"]
    }
    socket.deliver(.presence(hosts: []))
    try await waitUntil("no Macs", timeout: .seconds(10)) { model.hostPresence.isEmpty }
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
    try await waitUntil("answerable", timeout: .seconds(10)) { model.canAnswer(pending) }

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
    try await waitUntil("resumed", timeout: .seconds(10)) { live(model) == "Hello" }
    socket.deliver(catchUp("Hello"))
    socket.deliver(delta(" there"))
    try await waitUntil("streaming on", timeout: .seconds(10)) { live(model) == "Hello there" }
    #expect(count(model, "item-9") == 1)

    // A catch-up that does not start with what is shown replaces it.
    socket.deliver(catchUp("Howdy"))
    try await waitUntil("replaced", timeout: .seconds(10)) { live(model) == "Howdy" }
    socket.deliver(delta("!"))
    try await waitUntil("appended", timeout: .seconds(10)) { live(model) == "Howdy!" }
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
    try await waitUntil("caught up", timeout: .seconds(10)) {
      live(model) == "Hello" && model.streams.isStreaming("native-9")
    }
    socket.deliver(delta(" there"))
    try await waitUntil("appended", timeout: .seconds(10)) { live(model) == "Hello there" }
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
