import Foundation
import NIOTransport
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// What a `SteerAdapter` was asked to steer, and whether it refuses the next one.
actor SteerLog {
  struct Call: Equatable, Sendable {
    let nativeTurnId: String
    let text: String
    let itemId: String
  }
  private(set) var calls: [Call] = []
  private var refusal: WorkspaceError?
  private var sends = 0
  /// Runs inside the next steers before the refusal (if any) is thrown: the runtime's events arriving
  /// before the request's answer.
  private(set) var during: (@Sendable (Call) async -> Void)?
  func setRefusal(_ error: WorkspaceError?) { refusal = error }
  func setDuring(_ hook: (@Sendable (Call) async -> Void)?) { during = hook }
  func steer(_ call: Call) throws {
    calls.append(call)
    if let refusal { throw refusal }
  }
  /// The runtime's id for the next sent turn.
  func nextTurn() -> String {
    sends += 1
    return "n-\(sends)"
  }
}

/// The fake Codex runtime for sessions, with sends the runtime never runs: each is acknowledged at once
/// under a native turn id of its own and stays running until the test finishes it. Records steers.
struct SteerAdapter: AgentAdapter {
  let inner: any AgentAdapter
  let log: SteerLog
  let canSteer: Bool
  var kind: ConnectionKind { inner.kind }
  func inspectConnection() async throws -> ConnectionInspection { try await inner.inspectConnection() }
  func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef {
    try await inner.createSession(input)
  }
  func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot {
    try await inner.loadSession(ref)
  }
  func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt {
    SubmissionReceipt(nativeTurnId: await log.nextTurn(), acknowledged: true)
  }
  func interrupt(_ ref: NativeSessionRef, turn: ActiveTurnRef) async throws -> StopReceipt {
    StopReceipt(confirmed: true, outcome: nil)
  }
  func respond(_ ref: RuntimeRequestRef, response: RuntimeResponse) async throws {
    try await inner.respond(ref, response: response)
  }
  func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult {
    try await inner.reconcile(ref, turn: turn)
  }
  func events() -> AsyncStream<AdapterEvent> { inner.events() }
  func dispose() async { await inner.dispose() }
  func steer(_ ref: NativeSessionRef, turn: ActiveTurnRef, text: String, itemId: String) async throws {
    let call = SteerLog.Call(nativeTurnId: turn.nativeTurnId, text: text, itemId: itemId)
    if let during = await log.during { await during(call) }
    try await log.steer(call)
  }
}

func steerFactory(
  log: SteerLog, canSteer: Bool, injected: AsyncStream<AdapterEvent>
) -> SessionService.AdapterFactory {
  { connection, environment, version, secrets in
    SteerAdapter(
      inner: InjectingAdapter(
        inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets),
        injected: injected),
      log: log, canSteer: canSteer)
  }
}

@Suite struct SteerTests {
  struct Rig {
    let h: Harness
    let deliver: AsyncStream<AdapterEvent>.Continuation
    let log: SteerLog
    let connection: Connection
    let thread: ConversationThread
    var db: WorkspaceDatabase { h.coordinator.database }

    /// A thread whose first send is running under native turn `n-1`.
    static func make(canSteer: Bool = true) async throws -> (Rig, Turn) {
      let (injected, deliver) = AsyncStream<AdapterEvent>.makeStream()
      let log = SteerLog()
      let h = try await Harness.start(
        adapterFactory: steerFactory(log: log, canSteer: canSteer, injected: injected))
      let connection = try await h.addCodex()
      let thread = try await h.newThread(connection)
      let rig = Rig(h: h, deliver: deliver, log: log, connection: connection, thread: thread)
      let first = try await rig.send("first", operationId: "op-1").turn
      #expect(first.status == .running)
      #expect(first.nativeTurnId == "n-1")
      return (rig, first)
    }

    func send(_ text: String, operationId: String) async throws -> TurnSend.Result {
      try await h.client.request(
        TurnSend.self, TurnSend.Params(threadId: thread.id, text: text),
        options: RequestOptions(operationId: operationId, timeout: .seconds(30)))
    }

    func event(
      _ kind: EventKind, turn: String?, item: String? = nil, payload: JSONValue = [:]
    ) -> AdapterEvent {
      var ids = ["threadId": thread.nativeThreadId]
      if let turn { ids["turnId"] = turn }
      if let item { ids["itemId"] = item }
      return AdapterEvent(kind: kind, connectionId: connection.id, nativeIds: ids, payload: payload)
    }

    /// Delivers `events`, then a marker, and waits until the marker is published: every event before it
    /// has been projected, published or dropped.
    func settle(_ events: AdapterEvent...) async {
      for event in events { deliver.yield(event) }
      let marker = UUID().uuidString
      deliver.yield(self.event(.turnStateChanged, turn: nil, payload: ["marker": .string(marker)]))
      _ = await h.events.until { $0.contains { $0.payload["marker"]?.stringValue == marker } }
    }

    func finish(_ nativeTurnId: String) async {
      await settle(event(.turnFinished, turn: nativeTurnId, payload: ["outcome": "completed"]))
    }

    func userItems() throws -> [DisplayItem] {
      try db.displayItems(threadId: thread.id).filter { $0.role == .user }
    }

    func turns() throws -> [Turn] { try db.turns(threadId: thread.id) }
  }

  @Test func aSendDuringARunningTurnStoresOneItemAndNoTurn() async throws {
    let (rig, first) = try await Rig.make()
    let result = try await rig.send("also this", operationId: "op-2")
    let itemId = try #require(result.itemId)
    #expect(result.turn.id == first.id)
    #expect(try rig.turns().map(\.id) == [first.id])
    let items = try rig.userItems()
    #expect(items.count == 2)
    let steered = try #require(items.first { $0.id == itemId })
    #expect(steered.turnId == first.id)
    #expect(steered.payload["text"]?.stringValue == "also this")
    #expect(steered.payload["operationId"]?.stringValue == "op-2")
    #expect(steered.payload["notSent"] == nil)
    #expect(await rig.log.calls == [.init(nativeTurnId: "n-1", text: "also this", itemId: itemId)])
    let published = try await rig.h.events.waitFor {
      $0.kind == .messageCompleted && $0.payload["displayItem"]?["id"]?.stringValue == itemId
    }
    #expect(published.turnId == first.id)
    await rig.h.stop()
  }

  @Test func aSendWhileWaitingForYouSteersToo() async throws {
    let (rig, first) = try await Rig.make()
    _ = try rig.db.updateTurn(id: first.id) { $0.status = .waitingForUser }
    let result = try await rig.send("and this", operationId: "op-2")
    #expect(result.turn.id == first.id)
    #expect(result.itemId != nil)
    #expect(await rig.log.calls.count == 1)
    #expect(try rig.turns().count == 1)
    await rig.h.stop()
  }

  @Test func submittingStoppingAndReconcilingStillRefuse() async throws {
    let (rig, first) = try await Rig.make()
    for status in [TurnStatus.submitting, .stopping, .reconciling] {
      _ = try rig.db.updateTurn(id: first.id) { $0.status = status }
      let error = await #expect(throws: WorkspaceError.self) {
        _ = try await rig.send("not now", operationId: "op-\(status.rawValue)")
      }
      #expect(error?.details?["reason"]?.stringValue == "turn_active")
    }
    #expect(try rig.userItems().count == 1)
    #expect(try rig.turns().count == 1)
    #expect(await rig.log.calls.isEmpty)
    await rig.h.stop()
  }

  @Test func anAdapterThatCannotSteerStillRefuses() async throws {
    let (rig, _) = try await Rig.make(canSteer: false)
    let error = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.send("not now", operationId: "op-2")
    }
    #expect(error?.details?["reason"]?.stringValue == "turn_active")
    #expect(try rig.userItems().count == 1)
    #expect(try rig.turns().count == 1)
    #expect(await rig.log.calls.isEmpty)
    await rig.h.stop()
  }

  @Test func aRetriedSteerMakesNothingNew() async throws {
    let (rig, first) = try await Rig.make()
    let once = try await rig.send("also this", operationId: "op-2")
    // Past the socket's replay of the first answer, as the relay sends a retry.
    let again = try await rig.h.coordinator.sessions.turnSend(
      TurnSend.Params(threadId: rig.thread.id, text: "also this"), operationId: "op-2")
    #expect(again.turn.id == first.id)
    #expect(again.itemId == once.itemId)
    #expect(try rig.userItems().count == 2)
    #expect(try rig.turns().count == 1)
    #expect(await rig.log.calls.count == 1)
    await rig.h.stop()
  }

  @Test func aRefusedSteerLeavesTheItemNotSent() async throws {
    let (rig, first) = try await Rig.make()
    await rig.log.setRefusal(WorkspaceError(.protocolInvalid, "Another turn is running."))
    let error = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.send("too late", operationId: "op-2")
    }
    #expect(error?.details?["reason"]?.stringValue != "turn_active")
    let steered = try #require(try rig.userItems().first { $0.payload["operationId"]?.stringValue == "op-2" })
    #expect(steered.turnId == first.id)
    #expect(steered.payload["notSent"]?.boolValue == true)
    #expect(error?.details?["itemId"]?.stringValue == steered.id)
    let published = try await rig.h.events.waitFor {
      $0.kind == .messageCompleted && $0.payload["displayItem"]?["id"]?.stringValue == steered.id
        && $0.payload["displayItem"]?["payload"]?["notSent"]?.boolValue == true
    }
    #expect(published.turnId == first.id)
    #expect(try rig.turns().count == 1)
    await rig.h.stop()
  }

  /// A steered message stored before the coordinator stopped, with no echo since, may never have been
  /// written to the runtime: after a restart it reads "Not sent." and a retry of it is refused, as for a
  /// refused steer. A steered item the runtime echoed, and the turn's own first message, are untouched.
  @Test func aSteerLeftUnlinkedByAStopIsNotSentAfterARestart() async throws {
    let (rig, first) = try await Rig.make()
    let orphan = try rig.db.upsertDisplayItem(
      threadId: rig.thread.id, turnId: first.id, nativeItemId: nil, role: .user, type: "userMessage",
      payload: ["text": "lost in the stop", "operationId": "op-lost"], provenance: .live)
    let echoed = try rig.db.upsertDisplayItem(
      threadId: rig.thread.id, turnId: first.id, nativeItemId: "native-echo", role: .user,
      type: "userMessage", payload: ["text": "taken", "operationId": "op-taken"], provenance: .live)
    // Moved by an acknowledgement to a turn of its own (whose operationId is the item's) before any echo:
    // the runtime took it.
    let acknowledged = try rig.db.upsertDisplayItem(
      threadId: rig.thread.id, turnId: first.id, nativeItemId: nil, role: .user, type: "userMessage",
      payload: ["text": "its own turn", "operationId": .string(first.operationId)], provenance: .live)
    let paths = rig.h.coordinator.paths
    await rig.h.stop()

    let (injected, _) = AsyncStream<AdapterEvent>.makeStream()
    let back = try await Harness.start(
      paths: paths, adapterFactory: steerFactory(log: rig.log, canSteer: true, injected: injected))
    let db = back.coordinator.database
    #expect(try db.turn(id: first.id)?.status == .reconciling)
    #expect(try db.displayItem(id: orphan.id)?.payload["notSent"]?.boolValue == true)
    #expect(try db.displayItem(id: echoed.id)?.payload["notSent"] == nil)
    #expect(try db.displayItem(id: acknowledged.id)?.payload["notSent"] == nil)
    let opening = try #require(
      try db.displayItems(threadId: rig.thread.id).first {
        $0.role == .user && $0.payload["operationId"] == nil
      })
    #expect(opening.payload["notSent"] == nil)
    let retry = await #expect(throws: WorkspaceError.self) {
      _ = try await back.client.request(
        TurnSend.self, TurnSend.Params(threadId: rig.thread.id, text: "lost in the stop"),
        options: RequestOptions(operationId: "op-lost", timeout: .seconds(30)))
    }
    #expect(retry?.details?["reason"]?.stringValue == "not_sent")
    await back.stop()
  }

  @Test func anEchoWithTheClientIdLinksTheItem() async throws {
    let (rig, first) = try await Rig.make()
    let itemId = try #require(try await rig.send("also this", operationId: "op-2").itemId)
    // The first message is still unlinked: the echo must link by its client id, not the first unlinked item.
    await rig.settle(
      rig.event(
        .messageCompleted, turn: "n-1", item: "echo-1",
        payload: [
          "role": "user", "type": "userMessage",
          "item": ["text": "also this", "clientId": .string(itemId)],
        ]))
    let items = try rig.userItems()
    #expect(items.count == 2)
    #expect(items.first { $0.id == itemId }?.nativeItemId == "echo-1")
    #expect(items.first { $0.id != itemId }?.nativeItemId == nil)
    #expect(items.allSatisfy { $0.turnId == first.id })
    await rig.h.stop()
  }

  @Test func anAcknowledgementNamingTheItemMakesItsTurnAndMovesIt() async throws {
    let (rig, first) = try await Rig.make()
    let itemId = try #require(try await rig.send("also this", operationId: "op-2").itemId)
    await rig.finish("n-1")
    let ack = rig.event(
      .turnAcknowledged, turn: "n-2", payload: ["userItemId": .string(itemId), "status": "inProgress"])
    let before = await rig.h.events.events.count
    await rig.settle(ack)
    let turns = try rig.turns()
    #expect(turns.count == 2)
    #expect(turns.filter { $0.status != .terminal }.count == 1)
    let made = try #require(turns.first { $0.nativeTurnId == "n-2" })
    #expect(made.operationId == "op-2")
    #expect(made.status == .running)
    #expect(made.submission == .acknowledged)
    #expect(made.origin == nil)
    #expect(try rig.db.displayItem(id: itemId)?.turnId == made.id)
    #expect(try rig.db.turn(id: first.id)?.status == .terminal)
    // The item's move is published before the turn.
    let seen = await rig.h.events.events.dropFirst(before).map(\.event)
    let moved = try #require(
      seen.firstIndex {
        $0.kind == .messageCompleted && $0.payload["displayItem"]?["id"]?.stringValue == itemId
      })
    let acknowledged = try #require(seen.firstIndex { $0.kind == .turnAcknowledged && $0.turnId == made.id })
    #expect(moved < acknowledged)
    #expect(seen[moved].turnId == made.id)
    // A retry of the send (past the socket's replay of its first answer, as the relay sends it) answers
    // with the item's turn now.
    let again = try await rig.h.coordinator.sessions.turnSend(
      TurnSend.Params(threadId: rig.thread.id, text: "also this"), operationId: "op-2")
    #expect(again.turn.id == made.id)
    #expect(again.itemId == itemId)
    #expect(try rig.turns().count == 2)
    await rig.h.stop()
  }

  @Test func anAcknowledgementNamingTheItemDuringAnUnfinishedTurnMakesNoRow() async throws {
    let (rig, first) = try await Rig.make()
    let itemId = try #require(try await rig.send("also this", operationId: "op-2").itemId)
    await rig.settle(
      rig.event(
        .turnAcknowledged, turn: "n-2", payload: ["userItemId": .string(itemId), "status": "inProgress"]))
    #expect(try rig.turns().map(\.id) == [first.id])
    #expect(try rig.db.displayItem(id: itemId)?.turnId == first.id)
    #expect(try rig.db.turn(id: first.id)?.nativeTurnId == "n-1")
    await rig.h.stop()
  }

  @Test func aSteerIntoARuntimeTurnStaysOnIt() async throws {
    let (rig, first) = try await Rig.make()
    await rig.finish("n-1")
    await rig.settle(runtimeAck(rig.connection, rig.thread, turn: "rt-1"))
    let runtime = try #require(try rig.turns().first { $0.nativeTurnId == "rt-1" })
    #expect(runtime.origin == "runtime")
    let result = try await rig.send("about that", operationId: "op-2")
    let itemId = try #require(result.itemId)
    #expect(result.turn.id == runtime.id)
    #expect(await rig.log.calls == [.init(nativeTurnId: "rt-1", text: "about that", itemId: itemId)])
    #expect(try rig.db.displayItem(id: itemId)?.turnId == runtime.id)
    // Its echo keeps it there.
    await rig.settle(
      rig.event(
        .messageCompleted, turn: "rt-1", item: "echo-2",
        payload: [
          "role": "user", "type": "userMessage", "item": ["text": "about that", "clientId": .string(itemId)],
        ]))
    #expect(try rig.db.displayItem(id: itemId)?.turnId == runtime.id)
    #expect(try rig.db.displayItem(id: itemId)?.nativeItemId == "echo-2")
    #expect(try rig.turns().map(\.id) == [first.id, runtime.id])
    #expect(try rig.turns().last?.origin == "runtime")
    await rig.h.stop()
  }

  // MARK: - Fix round 1

  func refusedSteer(_ rig: Rig) async throws -> DisplayItem {
    await rig.log.setRefusal(WorkspaceError(.protocolInvalid, "Another turn is running."))
    await #expect(throws: WorkspaceError.self) { _ = try await rig.send("too late", operationId: "op-2") }
    await rig.log.setRefusal(nil)
    return try #require(try rig.userItems().first { $0.payload["operationId"]?.stringValue == "op-2" })
  }

  func echo(_ rig: Rig, turn: String, itemId: String, native: String) -> AdapterEvent {
    rig.event(
      .messageCompleted, turn: turn, item: native,
      payload: [
        "role": "user", "type": "userMessage", "item": ["text": "too late", "clientId": .string(itemId)],
      ])
  }

  @Test func aRetryOfARefusedSteerIsRefused() async throws {
    let (rig, _) = try await Rig.make()
    let unsent = try await refusedSteer(rig)
    let error = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.h.coordinator.sessions.turnSend(
        TurnSend.Params(threadId: rig.thread.id, text: "too late"), operationId: "op-2")
    }
    #expect(error?.details?["reason"]?.stringValue == "not_sent")
    #expect(error?.details?["itemId"]?.stringValue == unsent.id)
    #expect(error?.details?["turnId"] == nil)
    #expect(await rig.log.calls.count == 1)
    #expect(try rig.userItems().count == 2)
    await rig.h.stop()
  }

  @Test func anEchoAfterARefusedSteerClearsNotSent() async throws {
    let (rig, first) = try await Rig.make()
    let unsent = try await refusedSteer(rig)
    await rig.settle(echo(rig, turn: "n-1", itemId: unsent.id, native: "echo-1"))
    let item = try #require(try rig.db.displayItem(id: unsent.id))
    #expect(item.payload["notSent"] == nil)
    #expect(item.nativeItemId == "echo-1")
    #expect(item.turnId == first.id)
    let published = await rig.h.events.events.map(\.event).last {
      $0.kind == .messageCompleted && $0.payload["displayItem"]?["id"]?.stringValue == unsent.id
    }
    #expect(published != nil)
    #expect(published?.payload["displayItem"]?["payload"]?["notSent"] == nil)
    await rig.h.stop()
  }

  @Test func anAcknowledgementAfterARefusedSteerClearsNotSent() async throws {
    let (rig, _) = try await Rig.make()
    let unsent = try await refusedSteer(rig)
    await rig.finish("n-1")
    await rig.settle(
      rig.event(
        .turnAcknowledged, turn: "n-2", payload: ["userItemId": .string(unsent.id), "status": "inProgress"]))
    let made = try #require(try rig.turns().first { $0.nativeTurnId == "n-2" })
    let item = try #require(try rig.db.displayItem(id: unsent.id))
    #expect(item.turnId == made.id)
    #expect(item.payload["notSent"] == nil)
    let published = await rig.h.events.events.map(\.event).last {
      $0.kind == .messageCompleted && $0.payload["displayItem"]?["id"]?.stringValue == unsent.id
    }
    #expect(published?.payload["displayItem"]?["payload"]?["notSent"] == nil)
    #expect(published?.turnId == made.id)
    await rig.h.stop()
  }

  @Test func anAcknowledgementNamingAMissingItemMakesNoRowAndTakesNoTurn() async throws {
    let (rig, first) = try await Rig.make()
    // The owner's turn as if not yet acknowledged: the fallback would give it the stray id.
    _ = try rig.db.updateTurn(id: first.id) {
      $0.nativeTurnId = nil
      $0.status = .submitting
    }
    await rig.settle(
      rig.event(
        .turnAcknowledged, turn: "n-9", payload: ["userItemId": "no-such-item", "status": "inProgress"]))
    let turns = try rig.turns()
    #expect(turns.map(\.id) == [first.id])
    #expect(turns.first?.nativeTurnId == nil)
    #expect(turns.first?.status == .submitting)
    await rig.h.stop()
  }

  @Test func anEchoNamingNoItemIsDropped() async throws {
    let (rig, _) = try await Rig.make()
    await rig.settle(echo(rig, turn: "n-1", itemId: "no-such-item", native: "echo-1"))
    let items = try rig.userItems()
    #expect(items.count == 1)
    // Not taken by the fallback either: the first message stays unlinked.
    #expect(items.first?.nativeItemId == nil)
    await rig.h.stop()
  }

  @Test func anEchoInAnotherTurnMovesTheItem() async throws {
    let (rig, first) = try await Rig.make()
    let itemId = try #require(try await rig.send("also this", operationId: "op-2").itemId)
    await rig.finish("n-1")
    await rig.settle(runtimeAck(rig.connection, rig.thread, turn: "rt-1"))
    let runtime = try #require(try rig.turns().first { $0.nativeTurnId == "rt-1" })
    await rig.settle(echo(rig, turn: "rt-1", itemId: itemId, native: "echo-1"))
    let item = try #require(try rig.db.displayItem(id: itemId))
    #expect(item.turnId == runtime.id)
    #expect(item.turnId != first.id)
    #expect(item.nativeItemId == "echo-1")
    let published = await rig.h.events.events.map(\.event).last {
      $0.kind == .messageCompleted && $0.payload["displayItem"]?["id"]?.stringValue == itemId
    }
    #expect(published?.turnId == runtime.id)
    #expect(published?.payload["displayItem"]?["turnId"]?.stringValue == runtime.id)
    #expect(try rig.userItems().count == 2)
    await rig.h.stop()
  }

  // MARK: - Final fix wave

  /// The runtime echoed the message, then the request's answer was lost: the message was taken.
  @Test func aSteerThatTimesOutAfterItsEchoIsTaken() async throws {
    let (rig, first) = try await Rig.make()
    await rig.log.setDuring { call in
      await rig.settle(echo(rig, turn: "n-1", itemId: call.itemId, native: "echo-1"))
    }
    await rig.log.setRefusal(WorkspaceError(.submissionUnknown, "The runtime did not answer."))
    let result = try await rig.send("too late", operationId: "op-2")
    let itemId = try #require(result.itemId)
    #expect(result.turn.id == first.id)
    let item = try #require(try rig.db.displayItem(id: itemId))
    #expect(item.payload["notSent"] == nil)
    #expect(item.nativeItemId == "echo-1")
    #expect(item.turnId == first.id)
    // A retry reads it as taken too.
    await rig.log.setDuring(nil)
    await rig.log.setRefusal(nil)
    let again = try await rig.h.coordinator.sessions.turnSend(
      TurnSend.Params(threadId: rig.thread.id, text: "too late"), operationId: "op-2")
    #expect(again.itemId == itemId)
    #expect(await rig.log.calls.count == 1)
    await rig.h.stop()
  }

  /// The runtime started a turn of its own for the message (the fallback `turn/start`), then the request
  /// timed out: the result names that turn and the item stays sent on it.
  @Test func aSteerThatTimesOutAfterItsTurnStartedNamesThatTurn() async throws {
    let (rig, first) = try await Rig.make()
    await rig.log.setDuring { call in
      await rig.finish("n-1")
      await rig.settle(
        rig.event(
          .turnAcknowledged, turn: "n-2",
          payload: ["userItemId": .string(call.itemId), "status": "inProgress"]))
    }
    await rig.log.setRefusal(WorkspaceError(.submissionUnknown, "The runtime did not answer."))
    let result = try await rig.send("too late", operationId: "op-2")
    let itemId = try #require(result.itemId)
    let made = try #require(try rig.turns().first { $0.nativeTurnId == "n-2" })
    #expect(made.id != first.id)
    #expect(result.turn.id == made.id)
    let item = try #require(try rig.db.displayItem(id: itemId))
    #expect(item.turnId == made.id)
    #expect(item.payload["notSent"] == nil)
    #expect(try rig.turns().count == 2)
    await rig.h.stop()
  }
}
