import Foundation
import NIOTransport
import Observation
import Synchronization
import Testing
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator
@testable import WorkspaceUI

/// The fake Codex runtime shipped with the adapter tests.
let fakeCodex =
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("CodexAdapterTests/Fixtures/fake-codex.py").path

/// A real coordinator on temporary directories with the model connected over its socket, so model
/// tests exercise the same snapshot, event, and command paths the apps use.
@MainActor
struct ModelHarness {
  let coordinator: RunningCoordinator
  let model: WorkspaceModel
  let workDir: String

  static func start(
    secretStore: any SecretStore = MemorySecretStore(), extraEnvironment: [String: String] = [:],
    adapterFactory: SessionService.AdapterFactory? = nil
  ) async throws -> ModelHarness {
    let base = NSTemporaryDirectory() + "b4ui-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: base + "/work", withIntermediateDirectories: true)
    let paths = try EphemeralPostgres.paths(runtimeDir: base + "/rt", dataDir: base + "/data")
    var env = ProcessInfo.processInfo.environment
    env["B4APP_NODE_PATH"] = "/nonexistent/node"
    env["ANTHROPIC_API_KEY"] = nil
    for (key, value) in extraEnvironment { env[key] = value }
    try signInTestAccount(paths)
    guard
      case .running(let coordinator) = try await Coordinator.start(
        options: CoordinatorOptions(
          paths: paths, environment: env, secretStore: secretStore, adapterFactory: adapterFactory,
          checkRetryDelays: [.zero, .zero]))
    else { throw WorkspaceError(.internalError, "expected running") }
    let socketPath = paths.socketPath
    let model = WorkspaceModel(transportProvider: {
      try await UnixSocketTransport.connect(path: socketPath, timeout: .seconds(5))
    })
    model.connect()
    guard await model.settledLink() == .ready else {
      throw WorkspaceError(.internalError, "the model did not connect: \(model.linkMessage ?? "no message")")
    }
    return ModelHarness(coordinator: coordinator, model: model, workDir: base + "/work")
  }

  func stop() async {
    await model.disconnect()
    await coordinator.close()
  }
}

/// Since the per-account split (sign-in plan, Task 9) a coordinator with nobody signed in refuses store
/// commands: register an active local account whose database is the coordinator's own, which the
/// coordinator restores at start.
nonisolated func signInTestAccount(_ paths: PlatformPaths) throws {
  let endpoint = paths.postgres
  let registry = try AccountRegistry(
    endpoint: endpoint, binDir: endpoint.binDir!,
    databaseName: AccountManager.registryDatabaseName(for: endpoint))
  defer { registry.close() }
  guard try registry.active() == nil else { return }
  let row = AccountRow(
    id: AccountRegistry.newId(), hubURL: "http://localhost:8080", hubUserId: "o-test/u-ui", deviceId: "local",
    database: endpoint.database, displayName: "Test", orgName: "Test Org")
  try registry.insert(row)
  try registry.activate(id: row.id, tokenRef: SecretRef.make().rawValue)
}

/// One wake-up of `waitUntil`: fired by a change to observed state the condition read, by a
/// `ConditionNudge`, or by the deadline, whichever comes first.
nonisolated final class Wakeup: Sendable {
  private let state = Mutex<(fired: Bool, continuation: CheckedContinuation<Void, Never>?)>((false, nil))

  func fire() {
    let continuation = state.withLock { state in
      state.fired = true
      defer { state.continuation = nil }
      return state.continuation
    }
    continuation?.resume()
  }

  func wait() async {
    await withCheckedContinuation { continuation in
      let fired = state.withLock { state in
        if !state.fired { state.continuation = continuation }
        return state.fired
      }
      if fired { continuation.resume() }
    }
  }
}

/// Wakes every pending `waitUntil` to check again, for state the observation system cannot see:
/// `ScriptedTransport` posts one with each command it records and each event it emits. A wake-up
/// whose condition still fails costs one more check.
nonisolated enum ConditionNudge {
  private static let pending = Mutex<[ObjectIdentifier: Wakeup]>([:])

  static func post() {
    for wakeup in pending.withLock({ Array($0.values) }) { wakeup.fire() }
  }

  fileprivate static func register(_ wakeup: Wakeup) {
    pending.withLock { $0[ObjectIdentifier(wakeup)] = wakeup }
  }

  fileprivate static func unregister(_ wakeup: Wakeup) {
    _ = pending.withLock { $0.removeValue(forKey: ObjectIdentifier(wakeup)) }
  }
}

/// Returns once `condition` holds. It is checked now and again after each change to an observed
/// property it read (the model is `@Observable`) or a `ConditionNudge`, never on a clock. `onChange`
/// fires as a property is about to change; the check runs on the main actor's next turn, after the
/// write. The timeout only ends a test that would otherwise hang; the expected path never waits on it.
@MainActor
func waitUntil(
  _ what: String, timeout: Duration = .seconds(60), _ condition: @MainActor () -> Bool
) async throws {
  let deadline = ContinuousClock.now + timeout
  while true {
    let wakeup = Wakeup()
    ConditionNudge.register(wakeup)
    defer { ConditionNudge.unregister(wakeup) }
    let met = withObservationTracking {
      condition()
    } onChange: {
      wakeup.fire()
    }
    if met { return }
    guard ContinuousClock.now < deadline else {
      throw WorkspaceError(.internalError, "timed out waiting for \(what)")
    }
    let alarm = Task {
      guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
      wakeup.fire()
    }
    await wakeup.wait()
    alarm.cancel()
  }
}

@Suite(.serialized) @MainActor struct WorkspaceModelTests {
  @Test func settledLinkReturnsWhenTheConnectionFails() async {
    let model = WorkspaceModel(transportProvider: {
      throw WorkspaceError(.endpointUnavailable, "no coordinator")
    })
    model.connect()
    #expect(await model.settledLink() == .unavailable)
    #expect(model.linkMessage?.contains("no coordinator") == true)
    // Already settled: returns at once.
    #expect(await model.settledLink() == .unavailable)
  }

  @Test func sidebarStateFollowsTurnEventsAndArchivedThreadsHideUntilAsked() async throws {
    let h = try await ModelHarness.start()
    let model = h.model
    let connection = try #require(
      await model.addConnection(kind: .codex, label: "Fake Codex", executablePath: fakeCodex))
    #expect(connection.status == .ready)
    await model.createThread(connectionId: connection.id, directory: h.workDir, title: "first")
    let thread = try #require(model.threads.first)
    #expect(model.threadState(thread) == .idle)

    model.composerText = "hang around"
    await model.send()
    try await waitUntil("running") { model.threadState(thread) == .running }
    await model.stop()
    try await waitUntil("idle again") { model.threadState(thread) == .idle && model.activeTurns.isEmpty }

    await model.updateThread(id: thread.id, archived: true)
    try await waitUntil("archived") { model.threads.first?.archived == true }
    #expect(model.orderedThreads.isEmpty)
    #expect(model.threads.filter(\.archived).map(\.id) == [thread.id])
    await model.updateThread(id: thread.id, archived: false)
    try await waitUntil("unarchived") { model.orderedThreads.map(\.id) == [thread.id] }
    await model.updateThread(id: thread.id, title: "renamed")
    try await waitUntil("renamed") { model.threads.first?.title == "renamed" }
    await h.stop()
  }

  @Test func draftsAreSavedAfterTypingStopsAndFlushedOnDemand() async throws {
    let h = try await ModelHarness.start()
    let model = h.model
    model.draftSaveDelay = .milliseconds(150)
    let connection = try #require(
      await model.addConnection(kind: .codex, label: "Fake Codex", executablePath: fakeCodex))
    await model.createThread(connectionId: connection.id, directory: h.workDir, title: "drafty")
    let thread = try #require(model.threads.first)
    try await waitUntil("detail loaded") { model.detail?.thread.id == thread.id }

    model.composerText = "half a"
    model.composerText = "half a thought"
    #expect(model.draftSaveTask != nil)
    try await waitUntil("debounced save") { model.draftSaveTask == nil }
    let saved = try h.coordinator.accounts.current!.database.draft(threadId: thread.id)
    #expect(saved?.text == "half a thought")

    model.composerText = "half a thought, then quit"
    await model.persistDraftNow()
    let store = try #require(h.coordinator.accounts.current).database
    #expect(try store.draft(threadId: thread.id)?.text == "half a thought, then quit")

    // Reopening restores the draft without scheduling another write.
    model.selectedThreadId = nil
    await model.openThread(id: thread.id)
    #expect(model.composerText == "half a thought, then quit")
    #expect(model.draftSaveTask == nil)
    await h.stop()
  }

  /// New thread empties the pane for the composer: the open thread's unsent text is kept, nothing is
  /// selected, the field is asked for the cursor, and the iPhone moves to the detail column.
  @Test func openNewThreadClearsTheSelectionAndFocuses() async throws {
    let h = try await ModelHarness.start()
    let model = h.model
    model.draftSaveDelay = .seconds(60)
    let connection = try #require(
      await model.addConnection(kind: .codex, label: "Fake Codex", executablePath: fakeCodex))
    await model.createThread(connectionId: connection.id, directory: h.workDir, title: "left open")
    let thread = try #require(model.threads.first)
    try await waitUntil("detail loaded") { model.detail?.thread.id == thread.id }
    model.composerText = "an unsent thought"
    let focus = model.newThreadFocusRequest
    let detail = model.detailRequest

    await model.openNewThread()
    #expect(model.selectedThreadId == nil)
    #expect(model.newThreadFocusRequest == focus + 1)
    #expect(model.detailRequest == detail + 1)
    // A new thread keeps the iPhone on the detail column.
    #expect(model.sidebarRequest == 0)
    let store = try #require(h.coordinator.accounts.current).database
    #expect(try store.draft(threadId: thread.id)?.text == "an unsent thought")
    await h.stop()
  }

  @Test func openNewThreadWithAEnvironmentPreselectsIt() async throws {
    let model = try await ListFixture.model()
    // With nothing remembered the default is "No folder"; Marketing site is asked for.
    #expect(model.newThreadDraft.isNoFolder)
    model.selectedThreadId = "asks"
    await model.openNewThread(environmentId: ListFixture.marketing)
    #expect(model.selectedThreadId == nil)
    #expect(model.newThreadDraft.environmentId == ListFixture.marketing)
    // Without an environment the draft keeps its choice.
    await model.openNewThread()
    #expect(model.newThreadDraft.environmentId == ListFixture.marketing)
  }

  /// A snapshot without the open thread (deleted while the link was down) leaves nothing selected.
  @Test func aSnapshotWithoutTheOpenThreadClearsTheSelection() async throws {
    let transport = ScriptedTransport()
    let model = try await ListFixture.model(transport)
    model.selectedThreadId = "asks"
    transport.set(threads: ListFixture.threads.filter { $0.id != "asks" })
    try await model.refreshSnapshot()
    #expect(model.selectedThreadId == nil)
    #expect(model.sidebarRequest == 1)
  }

  /// The iPhone's column slides away empty when its thread goes, not as a new thread nobody asked for. A wide
  /// window has the new thread beside the list, and a new thread that is asked for is always drawn.
  @Test func aThreadThatGoesLeavesThePhonesColumnEmpty() async throws {
    let transport = ScriptedTransport()
    let model = try await ListFixture.model(transport)
    model.tabsEnabled = true
    model.selectedThreadId = "asks"
    transport.set(threads: ListFixture.threads.filter { $0.id != "asks" })
    try await model.refreshSnapshot()
    #expect(model.sidebarRequest == 1)
    #expect(model.detailPane == .leaving)
    model.tabsEnabled = false
    #expect(model.detailPane == .newThread)
    model.tabsEnabled = true
    // Selected only once the link is up, so nothing is until then.
    model.requestOpenThread("waits")
    #expect(model.selectedThreadId == nil && model.detailPane == .opening)
    await model.openNewThread()
    #expect(model.detailPane == .newThread)
  }

  /// Opening a thread that no longer exists (a stale notification or widget row) selects nothing.
  @Test func openingAThreadThatIsGoneClearsTheSelection() async throws {
    let model = try await ListFixture.model()
    await model.openThread(id: "deleted-since")
    #expect(model.selectedThreadId == nil)
    #expect(model.sidebarRequest == 1)
  }

  @Test func remediationNewThreadOpensTheComposer() async throws {
    let model = try await ListFixture.model()
    model.selectedThreadId = "asks"
    model.lastError = "The runtime no longer has this thread's native session."
    let focus = model.newThreadFocusRequest
    await model.perform(.newThread)
    #expect(model.selectedThreadId == nil)
    #expect(model.newThreadFocusRequest == focus + 1)
    #expect(model.lastError == nil)
  }
}

/// One turn's end must not clear a different turn of the thread that is running (the design keeps one
/// unfinished turn per thread; this makes a future ordering mistake visible instead of silent).
///
/// Every turn event also refetches the thread, and a refetch replaces its turns with what the store
/// reads, so the scripted store is kept in step with the turns sent, as the coordinator's is. With
/// the refetch at once, no check can pass only because it ran before a refetch (on a slow runner a
/// stale read removed turn C before it was looked for).
@Suite(.serialized) @MainActor struct TurnEndGuardTests {
  private static let running = PhoneFixture.turn("A", operationId: "op-a")

  private func open(clock: TestClock) async throws -> (WorkspaceModel, ScriptedTransport) {
    let running = Self.running
    let transport = PhoneFixture.transport(turns: [running])
    let model = try await PhoneFixture.model(transport, clock: clock)
    model.refetchDelay = .zero
    transport.emit(PhoneFixture.turnEvent(.turnStateChanged, running))
    try await waitUntil("A running") { model.activeTurns["t1"]?.id == "A" }
    return (model, transport)
  }

  private func ended(_ id: String) -> Turn {
    PhoneFixture.turn(id, operationId: "op-\(id)", status: .terminal)
  }

  /// Store `turn` (replacing a turn of its id) where a refetch reads it, then send its event.
  private func send(
    _ kind: EventKind, _ turn: Turn, on transport: ScriptedTransport, stored: inout [Turn]
  ) {
    stored.removeAll { $0.id == turn.id }
    stored.append(turn)
    transport.setRead(
      ThreadRead.Result(thread: PhoneFixture.thread(), turns: stored, items: [], requests: []))
    transport.emit(PhoneFixture.turnEvent(kind, turn))
  }

  @Test func aTurnEndingDoesNotClearAnotherTurnThatIsRunning() async throws {
    let (model, transport) = try await open(clock: TestClock())
    model.stopStates["t1"] = .waiting
    // A turn of its own for each kind, so each wait is on the event that iteration sent.
    var stored = [Self.running]
    for (kind, id) in [(EventKind.turnFinished, "B"), (.turnStateChanged, "C")] {
      send(kind, ended(id), on: transport, stored: &stored)
      try await waitUntil("\(id) seen") { model.detail?.turns.contains { $0.id == id } == true }
      #expect(model.activeTurns["t1"]?.id == "A")
      #expect(model.stopStates["t1"] == .waiting)
    }
    await model.disconnect()
  }

  @Test func aTurnEndingClearsItself() async throws {
    let (model, transport) = try await open(clock: TestClock())
    model.stopStates["t1"] = .waiting
    var stored = [Self.running]
    send(.turnFinished, ended("A"), on: transport, stored: &stored)
    try await waitUntil("A cleared") { model.activeTurns["t1"] == nil }
    #expect(model.stopStates["t1"] == nil)
    await model.disconnect()
  }

  @Test func aTurnEndingKeepsTheLiveTextOfAnotherRunningTurn() async throws {
    let (model, transport) = try await open(clock: TestClock())
    transport.emit(
      AdapterEvent(
        kind: .messageDelta, connectionId: "c1", threadId: "t1", nativeIds: ["itemId": "i1"],
        payload: ["delta": "x"]))
    try await waitUntil("streaming") { model.streams.isStreaming("i1") }
    var stored = [Self.running]
    send(.turnFinished, ended("B"), on: transport, stored: &stored)
    try await waitUntil("B seen") { model.detail?.turns.contains { $0.id == "B" } == true }
    #expect(model.streams.isStreaming("i1"))
    send(.turnFinished, ended("A"), on: transport, stored: &stored)
    try await waitUntil("ended") { !model.streams.isStreaming("i1") }
    await model.disconnect()
  }
}
