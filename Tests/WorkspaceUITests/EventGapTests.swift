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

  /// A guard: wake keeps what a gap no longer does (D-034).
  @Test func aWakeStillReconciles() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(transport)
    await model.reconcileAfter("wake")
    #expect(transport.calls(.workspaceReconcile).map { $0["reason"] } == ["wake"])
    await model.disconnect()
  }
}
