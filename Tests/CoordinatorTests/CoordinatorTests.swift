import Foundation
import NIOTransport
import Synchronization
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

private func temporaryPaths() throws -> PlatformPaths {
  let base = NSTemporaryDirectory() + "b4c-\(UUID().uuidString.prefix(8))"
  try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
  return try EphemeralPostgres.paths(runtimeDir: base + "/rt", dataDir: base + "/data")
}

/// Isolated environment: no PATH lookups succeed and HOME has no fallback installs, so the
/// provider inspections report "missing" deterministically.
private func isolatedEnvironment(_ paths: PlatformPaths) -> [String: String] {
  [
    "PATH": "/nonexistent", "HOME": paths.dataDir, "B4APP_NODE_PATH": "/nonexistent/node",
    ExecutableLocator.fallbackOverrideVariable: "",
  ]
}

private func startIsolated() async throws -> RunningCoordinator {
  let paths = try temporaryPaths()
  let outcome = try await Coordinator.startSignedIn(
    options: CoordinatorOptions(
      paths: paths, environment: isolatedEnvironment(paths), secretStore: MemorySecretStore()))
  guard case .running(let coordinator) = outcome else {
    throw WorkspaceError(.internalError, "expected running")
  }
  return coordinator
}

private func connect(_ coordinator: RunningCoordinator) async throws -> WorkspaceClient {
  try await UnixSocketTransport.client(path: coordinator.paths.socketPath)
}

@Suite(.serialized) struct CoordinatorSocketTests {
  @Test func repeatedConnectionsFinishBeforeTheirEventLoopsShutDown() async throws {
    let coordinator = try await startIsolated()
    do {
      for _ in 0..<40 {
        let client = try await connect(coordinator)
        #expect(try await client.request(SystemPing.self, EmptyParams()).pong)
        async let first: Void = client.close()
        async let second: Void = client.close()
        _ = await (first, second)
        await client.close()
      }
      await coordinator.close()
    } catch {
      await coordinator.close()
      throw error
    }
  }

  @Test func answersPingWithItsEpochAndRejectsUnknownMethods() async throws {
    let coordinator = try await startIsolated()
    defer { Task { await coordinator.close() } }
    let client = try await connect(coordinator)
    let pong = try await client.request(SystemPing.self, EmptyParams())
    #expect(pong.pong)
    #expect(pong.epoch == coordinator.epoch)
    // Hand-crafted unknown method through the raw router.
    let response = await coordinator.router.dispatch(
      line: Data(
        #"{"protocolVersion":1,"kind":"command","requestId":"x","method":"process.kill","params":{}}"#.utf8))
    #expect(response.ok == false)
    #expect(response.error?.code == .methodUnknown)
    await client.close()
    await coordinator.close()
  }

  @Test func reportsDiagnosticsWithMissingProvidersInIsolation() async throws {
    let coordinator = try await startIsolated()
    let client = try await connect(coordinator)
    let report = try await client.request(
      DiagnosticsRead.self, EmptyParams(), options: RequestOptions(timeout: .seconds(60)))
    #expect(report.coordinator.pid == ProcessInfo.processInfo.processIdentifier)
    #expect(report.coordinator.socketPath == coordinator.paths.socketPath)
    #expect(report.runtimes.map(\.kind) == [.node, .codex, .claude])
    #expect(report.runtimes[1].status == .error)
    #expect(report.runtimes[2].status == .error)
    await client.close()
    await coordinator.close()
  }

  @Test func persistsDraftMutationAndDeduplicatesByOperationId() async throws {
    let coordinator = try await startIsolated()
    let db = coordinator.database
    _ = try db.insertConnection(
      Connection(id: "c1", kind: .claude, label: "Claude", target: "/usr/local/bin/claude"))
    _ = try db.insertThread(
      ConversationThread(
        id: "t1", connectionId: "c1", nativeThreadId: "sess_1", nativeScope: "me", title: "First"))
    let client = try await connect(coordinator)
    do {
      _ = try await client.request(DraftSave.self, DraftSave.Params(threadId: "t1", text: "x"))
      Issue.record("mutation without operationId must fail")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
    }
    let first = try await client.request(
      DraftSave.self, DraftSave.Params(threadId: "t1", text: "hello"),
      options: RequestOptions(operationId: "op1"))
    _ = try db.saveDraft(threadId: "t1", text: "changed behind the scenes")
    let replay = try await client.request(
      DraftSave.self, DraftSave.Params(threadId: "t1", text: "ignored"),
      options: RequestOptions(operationId: "op1"))
    #expect(replay.draft == first.draft)
    #expect(
      try await client.request(DraftRead.self, DraftRead.Params(threadId: "t1")).draft?.text
        == "changed behind the scenes")
    do {
      _ = try await client.request(
        DraftSave.self, DraftSave.Params(threadId: "missing", text: "x"),
        options: RequestOptions(operationId: "op2"))
      Issue.record("expected not_found")
    } catch let error as WorkspaceError {
      #expect(error.code == .notFound)
    }
    let snapshot = try await client.request(EventsSnapshot.self, EmptyParams())
    #expect(snapshot.threads.map(\.id) == ["t1"])
    #expect(snapshot.connections.map(\.id) == ["c1"])
    await client.close()
    await coordinator.close()
  }

  /// `viewSettings.set` as an older build sends it, with the `quietThreads` this build has no field for.
  private enum OlderViewSettingsSet: WorkspaceCommand {
    typealias Params = [String: JSONValue]
    typealias Result = [String: JSONValue]
    static let method = Method.viewSettingsSet
  }

  /// An older client's `quietThreads` is ignored, not refused: alone it changes nothing, and beside
  /// another field that field is still set.
  @Test func anOlderClientsQuietThreadsIsIgnoredInASet() async throws {
    let coordinator = try await startIsolated()
    let client = try await connect(coordinator)
    let alone = try await client.request(
      OlderViewSettingsSet.self, ["quietThreads": "hidden"],
      options: RequestOptions(operationId: "older-1"))
    #expect(alone == ["arrangement": "needsYouFirst", "showArchived": false])
    let both = try await client.request(
      OlderViewSettingsSet.self, ["quietThreads": "tiny", "showArchived": true],
      options: RequestOptions(operationId: "older-2"))
    #expect(both == ["arrangement": "needsYouFirst", "showArchived": true])
    #expect(try await client.request(ViewSettingsGet.self, EmptyParams()) == ViewSettings(showArchived: true))
    await client.close()
    await coordinator.close()
  }

  @Test func viewSettingsGetAndSetWriteOnlyTheGivenFieldsAndPublish() async throws {
    let coordinator = try await startIsolated()
    let client = try await connect(coordinator)
    let events = await client.events()
    #expect(try await client.request(ViewSettingsGet.self, EmptyParams()) == ViewSettings())
    let set = try await client.request(
      ViewSettingsSet.self, ViewSettingsSet.Params(arrangement: .byEnvironment),
      options: RequestOptions(operationId: "view-1"))
    #expect(set == ViewSettings(arrangement: .byEnvironment))
    let both = try await client.request(
      ViewSettingsSet.self, ViewSettingsSet.Params(showArchived: true),
      options: RequestOptions(operationId: "view-2"))
    #expect(both == ViewSettings(arrangement: .byEnvironment, showArchived: true))
    #expect(try await client.request(ViewSettingsGet.self, EmptyParams()) == both)
    // A set that changes no setting publishes nothing.
    let same = try await client.request(
      ViewSettingsSet.self, ViewSettingsSet.Params(showArchived: true),
      options: RequestOptions(operationId: "view-3"))
    #expect(same == both)
    let last = try await client.request(
      ViewSettingsSet.self, ViewSettingsSet.Params(arrangement: .needsYouFirst, showArchived: false),
      options: RequestOptions(operationId: "view-4"))
    #expect(last == ViewSettings(arrangement: .needsYouFirst, showArchived: false))
    #expect(try await client.request(ViewSettingsGet.self, EmptyParams()) == last)

    var iterator = events.makeAsyncIterator()
    var published: [ViewSettings] = []
    while published.count < 3, let envelope = await iterator.next() {
      guard envelope.event.kind == .viewSettingsChanged else { continue }
      published.append(try #require(try envelope.event.payload["settings"]?.decode(ViewSettings.self)))
    }
    #expect(published == [set, both, last])
    #expect(Router.needsAccount(.viewSettingsGet) && Router.needsAccount(.viewSettingsSet))
    #expect(Router.needsAccount(.backgroundTaskStop))
    await client.close()
    await coordinator.close()
  }

  @Test func deploymentPlansSurviveClientReconnectsWithoutReplayingStaleApprovals() async throws {
    let coordinator = try await startIsolated()
    defer { Task { await coordinator.close() } }
    let first = try await connect(coordinator)
    defer { Task { await first.close() } }
    let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Fixtures/deployments/hello-v2")
    let workspace = UUID()
    let plan = DeploymentPrepare.Params(
      stage: fixture.appending(path: "stage").path, report: fixture.appending(path: "report.json").path,
      workspaceID: workspace, name: "hello")
    let operation = UUID()
    let options = RequestOptions(operationId: operation.uuidString)
    let receipt = try await first.request(DeploymentPrepare.self, plan, options: options)
    #expect(receipt.id == operation && !receipt.canSubmit)
    await first.close()

    let second = try await connect(coordinator)
    defer { Task { await second.close() } }
    let configured = try await second.request(
      DeploymentConfigure.self,
      .init(workspaceID: workspace, apiKey: "fixture-control", modelKey: "fixture-model"),
      options: .init(operationId: UUID().uuidString))
    #expect(configured.workspaceID == workspace)
    let history = try await second.request(DeploymentList.self, EmptyParams())
    #expect(history.receipts == [receipt])
    let stale = await #expect(throws: WorkspaceError.self) {
      try await second.request(DeploymentPrepare.self, plan, options: options)
    }
    #expect(stale?.code == .identityChanged)
    let fresh = try await second.request(
      DeploymentPrepare.self, plan, options: .init(operationId: UUID().uuidString))
    #expect(fresh.id != receipt.id && fresh.canSubmit)
    let request = RequestOptions(operationId: UUID().uuidString)
    let refused = await #expect(throws: WorkspaceError.self) {
      try await second.request(
        DeploymentSubmit.self, .init(id: fresh.id, stageSha256: "changed"), options: request)
    }
    #expect(refused?.code == .identityChanged)
    let status = try await second.request(DeploymentStatus.self, .init(id: fresh.id))
    #expect(status == fresh)
    let pending = try await second.request(DeploymentReconcile.self, .init(id: fresh.id), options: request)
    let untouched = try await second.request(DeploymentCleanup.self, .init(id: fresh.id), options: request)
    #expect(pending == fresh && untouched == fresh)
  }

  @Test func deploymentInspectionRechecksTheStageEvenWithARepeatedOperationID() async throws {
    for method in WorkspaceProtocol.Method.allCases where method.rawValue.hasPrefix("deployment.") {
      #expect(Router.needsAccount(method))
    }
    let fixture = DeploymentPlanTests.Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.prepare()
    let coordinator = try await startIsolated()
    let client = try await connect(coordinator)
    defer {
      Task {
        await client.close()
        await coordinator.close()
      }
    }

    let params = DeploymentInspect.Params(stage: fixture.stage.path, report: fixture.report.path)
    let options = RequestOptions(operationId: "inspect")
    let inspection = try await client.request(DeploymentInspect.self, params, options: options)
    let expected = try fixture.review()
    #expect(inspection.graphs == ["/hello#agent"])
    #expect(inspection.verification == "unverified")
    #expect(inspection.fileCount == expected.files.count)
    #expect(inspection.treeSha256 == expected.treeSha256)
    #expect(inspection.recipeSha256 == expected.recipeSha256)
    #expect(inspection.stageSha256 == expected.stageSha256)
    let encoded = String(decoding: try JSONCoding.encoder.encode(inspection), as: UTF8.self)
    #expect(!encoded.contains(fixture.root.path) && !encoded.contains("auth.ts"))

    try Data("changed".utf8).write(to: fixture.route)
    let stale = await #expect(throws: WorkspaceError.self) {
      try await client.request(DeploymentInspect.self, params, options: options)
    }
    #expect(stale?.code == .protocolInvalid)
    #expect(stale?.message.contains(fixture.root.path) == false)
    let invalid = await #expect(throws: WorkspaceError.self) {
      try await client.request(DeploymentInspect.self, .init(stage: ".", report: "private-report"))
    }
    #expect(invalid?.code == .protocolInvalid)
    #expect(invalid?.message.contains("private-report") == false)
  }

  @Test func streamsEventsInOrderAndReplaysOrDemandsSnapshot() async throws {
    let coordinator = try await startIsolated()
    let client = try await connect(coordinator)
    let events = await client.events()
    let event = AdapterEvent.connectionChanged(
      connectionId: "c1", status: .ready, authStatus: .unknown, transport: .connected)
    for _ in 0..<3 { await coordinator.publish(event) }
    var seen: [Int] = []
    var iterator = events.makeAsyncIterator()
    for _ in 0..<3 {
      if let envelope = await iterator.next() { seen.append(envelope.sequence) }
    }
    #expect(seen == [1, 2, 3])
    let replay = try await client.request(
      EventsReplay.self, EventsReplay.Params(epoch: coordinator.epoch, afterSequence: 1))
    #expect(replay.events.map(\.sequence) == [2, 3])
    do {
      _ = try await client.request(
        EventsReplay.self, EventsReplay.Params(epoch: "old-epoch", afterSequence: 1))
      Issue.record("expected snapshot_required")
    } catch let error as WorkspaceError {
      #expect(error.code == .snapshotRequired)
    }
    await client.close()
    await coordinator.close()
  }

  @Test func refusesSecondCoordinatorWhileLockIsHeld() async throws {
    let coordinator = try await startIsolated()
    let second = try await Coordinator.startSignedIn(
      options: CoordinatorOptions(
        paths: coordinator.paths, environment: isolatedEnvironment(coordinator.paths),
        secretStore: MemorySecretStore()))
    guard case .alreadyRunning(let record, _) = second else {
      Issue.record("expected alreadyRunning")
      return
    }
    #expect(record?.pid == ProcessInfo.processInfo.processIdentifier)
    #expect(FileManager.default.fileExists(atPath: coordinator.paths.lockPath))
    let client = try await connect(coordinator)
    #expect(try await client.request(SystemPing.self, EmptyParams()).epoch == coordinator.epoch)
    await client.close()
    await coordinator.close()
    #expect(FileManager.default.fileExists(atPath: coordinator.paths.lockPath))
    #expect(SingletonLock.peek(path: coordinator.paths.lockPath) == nil)
    #expect(!FileManager.default.fileExists(atPath: coordinator.paths.socketPath))
  }

  @Test func restartsWithANewEpochAfterClose() async throws {
    let coordinator = try await startIsolated()
    let paths = coordinator.paths
    let firstEpoch = coordinator.epoch
    await coordinator.close()
    let outcome = try await Coordinator.startSignedIn(
      options: CoordinatorOptions(
        paths: paths, environment: isolatedEnvironment(paths), secretStore: MemorySecretStore()))
    guard case .running(let restarted) = outcome else {
      Issue.record("expected running")
      return
    }
    #expect(restarted.epoch != firstEpoch)
    await restarted.close()
  }
}

@Suite struct EventLogTests {
  @Test func demandsSnapshotOnceBufferRolledPastRequestedPosition() async {
    let log = EventLog(epoch: "e", bufferSize: 2)
    let event = AdapterEvent(kind: .sessionCreated, connectionId: "c", payload: ["nativeSessionId": "s"])
    for _ in 0..<3 { await log.publish(event) }
    #expect(await log.replay(epoch: "e", afterSequence: 0) == nil)
    #expect(await log.replay(epoch: "e", afterSequence: 1)?.map(\.sequence) == [2, 3])
    #expect(await log.replay(epoch: "e", afterSequence: 3) == [])
    #expect(await log.replay(epoch: "e", afterSequence: 9) == nil)
    #expect(await log.replay(epoch: "other", afterSequence: 2) == nil)
  }

  /// The sequence and the stream are one moment: nothing published between them can be missed.
  @Test func aSubscriptionBeginsRightAfterItsSequence() async {
    let log = EventLog(epoch: "e")
    let event = AdapterEvent(kind: .sessionCreated, connectionId: "c", payload: ["nativeSessionId": "s"])
    let publishing = Task {
      while !Task.isCancelled {
        await log.publish(event)
        await Task.yield()
      }
    }
    defer { publishing.cancel() }
    for _ in 0..<200 {
      let subscription = await log.subscribe()
      var events = subscription.events.makeAsyncIterator()
      #expect(await events.next()?.sequence == subscription.sequence + 1)
    }
  }

  @Test func thePositionIsThatOfTheNewestEvent() async {
    let log = EventLog(epoch: "e")
    #expect(log.position == EventPosition(epoch: "e", sequence: 0))
    let event = AdapterEvent(kind: .sessionCreated, connectionId: "c", payload: ["nativeSessionId": "s"])
    for _ in 0..<3 { await log.publish(event) }
    #expect(log.position == EventPosition(epoch: "e", sequence: 3))
  }
}

private final class AdoptionProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var _reads = 0
  private var _state: (runtime: Bool, lock: Bool, data: Bool, logs: Bool)?
  var reads: Int { lock.withLock { _reads } }
  var state: (runtime: Bool, lock: Bool, data: Bool, logs: Bool)? { lock.withLock { _state } }
  func record(_ paths: PlatformPaths) {
    let fm = FileManager.default
    lock.withLock {
      _reads += 1
      _state = (
        fm.fileExists(atPath: paths.runtimeDir), fm.fileExists(atPath: paths.lockPath),
        fm.fileExists(atPath: paths.dataDir), fm.fileExists(atPath: paths.logDir)
      )
    }
  }
}

private struct AdoptionFailure: Error {}

private final class RetireCount: Sendable {
  private let value = Mutex(0)
  func add() { value.withLock { $0 += 1 } }
  var count: Int { value.withLock { $0 } }
}

/// The pre-flavour adoption runs inside `Coordinator.start`, under the singleton lock and before the
/// data directory exists (sign-in plan, Task 3 fix round 1). Plans here use fake closures and a
/// temporary home.
@Suite(.serialized) struct CoordinatorAdoptionOrderTests {
  private func plan(
    _ probe: AdoptionProbe, paths: PlatformPaths, fails: Bool = false
  ) -> LegacyAdoption.Plan {
    LegacyAdoption.Plan(
      home: URL(fileURLWithPath: paths.runtimeDir).deletingLastPathComponent().appendingPathComponent("home"),
      readHubURL: { _ in
        probe.record(paths)
        if fails { throw AdoptionFailure() }
        return nil
      },
      bootOutLegacy: {})
  }

  private func options(_ paths: PlatformPaths, plan: LegacyAdoption.Plan?) -> CoordinatorOptions {
    CoordinatorOptions(
      paths: paths, environment: isolatedEnvironment(paths), secretStore: MemorySecretStore(),
      legacyAdoption: plan)
  }

  @Test func adoptionRunsUnderTheLockBeforeTheDataDirectoryExists() async throws {
    let paths = try temporaryPaths()
    let home = URL(fileURLWithPath: paths.runtimeDir).deletingLastPathComponent().appendingPathComponent(
      "home")
    let legacy = home.appendingPathComponent("Library/Application Support/b4app")
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    let probe = AdoptionProbe()
    let outcome = try await Coordinator.start(options: options(paths, plan: plan(probe, paths: paths)))
    guard case .running(let coordinator) = outcome else {
      Issue.record("expected running")
      return
    }
    defer { Task { await coordinator.close() } }
    #expect(probe.reads == 1)
    let seen = try #require(probe.state)
    #expect(seen.runtime && seen.lock)
    #expect(!seen.data && !seen.logs)
    #expect(FileManager.default.fileExists(atPath: paths.dataDir))
    await coordinator.close()
  }

  /// Final review M6: the old agent is retired after a move, and only then.
  @Test func theOldAgentIsRetiredOnlyAfterTheMove() async throws {
    let paths = try temporaryPaths()
    let home = URL(fileURLWithPath: paths.runtimeDir).deletingLastPathComponent().appendingPathComponent(
      "home")
    let legacy = home.appendingPathComponent("Library/Application Support/b4app")
    try FileManager.default.createDirectory(
      at: legacy.appendingPathComponent("pg"), withIntermediateDirectories: true)
    try Data("17".utf8).write(to: legacy.appendingPathComponent("pg/PG_VERSION"))
    let retired = RetireCount()
    let adoption = LegacyAdoption.Plan(
      home: home, readHubURL: { _ in "http://localhost:8080" }, bootOutLegacy: {},
      retireLegacyAgent: { retired.add() })
    let outcome = try await Coordinator.start(options: options(paths, plan: adoption))
    guard case .running(let coordinator) = outcome else {
      Issue.record("expected running")
      return
    }
    #expect(retired.count == 1)
    #expect(
      FileManager.default.fileExists(
        atPath: home.appendingPathComponent("Library/Application Support/b4app-local").path))
    await coordinator.close()

    // Nothing left to move: the next start retires nothing.
    let again = try await Coordinator.start(options: options(paths, plan: adoption))
    guard case .running(let second) = again else {
      Issue.record("expected running")
      return
    }
    #expect(retired.count == 1)
    await second.close()
  }

  @Test func aCoordinatorThatLosesTheLockNeverAdopts() async throws {
    let paths = try temporaryPaths()
    let first = try await Coordinator.start(options: options(paths, plan: nil))
    guard case .running(let running) = first else {
      Issue.record("expected running")
      return
    }
    let probe = AdoptionProbe()
    let second = try await Coordinator.start(options: options(paths, plan: plan(probe, paths: paths)))
    guard case .alreadyRunning = second else {
      Issue.record("expected alreadyRunning")
      await running.close()
      return
    }
    #expect(probe.reads == 0)
    await running.close()
  }

  @Test func aFailedAdoptionFailsTheStartAndReleasesTheLock() async throws {
    let paths = try temporaryPaths()
    let home = URL(fileURLWithPath: paths.runtimeDir).deletingLastPathComponent().appendingPathComponent(
      "home")
    try FileManager.default.createDirectory(
      at: home.appendingPathComponent("Library/Application Support/b4app"), withIntermediateDirectories: true)
    let probe = AdoptionProbe()
    await #expect(throws: AdoptionFailure.self) {
      _ = try await Coordinator.start(options: options(paths, plan: plan(probe, paths: paths, fails: true)))
    }
    #expect(!FileManager.default.fileExists(atPath: paths.dataDir))
    // The lock is free again: a start without the plan runs.
    let retry = try await Coordinator.start(options: options(paths, plan: nil))
    guard case .running(let coordinator) = retry else {
      Issue.record("expected running after the failed adoption")
      return
    }
    await coordinator.close()
  }
}
