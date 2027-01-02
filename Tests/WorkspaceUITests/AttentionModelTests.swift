import Foundation
import Synchronization
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

// MARK: - A scripted coordinator

/// A coordinator the test scripts by hand: it answers the reads the model makes from tables the test
/// sets, writes down every command, and emits events on demand. No sockets, no store.
final class ScriptedTransport: WorkspaceTransport {
  let incoming: AsyncStream<Data>
  private let continuation: AsyncStream<Data>.Continuation
  let epoch = "scripted-epoch"
  private let hello: HelloEnvelope
  private let state = Mutex(State())

  struct Call: Sendable {
    var method: String
    var params: JSONValue
    var operationId: String?
  }

  private struct State {
    var sequence = 0
    var connections: [Connection] = []
    var threads: [ConversationThread] = []
    var environments: [WorkEnvironment] = []
    var reads: [String: ThreadRead.Result] = [:]
    var drafts: [String: Draft] = [:]
    var calls: [Call] = []
    var hub = HubStatus.Result(joined: false, unsyncedChanges: 0)
    var hubLeaveError: WorkspaceError?
    var pair: Result<HubPair.Result, WorkspaceError> = .failure(
      WorkspaceError(.protocolInvalid, "Join a hub first"))
    /// `hub.pairStatus` answers these in order and then the last one again.
    var pairStatuses: [HubPairStatus.Result] = [HubPairStatus.Result(state: .none)]
    var keepAwake = true
    var settingsError: WorkspaceError?
    /// Scripted answers for commands the scripted tables do not serve (the relayed chat commands), in
    /// order, by method; a `.hold` keeps the request waiting until `release`.
    var replies: [String: [Reply]] = [:]
    var held: [(method: String, requestId: String)] = []
    /// What `events.snapshot` says of presence (the phone's transport fills it; the Mac's never does).
    var presence: PresenceSnapshot?
  }

  /// One scripted answer: a result, an error, or no answer until `release`.
  enum Reply: Sendable {
    case result(JSONValue)
    case failure(WorkspaceError)
    case hold
  }

  /// Without `greets`, the hello comes only with `greet()`.
  init(guardedImport: Int? = nil, preview: Int? = nil, greets: Bool = true) {
    (incoming, continuation) = AsyncStream.makeStream(of: Data.self)
    hello = HelloEnvelope(
      epoch: epoch, sequence: 0, coordinator: CoordinatorIdentity(version: "t", pid: 1),
      guardedSessionImportVersion: guardedImport, sessionPreviewVersion: preview)
    if greets { greet() }
  }

  // Scripting

  func greet() { continuation.yield(try! NDJSON.encodeLine(hello)) }

  func set(
    connections: [Connection]? = nil, threads: [ConversationThread]? = nil,
    environments: [WorkEnvironment]? = nil
  ) {
    state.withLock {
      if let connections { $0.connections = connections }
      if let threads { $0.threads = threads }
      if let environments { $0.environments = environments }
    }
  }

  /// What `hub.status` answers; `hub.leave` answers not joined, or throws `leaveError`.
  func setHub(_ status: HubStatus.Result, leaveError: WorkspaceError? = nil) {
    state.withLock {
      $0.hub = status
      $0.hubLeaveError = leaveError
    }
  }

  /// What `hub.pair` answers (a failure is thrown), and the `hub.pairStatus` answers in order.
  func setPairing(
    _ pair: Result<HubPair.Result, WorkspaceError>, statuses: [HubPairStatus.Result] = []
  ) {
    state.withLock {
      $0.pair = pair
      if !statuses.isEmpty { $0.pairStatuses = statuses }
    }
  }

  func setSettings(keepAwake: Bool, error: WorkspaceError? = nil) {
    state.withLock {
      $0.keepAwake = keepAwake
      $0.settingsError = error
    }
  }

  /// Every command recorded, with the `operationId` it carried.
  func recorded(_ method: WorkspaceProtocol.Method) -> [Call] {
    state.withLock { $0.calls.filter { $0.method == method.rawValue } }
  }

  func setPresence(_ presence: PresenceSnapshot?) { state.withLock { $0.presence = presence } }

  /// Answers for `method`, used in order; a method with none left is refused as unserved.
  func script(_ method: WorkspaceProtocol.Method, _ replies: [Reply]) {
    state.withLock { $0.replies[method.rawValue, default: []].append(contentsOf: replies) }
  }

  /// Answers the oldest (or `newest`) held request for `method`; false when none is held.
  @discardableResult
  func release(_ method: WorkspaceProtocol.Method, with reply: Reply, newest: Bool = false) -> Bool {
    let line: Data? = state.withLock { state in
      let held = state.held.indices.filter { state.held[$0].method == method.rawValue }
      guard let index = newest ? held.last : held.first else { return nil }
      let requestId = state.held.remove(at: index).requestId
      switch reply {
      case .result(let value):
        return try? NDJSON.encodeLine(ResponseEnvelope.success(requestId, result: value))
      case .failure(let error):
        return try? NDJSON.encodeLine(ResponseEnvelope.failure(requestId, error: error))
      case .hold: return nil
      }
    }
    guard let line else { return false }
    continuation.yield(line)
    return true
  }

  /// The newest event's position: what the Mac says of a read it takes now.
  var position: EventPosition { EventPosition(epoch: epoch, sequence: state.withLock { $0.sequence }) }

  /// How many requests for `method` wait for `release`.
  func heldCount(_ method: WorkspaceProtocol.Method) -> Int {
    state.withLock { $0.held.filter { $0.method == method.rawValue }.count }
  }

  func setRead(_ read: ThreadRead.Result) { state.withLock { $0.reads[read.thread.id] = read } }
  func setDraft(_ draft: Draft) { state.withLock { $0.drafts[draft.threadId] = draft } }

  func emit(_ event: AdapterEvent) {
    state.withLock { state in
      state.sequence += 1
      let envelope = EventEnvelope(epoch: epoch, sequence: state.sequence, event: event)
      continuation.yield(try! NDJSON.encodeLine(envelope))
    }
    ConditionNudge.post()
  }

  /// Raises the sequence and sends nothing: the next event leaves a gap of `count`.
  func lose(_ count: Int = 1) { state.withLock { $0.sequence += count } }

  /// Every command's method, in the order received.
  func methods() -> [String] { state.withLock { $0.calls.map(\.method) } }

  func calls(_ method: WorkspaceProtocol.Method) -> [JSONValue] {
    state.withLock { $0.calls.filter { $0.method == method.rawValue }.map(\.params) }
  }

  // Transport

  func send(_ line: Data) async throws {
    let envelope = try JSONCoding.decoder.decode(CommandEnvelope.self, from: line)
    let params = envelope.params ?? .object([:])
    let response: ResponseEnvelope? = state.withLock { state in
      state.calls.append(Call(method: envelope.method, params: params, operationId: envelope.operationId))
      if var queue = state.replies[envelope.method], !queue.isEmpty {
        let reply = queue.removeFirst()
        state.replies[envelope.method] = queue
        switch reply {
        case .result(let value): return .success(envelope.requestId, result: value)
        case .failure(let error): return .failure(envelope.requestId, error: error)
        case .hold:
          state.held.append((envelope.method, envelope.requestId))
          return nil
        }
      }
      do {
        return .success(envelope.requestId, result: try answer(envelope.method, params, &state))
      } catch {
        return .failure(envelope.requestId, error: WorkspaceError.from(error))
      }
    }
    if let response { continuation.yield(try NDJSON.encodeLine(response)) }
    // `waitUntil` cannot observe the call log, so it is told when the log grows.
    ConditionNudge.post()
  }

  func close() async { continuation.finish() }

  private func answer(_ method: String, _ params: JSONValue, _ state: inout State) throws -> JSONValue {
    switch WorkspaceProtocol.Method(rawValue: method) {
    case .eventsSnapshot?:
      return try JSONValue(
        encoding: EventsSnapshot.Result(
          epoch: epoch, sequence: state.sequence, connections: state.connections, threads: state.threads,
          presence: state.presence))
    case .environmentList?:
      return try JSONValue(encoding: EnvironmentList.Result(environments: state.environments))
    case .threadRead?:
      let id = params["threadId"]?.stringValue ?? ""
      guard let read = state.reads[id] else { throw WorkspaceError(.notFound, "no thread \(id)") }
      return try JSONValue(encoding: read)
    case .draftRead?:
      return try JSONValue(
        encoding: DraftRead.Result(draft: state.drafts[params["threadId"]?.stringValue ?? ""]))
    case .threadMarkRead?:
      let id = params["threadId"]?.stringValue ?? ""
      let turnId = params["turnId"]?.stringValue
      guard let index = state.threads.firstIndex(where: { $0.id == id }) else {
        throw WorkspaceError(.notFound, "no thread \(id)")
      }
      state.threads[index].readTurnId = turnId
      state.reads[id]?.thread.readTurnId = turnId
      return try JSONValue(encoding: ThreadCreate.Result(thread: state.threads[index]))
    case .environmentRename?:
      let id = params["environmentId"]?.stringValue ?? ""
      guard let index = state.environments.firstIndex(where: { $0.id == id }) else {
        throw WorkspaceError(.notFound, "no environment \(id)")
      }
      state.environments[index].name = params["name"]?.stringValue ?? ""
      return try JSONValue(encoding: EnvironmentCreate.Result(environment: state.environments[index]))
    case .environmentCreate?:
      let environment = WorkEnvironment(id: "p-new", name: params["name"]?.stringValue ?? "")
      state.environments.append(environment)
      return try JSONValue(encoding: EnvironmentCreate.Result(environment: environment))
    case .environmentUpdate?:
      let id = params["environmentId"]?.stringValue ?? ""
      guard let index = state.environments.firstIndex(where: { $0.id == id }) else {
        throw WorkspaceError(.notFound, "no environment \(id)")
      }
      return try JSONValue(encoding: EnvironmentCreate.Result(environment: state.environments[index]))
    case .environmentDelete?:
      let id = params["environmentId"]?.stringValue ?? ""
      state.environments.removeAll { $0.id == id }
      return try JSONValue(encoding: EnvironmentDelete.Result(environmentId: id))
    case .hubStatus?:
      return try JSONValue(encoding: state.hub)
    case .hubLeave?:
      if let error = state.hubLeaveError { throw error }
      state.hub = HubStatus.Result(joined: false, unsyncedChanges: state.hub.unsyncedChanges)
      return try JSONValue(encoding: state.hub)
    case .hubPair?:
      return try JSONValue(encoding: try state.pair.get())
    case .hubPairStatus?:
      let next = state.pairStatuses.count > 1 ? state.pairStatuses.removeFirst() : state.pairStatuses[0]
      return try JSONValue(encoding: next)
    case .settingsRead?:
      return try JSONValue(encoding: SettingsRead.Result(keepAwake: state.keepAwake))
    case .settingsUpdate?:
      if let error = state.settingsError { throw error }
      if let value = params["keepAwake"]?.boolValue { state.keepAwake = value }
      return try JSONValue(encoding: SettingsRead.Result(keepAwake: state.keepAwake))
    default:
      throw WorkspaceError(.unsupportedCapability, "scripted transport does not serve \(method)")
    }
  }
}

// MARK: - Builders

private let t0 = "2026-10-31T10:00:00Z"

private func minutes(_ n: Int) -> String {
  Timestamp.string(from: Date(timeIntervalSince1970: 1_793_000_000 + Double(n) * 60))
}

private func thread(
  _ id: String, environment: String? = nil, pinned: Bool = false, archived: Bool = false,
  title: String? = nil,
  readTurnId: String? = nil, activity: ThreadActivity? = nil
) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: title ?? id, pinned: pinned,
    archived: archived, createdAt: minutes(0), updatedAt: minutes(0), environmentId: environment,
    readTurnId: readTurnId, activity: activity)
}

private func activity(
  turn: String? = nil, status: TurnStatus? = nil, outcome: TurnOutcome? = nil, pending: Int = 0,
  approvals: Int = 0, at: Int = 1
) -> ThreadActivity {
  ThreadActivity(
    latestTurnId: turn, latestTurnStatus: status, latestTurnOutcome: outcome, pendingRequests: pending,
    pendingApprovals: approvals, lastActivityAt: minutes(at))
}

private func turn(
  _ id: String, in threadId: String, status: TurnStatus = .terminal, outcome: TurnOutcome? = .completed,
  at: Int = 1
) -> Turn {
  Turn(
    id: id, threadId: threadId, operationId: "op-\(id)", status: status, submission: .acknowledged,
    outcome: status == .terminal ? outcome : nil, createdAt: minutes(at), updatedAt: minutes(at))
}

private func read(
  _ thread: ConversationThread, turns: [Turn] = [], requests: [RuntimeRequest] = []
) -> ThreadRead.Result {
  ThreadRead.Result(thread: thread, turns: turns, items: [], requests: requests)
}

/// A snapshot taken when the stream was at `sequence`.
private func snapshot(
  _ threads: [ConversationThread], active: [Turn], connections: [Connection] = [], at sequence: Int,
  of transport: ScriptedTransport
) throws -> ScriptedTransport.Reply {
  .result(
    try JSONValue(
      encoding: EventsSnapshot.Result(
        epoch: transport.epoch, sequence: sequence, connections: connections, threads: threads,
        activeTurns: active)))
}

private func message(_ text: String, id: String = "m1", at sequence: Int = 1) -> DisplayItem {
  DisplayItem(
    id: id, threadId: "t1", turnId: "u1", nativeItemId: "n-\(id)", role: .assistant, type: "agentMessage",
    payload: .object(["text": .string(text)]), sequence: sequence, provenance: .live, createdAt: minutes(2))
}

private func said(
  _ item: DisplayItem, _ kind: EventKind = .messageCompleted
) throws -> AdapterEvent {
  AdapterEvent(
    kind: kind, connectionId: "c1", threadId: item.threadId, turnId: item.turnId,
    nativeIds: ["itemId": item.nativeItemId ?? ""], payload: ["displayItem": try JSONValue(encoding: item)])
}

private func request(
  _ id: String, in threadId: String, kind: RuntimeRequestKind, state: RuntimeRequestState = .pending
) -> RuntimeRequest {
  RuntimeRequest(
    id: id, nativeRequestId: "n-\(id)", threadId: threadId, adapterGeneration: 1, kind: kind, state: state,
    payload: .object([:]), createdAt: minutes(1), updatedAt: minutes(1))
}

private func environment(_ id: String, _ name: String) -> WorkEnvironment {
  WorkEnvironment(id: id, name: name)
}

private func finished(_ turn: Turn) throws -> AdapterEvent {
  AdapterEvent(
    kind: .turnFinished, connectionId: "c1", threadId: turn.threadId, turnId: turn.id,
    payload: ["turn": try JSONValue(encoding: turn)])
}

private func delta(_ threadId: String) -> AdapterEvent {
  AdapterEvent(
    kind: .messageDelta, connectionId: "c1", threadId: threadId, nativeIds: ["itemId": "i1"],
    payload: ["delta": "x"])
}

@MainActor
/// A connected model. `onScreen` stands for the views: the open thread is in front of the owner.
private func connected(
  _ transport: ScriptedTransport, now: Date = Date(timeIntervalSince1970: 1_793_000_000 + 600),
  onScreen: Bool = true
) async throws -> WorkspaceModel {
  let model = WorkspaceModel(transportProvider: { transport })
  model.now = { now }
  model.isDetailOnScreen = onScreen
  model.connect()
  let link = await model.settledLink()
  try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
  return model
}

/// The part of `attention.json` the model needs: threads with `activity` computed the way the stores do.
private struct AttentionDocument: Decodable {
  var connections: [Connection]
  var threads: [ConversationThread]
  var turns: [Turn]
  var runtimeRequests: [RuntimeRequest]

  static func load(file: StaticString = #filePath) throws -> AttentionDocument {
    let url = URL(fileURLWithPath: "\(file)")
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sync/attention.json")
    return try JSONCoding.decoder.decode(AttentionDocument.self, from: Data(contentsOf: url))
  }

  var threadsWithActivity: [ConversationThread] {
    threads.map { thread in
      let own = turns.filter { $0.threadId == thread.id }
      let latest = own.max { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
      let requests = runtimeRequests.filter { $0.threadId == thread.id }
      let stamps = [thread.createdAt] + [latest?.updatedAt].compactMap { $0 } + requests.map(\.updatedAt)
      var copy = thread
      copy.activity = ThreadActivity(
        latestTurnId: latest?.id, latestTurnStatus: latest?.status, latestTurnOutcome: latest?.outcome,
        pendingRequests: requests.filter { $0.state == .pending }.count,
        pendingApprovals: requests.filter { $0.state == .pending && $0.kind.isApproval }.count,
        openWork: own.reduce(0) { $0 + $1.openWork },
        lastActivityAt: stamps.max()!)
      return copy
    }
  }
}

// MARK: - Tests

@Suite(.serialized) @MainActor struct AttentionModelTests {
  /// By state, then pinned, then activity (decision 5): a pin lifts a thread only inside its state.
  @Test func ordersByStateThenPinThenActivity() async throws {
    let document = try AttentionDocument.load()
    let transport = ScriptedTransport()
    transport.set(connections: document.connections, threads: document.threadsWithActivity.reversed())
    let model = try await connected(transport)
    let expected = [
      "t-ask-request-late", "t-ask-turn-late", "t-open-work-failed", "t-failed-unread", "t-unread-b",
      "t-unread-a", "t-pinned-working", "t-equal-created", "t-open-work-unread", "t-latest-created",
      "t-open-work-earlier", "t-open-work-read", "t-working", "t-pinned-quiet", "t-completed-read",
      "t-no-turns", "t-tie-a", "t-tie-b", "t-stale-updated", "t-task-running",
    ]
    #expect(model.orderedThreads.map(\.id) == expected)
    #expect(
      model.orderedThreads.prefix(6).map { model.state(of: $0) } == [
        .approve, .approve, .failed, .failed, .finished, .finished,
      ])
  }

  @Test func groupsHoldPinnedThreadsInStateOrderAndSortByName() async throws {
    let transport = ScriptedTransport()
    transport.set(
      threads: [
        thread(
          "quiet-a", environment: "pa", readTurnId: "u1",
          activity: activity(turn: "u1", status: .terminal, at: 50)),
        thread("quiet-a2", environment: "pa", activity: activity(at: 40)),
        thread("waiting-b", environment: "pb", activity: activity(pending: 1, at: 5)),
        thread("pinned-b", environment: "pb", pinned: true, activity: activity(pending: 1, at: 90)),
        thread("loose", activity: activity(turn: "u2", status: .running, at: 30)),
        thread("unread-c", environment: "pc", activity: activity(turn: "u3", status: .terminal, at: 20)),
        thread(
          "quiet-c", environment: "pc", readTurnId: "u4",
          activity: activity(turn: "u4", status: .terminal, at: 99)),
      ],
      environments: [environment("pa", "Alpha"), environment("pb", "Beta"), environment("pc", "Gamma")])
    let groups = try await byEnvironment(transport)
    // There is no Pinned group: a pinned thread stays in its environment, first within its state.
    // Groups are by name whatever their threads need; No folder is last.
    #expect(groups.map(\.id) == ["pa", "pb", "pc", "other"])
    #expect(groups.map(\.title) == ["Alpha", "Beta", "Gamma", "No folder"])
    #expect(groups[0].threads.map(\.id) == ["quiet-a", "quiet-a2"])
    #expect(groups[1].threads.map(\.id) == ["pinned-b", "waiting-b"])
    #expect(groups[2].threads.map(\.id) == ["unread-c", "quiet-c"])
    #expect(groups[3].threads.map(\.id) == ["loose"])
  }

  @Test func otherComesLastEvenWhenItHoldsTheOnlyThreadThatNeedsInput() async throws {
    let transport = ScriptedTransport()
    transport.set(
      threads: [
        thread("asks", activity: activity(pending: 1, at: 99)),
        thread("a", environment: "pa", activity: activity(at: 1)),
        thread("b", environment: "pb", activity: activity(at: 2)),
      ],
      environments: [environment("pa", "Alpha"), environment("pb", "Beta")])
    let groups = try await byEnvironment(transport)
    #expect(groups.map(\.id) == ["pa", "pb", "other"])
    #expect(groups.last?.threads.map(\.id) == ["asks"])
  }

  @Test func aNoFolderThreadIsListedUnderNoFolder() async throws {
    let transport = ScriptedTransport()
    var loose = thread("loose", activity: activity(at: 10))
    loose.context = "/Users/me/B4App/threads/loose"
    transport.set(
      threads: [loose, thread("a", environment: "pa", activity: activity(at: 5))],
      environments: [environment("pa", "Alpha")])
    let groups = try await byEnvironment(transport)
    let group = try #require(groups.first { $0.threads.contains { $0.id == "loose" } })
    #expect(group.title == "No folder")
    #expect(groups.map(\.title) == ["Alpha", "No folder"])
  }

  @Test func groupsSortByNameNotByRecentActivity() async throws {
    let transport = ScriptedTransport()
    transport.set(
      threads: [
        thread("a", environment: "pa", activity: activity(at: 10)),
        thread("b", environment: "pb", activity: activity(at: 20)),
        thread("c", environment: "pc", activity: activity(at: 20)),
      ],
      environments: [environment("pa", "Alpha"), environment("pb", "Zulu"), environment("pc", "Bravo")])
    #expect(try await byEnvironment(transport).map(\.title) == ["Alpha", "Bravo", "Zulu"])
  }

  @Test func aEnvironmentWithoutAnExplicitNameShowsItsFolder() async throws {
    let transport = ScriptedTransport()
    let auto = WorkEnvironment(
      id: "pa", name: "",
      folders: [EnvironmentFolder(id: "f1", environmentId: "pa", path: "/Users/brian/repos/b4app")])
    transport.set(threads: [thread("a", environment: "pa")], environments: [auto])
    #expect(try await byEnvironment(transport).map(\.title) == ["b4app"])
  }

  /// The connected model's groups under "By environment", with every card hidden, so a thread that needs
  /// the owner is a row in its group too.
  private func byEnvironment(_ transport: ScriptedTransport) async throws -> [ListLayout.Group] {
    let model = try await connected(transport)
    transport.emit(try .viewSettingsChanged(ViewSettings(arrangement: .byEnvironment)))
    try await waitUntil("by environment") { model.viewSettings.arrangement == .byEnvironment }
    for thread in model.threads { model.dismissCard(thread) }
    return model.sidebarLayout(filter: nil, collapsed: []).groups
  }

  @Test func theListIsEveryUnarchivedThreadAndTheArchiveIsApart() async throws {
    let transport = ScriptedTransport()
    transport.set(
      threads: [
        thread("in-a", environment: "pa", activity: activity(at: 3)),
        thread("in-b", environment: "pb", activity: activity(at: 2)),
        thread("loose", activity: activity(at: 1)),
        thread("old", environment: "pa", archived: true, activity: activity(at: 4)),
      ],
      environments: [environment("pa", "Alpha"), environment("pb", "Beta")])
    let model = try await connected(transport)
    #expect(model.orderedThreads.map(\.id) == ["in-a", "in-b", "loose"])
    // The archive is drawn only while "Show archived" is on.
    #expect(
      model.sidebarLayout(filter: nil, collapsed: []).items.map(\.id) == [
        "row-in-a", "row-in-b", "row-loose",
      ])
  }

  @Test func openingAnUnreadThreadMarksItRead() async throws {
    let transport = ScriptedTransport()
    let unread = thread("t1", activity: activity(turn: "u1", status: .terminal, at: 2))
    transport.set(threads: [unread])
    transport.setRead(read(unread, turns: [turn("u0", in: "t1", at: 1), turn("u1", in: "t1", at: 2)]))
    let model = try await connected(transport)
    #expect(model.state(of: model.threads[0]) == .finished)

    await model.openThread(id: "t1")
    let sent = transport.calls(.threadMarkRead)
    #expect(sent.count == 1)
    #expect(sent.first?["threadId"]?.stringValue == "t1")
    #expect(sent.first?["turnId"]?.stringValue == "u1")
    // The row changes state at once, without waiting for an event.
    #expect(model.threads[0].readTurnId == "u1")
    #expect(model.state(of: model.threads[0]) == .quiet)

    model.selectedThreadId = nil
    await model.openThread(id: "t1")
    #expect(transport.calls(.threadMarkRead).count == 1)
  }

  @Test func aThreadWhoseLatestTurnIsStillRunningIsNeverMarkedRead() async throws {
    let transport = ScriptedTransport()
    let busy = thread("t1", readTurnId: "u0", activity: activity(turn: "u1", status: .running, at: 2))
    transport.set(threads: [busy])
    transport.setRead(
      read(busy, turns: [turn("u0", in: "t1", at: 1), turn("u1", in: "t1", status: .running, at: 2)]))
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    #expect(transport.calls(.threadMarkRead).isEmpty)
    #expect(model.state(of: model.threads[0]) == .working)
  }

  @Test func aReadThreadIsNotMarkedAgain() async throws {
    let transport = ScriptedTransport()
    let seen = thread("t1", readTurnId: "u1", activity: activity(turn: "u1", status: .terminal, at: 2))
    transport.set(threads: [seen])
    transport.setRead(read(seen, turns: [turn("u1", in: "t1", at: 2)]))
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    #expect(transport.calls(.threadMarkRead).isEmpty)
  }

  @Test func aReplyArrivingWhileOpenIsMarkedRead() async throws {
    let transport = ScriptedTransport()
    let running = thread("t1", readTurnId: "u0", activity: activity(turn: "u1", status: .running, at: 2))
    transport.set(threads: [running])
    transport.setRead(
      read(running, turns: [turn("u0", in: "t1", at: 1), turn("u1", in: "t1", status: .running, at: 2)]))
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    #expect(transport.calls(.threadMarkRead).isEmpty)

    let done = turn("u1", in: "t1", at: 2)
    transport.emit(try finished(done))
    try await waitUntil("marked") { transport.calls(.threadMarkRead).count == 1 }
    #expect(transport.calls(.threadMarkRead).first?["turnId"]?.stringValue == "u1")
    #expect(model.threads[0].readTurnId == "u1")

    // The refetch that follows the finish does not send a second one.
    transport.setRead(read(running, turns: [turn("u0", in: "t1", at: 1), done]))
    try await waitUntil("refetched") { transport.calls(.threadRead).count >= 2 }
    // Timed on purpose: a second mark must not follow; an absence has no event to await.
    try await Task.sleep(for: .milliseconds(100))
    #expect(transport.calls(.threadMarkRead).count == 1)
  }

  /// A re-read issued before the next turn was known lands after that turn's first deltas: it lacks
  /// the turn and holds no running one, but the model knows the turn runs, so its stream stays live.
  @Test func aReadThatPredatesTheRunningTurnKeepsItsStream() async throws {
    let transport = ScriptedTransport()
    let idle = thread("t1", readTurnId: "u0", activity: activity(turn: "u0", status: .terminal, at: 1))
    transport.set(threads: [idle])
    let stale = read(idle, turns: [turn("u0", in: "t1", at: 1)])
    transport.setRead(stale)
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    let reads = transport.calls(.threadRead).count

    let running = turn("u1", in: "t1", status: .running, at: 2)
    transport.emit(
      AdapterEvent(
        kind: .turnAcknowledged, connectionId: "c1", threadId: "t1", turnId: "u1",
        payload: ["turn": try JSONValue(encoding: running)]))
    transport.emit(delta("t1"))
    try await waitUntil("streaming") { model.streams.isStreaming("i1") }
    #expect(model.detail?.activeTurn?.id == "u1")

    // The refetch the turn event scheduled answers with the stale read, which lacks u1.
    try await waitUntil("refetched") {
      transport.calls(.threadRead).count > reads && model.detail?.activeTurn == nil
    }
    #expect(model.streams.isStreaming("i1"))

    // The turn's end still ends it.
    transport.emit(try finished(turn("u1", in: "t1", at: 2)))
    try await waitUntil("ended") { !model.streams.isStreaming("i1") }
  }

  /// t1 open with its turn u1 running, and the next two reads of it held.
  private func openWithHeldReads(
    _ transport: ScriptedTransport
  ) async throws -> (model: WorkspaceModel, running: Turn, ended: Turn, thread: ConversationThread) {
    let row = thread("t1", readTurnId: "u0", activity: activity(turn: "u1", status: .running, at: 2))
    let running = turn("u1", in: "t1", status: .running, at: 2)
    var ended = turn("u1", in: "t1", at: 2)
    ended.updatedAt = minutes(3)
    transport.set(threads: [row])
    transport.setRead(read(row, turns: [turn("u0", in: "t1", at: 1), running]))
    let model = try await connected(transport)
    model.refetchDelay = .milliseconds(1)
    await model.openThread(id: "t1")
    while let task = model.refetchTasks["t1"] { await task.value }
    transport.script(.threadRead, [.hold, .hold])
    return (model, running, ended, row)
  }

  /// The thread's row once u1 has ended.
  private func over(_ row: ConversationThread) -> ConversationThread {
    var row = row
    row.activity = activity(turn: "u1", status: .terminal, outcome: .completed, at: 3)
    return row
  }

  /// A read asked for while a turn ran (a refresh, or the thread opened again) lands after the turn's end
  /// was heard. Whether it says the turn runs or does not know it yet, the turn stays ended.
  @Test(arguments: [true, false], [true, false])
  func aLateReadDoesNotUndoATurnsEnd(opening: Bool, knowsTheTurn: Bool) async throws {
    let transport = ScriptedTransport()
    let (model, running, ended, row) = try await openWithHeldReads(transport)
    let open = opening ? Task { await model.openThread(id: "t1") } : nil
    if !opening { model.scheduleRefetch(threadId: "t1") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }

    // The Mac writes the end before it says it: its answer to the mark as read has the row ended.
    transport.set(threads: [over(row)])
    transport.emit(try finished(ended))
    try await waitUntil("the end is heard") { model.detail?.activeTurn == nil }
    // The read the end asks for stays out, so only the late one is judged.
    if opening { try await waitUntil("the next read is out") { transport.heldCount(.threadRead) == 2 } }
    let u0 = turn("u0", in: "t1", at: 1)
    let late = read(row, turns: knowsTheTurn ? [u0, running] : [u0])
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: late))))
    await open?.value
    try await waitUntil("the late read is in") {
      transport.heldCount(.threadRead) == 1 && model.detail?.turns.first?.id == "u0"
    }
    #expect(model.detail?.turns == [u0, ended])
    #expect(model.activeTurns["t1"] == nil)
    #expect(model.threads.first?.activity?.latestTurnStatus == .terminal)
    await model.disconnect()
  }

  /// What a read says of a turn is newer than an event heard while it was out: the read is right.
  @Test func aReadNewerThanWhatWasHeardWins() async throws {
    let transport = ScriptedTransport()
    let (model, running, ended, row) = try await openWithHeldReads(transport)
    model.scheduleRefetch(threadId: "t1")
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    transport.emit(
      AdapterEvent(
        kind: .turnStateChanged, connectionId: "c1", threadId: "t1", turnId: "u1",
        payload: ["turn": try JSONValue(encoding: running)]))
    transport.emit(delta("t1"))
    try await waitUntil("heard") { model.streams.isStreaming("i1") }
    let newer = read(row, turns: [turn("u0", in: "t1", at: 1), ended])
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: newer))))
    try await waitUntil("the read is in") { model.detail?.activeTurn == nil }
    #expect(model.detail?.turns.last == ended)
    await model.disconnect()
  }

  /// The end was never heard: a newer read told it, and the read asked for before that one lands last.
  @Test func anOlderReadDoesNotUndoWhatANewerOneSaid() async throws {
    let transport = ScriptedTransport()
    let (model, running, ended, row) = try await openWithHeldReads(transport)
    let u0 = turn("u0", in: "t1", at: 1)
    model.scheduleRefetch(threadId: "t1")
    try await waitUntil("the first read is out") { transport.heldCount(.threadRead) == 1 }
    let open = Task { await model.openThread(id: "t1") }
    try await waitUntil("the second read is out") { transport.heldCount(.threadRead) == 2 }
    let old = read(row, turns: [u0, running])
    let done = over(row)
    transport.set(threads: [done])
    let new = read(done, turns: [u0, ended])
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: new)), newest: true))
    await open.value
    #expect(model.detail?.turns == [u0, ended])
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: old))))
    // `refetchTasks` is not observed: the older read's end is awaited by its task.
    await model.refetchTasks["t1"]?.value
    #expect(model.detail?.turns == [u0, ended])
    #expect(model.activeTurns["t1"] == nil)
    #expect(model.threads.first?.activity?.latestTurnStatus == .terminal)
    #expect(model.threadReadsOut.isEmpty)
    await model.disconnect()
  }

  /// The other way round: a read says that the turn ended, and the event from while it ran comes after it.
  @Test func aLateEventDoesNotUndoATurnsEnd() async throws {
    let transport = ScriptedTransport()
    let (model, running, ended, row) = try await openWithHeldReads(transport)
    let turns = [turn("u0", in: "t1", at: 1), ended]
    let open = Task { await model.openThread(id: "t1") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    #expect(
      transport.release(.threadRead, with: .result(try JSONValue(encoding: read(row, turns: turns)))))
    await open.value
    #expect(model.detail?.turns == turns)

    model.apply(
      AdapterEvent(
        kind: .turnStateChanged, connectionId: "c1", threadId: "t1", turnId: "u1",
        payload: ["turn": try JSONValue(encoding: running)]))
    #expect(model.detail?.turns == turns)
    #expect(model.activeTurns["t1"] == nil)
    await model.disconnect()
  }

  /// What an older read says is nothing to a newer one: a turn the newer one no longer has is gone.
  @Test func anOlderReadSaysNothingToANewerOne() async throws {
    let transport = ScriptedTransport()
    let (model, running, _, row) = try await openWithHeldReads(transport)
    let u0 = turn("u0", in: "t1", at: 1)
    model.scheduleRefetch(threadId: "t1")
    try await waitUntil("the first read is out") { transport.heldCount(.threadRead) == 1 }
    let open = Task { await model.openThread(id: "t1") }
    try await waitUntil("the second read is out") { transport.heldCount(.threadRead) == 2 }
    let old = read(row, turns: [u0, running])
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: old))))
    await model.refetchTasks["t1"]?.value
    let new = read(row, turns: [u0])
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: new))))
    await open.value
    #expect(model.detail?.turns == [u0])
    await model.disconnect()
  }

  /// Messages that a late read does not know: one that completed while it was out, whether or not the
  /// answer has it as it began, stays as it was heard.
  @Test(arguments: [true, false], [true, false])
  func aLateReadKeepsAMessageThatCompleted(opening: Bool, knowsItsStart: Bool) async throws {
    let transport = ScriptedTransport()
    let (model, running, _, row) = try await openWithHeldReads(transport)
    let u0 = turn("u0", in: "t1", at: 1)
    let first = message("First", id: "m0", at: 0)
    transport.emit(try said(first))
    try await waitUntil("the first message is in") { model.detail?.items == [first] }
    let open = opening ? Task { await model.openThread(id: "t1") } : nil
    if !opening { model.scheduleRefetch(threadId: "t1") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    var late = read(row, turns: [u0, running])
    late.items = knowsItsStart ? [first, message("")] : [first]
    late.position = transport.position

    transport.emit(try said(message("Done")))
    try await waitUntil("the message is heard") { model.detail?.items.last == message("Done") }
    // The answer says something of its own too, so that it is seen to land.
    late.turns[0].updatedAt = minutes(5)
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: late))))
    await open?.value
    try await waitUntil("the late read is in") { model.detail?.turns == late.turns }
    #expect(model.detail?.items == [first, message("Done")])
    await model.disconnect()
  }

  /// What was heard before the answer was taken is in the answer: the answer's own copy is the newer one,
  /// and a message it no longer has is gone.
  @Test func aReadTakenAfterAMessageWasSaidWins() async throws {
    let transport = ScriptedTransport()
    let (model, running, _, row) = try await openWithHeldReads(transport)
    model.scheduleRefetch(threadId: "t1")
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    transport.emit(try said(message("Half"), .messageStarted))
    transport.emit(try said(message("Gone", id: "m2", at: 2)))
    try await waitUntil("both are heard") { model.detail?.items.count == 2 }
    var newer = read(row, turns: [turn("u0", in: "t1", at: 1), running])
    newer.items = [message("Whole")]
    newer.position = transport.position
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: newer))))
    try await waitUntil("the read is in") { model.detail?.items.count == 1 }
    #expect(model.detail?.items == [message("Whole")])
    await model.disconnect()
  }

  /// Two reads of one thread answered in the wrong order: the message only the newer one knows stays.
  @Test func anOlderReadDoesNotTakeAMessageANewerOneBrought() async throws {
    let transport = ScriptedTransport()
    let (model, running, _, row) = try await openWithHeldReads(transport)
    let turns = [turn("u0", in: "t1", at: 1), running]
    model.scheduleRefetch(threadId: "t1")
    try await waitUntil("the first read is out") { transport.heldCount(.threadRead) == 1 }
    let open = Task { await model.openThread(id: "t1") }
    try await waitUntil("the second read is out") { transport.heldCount(.threadRead) == 2 }
    var old = read(row, turns: turns)
    old.position = transport.position
    var new = old
    new.items = [message("Done")]
    new.position?.sequence += 1
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: new)), newest: true))
    await open.value
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: old))))
    await model.refetchTasks["t1"]?.value
    #expect(model.detail?.items == [message("Done")])
    #expect(model.threadReadsOut.isEmpty)
    await model.disconnect()
  }

  /// A connected model whose thread t2, not the open one, runs u2, with its next snapshot held.
  private func withHeldSnapshot(
    _ transport: ScriptedTransport
  ) async throws -> (model: WorkspaceModel, row: ConversationThread, running: Turn) {
    let row = thread("t2", activity: activity(turn: "u2", status: .running, at: 2))
    let running = turn("u2", in: "t2", status: .running, at: 2)
    transport.set(threads: [row])
    let model = try await connected(transport)
    // No read of the thread: only the snapshot and the events are judged.
    model.refetchDelay = .seconds(600)
    transport.emit(
      AdapterEvent(
        kind: .turnStateChanged, connectionId: "c1", threadId: "t2", turnId: "u2",
        payload: ["turn": try JSONValue(encoding: running)]))
    try await waitUntil("u2 runs") { model.activeTurns["t2"] == running }
    transport.script(.eventsSnapshot, [.hold, .hold])
    return (model, row, running)
  }

  /// A snapshot taken while a turn ran lands after the turn's end was heard: the thread, which is not
  /// open, does not run again, in the turns nor in its row.
  @Test func aLateSnapshotDoesNotUndoATurnsEnd() async throws {
    let transport = ScriptedTransport()
    let (model, row, running) = try await withHeldSnapshot(transport)
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("the snapshot is out") { transport.heldCount(.eventsSnapshot) == 1 }
    let taken = transport.position.sequence
    var ended = turn("u2", in: "t2", at: 2)
    ended.updatedAt = minutes(3)
    transport.emit(try finished(ended))
    try await waitUntil("the end is heard") { model.activeTurns["t2"] == nil }
    let late = try snapshot([row, thread("t3")], active: [running], at: taken, of: transport)
    #expect(transport.release(.eventsSnapshot, with: late))
    try await refresh.value
    #expect(model.threads.map(\.id) == ["t2", "t3"])
    #expect(model.activeTurns["t2"] == nil)
    #expect(model.threads.first.map(model.state(of:)) != .working)
    await model.disconnect()
  }

  /// A row heard of while the snapshot was out stays as it was heard, and so does a thread made meanwhile.
  @Test func aLateSnapshotKeepsTheRowsThatWereHeard() async throws {
    let transport = ScriptedTransport()
    let (model, row, running) = try await withHeldSnapshot(transport)
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("the snapshot is out") { transport.heldCount(.eventsSnapshot) == 1 }
    let taken = transport.position.sequence
    var done = row
    done.title = "Renamed"
    done.activity = activity(turn: "u2", status: .terminal, outcome: .completed, at: 3)
    let made = thread("t3")
    transport.emit(try .threadUpdated(done))
    transport.emit(try .threadUpdated(made))
    try await waitUntil("both are heard") { model.threads == [done, made] }
    let late = try snapshot([row], active: [running], at: taken, of: transport)
    #expect(transport.release(.eventsSnapshot, with: late))
    try await refresh.value
    #expect(model.threads == [done, made])
    await model.disconnect()
  }

  /// What was heard before the snapshot was taken is in it: an end that was missed is told by it.
  @Test func aSnapshotTakenAfterWhatWasHeardWins() async throws {
    let transport = ScriptedTransport()
    let (model, row, running) = try await withHeldSnapshot(transport)
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("the snapshot is out") { transport.heldCount(.eventsSnapshot) == 1 }
    var later = running
    later.updatedAt = minutes(3)
    transport.emit(
      AdapterEvent(
        kind: .turnStateChanged, connectionId: "c1", threadId: "t2", turnId: "u2",
        payload: ["turn": try JSONValue(encoding: later)]))
    try await waitUntil("heard") { model.activeTurns["t2"] == later }
    var done = row
    done.activity = activity(turn: "u2", status: .terminal, outcome: .completed, at: 4)
    let now = try snapshot([done], active: [], at: transport.position.sequence, of: transport)
    #expect(transport.release(.eventsSnapshot, with: now))
    try await refresh.value
    #expect(model.activeTurns.isEmpty)
    #expect(model.threads == [done])
    await model.disconnect()
  }

  /// Two snapshots answered in the wrong order: the older one says nothing.
  @Test func anOlderSnapshotSaysNothingAfterANewerOne() async throws {
    let transport = ScriptedTransport()
    let (model, row, running) = try await withHeldSnapshot(transport)
    let first = Task { try await model.refreshSnapshot() }
    try await waitUntil("the first is out") { transport.heldCount(.eventsSnapshot) == 1 }
    let second = Task { try await model.refreshSnapshot() }
    try await waitUntil("the second is out") { transport.heldCount(.eventsSnapshot) == 2 }
    var done = row
    done.activity = activity(turn: "u2", status: .terminal, outcome: .completed, at: 3)
    let taken = transport.position.sequence
    let new = try snapshot([done], active: [], at: taken + 1, of: transport)
    // The newer one's refresh is still going on when the older answer comes.
    transport.script(.serverList, [.hold])
    #expect(transport.release(.eventsSnapshot, with: new, newest: true))
    try await waitUntil("the newer one is shown") { transport.heldCount(.serverList) == 1 }
    let old = try snapshot([row], active: [running], at: taken, of: transport)
    #expect(transport.release(.eventsSnapshot, with: old))
    try await first.value
    #expect(model.activeTurns.isEmpty)
    #expect(model.threads == [done])
    #expect(transport.release(.serverList, with: .failure(WorkspaceError(.internalError, "stop here"))))
    try await second.value
    #expect(model.heardForSnapshots.isEmpty)
    await model.disconnect()
  }

  /// A read of the thread taken after the snapshot was shown before it: the row it brought stays, whether the
  /// thread was opened or read in the background.
  @Test(arguments: [true, false])
  func aLateSnapshotKeepsTheRowAReadBrought(opening: Bool) async throws {
    let transport = ScriptedTransport()
    let (model, row, running) = try await withHeldSnapshot(transport)
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("the snapshot is out") { transport.heldCount(.eventsSnapshot) == 1 }
    var done = row
    done.activity = activity(turn: "u2", status: .terminal, outcome: .completed, at: 3)
    var answer = read(done)
    answer.position = transport.position
    answer.position?.sequence += 1
    transport.setRead(answer)
    if opening {
      await model.openThread(id: "t2")
    } else {
      model.refetchDelay = .milliseconds(1)
      model.refetchTasks["t2"]?.cancel()
      model.refetchTasks["t2"] = nil
      model.scheduleRefetch(threadId: "t2")
    }
    try await waitUntil("the read is in") { model.threads.first?.activity == done.activity }
    // The snapshot's own reading of the open thread stays out, so only the snapshot is judged.
    transport.script(.serverList, [.hold])
    let late = try snapshot(
      [row, thread("t3")], active: [running], at: transport.position.sequence, of: transport)
    #expect(transport.release(.eventsSnapshot, with: late))
    try await waitUntil("the snapshot is in") { transport.heldCount(.serverList) == 1 }
    #expect(model.threads.map(\.id).contains("t3"))
    #expect(model.threads.first?.activity == done.activity)
    #expect(transport.release(.serverList, with: .failure(WorkspaceError(.internalError, "stop here"))))
    try await refresh.value
    await model.disconnect()
  }

  /// A thread deleted here while the snapshot was out stays deleted, though the snapshot still lists it.
  @Test func aLateSnapshotDoesNotBringBackADeletedThread() async throws {
    let transport = ScriptedTransport()
    let (model, row, running) = try await withHeldSnapshot(transport)
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("the snapshot is out") { transport.heldCount(.eventsSnapshot) == 1 }
    model.forget(threadId: "t2")
    let late = try snapshot(
      [row, thread("t3")], active: [running], at: transport.position.sequence, of: transport)
    #expect(transport.release(.eventsSnapshot, with: late))
    try await refresh.value
    #expect(model.threads.map(\.id) == ["t3"])
    #expect(model.activeTurns.isEmpty)
    await model.disconnect()
  }

  /// The agents a row counts as running follow every word on its turn, once each.
  @Test func aLateSnapshotCountsATurnsAgentsAsTheyEnded() async throws {
    let transport = ScriptedTransport()
    let (model, row, running) = try await withHeldSnapshot(transport)
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("the snapshot is out") { transport.heldCount(.eventsSnapshot) == 1 }
    let taken = transport.position.sequence
    var busy = running
    busy.openWork = 2
    var known = row
    known.activity?.openWork = 2
    var ended = turn("u2", in: "t2", at: 2)
    for (left, at) in [(1, 3), (0, 4)] {
      ended.openWork = left
      ended.updatedAt = minutes(at)
      transport.emit(try finished(ended))
    }
    transport.emit(try .threadUpdated(thread("t3")))
    try await waitUntil("both are heard") { model.threads.contains { $0.id == "t3" } }
    let late = try snapshot([known], active: [busy], at: taken, of: transport)
    #expect(transport.release(.eventsSnapshot, with: late))
    try await refresh.value
    let shown = try #require(model.threads.first { $0.id == "t2" })
    #expect(shown.activity?.openWork == 0)
    #expect(model.state(of: shown) != .working)
    await model.disconnect()
  }

  /// A connected model whose one connection is ready, with a snapshot taken then still out.
  private func withConnectionAndHeldSnapshot(
    _ transport: ScriptedTransport
  ) async throws -> (model: WorkspaceModel, ready: Connection, taken: Int, refresh: Task<Void, any Error>) {
    var ready = Connection(id: "c1", kind: .codex, label: "Codex", target: "/x", status: .ready)
    ready.authStatus = .authenticated
    ready.updatedAt = minutes(2)
    transport.set(connections: [ready])
    let model = try await connected(transport)
    #expect(model.connections == [ready])
    transport.script(.eventsSnapshot, [.hold])
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("the snapshot is out") { transport.heldCount(.eventsSnapshot) == 1 }
    return (model, ready, transport.position.sequence, refresh)
  }

  /// A connection that was lost, and one that signed out, while the snapshot was out do not read as ready
  /// again when it lands.
  @Test func aLateSnapshotKeepsAConnectionsStatus() async throws {
    let transport = ScriptedTransport()
    let (model, ready, taken, refresh) = try await withConnectionAndHeldSnapshot(transport)
    transport.emit(
      .connectionChanged(
        connectionId: "c1", status: .offline, authStatus: .required, transport: .disconnected))
    try await waitUntil("the loss is heard") { model.connections.first?.status == .offline }
    let late = try snapshot([], active: [], connections: [ready], at: taken, of: transport)
    #expect(transport.release(.eventsSnapshot, with: late))
    try await refresh.value
    #expect(model.connections.first?.status == .offline)
    #expect(model.connections.first?.authStatus == .required)
    #expect(model.connections.first?.label == "Codex")
    await model.disconnect()
  }

  /// A check that began while the snapshot was out goes on: which try it is on is only ever announced,
  /// never stored, so no snapshot has it.
  @Test func aLateSnapshotKeepsACheckInProgress() async throws {
    let transport = ScriptedTransport()
    let (model, ready, taken, refresh) = try await withConnectionAndHeldSnapshot(transport)
    transport.emit(
      .connectionChanged(
        connectionId: "c1", status: .connecting, authStatus: .authenticated, transport: .disconnected,
        attempt: 2, attempts: 3))
    try await waitUntil("the check is heard") { model.checks["c1"] != nil }
    let late = try snapshot([], active: [], connections: [ready], at: taken, of: transport)
    #expect(transport.release(.eventsSnapshot, with: late))
    try await refresh.value
    #expect(model.connections.first?.status == .connecting)
    #expect(model.checks["c1"] == ConnectionCheck(attempt: 2, attempts: 3))
    await model.disconnect()
  }

  /// A connection renamed, and one added, elsewhere while the snapshot was out stay so.
  @Test func aLateSnapshotKeepsTheConnectionsThatWereHeard() async throws {
    let transport = ScriptedTransport()
    let (model, ready, taken, refresh) = try await withConnectionAndHeldSnapshot(transport)
    var renamed = ready
    renamed.label = "Work"
    renamed.updatedAt = minutes(3)
    var added = Connection(id: "c2", kind: .claude, label: "Claude Code", target: "/y", status: .ready)
    added.updatedAt = minutes(3)
    for connection in [renamed, added] {
      transport.emit(
        try AdapterEvent.connectionChanged(
          connectionId: connection.id, status: connection.status, authStatus: connection.authStatus,
          transport: .disconnected
        ).carrying(connection))
    }
    try await waitUntil("both are heard") { model.connections == [renamed, added] }
    let late = try snapshot([], active: [], connections: [ready], at: taken, of: transport)
    #expect(transport.release(.eventsSnapshot, with: late))
    try await refresh.value
    #expect(model.connections == [renamed, added])
    await model.disconnect()
  }

  /// What was heard before the snapshot was taken is in it, a check that ended unheard included.
  @Test func aSnapshotTakenAfterAConnectionWasHeardWins() async throws {
    let transport = ScriptedTransport()
    let (model, ready, _, refresh) = try await withConnectionAndHeldSnapshot(transport)
    transport.emit(
      .connectionChanged(
        connectionId: "c1", status: .connecting, authStatus: .unknown, transport: .disconnected,
        attempt: 1, attempts: 3))
    try await waitUntil("the check is heard") { model.checks["c1"] != nil }
    let newer = try snapshot(
      [], active: [], connections: [ready], at: transport.position.sequence, of: transport)
    #expect(transport.release(.eventsSnapshot, with: newer))
    try await refresh.value
    #expect(model.connections == [ready])
    #expect(model.checks.isEmpty)
    await model.disconnect()
  }

  /// A snapshot's rows are read after its position, so one can be newer than an event after it: that row
  /// stays, also at the same `updatedAt`, which a change of its environment does not move. A check that
  /// began and ended meanwhile is still over.
  @Test(arguments: [3, 4])
  func aSnapshotsNewerConnectionStays(at read: Int) async throws {
    let transport = ScriptedTransport()
    let (model, ready, taken, refresh) = try await withConnectionAndHeldSnapshot(transport)
    transport.emit(
      .connectionChanged(
        connectionId: "c1", status: .connecting, authStatus: .authenticated, transport: .disconnected,
        attempt: 1, attempts: 3))
    var heard = ready
    heard.label = "Work"
    heard.updatedAt = minutes(3)
    transport.emit(
      try AdapterEvent.connectionChanged(
        connectionId: "c1", status: .ready, authStatus: .authenticated, transport: .disconnected
      ).carrying(heard))
    try await waitUntil("the check's end is heard") { model.connections == [heard] }
    var newer = heard
    newer.environmentId = "e1"
    newer.updatedAt = minutes(read)
    let late = try snapshot([], active: [], connections: [newer], at: taken, of: transport)
    #expect(transport.release(.eventsSnapshot, with: late))
    try await refresh.value
    #expect(model.connections == [newer])
    #expect(model.checks.isEmpty)
    await model.disconnect()
  }

  /// The exit of one thread's process says "ready" and an unknown sign-in of a connection that stays as it
  /// was: the snapshot's own word on it stands.
  @Test func aLateSnapshotCorrectsWhatAThreadsExitSaid() async throws {
    let transport = ScriptedTransport()
    let (model, ready, taken, refresh) = try await withConnectionAndHeldSnapshot(transport)
    var exited = AdapterEvent.connectionChanged(
      connectionId: "c1", status: .ready, authStatus: .unknown, transport: .disconnected)
    exited.nativeIds = ["threadId": "n-t1"]
    transport.emit(exited)
    try await waitUntil("the exit is heard") { model.connections.first?.authStatus == .unknown }
    var signedOut = ready
    signedOut.authStatus = .required
    let late = try snapshot([], active: [], connections: [signedOut], at: taken, of: transport)
    #expect(transport.release(.eventsSnapshot, with: late))
    try await refresh.value
    #expect(model.connections == [signedOut])
    await model.disconnect()
  }

  @Test(arguments: [true, false])
  func archivedReplyIsReadOnlyWhenTheDetailIsInFront(onScreen: Bool) async throws {
    let transport = ScriptedTransport()
    let archived = thread(
      "t1", archived: true, readTurnId: "u0",
      activity: activity(turn: "u1", status: .terminal, outcome: .completed, at: 2))
    transport.set(threads: [archived])
    transport.setRead(read(archived, turns: [turn("u0", in: "t1", at: 1), turn("u1", in: "t1", at: 2)]))
    let model = try await connected(transport, onScreen: onScreen)
    await model.openThread(id: "t1")
    #expect(model.detail?.thread.archived == true)
    if !onScreen {
      #expect(transport.calls(.threadMarkRead).isEmpty)
      #expect(model.threads.first?.readTurnId == "u0")
      model.isDetailOnScreen = true
    }
    try await waitUntil("archived reply marked read") {
      model.threads.first?.readTurnId == "u1" && transport.calls(.threadMarkRead).count == 1
    }
    #expect(transport.calls(.threadMarkRead).first?["turnId"]?.stringValue == "u1")
    #expect(model.threads.first?.archived == true)
  }

  @Test(arguments: [true, false])
  func aPeerCanMarkAnArchivedReplyUnreadBeforeRefocus(reopen: Bool) async throws {
    let transport = ScriptedTransport()
    let archived = thread(
      "t1", archived: true, activity: activity(turn: "u1", status: .terminal, outcome: .completed))
    let cached = read(archived, turns: [turn("u1", in: "t1", at: 1)])
    transport.set(threads: [archived])
    transport.setRead(cached)
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    #expect(transport.calls(.threadMarkRead).count == 1)

    if reopen { await model.openNewThread() } else { model.isDetailOnScreen = false }
    transport.set(threads: [archived])
    transport.setRead(cached)
    model.apply(try .threadUpdated(archived))
    #expect(model.threads.first?.readTurnId == nil)
    #expect(transport.calls(.threadMarkRead).count == 1)
    if reopen {
      await model.openThread(id: "t1")
    } else {
      model.isDetailOnScreen = true
    }
    try await waitUntil("the same reply acknowledged again") {
      transport.calls(.threadMarkRead).count == 2 && model.threads.first?.readTurnId == "u1"
    }
    #expect(model.threads.first?.archived == true)
  }

  @Test func remoteUnreadSurvivesPassiveRefreshUntilTheSameThreadIsExplicitlyReopened() async throws {
    let transport = ScriptedTransport()
    let archived = thread(
      "t1", archived: true, activity: activity(turn: "u1", status: .terminal, outcome: .completed))
    let cached = read(archived, turns: [turn("u1", in: "t1", at: 1)])
    transport.set(threads: [archived])
    transport.setRead(cached)
    let model = try await connected(transport)
    await model.openThread(id: "t1")

    transport.set(threads: [archived])
    transport.setRead(cached)
    model.apply(try .threadUpdated(archived))
    let refresh = try #require(model.refetchTasks["t1"])
    await refresh.value
    #expect(transport.calls(.threadMarkRead).count == 1)
    #expect(model.threads.first?.readTurnId == nil)

    await model.openThread(id: "t1")
    #expect(transport.calls(.threadMarkRead).count == 2)
    #expect(model.threads.first?.readTurnId == "u1")
  }

  @Test(arguments: [true, false])
  func aDelayedUnreadRefreshCannotUndoTheReadFromReopening(refreshFirst: Bool) async throws {
    let transport = ScriptedTransport()
    let archived = thread(
      "t1", archived: true, activity: activity(turn: "u1", status: .terminal, outcome: .completed))
    let cached = read(archived, turns: [turn("u1", in: "t1", at: 1)])
    transport.set(threads: [archived])
    transport.setRead(cached)
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    transport.set(threads: [archived])
    transport.setRead(cached)
    transport.script(.threadRead, refreshFirst ? [.hold, .hold] : [.hold])
    model.apply(try .threadUpdated(archived))
    let pending = try #require(model.refetchTasks["t1"])
    try await waitUntil("unread refresh in flight") { transport.heldCount(.threadRead) == 1 }

    let opening = Task { await model.openThread(id: "t1") }
    if refreshFirst {
      try await waitUntil("both reads in flight") { transport.heldCount(.threadRead) == 2 }
    } else {
      await opening.value
    }
    let stale = try JSONValue(encoding: cached)
    #expect(transport.release(.threadRead, with: .result(stale)))
    await pending.value
    if refreshFirst {
      #expect(transport.release(.threadRead, with: .result(stale)))
      await opening.value
    }
    #expect(model.threads.first?.readTurnId == "u1")
    #expect(model.detail?.thread.readTurnId == "u1")
    #expect(transport.calls(.threadMarkRead).count == 2)
  }

  @Test func aLocalUnreadChoiceOnAnArchivedReplySurvivesRefocusing() async throws {
    let transport = ScriptedTransport()
    let archived = thread(
      "t1", archived: true, readTurnId: "u1", activity: activity(turn: "u1", status: .terminal))
    transport.set(threads: [archived])
    transport.setRead(read(archived, turns: [turn("u1", in: "t1", at: 1)]))
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.markUnread(id: "t1")
    model.isDetailOnScreen = false
    model.isDetailOnScreen = true
    try await Task.sleep(for: .milliseconds(100))
    #expect(transport.calls(.threadMarkRead).count == 1)
    #expect(model.threads.first?.readTurnId == nil)
    await model.openThread(id: "t1")
    #expect(transport.calls(.threadMarkRead).count == 2)
    #expect(model.threads.first?.readTurnId == "u1")
  }

  @Test func aReplyArrivingWhileTheThreadIsNotOnScreenStaysUnreadUntilItIs() async throws {
    let transport = ScriptedTransport()
    let running = thread("t1", readTurnId: "u0", activity: activity(turn: "u1", status: .running, at: 2))
    transport.set(threads: [running])
    transport.setRead(
      read(running, turns: [turn("u0", in: "t1", at: 1), turn("u1", in: "t1", status: .running, at: 2)]))
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    // Back to the list on the iPhone, or the Mac's window put behind another app: the thread stays
    // loaded, but it is not in front of the owner.
    model.isDetailOnScreen = false

    let done = turn("u1", in: "t1", at: 2)
    var finishedThread = running
    finishedThread.activity = activity(turn: "u1", status: .terminal, at: 2)
    transport.set(threads: [finishedThread])
    transport.setRead(read(finishedThread, turns: [turn("u0", in: "t1", at: 1), done]))
    transport.emit(try finished(done))
    try await waitUntil("refetched") { transport.calls(.threadRead).count >= 2 }
    try await waitUntil("unread") { model.state(of: model.threads[0]) == .finished }
    // Timed on purpose: no mark may follow while off screen; an absence has no event to await.
    try await Task.sleep(for: .milliseconds(100))
    #expect(transport.calls(.threadMarkRead).isEmpty)
    #expect(model.threads[0].readTurnId == "u0")

    // Coming back on screen marks the reply read, once.
    model.isDetailOnScreen = true
    try await waitUntil("marked") { transport.calls(.threadMarkRead).count == 1 }
    #expect(transport.calls(.threadMarkRead).first?["turnId"]?.stringValue == "u1")
    #expect(model.state(of: model.threads[0]) == .quiet)
    model.isDetailOnScreen = false
    model.isDetailOnScreen = true
    // Timed on purpose: a second mark must not follow; an absence has no event to await.
    try await Task.sleep(for: .milliseconds(100))
    #expect(transport.calls(.threadMarkRead).count == 1)
  }

  @Test func openingAThreadThatIsNotOnScreenDoesNotMarkIt() async throws {
    let transport = ScriptedTransport()
    let unread = thread("t1", activity: activity(turn: "u1", status: .terminal, at: 2))
    transport.set(threads: [unread])
    transport.setRead(read(unread, turns: [turn("u1", in: "t1", at: 2)]))
    let model = try await connected(transport, onScreen: false)
    await model.openThread(id: "t1")
    #expect(transport.calls(.threadMarkRead).isEmpty)
    #expect(model.state(of: model.threads[0]) == .finished)

  }

  @Test func aReplyOnAnotherThreadIsNotMarkedRead() async throws {
    let transport = ScriptedTransport()
    let open = thread("t1", readTurnId: "u1", activity: activity(turn: "u1", status: .terminal, at: 2))
    let other = thread("t2", activity: activity(turn: "x1", status: .running, at: 2))
    transport.set(threads: [open, other])
    transport.setRead(read(open, turns: [turn("u1", in: "t1", at: 2)]))
    let done = turn("x1", in: "t2", at: 2)
    var finishedOther = other
    finishedOther.activity = activity(turn: "x1", status: .terminal, at: 2)
    transport.setRead(read(finishedOther, turns: [done]))
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    transport.emit(try finished(done))
    // Wait for the refetch of t2 (it follows the event within the 200 ms window): it is now unread,
    // and still nothing is marked, because t2 is not the open thread.
    try await waitUntil("t2 refetched") {
      transport.calls(.threadRead).contains { $0["threadId"]?.stringValue == "t2" }
    }
    try await waitUntil("t2 unread") { model.state(of: model.threads.first { $0.id == "t2" }!) == .finished }
    // Timed on purpose: no mark may follow for t2; an absence has no event to await.
    try await Task.sleep(for: .milliseconds(100))
    #expect(transport.calls(.threadMarkRead).isEmpty)
  }

  @Test func markUnreadClearsTheMarkerAndOpeningMarksItReadAgain() async throws {
    let transport = ScriptedTransport()
    let seen = thread("t1", readTurnId: "u1", activity: activity(turn: "u1", status: .terminal, at: 2))
    transport.set(threads: [seen])
    transport.setRead(read(seen, turns: [turn("u1", in: "t1", at: 2)]))
    let model = try await connected(transport)
    await model.markUnread(id: "t1")
    let sent = transport.calls(.threadMarkRead)
    #expect(sent.count == 1)
    #expect(sent.first?["threadId"]?.stringValue == "t1")
    #expect(sent.first?["turnId"] == .null || sent.first?["turnId"] == nil)
    #expect(model.threads[0].readTurnId == nil)
    #expect(model.state(of: model.threads[0]) == .finished)

    await model.openThread(id: "t1")
    #expect(transport.calls(.threadMarkRead).count == 2)
    #expect(transport.calls(.threadMarkRead).last?["turnId"]?.stringValue == "u1")
  }

  @Test func reasonLinesFollowTheStateAndTheRequestKind() async throws {
    let transport = ScriptedTransport()
    let waiting = thread(
      "wait", activity: activity(turn: "u1", status: .waitingForUser, pending: 1, approvals: 1))
    let asked = thread("ask", activity: activity(turn: "u2", status: .waitingForUser, pending: 1))
    let replied = thread(
      "replied", activity: activity(turn: "u3", status: .terminal, outcome: .completed, at: 7))
    let failed = thread("failed", activity: activity(turn: "u4", status: .terminal, outcome: .failed, at: 7))
    let stopped = thread(
      "stopped", activity: activity(turn: "u5", status: .terminal, outcome: .cancelled, at: 7))
    let working = thread("working", activity: activity(turn: "u6", status: .running))
    let read1 = thread("read", readTurnId: "u7", activity: activity(turn: "u7", status: .terminal))
    let fresh = thread("fresh", activity: activity())
    let bare = thread("bare")
    transport.set(threads: [waiting, asked, replied, failed, stopped, working, read1, fresh, bare])
    transport.setRead(read(waiting, requests: [request("r1", in: "wait", kind: .commandApproval)]))
    transport.setRead(read(asked, requests: [request("r2", in: "ask", kind: .userQuestion)]))
    let model = try await connected(transport)  // now is ten minutes after `minutes(0)`

    // Without the open thread the list does not know the kind: an approve thread still says approval, a
    // reply thread says input.
    #expect(model.reasonLine(for: waiting) == "Waiting for your approval")
    #expect(model.reasonLine(for: asked) == "Waiting for your input")
    await model.openThread(id: "wait")
    #expect(model.reasonLine(for: waiting) == "Waiting for your approval")
    await model.openThread(id: "ask")
    #expect(model.reasonLine(for: asked) == "Has a question for you")

    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    let ago = formatter.localizedString(for: Timestamp.date(from: minutes(7))!, relativeTo: model.now())
    #expect(ago.contains("3"))
    #expect(model.reasonLine(for: replied) == "Replied \(ago)")
    #expect(model.reasonLine(for: failed) == "Failed \(ago)")
    #expect(model.reasonLine(for: stopped) == "Stopped \(ago)")
    #expect(model.reasonLine(for: working) == "Working")
    #expect(model.reasonLine(for: read1) == "Read")
    let history = try JSONCoding.decoder.decode(
      ThreadActivity.self,
      from: Data(#"{"hasMessagesWithoutTurn":true,"lastActivityAt":"2026-12-17","pendingRequests":0}"#.utf8))
    #expect(model.reasonLine(for: thread("import", activity: history)) == "Read")
    #expect(model.reasonLine(for: fresh) == "No messages yet")
    #expect(model.reasonLine(for: bare) == "No messages yet")
  }

  @Test func aReplyWhoseTimeCannotBeReadKeepsJustTheWord() async throws {
    let transport = ScriptedTransport()
    func odd(_ id: String, _ outcome: TurnOutcome) -> ConversationThread {
      var t = thread(id, activity: activity(turn: "u-\(id)", status: .terminal, outcome: outcome))
      t.activity?.lastActivityAt = "not a time"
      return t
    }
    let replied = odd("a", .completed)
    let failed = odd("b", .failed)
    let stopped = odd("c", .cancelled)
    transport.set(threads: [replied, failed, stopped])
    let model = try await connected(transport)
    #expect(model.reasonLine(for: replied) == "Replied")
    #expect(model.reasonLine(for: failed) == "Failed")
    #expect(model.reasonLine(for: stopped) == "Stopped")
  }

  @Test func everyRequestKindHasAReasonLine() async throws {
    let expected: [RuntimeRequestKind: String] = [
      .commandApproval: "Waiting for your approval", .fileChangeApproval: "Waiting for your approval",
      .toolPermission: "Waiting for your approval", .userQuestion: "Has a question for you",
      .elicitation: "Has a question for you", .unknown: "Waiting for your input",
    ]
    #expect(Set(expected.keys) == Set(RuntimeRequestKind.allCases))
    let transport = ScriptedTransport()
    let threads = expected.keys.map { kind in
      thread("t-\(kind.rawValue)", activity: activity(turn: "u1", status: .waitingForUser, pending: 1))
    }
    transport.set(threads: threads)
    for (kind, _) in expected {
      let id = "t-\(kind.rawValue)"
      transport.setRead(
        read(threads.first { $0.id == id }!, requests: [request("r-\(id)", in: id, kind: kind)]))
    }
    let model = try await connected(transport)
    for (kind, line) in expected {
      let id = "t-\(kind.rawValue)"
      await model.openThread(id: id)
      #expect(model.reasonLine(for: threads.first { $0.id == id }!) == line, "\(kind)")
    }
  }

  @Test func leavingAnUneditedComposerCannotOverwriteANewerPhoneDraft() async throws {
    let transport = ScriptedTransport()
    let first = thread("t1")
    let second = thread("t2")
    transport.set(threads: [first, second])
    transport.setRead(read(first))
    transport.setRead(read(second))
    transport.setDraft(Draft(threadId: first.id, text: "initial"))
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: first.id)
    try #require(model.composerText == "initial")
    // The remote write reached storage, but the UI has not processed its event yet.
    transport.setDraft(Draft(threadId: first.id, text: "from phone"))
    await model.persistDraftNow()
    await model.openThread(id: second.id)
    await model.openNewThread()
    #expect(transport.calls(.draftSave).isEmpty)
    await model.openThread(id: first.id)
    #expect(model.composerText == "from phone")
  }

  @Test func anOldSaveCannotAcknowledgeANewerEditOrResendACleanDraft() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1")
    transport.set(threads: [t])
    transport.setRead(read(t))
    let model = WorkspaceModel(transportProvider: { transport })
    model.draftSaveDelay = .seconds(60)
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: t.id)
    func saved(_ text: String) throws -> ScriptedTransport.Reply {
      .result(try JSONValue(encoding: DraftSave.Result(draft: Draft(threadId: t.id, text: text))))
    }
    transport.script(.draftSave, [.hold, try saved("second")])
    model.composerText = "first"
    let first = Task { await model.persistDraftNow() }
    try await waitUntil("saving the first edit") { transport.heldCount(.draftSave) == 1 }
    model.composerText = "second"
    try #require(transport.release(.draftSave, with: try saved("first")))
    await first.value
    await model.persistDraftNow()
    await model.persistDraftNow()
    #expect(transport.calls(.draftSave).compactMap { $0["text"]?.stringValue } == ["first", "second"])
  }

  @Test func failedDraftWriteSurvivesAThreadEventAndRetriesOnFlush() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1")
    transport.set(threads: [t])
    transport.setRead(read(t))
    let clock = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    let model = WorkspaceModel(transportProvider: { transport })
    model.now = { clock.withLock { $0 } }
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: t.id)
    let saved = DraftSave.Result(draft: Draft(threadId: t.id, text: "local"))
    transport.script(
      .draftSave,
      [
        .failure(WorkspaceError(.endpointUnavailable, "offline")),
        .result(try JSONValue(encoding: saved)),
      ])
    model.composerText = "local"
    await model.persistDraftNow()
    clock.withLock { $0 = $0.addingTimeInterval(3) }
    transport.setDraft(Draft(threadId: t.id, text: "older"))
    let reads = transport.calls(.draftRead).count
    model.apply(try .threadUpdated(t))
    // A thread update alone must not schedule a read over locally unsaved text.
    try await Task.sleep(for: .milliseconds(100))
    #expect(transport.calls(.draftRead).count == reads)
    #expect(model.composerText == "local")
    await model.persistDraftNow()
    #expect(transport.calls(.draftSave).last?["text"] == "local")
  }

  @Test func unsavedEditStaysWithItsThreadUntilTheStoreAcceptsIt() async throws {
    let transport = ScriptedTransport()
    let first = thread("t1")
    let other = thread("t2")
    transport.set(threads: [first, other])
    transport.setRead(read(first))
    transport.setRead(read(other))
    transport.setDraft(Draft(threadId: first.id, text: "stored"))
    let model = WorkspaceModel(transportProvider: { transport })
    model.draftSaveDelay = .seconds(60)
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: first.id)
    transport.script(.draftSave, [.failure(WorkspaceError(.endpointUnavailable, "offline"))])
    model.composerText = "unsaved"
    await model.openThread(id: other.id)
    #expect(model.composerText.isEmpty)
    await model.openThread(id: first.id)
    #expect(model.composerText == "unsaved")
    #expect(transport.calls(.draftSave).count == 1)
    let result = DraftSave.Result(draft: Draft(threadId: first.id, text: "unsaved"))
    transport.script(.draftSave, [.result(try JSONValue(encoding: result))])
    await model.persistDraftNow()
    #expect(transport.calls(.draftSave).last?["text"] == "unsaved")
    transport.setDraft(Draft(threadId: first.id, text: "newer"))
    await model.openThread(id: other.id)
    await model.openThread(id: first.id)
    #expect(model.composerText == "newer")
  }

  @Test func snapshotRecoversAMissedDraftChangeWithoutEchoingIt() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1")
    transport.set(threads: [t])
    transport.setRead(read(t))
    transport.setDraft(Draft(threadId: t.id, text: "before disconnect"))
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: t.id)
    // No thread.updated will be replayed for a change covered by the new snapshot cursor.
    transport.setDraft(Draft(threadId: t.id, text: "while away"))
    try await model.refreshSnapshot()
    try await waitUntil("composer catches up after the snapshot") {
      model.composerText == "while away"
    }
    await model.persistDraftNow()
    #expect(transport.calls(.draftSave).isEmpty)
  }

  /// A model on a test clock, with thread `t1` open unless a test opens it, for the orders a remote draft can
  /// arrive in.
  private func openDraft(
    _ transport: ScriptedTransport, _ clock: TestClock, others: [ConversationThread] = [], open: Bool = true
  ) async throws -> WorkspaceModel {
    let t = thread("t1")
    transport.set(threads: [t] + others)
    for each in [t] + others { transport.setRead(read(each)) }
    let model = WorkspaceModel(transportProvider: { transport })
    model.clock = clock
    model.now = { clock.date }
    model.draftSaveDelay = .seconds(600)
    model.connect()
    try #require(await model.settledLink() == .ready)
    if open { await model.openThread(id: "t1") }
    return model
  }

  private func reply(_ text: String, in id: String = "t1") throws -> ScriptedTransport.Reply {
    .result(try JSONValue(encoding: DraftSave.Result(draft: Draft(threadId: id, text: text))))
  }

  /// The local edit "local" is saved, then "remote" arrives from another device: the read waits.
  private func remoteDraftWaits(
    _ transport: ScriptedTransport, _ clock: TestClock, _ model: WorkspaceModel
  ) async throws {
    transport.script(.draftSave, [try reply("local")])
    model.composerText = "local"
    await model.persistDraftNow()
    transport.setDraft(Draft(threadId: "t1", text: "remote"))
    transport.emit(try .threadUpdated(thread("t1")))
    try await waitUntil("the read waits for the idle time") { clock.sleepingCount == 1 }
    #expect(model.composerText == "local")
  }

  @Test func singleRemoteDraftChangeDuringIdleWindowIsNotLost() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock)
    let reads = transport.calls(.draftRead).count
    try await remoteDraftWaits(transport, clock, model)
    clock.advance(by: .milliseconds(1999))
    #expect(clock.sleepingCount == 1)
    #expect(transport.calls(.draftRead).count == reads)
    clock.advance(by: .milliseconds(1))
    await model.remoteDraftTask?.value
    #expect(model.composerText == "remote")
    #expect(transport.calls(.draftSave).count == 1)
    #expect(model.draftSaveTask == nil)
  }

  @Test func aSaveAnsweredAfterTheIdleTimeStillBringsTheRemoteDraft() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock)
    transport.script(.draftSave, [.hold])
    model.composerText = "local"
    let save = Task { await model.persistDraftNow() }
    try await waitUntil("the save is out") { transport.heldCount(.draftSave) == 1 }
    // The store took the save and then the other device's newer text; only the save's answer is late.
    transport.setDraft(Draft(threadId: "t1", text: "remote"))
    model.apply(try .threadUpdated(thread("t1")))
    try await waitUntil("the read waits for the idle time") { clock.sleepingCount == 1 }
    clock.advance(by: .seconds(2))
    await model.remoteDraftTask?.value
    #expect(model.composerText == "local")
    try #require(transport.release(.draftSave, with: try reply("local")))
    await save.value
    await model.remoteDraftTask?.value
    #expect(model.composerText == "remote")
    #expect(transport.calls(.draftSave).count == 1)
  }

  @Test func leavingForAnotherPaneAndBackKeepsTheRemoteDraftComing() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock)
    try await remoteDraftWaits(transport, clock, model)
    await model.openNewThread()
    await model.openThread(id: "t1")
    clock.advance(by: .seconds(2))
    await model.remoteDraftTask?.value
    #expect(model.composerText == "remote")
  }

  @Test func theEnvironmentFormKeepsTheRemoteDraftComing() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock)
    try await remoteDraftWaits(transport, clock, model)
    model.openEnvironmentForm(id: "p1")
    clock.advance(by: .seconds(2))
    await model.remoteDraftTask?.value
    model.closeEnvironmentForm()
    #expect(model.composerText == "remote")
  }

  @Test func aRemoteDraftThatLandsWhileTheThreadOpensIsShown() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock, others: [thread("t2")])
    await model.openThread(id: "t2")
    transport.script(.draftRead, [.hold])
    let open = Task { await model.openThread(id: "t1") }
    try await waitUntil("the draft's read is out") { transport.heldCount(.draftRead) == 1 }
    transport.setDraft(Draft(threadId: "t1", text: "remote"))
    model.apply(try .threadUpdated(thread("t1")))
    try #require(transport.release(.draftRead, with: try reply("older")))
    await open.value
    await model.remoteDraftTask?.value
    #expect(model.composerText == "remote")
  }

  @Test func aReadFromBeforeAnotherThreadOpenedNeverReplacesItsDraft() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock, others: [thread("t2")])
    transport.script(.draftRead, [.hold])
    model.apply(try .threadUpdated(thread("t1")))
    try await waitUntil("the draft's read is out") { transport.heldCount(.draftRead) == 1 }
    let late = model.remoteDraftTask
    transport.setDraft(Draft(threadId: "t1", text: "remote"))
    await model.openThread(id: "t2")
    #expect(model.composerText.isEmpty)
    await model.openThread(id: "t1")
    #expect(model.composerText == "remote")
    try #require(transport.release(.draftRead, with: try reply("older")))
    await late?.value
    #expect(model.composerText == "remote")
  }

  @Test func aSnapshotTakenOnTheNewThreadPageBringsTheRemoteDraft() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock)
    await model.openNewThread()
    // The link had a gap: the snapshot's cursor covers the change, and no event comes for it.
    transport.setDraft(Draft(threadId: "t1", text: "remote"))
    try await model.refreshSnapshot()
    await model.openThread(id: "t1")
    await model.remoteDraftTask?.value
    #expect(model.composerText == "remote")
  }

  @Test func aSnapshotTakenWhileTheFirstThreadOpensBringsTheRemoteDraft() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock, open: false)
    transport.script(.draftRead, [.hold])
    let open = Task { await model.openThread(id: "t1") }
    try await waitUntil("the draft's read is out") { transport.heldCount(.draftRead) == 1 }
    transport.setDraft(Draft(threadId: "t1", text: "remote"))
    try await model.refreshSnapshot()
    try #require(transport.release(.draftRead, with: try reply("older")))
    await open.value
    await model.remoteDraftTask?.value
    #expect(model.composerText == "remote")
  }

  @Test func aSnapshotTakenWhileAnotherThreadOpensBringsItsRemoteDraft() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock, others: [thread("t2")])
    transport.script(.draftRead, [.hold])
    let open = Task { await model.openThread(id: "t2") }
    try await waitUntil("the draft's read is out") { transport.heldCount(.draftRead) == 1 }
    transport.setDraft(Draft(threadId: "t2", text: "remote"))
    // The snapshot loads the thread too, and that load ends first.
    try await model.refreshSnapshot()
    try #require(transport.release(.draftRead, with: try reply("older", in: "t2")))
    await open.value
    await model.remoteDraftTask?.value
    #expect(model.composerText == "remote")
  }

  @Test func aSecondLoadOfTheThreadNeverReplacesTextSavedSince() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock, others: [thread("t2")])
    transport.script(.draftRead, [.hold, .hold])
    let first = Task { await model.openThread(id: "t2") }
    try await waitUntil("the first read is out") { transport.heldCount(.draftRead) == 1 }
    let second = Task { await model.openThread(id: "t2") }
    try await waitUntil("the second read is out") { transport.heldCount(.draftRead) == 2 }
    try #require(transport.release(.draftRead, with: try reply("older", in: "t2")))
    await first.value
    transport.script(.draftSave, [try reply("typed", in: "t2")])
    model.composerText = "typed"
    await model.persistDraftNow()
    transport.setDraft(Draft(threadId: "t2", text: "typed"))
    try #require(transport.release(.draftRead, with: try reply("older", in: "t2")))
    await second.value
    #expect(model.composerText == "typed")
    clock.advance(by: .seconds(2))
    await model.remoteDraftTask?.value
    #expect(model.composerText == "typed")
  }

  @Test func aDraftReadThatFailsWhileTheThreadOpensIsMadeAgain() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock, others: [thread("t2")])
    await model.openThread(id: "t2")
    transport.setDraft(Draft(threadId: "t1", text: "stored"))
    let failure = ScriptedTransport.Reply.failure(WorkspaceError(.endpointUnavailable, "offline"))
    // The open's read fails and so does the one after it; opening the thread again makes another.
    transport.script(.draftRead, [failure, failure])
    await model.openThread(id: "t1")
    await model.remoteDraftTask?.value
    #expect(model.composerText.isEmpty)
    await model.openThread(id: "t1")
    await model.remoteDraftTask?.value
    #expect(model.composerText == "stored")
    #expect(transport.calls(.draftSave).isEmpty)
  }

  @Test func textTypedAfterAFailedDraftReadIsNeverReplaced() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock, others: [thread("t2")])
    await model.openThread(id: "t2")
    transport.setDraft(Draft(threadId: "t1", text: "stored"))
    transport.script(
      .draftRead, [.failure(WorkspaceError(.endpointUnavailable, "offline")), .hold])
    await model.openThread(id: "t1")
    try await waitUntil("the read is made again") { transport.heldCount(.draftRead) == 1 }
    let late = model.remoteDraftTask
    model.composerText = "typed"
    try #require(transport.release(.draftRead, with: try reply("stored")))
    await late?.value
    #expect(model.composerText == "typed")
    // Still unsaved: neither opening the thread again nor an event replaces it.
    await model.openThread(id: "t1")
    model.apply(try .threadUpdated(thread("t1")))
    clock.advance(by: .seconds(2))
    await model.remoteDraftTask?.value
    #expect(model.composerText == "typed")
    transport.script(.draftSave, [try reply("typed")])
    transport.setDraft(Draft(threadId: "t1", text: "typed"))
    await model.persistDraftNow()
    await model.remoteDraftTask?.value
    #expect(model.composerText == "typed")
    #expect(transport.calls(.draftSave).compactMap { $0["text"]?.stringValue } == ["typed"])
  }

  @Test func aThreadReopenedOverAnUnansweredSaveStillGetsTheRemoteDraft() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await openDraft(transport, clock, others: [thread("t2")])
    // The first save's answer is late; leaving saves once more, and that one fails.
    transport.script(.draftSave, [.hold, .failure(WorkspaceError(.endpointUnavailable, "offline"))])
    model.composerText = "local"
    let save = Task { await model.persistDraftNow() }
    try await waitUntil("the save is out") { transport.heldCount(.draftSave) == 1 }
    await model.openThread(id: "t2")
    transport.setDraft(Draft(threadId: "t1", text: "remote"))
    model.apply(try .threadUpdated(thread("t1")))
    await model.openThread(id: "t1")
    clock.advance(by: .seconds(2))
    await model.remoteDraftTask?.value
    #expect(model.composerText == "local")
    try #require(transport.release(.draftSave, with: try reply("local")))
    await save.value
    await model.remoteDraftTask?.value
    #expect(model.composerText == "remote")
  }

  @Test func typingWhileARemoteDraftReadIsInFlightKeepsTheNewText() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1")
    transport.set(threads: [t])
    transport.setRead(read(t))
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: "t1")
    transport.script(.draftRead, [.hold])
    transport.emit(try .threadUpdated(t))
    try await waitUntil("draft read started") { transport.heldCount(.draftRead) == 1 }
    let saved = DraftSave.Result(draft: Draft(threadId: "t1", text: "still typing"))
    transport.script(.draftSave, [.result(try JSONValue(encoding: saved))])
    model.composerText = "still typing"
    let old = DraftRead.Result(draft: Draft(threadId: "t1", text: "earlier edit"))
    try #require(transport.release(.draftRead, with: .result(try JSONValue(encoding: old))))
    await model.draftSaveTask?.value
    #expect(model.composerText == "still typing")
    #expect(transport.calls(.draftSave).last?["text"] == "still typing")
  }

  @Test func remoteDraftReloadsOnlyWhenIdle() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1")
    transport.set(threads: [t])
    transport.setRead(read(t))
    let clock = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    let model = WorkspaceModel(transportProvider: { transport })
    model.draftSaveDelay = .seconds(30)
    model.now = { clock.withLock { $0 } }
    model.connect()
    let link = await model.settledLink()
    try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
    transport.setDraft(Draft(threadId: "t1", text: ""))
    await model.openThread(id: "t1")
    #expect(model.composerText == "")

    // Typing happened half a second ago: a draft arriving from elsewhere does not replace it.
    model.composerText = "typing here"
    let saved = DraftSave.Result(draft: Draft(threadId: "t1", text: "typing here"))
    transport.script(.draftSave, [.result(try JSONValue(encoding: saved))])
    await model.persistDraftNow()
    clock.withLock { $0 = $0.addingTimeInterval(0.5) }
    transport.setDraft(Draft(threadId: "t1", text: "from the phone"))
    transport.emit(try .threadUpdated(t))
    var renamed = t
    renamed.title = "after"
    transport.emit(try .threadUpdated(renamed))  // events are ordered, so the one before has been applied
    try await waitUntil("later event applied") { model.threads.first?.title == "after" }
    // Timed on purpose: the draft must not be replaced; an absence has no event to await.
    try await Task.sleep(for: .milliseconds(50))
    #expect(model.composerText == "typing here")

    // Two seconds after the last keystroke the same event replaces it, and that does not save it back.
    clock.withLock { $0 = $0.addingTimeInterval(2) }
    let saves = transport.calls(.draftSave).count
    transport.emit(try .threadUpdated(renamed))
    try await waitUntil("replaced") { model.composerText == "from the phone" }
    // Timed on purpose: no save may follow; an absence has no event to await.
    try await Task.sleep(for: .milliseconds(50))
    #expect(transport.calls(.draftSave).count == saves)
  }

  private func backgroundTask(_ id: String, in threadId: String, at minute: Int) -> BackgroundTask {
    BackgroundTask(
      id: id, threadId: threadId, runtime: "claude", nativeId: "n-\(id)", startedAt: minutes(minute))
  }

  @Test func threadDetailTakesItsTasksFromTheRead() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1")
    transport.set(threads: [t])
    var result = read(t)
    result.backgroundTasks = [backgroundTask("b", in: "t1", at: 2), backgroundTask("a", in: "t1", at: 1)]
    transport.setRead(result)
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    #expect(model.detail?.backgroundTasks.map(\.id) == ["a", "b"])
  }

  @Test func aChangedTaskIsUpsertedAndARemovedOneDropped() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1")
    transport.set(threads: [t, thread("t2")])
    transport.setRead(read(t))
    let model = try await connected(transport)
    // Each event also schedules a re-read, whose rows (none here) replace the held ones: held off, so
    // only the events' patches are seen.
    model.refetchDelay = .seconds(60)
    await model.openThread(id: "t1")
    #expect(model.detail?.backgroundTasks == [])

    transport.emit(try .backgroundTaskChanged(backgroundTask("a", in: "t1", at: 1), connectionId: "c1"))
    transport.emit(try .backgroundTaskChanged(backgroundTask("b", in: "t2", at: 1), connectionId: "c1"))
    var ended = backgroundTask("a", in: "t1", at: 1)
    ended.status = "completed"
    transport.emit(try .backgroundTaskChanged(ended, connectionId: "c1"))
    transport.emit(try .backgroundTaskChanged(backgroundTask("c", in: "t1", at: 0), connectionId: "c1"))
    try await waitUntil("tasks upserted") { model.detail?.backgroundTasks.count == 2 }
    #expect(model.detail?.backgroundTasks.map(\.id) == ["c", "a"])
    #expect(model.detail?.backgroundTasks.last?.status == "completed")

    transport.emit(.backgroundTaskRemoved(id: "b", threadId: "t2", connectionId: "c1"))
    transport.emit(.backgroundTaskRemoved(id: "a", threadId: "t1", connectionId: "c1"))
    try await waitUntil("task dropped") { model.detail?.backgroundTasks.count == 1 }
    #expect(model.detail?.backgroundTasks.map(\.id) == ["c"])
  }

  @Test func aBurstOfDeltasSendsNoReadAndTurnEventsCoalesce() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1", activity: activity(turn: "u1", status: .running, at: 2))
    transport.set(threads: [t])
    transport.setRead(read(t, turns: [turn("u1", in: "t1", status: .running, at: 2)]))
    let model = try await connected(transport)
    // The model reads the 56 events on its own task; a slow runner can take longer than the
    // default 200 ms window to get through them, which would rightly start a second window.
    model.refetchDelay = .seconds(1)
    await model.openThread(id: "t1")
    let baseline = transport.calls(.threadRead).count

    for _ in 0..<50 { transport.emit(delta("t1")) }
    transport.emit(
      AdapterEvent(
        kind: .runtimeRequestOpened, connectionId: "c1", threadId: "t1",
        payload: ["runtimeRequest": try JSONValue(encoding: request("r1", in: "t1", kind: .commandApproval))])
    )
    for _ in 0..<5 {
      transport.emit(
        AdapterEvent(
          kind: .turnStateChanged, connectionId: "c1", threadId: "t1", turnId: "u1",
          payload: ["turn": try JSONValue(encoding: turn("u1", in: "t1", status: .running, at: 2))]))
    }
    try await waitUntil("one refetch") { transport.calls(.threadRead).count == baseline + 1 }
    // Timed on purpose: no second refetch may follow; an absence has no event to await.
    try await Task.sleep(for: .milliseconds(400))
    #expect(transport.calls(.threadRead).count == baseline + 1)
  }

  @Test func deltasAloneNeverRefetch() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1", activity: activity(turn: "u1", status: .running, at: 2))
    transport.set(threads: [t])
    transport.setRead(read(t, turns: [turn("u1", in: "t1", status: .running, at: 2)]))
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    let baseline = transport.calls(.threadRead).count
    for _ in 0..<20 { transport.emit(delta("t1")) }
    // Timed on purpose: no refetch may follow; an absence has no event to await.
    try await Task.sleep(for: .milliseconds(500))
    #expect(transport.calls(.threadRead).count == baseline)
  }

  @Test func aTurnEventRefreshesTheRowsActivity() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1", readTurnId: "u0", activity: activity(turn: "u0", status: .terminal, at: 1))
    transport.set(threads: [t])
    let model = try await connected(transport)
    #expect(model.state(of: model.threads[0]) == .quiet)

    var waiting = t
    waiting.activity = activity(turn: "u1", status: .waitingForUser, pending: 1, approvals: 1, at: 3)
    transport.setRead(read(waiting, turns: [turn("u1", in: "t1", status: .waitingForUser, at: 3)]))
    transport.emit(
      AdapterEvent(
        kind: .runtimeRequestOpened, connectionId: "c1", threadId: "t1",
        payload: ["runtimeRequest": try JSONValue(encoding: request("r1", in: "t1", kind: .toolPermission))]))
    try await waitUntil("approve") { model.state(of: model.threads[0]) == .approve }
  }

  @Test func aThreadUpdatedEventKeepsTheActivityItsPayloadLacks() async throws {
    let transport = ScriptedTransport()
    let t = thread("t1", activity: activity(pending: 1, at: 2))
    transport.set(threads: [t])
    let model = try await connected(transport)
    var renamed = t
    renamed.title = "new"
    renamed.activity = nil
    transport.emit(try .threadUpdated(renamed))
    try await waitUntil("renamed") { model.threads.first?.title == "new" }
    #expect(model.threads.first?.activity?.pendingRequests == 1)
    #expect(model.state(of: model.threads[0]) == .reply)
  }

  @Test func environmentCommandsSendTheirParamsAndTheListFollowsEnvironmentChanged() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [], environments: [environment("pa", "Alpha")])
    let model = try await connected(transport)
    #expect(model.environments.map(\.id) == ["pa"])

    let alpha = try #require(model.environments.first)
    _ = await model.editEnvironment(alpha, name: "Renamed")
    #expect(transport.calls(.environmentRename).first?["environmentId"]?.stringValue == "pa")
    #expect(transport.calls(.environmentRename).first?["name"]?.stringValue == "Renamed")
    #expect(model.environments.first?.name == "Renamed")

    // A folder change is one update, the name left alone when it did not change.
    let renamed = try #require(model.environments.first)
    _ = await model.editEnvironment(renamed, name: renamed.name, addFolders: ["/Users/brian/y"])
    let update = try #require(transport.calls(.environmentUpdate).first)
    #expect(update["environmentId"]?.stringValue == "pa")
    #expect(update["addFolders"]?.arrayValue?.compactMap(\.stringValue) == ["/Users/brian/y"])
    #expect(update["name"] == nil || update["name"] == .null)

    // The form open on it closes when it is deleted.
    model.openEnvironmentForm(id: "pa")
    #expect(await model.deleteEnvironment(id: "pa") == nil)
    #expect(transport.calls(.environmentDelete).first?["environmentId"]?.stringValue == "pa")
    #expect(model.environments.isEmpty)
    #expect(model.editingEnvironmentId == nil)

    // An event from elsewhere (the other device renamed one) refetches the list.
    transport.set(environments: [environment("p-new", "Elsewhere")])
    transport.emit(.environmentChanged(environmentId: "p-new"))
    try await waitUntil("refetched") { model.environments.first?.name == "Elsewhere" }
  }

  @Test func theEnvironmentFormClosesForAThreadTheComposerOrItsEnvironmentGoing() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [thread("t1", environment: "pa")], environments: [environment("pa", "Alpha")])
    let model = try await connected(transport)
    model.openEnvironmentForm(id: "pa")
    #expect(model.editingEnvironmentId == "pa")
    await model.openThread(id: "t1")
    #expect(model.editingEnvironmentId == nil)

    // Done shows what was under it: the selection is untouched.
    let selected = model.selectedThreadId
    model.openEnvironmentForm(id: "pa")
    model.closeEnvironmentForm()
    #expect(model.editingEnvironmentId == nil && model.selectedThreadId == selected)

    model.openEnvironmentForm(id: "pa")
    await model.openNewThread()
    #expect(model.editingEnvironmentId == nil)

    // Deleted elsewhere (the phone, or emptied by a move): the list's refetch closes it.
    model.openEnvironmentForm(id: "pa")
    transport.set(environments: [])
    transport.emit(.environmentChanged(environmentId: "pa"))
    try await waitUntil("closed") { model.editingEnvironmentId == nil }
  }

  @Test func aRefusedEnvironmentCommandSurfacesTheReason() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [], environments: [])
    let model = try await connected(transport)
    let result = await model.editEnvironment(environment("missing", "Old"), name: "x")
    guard case .failure(let error) = result else {
      Issue.record("expected a failure")
      return
    }
    #expect(error.message.contains("no environment missing"))
    // The caller shows it; the model's banner is left alone.
    #expect(model.lastError == nil)
  }

  // MARK: Arrivals

  @Test func aFilterChangeTracesNothing() async throws {
    let transport = ScriptedTransport()
    transport.set(
      threads: [
        thread("a", environment: "pa", activity: activity(turn: "u1", status: .terminal, at: 2)),
        thread("b", environment: "pb", activity: activity(pending: 1, at: 3)),
        thread("c", environment: "pa", activity: activity(turn: "u2", status: .running, at: 1)),
      ],
      environments: [environment("pa", "Alpha"), environment("pb", "Beta")])
    let model = try await connected(transport)
    #expect(model.threads.allSatisfy { model.arrival(for: $0) == nil })

    // The list empties under the filter and comes back without it: no arrival.
    model.connectionFilter = "elsewhere"
    #expect(model.orderedThreads.isEmpty)
    model.connectionFilter = nil
    #expect(model.threads.allSatisfy { model.arrival(for: $0) == nil })

    // The list under the new filter is the baseline: a thread finishing after it still arrives.
    var done = model.threads.first { $0.id == "c" }!
    done.activity = activity(turn: "u2", status: .terminal, at: 4)
    transport.emit(try .threadUpdated(done))
    try await waitUntil("finished") {
      model.threads.contains { $0.id == "c" && model.state(of: $0) == .finished }
    }
    #expect(model.arrival(for: done)?.laps == true)
  }

  @Test func aThreadFinishingWhileTheListShowsArrives() async throws {
    let transport = ScriptedTransport()
    let running = thread("t1", activity: activity(turn: "u1", status: .running, at: 2))
    transport.set(threads: [running, thread("t2", activity: activity(turn: "u0", status: .terminal, at: 1))])
    let now = Date(timeIntervalSince1970: 1_793_000_000 + 600)
    let model = try await connected(transport, now: now)
    // On the first load a finished thread is already there: it did not arrive.
    #expect(model.threads.allSatisfy { model.arrival(for: $0) == nil })

    var done = running
    done.activity = activity(turn: "u1", status: .terminal, at: 3)
    transport.emit(try .threadUpdated(done))
    try await waitUntil("finished") { model.state(of: model.threads.first { $0.id == "t1" }!) == .finished }
    #expect(model.arrival(for: done) == Arrival(threadId: "t1", at: now, laps: true))
    #expect(model.arrival(for: model.threads.first { $0.id == "t2" }!) == nil)

    // Ten seconds on, it is over.
    model.now = { now.addingTimeInterval(10) }
    #expect(model.arrival(for: done) == nil)
  }

  @Test func theListRebuiltAfterSignInTracesNothing() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [thread("t1", activity: activity(turn: "u1", status: .running, at: 2))])
    let model = try await connected(transport)

    // Signed out and in again: every thread of the new list is new, and none of them arrived.
    model.forgetWorkspace()
    transport.set(threads: [
      thread("t1", activity: activity(turn: "u1", status: .terminal, at: 3)),
      thread("t2", activity: activity(pending: 1, approvals: 1, at: 3)),
    ])
    try await model.refreshSnapshot()
    #expect(model.threads.count == 2)
    #expect(model.threads.allSatisfy { model.arrival(for: $0) == nil })
  }

  /// A connected model whose "live" thread has just arrived (running → finished), so each test can
  /// check that the owner's own action leaves that trace alone.
  private func modelWithALiveTrace(
    _ transport: ScriptedTransport, others: [ConversationThread], environments: [WorkEnvironment] = []
  ) async throws -> WorkspaceModel {
    let running = thread("live", activity: activity(turn: "l1", status: .running, at: 2))
    transport.set(threads: [running] + others, environments: environments)
    let model = try await connected(transport)
    var done = running
    done.activity = activity(turn: "l1", status: .terminal, at: 3)
    transport.emit(try .threadUpdated(done))
    try await waitUntil("live arrived") { model.threads.contains { $0.id == "live" && liveArrival(model) } }
    return model
  }

  @Test func aNewArrangementOrShowArchivedRebasesTheArrivals() async throws {
    let transport = ScriptedTransport()
    let model = try await modelWithALiveTrace(transport, others: [])
    // Another list, not a changed one: the live trace ends, as on a filter change.
    transport.emit(try .viewSettingsChanged(ViewSettings(arrangement: .byEnvironment)))
    try await waitUntil("rearranged") { model.viewSettings.arrangement == .byEnvironment }
    #expect(!liveArrival(model))

    let other = ScriptedTransport()
    let shown = try await modelWithALiveTrace(other, others: [])
    other.script(.viewSettingsSet, [.result(try JSONValue(encoding: ViewSettings(showArchived: true)))])
    await shown.setShowArchived(true)
    #expect(!liveArrival(shown))

    // Settings that change neither (another device's older build set a `quietThreads`, which nothing here
    // reads) change no list: the trace goes on.
    let third = ScriptedTransport()
    let same = try await modelWithALiveTrace(third, others: [])
    third.emit(
      AdapterEvent(
        kind: .viewSettingsChanged, connectionId: "",
        payload: [
          "settings": ["arrangement": "needsYouFirst", "quietThreads": "hidden", "showArchived": false]
        ]))
    // Events are applied in order: once this one shows, the settings were taken in.
    var renamed = try #require(same.threads.first { $0.id == "live" })
    renamed.title = "Renamed"
    third.emit(try .threadUpdated(renamed))
    try await waitUntil("the event after it") { same.threads.contains { $0.title == "Renamed" } }
    #expect(same.viewSettings == ViewSettings())
    #expect(liveArrival(same))
  }

  @Test func aWorkingThreadThatStartsNeedingYouArrivesAsACard() async throws {
    let transport = ScriptedTransport()
    let running = thread("w", activity: activity(turn: "u1", status: .running, at: 2))
    let quiet = thread("q", readTurnId: "u2", activity: activity(turn: "u2", status: .terminal, at: 1))
    transport.set(threads: [running, quiet])
    let model = try await connected(transport)
    func ids() -> [String] { model.sidebarLayout(filter: nil, collapsed: []).items.map(\.id) }
    #expect(ids() == ["row-w", "gap-quiet", "row-q"])
    #expect(model.threads.allSatisfy { model.arrival(for: $0) == nil })

    // The working thread asks for an approval: it is a card at once, and it arrived.
    var asks = running
    asks.activity = activity(pending: 1, approvals: 1, at: 3)
    transport.emit(try .threadUpdated(asks))
    try await waitUntil("asks") { model.threads.contains { $0.id == "w" && model.state(of: $0) == .approve } }
    #expect(ids() == ["card-w", "gap-cards", "gap-quiet", "row-q"])
    #expect(model.arrival(for: asks)?.laps == true)
  }

  // MARK: The selected thread holds its place (C6)

  /// "a" asks for an approval, "t1" and "f" are finished and unread, "q" is quiet; "t1" opens with its
  /// reply on screen, so opening it marks it read.
  private func modelWithAFinishedThread(
    _ transport: ScriptedTransport, environment: String? = nil, environments: [WorkEnvironment] = []
  ) async throws -> WorkspaceModel {
    let finishedThread = thread(
      "t1", environment: environment, activity: activity(turn: "u1", status: .terminal, at: 4))
    transport.set(
      threads: [
        thread("a", environment: environment, activity: activity(pending: 1, approvals: 1, at: 5)),
        finishedThread,
        thread("f", environment: environment, activity: activity(turn: "uf", status: .terminal, at: 3)),
        thread(
          "q", environment: environment, readTurnId: "uq",
          activity: activity(turn: "uq", status: .terminal, at: 9)),
      ],
      environments: environments)
    transport.setRead(read(finishedThread, turns: [turn("u1", in: "t1", at: 4)]))
    transport.setRead(read(thread("f"), turns: [turn("uf", in: "f", at: 3)]))
    transport.setRead(read(thread("q", readTurnId: "uq"), turns: [turn("uq", in: "q", at: 9)]))
    return try await connected(transport)
  }

  /// The threads the list draws first, in its order: the cards, then the rows ranked approve, reply,
  /// failed or finished.
  private func topList(_ model: WorkspaceModel) -> [String] {
    model.sidebarLayout(filter: nil, collapsed: []).items.compactMap { item in
      switch item {
      case .card(let thread, _): thread.id
      case .row(let thread, let rank) where rank.isTopList: thread.id
      default: nil
      }
    }
  }

  /// The working and quiet rows under them.
  private func lowerList(_ model: WorkspaceModel) -> [String] {
    model.sidebarLayout(filter: nil, collapsed: []).items.compactMap { item in
      if case .row(let thread, let rank) = item, !rank.isTopList { thread.id } else { nil }
    }
  }

  @Test func aFinishedThreadOpenedAndReadKeepsItsSlotUntilTheSelectionMoves() async throws {
    let transport = ScriptedTransport()
    let model = try await modelWithAFinishedThread(transport)
    #expect(topList(model) == ["a", "t1", "f"])
    let badge = model.threads.filter(Attention.countsTowardBadge).map(\.id)
    #expect(badge == ["a", "t1", "f"])

    await model.openThread(id: "t1")
    let t1 = try #require(model.threads.first { $0.id == "t1" })
    #expect(t1.readTurnId == "u1")
    // Its state is the real one (quiet, so no mark and a quiet title) and the badge no longer counts it,
    // but it keeps its slot in the top list.
    #expect(model.state(of: t1) == .quiet)
    #expect(Attention.state(of: t1) == .quiet)
    #expect(model.threads.filter(Attention.countsTowardBadge).map(\.id) == ["a", "f"])
    #expect(topList(model) == ["a", "t1", "f"])

    // Another thread selected: the hold is released and "t1" takes its real place, without tracing
    // itself or any row that shifted.
    await model.openThread(id: "q")
    #expect(topList(model) == ["a", "f"])
    #expect(lowerList(model) == ["q", "t1"])
    #expect(model.threads.allSatisfy { model.arrival(for: $0) == nil })
  }

  /// The hold lasts while the selected thread's detail column shows. On a compact phone, going back to
  /// the list releases it (the thread takes its real place, nothing traces), and showing the detail
  /// again starts a fresh hold from the thread's state now, not the old one.
  @Test func onACompactPhoneGoingBackToTheListReleasesTheHold() async throws {
    let transport = ScriptedTransport()
    let model = try await modelWithAFinishedThread(transport)
    await model.openThread(id: "t1")
    #expect(model.state(of: try #require(model.threads.first { $0.id == "t1" })) == .quiet)
    #expect(topList(model) == ["a", "t1", "f"])

    // Back to the list: the detail column and the detail leave the screen; "t1" stays selected.
    model.isDetailColumnShown = false
    model.isDetailOnScreen = false
    #expect(model.selectedThreadId == "t1")
    #expect(topList(model) == ["a", "f"])
    #expect(lowerList(model) == ["q", "t1"])
    #expect(model.threads.allSatisfy { model.arrival(for: $0) == nil })

    // Reopened: a fresh hold from its state now (quiet), not the finished one it had.
    model.isDetailColumnShown = true
    model.isDetailOnScreen = true
    await model.openThread(id: "t1")
    #expect(topList(model) == ["a", "f"])
  }

  /// On the Mac the detail column always shows: the window losing focus (the detail no longer in front
  /// of the owner) keeps the hold.
  @Test func anInactiveMacWindowKeepsTheHold() async throws {
    let transport = ScriptedTransport()
    let model = try await modelWithAFinishedThread(transport)
    await model.openThread(id: "t1")
    model.isDetailOnScreen = false
    #expect(topList(model) == ["a", "t1", "f"])
    model.isDetailOnScreen = true
    #expect(topList(model) == ["a", "t1", "f"])
  }

  @Test func everyWayTheSelectionGoesReleasesTheHold() async throws {
    let transport = ScriptedTransport()
    let model = try await modelWithAFinishedThread(transport)
    await model.openThread(id: "t1")
    #expect(topList(model) == ["a", "t1", "f"])
    // The new-thread composer selects nothing.
    await model.openNewThread()
    #expect(topList(model) == ["a", "f"])

    // Selecting it again starts a new hold from its state now (quiet): nothing to hold.
    model.selectedThreadId = "t1"
    #expect(topList(model) == ["a", "f"])

    // A row selects before it opens (`openFromSidebar`); the open that follows keeps the same hold.
    model.selectedThreadId = "f"
    await model.openThread(id: "f")
    #expect(model.state(of: try #require(model.threads.first { $0.id == "f" })) == .quiet)
    #expect(topList(model) == ["a", "f"])
    // Archiving the selected thread drops its hold: it is no longer in the live list.
    var archived = try #require(model.threads.first { $0.id == "f" })
    archived.archived = true
    transport.emit(try .threadUpdated(archived))
    try await waitUntil("archived") { model.threads.contains { $0.id == "f" && $0.archived } }
    #expect(topList(model) == ["a"])
    archived.archived = false
    transport.emit(try .threadUpdated(archived))
    try await waitUntil("unarchived") { model.threads.contains { $0.id == "f" && !$0.archived } }
    // Back in the live list while still selected, it starts a new hold from its state now: quiet.
    #expect(topList(model) == ["a"])
    // Signing out drops it with everything else.
    model.forgetWorkspace()
    #expect(model.selectedThreadId == nil)
    #expect(model.threads.isEmpty)
  }

  @Test func aHeldThreadThatAsksAgainMovesUpWithinTheTopList() async throws {
    let transport = ScriptedTransport()
    let model = try await modelWithAFinishedThread(transport)
    await model.openThread(id: "t1")
    #expect(topList(model) == ["a", "t1", "f"])

    // A new approval on the held (now read) thread: approve, newer than "a", so it leads.
    var asks = try #require(model.threads.first { $0.id == "t1" })
    asks.activity = activity(turn: "u1", status: .terminal, pending: 1, approvals: 1, at: 6)
    transport.emit(try .threadUpdated(asks))
    try await waitUntil("asks") {
      model.threads.contains { $0.id == "t1" && model.state(of: $0) == .approve }
    }
    #expect(topList(model) == ["t1", "a", "f"])

    // The approval answered, it is quiet again and no longer a card; the hold is now approve, so it leads
    // the rows under the cards.
    var answered = asks
    answered.activity = activity(turn: "u1", status: .terminal, at: 7)
    transport.emit(try .threadUpdated(answered))
    try await waitUntil("answered") {
      model.threads.contains { $0.id == "t1" && model.state(of: $0) == .quiet }
    }
    #expect(topList(model) == ["a", "t1", "f"])
  }

  /// By environment the hold plays no part, on any platform (D-347, which departs from D-208): a finished
  /// thread that was opened and read takes its real place in its group at once.
  @Test func underByEnvironmentTheSelectedThreadTakesItsRealPlace() async throws {
    let transport = ScriptedTransport()
    let model = try await modelWithAFinishedThread(
      transport, environment: "pa", environments: [environment("pa", "Alpha")])
    transport.emit(try .viewSettingsChanged(ViewSettings(arrangement: .byEnvironment)))
    try await waitUntil("by environment") { model.viewSettings.arrangement == .byEnvironment }
    func order() -> [String] {
      model.sidebarLayout(filter: nil, collapsed: []).groups.flatMap(\.threads).map(\.id)
    }
    // "a" asks for an approval, so it is a card and in no group.
    #expect(order() == ["t1", "f", "q"])
    await model.openThread(id: "t1")
    #expect(model.selectionHold == .finished)
    #expect(order() == ["f", "q", "t1"])
    model.selectedThreadId = nil
    #expect(order() == ["f", "q", "t1"])
  }

  private func liveArrival(_ model: WorkspaceModel) -> Bool {
    model.threads.first { $0.id == "live" }.map { model.arrival(for: $0) != nil } ?? false
  }

  @Test func markAsUnreadDoesNotTrace() async throws {
    let transport = ScriptedTransport()
    let seen = thread("t1", readTurnId: "u1", activity: activity(turn: "u1", status: .terminal, at: 2))
    transport.setRead(read(seen, turns: [turn("u1", in: "t1", at: 2)]))
    let model = try await modelWithALiveTrace(transport, others: [seen])
    await model.markUnread(id: "t1")
    let unread = try #require(model.threads.first { $0.id == "t1" })
    #expect(model.state(of: unread) == .finished)
    #expect(model.arrival(for: unread) == nil)
    #expect(liveArrival(model))
  }

  @Test func aMarkReadRollbackDoesNotTrace() async throws {
    let transport = ScriptedTransport()
    let unread = thread("t1", activity: activity(turn: "u1", status: .terminal, at: 2))
    transport.setRead(read(unread, turns: [turn("u1", in: "t1", at: 2)]))
    transport.script(.threadMarkRead, [.failure(WorkspaceError(.endpointUnavailable, "offline"))])
    let model = try await modelWithALiveTrace(transport, others: [unread])
    // Opening marks it read at once (quiet); the refused mark puts it back (finished).
    await model.openThread(id: "t1")
    #expect(transport.calls(.threadMarkRead).count == 1)
    let back = try #require(model.threads.first { $0.id == "t1" })
    #expect(model.state(of: back) == .finished)
    #expect(model.arrival(for: back) == nil)
    #expect(liveArrival(model))
  }

  @Test func unarchivingATopListThreadDoesNotTrace() async throws {
    let transport = ScriptedTransport()
    let archived = thread("t1", archived: true, activity: activity(pending: 1, approvals: 1, at: 2))
    let model = try await modelWithALiveTrace(transport, others: [archived])
    var back = archived
    back.archived = false
    transport.emit(try .threadUpdated(back))
    try await waitUntil("unarchived") { model.orderedThreads.contains { $0.id == "t1" } }
    #expect(model.arrival(for: back) == nil)
    #expect(liveArrival(model))
  }

  @Test func aThreadMovingIntoNoFolderDoesNotTraceOnTheNextEvent() async throws {
    let transport = ScriptedTransport()
    let filed = thread("t1", environment: "pa", activity: activity(turn: "u1", status: .terminal, at: 2))
    let other = thread("t2", activity: activity(turn: "u2", status: .running, at: 1))
    let model = try await modelWithALiveTrace(
      transport, others: [filed, other], environments: [environment("pa", "Alpha")])
    // A trace that starts before the refresh, so the refresh can be seen to leave it alone.
    var otherDone = other
    otherDone.activity = activity(turn: "u2", status: .terminal, at: 4)
    transport.emit(try .threadUpdated(otherDone))
    try await waitUntil("t2 arrived") {
      model.threads.contains { $0.id == "t2" && model.arrival(for: $0) != nil }
    }

    // Its environment goes away elsewhere: the thread is now under "No folder".
    transport.set(environments: [])
    transport.emit(.environmentChanged(environmentId: "pa"))
    try await waitUntil("environments refetched") { model.environments.isEmpty }
    #expect(model.orderedThreads.contains { $0.id == "t1" })

    // The next event about any thread does not make it an arrival.
    var renamed = model.threads.first { $0.id == "live" }!
    renamed.title = "renamed"
    transport.emit(try .threadUpdated(renamed))
    try await waitUntil("renamed") { model.threads.contains { $0.title == "renamed" } }
    #expect(model.arrival(for: model.threads.first { $0.id == "t1" }!) == nil)
    #expect(model.arrival(for: model.threads.first { $0.id == "t2" }!) != nil)
  }

  @Test func aThreadMovingIntoNoFolderUnderByEnvironmentDoesNotTrace() async throws {
    let transport = ScriptedTransport()
    let filed = thread("t1", environment: "pa", activity: activity(turn: "u1", status: .terminal, at: 2))
    let other = thread("t2", activity: activity(turn: "u2", status: .running, at: 1))
    let model = try await modelWithALiveTrace(
      transport, others: [filed, other], environments: [environment("pa", "Alpha")])
    transport.emit(try .viewSettingsChanged(ViewSettings(arrangement: .byEnvironment)))
    try await waitUntil("by environment") { model.viewSettings.arrangement == .byEnvironment }
    func groups() -> [String: [String]] {
      let groups = model.sidebarLayout(filter: nil, collapsed: []).groups
      return Dictionary(uniqueKeysWithValues: groups.map { ($0.title, $0.threads.map(\.id)) })
    }
    #expect(groups()["Alpha"] == ["t1"])
    // A trace that starts under this arrangement, so the regrouping can be seen to leave it alone.
    var otherDone = other
    otherDone.activity = activity(turn: "u2", status: .terminal, at: 4)
    transport.emit(try .threadUpdated(otherDone))
    try await waitUntil("t2 arrived") {
      model.threads.contains { $0.id == "t2" && model.arrival(for: $0) != nil }
    }

    // Its environment is deleted elsewhere: t1 moves from Alpha's group to "No folder".
    transport.set(environments: [])
    transport.emit(.environmentChanged(environmentId: "pa"))
    try await waitUntil("environments refetched") { model.environments.isEmpty }
    #expect(groups()["Alpha"] == nil)
    #expect(groups()["No folder"]?.contains("t1") == true)
    #expect(model.arrival(for: model.threads.first { $0.id == "t1" }!) == nil)

    // Nor on the next event about any thread.
    var renamed = model.threads.first { $0.id == "live" }!
    renamed.title = "renamed"
    transport.emit(try .threadUpdated(renamed))
    try await waitUntil("renamed") { model.threads.contains { $0.title == "renamed" } }
    #expect(model.arrival(for: model.threads.first { $0.id == "t1" }!) == nil)
    #expect(model.arrival(for: model.threads.first { $0.id == "t2" }!) != nil)
  }

  // MARK: The open thread's acknowledgement

  private static let approving = thread("ap", activity: activity(pending: 1, approvals: 1, at: 2))

  /// The approving thread with a second approval, later.
  private static func newActivity(on thread: ConversationThread) -> ConversationThread {
    var later = thread
    later.activity = activity(pending: 2, approvals: 2, at: 5)
    return later
  }

  @Test func theOpenThreadStaysAcknowledgedWhenNewActivityArrives() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [Self.approving, thread("other")])
    transport.setRead(read(Self.approving))
    let model = try await connected(transport)
    await model.openThread(id: "ap")
    let later = Self.newActivity(on: Self.approving)
    // The refetch that follows the event reads the same.
    transport.setRead(read(later))
    transport.emit(try .threadUpdated(later))
    try await waitUntil("new activity") {
      model.threads.first { $0.id == "ap" }?.activity?.lastActivityAt == later.activity?.lastActivityAt
    }
    #expect(model.isAcknowledged(model.threads.first { $0.id == "ap" }!))

    // Still acknowledged once the owner moves on to another thread.
    transport.setRead(read(thread("other")))
    await model.openThread(id: "other")
    #expect(model.selectedThreadId == "other")
    #expect(model.isAcknowledged(model.threads.first { $0.id == "ap" }!))
  }

  @Test func aSelectedThreadNotOnScreenIsNotAcknowledgedByNewActivity() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [Self.approving])
    transport.setRead(read(Self.approving))
    // The phone's list is showing, or the Mac's window is behind another app.
    let model = try await connected(transport, onScreen: false)
    await model.openThread(id: "ap")
    #expect(model.isAcknowledged(model.threads[0]))
    let later = Self.newActivity(on: Self.approving)
    // The refetch that follows the event reads the same.
    transport.setRead(read(later))
    transport.emit(try .threadUpdated(later))
    try await waitUntil("new activity") {
      model.threads[0].activity?.lastActivityAt == later.activity?.lastActivityAt
    }
    #expect(model.selectedThreadId == "ap")
    #expect(!model.isAcknowledged(model.threads[0]))
  }
}

/// The counts of broken rules. They must mean the same before and after the gap fix and the stale-read
/// fix, so a repair is seen here as a second `events.snapshot`, true of both.
@Suite(.serialized) @MainActor struct InUseCountTests {
  private func turnEvent(_ id: String, in threadId: String) throws -> AdapterEvent {
    AdapterEvent(
      kind: .turnStateChanged, connectionId: "c1", threadId: threadId, turnId: id,
      payload: ["turn": try JSONValue(encoding: turn(id, in: threadId, status: .running))])
  }

  /// Connected, with `observe` applying events: it has applied one.
  private func observing(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
    transport.set(threads: [thread("t1"), thread("t2")])
    let model = try await connected(transport)
    model.refetchDelay = .seconds(3600)
    transport.emit(try turnEvent("u0", in: "t2"))
    try await waitUntil("events are applied") { model.activeTurns["t2"]?.id == "u0" }
    return model
  }

  @Test func aGapAndItsRepairAreCounted() async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    #expect(model.inUse.faults.gaps == 0 && model.inUse.faults.repairs == 0)
    transport.lose(2)
    transport.emit(try turnEvent("u1", in: "t2"))
    try await waitUntil("the repair") { transport.recorded(.eventsSnapshot).count == 2 }
    let faults = model.inUse.faults
    #expect(faults.gaps == 1 && faults.eventsMissed == 2 && faults.repairs == 1)
    #expect(faults.epochChanges == 0)
    await model.disconnect()
  }

  /// A gap while the first snapshot is out. The name is from when nobody listened that early: it is now
  /// heard and repaired, and still counted once.
  @Test func aGapNobodyHeardIsStillCounted() async throws {
    let transport = ScriptedTransport()
    transport.script(.eventsSnapshot, [.hold])
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try await waitUntil("snapshot asked") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.lose()
    transport.emit(try turnEvent("u1", in: "t2"))
    let snapshot = EventsSnapshot.Result(epoch: "scripted-epoch", sequence: 2, connections: [], threads: [])
    transport.release(.eventsSnapshot, with: .result(try JSONValue(encoding: snapshot)))
    try #require(await model.settledLink() == .ready)
    #expect(model.inUse.faults.gaps == 1 && model.inUse.faults.eventsMissed == 1)
    await model.disconnect()
    #expect(model.inUse.faults.gaps == 1)
  }

  @Test func aSnapshotAnEventOvertookIsCounted() async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    #expect(model.inUse.faults.snapshots == 1 && model.inUse.faults.snapshotsOvertaken == 0)
    let old = EventsSnapshot.Result(
      epoch: "scripted-epoch", sequence: 1, connections: [], threads: [thread("t1"), thread("t2")])
    transport.script(.eventsSnapshot, [.hold])
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("snapshot asked") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.emit(try turnEvent("u1", in: "t2"))
    try await waitUntil("the event") { model.activeTurns["t2"]?.id == "u1" }
    transport.release(.eventsSnapshot, with: .result(try JSONValue(encoding: old)))
    try await refresh.value
    #expect(model.inUse.faults.snapshots == 2 && model.inUse.faults.snapshotsOvertaken == 1)
    // One nothing overtook.
    try await model.refreshSnapshot()
    #expect(model.inUse.faults.snapshots == 3 && model.inUse.faults.snapshotsOvertaken == 1)
    await model.disconnect()
  }

  private func item(
    _ kind: EventKind, _ id: String, in threadId: String, unfinished: Bool? = nil
  ) throws -> AdapterEvent {
    let row = DisplayItem(
      id: id, threadId: threadId, nativeItemId: "n-\(id)", role: .assistant, type: "agentMessage",
      payload: ["text": "x"], sequence: 1, provenance: .live)
    var payload: [String: JSONValue] = ["displayItem": try JSONValue(encoding: row)]
    if let unfinished { payload["unfinished"] = .bool(unfinished) }
    return AdapterEvent(
      kind: kind, connectionId: "c1", threadId: threadId, nativeIds: ["itemId": "n-\(id)"],
      payload: .object(payload))
  }

  @Test(arguments: ["loadDetail", "reconcileThread", "refetch"])
  func aReadAnItemOvertookIsCounted(path: String) async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    transport.setRead(read(thread("t1")))
    await model.openThread(id: "t1")
    try #require(model.detail?.thread.id == "t1")
    #expect(model.inUse.faults.reads == 1 && model.inUse.faults.readsOvertaken == 0)

    let method: WorkspaceProtocol.Method = path == "reconcileThread" ? .threadReconcile : .threadRead
    transport.script(method, [.hold])
    var reading: Task<Void, Never>?
    switch path {
    case "loadDetail": reading = Task { await model.openThread(id: "t1") }
    case "reconcileThread": reading = Task { await model.reconcileThread(id: "t1") }
    default:
      model.refetchDelay = .zero
      model.scheduleRefetch(threadId: "t1")
      reading = model.refetchTasks["t1"]
    }
    try await waitUntil("the read is out") { transport.heldCount(method) == 1 }
    model.refetchDelay = .seconds(3600)
    transport.emit(try item(.toolCompleted, "i1", in: "t1"))
    try await waitUntil("the item") { model.detail?.items.map(\.id) == ["i1"] }
    transport.release(method, with: .result(try JSONValue(encoding: read(thread("t1")))))
    try #require(reading != nil)
    await reading?.value
    // Not judged by the rows: the item stands, and the read is counted all the same.
    #expect(model.inUse.faults.reads == 2 && model.inUse.faults.readsOvertaken == 1)
    await model.disconnect()
  }

  /// There is no `detail` yet, so the item is counted before `applyToDetail` gives it up.
  @Test func aFirstOpenAnItemOvertookIsCounted() async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    transport.script(.threadRead, [.hold])
    let opening = Task { await model.openThread(id: "t1") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    transport.emit(try item(.toolCompleted, "i1", in: "t1"))
    transport.emit(try turnEvent("u9", in: "t2"))
    try await waitUntil("both were applied") { model.activeTurns["t2"]?.id == "u9" }
    transport.release(.threadRead, with: .result(try JSONValue(encoding: read(thread("t1")))))
    await opening.value
    #expect(model.inUse.faults.reads == 1 && model.inUse.faults.readsOvertaken == 1)
    await model.disconnect()
  }

  /// Text, and another thread's rows, do not make a read stale.
  @Test func aDeltaOrAnotherThreadsRowOvertakesNoRead() async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    transport.script(.threadRead, [.hold])
    let opening = Task { await model.openThread(id: "t1") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    transport.emit(delta("t1"))
    transport.emit(try turnEvent("u9", in: "t2"))
    try await waitUntil("both were applied") { model.activeTurns["t2"]?.id == "u9" }
    transport.release(.threadRead, with: .result(try JSONValue(encoding: read(thread("t1")))))
    await opening.value
    #expect(model.inUse.faults.reads == 1 && model.inUse.faults.readsOvertaken == 0)
    await model.disconnect()
  }

  /// A peek never lands in the open thread. `observing` leaves t2 a refetch that waits an hour, which a
  /// second would join, so t2 is the open thread here and t1 the peeked one.
  @Test func aPeekCountsNoRead() async throws {
    let transport = ScriptedTransport()
    let model = try await observing(transport)
    transport.setRead(read(thread("t1")))
    transport.setRead(read(thread("t2")))
    await model.openThread(id: "t2")
    try #require(model.detail?.thread.id == "t2")
    let sent = transport.recorded(.threadRead).count
    model.refetchDelay = .zero
    model.scheduleRefetch(threadId: "t1")
    let peek = try #require(model.refetchTasks["t1"])
    await peek.value
    #expect(transport.recorded(.threadRead).count == sent + 1)
    #expect(model.inUse.faults.reads == 1)
    await model.disconnect()
  }

  /// Only the open thread's count: another thread's text does not stream.
  @Test func cutTextTurnsAndBurstsAreCounted() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [thread("t1")])
    transport.setRead(read(thread("t1"), turns: [turn("u1", in: "t1", status: .running)]))
    let ticker = ManualTicker()
    let model = WorkspaceModel(
      transportProvider: { transport }, streams: MessageStreamStore(pacing: .paced, makeTicker: { ticker }))
    model.refetchDelay = .seconds(3600)
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: "t1")
    model.apply(try item(.messageCompleted, "i1", in: "t1", unfinished: true))
    model.apply(try item(.messageCompleted, "i1", in: "t1"))
    model.apply(try item(.messageCompleted, "i2", in: "t2", unfinished: true))
    #expect(model.inUse.faults.liveTextCut == 1)
    model.apply(delta("t1"))
    model.apply(try finished(turn("u1", in: "t1")))
    model.apply(try finished(turn("u9", in: "t2")))
    #expect(model.inUse.faults.turns == 1)
    #expect(model.inUse.faults.endBursts == .init(count: 1, sum: 1, largest: 1))
    await model.disconnect()
  }

  @Test func recordingSendsNothing() async throws {
    func methods(recording: Bool) async throws -> [String] {
      let transport = ScriptedTransport()
      let model = try await observing(transport)
      model.inUse.isOn = recording
      transport.setRead(read(thread("t1")))
      await model.openThread(id: "t1")
      transport.emit(try turnEvent("u1", in: "t1"))
      transport.emit(delta("t1"))
      transport.emit(try item(.messageCompleted, "i1", in: "t1"))
      transport.emit(try finished(turn("u1", in: "t1")))
      try await waitUntil("read") { transport.recorded(.threadMarkRead).count == 1 }
      model.inUse.flush()
      #expect(model.inUse.faults.turns == (recording ? 1 : 0))
      await model.disconnect()
      return transport.methods().sorted()
    }
    #expect(try await methods(recording: true) == methods(recording: false))
  }
}
