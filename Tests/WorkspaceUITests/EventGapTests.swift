import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

private func thread(_ id: String, _ title: String) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: title,
    createdAt: "2026-12-31T10:00:00Z", updatedAt: "2026-12-31T10:00:00Z")
}

private func snapshot(
  at sequence: Int, _ threads: [ConversationThread], active: [Turn] = [], connections: [Connection] = []
) throws -> ScriptedTransport.Reply {
  .result(
    try JSONValue(
      encoding: EventsSnapshot.Result(
        epoch: "scripted-epoch", sequence: sequence, connections: connections, threads: threads,
        activeTurns: active)))
}

/// A connected model whose store holds `t1`, with one snapshot asked for so far.
@MainActor private func connected(
  _ transport: ScriptedTransport, clock: TestClock = TestClock()
) async throws -> WorkspaceModel {
  transport.set(threads: [thread("t1", "start")])
  let model = WorkspaceModel(transportProvider: { transport })
  model.clock = clock
  model.connect()
  try #require(await model.settledLink() == .ready)
  return model
}

@MainActor private func title(_ model: WorkspaceModel, _ id: String = "t1") -> String? {
  model.threads.first { $0.id == id }?.title
}

private func turn(_ status: TurnStatus, _ id: String = "u1", of threadId: String = "t1") -> Turn {
  Turn(
    id: id, threadId: threadId, operationId: "op-\(id)", status: status, submission: .acknowledged,
    outcome: status == .terminal ? .completed : nil, createdAt: "2026-12-31T10:00:00Z",
    updatedAt: "2026-12-31T10:00:00Z")
}

private func turnEvent(_ kind: EventKind, _ status: TurnStatus) throws -> AdapterEvent {
  AdapterEvent(
    kind: kind, connectionId: "c1", threadId: "t1", turnId: "u1",
    payload: ["turn": try JSONValue(encoding: turn(status))])
}

/// Text of `t2`'s reply, which is in no snapshot.
private func delta(_ itemId: String) -> AdapterEvent {
  AdapterEvent(
    kind: .messageDelta, connectionId: "c1", threadId: "t2", nativeIds: ["itemId": itemId],
    payload: ["delta": "x"])
}

/// A connected model with `t2` open and its turn `u2` running, so that its text streams; `t1` is not open.
@MainActor private func reading(
  _ transport: ScriptedTransport, connections: [Connection] = []
) async throws -> WorkspaceModel {
  let open = thread("t2", "open")
  transport.set(connections: connections, threads: [thread("t1", "start"), open])
  transport.setRead(
    ThreadRead.Result(thread: open, turns: [turn(.running, "u2", of: "t2")], items: [], requests: []))
  let model = WorkspaceModel(transportProvider: { transport })
  model.connect()
  try #require(await model.settledLink() == .ready)
  await model.openThread(id: "t2")
  try #require(model.detail?.activeTurn?.id == "u2")
  return model
}

/// A hole in the event stream: one fresh snapshot, and live events go on. (A `usage.read` is the last
/// thing a refresh asks for, so its count says how many refreshes have run to their end.)
@Suite(.serialized, .timeLimit(.minutes(5))) @MainActor struct EventGapTests {
  @Test func aGapBeforeTheFirstSnapshotIsRepaired() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [thread("t1", "stored")])
    transport.script(.eventsSnapshot, [.hold])
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try await waitUntil("connect asks") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "stored")))
    transport.release(.eventsSnapshot, with: try snapshot(at: 0, [thread("t1", "old")]))
    try #require(await model.settledLink() == .ready)
    try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
    #expect(transport.calls(.eventsSnapshot).count == 2)
    #expect(title(model) == "stored")
    await model.disconnect()
  }

  @Test func gapsDuringARepairMakeOneMore() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(transport)
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    for title in ["two", "three"] {
      transport.lose()
      transport.emit(try .threadUpdated(thread("t1", title)))
    }
    transport.set(threads: [thread("t1", "three")])
    transport.release(.eventsSnapshot, with: try snapshot(at: 2, [thread("t1", "one")]))
    try await waitUntil("both repairs ran") { transport.calls(.usageRead).count >= 3 }
    transport.emit(try .threadUpdated(thread("t1", "after")))
    try await waitUntil("events go on") { title(model) == "after" }
    #expect(transport.calls(.eventsSnapshot).count == 3)
    await model.disconnect()
  }

  @Test func aRepairThatFailsIsTriedAgain() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await connected(transport, clock: clock)
    try #require(clock.sleepingCount == 0)
    transport.script(
      .eventsSnapshot,
      [
        .failure(WorkspaceError(.endpointUnavailable, "busy")),
        .failure(WorkspaceError(.endpointUnavailable, "busy")),
      ])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))
    try await waitUntil("the first retry waits") { clock.sleepingCount == 1 }
    // Nothing is held while it waits.
    transport.emit(try .threadUpdated(thread("t1", "meanwhile")))
    try await waitUntil("events go on") { title(model) == "meanwhile" }
    #expect(transport.calls(.eventsSnapshot).count == 2)
    clock.advance(by: WorkspaceModel.reconnectDelays[0])
    try await waitUntil("the second retry waits") {
      transport.calls(.eventsSnapshot).count == 3 && clock.sleepingCount == 1
    }
    transport.set(threads: [thread("t1", "meanwhile"), thread("t2", "missed")])
    clock.advance(by: WorkspaceModel.reconnectDelays[1])
    try await waitUntil("repaired") { title(model, "t2") == "missed" }
    #expect(transport.calls(.eventsSnapshot).count == 4)
    #expect(clock.sleepingCount == 0)
    // One signal is one repair, however often it was tried.
    #expect(model.inUse.faults.repairs == 1)
    await model.disconnect()
  }

  /// A retry's wait ends with its connection, or it would outlive it.
  @Test func aNewConnectionEndsTheRetry() async throws {
    let first = ScriptedTransport()
    let second = ScriptedTransport()
    first.set(threads: [thread("t1", "first")])
    second.set(threads: [thread("t1", "second")])
    let transports = TransportQueue([first, second])
    let clock = TestClock()
    let model = WorkspaceModel(transportProvider: { try transports.next() })
    model.clock = clock
    model.connect()
    try #require(await model.settledLink() == .ready)
    first.script(.eventsSnapshot, [.failure(WorkspaceError(.endpointUnavailable, "busy"))])
    first.lose()
    first.emit(try .threadUpdated(thread("t1", "one")))
    try await waitUntil("the retry waits") { clock.sleepingCount == 1 }
    model.reconnect()
    try await waitUntil("the wait ends") { clock.sleepingCount == 0 }
    try #require(await model.settledLink() == .ready)
    #expect(title(model) == "second")
    #expect(second.calls(.eventsSnapshot).count == 1)
    await model.disconnect()
  }

  @Test func aGapAsksForNoReconcile() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(transport)
    // Two gaps, one after the other: the second repair starts only when the first has sent all it sends.
    for (repairs, title) in [(1, "one"), (2, "two")] {
      transport.lose()
      transport.emit(try .threadUpdated(thread("t1", title)))
      try await waitUntil("repair \(repairs)") { transport.calls(.eventsSnapshot).count == 1 + repairs }
    }
    #expect(transport.calls(.workspaceReconcile).isEmpty)
    await model.disconnect()
  }

  /// The hold ends with the snapshot's lists. Were it to last as long as the whole refresh, "two" would show
  /// only after `server.list` had timed out and a second `usage.read` had been answered.
  @Test func eventsGoOnBeforeTheRepairHasReadTheRest() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(transport)
    transport.script(.serverList, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))
    try await waitUntil("the repair reads the rest") { transport.heldCount(.serverList) == 1 }
    transport.emit(try .threadUpdated(thread("t1", "two")))
    try await waitUntil("events go on") { title(model) == "two" }
    #expect(transport.calls(.usageRead).count == 1)
    transport.release(.serverList, with: .failure(WorkspaceError(.endpointUnavailable, "busy")))
    await model.disconnect()
  }

  /// A guard: wake keeps what a gap no longer does (D-034).
  @Test func aWakeStillReconciles() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(transport)
    await model.reconcileAfter("wake")
    #expect(transport.calls(.workspaceReconcile).map { $0["reason"] } == ["wake"])
    await model.disconnect()
  }

  /// A guard, as the next one is: a late snapshot already gives way to the rows and turns heard since (D-439).
  @Test func aGapWhileEventsKeepComingIsRepairedOnce() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(transport)
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.emit(try .threadUpdated(thread("t1", "two")))  // 3
    transport.release(
      .eventsSnapshot, with: try snapshot(at: 2, [thread("t1", "one"), thread("t2", "missed")]))
    try await waitUntil("repaired") { title(model, "t2") == "missed" && title(model) == "two" }
    try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
    transport.emit(try .threadUpdated(thread("t1", "three")))
    try await waitUntil("events go on") { title(model) == "three" }
    #expect(transport.calls(.eventsSnapshot).count == 2)
    await model.disconnect()
  }

  @Test func aTurnsEndDuringTheRepairStands() async throws {
    let transport = ScriptedTransport()
    transport.script(
      .eventsSnapshot, [try snapshot(at: 0, [thread("t1", "start")], active: [turn(.running)])])
    let model = try await connected(transport)
    try #require(model.activeTurns["t1"]?.id == "u1")
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.emit(try turnEvent(.turnFinished, .terminal))  // 3
    transport.release(
      .eventsSnapshot, with: try snapshot(at: 2, [thread("t1", "one")], active: [turn(.running)]))
    try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
    transport.emit(try .threadUpdated(thread("t1", "after")))
    try await waitUntil("events go on") { title(model) == "after" }
    #expect(model.activeTurns["t1"] == nil)
    await model.disconnect()
  }

  /// The coordinator writes answers and events from two tasks, so an answer can overtake events its
  /// snapshot already counts. The cursor follows the stream, never the snapshot, and the text in them shows.
  @Test func anEventTheSnapshotOvertookIsStillApplied() async throws {
    let transport = ScriptedTransport()
    let model = try await reading(transport)
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.emit(delta("i1"))  // 3
    transport.release(
      .eventsSnapshot,
      with: try snapshot(
        at: 4, [thread("t1", "one"), thread("t2", "open")], active: [turn(.running, "u2", of: "t2")]))
    try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
    try await waitUntil("the held event") { model.streams.isStreaming("i1") }
    transport.emit(delta("i2"))  // 4
    try await waitUntil("the event it overtook") { model.streams.isStreaming("i2") }
    await model.disconnect()
  }

  /// The end of a reply that the repair held, which its snapshot and a read of the thread both count. The row
  /// is the read's, but neither says anything of the live text, which still ends.
  @Test func aHeldEndStillEndsTheReplysText() async throws {
    let transport = ScriptedTransport()
    let model = try await reading(transport)
    transport.emit(delta("i1"))  // 1
    try await waitUntil("the text") { model.streams.isStreaming("i1") }
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()  // 2
    transport.emit(try .threadUpdated(thread("t1", "one")))  // 3
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    let reply = DisplayItem(
      id: "reply", threadId: "t2", turnId: "u2", nativeItemId: "i1", role: .assistant, type: "agentMessage",
      payload: ["text": "xyz"], sequence: 1, provenance: .live, createdAt: "2026-12-31T10:00:00Z")
    transport.emit(
      AdapterEvent(
        kind: .messageCompleted, connectionId: "c1", threadId: "t2", turnId: "u2",
        nativeIds: ["itemId": "i1"], payload: ["displayItem": try JSONValue(encoding: reply)]))  // 4
    let read = ThreadRead.Result(
      thread: thread("t2", "open"), turns: [turn(.running, "u2", of: "t2")], items: [reply], requests: [],
      position: transport.position)
    // The repair's own read, which comes only after the held events.
    transport.setRead(read)
    // One that lands before them, as only a read asked for during the repair can.
    transport.script(.threadReconcile, [.result(try JSONValue(encoding: read))])
    await model.reconcileThread(id: "t2")
    #expect(model.detail?.items == [reply])
    #expect(model.streams.isStreaming("i1"))
    transport.release(
      .eventsSnapshot,
      with: try snapshot(
        at: 4, [thread("t1", "one"), thread("t2", "open")], active: [turn(.running, "u2", of: "t2")]))
    try await waitUntil("the text ends") { !model.streams.isStreaming("i1") }
    #expect(model.detail?.items == [reply])
    // The turn still runs, so it is the reply's own end that ended the text.
    #expect(model.detail?.activeTurn?.id == "u2")
    await model.disconnect()
  }

  /// A turn runs, its end is lost, and nothing comes after it: only the repair's snapshot says that the turn
  /// ended. What the repair held of the turn is older, and no later event would mend it.
  @Test func aHeldEventDoesNotUndoTheSnapshot() async throws {
    let transport = ScriptedTransport()
    let model = try await reading(transport)
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try turnEvent(.turnAcknowledged, .running))  // 2
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    // Event 2 may have been applied before the hold. This one is surely held.
    transport.emit(try turnEvent(.turnStateChanged, .running))  // 3
    transport.emit(delta("i1"))  // 4
    transport.lose()  // 5, the turn's end
    transport.release(
      .eventsSnapshot,
      with: try snapshot(
        at: 5, [thread("t1", "start"), thread("t2", "open")], active: [turn(.running, "u2", of: "t2")]))
    // The text came last, so once it shows the turn's events have been applied.
    try await waitUntil("the held text") { model.streams.isStreaming("i1") }
    #expect(model.activeTurns["t1"] == nil)
    try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
    #expect(model.activeTurns["t1"] == nil)
    #expect(model.activeTurns["t2"]?.id == "u2")
    #expect(transport.calls(.eventsSnapshot).count == 2)
    await model.disconnect()
  }

  /// The same with nothing held: the answer overtook the events on the socket.
  @Test func anOvertakenEventDoesNotUndoTheSnapshot() async throws {
    let transport = ScriptedTransport()
    let model = try await reading(transport)
    transport.script(
      .eventsSnapshot,
      [
        try snapshot(
          at: 5, [thread("t1", "one"), thread("t2", "open")], active: [turn(.running, "u2", of: "t2")])
      ])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
    try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
    transport.emit(try turnEvent(.turnStateChanged, .running))  // 3
    transport.emit(delta("i1"))  // 4, and 5 is the turn's end, which is lost
    try await waitUntil("the text") { model.streams.isStreaming("i1") }
    #expect(model.activeTurns["t1"] == nil)
    await model.disconnect()
  }

  /// The rows and the connections are held to the same: an old title, a thread that is gone, and a check
  /// whose end was lost.
  @Test func aHeldEventChangesNoRowOrConnectionOfTheSnapshot() async throws {
    let ready = Connection(id: "c1", kind: .codex, label: "Codex", target: "", status: .ready)
    let transport = ScriptedTransport()
    let model = try await reading(transport, connections: [ready])
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.emit(try .threadUpdated(thread("t1", "two")))  // 3
    transport.emit(try .threadUpdated(thread("t3", "gone since")))  // 4
    transport.emit(
      .connectionChanged(
        connectionId: "c1", status: .connecting, authStatus: .unknown, transport: .disconnected, attempt: 1,
        attempts: 3))  // 5
    transport.emit(delta("i1"))  // 6
    transport.lose()  // 7, the newest of them
    transport.release(
      .eventsSnapshot,
      with: try snapshot(
        at: 7, [thread("t1", "three"), thread("t2", "open")], active: [turn(.running, "u2", of: "t2")],
        connections: [ready]))
    try await waitUntil("the held text") { model.streams.isStreaming("i1") }
    #expect(model.threads.map(\.id) == ["t1", "t2"])
    #expect(title(model) == "three")
    #expect(model.connections == [ready])
    #expect(model.checks.isEmpty)
    await model.disconnect()
  }

  /// A guard: the lists are all that such an event leaves alone. A turn's end still ends its Stop, and a
  /// deletion still forgets the thread, which a snapshot only leaves out.
  @Test func aHeldEventStillDoesWhatTheSnapshotCannot() async throws {
    let transport = ScriptedTransport()
    let model = try await reading(transport)
    model.stopStates["t1"] = .waiting
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    var deleted = thread("t3", "deleted")
    deleted.userDeletedAt = "2026-12-31T11:00:00Z"
    transport.emit(try turnEvent(.turnFinished, .terminal))  // 3
    transport.emit(try .threadUpdated(deleted))  // 4
    transport.emit(delta("i1"))  // 5
    transport.release(
      .eventsSnapshot,
      with: try snapshot(
        at: 5, [thread("t1", "one"), thread("t2", "open")], active: [turn(.running, "u2", of: "t2")]))
    try await waitUntil("the held text") { model.streams.isStreaming("i1") }
    #expect(model.stopStates["t1"] == nil)
    #expect(model.deletedThreadIds == ["t3"])
    await model.disconnect()
  }

  /// A guard: the phone's snapshot never lists a running turn, so there it has no last word on one.
  @Test func aHeldTurnStillRunsOnThePhone() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [thread("t1", "start")])
    let model = WorkspaceModel(transportProvider: { transport }, accountSource: .host)
    model.connect()
    try #require(await model.settledLink() == .ready)
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.emit(try turnEvent(.turnStateChanged, .running))  // 3
    transport.release(.eventsSnapshot, with: try snapshot(at: 3, [thread("t1", "one")]))
    try await waitUntil("the turn runs") { model.activeTurns["t1"]?.id == "u1" }
    await model.disconnect()
  }

  /// A repair held on a connection that was replaced holds nothing on the new one, and what it held is
  /// never applied.
  @Test func aNewConnectionDoesNotWaitForTheOldRepair() async throws {
    let first = ScriptedTransport()
    let second = ScriptedTransport()
    let transports = TransportQueue([first, second])
    first.set(threads: [thread("t1", "first")])
    let model = WorkspaceModel(transportProvider: { try transports.next() })
    model.connect()
    try #require(await model.settledLink() == .ready)
    first.script(.eventsSnapshot, [.hold])
    first.lose()
    first.emit(try .threadUpdated(thread("t1", "one")))
    try await waitUntil("the repair asks") { first.heldCount(.eventsSnapshot) == 1 }
    first.emit(try .threadUpdated(thread("t9", "from the old connection")))
    // Its answer follows the event in the transport, so the event is surely among those held.
    _ = try await model.client?.request(HubStatus.self, EmptyParams())
    second.script(.eventsSnapshot, [.hold])
    model.reconnect()
    // Looked at before the new snapshot, which would replace the list and hide it.
    try await waitUntil("the new connection asks") { second.heldCount(.eventsSnapshot) == 1 }
    #expect(model.threads.map(\.id) == ["t1"])
    second.release(.eventsSnapshot, with: try snapshot(at: 0, [thread("t1", "second")]))
    try #require(await model.settledLink() == .ready)
    second.emit(try .threadUpdated(thread("t1", "live")))
    try await waitUntil("the new events show") { title(model) == "live" }
    #expect(model.threads.map(\.id) == ["t1"])
    #expect(second.calls(.eventsSnapshot).count == 1)
    await model.disconnect()
  }

  @Test func aCancelledWaitReturns() async {
    let hold = EventHold()
    hold.hold()
    let waiting = Task { await hold.wait() }
    await Task.yield()  // so that it is waiting, not only about to
    waiting.cancel()
    await waiting.value
    #expect(hold.isHeld)
  }

  /// A guard: a snapshot keeps what was heard of a connection since it was taken (D-442), so this holds
  /// without the repair's hold too.
  @Test func aConnectionHeardDuringTheRepairStands() async throws {
    let ready = Connection(id: "c1", kind: .codex, label: "Codex", target: "", status: .ready)
    let transport = ScriptedTransport()
    transport.set(connections: [ready])
    let model = try await connected(transport)
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.emit(
      .connectionChanged(
        connectionId: "c1", status: .offline, authStatus: .unknown, transport: .disconnected))  // 3
    transport.release(
      .eventsSnapshot, with: try snapshot(at: 2, [thread("t1", "one")], connections: [ready]))
    try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
    transport.emit(try .threadUpdated(thread("t1", "after")))
    try await waitUntil("events go on") { title(model) == "after" }
    #expect(model.connections.first?.status == .offline)
    await model.disconnect()
  }

  /// What the old connection said is numbered by its own stream, so it is not put over the new one's snapshot.
  @Test func whatTheOldConnectionSaidIsNotPutOverTheNewSnapshot() async throws {
    let first = ScriptedTransport()
    let second = ScriptedTransport()
    first.set(threads: [thread("t1", "first")])
    second.set(threads: [thread("t1", "second")])
    let transports = TransportQueue([first, second])
    let model = WorkspaceModel(transportProvider: { try transports.next() })
    model.connect()
    try #require(await model.settledLink() == .ready)
    first.script(.eventsSnapshot, [.hold])
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("the old snapshot is out") { first.heldCount(.eventsSnapshot) == 1 }
    first.emit(try .threadUpdated(thread("t1", "heard")))  // 1; the new stream is at 0
    try await waitUntil("heard") { title(model) == "heard" }
    // Unlike `reconnect()`, this leaves the old client open, so its snapshot is surely still out.
    model.connect()
    try #require(await model.settledLink() == .ready)
    #expect(title(model) == "second")
    // Nor does its answer, when it comes, replace the new one's lists.
    first.release(.eventsSnapshot, with: try snapshot(at: 1, [thread("t1", "old")]))
    try await refresh.value
    #expect(title(model) == "second")
    await first.close()
    await model.disconnect()
  }
}
