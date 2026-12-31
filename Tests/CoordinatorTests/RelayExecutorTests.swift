import CryptoKit
import Foundation
import NIOTransport
import Synchronization
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

@testable import Coordinator

private let fakeCodex =
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("CodexAdapterTests/Fixtures/fake-codex.py").path

private let fakeClaude =
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("ClaudeAdapterTests/Fixtures/fake-claude.py").path

/// A coordinator over a scratch store with the fake Codex runtime, its `RelayExecutor`, and scratch
/// folders to work in. Commands go straight to the executor, as `HubLink` will hand them over.
private struct RelayHarness {
  let coordinator: RunningCoordinator
  let client: WorkspaceClient
  let events: EventCollector
  let executor: RelayExecutor
  let base: String
  var db: WorkspaceDatabase { coordinator.database }

  static func start(
    extraEnvironment: [String: String] = [:], adapterFactory: SessionService.AdapterFactory? = nil,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
  ) async throws -> RelayHarness {
    let base = NSTemporaryDirectory() + "b4r-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    let paths = try EphemeralPostgres.paths(runtimeDir: base + "/rt", dataDir: base + "/data")
    var env = ProcessInfo.processInfo.environment
    env["B4APP_NODE_PATH"] = "/nonexistent/node"
    env["ANTHROPIC_API_KEY"] = nil
    for (key, value) in extraEnvironment { env[key] = value }
    let outcome = try await Coordinator.startSignedIn(
      options: CoordinatorOptions(
        paths: paths, environment: env, secretStore: MemorySecretStore(), adapterFactory: adapterFactory))
    guard case .running(let coordinator) = outcome else {
      throw WorkspaceError(.internalError, "expected running")
    }
    let client = try await UnixSocketTransport.client(path: paths.socketPath)
    let snapshot = try await client.request(EventsSnapshot.self, EmptyParams())
    await client.resetCursor(epoch: snapshot.epoch, sequence: snapshot.sequence)
    let executor = RelayExecutor(
      sessions: coordinator.sessions, environments: coordinator.environments,
      backgroundTasks: coordinator.scope.backgroundTasks, database: coordinator.database,
      diagnostics: coordinator.diagnostics, now: now)
    return RelayHarness(
      coordinator: coordinator, client: client, events: EventCollector(await client.events()),
      executor: executor, base: base)
  }

  /// A scratch folder, as written (not canonical: temp dirs live behind a symlink).
  func folder(_ name: String) throws -> String {
    let path = base + "/" + name
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
  }

  func addCodex() async throws -> Connection {
    try await coordinator.sessions.connectionAdd(
      ConnectionAdd.Params(kind: .codex, label: "Fake Codex", executablePath: fakeCodex)
    ).connection
  }

  func addClaude() async throws -> Connection {
    try await coordinator.sessions.connectionAdd(
      ConnectionAdd.Params(kind: .claude, label: "Fake Claude", executablePath: fakeClaude)
    ).connection
  }

  func newThread(_ connection: Connection, in directory: String) async throws -> ConversationThread {
    try await coordinator.sessions.threadCreate(
      ThreadCreate.Params(connectionId: connection.id, workingDirectory: directory)
    ).thread
  }

  func environment(_ name: String, _ folders: [String]) async throws -> WorkEnvironment {
    try await coordinator.environments.create(EnvironmentCreate.Params(name: name, folders: folders))
      .environment
  }

  func waitForFinish(_ turn: Turn) async throws {
    try await events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
  }

  func close() async {
    await client.close()
    await coordinator.close()
  }
}

/// A clock that moves only when the test says so.
private final class TestClock: Sendable {
  private let instant = Mutex(ContinuousClock.now)
  var now: ContinuousClock.Instant { instant.withLock { $0 } }
  func advance(_ duration: Duration) { instant.withLock { $0 += duration } }
}

/// What `SeamAdapter` does differently from the runtime it wraps, set by the test as it goes.
private actor Seams {
  /// Native sessions the runtime was asked to create.
  private(set) var created = 0
  /// Held before each `createSession`, so a second create arrives while the first is under way.
  var createDelay: Duration?
  /// Thrown by `sendTurn` in place of the runtime's answer (after the turn is inserted).
  var sendFailure: (any Error & Sendable)?
  func recordCreate() -> Duration? {
    created += 1
    return createDelay
  }
  func set(createDelay: Duration? = nil, sendFailure: (any Error & Sendable)? = nil) {
    self.createDelay = createDelay
    self.sendFailure = sendFailure
  }
}

/// A foreign error whose description carries a path and SQL, as `String(describing:)` of a real one can.
private struct LeakyFailure: Error, CustomStringConvertible {
  var description: String { "open /Users/someone/Library/secret.db failed near SELECT * FROM turns" }
}

/// A real adapter (the fake Codex runtime) with the test's `Seams`: a counted, optionally slow
/// `createSession`, and an optionally failing `sendTurn`.
private struct SeamAdapter: AgentAdapter {
  let inner: any AgentAdapter
  let seams: Seams
  var kind: ConnectionKind { inner.kind }
  func inspectConnection() async throws -> ConnectionInspection { try await inner.inspectConnection() }
  func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef {
    if let delay = await seams.recordCreate() { try await Task.sleep(for: delay) }
    return try await inner.createSession(input)
  }
  func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot {
    try await inner.loadSession(ref)
  }
  func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt {
    if let failure = await seams.sendFailure { throw failure }
    return try await inner.sendTurn(ref, input: input)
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

/// A harness whose adapters all go through `SeamAdapter` with `seams`.
private func seamHarness(_ seams: Seams) async throws -> RelayHarness {
  try await RelayHarness.start(adapterFactory: { connection, environment, version, secrets in
    SeamAdapter(
      inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets), seams: seams
    )
  })
}

/// The native request ids that reached the runtime's `respond`, in order.
private actor AnswerLog {
  private(set) var answered: [String] = []
  func record(_ nativeRequestId: String) { answered.append(nativeRequestId) }
}

/// A real adapter (the fake Codex runtime) that records each answer on its way to the runtime.
private struct CountingAdapter: AgentAdapter {
  let inner: any AgentAdapter
  let log: AnswerLog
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
    await log.record(ref.nativeRequestId)
    try await inner.respond(ref, response: response)
  }
  func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult {
    try await inner.reconcile(ref, turn: turn)
  }
  func events() -> AsyncStream<AdapterEvent> { inner.events() }
  func dispose() async { await inner.dispose() }
}

/// A harness whose adapters record each answer in `log`.
private func countingHarness(_ log: AnswerLog) async throws -> RelayHarness {
  try await RelayHarness.start(adapterFactory: { connection, environment, version, secrets in
    CountingAdapter(
      inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets), log: log)
  })
}

/// One relayed command as `HubLink` passes it: a deadline 8 s after the hub's now, by default.
private func run(
  _ executor: RelayExecutor, id: String = UUID().uuidString.lowercased(), _ method: RelayMethod,
  _ params: some Encodable, hubNow: Date = Date(), deadline: Date? = nil
) async throws -> RelayMessage {
  await executor.execute(
    id: id, method: method, params: try JSONValue(encoding: params),
    deadline: deadline ?? hubNow.addingTimeInterval(8), hubNow: hubNow)
}

/// The reply's result decoded as `T`; fails the test on an error reply.
private func result<T: Decodable>(
  _ reply: RelayMessage, as type: T.Type, sourceLocation: SourceLocation = #_sourceLocation
) throws -> T {
  guard case .reply(_, let result, let error) = reply else {
    Issue.record("not a reply: \(reply)", sourceLocation: sourceLocation)
    throw WorkspaceError(.internalError, "not a reply")
  }
  if let error {
    Issue.record("error reply: \(error.code) \(error.message)", sourceLocation: sourceLocation)
    throw error.workspaceError
  }
  return try #require(result, sourceLocation: sourceLocation).decode(type)
}

/// The reply's error; nil (and a recorded issue) for a result.
private func failure(
  _ reply: RelayMessage, sourceLocation: SourceLocation = #_sourceLocation
) -> RelayWireError? {
  guard case .reply(_, let result, let error) = reply, let error else {
    Issue.record("expected an error reply, got \(reply)", sourceLocation: sourceLocation)
    return nil
  }
  #expect(result == nil, sourceLocation: sourceLocation)
  return error
}

@Suite(.serialized) struct RelayExecutorTests {
  // MARK: - turn.send

  @Test func relayedSendRunsATurn() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let id = UUID().uuidString.lowercased()
    let reply = try await run(h.executor, id: id, .turnSend, TurnSend.Params(threadId: thread.id, text: "hi"))
    guard case .reply(let replyId, _, _) = reply else { throw WorkspaceError(.internalError, "no reply") }
    #expect(replyId == id)
    let turn = try result(reply, as: TurnSend.Result.self).turn
    #expect(turn.operationId == id)
    #expect(turn.threadId == thread.id)
    try await h.waitForFinish(turn)
    let read = try await h.coordinator.sessions.threadRead(ThreadRead.Params(threadId: thread.id))
    #expect(read.turns.map(\.outcome) == [.completed])
    #expect(read.items.map(\.role) == [.user, .assistant])
  }

  @Test func resendAfterCompletionReturnsTheSameTurn() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let id = UUID().uuidString.lowercased()
    let params = TurnSend.Params(threadId: thread.id, text: "hello")
    let first = try result(try await run(h.executor, id: id, .turnSend, params), as: TurnSend.Result.self)
      .turn
    try await h.waitForFinish(first)
    // The hub restarted and the phone resent the same id: the Mac answers with the turn it made.
    let again = try result(try await run(h.executor, id: id, .turnSend, params), as: TurnSend.Result.self)
      .turn
    #expect(again.id == first.id)
    #expect(again.status == .terminal)
    #expect(try h.db.turns(threadId: thread.id).count == 1)
  }

  @Test func overlappingResendAwaitsTheFirst() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let id = UUID().uuidString.lowercased()
    let params = TurnSend.Params(threadId: thread.id, text: "hang around")
    async let first = run(h.executor, id: id, .turnSend, params)
    async let second = run(h.executor, id: id, .turnSend, params)
    let (a, b) = try await (first, second)
    #expect(a == b)
    let turn = try result(a, as: TurnSend.Result.self).turn
    #expect(try h.db.turns(threadId: thread.id).map(\.id) == [turn.id])
    _ = try await h.coordinator.sessions.turnInterrupt(TurnInterrupt.Params(threadId: thread.id))
    try await h.waitForFinish(turn)
  }

  @Test func expiredCommandRunsNothing() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let id = UUID().uuidString.lowercased()
    let now = Date()
    let reply = try await run(
      h.executor, id: id, .turnSend, TurnSend.Params(threadId: thread.id, text: "hi"), hubNow: now,
      deadline: now.addingTimeInterval(-1))
    #expect(failure(reply)?.code == ErrorCode.commandExpired.rawValue)
    #expect(try h.db.turn(operationId: id) == nil)
    #expect(try h.db.turns(threadId: thread.id).isEmpty)
  }

  @Test func aRelayedTaskStopRunsTheSameStop() async throws {
    let stops = RuntimeCalls()
    let (injected, _) = AsyncStream<AdapterEvent>.makeStream()
    let h = try await RelayHarness.start(adapterFactory: { connection, environment, version, secrets in
      InjectingAdapter(
        inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets),
        injected: injected, stops: stops)
    })
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let row = try h.db.upsertBackgroundTask(
      BackgroundTask(
        id: UUID().uuidString.lowercased(), threadId: thread.id, runtime: "codex", nativeId: "b1",
        title: "npm run dev", details: ["v": 1]))
    let reply = try await run(h.executor, .backgroundTaskStop, BackgroundTaskStop.Params(taskId: row.id))
    let stopped = try result(reply, as: BackgroundTaskStop.Result.self)
    #expect(stopped.tasks.map(\.id) == [row.id])
    #expect(stopped.tasks.first?.state == .stopping)
    #expect(try h.db.backgroundTask(id: row.id)?.state == .stopping)
    #expect(await stops.calls == ["stopBackgroundTask:\(thread.nativeThreadId):b1"])
  }

  @Test func aRelayedStopOfAnUnknownTaskKeepsItsCode() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let reply = try await run(h.executor, .backgroundTaskStop, BackgroundTaskStop.Params(taskId: "task-1"))
    #expect(failure(reply)?.code == ErrorCode.notFound.rawValue)
  }

  /// Review Focus 1: the deadline is judged on the hub's clock, whatever the Mac's says.
  @Test func deadlineUsesTheHubClockNotTheMacs() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))

    // The Mac's clock is 2 minutes ahead of the hub's: by `Date()` the deadline passed long ago, but the
    // hub says 8 s are left, so it runs.
    let behindHub = Date().addingTimeInterval(-120)
    let ran = try await run(
      h.executor, .turnSend, TurnSend.Params(threadId: thread.id, text: "hi"), hubNow: behindHub,
      deadline: behindHub.addingTimeInterval(8))
    let turn = try result(ran, as: TurnSend.Result.self).turn
    try await h.waitForFinish(turn)

    // The Mac's clock is 2 minutes behind: by `Date()` the deadline is far off, but the hub's now is 1 s
    // past it, so it is dropped.
    let aheadHub = Date().addingTimeInterval(120)
    let id = UUID().uuidString.lowercased()
    let dropped = try await run(
      h.executor, id: id, .turnSend, TurnSend.Params(threadId: thread.id, text: "again"), hubNow: aheadHub,
      deadline: aheadHub.addingTimeInterval(-1))
    #expect(failure(dropped)?.code == ErrorCode.commandExpired.rawValue)
    #expect(try h.db.turn(operationId: id) == nil)
    #expect(try h.db.turns(threadId: thread.id).map(\.id) == [turn.id])
  }

  @Test func failureAfterInsertCarriesTheTurnId() async throws {
    let h = try await RelayHarness.start(extraEnvironment: ["B4APP_CODEX_REQUEST_TIMEOUT": "1"])
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let id = UUID().uuidString.lowercased()
    // The fixture swallows the submission: the turn and the user's message exist, the outcome is unknown.
    let reply = try await run(
      h.executor, id: id, .turnSend, TurnSend.Params(threadId: thread.id, text: "please swallow this"))
    let error = try #require(failure(reply))
    #expect(error.code == ErrorCode.submissionUnknown.rawValue)
    let turnId = try #require(error.details?["turnId"]?.stringValue)
    let stored = try #require(try h.db.turn(id: turnId))
    #expect(stored.operationId == id)
    #expect(stored.status == .reconciling)
  }

  /// A send only a restart can serve crosses the relay as the refusal, with its reason and what the
  /// restart would end; the same send with the owner's consent runs.
  @Test func aRelayedSendCarriesTheRefusalAndTheConsent() async throws {
    // A process that ignores the allow flag cannot switch into bypass live: a send in it restarts it.
    let log = NSTemporaryDirectory() + "b4r-claude-\(UUID().uuidString.prefix(8)).log"
    let h = try await RelayHarness.start(
      extraEnvironment: ["FAKE_CLAUDE_IGNORE_ALLOW_FLAG": "1", "FAKE_CLAUDE_LOG": log])
    defer { Task { await h.close() } }
    /// The fake's launches so far: one argv line each.
    func launches() throws -> Int {
      let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
      return try text.split(separator: "\n").filter {
        try JSONDecoder().decode([String: JSONValue].self, from: Data($0.utf8))["argv"] != nil
      }.count
    }
    let connection = try await h.addClaude()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let first = try result(
      try await run(
        h.executor, .turnSend,
        TurnSend.Params(threadId: thread.id, text: "replay subagent-background-parallel.jsonl pause 30")),
      as: TurnSend.Result.self
    ).turn
    try await h.waitForFinish(first)
    _ = await h.events.until { events in
      events.contains { $0.turnId == first.id && $0.payload["turn"]?["openWork"]?.numberValue == 2 }
    }
    _ = try await h.coordinator.sessions.threadUpdate(
      ThreadUpdate.Params(threadId: thread.id, permission: "bypassPermissions"))
    let refusal = try #require(
      failure(try await run(h.executor, .turnSend, TurnSend.Params(threadId: thread.id, text: "hi"))))
    #expect(refusal.code == ErrorCode.protocolInvalid.rawValue)
    #expect(refusal.message != RelayExecutor.couldNotRun)
    #expect(refusal.details?["reason"]?.stringValue == "restart_required")
    #expect(refusal.details?["openWork"]?.numberValue == 2)
    #expect(refusal.details?["turnId"] == nil)
    #expect(refusal.details?["blockingTurnId"] == nil)
    let launchesBefore = try launches()
    let consented = try result(
      try await run(
        h.executor, .turnSend, TurnSend.Params(threadId: thread.id, text: "hi", allowRestart: true)),
      as: TurnSend.Result.self
    ).turn
    // Accepted: the reply is a result naming a new turn of this thread, and Claude Code was restarted
    // once for it. When the turn ends is the fake's, not the reply's: it is waited for, not asserted.
    #expect(consented.id != first.id)
    #expect(consented.threadId == thread.id)
    #expect(try h.db.turns(threadId: thread.id).map(\.id).contains(consented.id))
    #expect(try launches() == launchesBefore + 1)
    try await h.waitForFinish(consented)
    #expect(try h.db.turn(id: consented.id)?.outcome == .completed)
  }

  // MARK: - thread.start

  @Test func threadStartCreatesInTheFolderAndSends() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let app = try h.folder("app")
    let environment = try await h.environment("App", [app])
    let threadId = UUID().uuidString.lowercased()
    let id = UUID().uuidString.lowercased()
    let reply = try await run(
      h.executor, id: id, .threadStart,
      ThreadStart.Params(
        threadId: threadId, environmentId: environment.id, connectionId: connection.id, folder: app,
        text: "hi"))
    let started = try result(reply, as: ThreadStart.Result.self)
    #expect(started.thread.id == threadId)
    #expect(started.thread.connectionId == connection.id)
    #expect(started.thread.environmentId == environment.id)
    #expect(
      SessionService.canonicalDirectory(started.thread.context ?? "")
        == SessionService.canonicalDirectory(app))
    #expect(started.turn.threadId == threadId)
    #expect(started.turn.operationId == id)
    try await h.waitForFinish(started.turn)
    let read = try await h.coordinator.sessions.threadRead(ThreadRead.Params(threadId: threadId))
    #expect(read.turns.map(\.outcome) == [.completed])
    #expect(read.items.first?.payload["text"]?.stringValue == "hi")
    // The Mac's own viewers hear of the new thread, as for one started here.
    try await h.events.waitFor { $0.kind == .threadUpdated && $0.threadId == threadId }
  }

  @Test func relayedHistoricalManagedStartRefusesWithAndWithoutFolder() async throws {
    let h = try await ServerHarness.start()
    defer { Task { await h.close() } }
    let server = try await h.add(try h.project("agent"))
    let connection = try await HistoricalCoordinatorFixture.seedEarlierManagedConnection(h, server: server)
    let environmentId = try #require(connection.environmentId)
    let executor = RelayExecutor(
      sessions: h.coordinator.sessions, environments: h.coordinator.environments,
      database: h.coordinator.database, diagnostics: h.coordinator.diagnostics)
    for folder in [h.base + "/agent", nil] {
      let threadId = UUID().uuidString.lowercased()
      let reply = try await run(
        executor, .threadStart,
        ThreadStart.Params(
          threadId: threadId, environmentId: environmentId, connectionId: connection.id, folder: folder,
          text: "never dispatch"))
      let error = try #require(failure(reply))
      #expect(error.code == ErrorCode.unsupportedCapability.rawValue)
      #expect(error.details?["reason"]?.stringValue == "agent_protocol_cutover")
      #expect(try h.coordinator.database.thread(id: threadId) == nil)
    }
    #expect(try h.coordinator.database.listThreads().isEmpty)
    #expect(try h.coordinator.database.listAppFolders().isEmpty)
    let unchanged = try h.coordinator.database.connection(id: connection.id) == connection
    #expect(unchanged)
  }

  @Test func threadStartRefusesAFolderOutsideTheEnvironment() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let environment = try await h.environment("App", [try h.folder("app")])
    let threadId = UUID().uuidString.lowercased()
    let elsewhere = try h.folder("elsewhere")
    // Folders compare in canonical form: `..` and symlinks that lead out of the environment are outside it.
    let fm = FileManager.default
    try fm.createSymbolicLink(atPath: h.base + "/app/escape", withDestinationPath: elsewhere)
    try fm.createSymbolicLink(atPath: h.base + "/looks-like-app", withDestinationPath: elsewhere)
    let outside: [String?] = [
      elsewhere, h.base + "/app/../elsewhere", h.base + "/app/escape", h.base + "/looks-like-app",
      h.base + "/app/..", nil,
    ]
    for folder in outside {
      let reply = try await run(
        h.executor, .threadStart,
        ThreadStart.Params(
          threadId: threadId, environmentId: environment.id, connectionId: connection.id, folder: folder,
          text: "hi"))
      #expect(failure(reply)?.code == ErrorCode.protocolInvalid.rawValue, "\(folder ?? "no folder")")
    }
    // An unknown environment is refused the same way.
    let unknown = try await run(
      h.executor, .threadStart,
      ThreadStart.Params(
        threadId: threadId, environmentId: "p-missing", connectionId: connection.id,
        folder: try h.folder("app"),
        text: "hi"))
    #expect(failure(unknown)?.code == ErrorCode.protocolInvalid.rawValue)
    #expect(try h.db.thread(id: threadId) == nil)
  }

  @Test func threadStartRefusesAB4ServerOfAnotherEnvironment() async throws {
    let h = try await ServerHarness.start()
    defer { Task { await h.close() } }
    let server = try await h.add(try h.project("agent"))
    let connection = try await HistoricalCoordinatorFixture.seedEarlierManagedConnection(h, server: server)
    let own = try #require(connection.environmentId)
    let otherFolder = h.base + "/other"
    try FileManager.default.createDirectory(atPath: otherFolder, withIntermediateDirectories: true)
    let other = try await h.coordinator.environments.create(
      EnvironmentCreate.Params(name: "Other", folders: [otherFolder])
    ).environment
    #expect(other.id != own)
    let executor = RelayExecutor(
      sessions: h.coordinator.sessions, environments: h.coordinator.environments,
      database: h.coordinator.database,
      diagnostics: h.coordinator.diagnostics)
    let threadId = UUID().uuidString.lowercased()
    let reply = try await run(
      executor, .threadStart,
      ThreadStart.Params(threadId: threadId, environmentId: other.id, connectionId: connection.id, text: "hi")
    )
    #expect(failure(reply)?.code == ErrorCode.unsupportedCapability.rawValue)
    #expect(failure(reply)?.details?["reason"]?.stringValue == "agent_protocol_cutover")
    #expect(try h.coordinator.database.thread(id: threadId) == nil)
  }

  @Test func relayedStartRefusesHistoricalRemoteAndCompleteDormantProfiles() async throws {
    let witness = HistoricalFactoryWitness()
    let h = try await Harness.start(adapterFactory: witness.makeFactory())
    defer { Task { await h.stop() } }
    let remote = try HistoricalCoordinatorFixture.seedEarlierConnection(h.coordinator.database, mode: .remote)
    let dormant = try HistoricalCoordinatorFixture.seedDormantConnection(h.coordinator.database)
    let executor = RelayExecutor(
      sessions: h.coordinator.sessions, environments: h.coordinator.environments,
      database: h.coordinator.database, diagnostics: h.coordinator.diagnostics)
    for connection in [remote, dormant] {
      let threadId = UUID().uuidString.lowercased()
      let reply = try await run(
        executor, .threadStart,
        ThreadStart.Params(threadId: threadId, connectionId: connection.id, text: "never dispatch"))
      let error = try #require(failure(reply))
      #expect(error.code == ErrorCode.unsupportedCapability.rawValue)
      if connection.kind == .b4 {
        #expect(error.details?["reason"]?.stringValue == "agent_protocol_cutover")
      } else {
        #expect(error.message == "Agent Protocol execution is not available in this build.")
      }
      #expect(try h.coordinator.database.thread(id: threadId) == nil)
      #expect(try h.coordinator.database.turns(threadId: threadId).isEmpty)
    }
    #expect(try h.coordinator.database.listAppFolders().isEmpty)
    #expect(witness.count == 0)
  }

  @Test func threadStartRefusesAReusedIdWithAnotherFolder() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let app = try h.folder("app")
    let docs = try h.folder("docs")
    let environment = try await h.environment("App", [app, docs])
    // A start whose thread was made but whose turn never was (the send was refused after the create)
    // left the thread behind; a start naming it with the same connection and folder reuses it.
    let threadId = UUID().uuidString.lowercased()
    let made = try await h.coordinator.sessions.threadCreate(
      ThreadCreate.Params(connectionId: connection.id, workingDirectory: app, threadId: threadId)
    ).thread
    #expect(made.id == threadId)
    let first = try result(
      try await run(
        h.executor, .threadStart,
        ThreadStart.Params(
          threadId: threadId, environmentId: environment.id, connectionId: connection.id, folder: app,
          text: "hi")),
      as: ThreadStart.Result.self)
    #expect(first.thread.id == threadId)
    #expect(first.thread.nativeThreadId == made.nativeThreadId)
    try await h.waitForFinish(first.turn)
    // The same thread id with another folder, under a new command id, is not the same thread.
    let reply = try await run(
      h.executor, .threadStart,
      ThreadStart.Params(
        threadId: threadId, environmentId: environment.id, connectionId: connection.id, folder: docs,
        text: "again"))
    let error = try #require(failure(reply))
    #expect(error.code == ErrorCode.protocolInvalid.rawValue)
    #expect(error.details?["reason"]?.stringValue == "thread_mismatch")
    #expect(error.details?["turnId"] == nil)
    #expect(try h.db.turns(threadId: threadId).map(\.id) == [first.turn.id])
    #expect(try h.db.listThreads(ThreadFilter(includeArchived: true)).map(\.id) == [threadId])
  }

  /// A relayed start with a folder must name its environment: without one it is refused before anything is
  /// made.
  @Test func relayedStartStillRequiresAEnvironment() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let threadId = UUID().uuidString.lowercased()
    let reply = try await run(
      h.executor, .threadStart,
      ThreadStart.Params(
        threadId: threadId, connectionId: connection.id, folder: try h.folder("app"), text: "hi"))
    let error = try #require(failure(reply))
    #expect(error.code == ErrorCode.protocolInvalid.rawValue)
    #expect(error.details?["reason"]?.stringValue == "environment_missing")
    #expect(try h.db.thread(id: threadId) == nil)
  }

  /// R4: `turn.lookup` is refused over the local socket (`thread.start` is local too now), and a local
  /// `thread.create` cannot choose its thread's id.
  @Test func localSocketRefusesTurnLookupAndAChosenThreadId() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let app = try h.folder("app")
    do {
      _ = try await h.client.request(TurnLookup.self, TurnLookup.Params(operationId: "op", threadId: "t"))
      Issue.record("turn.lookup must be refused locally")
    } catch let error as WorkspaceError {
      #expect(error.code == .unsupportedCapability)
    }
    let created = try await h.client.request(
      ThreadCreate.self,
      ThreadCreate.Params(connectionId: connection.id, workingDirectory: app, threadId: "t-chosen"),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    #expect(created.thread.id != "t-chosen")
  }

  @Test func threadStartRetryReusesThreadAndTurn() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let app = try h.folder("app")
    let environment = try await h.environment("App", [app])
    let id = UUID().uuidString.lowercased()
    let params = ThreadStart.Params(
      threadId: UUID().uuidString.lowercased(), environmentId: environment.id, connectionId: connection.id,
      folder: app, text: "hi")
    let first = try result(
      try await run(h.executor, id: id, .threadStart, params), as: ThreadStart.Result.self)
    try await h.waitForFinish(first.turn)
    let again = try result(
      try await run(h.executor, id: id, .threadStart, params), as: ThreadStart.Result.self)
    #expect(again.thread.id == first.thread.id)
    #expect(again.turn.id == first.turn.id)
    #expect(try h.db.listThreads(ThreadFilter(includeArchived: true)).map(\.id) == [first.thread.id])
    #expect(try h.db.turns(threadId: first.thread.id).count == 1)
  }

  /// Two starts of one new thread under different command ids: the second waits for the first, so the
  /// thread (and its native session) is created once and no store error reaches the reply.
  @Test func concurrentStartsOfOneNewThreadCreateItOnce() async throws {
    let seams = Seams()
    await seams.set(createDelay: .milliseconds(300))
    let h = try await seamHarness(seams)
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let app = try h.folder("app")
    let environment = try await h.environment("App", [app])
    let threadId = UUID().uuidString.lowercased()
    let params = ThreadStart.Params(
      threadId: threadId, environmentId: environment.id, connectionId: connection.id, folder: app, text: "hi")
    async let first = run(h.executor, .threadStart, params)
    async let second = run(h.executor, .threadStart, params)
    let replies = try await [first, second]
    let successes = replies.compactMap { reply -> ThreadStart.Result? in
      guard case .reply(_, let result?, nil) = reply else { return nil }
      return try? result.decode(ThreadStart.Result.self)
    }
    let started = try #require(successes.first)
    #expect(started.thread.id == threadId)
    for reply in replies {
      guard case .reply(_, _, let error?) = reply else { continue }
      // The second may find the first turn still running; it is never a store failure.
      #expect(error.code == ErrorCode.protocolInvalid.rawValue)
      #expect(error.message != RelayExecutor.couldNotRun)
    }
    #expect(try h.db.listThreads(ThreadFilter(includeArchived: true)).map(\.id) == [threadId])
    #expect(await seams.created == 1)
    try await h.waitForFinish(started.turn)
  }

  // MARK: - Errors that stay on the Mac

  /// A store failure, a process launch failure, and an internal error reach the hub only as their code
  /// (and `turnId`); the text, which can carry SQL, row values, and paths, goes to the log and
  /// Diagnostics on this Mac.
  @Test func storeLaunchAndInternalFailuresKeepTheirTextOnTheMac() async throws {
    let seams = Seams()
    let h = try await seamHarness(seams)
    defer { Task { await h.close() } }
    let app = try h.folder("app")
    let environment = try await h.environment("App", [app])

    // A runtime that exists but cannot be executed: "Could not start <path>: …".
    let broken = h.base + "/bin/codex"
    try FileManager.default.createDirectory(atPath: h.base + "/bin", withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: broken, contents: Data("not a program".utf8), attributes: [.posixPermissions: 0o755])
    let unrunnable = try h.db.insertConnection(
      Connection(id: "c-broken", kind: .codex, label: "Broken", target: broken, status: .ready))
    let launch = try #require(
      failure(
        try await run(
          h.executor, .threadStart,
          ThreadStart.Params(
            threadId: UUID().uuidString.lowercased(), environmentId: environment.id,
            connectionId: unrunnable.id,
            folder: app, text: "hi"))))
    #expect(launch.code == ErrorCode.missingExecutable.rawValue)

    // A store failure: a local create of the same thread id commits first, so the relayed start's insert
    // hits the primary key ("PostgreSQL: [23505] … DETAIL: Key (id)=(…)", protocol_invalid).
    let connection = try await h.addCodex()
    await seams.set(createDelay: .milliseconds(300))
    let threadId = UUID().uuidString.lowercased()
    let sessions = h.coordinator.sessions
    let local = Task {
      try await sessions.threadCreate(
        ThreadCreate.Params(connectionId: connection.id, workingDirectory: app, threadId: threadId))
    }
    try await Task.sleep(for: .milliseconds(100))
    let store = try #require(
      failure(
        try await run(
          h.executor, .threadStart,
          ThreadStart.Params(
            threadId: threadId, environmentId: environment.id, connectionId: connection.id, folder: app,
            text: "hi")))
    )
    _ = try await local.value
    #expect(store.code == ErrorCode.protocolInvalid.rawValue)

    // An internal error after the turn exists: a foreign error from the runtime. The code and `turnId`
    // survive; its other details go.
    await seams.set(sendFailure: LeakyFailure())
    let id = UUID().uuidString.lowercased()
    let internalError = try #require(
      failure(
        try await run(h.executor, id: id, .turnSend, TurnSend.Params(threadId: threadId, text: "hello"))))
    #expect(internalError.code == ErrorCode.internalError.rawValue)
    let turnId = try #require(internalError.details?["turnId"]?.stringValue)
    #expect(internalError.details == .object(["turnId": .string(turnId)]))
    #expect(try h.db.turn(id: turnId)?.operationId == id)

    for error in [launch, store, internalError] {
      #expect(error.message == RelayExecutor.couldNotRun)
      let encoded = String(decoding: try JSONCoding.encoder.encode(error), as: UTF8.self)
      for leak in [
        "PostgreSQL", "/bin/codex", "/Users/someone", "SELECT", "DETAIL", h.base,
        SessionService.canonicalDirectory(h.base),
      ] {
        #expect(!encoded.contains(leak), "\(error.code) leaks \(leak)")
      }
    }
    // The text is kept on this Mac, in Diagnostics.
    let recorded = try await h.coordinator.diagnostics.read().recentErrors
    #expect(
      recorded.contains {
        $0.scope == "relay:thread.start" && $0.code == "missing_executable"
          && $0.message.hasPrefix("Could not start ")
      })
    #expect(
      recorded.contains {
        $0.scope == "relay:thread.start" && $0.code == "protocol_invalid"
          && $0.message.hasPrefix("PostgreSQL:")
      })
    #expect(
      recorded.contains {
        $0.scope == "relay:turn.send" && $0.code == ErrorCode.internalError.rawValue
          && $0.message.contains("/Users/someone")
      })
  }

  /// A refusal made before this send's turn exists names the turn in the way as `blockingTurnId`, never
  /// `turnId`, which the phone reads as "accepted".
  @Test func refusalsBeforeTheTurnExistsNameTheBlockingTurnApart() async throws {
    let h = try await RelayHarness.start(extraEnvironment: ["B4APP_CODEX_REQUEST_TIMEOUT": "1"])
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let work = try h.folder("work")
    let thread = try await h.newThread(connection, in: work)
    // A running Codex turn takes a second message (it steers); a reconciling one still refuses it.
    var blocking: String?
    do {
      _ = try await h.client.request(
        TurnSend.self, TurnSend.Params(threadId: thread.id, text: "please swallow this"),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
      Issue.record("a swallowed request must not look acknowledged")
    } catch let error as WorkspaceError {
      #expect(error.code == .submissionUnknown)
      blocking = error.details?["turnId"]?.stringValue
    }
    let activeId = try #require(blocking)

    let busy = try #require(
      failure(try await run(h.executor, .turnSend, TurnSend.Params(threadId: thread.id, text: "next"))))
    #expect(busy.details?["reason"]?.stringValue == "turn_active")
    #expect(busy.details?["turnId"] == nil)
    #expect(busy.details?["blockingTurnId"]?.stringValue == activeId)

    // The local socket still gets `turnId`, unchanged.
    do {
      _ = try await h.client.request(
        TurnSend.self, TurnSend.Params(threadId: thread.id, text: "local"),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
      Issue.record("a second turn must be refused")
    } catch let error as WorkspaceError {
      #expect(error.details?["turnId"]?.stringValue == activeId)
    }
    let abandoned = try await h.client.request(
      TurnAbandon.self, TurnInterrupt.Params(threadId: thread.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    #expect(abandoned.turn.id == activeId)
  }

  /// A NUL cannot be stored; a relayed text with one is refused before any `SessionService` call.
  @Test func textWithANulIsRefusedBeforeAnything() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let app = try h.folder("app")
    let environment = try await h.environment("App", [app])
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let threadId = UUID().uuidString.lowercased()
    let replies = [
      try await run(h.executor, .turnSend, TurnSend.Params(threadId: thread.id, text: "a \u{0} b")),
      try await run(
        h.executor, .threadStart,
        ThreadStart.Params(
          threadId: threadId, environmentId: environment.id, connectionId: connection.id, folder: app,
          text: "\u{0}")),
    ]
    for reply in replies {
      let error = try #require(failure(reply))
      #expect(error.code == ErrorCode.protocolInvalid.rawValue)
      #expect(error.details?["reason"]?.stringValue == "invalid_text")
    }
    #expect(try h.db.turns(threadId: thread.id).isEmpty)
    #expect(try h.db.thread(id: threadId) == nil)
    // The thread is not left blocked: an ordinary send runs.
    let turn = try result(
      try await run(h.executor, .turnSend, TurnSend.Params(threadId: thread.id, text: "fine")),
      as: TurnSend.Result.self
    ).turn
    try await h.waitForFinish(turn)
  }

  /// No folder lock: a start beside another thread's running turn in the same folder makes its thread
  /// and its turn.
  @Test func threadStartBesideARunningThreadInTheSameFolderStarts() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let work = try h.folder("work")
    let environment = try await h.environment("Work", [work])
    let other = try await h.newThread(connection, in: work)
    let active = try result(
      try await run(h.executor, .turnSend, TurnSend.Params(threadId: other.id, text: "hang around")),
      as: TurnSend.Result.self
    ).turn
    let threadId = UUID().uuidString.lowercased()
    let start = ThreadStart.Params(
      threadId: threadId, environmentId: environment.id, connectionId: connection.id, folder: work,
      text: "beside")
    let started = try result(try await run(h.executor, .threadStart, start), as: ThreadStart.Result.self)
    #expect(started.thread.id == threadId)
    #expect(started.turn.threadId == threadId)
    #expect(try h.db.thread(id: threadId) != nil)
    try await h.waitForFinish(started.turn)
    _ = try await h.coordinator.sessions.turnInterrupt(TurnInterrupt.Params(threadId: other.id))
    try await h.waitForFinish(active)
  }

  /// The phone mints the thread id; anything but a lowercase UUID is refused before anything is made.
  @Test func threadStartRefusesAThreadIdThatIsNotALowercaseUUID() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let app = try h.folder("app")
    let environment = try await h.environment("App", [app])
    for threadId in ["thread-1", UUID().uuidString.uppercased(), "", UUID().uuidString.lowercased() + " "] {
      let error = try #require(
        failure(
          try await run(
            h.executor, .threadStart,
            ThreadStart.Params(
              threadId: threadId, environmentId: environment.id, connectionId: connection.id, folder: app,
              text: "hi")
          )))
      #expect(error.code == ErrorCode.protocolInvalid.rawValue)
      #expect(error.details?["reason"]?.stringValue == "invalid_thread_id")
    }
    #expect(try h.db.listThreads(ThreadFilter(includeArchived: true)).isEmpty)
  }

  /// The boundary rule itself: code kept, `turnId` kept, the text replaced only where it may carry
  /// store, process, or foreign-error text.
  // MARK: - Environment edits

  @Test func environmentCreateValidatesFoldersOnThisMacAndRunsOnce() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let app = try h.folder("app")
    // A thread in `app` gives it an automatic environment, which the new environment takes over.
    let thread = try await h.newThread(connection, in: app)
    let automatic = try #require(try h.db.thread(id: thread.id)?.environmentId)
    let environmentId = UUID().uuidString.lowercased()

    // A folder that is not on this Mac refuses the whole create, naming it; nothing changes.
    let missing = h.base + "/not-here"
    let refused = try await run(
      h.executor, .environmentCreate,
      EnvironmentCreate.Params(
        name: "Work", folders: [app, missing], environmentId: environmentId, deviceId: "mac"))
    let error = try #require(failure(refused))
    #expect(error.code == ErrorCode.protocolInvalid.rawValue)
    #expect(error.message == "Folder \(missing) does not exist.")
    #expect(error.details?["folder"] == .string(missing))
    #expect(try h.db.environment(id: environmentId) == nil)
    #expect(try h.db.thread(id: thread.id)?.environmentId == automatic)

    let params = EnvironmentCreate.Params(
      name: "Work", folders: [app], environmentId: environmentId, deviceId: "mac")
    let created = try result(
      try await run(h.executor, .environmentCreate, params), as: EnvironmentCreate.Result.self
    ).environment
    #expect(created.id == environmentId && created.manual && created.name == "Work")
    #expect(created.folders.map(\.path) == [SessionService.canonicalDirectory(app)])
    #expect(try h.db.thread(id: thread.id)?.environmentId == environmentId)
    #expect(try h.db.environment(id: automatic) == nil)

    // The phone trying again after a lost reply (a new command id) gets the same environment.
    let again = try result(
      try await run(h.executor, .environmentCreate, params), as: EnvironmentCreate.Result.self
    ).environment
    #expect(again.id == environmentId)
    #expect(try h.db.listEnvironments().filter(\.manual).count == 1)

    // An id the phone did not mint as a lowercase UUID is refused before anything.
    let badId = try await run(
      h.executor, .environmentCreate,
      EnvironmentCreate.Params(name: "Odd", folders: [try h.folder("odd")], environmentId: "Not-A-UUID"))
    #expect(failure(badId)?.details?["reason"] == "invalid_environment_id")
  }

  @Test func environmentUpdateAndDeleteRunOnTheMac() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let app = try h.folder("app")
    let docs = try h.folder("docs")
    let thread = try await h.newThread(connection, in: app)
    let environment = try await h.environment("Work", [app])

    let updated = try result(
      try await run(
        h.executor, .environmentUpdate,
        EnvironmentUpdate.Params(
          environmentId: environment.id, name: "Docs", addFolders: [docs], removeFolders: [app])),
      as: EnvironmentUpdate.Result.self
    ).environment
    #expect(updated.name == "Docs")
    #expect(updated.folders.map(\.path) == [SessionService.canonicalDirectory(docs)])
    // The thread's folder left the environment, so it is back in an automatic one.
    let moved = try #require(try h.db.thread(id: thread.id)?.environmentId)
    #expect(moved != environment.id)
    #expect(try h.db.environment(id: moved)?.manual == false)

    // A folder that is not on this Mac is refused, and the environment is left as it was.
    let refused = try await run(
      h.executor, .environmentUpdate,
      EnvironmentUpdate.Params(environmentId: environment.id, addFolders: [h.base + "/not-here"]))
    #expect(failure(refused)?.code == ErrorCode.protocolInvalid.rawValue)
    #expect(try h.db.environment(id: environment.id)?.folders.count == 1)

    let deleted = try result(
      try await run(h.executor, .environmentDelete, EnvironmentDelete.Params(environmentId: environment.id)),
      as: EnvironmentDelete.Result.self)
    #expect(deleted.environmentId == environment.id)
    #expect(try h.db.environment(id: environment.id) == nil)
    let gone = try await run(
      h.executor, .environmentDelete, EnvironmentDelete.Params(environmentId: environment.id))
    #expect(failure(gone)?.code == ErrorCode.notFound.rawValue)
    // An automatic environment can be deleted from the phone too; its thread moves to "No folder".
    let automatic = try result(
      try await run(h.executor, .environmentDelete, EnvironmentDelete.Params(environmentId: moved)),
      as: EnvironmentDelete.Result.self)
    #expect(automatic.environmentId == moved)
    #expect(try h.db.thread(id: thread.id)?.environmentId == nil)
  }

  @Test func wireErrorKeepsTheCodeAndTurnIdAndReplacesUnsafeText() {
    let row = "PostgreSQL: [23505] duplicate key value DETAIL: Key (id)=(t-1) already exists."
    let internalWithTurn = RelayExecutor.wireError(
      WorkspaceError(.internalError, row, details: ["turnId": "turn-1", "cause": ["sql": "SELECT 1"]]))
    #expect(internalWithTurn.replaced)
    #expect(internalWithTurn.error.code == ErrorCode.internalError.rawValue)
    #expect(internalWithTurn.error.message == RelayExecutor.couldNotRun)
    #expect(internalWithTurn.error.details == ["turnId": "turn-1"])

    let foreign = RelayExecutor.wireError(WorkspaceError(.internalError, "Error Domain=NSPOSIXErrorDomain"))
    #expect(foreign.error.message == RelayExecutor.couldNotRun)
    #expect(foreign.error.details == nil)

    let constraint = RelayExecutor.wireError(
      WorkspaceError(
        .protocolInvalid, "PostgreSQL: [23502] Failing row contains (/Users/me/app, secret text).",
        details: ["reason": "x", "turnId": "turn-2"]))
    #expect(constraint.error.code == "protocol_invalid")
    #expect(constraint.error.message == RelayExecutor.couldNotRun)
    #expect(constraint.error.details == ["reason": "x", "turnId": "turn-2"])

    let launch = RelayExecutor.wireError(
      WorkspaceError(.missingExecutable, "Could not start /opt/tools/codex: Exec format error"))
    #expect(launch.error.code == "missing_executable")
    #expect(launch.error.message == RelayExecutor.couldNotRun)

    let ordinary = RelayExecutor.wireError(
      WorkspaceError(
        .submissionUnknown, "The runtime did not acknowledge the turn.", details: ["turnId": "t"]))
    #expect(!ordinary.replaced)
    #expect(ordinary.error.message == "The runtime did not acknowledge the turn.")
    #expect(ordinary.error.details == ["turnId": "t"])
  }

  // MARK: - turn.interrupt and request.respond

  @Test func relayedInterruptStopsARunningTurn() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    // The fixture keeps a "hang" turn running until it is interrupted.
    let started = try result(
      try await run(h.executor, .turnSend, TurnSend.Params(threadId: thread.id, text: "hang around")),
      as: TurnSend.Result.self
    ).turn
    #expect(started.status != .terminal)
    let reply = try await run(h.executor, .turnInterrupt, TurnInterrupt.Params(threadId: thread.id))
    let stopped = try result(reply, as: TurnInterrupt.Result.self).turn
    #expect(stopped.id == started.id)
    #expect([.stopping, .terminal].contains(stopped.status))
    try await h.waitForFinish(started)
    let ended = try #require(try h.db.turn(id: started.id))
    #expect(ended.status == .terminal)
    #expect(ended.outcome == .cancelled)
    // Nothing is active any more: a second interrupt is the local `not_found`, as a reply.
    let again = try #require(
      failure(try await run(h.executor, .turnInterrupt, TurnInterrupt.Params(threadId: thread.id))))
    #expect(again.code == ErrorCode.notFound.rawValue)
  }

  /// Opens a pending approval on a new thread and returns it with the turn that is waiting on it.
  private func openApproval(_ h: RelayHarness) async throws -> (turn: Turn, request: RuntimeRequest) {
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let turn = try result(
      try await run(h.executor, .turnSend, TurnSend.Params(threadId: thread.id, text: "please approve this")),
      as: TurnSend.Result.self
    ).turn
    let opened = try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }
    let request = try #require(try opened.payload["runtimeRequest"]?.decode(RuntimeRequest.self))
    return (turn, request)
  }

  @Test func relayedAnswerResolvesAPendingRequest() async throws {
    let log = AnswerLog()
    let h = try await countingHarness(log)
    defer { Task { await h.close() } }
    let (turn, request) = try await openApproval(h)
    #expect(try h.db.runtimeRequest(id: request.id)?.state == .pending)
    let reply = try await run(
      h.executor, .requestRespond, RequestRespond.Params(requestId: request.id, decision: .allowOnce))
    let resolved = try result(reply, as: RequestRespond.Result.self).request
    #expect(resolved.id == request.id)
    #expect(resolved.state == .resolved)
    #expect(await log.answered == [request.nativeRequestId])
    #expect(try h.db.runtimeRequest(id: request.id)?.state == .resolved)
    try await h.waitForFinish(turn)
    #expect(try h.db.turn(id: turn.id)?.outcome == .completed)
    #expect(await log.answered.count == 1)
  }

  @Test func relayedAnswerToAnAnsweredRequestIsStale() async throws {
    let log = AnswerLog()
    let h = try await countingHarness(log)
    defer { Task { await h.close() } }
    let (turn, request) = try await openApproval(h)
    // The Mac answers first, locally.
    _ = try await h.coordinator.sessions.requestRespond(
      RequestRespond.Params(requestId: request.id, decision: .allowOnce))
    let late = try #require(
      failure(
        try await run(
          h.executor, .requestRespond, RequestRespond.Params(requestId: request.id, decision: .deny))))
    #expect(late.code == ErrorCode.staleRuntimeRequest.rawValue)
    #expect(await log.answered == [request.nativeRequestId])
    #expect(try h.db.runtimeRequest(id: request.id)?.state == .resolved)
    try await h.waitForFinish(turn)
  }

  // MARK: - thread.history

  /// Stores one item per payload on a new thread, in order, and returns the thread with them.
  private func history(
    _ h: RelayHarness, _ payloads: [JSONValue]
  ) async throws -> (thread: String, items: [DisplayItem]) {
    let thread = try await h.newThread(try await h.addCodex(), in: try h.folder("work")).id
    for (index, payload) in payloads.enumerated() {
      _ = try h.db.insertDisplayItem(
        DisplayItem(
          id: "\(thread)-\(index)", threadId: thread, role: .assistant, type: "agentMessage",
          payload: payload, sequence: index, provenance: .live))
    }
    return (thread, try h.db.displayItems(threadId: thread))
  }

  private func chunk(
    _ h: RelayHarness, _ thread: String, before: Int? = nil, offset: Int = 0, digest: String? = nil
  ) async throws -> (result: ThreadHistoryChunk.Result, bytes: Data) {
    let reply = try await run(
      h.executor, .threadHistory,
      ThreadHistoryChunk.Params(threadId: thread, before: before, offset: offset, digest: digest))
    let answer = try result(reply, as: ThreadHistoryChunk.Result.self)
    #expect(answer.offset == offset)
    return (answer, try #require(Data(base64Encoded: answer.chunk)))
  }

  /// Every chunk of one page, joined and decoded. `between` runs after each chunk.
  private func page(
    _ h: RelayHarness, _ thread: String, before: Int? = nil, between: () throws -> Void = {}
  ) async throws -> ThreadHistoryPage {
    let first = try await chunk(h, thread, before: before)
    let (total, digest) = (first.result.total, first.result.digest)
    var bytes = first.bytes
    try between()
    while bytes.count < total {
      let next = try await chunk(h, thread, before: before, offset: bytes.count, digest: digest)
      try #require(next.result.total == total && next.result.digest == digest)
      try #require(!next.bytes.isEmpty && next.bytes.count <= ThreadHistoryChunk.chunkBytes)
      bytes += next.bytes
      try between()
    }
    #expect(bytes.count == total)
    #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest)
    return try JSONCoding.decoder.decode(ThreadHistoryPage.self, from: bytes)
  }

  @Test func historyReturnsTheNewestPageFirst() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let (thread, items) = try await history(h, (0..<10).map { ["text": .string("item \($0)")] })
    let first = try await chunk(h, thread)
    #expect(first.result.total == first.bytes.count)
    let page = try JSONCoding.decoder.decode(ThreadHistoryPage.self, from: first.bytes)
    #expect(page.items == items && items.count == 10)
    #expect(page.next == nil)
  }

  @Test func historyPagesByBytes() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let text = String(repeating: "x", count: 60_000)
    let (thread, items) = try await history(h, (0..<8).map { ["text": .string("\($0)" + text)] })
    let newest = try await page(h, thread)
    #expect(newest.items == Array(items.suffix(3)))
    #expect(newest.next == items[5].sequence)
    let middle = try await page(h, thread, before: newest.next)
    #expect(middle.items == Array(items[2..<5]))
    #expect(middle.next == items[2].sequence)
    let oldest = try await page(h, thread, before: middle.next)
    #expect(oldest.items == Array(items[0..<2]))
    #expect(oldest.next == nil)
    // Below the first item there is nothing: an empty last page, not an error.
    #expect(try await page(h, thread, before: 0) == ThreadHistoryPage(items: [], next: nil))
  }

  /// Many small items: the page is cut by bytes wherever the database reads happen to end.
  @Test func historyReachesTheStartOfALongThreadWithNoItemTwice() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let text = String(repeating: "y", count: 2_000)
    let (thread, items) = try await history(h, (0..<200).map { ["text": .string("\($0)" + text)] })
    var read: [DisplayItem] = []
    var before: Int?
    var pages = 0
    repeat {
      let next = try await page(h, thread, before: before)
      read = next.items + read
      before = next.next
      pages += 1
    } while before != nil && pages < 10
    #expect(pages == 3)
    #expect(read == items)
  }

  @Test func anItemLargerThanAChunkArrivesWhole() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let (thread, items) = try await history(
      h, [["text": "older"], ["output": .string(String(repeating: "z", count: 600 * 1024))]])
    let newest = try await page(h, thread)
    #expect(newest.items == [items[1]])
    #expect(newest.next == items[1].sequence)
    #expect(try await page(h, thread, before: newest.next).items == [items[0]])
  }

  @Test func anItemOverTheSyncLimitIsTruncatedAsSyncTruncatesIt() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let payload: JSONValue = ["output": .string(String(repeating: "z", count: 2 * 1024 * 1024))]
    let (thread, _) = try await history(h, [payload])
    let sent = try #require(try await page(h, thread).items.first)
    #expect(sent.payload == SyncFilter.truncated(payload))
    #expect(sent.payload["truncated"] == true)
  }

  @Test func aPageThatChangesMidReadReportsANewDigest() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let text = String(repeating: "x", count: 150_000)
    let (thread, items) = try await history(h, [["text": .string(text)]])
    let first = try await chunk(h, thread)
    #expect(first.result.total > ThreadHistoryChunk.chunkBytes)
    // The same length, so only the digest can tell.
    let sameLength = String(repeating: "y", count: 150_000)
    _ = try h.db.updateDisplayItem(id: items[0].id) { $0.payload = ["text": .string(sameLength)] }
    let second = try await chunk(h, thread, offset: first.bytes.count)
    #expect(second.result.total == first.result.total)
    #expect(second.result.digest != first.result.digest)
    _ = try h.db.updateDisplayItem(id: items[0].id) { $0.payload = ["text": .string(text + " and more")] }
    let third = try await chunk(h, thread, offset: first.bytes.count)
    #expect(third.result.total == first.result.total + " and more".utf8.count)
    #expect(![first.result.digest, second.result.digest].contains(third.result.digest))
  }

  @Test func aReadWithItsDigestCompletesWhileTheLastItemKeepsChanging() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    var text = String(repeating: "x", count: 400_000)
    let (thread, items) = try await history(h, [["text": .string(text)]])
    var changes = 0
    let read = try await page(h, thread) {
      text += " more"
      changes += 1
      let grown = text
      _ = try h.db.updateDisplayItem(id: items[0].id) { $0.payload = ["text": .string(grown)] }
    }
    #expect(changes == 4)
    #expect(read == ThreadHistoryPage(items: items))
    #expect(try await page(h, thread).items.first?.payload == ["text": .string(text)])
  }

  @Test func aPageIsHeldForAMinuteAfterItWasLastServed() async throws {
    let clock = TestClock()
    let h = try await RelayHarness.start(now: { clock.now })
    defer { Task { await h.close() } }
    let (thread, items) = try await history(h, [["text": "one"]])
    let first = try await chunk(h, thread).result
    _ = try h.db.updateDisplayItem(id: items[0].id) { $0.payload = ["text": "two"] }
    // Each answer holds it for another minute.
    for _ in 0..<2 {
      clock.advance(.seconds(59))
      #expect(try await chunk(h, thread, digest: first.digest).result == first)
    }
    clock.advance(.seconds(60))
    let fresh = try await chunk(h, thread, digest: first.digest).result
    #expect(fresh.digest != first.digest)
    #expect(await h.executor.historyPages.count == 1)
  }

  @Test func atMostFourPagesAreHeld() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let (thread, items) = try await history(h, [["text": "0"]])
    var served: [ThreadHistoryChunk.Result] = []
    func change(_ version: Int) async throws {
      _ = try h.db.updateDisplayItem(id: items[0].id) { $0.payload = ["text": .string("\(version)")] }
      served.append(try await chunk(h, thread).result)
      #expect(await h.executor.historyPages.count == min(served.count, 4))
    }
    for version in 0..<4 { try await change(version) }
    // Served again, the oldest outlives the second when a fifth arrives.
    #expect(try await chunk(h, thread, digest: served[0].digest).result == served[0])
    try await change(4)
    #expect(try await chunk(h, thread, digest: served[0].digest).result == served[0])
    #expect(try await chunk(h, thread, digest: served[1].digest).result == served[4])
    #expect(await h.executor.historyPages.count == 4)
  }

  @Test func unchangedRowsGiveIdenticalBytes() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let (thread, _) = try await history(
      h, (0..<5).map { ["text": .string("\($0)"), "b": 1, "a": ["z": true, "y": .null], "status": "done"] })
    let once = try await chunk(h, thread)
    #expect(once.result.digest.count == 64)
    // Without a digest each call encodes the page afresh: the same digest, total and bytes.
    for _ in 0..<5 { #expect(try await chunk(h, thread).result == once.result) }
    #expect(await h.executor.historyPages.count == 1)
  }

  /// The link's encoder writes `/` as `\/`, so the base64 of these bytes, about a third `/`, is longer on
  /// the wire than its own length. A full chunk of them still fits in a host's frame.
  @Test func aFullChunkFitsInAHostFrame() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let (thread, _) = try await history(
      h, [["text": .string(String(repeating: "\u{FFFFF}", count: 100_000))]])
    let reply = try await run(
      h.executor, .threadHistory, ThreadHistoryChunk.Params(threadId: thread, before: nil, offset: 0))
    let answer = try result(reply, as: ThreadHistoryChunk.Result.self)
    #expect(Data(base64Encoded: answer.chunk)?.count == ThreadHistoryChunk.chunkBytes)
    #expect(answer.chunk.filter { $0 == "/" }.count > answer.chunk.count / 4)
    #expect(try JSONEncoder().encode(reply).count < RelayLimits.hostFrameMax)
  }

  @Test func anOffsetPastTheEndIsInvalid() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let (thread, _) = try await history(h, [["text": "one"]])
    let first = try await chunk(h, thread).result
    let total = first.total
    for offset in [total, total + 1, 1 << 40, -1] {
      let refused = try #require(
        failure(
          try await run(
            h.executor, .threadHistory,
            ThreadHistoryChunk.Params(threadId: thread, before: nil, offset: offset))))
      #expect(refused.code == ErrorCode.protocolInvalid.rawValue)
      #expect(
        refused.details == [
          "reason": "offset_out_of_range", "total": .number(Double(total)), "digest": .string(first.digest),
        ])
    }
    #expect(try await chunk(h, thread, offset: total - 1).bytes == Data("}".utf8))
  }

  @Test func anUnknownThreadIsNotFound() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    func code(_ thread: String) async throws -> String? {
      failure(
        try await run(
          h.executor, .threadHistory, ThreadHistoryChunk.Params(threadId: thread, before: nil, offset: 0)))?
        .code
    }
    #expect(try await code("t-none") == ErrorCode.notFound.rawValue)
    // One the owner deleted is gone to the phone too.
    let (thread, _) = try await history(h, [["text": "one"]])
    _ = try h.db.markThreadDeleted(id: thread, at: Timestamp.now())
    #expect(try await code(thread) == ErrorCode.notFound.rawValue)
  }

  @Test func theLocalSocketRefusesIt() async throws {
    let h = try await RelayHarness.start()
    defer { Task { await h.close() } }
    let error = await #expect(throws: WorkspaceError.self) {
      _ = try await h.client.request(
        ThreadHistoryChunk.self, ThreadHistoryChunk.Params(threadId: "t", before: nil, offset: 0))
    }
    #expect(error?.code == .unsupportedCapability)
  }

  // MARK: - turn.lookup

  @Test func turnLookupAnswersNoneForARefusedSteer() async throws {
    let (injected, _) = AsyncStream<AdapterEvent>.makeStream()
    let log = SteerLog()
    let h = try await RelayHarness.start(
      adapterFactory: steerFactory(log: log, canSteer: true, injected: injected))
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    _ = try result(
      try await run(h.executor, .turnSend, TurnSend.Params(threadId: thread.id, text: "first")),
      as: TurnSend.Result.self)
    await log.setRefusal(WorkspaceError(.protocolInvalid, "Another turn is running."))
    let id = UUID().uuidString.lowercased()
    let refused = try #require(
      failure(
        try await run(h.executor, id: id, .turnSend, TurnSend.Params(threadId: thread.id, text: "also"))))
    #expect(refused.details?["turnId"] == nil)
    #expect(refused.details?["itemId"] != nil)
    let lookup = try result(
      try await run(h.executor, .turnLookup, TurnLookup.Params(operationId: id, threadId: thread.id)),
      as: TurnLookup.Result.self)
    #expect(lookup.state == .none)
    #expect(lookup.turn == nil)
  }

  @Test func turnLookupFindsASteeredSend() async throws {
    let (injected, _) = AsyncStream<AdapterEvent>.makeStream()
    let log = SteerLog()
    let h = try await RelayHarness.start(
      adapterFactory: steerFactory(log: log, canSteer: true, injected: injected))
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let first = try result(
      try await run(h.executor, .turnSend, TurnSend.Params(threadId: thread.id, text: "first")),
      as: TurnSend.Result.self
    ).turn
    let id = UUID().uuidString.lowercased()
    let steered = try result(
      try await run(h.executor, id: id, .turnSend, TurnSend.Params(threadId: thread.id, text: "also")),
      as: TurnSend.Result.self)
    #expect(steered.turn.id == first.id)
    #expect(steered.itemId != nil)
    let found = try result(
      try await run(h.executor, .turnLookup, TurnLookup.Params(operationId: id, threadId: thread.id)),
      as: TurnLookup.Result.self)
    #expect(found.state == .found)
    #expect(found.turn?.id == first.id)
    let elsewhere = try result(
      try await run(h.executor, .turnLookup, TurnLookup.Params(operationId: id, threadId: "t-other")),
      as: TurnLookup.Result.self)
    #expect(elsewhere.state == .none)
  }

  @Test func turnLookupReportsInFlightFoundAndNone() async throws {
    let h = try await RelayHarness.start(extraEnvironment: ["B4APP_CODEX_REQUEST_TIMEOUT": "2"])
    defer { Task { await h.close() } }
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection, in: try h.folder("work"))
    let id = UUID().uuidString.lowercased()
    func lookup(_ operationId: String, on threadId: String? = nil) async throws -> TurnLookup.Result {
      try result(
        try await run(
          h.executor, .turnLookup,
          TurnLookup.Params(operationId: operationId, threadId: threadId ?? thread.id)),
        as: TurnLookup.Result.self)
    }

    // The fixture swallows the submission, so the send stays in flight until the request times out.
    let executor = h.executor
    let send = Task {
      try await run(executor, id: id, .turnSend, TurnSend.Params(threadId: thread.id, text: "please swallow"))
    }
    var seen: TurnLookup.State?
    for _ in 0..<200 {
      seen = try await lookup(id).state
      if seen == .inFlight { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(seen == .inFlight)
    #expect(try await lookup(id).turn == nil)
    // In flight on this thread only: asked about another thread, the answer is `none`.
    #expect(try await lookup(id, on: "t-other").state == .none)
    // The same id as another method, while the send runs, is refused rather than handed its reply.
    let app = try h.folder("app")
    let environment = try await h.environment("App", [app])
    let reused = try await run(
      h.executor, id: id, .threadStart,
      ThreadStart.Params(
        threadId: UUID().uuidString.lowercased(), environmentId: environment.id, connectionId: connection.id,
        folder: app, text: "hi"))
    let refusal = try #require(failure(reused))
    #expect(refusal.code == ErrorCode.protocolInvalid.rawValue)
    #expect(refusal.details?["reason"]?.stringValue == "operation_reused")

    // Ended with an error, but the turn exists: `found`.
    _ = try await send.value
    let found = try await lookup(id)
    #expect(found.state == .found)
    #expect(found.turn?.operationId == id)
    #expect(found.turn?.threadId == thread.id)

    let none = try await lookup(UUID().uuidString.lowercased())
    #expect(none.state == .none)
    #expect(none.turn == nil)
  }
}
