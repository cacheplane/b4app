import Foundation
import NIOTransport
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// The fake runtimes shipped with the adapter tests.
private let fakeCodex =
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("CodexAdapterTests/Fixtures/fake-codex.py").path
private let fakeClaude =
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("ClaudeAdapterTests/Fixtures/fake-claude.py").path
private func temporaryPaths() throws -> PlatformPaths {
  let base = NSTemporaryDirectory() + "b4s-\(UUID().uuidString.prefix(8))"
  try FileManager.default.createDirectory(atPath: base + "/work", withIntermediateDirectories: true)
  return try EphemeralPostgres.paths(runtimeDir: base + "/rt", dataDir: base + "/data")
}

struct Harness {
  let coordinator: RunningCoordinator
  let client: WorkspaceClient
  let workDir: String
  let events: EventCollector

  static func start(
    paths: PlatformPaths? = nil, extraEnvironment: [String: String] = [:], flavor: Flavor = .current,
    secretStore: any SecretStore = MemorySecretStore(), checkRetryDelays: [Duration] = [.zero, .zero],
    adapterFactory: SessionService.AdapterFactory? = nil, threadDeleteSweep: Duration = .zero,
    backgroundTaskTiming: BackgroundTaskService.Timing = .init()
  ) async throws -> Harness {
    let paths = try paths ?? temporaryPaths()
    // The fixture is a Python script, so the child needs the real PATH; Node lookups stay isolated.
    var env = ProcessInfo.processInfo.environment
    env["B4APP_NODE_PATH"] = "/nonexistent/node"
    env["FAKE_CODEX_CWD"] = (paths.runtimeDir as NSString).deletingLastPathComponent + "/work"
    env["FAKE_CLAUDE_PROJECTS"] =
      (paths.dataDir as NSString).deletingLastPathComponent + "/claude-environments"
    env["ANTHROPIC_API_KEY"] = nil
    for (key, value) in extraEnvironment { env[key] = value }
    // A check retries without waiting here, so a failing check costs nothing in other tests.
    let outcome = try await Coordinator.startSignedIn(
      options: CoordinatorOptions(
        paths: paths, environment: env, secretStore: secretStore, adapterFactory: adapterFactory,
        flavor: flavor, checkRetryDelays: checkRetryDelays, threadDeleteSweep: threadDeleteSweep,
        backgroundTaskTiming: backgroundTaskTiming))
    guard case .running(let coordinator) = outcome else {
      throw WorkspaceError(.internalError, "expected running")
    }
    let client = try await UnixSocketTransport.client(path: paths.socketPath)
    let snapshot = try await client.request(EventsSnapshot.self, EmptyParams())
    await client.resetCursor(epoch: snapshot.epoch, sequence: snapshot.sequence)
    let events = EventCollector(await client.events())
    let workDir = (paths.runtimeDir as NSString).deletingLastPathComponent + "/work"
    return Harness(coordinator: coordinator, client: client, workDir: workDir, events: events)
  }

  func addCodex() async throws -> Connection {
    let result = try await client.request(
      ConnectionAdd.self, ConnectionAdd.Params(kind: .codex, label: "Fake Codex", executablePath: fakeCodex),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    return result.connection
  }

  func addClaude() async throws -> Connection {
    let result = try await client.request(
      ConnectionAdd.self,
      ConnectionAdd.Params(kind: .claude, label: "Fake Claude", executablePath: fakeClaude),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    return result.connection
  }

  func newThread(_ connection: Connection) async throws -> ConversationThread {
    try await client.request(
      ThreadCreate.self, ThreadCreate.Params(connectionId: connection.id, workingDirectory: workDir),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
    ).thread
  }

  func send(
    _ thread: ConversationThread, _ text: String, operationId: String = UUID().uuidString,
    allowRestart: Bool? = nil
  ) async throws -> Turn {
    try await client.request(
      TurnSend.self, TurnSend.Params(threadId: thread.id, text: text, allowRestart: allowRestart),
      options: RequestOptions(operationId: operationId, timeout: .seconds(30))
    ).turn
  }

  func read(_ thread: ConversationThread) async throws -> ThreadRead.Result {
    try await client.request(
      ThreadRead.self, ThreadRead.Params(threadId: thread.id), options: RequestOptions(timeout: .seconds(30)))
  }

  func stop() async {
    await client.close()
    await coordinator.close()
  }
}

/// Counts the answers that reach a runtime, and holds each one long enough for a second answer to the
/// same request to arrive while the first is still with the runtime.
private actor RespondRecorder {
  private(set) var responses: [String] = []
  func record(_ nativeRequestId: String) { responses.append(nativeRequestId) }
}

/// A real adapter (here the fake Codex runtime) with a slow `respond` that records each call.
private struct SlowRespondAdapter: AgentAdapter {
  let inner: any AgentAdapter
  let recorder: RespondRecorder
  var kind: ConnectionKind { inner.kind }
  func inspectConnection() async throws -> ConnectionInspection { try await inner.inspectConnection() }
  func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef {
    try await inner.createSession(input)
  }
  func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot {
    try await inner.loadSession(ref)
  }
  func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt {
    try await inner.sendTurn(ref, input: input)
  }
  func interrupt(_ ref: NativeSessionRef, turn: ActiveTurnRef) async throws -> StopReceipt {
    try await inner.interrupt(ref, turn: turn)
  }
  func respond(_ ref: RuntimeRequestRef, response: RuntimeResponse) async throws {
    await recorder.record(ref.nativeRequestId)
    try await Task.sleep(for: .milliseconds(500))
    try await inner.respond(ref, response: response)
  }
  func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult {
    try await inner.reconcile(ref, turn: turn)
  }
  func events() -> AsyncStream<AdapterEvent> { inner.events() }
  func dispose() async { await inner.dispose() }
}

/// A real adapter whose `sendTurn` receipt reaches the coordinator a second late, as on a contended machine:
/// the turn's events (a request, a finish) are projected before the receipt.
private struct LateReceiptAdapter: AgentAdapter {
  let inner: any AgentAdapter
  var kind: ConnectionKind { inner.kind }
  func inspectConnection() async throws -> ConnectionInspection { try await inner.inspectConnection() }
  func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef {
    try await inner.createSession(input)
  }
  func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot {
    try await inner.loadSession(ref)
  }
  func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt {
    let receipt = try await inner.sendTurn(ref, input: input)
    try await Task.sleep(for: .seconds(1))
    return receipt
  }
  func interrupt(_ ref: NativeSessionRef, turn: ActiveTurnRef) async throws -> StopReceipt {
    try await inner.interrupt(ref, turn: turn)
  }
  func respond(_ ref: RuntimeRequestRef, response: RuntimeResponse) async throws {
    try await inner.respond(ref, response: response)
  }
  func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult {
    try await inner.reconcile(ref, turn: turn)
  }
  func events() -> AsyncStream<AdapterEvent> { inner.events() }
  func dispose() async { await inner.dispose() }
}

/// A real adapter (the fake Codex runtime) that also delivers the events a test hands it. With `stops`,
/// a background task's stop is recorded there (`stopBackgroundTask:<native thread>:<native id>`) and
/// taken, and its end is left to the test; without, it goes to the runtime.
struct InjectingAdapter: AgentAdapter {
  let inner: any AgentAdapter
  let injected: AsyncStream<AdapterEvent>
  var stops: RuntimeCalls? = nil
  var kind: ConnectionKind { inner.kind }
  func inspectConnection() async throws -> ConnectionInspection { try await inner.inspectConnection() }
  func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef {
    try await inner.createSession(input)
  }
  func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot {
    try await inner.loadSession(ref)
  }
  func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt {
    try await inner.sendTurn(ref, input: input)
  }
  func interrupt(_ ref: NativeSessionRef, turn: ActiveTurnRef) async throws -> StopReceipt {
    try await inner.interrupt(ref, turn: turn)
  }
  func respond(_ ref: RuntimeRequestRef, response: RuntimeResponse) async throws {
    try await inner.respond(ref, response: response)
  }
  func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult {
    try await inner.reconcile(ref, turn: turn)
  }
  func events() -> AsyncStream<AdapterEvent> {
    let (merged, continuation) = AsyncStream<AdapterEvent>.makeStream()
    let pumps = [inner.events(), injected].map { stream in
      Task { for await event in stream { continuation.yield(event) } }
    }
    continuation.onTermination = { _ in pumps.forEach { $0.cancel() } }
    return merged
  }
  func dispose() async { await inner.dispose() }
  func stopBackgroundTask(_ ref: NativeSessionRef, nativeId: String, stopHandle: String?) async throws {
    guard let stops else {
      return try await inner.stopBackgroundTask(ref, nativeId: nativeId, stopHandle: stopHandle)
    }
    await stops.record("stopBackgroundTask:\(ref.nativeSessionId):\(nativeId)")
  }
}

actor EventCollector {
  private(set) var events: [EventEnvelope] = []
  /// Suspended `until` calls, resumed by the next event (or a deadline).
  private var waiters: [CheckedContinuation<Void, Never>] = []

  init(_ stream: AsyncStream<EventEnvelope>) {
    Task { for await event in stream { await self.append(event) } }
  }

  private func append(_ event: EventEnvelope) {
    events.append(event)
    wake()
  }

  private func wake() {
    let waiting = waiters
    waiters = []
    for waiter in waiting { waiter.resume() }
  }

  /// The events so far once `condition` holds of them, checked now and after each event that arrives,
  /// or nil at the timeout. The timeout is only a guard so a failing test ends.
  func until(
    timeout: Duration = .seconds(60), _ condition: @Sendable ([AdapterEvent]) -> Bool
  ) async -> [AdapterEvent]? {
    let deadline = ContinuousClock.now + timeout
    let alarm = Task { [weak self] in
      guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
      await self?.wake()
    }
    defer { alarm.cancel() }
    while true {
      let seen = events.map(\.event)
      if condition(seen) { return seen }
      if ContinuousClock.now >= deadline { return nil }
      await withCheckedContinuation { waiters.append($0) }
    }
  }

  /// The first event matching `predicate`, as soon as it has arrived.
  @discardableResult
  func waitFor(
    timeout: Duration = .seconds(60), _ predicate: @Sendable (AdapterEvent) -> Bool
  ) async throws -> AdapterEvent {
    guard let seen = await until(timeout: timeout, { $0.contains(where: predicate) }),
      let match = seen.first(where: predicate)
    else {
      throw WorkspaceError(.internalError, "timed out; saw \(events.map(\.event.kind.rawValue))")
    }
    return match
  }
}

@Suite(.serialized) struct SessionServiceTests {
  @Test func runsAWholeConversationOverTheSocket() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    #expect(connection.status == .ready)
    #expect(connection.authStatus == .authenticated)
    #expect(connection.capabilities[.streaming] == .supported)
    let thread = try await h.newThread(connection)
    #expect(thread.nativeThreadId == "thr_1")
    #expect(thread.nativeScope == "owner@example.com")
    #expect(thread.title == "work")
    try await h.events.waitFor { $0.kind == .threadUpdated && $0.threadId == thread.id }

    let turn = try await h.send(thread, "hello there")
    #expect(turn.status == .running || turn.status == .terminal)
    #expect(turn.submission == .acknowledged)
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    #expect(finished.threadId == thread.id)
    let deltas = await h.events.events.map(\.event).filter {
      $0.kind == .messageDelta && $0.threadId == thread.id
    }
    #expect(deltas.map { $0.payload["delta"]?.stringValue ?? "" }.joined() == "Hello from fake Codex.")

    let read = try await h.read(thread)
    #expect(read.turns.count == 1)
    #expect(read.turns[0].status == .terminal)
    #expect(read.turns[0].outcome == .completed)
    #expect(read.turns[0].nativeTurnId == "turn_1")
    #expect(read.items.map(\.role) == [.user, .assistant])
    #expect(read.items[0].payload["text"]?.stringValue == "hello there")
    #expect(read.items[1].payload["text"]?.stringValue == "Hello from fake Codex.")
    #expect(read.items[1].turnId == turn.id)
    #expect(read.requests.isEmpty)
    let listed = try await h.client.request(ThreadList.self, ThreadList.Params())
    #expect(listed.threads.map(\.id) == [thread.id])
    await h.stop()
  }

  /// Codex's `phase` survives the coordinator, including a streamed message's completion, since the
  /// transcript reads an ended turn's answer by it.
  @Test func aCodexMessageKeepsItsPhase() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "phased hello")
    _ = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let messages = try await h.read(thread).items.filter { $0.type == "agentMessage" }
    #expect(messages.map { $0.payload["phase"]?.stringValue } == ["commentary", "final_answer"])
    #expect(
      messages.map { $0.payload["text"]?.stringValue } == ["Looking around.", "Hello from fake Codex."])
    await h.stop()
  }

  /// `updatedAt` is when a terminal turn ended (the transcript's duration reads it), so a late
  /// acknowledgement of an ended turn does not move it.
  @Test func aLateAcknowledgementLeavesAnEndedTurnAlone() async throws {
    let (injected, deliver) = AsyncStream<AdapterEvent>.makeStream()
    let h = try await Harness.start(adapterFactory: { connection, environment, version, secrets in
      InjectingAdapter(
        inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets),
        injected: injected)
    })
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "hello there")
    _ = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let ended = try #require(try await h.read(thread).turns.first)
    #expect(ended.status == .terminal)
    let nativeTurnId = try #require(ended.nativeTurnId)

    // The event is published once the coordinator has handled it, so the turn is read after that.
    let acknowledged = await h.events.events.filter { $0.event.kind == .turnAcknowledged }.count
    deliver.yield(
      AdapterEvent(
        kind: .turnAcknowledged, connectionId: connection.id,
        nativeIds: ["threadId": thread.nativeThreadId, "turnId": nativeTurnId]))
    _ = try #require(
      await h.events.until { seen in seen.filter { $0.kind == .turnAcknowledged }.count > acknowledged })
    let after = try #require(try await h.read(thread).turns.first)
    #expect(after.updatedAt == ended.updatedAt)
    #expect(after.status == .terminal)
    await h.stop()
  }

  /// A tool step records when it ended (the row's duration is that less the item's `createdAt`), a
  /// started one has no end yet, and a reconcile of the thread leaves the live row's end alone.
  @Test func aCompletedToolItemRecordsWhenItEnded() async throws {
    let (injected, deliver) = AsyncStream<AdapterEvent>.makeStream()
    let h = try await Harness.start(adapterFactory: { connection, environment, version, secrets in
      InjectingAdapter(
        inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets),
        injected: injected)
    })
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "hello there")
    _ = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }

    func tool(_ kind: EventKind, _ id: String, status: String) -> AdapterEvent {
      AdapterEvent(
        kind: kind, connectionId: connection.id,
        nativeIds: ["threadId": thread.nativeThreadId, "itemId": id],
        payload: [
          "type": "commandExecution", "role": "tool",
          "item": ["command": "ls", "status": .string(status)],
        ])
    }
    func settled(_ kind: EventKind, after count: Int) async {
      _ = await h.events.until { $0.filter { $0.kind == kind }.count > count }
    }
    func stored(_ id: String) async throws -> DisplayItem {
      try #require(try await h.read(thread).items.first { $0.nativeItemId == id })
    }

    let started = await h.events.events.filter { $0.event.kind == .toolStarted }.count
    deliver.yield(tool(.toolStarted, "call-1", status: "inProgress"))
    await settled(.toolStarted, after: started)
    let open = try await stored("call-1")
    #expect(open.payload["endedAt"] == nil)

    let completed = await h.events.events.filter { $0.event.kind == .toolCompleted }.count
    deliver.yield(tool(.toolCompleted, "call-1", status: "failed"))
    await settled(.toolCompleted, after: completed)
    let done = try await stored("call-1")
    #expect(done.createdAt == open.createdAt)
    #expect(done.payload["status"]?.stringValue == "failed")
    let endedAt = try #require(done.payload["endedAt"]?.stringValue)
    let end = try #require(Timestamp.date(from: endedAt))
    #expect(end >= (try #require(Timestamp.date(from: done.createdAt))))

    _ = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    #expect(try await stored("call-1").payload["endedAt"]?.stringValue == endedAt)
    await h.stop()
  }

  /// The contract for tools, whose rows are written twice: a read holds at least everything that events up to
  /// its position said. `aReadHoldsWhatTheEventsUpToItsPositionSaid` has it for messages.
  /// Not known: whether this notices the order in which the position and the rows are taken (no run moved
  /// the line).
  @Test func aReadHoldsWhatItsPositionCovers() async throws {
    let (injected, deliver) = AsyncStream<AdapterEvent>.makeStream()
    let h = try await Harness.start(adapterFactory: { connection, environment, version, secrets in
      InjectingAdapter(
        inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets),
        injected: injected)
    })
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "hello there")
    func tool(_ kind: EventKind, _ id: Int, _ status: String) -> AdapterEvent {
      AdapterEvent(
        kind: kind, connectionId: connection.id,
        nativeIds: ["threadId": thread.nativeThreadId, "itemId": "call-\(id)"],
        payload: [
          "type": "commandExecution", "role": "tool", "item": ["command": "ls", "status": .string(status)],
        ])
    }
    for id in 0..<40 {
      deliver.yield(tool(.toolStarted, id, "inProgress"))
      deliver.yield(tool(.toolCompleted, id, "completed"))
    }
    let ends: @Sendable ([AdapterEvent]) -> Bool = {
      $0.filter { $0.kind == .toolCompleted }.count >= 40
        && $0.contains { $0.kind == .turnFinished && $0.turnId == turn.id }
    }
    var reads: [ThreadRead.Result] = []
    while !ends(await h.events.events.map(\.event)), reads.count < 500 {
      reads.append(try await h.read(thread))
    }
    let settled = await h.events.until(ends)
    try #require(settled != nil)
    reads.append(try await h.read(thread))
    reads.append(
      try await h.client.request(
        ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))))

    let events = await h.events.events
    for read in reads {
      let position = try #require(read.position)
      #expect(position.epoch == h.coordinator.epoch)
      for envelope in events where envelope.sequence <= position.sequence {
        if envelope.event.kind == .toolCompleted {
          let said = try #require(envelope.event.payload["displayItem"]).decode(DisplayItem.self)
          #expect(read.items.first { $0.id == said.id }?.payload["endedAt"] != nil)
        }
        if envelope.event.kind == .turnFinished {
          #expect(read.turns.first { $0.id == envelope.event.turnId }?.status == .terminal)
        }
      }
    }
    // The last two were read after every end, so their positions reach all of them: one stuck at 0 covers
    // nothing, and would pass all the above.
    let lastTool = try #require(events.filter { $0.event.kind == .toolCompleted }.map(\.sequence).max())
    let turnEnd = try #require(
      events.first { $0.event.kind == .turnFinished && $0.event.turnId == turn.id }?.sequence)
    #expect(reads.suffix(2).allSatisfy { ($0.position?.sequence ?? 0) >= max(lastTool, turnEnd) })
    await h.stop()
  }

  @Test func aSecondSendWhileOneIsActiveSteersAndRetriesDeduplicate() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let first = try await h.send(thread, "hang around", operationId: "op-hang")
    // Codex steers: the second message joins the running turn and makes no turn of its own.
    let steered = try await h.send(thread, "another", operationId: "op-another")
    #expect(steered.id == first.id)
    #expect(try await h.send(thread, "another", operationId: "op-another").id == first.id)
    let retried = try await h.send(thread, "hang around", operationId: "op-hang")
    #expect(retried.id == first.id)
    let stopped = try await h.client.request(
      TurnInterrupt.self, TurnInterrupt.Params(threadId: thread.id),
      options: RequestOptions(operationId: UUID().uuidString))
    #expect(stopped.turn.status == .stopping || stopped.turn.status == .terminal)
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == first.id }
    #expect(finished.payload["outcome"]?.stringValue == "cancelled")
    let read = try await h.read(thread)
    #expect(read.turns.count == 1)
    #expect(read.turns[0].outcome == .cancelled)
    let another = read.items.filter { $0.role == .user && $0.payload["text"]?.stringValue == "another" }
    #expect(another.count == 1)
    #expect(another.first?.turnId == first.id)
    #expect(another.first?.nativeItemId != nil)
    let next = try await h.send(thread, "hello again")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == next.id }
    await h.stop()
  }

  /// A reply stopped mid-stream keeps what streamed. The runtime never completes the item (or completes
  /// it empty), so the coordinator stores the text its deltas carried and announces the item before the
  /// turn's end, so a client clearing live text at the end still shows it.
  @Test(arguments: ["partial then wait", "partial, emptied on stop"])
  func aStoppedReplyKeepsItsStreamedText(_ text: String) async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, text)
    try await h.events.waitFor {
      $0.kind == .messageDelta && $0.threadId == thread.id && $0.payload["delta"]?.stringValue == "so far"
    }
    _ = try await h.client.request(
      TurnInterrupt.self, TurnInterrupt.Params(threadId: thread.id),
      options: RequestOptions(operationId: UUID().uuidString))
    let seen = try #require(
      await h.events.until { $0.contains { $0.kind == .turnFinished && $0.turnId == turn.id } })
    let finished = try #require(seen.firstIndex { $0.kind == .turnFinished && $0.turnId == turn.id })
    let completed = try #require(
      seen.firstIndex {
        $0.kind == .messageCompleted && $0.turnId == turn.id && $0.payload["role"]?.stringValue == "assistant"
      })
    #expect(completed < finished)
    let item = try #require(try seen[completed].payload["displayItem"]?.decode(DisplayItem.self))
    #expect(item.payload["text"]?.stringValue == "Partial reply so far")
    #expect(seen[finished].payload["outcome"]?.stringValue == "cancelled")

    let read = try await h.read(thread)
    #expect(read.items.map(\.role) == [.user, .assistant])
    #expect(read.items[1].payload["text"]?.stringValue == "Partial reply so far")
    #expect(read.items[1].id == item.id)
    await h.stop()
  }

  @Test func answersAnApprovalExactlyOnce() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "please approve this")
    let opened = try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }
    let request = try #require(try opened.payload["runtimeRequest"]?.decode(RuntimeRequest.self))
    #expect(request.kind == .commandApproval)
    #expect(request.turnId == turn.id)
    let midway = try await h.read(thread)
    #expect(midway.requests.map(\.id) == [request.id])
    #expect(midway.turns[0].status == .waitingForUser)
    let answered = try await h.client.request(
      RequestRespond.self, RequestRespond.Params(requestId: request.id, decision: .allowOnce),
      options: RequestOptions(operationId: UUID().uuidString))
    #expect(answered.request.state == .resolved)
    do {
      _ = try await h.client.request(
        RequestRespond.self, RequestRespond.Params(requestId: request.id, decision: .deny),
        options: RequestOptions(operationId: UUID().uuidString))
      Issue.record("second answer must be stale")
    } catch let error as WorkspaceError {
      #expect(error.code == .staleRuntimeRequest)
    }
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    let read = try await h.read(thread)
    #expect(read.requests.isEmpty)
    let tool = read.items.first { $0.role == .tool }
    #expect(tool?.payload["status"]?.stringValue == "completed")
    #expect(read.items.last?.payload["text"]?.stringValue == "Command completed.")
    await h.stop()
  }

  /// A request the app cannot answer is declined by the adapter, and its own resolution names the
  /// thread, so the row it opened leaves the thread then and not only when Codex clears it.
  @Test func anAutoDeclinedRequestLeavesItsThread() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "needs permissions")
    let opened = try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }
    let request = try #require(try opened.payload["runtimeRequest"]?.decode(RuntimeRequest.self))
    let declined = try await h.events.waitFor {
      $0.kind == .runtimeRequestResolved && $0.threadId == thread.id
        && $0.payload["autoDeclined"]?.boolValue == true
    }
    let resolved = try #require(try declined.payload["runtimeRequest"]?.decode(RuntimeRequest.self))
    #expect(resolved.id == request.id)
    #expect(resolved.state == .resolved)
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(try await h.read(thread).requests.isEmpty)
    await h.stop()
  }

  /// First answer wins at the runtime, not only in the database: an answer that arrives while another
  /// is still with the runtime is refused before it reaches the adapter.
  @Test func simultaneousAnswersReachTheRuntimeOnce() async throws {
    let recorder = RespondRecorder()
    let h = try await Harness.start(adapterFactory: { connection, environment, version, secrets in
      SlowRespondAdapter(
        inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets),
        recorder: recorder)
    })
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "please approve this")
    let opened = try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }
    let request = try #require(try opened.payload["runtimeRequest"]?.decode(RuntimeRequest.self))
    let sessions = h.coordinator.sessions
    func answer(_ decision: RuntimeDecision) async -> Result<RuntimeRequest, WorkspaceError> {
      do {
        return .success(
          try await sessions.requestRespond(RequestRespond.Params(requestId: request.id, decision: decision))
            .request)
      } catch { return .failure(WorkspaceError.from(error)) }
    }
    async let mac = answer(.allowOnce)
    async let phone = answer(.deny)
    let outcomes = await [mac, phone]
    let resolved = outcomes.compactMap { try? $0.get() }
    let refused = outcomes.compactMap { outcome -> WorkspaceError? in
      if case .failure(let error) = outcome { return error }
      return nil
    }
    #expect(resolved.map(\.state) == [.resolved])
    #expect(refused.map(\.code) == [.staleRuntimeRequest])
    #expect(await recorder.responses == [request.nativeRequestId])
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    // Once the first answer is done, a late one is stale as before (and never reaches the runtime).
    if case .failure(let late) = await answer(.deny) {
      #expect(late.code == .staleRuntimeRequest)
    } else {
      Issue.record("a late answer must be stale")
    }
    #expect(await recorder.responses.count == 1)
    await h.stop()
  }

  @Test func runtimeExitLeavesTheTurnUnresolvedAndBlocksDispatch() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "crash now")
    let changed = try await h.events.waitFor {
      $0.kind == .turnStateChanged && $0.turnId == turn.id
        && $0.payload["reason"]?.stringValue == "runtime_exited"
    }
    #expect(changed.payload["status"]?.stringValue == "reconciling")
    let offline = try await h.client.request(ConnectionList.self, ConnectionList.Params())
    #expect(offline.connections[0].status == .offline)
    // Reading the thread reconciles, which restarts the runtime; the fixture cannot vouch for the
    // crashed turn, so it stays unresolved while the connection is usable again.
    let read = try await h.read(thread)
    #expect(read.turns[0].status == .reconciling)
    #expect(read.turns[0].submission == .unknown)
    #expect(read.turns[0].outcome == nil)
    do {
      _ = try await h.send(thread, "hello again")
      Issue.record("dispatch must wait for reconciliation")
    } catch let error as WorkspaceError {
      #expect(error.details?["reason"]?.stringValue == "turn_active")
      #expect(error.details?["status"]?.stringValue == "reconciling")
    }
    let connections = try await h.client.request(ConnectionList.self, ConnectionList.Params())
    #expect(connections.connections[0].status == .ready)
    await h.stop()
  }

  @Test func failedDispatchKeepsTheUserMessageAndMarksTheTurnFailed() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "fail please")
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(finished.payload["outcome"]?.stringValue == "failed")
    #expect(finished.payload["errorCode"]?.stringValue == "allowance_exceeded")
    let read = try await h.read(thread)
    #expect(read.turns[0].outcome == .failed)
    #expect(read.items.map(\.role) == [.user])
    await h.stop()
  }

  @Test func pendingRequestsExpireAndTurnsReconcileAcrossCoordinatorRestart() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "please approve this")
    try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }
    let paths = h.coordinator.paths
    await h.stop()
    var env = ProcessInfo.processInfo.environment
    env["B4APP_NODE_PATH"] = "/nonexistent/node"
    guard
      case .running(let restarted) = try await Coordinator.startSignedIn(
        options: CoordinatorOptions(paths: paths, environment: env, secretStore: MemorySecretStore()))
    else { throw WorkspaceError(.internalError, "expected running") }
    let client = try await UnixSocketTransport.client(path: paths.socketPath)
    let read = try await client.request(
      ThreadRead.self, ThreadRead.Params(threadId: thread.id), options: RequestOptions(timeout: .seconds(30)))
    #expect(read.requests.isEmpty)
    #expect(read.turns.first { $0.id == turn.id }?.status == .reconciling)
    await client.close()
    await restarted.close()
  }
}

@Suite(.serialized) struct ClaudeSessionServiceTests {
  @Test func inspectionModelsReachTheConnection() async throws {
    let h = try await Harness.start()
    let claude = try await h.addClaude()
    let inspected = try await h.client.request(
      ConnectionInspect.self, ConnectionInspect.Params(connectionId: claude.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    #expect(inspected.connection.models?.map(\.id) == ["opus", "sonnet", "haiku"])
    let listed = try await h.client.request(ConnectionList.self, ConnectionList.Params())
    #expect(
      listed.connections.first { $0.id == claude.id }?.models?.map(\.id) == ["opus", "sonnet", "haiku"])
    await h.stop()
  }

  /// The first check reads the commands (no session has run yet); a session that names one the
  /// list lacks replaces it, and clients hear of it as a change to the connection.
  @Test func commandsReachTheConnectionAndFollowItsSessions() async throws {
    let h = try await Harness.start()
    let claude = try await h.addClaude()
    #expect(claude.commands?.map(\.name) == ["context", "compact", "superpowers:brainstorming"])
    // A folder with a command of its own, as Claude Code reads `.claude/commands`.
    try FileManager.default.createDirectory(
      atPath: h.workDir + "/.claude/commands", withIntermediateDirectories: true)
    try Data("Ship it.".utf8).write(to: URL(fileURLWithPath: h.workDir + "/.claude/commands/ship.md"))
    let thread = try await h.newThread(claude)
    let changed = try await h.events.waitFor {
      $0.kind == .connectionChanged
        && (try? $0.payload["connection"]?.decode(Connection.self))?.commands?.count == 4
    }
    #expect(changed.connectionId == claude.id)
    let listed = try await h.client.request(ConnectionList.self, ConnectionList.Params())
    #expect(
      listed.connections.first { $0.id == claude.id }?.commands?.map(\.name) == [
        "context", "compact", "superpowers:brainstorming", "ship",
      ])
    // The adapter's own event stays inside the coordinator.
    #expect(await h.events.events.allSatisfy { $0.event.kind != .commandsChanged })

    // A command is a message: the runtime answers it as a turn.
    let turn = try await h.send(thread, "/context")
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    let read = try await h.read(thread)
    #expect(read.items.map(\.role) == [.user, .assistant])
    #expect(read.items[0].payload["text"]?.stringValue == "/context")
    #expect(read.items[1].payload["text"]?.stringValue?.hasPrefix("## Context Usage") == true)
    await h.stop()
  }

  /// A connection added before the list existed (an upgrade) has none; the coordinator reads it as it
  /// starts, with no check asked for and no session started.
  @Test func aConnectionWithNoCommandsIsCheckedWhenTheCoordinatorStarts() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let claude = try await h.addClaude()
    for id in [codex.id, claude.id] {
      _ = try h.coordinator.database.updateConnection(id: id) { $0.commands = nil }
    }
    let paths = h.coordinator.paths
    await h.stop()
    var env = ProcessInfo.processInfo.environment
    env["B4APP_NODE_PATH"] = "/nonexistent/node"
    env["ANTHROPIC_API_KEY"] = nil
    guard
      case .running(let restarted) = try await Coordinator.startSignedIn(
        options: CoordinatorOptions(paths: paths, environment: env, secretStore: MemorySecretStore()))
    else { throw WorkspaceError(.internalError, "expected running") }
    let client = try await UnixSocketTransport.client(path: paths.socketPath)
    var names: [String: [String]] = [:]
    let deadline = ContinuousClock.now + .seconds(60)
    while names.count < 2, ContinuousClock.now < deadline {
      let listed = try await client.request(ConnectionList.self, ConnectionList.Params())
      names = Dictionary(
        uniqueKeysWithValues: listed.connections.compactMap { connection in
          connection.commands.map { (connection.id, $0.map(\.name)) }
        })
      if names.count < 2 { try await Task.sleep(for: .milliseconds(100)) }
    }
    #expect(names[codex.id] == ["review", "compact"])
    #expect(names[claude.id] == ["context", "compact", "superpowers:brainstorming"])
    await client.close()
    await restarted.close()
  }

  @Test func codexCommandsRunAsTurns() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    #expect(codex.commands?.map(\.name) == ["review", "compact"])
    let thread = try await h.newThread(codex)
    let review = try await h.send(thread, "/review")
    let reviewed = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == review.id }
    #expect(reviewed.payload["outcome"]?.stringValue == "completed")
    // `thread/compact/start` names no turn; the runtime's `turn/started` does.
    let compact = try await h.send(thread, "/compact")
    #expect(compact.submission == .acknowledged)
    let compacted = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == compact.id }
    #expect(compacted.payload["outcome"]?.stringValue == "completed")
    let read = try await h.read(thread)
    #expect(read.turns.map(\.id) == [review.id, compact.id])
    #expect(read.turns.allSatisfy { $0.nativeTurnId != nil })
    #expect(
      read.items.contains { $0.payload["text"]?.stringValue == "Reviewed uncommittedChanges." })
    await h.stop()
  }

  @Test func runsAClaudeConversationBesideACodexThread() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let claude = try await h.addClaude()
    #expect(claude.kind == .claude)
    #expect(claude.status == .ready)
    #expect(claude.authStatus == .authenticated)
    let codexThread = try await h.newThread(codex)
    let claudeThread = try await h.newThread(claude)
    #expect(claudeThread.nativeScope == "owner@example.com")
    #expect(claudeThread.nativeThreadId != codexThread.nativeThreadId)

    let turn = try await h.send(claudeThread, "hello claude")
    #expect(turn.submission == .acknowledged)
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    #expect(finished.threadId == claudeThread.id)
    let read = try await h.read(claudeThread)
    #expect(read.items.map(\.role) == [.user, .assistant])
    #expect(read.items[1].payload["text"]?.stringValue == "Hello from fake Claude.")
    #expect(read.turns[0].nativeTurnId != nil)

    let listed = try await h.client.request(ThreadList.self, ThreadList.Params())
    #expect(Set(listed.threads.map(\.connectionId)) == [codex.id, claude.id])
    await h.stop()
  }

  @Test func answersAClaudeToolPermissionThroughTheCoordinator() async throws {
    let h = try await Harness.start()
    let claude = try await h.addClaude()
    let thread = try await h.newThread(claude)
    let turn = try await h.send(thread, "use a tool")
    let opened = try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }
    let request = try #require(try opened.payload["runtimeRequest"]?.decode(RuntimeRequest.self))
    #expect(request.kind == .toolPermission)
    #expect(request.payload["request"]?["toolName"]?.stringValue == "Bash")
    let answered = try await h.client.request(
      RequestRespond.self, RequestRespond.Params(requestId: request.id, decision: .allowOnce),
      options: RequestOptions(operationId: UUID().uuidString))
    #expect(answered.request.state == .resolved)
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    let read = try await h.read(thread)
    let tool = try #require(read.items.first { $0.role == .tool })
    #expect(tool.type == "toolUse")
    #expect(tool.payload["status"]?.stringValue == "completed")
    #expect(read.items.last?.payload["text"]?.stringValue == "The directory is empty.")
    await h.stop()
  }

  /// The send's receipt can reach the coordinator after the turn's own events (CI's contended runners):
  /// the acknowledgement in the event stream comes first, so a turn that finished is still acknowledged
  /// and a request that opened still makes the turn wait for the user.
  @Test func aLateReceiptLosesNeitherTheAcknowledgementNorTheRequest() async throws {
    let h = try await Harness.start(adapterFactory: { connection, environment, version, secrets in
      LateReceiptAdapter(
        inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets))
    })
    let claude = try await h.addClaude()
    let thread = try await h.newThread(claude)
    let finishing = try await h.send(thread, "hello claude")
    #expect(finishing.submission == .acknowledged)
    #expect(finishing.status == .terminal)
    let asking = try await h.send(thread, "use a tool, quiet")
    #expect(asking.submission == .acknowledged)
    #expect(asking.status == .waitingForUser)
    let opened = try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.turnId == asking.id }
    let request = try #require(try opened.payload["runtimeRequest"]?.decode(RuntimeRequest.self))
    _ = try await h.client.request(
      RequestRespond.self, RequestRespond.Params(requestId: request.id, decision: .allowOnce),
      options: RequestOptions(operationId: UUID().uuidString))
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == asking.id }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    await h.stop()
  }

  /// Claude Code says nothing between the answer and the tool's result: the answer itself ends the wait.
  @Test func anAnsweredTurnIsRunningBeforeTheRuntimeSaysSo() async throws {
    let h = try await Harness.start()
    let claude = try await h.addClaude()
    let thread = try await h.newThread(claude)
    let turn = try await h.send(thread, "use a tool, quiet")
    let opened = try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }
    let request = try #require(try opened.payload["runtimeRequest"]?.decode(RuntimeRequest.self))
    #expect(try await h.read(thread).turns.first?.status == .waitingForUser)
    _ = try await h.client.request(
      RequestRespond.self, RequestRespond.Params(requestId: request.id, decision: .allowOnce),
      options: RequestOptions(operationId: UUID().uuidString))
    #expect(try await h.read(thread).turns.first?.status == .running)
    let changed = try await h.events.waitFor {
      $0.kind == .turnStateChanged && $0.turnId == turn.id && $0.payload["source"]?.stringValue == "answer"
    }
    #expect(try changed.payload["turn"]?.decode(Turn.self).status == .running)
    _ = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    await h.stop()
  }

  /// The CLI's flag and a phone's relayed answer come here too: a wider allow on a request that
  /// offers none is refused before the adapter hears of it, and the request can still be answered.
  @Test func aWiderAllowOnARequestThatOffersNoneIsRefused() async throws {
    let h = try await Harness.start()
    let claude = try await h.addClaude()
    let thread = try await h.newThread(claude)
    let turn = try await h.send(thread, "use a tool")
    let opened = try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }
    let request = try #require(try opened.payload["runtimeRequest"]?.decode(RuntimeRequest.self))
    #expect(AllowScope(requestPayload: request.payload) == nil)
    do {
      _ = try await h.client.request(
        RequestRespond.self, RequestRespond.Params(requestId: request.id, decision: .allowAlways),
        options: RequestOptions(operationId: UUID().uuidString))
      Issue.record("a wider allow must be refused")
    } catch let error as WorkspaceError {
      #expect(error.code == .unsupportedCapability)
      #expect(error.message.hasPrefix("This request can be allowed once or denied"))
    }
    #expect(try await h.read(thread).requests.map(\.id) == [request.id])
    let answered = try await h.client.request(
      RequestRespond.self, RequestRespond.Params(requestId: request.id, decision: .allowOnce),
      options: RequestOptions(operationId: UUID().uuidString))
    #expect(answered.request.state == .resolved)
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    await h.stop()
  }

  @Test func claudeCrashIsScopedToItsThread() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let claude = try await h.addClaude()
    let codexThread = try await h.newThread(codex)
    let claudeThread = try await h.newThread(claude)
    let pending = try await h.send(codexThread, "please approve this")
    try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == codexThread.id }
    let crashed = try await h.send(claudeThread, "crash now")
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == crashed.id }
    #expect(finished.payload["outcome"]?.stringValue == "failed")
    let connections = try await h.client.request(ConnectionList.self, ConnectionList.Params())
    #expect(connections.connections.first { $0.id == codex.id }?.status == .ready)
    #expect(connections.connections.first { $0.id == claude.id }?.status == .ready)
    let codexRead = try await h.read(codexThread)
    #expect(codexRead.requests.count == 1)
    #expect(codexRead.turns.first { $0.id == pending.id }?.status == .waitingForUser)
    let claudeRead = try await h.read(claudeThread)
    #expect(claudeRead.turns[0].status == .terminal)
    #expect(claudeRead.turns[0].outcome == .failed)
    let again = try await h.send(claudeThread, "hello again")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == again.id }
    await h.stop()
  }

  /// The fake replays a turn recorded on Claude Code 2.1.282 in which one `Agent` call ran two tools:
  /// each child row is stored once and names the call, after the turn and after a reconcile (history
  /// holds the parent's lines only, so the children are live rows no snapshot names).
  @Test func aSubAgentsStepsAreRowsThatNameTheCall() async throws {
    let call = "toolu_01MYgoiNaRXENvWnkmFHm6m3"
    let children = ["toolu_01AYqQZFiYBu9gBzJMaJ4JqG", "toolu_01TUgdc6SEEu9HLJuG6paxPJ"]
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addClaude())
    let turn = try await h.send(thread, "run a subagent")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }

    func check(_ items: [DisplayItem]) {
      #expect(items.filter { $0.type == "toolUse" }.count == 3)
      #expect(items.filter { $0.nativeItemId == call }.count == 1)
      #expect(items.first { $0.nativeItemId == call }?.payload["parentNativeItemId"] == nil)
      for child in children {
        let rows = items.filter { $0.nativeItemId == child }
        #expect(rows.count == 1)
        #expect(rows.first?.payload["parentNativeItemId"]?.stringValue == call)
        #expect(rows.first?.payload["status"]?.stringValue == "completed")
      }
      #expect(
        !items.contains {
          $0.type == "userMessage" && $0.payload["text"]?.stringValue?.hasPrefix("In the directory") == true
        })
    }
    let items = try await h.read(thread).items
    check(items)
    let merged = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    check(merged.items)
    #expect(merged.items.map(\.id).sorted() == items.map(\.id).sorted())
    await h.stop()
  }
}

/// A Claude thread beside folders of its environment: the fake's log shows what each turn handed it.
@Suite(.serialized) struct ClaudeTurnOptionsTests {
  private struct Rig {
    let h: Harness
    let claude: Connection
    let thread: ConversationThread
    let log: String
    let folderB: String

    static func start() async throws -> Rig {
      let base = NSTemporaryDirectory() + "b4t-\(UUID().uuidString.prefix(8))"
      try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
      let log = base + "/fake-claude.log"
      let h = try await Harness.start(
        extraEnvironment: ["FAKE_CLAUDE_LOG": log])
      let claude = try await h.addClaude()
      let thread = try await h.newThread(claude)
      let rig = Rig(h: h, claude: claude, thread: thread, log: log, folderB: try folder(base, "b"))
      // B joins the thread's environment (automatic until it gains a folder).
      try await rig.addFolder(rig.folderB)
      return rig
    }

    static func folder(_ base: String, _ name: String) throws -> String {
      let path = base + "/" + name
      try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
      return path
    }

    func addFolder(_ path: String) async throws {
      _ = try await h.client.request(
        EnvironmentUpdate.self,
        EnvironmentUpdate.Params(environmentId: try #require(thread.environmentId), addFolders: [path]),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    }

    func finishedTurn(_ text: String) async throws {
      let turn = try await h.send(thread, text)
      try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    }

    /// The fake's log, one JSON object per line.
    func lines() throws -> [[String: JSONValue]] {
      let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
      return try text.split(separator: "\n").map {
        try JSONDecoder().decode([String: JSONValue].self, from: Data($0.utf8))
      }
    }

    func launches() throws -> [[String]] {
      try lines().compactMap { $0["argv"]?.arrayValue?.compactMap(\.stringValue) }
    }

    /// Each folder list the fake was sent (`apply_flag_settings`), in order.
    func folderLists() throws -> [[String]] {
      try lines().compactMap { line in
        guard line["control"]?.stringValue == "apply_flag_settings" else { return nil }
        return line["request"]?["settings"]?["permissions"]?["additionalDirectories"]?.arrayValue?
          .compactMap(\.stringValue)
      }
    }
  }

  @Test func turnsAttachTheEnvironmentsOtherFolders() async throws {
    let rig = try await Rig.start()
    try await rig.finishedTurn("hello")
    #expect(try rig.folderLists().last == [SessionService.canonicalDirectory(rig.folderB)])
    #expect(
      !(try rig.folderLists().flatMap { $0 }).contains(SessionService.canonicalDirectory(rig.h.workDir)))
    #expect(try rig.launches().allSatisfy { !$0.contains("--add-dir") })
    await rig.h.stop()
  }

  @Test func aFolderAddedLaterReachesTheNextTurn() async throws {
    let rig = try await Rig.start()
    try await rig.finishedTurn("hello")
    let folderC = try Rig.folder((rig.folderB as NSString).deletingLastPathComponent, "c")
    try await rig.addFolder(folderC)
    try await rig.finishedTurn("hello again")
    // One launch: a changed folder list goes to the live process, not by a restart.
    #expect(try rig.launches().count == 1)
    let b = SessionService.canonicalDirectory(rig.folderB)
    let c = SessionService.canonicalDirectory(folderC)
    #expect(try rig.folderLists() == [[b], [b, c]])
    await rig.h.stop()
  }

  /// An environment folder gone from disk is not handed to the runtime; the folders still there are.
  @Test func aFolderGoneFromDiskIsLeftOut() async throws {
    let rig = try await Rig.start()
    let folderC = try Rig.folder((rig.folderB as NSString).deletingLastPathComponent, "c")
    try await rig.addFolder(folderC)
    try FileManager.default.removeItem(atPath: folderC)
    try await rig.finishedTurn("hello")
    #expect(try rig.folderLists().last == [SessionService.canonicalDirectory(rig.folderB)])
    await rig.h.stop()
  }

  @Test func aChangeDuringATurnAppliesToTheNextTurn() async throws {
    let rig = try await Rig.start()
    let held = try await rig.h.send(rig.thread, "hang around")
    _ = try await rig.h.client.request(
      ThreadUpdate.self, ThreadUpdate.Params(threadId: rig.thread.id, permission: "plan"),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    _ = try await rig.h.client.request(
      TurnInterrupt.self, TurnInterrupt.Params(threadId: rig.thread.id),
      options: RequestOptions(operationId: UUID().uuidString))
    try await rig.h.events.waitFor { $0.kind == .turnFinished && $0.turnId == held.id }
    #expect(try rig.lines().allSatisfy { $0["control"]?.stringValue != "set_permission_mode" })

    try await rig.finishedTurn("next")
    let order = try rig.lines().compactMap { line -> String? in
      if let control = line["control"]?.stringValue { return control }
      return line["user"]?.stringValue
    }
    #expect(order.suffix(2) == ["set_permission_mode", "next"])
    await rig.h.stop()
  }
}

/// `thread.start` from the Mac's own app, over the local socket: no environment is required, and the thread
/// starts with the model, permission, and title it was given.
@Suite(.serialized) struct LocalThreadStartTests {
  private func start(
    _ h: Harness, _ params: ThreadStart.Params, operationId: String = UUID().uuidString
  ) async throws -> ThreadStart.Result {
    try await h.client.request(
      ThreadStart.self, params, options: RequestOptions(operationId: operationId, timeout: .seconds(30)))
  }

  @Test func localThreadStartCreatesThreadAndTurn() async throws {
    let base = NSTemporaryDirectory() + "b4t-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    let log = base + "/fake-claude.log"
    let h = try await Harness.start(
      extraEnvironment: ["FAKE_CLAUDE_LOG": log])
    let claude = try await h.addClaude()
    let environment = try await h.client.request(
      EnvironmentCreate.self, EnvironmentCreate.Params(name: "App", folders: [h.workDir]),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
    ).environment
    let threadId = UUID().uuidString.lowercased()
    let started = try await start(
      h,
      ThreadStart.Params(
        threadId: threadId, environmentId: environment.id, connectionId: claude.id, folder: h.workDir,
        text: "Fix the login bug\nIt fails after a restart.", model: "sonnet", permission: "plan"))
    #expect(started.thread.id == threadId)
    #expect(started.thread.environmentId == environment.id)
    #expect(started.thread.model == "sonnet" && started.thread.permission == "plan")
    #expect(started.thread.title == "Fix the login bug")
    #expect(started.turn.threadId == threadId)
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == started.turn.id }
    let read = try await h.read(started.thread)
    #expect(read.thread.model == "sonnet" && read.thread.permission == "plan")
    #expect(read.turns.map(\.id) == [started.turn.id])

    // Claude launched with the choices, so no control request had to correct them.
    let lines = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").map {
      try JSONDecoder().decode([String: JSONValue].self, from: Data($0.utf8))
    }
    let launches = lines.compactMap { $0["argv"]?.arrayValue?.compactMap(\.stringValue) }
    #expect(launches.count == 1)
    let argv = try #require(launches.first)
    #expect(argv.contains("--model=sonnet"))
    #expect(zip(argv, argv.dropFirst()).contains { $0 == "--permission-mode" && $1 == "plan" })
    let controls = lines.compactMap { $0["control"]?.stringValue }
    #expect(!controls.contains("set_model") && !controls.contains("set_permission_mode"))
    await h.stop()
  }

  @Test func localThreadStartIsIdempotentPerOperation() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let operationId = UUID().uuidString
    let params = ThreadStart.Params(
      threadId: UUID().uuidString.lowercased(), connectionId: codex.id, folder: h.workDir, text: "hi")
    let first = try await start(h, params, operationId: operationId)
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == first.turn.id }
    let again = try await start(h, params, operationId: operationId)
    // Past the router's own replay: the service finds the turn this operation already made.
    let direct = try await h.coordinator.sessions.threadStart(
      params, operationId: operationId, fromAnotherDevice: false)
    for result in [again, direct] {
      #expect(result.thread.id == first.thread.id)
      #expect(result.turn.id == first.turn.id)
    }
    let db = h.coordinator.database
    #expect(try db.listThreads(ThreadFilter(includeArchived: true)).map(\.id) == [first.thread.id])
    #expect(try db.turns(threadId: first.thread.id).count == 1)
    await h.stop()
  }

  @Test func aChosenFolderWithoutAEnvironmentGetsAnAutomaticEnvironment() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let fresh = h.workDir + "/fresh"
    try FileManager.default.createDirectory(atPath: fresh, withIntermediateDirectories: true)
    let db = h.coordinator.database
    #expect(try db.environment(folderPath: SessionService.canonicalDirectory(fresh)) == nil)
    let started = try await start(
      h,
      ThreadStart.Params(
        threadId: UUID().uuidString.lowercased(), connectionId: codex.id, folder: fresh, text: "hi"))
    let environment = try #require(try db.environment(folderPath: SessionService.canonicalDirectory(fresh)))
    #expect(started.thread.environmentId == environment.id)
    #expect(!environment.manual)
    #expect(environment.folders.map(\.path) == [SessionService.canonicalDirectory(fresh)])
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == started.turn.id }
    await h.stop()
  }

  @Test func localThreadStartRefusesHistoricalAndDormantProfiles() async throws {
    let witness = HistoricalFactoryWitness()
    let secrets = FixtureCredentialStore()
    let h = try await Harness.start(secretStore: secrets, adapterFactory: witness.makeFactory())
    let db = h.coordinator.database
    let remote = try HistoricalCoordinatorFixture.seedEarlierConnection(db, mode: .remote)
    let dormant = try HistoricalCoordinatorFixture.seedDormantConnection(db)
    let folders = try db.listAppFolders()
    for connection in [remote, dormant] {
      let id = UUID().uuidString.lowercased()
      do {
        _ = try await start(h, .init(threadId: id, connectionId: connection.id, text: "never dispatch"))
        Issue.record("Unavailable profiles cannot start local conversations.")
      } catch let error as WorkspaceError {
        #expect(error.code == .unsupportedCapability)
        if connection.kind == .b4 {
          #expect(error.details?["reason"]?.stringValue == "agent_protocol_cutover")
        } else {
          #expect(error.message == "Agent Protocol execution is not available in this build.")
        }
      }
      #expect(try db.thread(id: id) == nil)
      #expect(try db.turns(threadId: id).isEmpty)
    }
    #expect(try db.listThreads().isEmpty)
    #expect(try db.listAppFolders() == folders)
    #expect(witness.count == 0)
    #expect(await secrets.reads == 0)
    await h.stop()
  }

  @Test func localThreadStartRefusesAnotherRuntimesPermissionAndB4Choices() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let b4 = try HistoricalCoordinatorFixture.seedEarlierConnection(h.coordinator.database)
    let refused: [(ThreadStart.Params, String)] = [
      (
        ThreadStart.Params(
          threadId: UUID().uuidString.lowercased(), connectionId: codex.id, folder: h.workDir, text: "hi",
          permission: "plan"),
        "unknown_permission"
      ),
      (
        ThreadStart.Params(
          threadId: UUID().uuidString.lowercased(), connectionId: b4.id, text: "hi", model: "opus"),
        "agent_protocol_cutover"
      ),
    ]
    for (params, reason) in refused {
      do {
        _ = try await start(h, params)
        Issue.record("expected \(reason)")
      } catch let error as WorkspaceError {
        #expect(error.code == (params.connectionId == b4.id ? .unsupportedCapability : .protocolInvalid))
        #expect(error.details?["reason"]?.stringValue == reason)
      }
      #expect(try h.coordinator.database.thread(id: params.threadId) == nil)
    }
    await h.stop()

  }
}

/// A Codex or Claude thread started with no folder: the coordinator makes one under `threadFoldersDir`,
/// records it, and the thread has no environment.
@Suite(.serialized) struct NoFolderStartTests {
  private func start(
    _ h: Harness, _ params: ThreadStart.Params, operationId: String = UUID().uuidString
  ) async throws -> ThreadStart.Result {
    try await h.client.request(
      ThreadStart.self, params, options: RequestOptions(operationId: operationId, timeout: .seconds(30)))
  }

  private func root(_ h: Harness) -> String { h.coordinator.paths.threadFoldersDir }

  /// The root's entries; none when the root was never made.
  private func entries(_ h: Harness) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: root(h))) ?? []
  }

  private static func utcDate(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }

  private static func mode(_ path: String) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
  }

  /// The thread's folder is the recorded app folder, a mode-0700 directory under the root named
  /// `<UTC date>-<first 8 characters of the thread id>`.
  private func expectAppFolder(
    _ h: Harness, _ thread: ConversationThread, before: Date, after: Date
  ) throws -> String {
    let path = try #require(thread.context)
    let recorded = try #require(try h.coordinator.database.appFolder(threadId: thread.id))
    #expect(recorded.path == path)
    #expect((path as NSString).deletingLastPathComponent == SessionService.canonicalDirectory(root(h)))
    let names = [before, after].map { "\(Self.utcDate($0))-\(thread.id.prefix(8))" }
    #expect(names.contains((path as NSString).lastPathComponent))
    var isDirectory: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue)
    #expect(try Self.mode(path) == 0o700)
    #expect(try Self.mode(root(h)) == 0o700)
    #expect(thread.environmentId == nil)
    return path
  }

  /// The runtimes that start a thread in a folder, so a no-folder test runs against both fakes.
  enum Runtime: CaseIterable, Sendable {
    case codex, claude

    func add(_ h: Harness) async throws -> Connection {
      switch self {
      case .codex: try await h.addCodex()
      case .claude: try await h.addClaude()
      }
    }
  }

  @Test(arguments: Runtime.allCases)
  func aStartWithNoFolderMakesOneAndHasNoEnvironment(_ runtime: Runtime) async throws {
    let h = try await Harness.start()
    let connection = try await runtime.add(h)
    let before = Date()
    let started = try await start(
      h, ThreadStart.Params(threadId: UUID().uuidString.lowercased(), connectionId: connection.id, text: "hi")
    )
    let path = try expectAppFolder(h, started.thread, before: before, after: Date())
    #expect(try h.coordinator.database.listEnvironments().isEmpty)
    #expect(try await h.coordinator.sessions.appFolder(forThread: started.thread.id) == path)
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == started.turn.id }
    await h.stop()
  }

  @Test func aRelayedStartWithNoEnvironmentIsAccepted() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let before = Date()
    let started = try await h.coordinator.sessions.threadStart(
      ThreadStart.Params(threadId: UUID().uuidString.lowercased(), connectionId: codex.id, text: "hi"),
      operationId: UUID().uuidString, fromAnotherDevice: true)
    _ = try expectAppFolder(h, started.thread, before: before, after: Date())
    #expect(try h.coordinator.database.listEnvironments().isEmpty)
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == started.turn.id }
    await h.stop()
  }

  @Test func aRelayedStartWithAFolderAndNoEnvironmentIsRefused() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let threadId = UUID().uuidString.lowercased()
    do {
      _ = try await h.coordinator.sessions.threadStart(
        ThreadStart.Params(threadId: threadId, connectionId: codex.id, folder: h.workDir, text: "hi"),
        operationId: UUID().uuidString, fromAnotherDevice: true)
      Issue.record("expected environment_missing")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
      #expect(error.details?["reason"]?.stringValue == "environment_missing")
    }
    #expect(try h.coordinator.database.thread(id: threadId) == nil)
    #expect(entries(h).isEmpty)
    await h.stop()
  }

  @Test func retryingANoFolderStartMakesNoSecondFolder() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let db = h.coordinator.database
    let params = ThreadStart.Params(
      threadId: UUID().uuidString.lowercased(), connectionId: codex.id, text: "hi")
    // Refused while the connection is off, then started under a new command id, then that command again.
    _ = try db.updateConnection(id: codex.id) { $0.enabled = false }
    do {
      _ = try await start(h, params)
      Issue.record("expected connection_not_ready")
    } catch let error as WorkspaceError {
      #expect(error.details?["reason"]?.stringValue == "connection_not_ready")
    }
    _ = try db.updateConnection(id: codex.id) { $0.enabled = true }
    let operationId = UUID().uuidString
    let first = try await start(h, params, operationId: operationId)
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == first.turn.id }
    let again = try await start(h, params, operationId: operationId)
    let direct = try await h.coordinator.sessions.threadStart(
      params, operationId: operationId, fromAnotherDevice: false)
    for result in [again, direct] {
      #expect(result.thread.id == first.thread.id)
      #expect(result.thread.context == first.thread.context)
      #expect(result.turn.id == first.turn.id)
    }
    #expect(entries(h).count == 1)
    #expect(try db.listAppFolders().map(\.path) == [try #require(first.thread.context)])
    await h.stop()
  }

  @Test func aStartRefusedBeforeTheThreadLeavesNoFolder() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    _ = try h.coordinator.database.updateConnection(id: codex.id) { $0.status = .offline }
    let threadId = UUID().uuidString.lowercased()
    do {
      _ = try await start(h, ThreadStart.Params(threadId: threadId, connectionId: codex.id, text: "hi"))
      Issue.record("expected connection_not_ready")
    } catch let error as WorkspaceError {
      #expect(error.details?["reason"]?.stringValue == "connection_not_ready")
    }
    #expect(try h.coordinator.database.thread(id: threadId) == nil)
    #expect(entries(h).isEmpty)
    #expect(try h.coordinator.database.listAppFolders().isEmpty)
    await h.stop()
  }

  /// A start whose session cannot be created takes back the folder it made, and its record.
  @Test func aStartWhoseSessionFailsLeavesNoFolder() async throws {
    let h = try await Harness.start(extraEnvironment: ["FAKE_CODEX_START_FAIL": "1"])
    let codex = try await h.addCodex()
    let threadId = UUID().uuidString.lowercased()
    await #expect(throws: WorkspaceError.self) {
      _ = try await start(h, ThreadStart.Params(threadId: threadId, connectionId: codex.id, text: "hi"))
    }
    #expect(try h.coordinator.database.thread(id: threadId) == nil)
    #expect(entries(h).isEmpty)
    #expect(try h.coordinator.database.listAppFolders().isEmpty)
    await h.stop()
  }

  /// A folder something wrote into before the session failed is never removed: the folder and the file
  /// stay, and so does its record, so it is still known as a folder the app made.
  @Test func aStartWhoseSessionFailsAfterAFileWasWrittenKeepsTheFolder() async throws {
    let h = try await Harness.start(extraEnvironment: ["FAKE_CODEX_START_FAIL": "write"])
    let codex = try await h.addCodex()
    let threadId = UUID().uuidString.lowercased()
    await #expect(throws: WorkspaceError.self) {
      _ = try await start(h, ThreadStart.Params(threadId: threadId, connectionId: codex.id, text: "hi"))
    }
    #expect(try h.coordinator.database.thread(id: threadId) == nil)
    let recorded = try #require(try h.coordinator.database.appFolder(threadId: threadId))
    #expect(try FileManager.default.contentsOfDirectory(atPath: recorded.path) == ["left-behind.txt"])
    #expect(entries(h) == [(recorded.path as NSString).lastPathComponent])
    await h.stop()
  }

  @Test func backfillLeavesAppFolderThreadsWithoutAnEnvironment() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let started = try await start(
      h, ThreadStart.Params(threadId: UUID().uuidString.lowercased(), connectionId: codex.id, text: "hi"))
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == started.turn.id }
    #expect(try await h.coordinator.environments.backfill() == 0)
    #expect(try h.coordinator.database.thread(id: started.thread.id)?.environmentId == nil)
    #expect(try h.coordinator.database.listEnvironments().isEmpty)
    await h.stop()
  }

  @Test func sendingToAThreadWhoseFolderIsGoneSaysSo() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let started = try await start(
      h, ThreadStart.Params(threadId: UUID().uuidString.lowercased(), connectionId: codex.id, text: "hi"))
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == started.turn.id }
    let path = try #require(started.thread.context)
    try FileManager.default.removeItem(atPath: path)
    let turnsBefore = try h.coordinator.database.turns(threadId: started.thread.id)
    do {
      _ = try await h.send(started.thread, "still there?")
      Issue.record("expected folder_gone")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
      #expect(error.details?["reason"]?.stringValue == "folder_gone")
      #expect(error.details?["folder"]?.stringValue == path)
    }
    #expect(try h.coordinator.database.turns(threadId: started.thread.id) == turnsBefore)
    await h.stop()
  }

  @Test(arguments: Runtime.allCases)
  func aThreadWhoseFolderIsGoneStillReads(_ runtime: Runtime) async throws {
    let h = try await Harness.start()
    let connection = try await runtime.add(h)
    let started = try await start(
      h, ThreadStart.Params(threadId: UUID().uuidString.lowercased(), connectionId: connection.id, text: "hi")
    )
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == started.turn.id }
    let cached = try await h.read(started.thread).items
    #expect(!cached.isEmpty)
    try FileManager.default.removeItem(atPath: try #require(started.thread.context))
    let read = try await h.read(started.thread)
    #expect(read.items == cached)
    #expect(read.turns.map(\.id) == [started.turn.id])
    await h.stop()
  }

  /// A folder already at the short name is never adopted: the thread gets `<date>-<whole id>`. A recorded
  /// folder removed since is made again at the same path.
  @Test func anExistingFolderIsNotAdoptedAndAGoneOneIsMadeAgain() async throws {
    let h = try await Harness.start()
    let sessions = h.coordinator.sessions
    let threadId = UUID().uuidString.lowercased()
    let date = Self.utcDate(Date())
    let taken = root(h) + "/\(date)-\(threadId.prefix(8))"
    try FileManager.default.createDirectory(atPath: taken, withIntermediateDirectories: true)
    try Data("theirs".utf8).write(to: URL(fileURLWithPath: taken + "/file.txt"))
    let path = try await sessions.appFolder(forThread: threadId)
    #expect((path as NSString).lastPathComponent == "\(date)-\(threadId)")
    #expect(try FileManager.default.contentsOfDirectory(atPath: taken) == ["file.txt"])
    try FileManager.default.removeItem(atPath: path)
    #expect(try await sessions.appFolder(forThread: threadId) == path)
    var isDirectory: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue)
    #expect(try h.coordinator.database.listAppFolders().map(\.path) == [path])
    await h.stop()
  }

  @Test func threadCreateWithNoWorkingDirectoryMakesAnAppFolder() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let before = Date()
    let thread = try await h.client.request(
      ThreadCreate.self, ThreadCreate.Params(connectionId: codex.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
    ).thread
    _ = try expectAppFolder(h, thread, before: before, after: Date())
    #expect(try h.coordinator.database.listEnvironments().isEmpty)
    await h.stop()
  }
}

@Suite(.serialized) struct B4SessionServiceTests {
  @Test func runsCurrentConversationBesideUnchangedHistoricalCache() async throws {
    let witness = HistoricalFactoryWitness()
    let h = try await Harness.start(
      adapterFactory: witness.makeFactory())
    let codex = try await h.addCodex()
    let b4 = try HistoricalCoordinatorFixture.seedEarlierConnection(h.coordinator.database)
    let history = try HistoricalCoordinatorFixture.seedEarlierConversation(
      h.coordinator.database, connection: b4)
    let thread = try await h.newThread(codex)
    let retainedFacts1 = thread.nativeThreadId == history.thread.nativeThreadId
    #expect(retainedFacts1)
    #expect(thread.nativeScope != history.thread.nativeScope)
    let turn = try await h.send(thread, "hello there")
    #expect(turn.submission == .acknowledged)
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    #expect(finished.threadId == thread.id)
    let deltas = await h.events.events.map(\.event).filter {
      $0.kind == .messageDelta && $0.threadId == thread.id
    }
    #expect(deltas.map { $0.payload["delta"]?.stringValue ?? "" }.joined() == "Hello from fake Codex.")
    let read = try await h.read(thread)
    #expect(read.turns.count == 1)
    #expect(read.turns[0].outcome == .completed)
    #expect(read.turns[0].nativeTurnId == "turn_1")
    #expect(read.items.map(\.role) == [.user, .assistant])
    #expect(read.items[0].payload["text"]?.stringValue == "hello there")
    #expect(read.items[1].payload["text"]?.stringValue == "Hello from fake Codex.")
    #expect(read.items[1].turnId == turn.id)
    #expect(read.requests.isEmpty)
    let cached = try await h.read(history.thread)
    let retainedFacts2 = cached.items == history.items
    #expect(retainedFacts2)
    let retainedFacts3 = cached.turns == history.turns
    #expect(retainedFacts3)
    try await HistoricalCoordinatorFixture.expectCutover {
      _ = try await h.send(history.thread, "never dispatch")
    }
    let unchanged =
      try HistoricalCoordinatorFixture.snapshot(h.coordinator.database, threadId: history.thread.id)
      == history
    #expect(unchanged)
    let listed = try await h.client.request(ThreadList.self, .init())
    #expect(Set(listed.threads.map(\.id)) == [thread.id, history.thread.id])
    #expect(witness.count == 0)
    await h.stop()
  }

  @Test func threadUpdateRefusesAModelOrPermissionOnAB4Thread() async throws {
    let h = try await Harness.start()
    let b4 = try HistoricalCoordinatorFixture.seedEarlierConnection(h.coordinator.database)
    let history = try HistoricalCoordinatorFixture.seedEarlierConversation(
      h.coordinator.database, connection: b4)
    let thread = history.thread
    for params in [
      ThreadUpdate.Params(threadId: thread.id, model: "opus"),
      ThreadUpdate.Params(threadId: thread.id, permission: "plan"),
    ] {
      do {
        _ = try await h.client.request(
          ThreadUpdate.self, params,
          options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
        Issue.record("expected a refusal")
      } catch let error as WorkspaceError {
        #expect(error.code == .protocolInvalid)
        #expect(error.details?["reason"]?.stringValue == "not_supported_for_b4")
      }
    }
    let unchanged =
      try HistoricalCoordinatorFixture.snapshot(h.coordinator.database, threadId: thread.id) == history
    #expect(unchanged)
    await h.stop()

  }

  @Test func historicalPermissionRemainsPendingWhenActionsRefuse() async throws {
    let witness = HistoricalFactoryWitness()
    let h = try await Harness.start(adapterFactory: witness.makeFactory())
    let b4 = try HistoricalCoordinatorFixture.seedEarlierConnection(h.coordinator.database)
    let history = try HistoricalCoordinatorFixture.seedEarlierConversation(
      h.coordinator.database, connection: b4, status: .waitingForUser)
    let request = try #require(history.requests.first)
    #expect(request.kind == .commandApproval)
    #expect(request.payload["request"]?["command"]?.stringValue == "rm -rf tmp")
    let read = try await h.read(history.thread)
    #expect(read.turns[0].status == .waitingForUser)
    #expect(read.requests.map(\.id) == [request.id])
    for decision in [RuntimeDecision.allowOnce, .deny] {
      try await HistoricalCoordinatorFixture.expectCutover {
        _ = try await h.client.request(
          RequestRespond.self, .init(requestId: request.id, decision: decision),
          options: RequestOptions(operationId: UUID().uuidString))
      }
    }
    do {
      _ = try await h.client.request(
        RequestRespond.self, .init(requestId: request.id, decision: .allowAlways),
        options: RequestOptions(operationId: UUID().uuidString))
      Issue.record("A historical request without a wider scope must refuse wider permission.")
    } catch let error as WorkspaceError {
      #expect(error.code == .unsupportedCapability)
      #expect(
        error.message
          == "This request can be allowed once or denied; its runtime offers nothing wider for it.")
    }
    try await HistoricalCoordinatorFixture.expectCutover {
      _ = try await h.send(history.thread, "never dispatch")
    }
    try await HistoricalCoordinatorFixture.expectCutover {
      _ = try await h.client.request(
        TurnInterrupt.self, .init(threadId: history.thread.id),
        options: RequestOptions(operationId: UUID().uuidString))
    }
    let unchanged =
      try HistoricalCoordinatorFixture.snapshot(h.coordinator.database, threadId: history.thread.id)
      == history
    #expect(unchanged)
    #expect(witness.count == 0)
    // Actual approval/duplicate-race/terminal positives remain in answersAnApprovalExactlyOnce,
    // simultaneousAnswersReachTheRuntimeOnce and answersAClaudeToolPermissionThroughTheCoordinator.
    await h.stop()
  }

  @Test func credentialAddIsReferenceOnlyAndLegacyAdmissionNeverReadsIt() async throws {
    let secrets = FixtureCredentialStore()
    let witness = HistoricalFactoryWitness()
    let h = try await Harness.start(secretStore: secrets, adapterFactory: witness.makeFactory())
    let stored = try await h.client.request(
      CredentialAdd.self, .init(label: "fixture endpoint", value: "s3cret"),
      options: RequestOptions(operationId: UUID().uuidString))
    #expect(stored.reference.hasPrefix("secret:"))
    #expect(stored.label == "fixture endpoint")
    #expect(await secrets.value(try #require(SecretRef(rawValue: stored.reference))) == "s3cret")
    for reference in [stored.reference, nil, "secret:missing"] {
      try await HistoricalCoordinatorFixture.expectCutover {
        _ = try await h.client.request(
          ConnectionAdd.self,
          .init(kind: .b4, url: "https://example.invalid", route: "/chat#agent", authReference: reference),
          options: RequestOptions(operationId: UUID().uuidString))
      }
    }
    let connections = try await h.client.request(ConnectionList.self, .init())
    #expect(connections.connections.isEmpty)
    let encoded = String(decoding: try JSONCoding.encoder.encode(stored), as: UTF8.self)
    #expect(!encoded.contains("s3cret"))
    #expect(await secrets.reads == 0)
    #expect(await secrets.removals == 0)
    #expect(witness.count == 0)
    _ = try HistoricalCoordinatorFixture.seedEarlierConnection(
      h.coordinator.database, authReference: stored.reference)
    let report = try await h.client.request(
      DiagnosticsRead.self, EmptyParams(), options: RequestOptions(timeout: .seconds(60)))
    let historical = try #require(report.runtimes.first { $0.kind == .b4 })
    #expect(historical.status == .unconfigured && historical.authStatus == .unknown)
    #expect(historical.message?.contains("read-only") == true)
    #expect(await secrets.reads == 0)
    await h.stop()
  }

  @Test func routeAndUrlProblemsAreReportedNotSilentlyDegraded() async throws {
    let h = try await Harness.start()
    for (url, route) in [
      ("https://example.invalid", "chat"), ("http://agent.example.com", "/chat#agent"), ("", "/chat#agent"),
      ("https://example.invalid", "/dispatch#workflow"),
    ] {
      do {
        _ = try await h.client.request(
          ConnectionAdd.self, ConnectionAdd.Params(kind: .b4, url: url, route: route),
          options: RequestOptions(operationId: UUID().uuidString))
        Issue.record("\(url) \(route) must be rejected")
      } catch let error as WorkspaceError {
        #expect(error.code == .unsupportedCapability)
        #expect(error.details?["reason"]?.stringValue == "agent_protocol_cutover")
      }
    }
    let codex = try await h.addCodex()
    do {
      _ = try await h.client.request(
        ThreadCreate.self,
        ThreadCreate.Params(connectionId: codex.id, workingDirectory: h.workDir + "/never-made"),
        options: RequestOptions(operationId: UUID().uuidString))
      Issue.record("a harness thread's directory must exist")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
    }
    #expect(try h.coordinator.database.listThreads().isEmpty)
    await h.stop()

  }

  @Test func parkedHistoricalFactsSurviveCoordinatorRestartWithoutReattachment() async throws {
    let witness = HistoricalFactoryWitness()
    let h = try await Harness.start(adapterFactory: witness.makeFactory())
    let connection = try HistoricalCoordinatorFixture.seedEarlierConnection(h.coordinator.database)
    let history = try HistoricalCoordinatorFixture.seedEarlierConversation(
      h.coordinator.database, connection: connection, status: .waitingForUser)
    let paths = h.coordinator.paths
    await h.stop()
    let back = try await Harness.start(paths: paths, adapterFactory: witness.makeFactory())
    let first = try await back.read(history.thread)
    let retainedFacts4 = first.turns == history.turns
    #expect(retainedFacts4)
    let retainedFacts5 = first.requests == history.requests
    #expect(retainedFacts5)
    _ = try await back.client.request(
      ThreadReconcile.self, .init(threadId: history.thread.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    try await HistoricalCoordinatorFixture.expectCutover {
      _ = try await back.client.request(
        RequestRespond.self, .init(requestId: history.requests[0].id, decision: .allowOnce),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    }
    let unchanged =
      try HistoricalCoordinatorFixture.snapshot(back.coordinator.database, threadId: history.thread.id)
      == history
    #expect(unchanged)
    #expect(witness.count == 0)
    #expect(!(await back.events.events.map(\.event)).contains { $0.kind == .runtimeRequestOpened })
    await back.stop()
  }
}

// MARK: - M5

@Suite(.serialized) struct ThreadOrganizationTests {
  /// Spec A05: rename, pin, archive/unarchive, title search, and draft state survive a restart.
  @Test func organizationAndDraftsSurviveACoordinatorRestart() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let first = try await h.newThread(connection)
    let second = try await h.newThread(connection)
    let mutation = { RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)) }
    _ = try await h.client.request(
      ThreadUpdate.self, ThreadUpdate.Params(threadId: first.id, title: "Release notes", pinned: true),
      options: mutation())
    _ = try await h.client.request(
      ThreadUpdate.self, ThreadUpdate.Params(threadId: second.id, archived: true), options: mutation())
    _ = try await h.client.request(
      DraftSave.self, DraftSave.Params(threadId: first.id, text: "unsent words"), options: mutation())
    try await h.events.waitFor {
      $0.kind == .threadUpdated && $0.threadId == second.id
        && ((try? $0.payload["thread"]?.decode(ConversationThread.self))?.archived ?? false)
    }
    let paths = h.coordinator.paths
    await h.stop()

    var env = ProcessInfo.processInfo.environment
    env["B4APP_NODE_PATH"] = "/nonexistent/node"
    guard
      case .running(let restarted) = try await Coordinator.startSignedIn(
        options: CoordinatorOptions(paths: paths, environment: env, secretStore: MemorySecretStore()))
    else { throw WorkspaceError(.internalError, "expected running") }
    let client = try await UnixSocketTransport.client(path: paths.socketPath)
    let visible = try await client.request(ThreadList.self, ThreadList.Params())
    #expect(visible.threads.map(\.id) == [first.id])
    #expect(visible.threads[0].title == "Release notes")
    #expect(visible.threads[0].pinned)
    let all = try await client.request(ThreadList.self, ThreadList.Params(includeArchived: true))
    #expect(Set(all.threads.map(\.id)) == [first.id, second.id])
    let searched = try await client.request(
      ThreadList.self, ThreadList.Params(includeArchived: true, query: "release"))
    #expect(searched.threads.map(\.id) == [first.id])
    let draft = try await client.request(DraftRead.self, DraftRead.Params(threadId: first.id)).draft
    #expect(draft?.text == "unsent words")
    let unarchived = try await client.request(
      ThreadUpdate.self, ThreadUpdate.Params(threadId: second.id, archived: false), options: mutation())
    #expect(!unarchived.thread.archived)
    let again = try await client.request(ThreadList.self, ThreadList.Params())
    #expect(Set(again.threads.map(\.id)) == [first.id, second.id])
    await client.close()
    await restarted.close()
  }

  @Test func threadUpdateStoresModelAndPermission() async throws {
    let h = try await Harness.start()
    let claude = try await h.addClaude()
    let thread = try await h.newThread(claude)
    #expect(thread.model == nil && thread.permission == nil)
    let updated = try await h.client.request(
      ThreadUpdate.self, ThreadUpdate.Params(threadId: thread.id, model: "opus", permission: "plan"),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
    ).thread
    #expect(updated.model == "opus" && updated.permission == "plan")
    let read = try await h.read(thread).thread
    #expect(read.model == "opus" && read.permission == "plan")
    await h.stop()
  }

  @Test func threadUpdateRefusesAnotherRuntimesPermission() async throws {
    let h = try await Harness.start()
    let claude = try await h.addClaude()
    let thread = try await h.newThread(claude)
    do {
      _ = try await h.client.request(
        ThreadUpdate.self, ThreadUpdate.Params(threadId: thread.id, permission: "full-access"),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
      Issue.record("expected a refusal")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
      #expect(error.details?["reason"]?.stringValue == "unknown_permission")
    }
    #expect(try await h.read(thread).thread.permission == nil)
    await h.stop()
  }

  /// The snapshot carries non-terminal turns so a fresh viewer can show per-thread state (spec 3.1).
  @Test func snapshotListsActiveTurns() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "hang around")
    let snapshot = try await h.client.request(EventsSnapshot.self, EmptyParams())
    #expect(snapshot.activeTurns.map(\.id) == [turn.id])
    #expect(snapshot.activeTurns.first?.threadId == thread.id)
    _ = try await h.client.request(
      TurnInterrupt.self, TurnInterrupt.Params(threadId: thread.id),
      options: RequestOptions(operationId: UUID().uuidString))
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let after = try await h.client.request(EventsSnapshot.self, EmptyParams())
    #expect(after.activeTurns.isEmpty)
    await h.stop()
  }

  /// A read holds at least what every event up to its position said, also while a turn runs, and a reconcile's
  /// answer does too.
  @Test func aReadHoldsWhatTheEventsUpToItsPositionSaid() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let sent = Task { try await h.send(thread, "hello") }
    var reads: [ThreadRead.Result] = []
    while await !h.events.events.contains(where: { $0.event.kind == .turnFinished }), reads.count < 500 {
      reads.append(try await h.read(thread))
    }
    _ = try await sent.value
    try await h.events.waitFor { $0.kind == .turnFinished }
    reads.append(try await h.read(thread))
    reads.append(
      try await h.client.request(
        ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))))
    let events = await h.events.events
    let said = try events.filter { $0.event.kind == .messageCompleted }.map {
      (sequence: $0.sequence, item: try #require($0.event.payload["displayItem"]).decode(DisplayItem.self))
    }
    let end = try #require(events.first { $0.event.kind == .turnFinished }?.sequence)
    #expect(said.count >= 2)
    for read in reads {
      let position = try #require(read.position)
      #expect(position.epoch == events.first?.epoch)
      for (sequence, item) in said where sequence <= position.sequence {
        #expect(read.items.first { $0.id == item.id }?.payload["text"] == item.payload["text"])
      }
      if end <= position.sequence { #expect(read.turns.last?.status == .terminal) }
    }
    #expect(reads.suffix(2).allSatisfy { ($0.position?.sequence ?? 0) >= end })
    await h.stop()
  }
}

@Suite(.serialized) struct ContinuityTests {
  private let mutation = { RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)) }

  /// A13 and A11: after a restart with the display cache gone, reconciliation rebuilds history from
  /// the runtime; with a partial cache it merges without duplicating the live rows.
  @Test func reconcileMergesNativeHistoryWithoutDuplicates() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "hello there")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let cached = try await h.read(thread).items
    #expect(cached.map(\.role) == [.user, .assistant])

    // Partial cache: the fixture's history (one earlier turn) goes before the live rows, nothing twice.
    let merged = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(merged.thread.continuity == .available)
    #expect(merged.items.map(\.nativeItemId) == ["u_h1", "a_h1", nil, cached[1].nativeItemId])
    #expect(merged.items.map(\.id)[2...] == cached.map(\.id)[...])
    #expect(merged.items.map(\.sequence) == [0, 1, 2, 3])
    #expect(merged.items.filter { $0.payload["text"]?.stringValue == "hello there" }.count == 1)
    let snapshotEvent = try await h.events.waitFor {
      $0.kind == .reconciliationSnapshot && $0.threadId == thread.id
    }
    #expect(snapshotEvent.payload["inserted"]?.numberValue == 2)

    // Lost cache: a restart with the items wiped rebuilds history on a plain read, and a repeated
    // reconcile changes nothing.
    let paths = h.coordinator.paths
    await h.stop()
    let restarted = try await Harness.start(paths: paths)
    _ = try restarted.coordinator.database.deleteDisplayItems(threadId: thread.id)
    let rebuilt = try await restarted.read(thread)
    #expect(rebuilt.items.map(\.nativeItemId) == ["u_h1", "a_h1"])
    #expect(rebuilt.items.allSatisfy { $0.provenance == .snapshot })
    let again = try await restarted.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(again.items.map(\.id) == rebuilt.items.map(\.id))
    await restarted.stop()
  }

  /// Claude Code's transcript names a row by the line's `uuid`, the stream by the message id: a
  /// reconcile of a finished turn must find each live row again and add nothing.
  @Test func reconcilingAClaudeThreadAddsNoSecondCopyOfItsRows() async throws {
    let h = try await Harness.start()
    let connection = try await h.addClaude()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "hello there")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let cached = try await h.read(thread).items
    #expect(cached.map(\.role) == [.user, .assistant])

    let merged = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(merged.thread.continuity == .available)
    #expect(merged.items.map(\.id) == cached.map(\.id))
    #expect(
      merged.items.map { $0.payload["text"]?.stringValue } == cached.map { $0.payload["text"]?.stringValue })
    let again = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(again.items.map(\.id) == cached.map(\.id))
    await h.stop()
  }

  /// A Claude Code thread rebuilt from history keeps its sub-agents' steps: Claude Code keeps them in
  /// `<session>/subagents/`, not in the session's transcript, and each names its call.
  @Test func aClaudeThreadFromHistoryKeepsItsSubAgentsSteps() async throws {
    let h = try await Harness.start()
    let connection = try await h.addClaude()
    let session = "44444444-4444-4444-8444-444444444444"
    let project = (h.workDir as NSString).deletingLastPathComponent + "/claude-environments/-history"
    let subagents = project + "/\(session)/subagents"
    try FileManager.default.createDirectory(atPath: subagents, withIntermediateDirectories: true)
    try [
      #"{"type":"user","uuid":"u1","message":{"role":"user","content":"count the files"}}"#,
      #"{"type":"assistant","uuid":"a1","message":{"id":"msg_1","role":"assistant","content":[{"type":"tool_use","id":"toolu_agent","name":"Agent","input":{"description":"Count files","prompt":"Count"}}]}}"#,
      #"{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_agent","content":"3 files"}]}}"#,
      #"{"type":"assistant","uuid":"a2","message":{"id":"msg_2","role":"assistant","content":[{"type":"text","text":"Three."}]}}"#,
    ].joined(separator: "\n").write(toFile: project + "/\(session).jsonl", atomically: true, encoding: .utf8)
    try [
      #"{"type":"user","uuid":"s1","isSidechain":true,"message":{"role":"user","content":"Count"}}"#,
      #"{"type":"assistant","uuid":"s2","isSidechain":true,"message":{"id":"msg_s","role":"assistant","content":[{"type":"tool_use","id":"toolu_ls","name":"Bash","input":{"command":"ls"}}]}}"#,
      #"{"type":"user","uuid":"s3","isSidechain":true,"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_ls","content":"a\nb\nc"}]}}"#,
    ].joined(separator: "\n").write(toFile: subagents + "/agent-x.jsonl", atomically: true, encoding: .utf8)
    try #"{"toolUseId":"toolu_agent","spawnDepth":1}"#.write(
      toFile: subagents + "/agent-x.meta.json", atomically: true, encoding: .utf8)
    let thread = try h.coordinator.database.insertThread(
      ConversationThread(
        id: "claude-history", connectionId: connection.id, nativeThreadId: session,
        nativeScope: "owner@example.com", title: "From history", context: h.workDir))

    let merged = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(merged.items.map(\.nativeItemId) == ["u1", "toolu_agent", "toolu_ls", "msg_2#0"])
    let step = try #require(merged.items.first { $0.nativeItemId == "toolu_ls" })
    #expect(step.payload["parentNativeItemId"]?.stringValue == "toolu_agent")
    #expect(step.payload["output"]?.stringValue == "a\nb\nc")
    await h.stop()
  }

  @Test func archivedSessionDoesNotBecomeMissingAndKeepsItsCachedMessage() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try h.coordinator.database.insertThread(
      ConversationThread(
        id: "archived-native", connectionId: connection.id, nativeThreadId: "thr_archived",
        nativeScope: "owner@example.com", title: "Archived in Codex", context: h.workDir))
    let draft = "continue this conversation"
    let failure = await #expect(throws: WorkspaceError.self) { _ = try await h.send(thread, draft) }
    #expect(failure?.code == .protocolInvalid)
    #expect(failure?.details?["cause"]?["reason"]?.stringValue == "native_session_archived")
    let read = try await h.read(thread)
    #expect(read.thread.continuity == .available)
    #expect(read.turns.last?.submission == .prepared)
    #expect(read.turns.last?.outcome == .failed)
    let item = try #require(read.items.first { $0.payload["text"]?.stringValue == draft })
    #expect(
      item.payload == [
        "text": .string(draft), "sendFailure": "native_session_archived", "sentWith": [:],
      ])
    #expect(item.turnId == read.turns.last?.id)
    let event = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == item.turnId }
    #expect(event.payload["sendFailure"]?.stringValue == "native_session_archived")
    await h.stop()
  }

  @Test func aThreadOpenElsewhereStaysAvailableAndKeepsItsMessage() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try h.coordinator.database.insertThread(
      ConversationThread(
        id: "busy-native", connectionId: connection.id, nativeThreadId: "thr_busy",
        nativeScope: "owner@example.com", title: "Open in another app", context: h.workDir))
    let draft = "continue this conversation"
    let failure = await #expect(throws: WorkspaceError.self) { _ = try await h.send(thread, draft) }
    #expect(failure?.code == .protocolInvalid)
    #expect(failure?.details?["cause"]?["reason"]?.stringValue == "native_session_busy")
    let read = try await h.read(thread)
    #expect(read.thread.continuity == .available)
    #expect(read.turns.last?.outcome == .failed)
    #expect(read.items.contains { $0.payload["text"]?.stringValue == draft })
    #expect(read.items.allSatisfy { $0.payload["sendFailure"] == nil })
    let recheck = await #expect(throws: WorkspaceError.self) {
      _ = try await h.client.request(
        ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    }
    #expect(recheck?.details?["reason"]?.stringValue == "native_session_busy")
    #expect(try h.coordinator.database.thread(id: thread.id)?.continuity == .available)
    await h.stop()
  }

  @Test func recheckingAnArchivedSessionRepairsAnObsoleteMissingState() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try h.coordinator.database.insertThread(
      ConversationThread(
        id: "legacy-missing", connectionId: connection.id, nativeThreadId: "thr_archived",
        nativeScope: "owner@example.com", title: "Wrongly missing", context: h.workDir))
    _ = try h.coordinator.database.updateThread(id: thread.id) { $0.continuity = .missing }
    _ = try h.coordinator.database.saveDraft(threadId: thread.id, text: "my unsent draft")
    for _ in 0..<2 {
      let failure = await #expect(throws: WorkspaceError.self) {
        _ = try await h.client.request(
          ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
      }
      #expect(failure?.details?["reason"]?.stringValue == "native_session_archived")
      #expect(try h.coordinator.database.thread(id: thread.id)?.continuity == .available)
    }
    #expect(try h.coordinator.database.turns(threadId: thread.id).isEmpty)
    #expect(try h.coordinator.database.draft(threadId: thread.id)?.text == "my unsent draft")
    await h.stop()
  }

  @Test func explicitRecoveryReportsUnrelatedResumeFailures() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try h.coordinator.database.insertThread(
      ConversationThread(
        id: "resume-fault", connectionId: connection.id, nativeThreadId: "thr_resume_fault",
        nativeScope: "owner@example.com", title: "Cannot read", context: h.workDir))
    let failure = await #expect(throws: WorkspaceError.self) {
      _ = try await h.client.request(
        ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    }
    #expect(failure?.code == .internalError)
    #expect(failure?.message == "failed to read session: permission denied")
    #expect(try h.coordinator.database.thread(id: thread.id)?.continuity == .available)
    #expect(try h.coordinator.database.turns(threadId: thread.id).isEmpty)
    await h.stop()
  }

  /// Spec 3.3: a missing native session keeps the cache, refuses continuation, and never claims a resume.
  @Test func missingNativeSessionIsReportedAndRefusesNewTurns() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try h.coordinator.database.insertThread(
      ConversationThread(
        id: "ghost", connectionId: connection.id, nativeThreadId: "thr_missing",
        nativeScope: "owner@example.com",
        title: "ghost", context: h.workDir))
    _ = try h.coordinator.database.insertTurn(
      Turn(
        id: "ghost-turn", threadId: thread.id, operationId: "ghost-op", nativeTurnId: "turn_0",
        status: .terminal,
        submission: .acknowledged, outcome: .completed))
    _ = try h.coordinator.database.upsertDisplayItem(
      threadId: thread.id, turnId: "ghost-turn", nativeItemId: nil, role: .user, type: "userMessage",
      payload: ["text": "from before"], provenance: .live)

    let read = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(read.thread.continuity == .missing)
    #expect(read.items.map { $0.payload["text"]?.stringValue } == ["from before"])
    try await h.events.waitFor {
      $0.kind == .threadUpdated && $0.threadId == thread.id
        && (try? $0.payload["thread"]?.decode(ConversationThread.self))?.continuity == .missing
    }
    do {
      _ = try await h.send(thread, "are you there")
      Issue.record("a missing native session must refuse new turns")
    } catch let error as WorkspaceError {
      #expect(error.code == .nativeSessionMissing)
      #expect(error.details?["reason"]?.stringValue == "missing")
    }
    #expect(try h.coordinator.database.turns(threadId: thread.id).count == 1)
    let plain = try await h.read(thread)
    #expect(plain.thread.continuity == .missing)
    await h.stop()
  }

  /// Spec 5.1: a connection that now presents another account keeps old threads readable but never
  /// retargets them; the original identity coming back restores continuity.
  @Test func identityChangeBlocksOldThreadsUntilTheIdentityReturns() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    #expect(thread.nativeScope == "owner@example.com")
    let turn = try await h.send(thread, "hello there")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let listed = try await h.client.request(ConnectionList.self, ConnectionList.Params())
    #expect(listed.connections[0].nativeScope == "owner@example.com")
    let paths = h.coordinator.paths
    await h.stop()

    let other = try await Harness.start(
      paths: paths, extraEnvironment: ["FAKE_CODEX_EMAIL": "other@example.com", "FAKE_CODEX_ID_PREFIX": "o"])
    let inspected = try await other.client.request(
      ConnectionInspect.self, ConnectionInspect.Params(connectionId: connection.id), options: mutation())
    #expect(inspected.connection.nativeScope == "other@example.com")
    let read = try await other.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(read.thread.continuity == .identityChanged)
    #expect(read.items.count == 2)
    do {
      _ = try await other.send(thread, "still me?")
      Issue.record("an identity change must refuse new turns on old threads")
    } catch let error as WorkspaceError {
      #expect(error.code == .identityChanged)
      #expect(error.details?["connectionScope"]?.stringValue == "other@example.com")
    }
    // A new thread on the same connection belongs to the new identity.
    let fresh = try await other.newThread(connection)
    #expect(fresh.nativeScope == "other@example.com")
    await other.stop()

    let back = try await Harness.start(paths: paths, extraEnvironment: ["FAKE_CODEX_ID_PREFIX": "b"])
    _ = try await back.client.request(
      ConnectionInspect.self, ConnectionInspect.Params(connectionId: connection.id), options: mutation())
    let restored = try await back.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(restored.thread.continuity == .available)
    let next = try await back.send(thread, "welcome back")
    try await back.events.waitFor { $0.kind == .turnFinished && $0.turnId == next.id }
    await back.stop()
  }
}

@Suite(.serialized) struct RecoveryTests {
  private let mutation = { RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)) }

  private func expectRefusal(
    _ body: () async throws -> Turn, code: ErrorCode, reason: String,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async -> WorkspaceError? {
    do {
      _ = try await body()
      Issue.record("expected \(code.rawValue) / \(reason)", sourceLocation: sourceLocation)
      return nil
    } catch let error as WorkspaceError {
      #expect(error.code == code, sourceLocation: sourceLocation)
      #expect(error.details?["reason"]?.stringValue == reason, sourceLocation: sourceLocation)
      return error
    } catch {
      Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
      return nil
    }
  }

  /// The per-directory lock (D-033, spec 10.1.5) is gone: a turn running in a folder does not keep
  /// another thread there from starting one. Only a thread's own active turn blocks it.
  @Test func twoThreadsMayRunInOneFolder() async throws {
    let h = try await Harness.start()
    let claude = try await h.addClaude()
    let first = try await h.newThread(claude)
    let second = try await h.newThread(claude)

    let running = try await h.send(first, "hang around")
    let beside = try await h.send(second, "me too")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == beside.id }
    #expect(try h.coordinator.database.turn(id: running.id)?.status != .terminal)
    // Claude Code steers a send during its turn (written to the running process): no second turn.
    let steered = try await h.send(first, "while it runs")
    #expect(steered.id == running.id)
    #expect(try h.coordinator.database.turns(threadId: first.id).count == 1)

    _ = try await h.client.request(
      TurnInterrupt.self, TurnInterrupt.Params(threadId: first.id), options: mutation())
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == running.id }
    #expect(try h.coordinator.database.turn(id: beside.id)?.outcome == .completed)
    await h.stop()
  }

  /// A12: a lost acknowledgement becomes an unknown submission; reconciliation is attempted and
  /// nothing is re-sent until the user abandons the turn. A lost response with a live stream still
  /// completes exactly once.
  @Test func lostAcknowledgementsAreNeverRetried() async throws {
    let h = try await Harness.start(extraEnvironment: ["B4APP_CODEX_REQUEST_TIMEOUT": "1"])
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)

    var swallowed: Turn?
    do {
      _ = try await h.send(thread, "please swallow this")
      Issue.record("a swallowed request must not look acknowledged")
    } catch let error as WorkspaceError {
      #expect(error.code == .submissionUnknown)
      swallowed = try h.coordinator.database.turn(id: error.details?["turnId"]?.stringValue ?? "")
    }
    let unknown = try #require(swallowed)
    #expect(unknown.status == .reconciling)
    #expect(unknown.submission == .unknown)
    let reconciled = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(reconciled.turns.first { $0.id == unknown.id }?.status == .reconciling)
    _ = await expectRefusal(
      { try await h.send(thread, "again?") }, code: .protocolInvalid, reason: "turn_active")
    let abandoned = try await h.client.request(
      TurnAbandon.self, TurnInterrupt.Params(threadId: thread.id), options: mutation())
    #expect(abandoned.turn.id == unknown.id)
    #expect(abandoned.turn.status == .terminal)
    #expect(abandoned.turn.outcome == .failed)
    let afterAbandon = try await h.read(thread)
    #expect(afterAbandon.items.last?.role == .system)
    #expect(afterAbandon.items.last?.type == "turnAbandoned")
    // With no turn active, there is nothing to abandon.
    do {
      _ = try await h.client.request(
        TurnAbandon.self, TurnInterrupt.Params(threadId: thread.id), options: mutation())
      Issue.record("abandon needs a reconciling turn")
    } catch let error as WorkspaceError {
      #expect(error.code == .notFound)
    }
    let late = try await h.send(thread, "late ack please")
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == late.id }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    let read = try await h.read(thread)
    #expect(read.turns.map(\.outcome) == [.failed, .completed])
    #expect(read.turns[1].submission == .acknowledged)
    #expect(read.turns[1].nativeTurnId == "turn_1")
    // The reconcile above merged the fixture's canned history (snapshot rows); the live turn produced
    // exactly one reply and its user message is cached once.
    #expect(read.items.filter { $0.role == .assistant && $0.provenance == .live }.count == 1)
    #expect(read.items.filter { $0.payload["text"]?.stringValue == "late ack please" }.count == 1)
    await h.stop()
  }
}

@Suite(.serialized) struct FailureTests {
  /// A15: an expired login during a turn is actionable: the turn fails with `auth_required`, the
  /// connection reports `required`, viewers get `connection.changed`, and nothing is re-sent.
  @Test func expiredLoginFlipsTheConnectionToAuthRequired() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    #expect(connection.authStatus == .authenticated)
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "signout now")
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(finished.payload["errorCode"]?.stringValue == "auth_required")
    let changed = try await h.events.waitFor {
      $0.kind == .connectionChanged && $0.connectionId == connection.id
        && $0.payload["authStatus"]?.stringValue == "required"
    }
    #expect(changed.payload["status"]?.stringValue == "ready")
    let listed = try await h.client.request(ConnectionList.self, ConnectionList.Params())
    #expect(listed.connections[0].authStatus == .required)
    #expect(listed.connections[0].status == .ready)
    let doctor = try await h.client.request(
      DiagnosticsRead.self, EmptyParams(), options: RequestOptions(timeout: .seconds(60)))
    #expect(doctor.recentErrors.contains { $0.code == "auth_required" && $0.scope.contains("Fake Codex") })
    #expect(try h.coordinator.database.turns(threadId: thread.id).count == 1)
    // A later successful turn restores the auth state through the normal path.
    let again = try await h.send(thread, "hello again")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == again.id }
    await h.stop()
  }

  /// A turn that completes shows the sign-in works: a connection marked `required` by an earlier
  /// failure is `authenticated` again, and viewers are told.
  @Test(arguments: ["codex", "claude"])
  func aCompletedTurnClearsSignInNeeded(kind: String) async throws {
    let h = try await Harness.start()
    let connection = kind == "codex" ? try await h.addCodex() : try await h.addClaude()
    let thread = try await h.newThread(connection)
    let failed = try await h.send(thread, kind == "codex" ? "signout now" : "fail now")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == failed.id }
    try await h.events.waitFor {
      $0.kind == .connectionChanged && $0.connectionId == connection.id
        && $0.payload["authStatus"]?.stringValue == "required"
    }
    let again = try await h.send(thread, "hello again")
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == again.id }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    // Stored by the time the turn's end is published.
    let listed = try await h.client.request(ConnectionList.self, ConnectionList.Params())
    #expect(listed.connections.first { $0.id == connection.id }?.authStatus == .authenticated)
    let told = await h.events.events.map(\.event).filter {
      $0.kind == .connectionChanged && $0.connectionId == connection.id
    }
    #expect(told.last?.payload["authStatus"]?.stringValue == "authenticated")
    await h.stop()
  }

  /// A wake or reconnect checks again a connection marked `required`, as it does an offline one, so
  /// a sign-in made outside the app (`claude auth login`, `codex login`) shows without a turn.
  @Test func aReconcileChecksSignInNeededAgain() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    _ = try h.coordinator.database.updateConnection(id: connection.id) { $0.authStatus = .required }
    let result = try await h.client.request(
      WorkspaceReconcile.self, .init(reason: "test-wake"),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(60)))
    #expect(result.connectionsRechecked == 1)
    let listed = try await h.client.request(ConnectionList.self, ConnectionList.Params())
    #expect(listed.connections.first { $0.id == connection.id }?.authStatus == .authenticated)
    await h.stop()
  }

  /// A15: an allowance failure is recorded with the connection's label and never retried.
  @Test func allowanceFailuresAreRecordedNotRetried() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "fail please")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let doctor = try await h.client.request(
      DiagnosticsRead.self, EmptyParams(), options: RequestOptions(timeout: .seconds(60)))
    #expect(
      doctor.recentErrors.contains { $0.code == "allowance_exceeded" && $0.scope.contains("Fake Codex") })
    let listed = try await h.client.request(ConnectionList.self, ConnectionList.Params())
    #expect(listed.connections[0].authStatus == .authenticated)
    #expect(try h.coordinator.database.turns(threadId: thread.id).count == 1)
    await h.stop()
  }
}

@Suite(.serialized) struct LifecycleTests {
  private let mutation = { RequestOptions(operationId: UUID().uuidString, timeout: .seconds(120)) }

  /// Spec 10.3 Quit: local work is named and can be stopped; attached and remote runs are detached,
  /// never cancelled by the app.
  @Test func activeWorkNamesLocalAndRemoteTurnsAndStopLocalWorkDetachesRemote() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    let b4 = try HistoricalCoordinatorFixture.seedEarlierConnection(h.coordinator.database)
    let codexThread = try await h.newThread(codex)
    let history = try HistoricalCoordinatorFixture.seedEarlierConversation(
      h.coordinator.database, connection: b4, status: .running)
    let localTurn = try await h.send(codexThread, "hang around")
    let remoteTurn = history.turns[0]

    let work = try await h.client.request(WorkspaceActiveWork.self, EmptyParams())
    #expect(Set(work.turns.map(\.turnId)) == [localTurn.id, remoteTurn.id])
    #expect(work.localTurns.map(\.turnId) == [localTurn.id])
    #expect(work.remoteTurns.map(\.turnId) == [remoteTurn.id])
    #expect(work.remoteTurns.first?.b4Mode == .attachedLocal)
    #expect(work.servers.isEmpty)

    let stopped = try await h.client.request(WorkspaceStopLocalWork.self, EmptyParams(), options: mutation())
    #expect(stopped.stopped.map(\.turnId) == [localTurn.id])
    #expect(stopped.stopped.first?.status == .terminal)
    #expect(stopped.detached.map(\.turnId) == [remoteTurn.id])
    #expect(stopped.unconfirmed.isEmpty)
    #expect(try h.coordinator.database.turn(id: localTurn.id)?.outcome == .cancelled)
    let unchanged =
      try HistoricalCoordinatorFixture.snapshot(h.coordinator.database, threadId: history.thread.id)
      == history
    #expect(unchanged)
    let after = try await h.client.request(WorkspaceActiveWork.self, EmptyParams())
    #expect(after.turns.map(\.turnId) == [remoteTurn.id])
    await h.stop()

  }

  /// Spec 10.3 wake: a turn that finished on its server while the coordinator was down is settled by
  /// `workspace.reconcile`, with no re-send.
  @Test func reconcileSettlesATurnThatFinishedWhileTheCoordinatorWasDown() async throws {
    let state = CurrentCoordinatorFixtureState()
    let factory: SessionService.AdapterFactory = { _, _, _, _ in
      CurrentCoordinatorFixtureAdapter(state: state)
    }
    let h = try await Harness.start(adapterFactory: factory)
    // Current-kind controlled adapter owns one native invocation across coordinator replacement.
    let current = try h.coordinator.database.insertConnection(
      Connection(
        id: "controlled-current", kind: .codex, label: "Controlled current", target: "/fixture/codex",
        nativeScope: "fixture-current", commands: [], status: .ready))
    let thread = try await h.newThread(current)
    let turn = try await h.send(thread, "held please")
    #expect(turn.status == .running)
    #expect(turn.nativeTurnId == "controlled-turn-1")
    let paths = h.coordinator.paths
    await h.stop()
    await state.finish()
    let back = try await Harness.start(paths: paths, adapterFactory: factory)
    #expect(try back.coordinator.database.turn(id: turn.id)?.status == .reconciling)
    let result = try await back.client.request(
      WorkspaceReconcile.self, .init(reason: "test-wake"), options: mutation())
    #expect(result.reconciled == 1)
    #expect(result.stillUnknown == 0)
    let read = try await back.read(thread)
    #expect(read.turns.map(\.outcome) == [.completed])
    #expect(read.turns.map(\.nativeTurnId) == ["controlled-turn-1"])
    #expect(await state.submissions.count == 1)
    #expect(await state.submissions.first?.text == "held please")
    #expect(await state.reconciled == ["controlled-turn-1"])
    await back.stop()
  }
}

@Suite(.serialized) struct RedactionTests {
  /// A16 and spec 12: runtime error text with credential shapes is masked before it reaches an event,
  /// a thread read, or `doctor`.
  @Test func runtimeErrorsAreRedactedBeforeTheyLeaveTheCoordinator() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let turn = try await h.send(thread, "leak the secrets")
    let finished = try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let message = finished.payload["error"]?["message"]?.stringValue ?? ""
    #expect(message.contains("[redacted]"))
    for secret in ["abc.def.ghi", "sk-proj-ABCDEFGHIJKLMNOP", "SECRETCODE", "tok123"] {
      #expect(!message.contains(secret), "event leaked \(secret)")
    }
    let doctor = try await h.client.request(
      DiagnosticsRead.self, EmptyParams(), options: RequestOptions(timeout: .seconds(60)))
    let recorded = try #require(doctor.recentErrors.last { $0.code == "allowance_exceeded" })
    #expect(recorded.message.contains("[redacted]"))
    for secret in ["abc.def.ghi", "sk-proj-ABCDEFGHIJKLMNOP", "SECRETCODE", "tok123"] {
      #expect(!recorded.message.contains(secret), "doctor leaked \(secret)")
    }
    // The whole event log of this session carries none of the values either.
    let everything = await h.events.events.map { String(describing: $0.event.payload) }.joined()
    #expect(!everything.contains("sk-proj-ABCDEFGHIJKLMNOP"))
    #expect(!everything.contains("SECRETCODE"))
    await h.stop()
  }
}

/// An agent's plan or task list is one `taskList` row per turn, whichever runtime keeps it.
@Suite(.serialized) struct TaskListSessionTests {
  private let mutation = { RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)) }

  private func lists(_ items: [DisplayItem]) -> [TaskList] {
    items.compactMap { TaskList(payload: $0.payload) }
  }

  @Test func aCodexPlanIsOneRowUpdatedInPlace() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let turn = try await h.send(thread, "write a checklist")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let items = try await h.read(thread).items
    #expect(items.map(\.type) == ["userMessage", "taskList", "agentMessage"])
    #expect(items[1].turnId == turn.id && items[1].role == .tool)
    #expect(
      lists(items) == [
        TaskList(
          steps: [.init(text: "Read", status: .completed), .init(text: "Write", status: .inProgress)],
          explanation: "Reading is done.")
      ])

    // History does not carry the plan: the row stays where the turn wrote it.
    let merged = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    let kept = merged.items.filter { $0.turnId == turn.id }
    #expect(kept.map(\.id) == items.map(\.id))
    await h.stop()
  }

  @Test func historicalPlanCacheRemainsOneRowAcrossRestart() async throws {
    let witness = HistoricalFactoryWitness()
    let h = try await Harness.start(adapterFactory: witness.makeFactory())
    let b4 = try HistoricalCoordinatorFixture.seedEarlierConnection(h.coordinator.database)
    let history = try HistoricalCoordinatorFixture.seedEarlierConversation(
      h.coordinator.database, connection: b4)
    let list = TaskList(steps: [.init(text: "step one", status: .pending)])
    var payload = try #require(list.payload.objectValue)
    payload["unknownEarlierPlanPayload"] = ["opaque": ["native-shape", 7, true]]
    _ = try h.coordinator.database.upsertDisplayItem(
      threadId: history.thread.id, turnId: history.turns[0].id, nativeItemId: "opaque-plan", role: .tool,
      type: "taskList", payload: .object(payload), provenance: .cache)
    let before = try HistoricalCoordinatorFixture.snapshot(
      h.coordinator.database, threadId: history.thread.id)
    let items = try await h.read(history.thread).items
    #expect(lists(items) == [list])
    #expect(items.filter { $0.nativeItemId == "opaque-plan" }.count == 1)
    #expect(!items.contains { $0.type == "plan_update" })
    _ = try await h.client.request(
      ThreadReconcile.self, .init(threadId: history.thread.id),
      options: RequestOptions(operationId: UUID().uuidString))
    let paths = h.coordinator.paths
    await h.stop()
    let back = try await Harness.start(paths: paths, adapterFactory: witness.makeFactory())
    #expect(lists(try await back.read(history.thread).items) == [list])
    let unchanged =
      try HistoricalCoordinatorFixture.snapshot(back.coordinator.database, threadId: history.thread.id)
      == before
    #expect(unchanged)
    #expect(witness.count == 0)
    await back.stop()
  }

  @Test func aClaudeTaskListIsOneRowPerTurnAndSurvivesARestartAndAReconcile() async throws {
    // A process that ignores the allow flag cannot switch into bypass live: a send in it restarts it.
    let h = try await Harness.start(extraEnvironment: ["FAKE_CLAUDE_IGNORE_ALLOW_FLAG": "1"])
    let thread = try await h.newThread(try await h.addClaude())
    let first = try await h.send(thread, "make a tasklist")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == first.id }
    var items = try await h.read(thread).items
    #expect(!items.contains { $0.type == "toolUse" })
    #expect(
      lists(items) == [
        TaskList(steps: [.init(text: "Read", status: .inProgress), .init(text: "Write", status: .pending)])
      ])

    // A send in bypass permissions starts the session's process again, with the owner's consent; the
    // list is read back from the transcript, so the update finds the task.
    _ = try await h.client.request(
      ThreadUpdate.self, ThreadUpdate.Params(threadId: thread.id, permission: "bypassPermissions"),
      options: mutation())
    let second = try await h.send(thread, "advance it", allowRestart: true)
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == second.id }
    items = try await h.read(thread).items
    #expect(items.filter { $0.type == "taskList" }.map(\.turnId) == [first.id, second.id])
    #expect(
      lists(items).last
        == TaskList(steps: [.init(text: "Read", status: .completed), .init(text: "Write", status: .pending)]))

    let merged = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(merged.thread.continuity == .available)
    #expect(merged.items.map(\.id) == items.map(\.id))
    #expect(lists(merged.items) == lists(items))
    await h.stop()
  }

  @Test func aClaudeTodoListIsOneRowAndAReconcileAddsNone() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addClaude())
    let turn = try await h.send(thread, "write a todo")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let items = try await h.read(thread).items
    #expect(items.map(\.type) == ["userMessage", "taskList", "agentMessage"])
    let merged = try await h.client.request(
      ThreadReconcile.self, ThreadReconcile.Params(threadId: thread.id), options: mutation())
    #expect(merged.items.map(\.id) == items.map(\.id))
    await h.stop()
  }
}

@Suite struct CodexAuthenticationBoundaryTests {
  /// A sign-in belongs to the coordinator that started it: one still open when that stopped can never report
  /// back, so the next one asks the runtime how it stands.
  @Test(arguments: [ConnectionKind.codex, .claude])
  func aSignInLeftOpenIsCheckedAtTheNextStart(_ kind: ConnectionKind) async throws {
    let paths = try temporaryPaths()
    let first = try await Harness.start(paths: paths)
    let connection = try await kind == .codex ? first.addCodex() : first.addClaude()
    #expect(connection.commands != nil, "a connection without its commands is checked at every start")
    if kind == .codex {
      // The fake never completes it.
      _ = try await first.client.request(
        ConnectionLogin.self, .init(connectionId: connection.id),
        options: .init(operationId: UUID().uuidString))
    } else {
      _ = try first.coordinator.database.updateConnection(id: connection.id) {
        $0.authStatus = .authenticating
      }
    }
    #expect(try first.coordinator.database.connection(id: connection.id)?.authStatus == .authenticating)
    await first.stop()

    // The check waits, so what is said until it answers can be read.
    let (gate, opened) = AsyncStream<Void>.makeStream()
    let back = try await Harness.start(
      paths: paths,
      adapterFactory: { _, _, _, _ in
        var adapter = CurrentCoordinatorFixtureAdapter(state: CurrentCoordinatorFixtureState())
        adapter.onInspect = {
          for await _ in gate { break }
          return ConnectionInspection(status: .ready, authStatus: .required)
        }
        return adapter
      })
    let db = back.coordinator.database
    #expect(try db.connection(id: connection.id)?.authStatus == .unknown)
    opened.finish()
    try await back.events.waitFor {
      $0.kind == .connectionChanged && $0.connectionId == connection.id
        && $0.payload["connection"]?["authStatus"]?.stringValue == "required"
    }
    #expect(try db.connection(id: connection.id)?.authStatus == .required)
    await back.stop()
  }

  @Test(arguments: Flavor.allCases)
  func codexLoginAndExistingSessionsWorkWithEveryHub(_ flavor: Flavor) async throws {
    let paths = try temporaryPaths()
    try TestAccount.register(paths, hubURL: flavor.hubURL.absoluteString)
    let harness = try await Harness.start(paths: paths, flavor: flavor)
    do {
      let connection = try await harness.addCodex()
      #expect(connection.authStatus == .authenticated)
      let thread = try await harness.newThread(connection)
      #expect(thread.nativeScope == "owner@example.com")
      let login = try await harness.client.request(
        ConnectionLogin.self, .init(connectionId: connection.id),
        options: .init(operationId: UUID().uuidString))
      #expect(login.loginId == "login_1")
    } catch {
      await harness.stop()
      throw error
    }
    await harness.stop()
  }

  @Test func explicitAPIModeReachesTheAccountScopedAdapter() async throws {
    let harness = try await Harness.start(extraEnvironment: [
      "B4APP_CODEX_AUTH": "api", "FAKE_CODEX_ACCOUNT": "apiKey",
    ])
    do {
      let connection = try await harness.addCodex()
      #expect(connection.authStatus == .authenticated)
      #expect(connection.nativeScope == "apiKey")
      let thread = try await harness.newThread(connection)
      #expect(thread.nativeScope == "apiKey")
      let failure = await #expect(throws: WorkspaceError.self) {
        try await harness.client.request(
          ConnectionLogin.self, .init(connectionId: connection.id),
          options: .init(operationId: UUID().uuidString))
      }
      #expect(failure?.code == .authModeConflict)
    } catch {
      await harness.stop()
      throw error
    }
    await harness.stop()
  }
}
