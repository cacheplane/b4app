import CodexTestSupport
import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

/// Path of the fake app-server script shipped with the tests.
func fakeCodexPath() -> String {
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake-codex.py")
    .path
}

/// Drains an adapter's event stream so tests can wait for specific events with a timeout.
actor EventCollector {
  private(set) var events: [AdapterEvent] = []

  init(_ stream: AsyncStream<AdapterEvent>) {
    Task { for await event in stream { await self.append(event) } }
  }

  /// Suspended `waitFor` calls, resumed by the next event (or a deadline).
  private var waiters: [CheckedContinuation<Void, Never>] = []

  private func append(_ event: AdapterEvent) {
    events.append(event)
    wake()
  }

  private func wake() {
    let waiting = waiters
    waiters = []
    for waiter in waiting { waiter.resume() }
  }

  /// The first event matching `predicate`, checked now and again as each event arrives. The timeout
  /// only ends a test that would otherwise hang.
  @discardableResult
  func waitFor(
    timeout: Duration = .seconds(60), _ predicate: @Sendable (AdapterEvent) -> Bool
  ) async throws -> AdapterEvent {
    let deadline = ContinuousClock.now + timeout
    let alarm = Task { [weak self] in
      guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
      await self?.wake()
    }
    defer { alarm.cancel() }
    while true {
      if let match = events.first(where: predicate) { return match }
      guard ContinuousClock.now < deadline else {
        throw WorkspaceError(
          .internalError, "timed out waiting for event; saw \(events.map(\.kind.rawValue))")
      }
      await withCheckedContinuation { waiters.append($0) }
    }
  }

  func kinds() -> [EventKind] { events.map(\.kind) }
}

private func makeAdapter(_ environment: [String: String]? = nil) -> CodexAdapter {
  guard let environment else {
    return CodexAdapter(connectionId: "c1", executablePath: fakeCodexPath(), clientVersion: "test")
  }
  return CodexAdapter(
    connectionId: "c1", executablePath: fakeCodexPath(),
    environment: ProcessInfo.processInfo.environment.merging(environment) { $1 }, clientVersion: "test")
}

/// The requests the fake received for one method, as `FAKE_CODEX_PARAMS` recorded them.
private func recordedParams(_ method: String, in file: URL) throws -> [JSONValue] {
  try String(contentsOf: file, encoding: .utf8).split(separator: "\n").compactMap { line in
    let entry = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
    return entry["method"]?.stringValue == method ? entry["params"] : nil
  }
}

private func paramsFile() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent(
    "fake-codex-params-\(UUID().uuidString).jsonl")
}

@Suite(.serialized) struct CodexAppServerTests {
  @Test(arguments: [false, true])
  func liveTeardownArchivesOnlyTheCreatedThread(_ fail: Bool) async throws {
    struct TestFailure: Error {}
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var environment = ProcessInfo.processInfo.environment
    environment["FAKE_CODEX_PARAMS"] = file.path
    let adapter = makeAdapter(environment)
    _ = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp"))
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp"))
    do {
      try await withCodexTestThread(
        ref.nativeSessionId, executablePath: fakeCodexPath(), environment: environment,
        tearDown: { await adapter.dispose() }
      ) {
        #expect(try recordedParams("thread/archive", in: file).isEmpty)
        if fail { throw TestFailure() }
      }
      #expect(!fail)
    } catch is TestFailure {
      #expect(fail)
    }
    #expect(try recordedParams("thread/archive", in: file) == [["threadId": .string(ref.nativeSessionId)]])
    #expect(try recordedParams("thread/delete", in: file).isEmpty)
  }

  private func imported(_ id: String) -> NativeSessionRef {
    NativeSessionRef(
      nativeSessionId: id, nativeScope: "owner@example.com",
      importDirectory: URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath().path)
  }

  @Test(arguments: [1, 199, 200, 401])
  func pageBoundariesPreserveEveryTurnInOrder(_ count: Int) async throws {
    let adapter = makeAdapter()
    let snapshot = try await adapter.loadSession(imported("thr_count_\(count)"))
    await adapter.dispose()
    #expect(snapshot.items.compactMap(\.nativeItemId) == (0..<count).map { "msg_\($0)" })
  }

  @Test func aRuntimeIssuingFreshCursorsCannotReadPastTheBudget() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let failure = await #expect(throws: WorkspaceError.self) {
      _ = try await adapter.loadSession(imported("thr_endless"))
    }
    await adapter.dispose()
    #expect(failure?.code == .protocolInvalid)
    #expect(try recordedParams("thread/turns/list", in: file).count == 100)
  }

  @Test func historyFoldsAnAgentOnlyOnceAcrossAllPages() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let snapshot = try await adapter.loadSession(imported("thr_paged"))
    await adapter.dispose()
    #expect(!snapshot.truncated)
    let messages = snapshot.items.filter { $0.type == "agentMessage" }
    #expect(messages.count == 201)
    #expect(messages.first?.nativeItemId == "msg_0")
    #expect(messages.last?.nativeItemId == "msg_200")
    let agents = snapshot.items.filter { $0.type == "subAgent" }
    #expect(agents.count == 1)
    #expect(agents.first?.payload["status"]?.stringValue == "completed")
    let requests = try recordedParams("thread/turns/list", in: file)
    #expect(requests.allSatisfy { $0["sortDirection"] == "asc" && $0["itemsView"] == "full" })
    #expect(requests.compactMap { $0["cursor"]?.stringValue } == ["next"])
  }

  @Test(arguments: [
    "thr_count_0", "thr_loop", "thr_no_data", "thr_bad_cursor", "thr_missing_cursor", "thr_empty_tail",
    "thr_summary", "thr_not_loaded", "thr_bad_content",
    "thr_bad_item", "thr_bad_turn", "thr_wrong_resume_id", "thr_conflict", "thr_active", "thr_unfinished",
  ])
  func refusesUntrustworthyHistory(_ id: String) async throws {
    let adapter = makeAdapter()
    let failure = await #expect(throws: WorkspaceError.self) {
      _ = try await adapter.loadSession(imported(id))
    }
    #expect(failure?.code == .protocolInvalid)
    await adapter.dispose()
  }

  @Test func anImportedThreadCannotBeRetargetedOrDeletedFromAnotherProject() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_CWD": "/", "FAKE_CODEX_PARAMS": file.path])
    let ref = imported("thr_history")
    await #expect(throws: WorkspaceError.self) { _ = try await adapter.loadSession(ref) }
    let input = TurnInput(operationId: "a", text: "hello", workingDirectory: ref.importDirectory)
    await #expect(throws: WorkspaceError.self) { _ = try await adapter.sendTurn(ref, input: input) }
    await #expect(throws: WorkspaceError.self) { _ = try await adapter.deleteSession(ref) }
    await adapter.dispose()
    #expect(try recordedParams("thread/resume", in: file).allSatisfy { $0["cwd"] == nil })
    #expect(try recordedParams("turn/start", in: file).isEmpty)
    #expect(try recordedParams("thread/delete", in: file).isEmpty)
  }

  @Test func importedWorkChecksTheRuntimeAccountEveryTime() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    var ref = imported("thr_history")
    _ = try await adapter.loadSession(ref)
    let input = TurnInput(operationId: "a", text: "hello", workingDirectory: "/")
    await #expect(throws: WorkspaceError.self) { _ = try await adapter.sendTurn(ref, input: input) }
    ref.nativeScope = "other@example.com"
    let failure = await #expect(throws: WorkspaceError.self) { _ = try await adapter.loadSession(ref) }
    #expect(failure?.code == .identityChanged)
    await #expect(throws: WorkspaceError.self) { _ = try await adapter.deleteSession(ref) }
    ref.nativeScope = ""
    await #expect(throws: WorkspaceError.self) { _ = try await adapter.loadSession(ref) }
    await adapter.dispose()
    #expect(try recordedParams("account/read", in: file).count >= 3)
    #expect(try recordedParams("thread/delete", in: file).isEmpty)
    #expect(try recordedParams("turn/start", in: file).isEmpty)
  }

  /// `close` says whether app-server left by itself once its stdin closed; one that stays past the
  /// grace is terminated, and reads false.
  @Test func closeSaysWhetherTheProcessLeftByItself() async throws {
    let leaves = CodexAppServer(
      options: .init(
        executablePath: fakeCodexPath(), environment: ProcessInfo.processInfo.environment,
        clientVersion: "test"))
    try await leaves.ensureStarted()
    #expect(await leaves.close())

    let pidfile = NSTemporaryDirectory() + "fake-codex-close-\(UUID().uuidString).pid"
    defer { try? FileManager.default.removeItem(atPath: pidfile) }
    let stays = CodexAppServer(
      options: .init(
        executablePath: fakeCodexPath(),
        environment: ProcessInfo.processInfo.environment.merging([
          "FAKE_CODEX_IGNORE_EOF": "1", "FAKE_CODEX_PIDFILE": pidfile,
        ]) { $1 }, clientVersion: "test"))
    try await stays.ensureStarted()
    let pid = try #require(Int32(String(contentsOfFile: pidfile, encoding: .utf8)))
    #expect(await stays.close(grace: .milliseconds(300)) == false)
    let deadline = ContinuousClock.now + .seconds(10)
    while kill(pid, 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
    #expect(kill(pid, 0) != 0)
  }

  /// A cancelled close (log-out's bound runs out) stops waiting at once, terminates the child and
  /// reads false, rather than spinning until the grace ends.
  @Test func aCancelledCloseStopsWaitingAndTerminates() async throws {
    let pidfile = NSTemporaryDirectory() + "fake-codex-cancel-\(UUID().uuidString).pid"
    defer { try? FileManager.default.removeItem(atPath: pidfile) }
    let server = CodexAppServer(
      options: .init(
        executablePath: fakeCodexPath(),
        environment: ProcessInfo.processInfo.environment.merging([
          "FAKE_CODEX_IGNORE_EOF": "1", "FAKE_CODEX_PIDFILE": pidfile,
        ]) { $1 }, clientVersion: "test"))
    try await server.ensureStarted()
    let pid = try #require(Int32(String(contentsOfFile: pidfile, encoding: .utf8)))
    let start = ContinuousClock.now
    let closing = Task { await server.close(grace: .seconds(30)) }
    try await Task.sleep(for: .milliseconds(200))
    closing.cancel()
    #expect(await closing.value == false)
    #expect(ContinuousClock.now - start < .seconds(10))
    let deadline = ContinuousClock.now + .seconds(10)
    while kill(pid, 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
    #expect(kill(pid, 0) != 0)
  }

  /// A dispose is final: the coordinator disposes adapters as an account signs out, and a call still
  /// on its way must not start an app server that nobody stops.
  @Test func aDisposedAdapterStartsNoAppServerAgain() async throws {
    let adapter = makeAdapter()
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    await adapter.dispose()
    let created = await #expect(throws: WorkspaceError.self) {
      _ = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    }
    #expect(created?.code == .endpointUnavailable)
    await #expect(throws: WorkspaceError.self) {
      _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "hello"))
    }
    await #expect(throws: WorkspaceError.self) { _ = try await adapter.reconcile(ref, turn: nil) }
    await #expect(throws: WorkspaceError.self) { _ = try await adapter.startLogin() }
  }

  @Test func inspectsThroughTheHandshakeAndAccountRead() async throws {
    let adapter = makeAdapter()
    let inspection = try await adapter.inspectConnection()
    #expect(inspection.status == .ready)
    #expect(inspection.authStatus == .authenticated)
    #expect(inspection.nativeScope == "owner@example.com")
    #expect(inspection.version == "0.178.0")
    #expect(inspection.capabilities[.streaming] == .supported)
    let login = try await adapter.startLogin()
    #expect(login.authUrl.hasPrefix("https://auth.example/login"))
    await adapter.dispose()
  }

  @Test func inspectionListsModels() async throws {
    let adapter = makeAdapter()
    let inspection = try await adapter.inspectConnection()
    #expect(inspection.models == [RuntimeModel(id: "gpt-fake", label: "GPT Fake")])
    await adapter.dispose()
  }

  @Test func aRuntimeWithoutAModelListStillInspectsReady() async throws {
    let adapter = makeAdapter(["FAKE_CODEX_NO_MODEL_LIST": "1"])
    let inspection = try await adapter.inspectConnection()
    #expect(inspection.status == .ready)
    #expect(inspection.authStatus == .authenticated)
    #expect(inspection.models == nil)
    await adapter.dispose()
  }

  @Test func turnCarriesModelAndAutoWithWritableRoots() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let ref = try await adapter.createSession(
      NewSessionInput(workingDirectory: "/tmp/work", model: "gpt-fake"))
    _ = try await adapter.sendTurn(
      ref,
      input: TurnInput(
        operationId: "op1", text: "hello", workingDirectory: "/tmp/work", model: "gpt-fake",
        permission: "auto",
        additionalDirectories: ["/x"]))
    await adapter.dispose()
    let thread = try #require(try recordedParams("thread/start", in: file).first)
    #expect(thread["model"]?.stringValue == "gpt-fake")
    let turn = try #require(try recordedParams("turn/start", in: file).first)
    #expect(turn["model"]?.stringValue == "gpt-fake")
    #expect(turn["approvalPolicy"]?.stringValue == "on-request")
    #expect(turn["sandboxPolicy"] == ["type": "workspaceWrite", "writableRoots": ["/x"]])
  }

  @Test func asConfiguredSendsNoPolicy() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "hello"))
    // A permission id Codex does not define (a phone-synced value) is treated as none.
    _ = try await adapter.sendTurn(
      ref, input: TurnInput(operationId: "op2", text: "hello", permission: "bypassPermissions"))
    await adapter.dispose()
    let thread = try #require(try recordedParams("thread/start", in: file).first)
    #expect(thread["model"] == nil)
    let turns = try recordedParams("turn/start", in: file)
    #expect(turns.count == 2)
    for turn in turns {
      #expect(turn["model"] == nil)
      #expect(turn["approvalPolicy"] == nil)
      #expect(turn["sandboxPolicy"] == nil)
    }
  }

  @Test func createsAThreadAndStreamsATurn() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    #expect(ref.nativeSessionId == "thr_1")
    #expect(ref.nativeScope == "owner@example.com")
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "hello"))
    #expect(receipt.acknowledged)
    #expect(receipt.nativeTurnId == "turn_1")
    let finished = try await collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    #expect(finished.nativeIds["threadId"] == "thr_1")
    let kinds = await collector.kinds()
    #expect(kinds.contains(.connectionChanged))
    let turnKinds = kinds.filter { ![.connectionChanged, .turnStateChanged, .usageChanged].contains($0) }
    #expect(
      turnKinds == [
        .turnAcknowledged, .messageStarted, .messageDelta, .messageDelta, .messageCompleted, .turnFinished,
      ]
    )
    let completed = await collector.events.first { $0.kind == .messageCompleted }
    #expect(completed?.payload["item"]?["text"]?.stringValue == "Hello from fake Codex.")
    await adapter.dispose()
  }

  @Test func answersACommandApprovalWithTheUsersDecision() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "please approve this"))
    let opened = try await collector.waitFor { $0.kind == .runtimeRequestOpened }
    #expect(opened.payload["kind"]?.stringValue == "command_approval")
    #expect(opened.payload["request"]?["command"]?.stringValue == "ls -la")
    #expect(opened.payload["request"]?["environmentId"] == nil)
    let requestRef = RuntimeRequestRef(
      nativeRequestId: opened.nativeIds["requestId"]!, kind: .commandApproval,
      adapterGeneration: opened.adapterGeneration)
    try await adapter.respond(requestRef, response: .decision(.allowOnce))
    let tool = try await collector.waitFor { $0.kind == .toolCompleted }
    #expect(tool.payload["item"]?["status"]?.stringValue == "completed")
    let finished = try await collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    #expect(await collector.events.contains { $0.kind == .runtimeRequestResolved })
    do {
      try await adapter.respond(requestRef, response: .decision(.deny))
      Issue.record("second answer must be stale")
    } catch let error as WorkspaceError {
      #expect(error.code == .staleRuntimeRequest)
    }
    await adapter.dispose()
  }

  @Test func declinesUnsupportedRequestsExplicitly() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "needs permissions"))
    let opened = try await collector.waitFor { $0.kind == .runtimeRequestOpened }
    #expect(opened.payload["kind"]?.stringValue == "tool_permission")
    #expect(opened.payload["answerable"]?.boolValue == false)
    let resolved = try await collector.waitFor { $0.kind == .runtimeRequestResolved }
    #expect(resolved.payload["autoDeclined"]?.boolValue == true)
    // The coordinator finds the request's row by its thread: without it the row stays pending.
    #expect(resolved.nativeIds["threadId"] != nil)
    #expect(resolved.nativeIds["threadId"] == opened.nativeIds["threadId"])
    #expect(resolved.nativeIds["requestId"] == opened.nativeIds["requestId"])
    let message = try await collector.waitFor { $0.kind == .messageCompleted }
    #expect(message.payload["item"]?["text"]?.stringValue?.contains("\"permissions\": {}") == true)
    try await collector.waitFor { $0.kind == .turnFinished }
    await adapter.dispose()
  }

  @Test func passesUserQuestionAnswersThrough() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "ask a question"))
    let opened = try await collector.waitFor { $0.kind == .runtimeRequestOpened }
    #expect(opened.payload["kind"]?.stringValue == "user_question")
    #expect(opened.payload["request"]?["questions"]?.arrayValue?.first?["id"]?.stringValue == "color")
    try await adapter.respond(
      RuntimeRequestRef(
        nativeRequestId: opened.nativeIds["requestId"]!, kind: .userQuestion,
        adapterGeneration: opened.adapterGeneration),
      response: .answers(["color": ["blue"]]))
    let message = try await collector.waitFor { $0.kind == .messageCompleted }
    #expect(message.payload["item"]?["text"]?.stringValue == "You chose blue.")
    await adapter.dispose()
  }

  @Test func resumesBeforeSendingAndReportsMissingThreads() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let known = NativeSessionRef(nativeSessionId: "thr_old", nativeScope: "owner@example.com")
    let receipt = try await adapter.sendTurn(
      known, input: TurnInput(operationId: "op1", text: "hi", workingDirectory: "/tmp/w"))
    #expect(receipt.acknowledged)
    try await collector.waitFor { $0.kind == .turnFinished }
    let missing = NativeSessionRef(nativeSessionId: "thr_missing", nativeScope: "owner@example.com")
    do {
      _ = try await adapter.sendTurn(missing, input: TurnInput(operationId: "op2", text: "hi"))
      Issue.record("expected native_session_missing")
    } catch let error as WorkspaceError {
      #expect(error.code == .nativeSessionMissing)
    }
    let snapshot = try await adapter.loadSession(known)
    #expect(snapshot.title == "Resumed thread")
    #expect(snapshot.items.map(\.nativeItemId) == ["u_h1", "a_h1"])
    // History keeps a message's phase, so a reopened thread folds as it did live (D-276).
    #expect(snapshot.items.map { $0.payload["phase"]?.stringValue } == [nil, "final_answer"])
    #expect(snapshot.activeTurn == nil)
    await adapter.dispose()
  }

  /// Another process (the ChatGPT app, a terminal) holds the thread's writer lock: the failure says
  /// so in plain words, keeps Codex's own text in the details, and nothing is submitted.
  @Test func aThreadOpenElsewhereIsNamedAndNotSubmitted() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let ref = NativeSessionRef(nativeSessionId: "thr_busy", nativeScope: "owner@example.com")
    let failure = await #expect(throws: WorkspaceError.self) {
      _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "carry on"))
    }
    #expect(failure?.code == .protocolInvalid)
    #expect(failure?.details?["reason"]?.stringValue == "native_session_busy")
    #expect(failure?.message.contains("open in another app") == true)
    #expect(failure?.message.contains("active writer") == false)
    #expect(failure?.details?["nativeMessage"]?.stringValue == "thread thr_busy already has an active writer")
    #expect(try recordedParams("turn/start", in: file).isEmpty)
    await adapter.dispose()
  }

  @Test func archivedResumeRetainsRecoveryAndDoesNotSubmit() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let ref = NativeSessionRef(nativeSessionId: "thr_archived", nativeScope: "owner@example.com")
    let failure = await #expect(throws: WorkspaceError.self) {
      _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "preserve my draft"))
    }
    #expect(failure?.code == .protocolInvalid)
    #expect(failure?.details?["reason"]?.stringValue == "native_session_archived")
    #expect(failure?.message.contains("codex unarchive thr_archived") == true)
    #expect(failure?.details?["rpcCode"]?.numberValue == -32600)
    #expect(failure?.details?["nativeMessage"]?.stringValue?.contains("is archived") == true)
    #expect(try recordedParams("turn/start", in: file).isEmpty)
    await adapter.dispose()
  }

  @Test(arguments: ["thr_config_missing", "thr_resume_fault"])
  func unrelatedResumeErrorsDoNotClaimTheSessionIsMissing(_ threadId: String) async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let ref = NativeSessionRef(nativeSessionId: threadId, nativeScope: "owner@example.com")
    let failure = await #expect(throws: WorkspaceError.self) {
      _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "hi"))
    }
    #expect(failure?.code == .internalError)
    #expect(
      failure?.message
        == (threadId == "thr_config_missing"
          ? "configuration file not found" : "failed to read session: permission denied"))
    #expect(try recordedParams("turn/start", in: file).isEmpty)
    await adapter.dispose()
  }

  @Test func interruptEndsAHangingTurnAsCancelled() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "hang around"))
    try await collector.waitFor { $0.kind == .turnAcknowledged }
    let reconcile = try await adapter.reconcile(ref, turn: ActiveTurnRef(nativeTurnId: receipt.nativeTurnId!))
    #expect(reconcile.activeTurnOutcome == .unknown)
    let stop = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: receipt.nativeTurnId!))
    #expect(stop.confirmed)
    let finished = try await collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "cancelled")
    await adapter.dispose()
  }

  /// Codex 0.166 leaves a stopped turn's running command alive as a background terminal. Stop ends
  /// the commands the stopped turn started, and none that an earlier turn left running on purpose.
  @Test func stoppingATurnEndsTheCommandsItStarted() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let earlier = try await adapter.sendTurn(
      ref, input: TurnInput(operationId: "op1", text: "leave a server"))
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == earlier.nativeTurnId }
    let receipt = try await adapter.sendTurn(
      ref, input: TurnInput(operationId: "op2", text: "background job"))
    let turnId = try #require(receipt.nativeTurnId)
    try await collector.waitFor { $0.kind == .toolStarted && $0.nativeIds["turnId"] == turnId }
    let stop = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: turnId))
    #expect(stop.confirmed)
    let ended = try recordedParams("thread/backgroundTerminals/terminate", in: file)
    #expect(ended.map { $0["processId"]?.stringValue } == ["p-\(turnId)"])
    #expect(ended.first?["threadId"]?.stringValue == ref.nativeSessionId)
    await adapter.dispose()
  }

  /// The handshake asks for Codex's experimental requests, which the background terminals are.
  @Test func theHandshakeAsksForExperimentalRequests() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    _ = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let hello = try #require(try recordedParams("initialize", in: file).first)
    #expect(hello["capabilities"]?["experimentalApi"]?.boolValue == true)
    await adapter.dispose()
  }

  /// A stop with nothing running asks Codex for nothing more than the interrupt.
  @Test func stoppingATurnWithNoCommandListsNothing() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "hang around"))
    try await collector.waitFor { $0.kind == .turnAcknowledged }
    _ = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: receipt.nativeTurnId!))
    #expect(try recordedParams("thread/backgroundTerminals/list", in: file).isEmpty)
    await adapter.dispose()
  }

  @Test func processExitMidTurnIsReportedAndTheNextSendRestarts() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "crash now"))
    let changed = try await collector.waitFor {
      $0.kind == .connectionChanged && $0.payload["transport"]?.stringValue == "disconnected"
    }
    #expect(changed.payload["status"]?.stringValue == "offline")
    #expect(changed.adapterGeneration == 1)
    let receipt = try await adapter.sendTurn(
      ref, input: TurnInput(operationId: "op2", text: "hello again", workingDirectory: "/tmp/work"))
    #expect(receipt.acknowledged)
    let finished = try await collector.waitFor { $0.kind == .turnFinished && $0.adapterGeneration == 2 }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    await adapter.dispose()
  }

  @Test func failedTurnsCarryTheMappedErrorCode() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "fail please"))
    let finished = try await collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "failed")
    #expect(finished.payload["errorCode"]?.stringValue == "allowance_exceeded")
    await adapter.dispose()
  }

  // MARK: Commands

  @Test func inspectionNamesTheCommandsTheAppServerCanRun() async throws {
    let adapter = makeAdapter()
    let inspection = try await adapter.inspectConnection()
    #expect(inspection.commands?.map(\.name) == ["review", "compact"])
    #expect(inspection.commands?.first?.argumentHint == "[what to review]")
    await adapter.dispose()
  }

  @Test func onlyAnAdvertisedCommandIsNotATurn() {
    let review = CodexProtocol.commandRequest(threadId: "t", text: "/review")
    #expect(review?.method == "review/start")
    #expect(review?.params == ["threadId": "t", "target": ["type": "uncommittedChanges"]])
    let custom = CodexProtocol.commandRequest(threadId: "t", text: "/review only the auth change")
    #expect(custom?.params["target"] == ["type": "custom", "instructions": "only the auth change"])
    #expect(CodexProtocol.commandRequest(threadId: "t", text: "/compact")?.method == "thread/compact/start")
    // Anything else, a path or a command Codex's terminal has and the app-server does not, is a message.
    #expect(CodexProtocol.commandRequest(threadId: "t", text: "/compact everything") == nil)
    #expect(CodexProtocol.commandRequest(threadId: "t", text: "/status") == nil)
    #expect(CodexProtocol.commandRequest(threadId: "t", text: "/usr/bin/true") == nil)
    #expect(CodexProtocol.commandRequest(threadId: "t", text: "review") == nil)
  }

  @Test func reviewRunsAsATurnWithItsOwnId() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(
      ref, input: TurnInput(operationId: "op1", text: "/review only the auth change"))
    #expect(receipt.acknowledged)
    #expect(receipt.nativeTurnId == "turn_1")
    let finished = try await collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    let completed = await collector.events.first {
      $0.kind == .messageCompleted && $0.payload["type"]?.stringValue == "agentMessage"
    }
    #expect(completed?.payload["item"]?["text"]?.stringValue == "Reviewed only the auth change.")
    await adapter.dispose()
  }

  @Test func compactIsAcknowledgedAndItsTurnIsNamedByTheRuntime() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "/compact"))
    #expect(receipt.acknowledged)
    #expect(receipt.nativeTurnId == nil)
    let started = try await collector.waitFor { $0.kind == .turnAcknowledged }
    #expect(started.nativeIds["turnId"] == "turn_1")
    let finished = try await collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    #expect(finished.nativeIds["turnId"] == "turn_1")
    await adapter.dispose()
  }
}

@Suite struct CodexAuthenticationTests {
  @Test func selectionRequiresExplicitBillingAndNeverFallsBack() throws {
    #expect(try CodexAuthentication.resolve(environment: [:], allowsLocal: true) == .local)
    #expect(
      try CodexAuthentication.resolve(environment: ["B4APP_CODEX_AUTH": "api"], allowsLocal: false) == .api)
    for choice in ["", "local", "typo", "oauth"] {
      let error = #expect(throws: WorkspaceError.self) {
        try CodexAuthentication.resolve(environment: ["B4APP_CODEX_AUTH": choice], allowsLocal: false)
      }
      #expect(error?.code == (choice == "oauth" ? .unsupportedCapability : .authModeConflict))
    }
    #expect(throws: WorkspaceError.self) {
      try CodexAuthentication.resolve(environment: [:], allowsLocal: false)
    }
  }

  @Test func apiUsesOnlyAnExistingCodexKeyLogin() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    var env = ProcessInfo.processInfo.environment
    env["FAKE_CODEX_ACCOUNT"] = "apiKey"
    env["FAKE_CODEX_PARAMS"] = file.path
    let adapter = CodexAdapter(
      connectionId: "api", executablePath: fakeCodexPath(), environment: env, authentication: .api)
    let inspection = try await adapter.inspectConnection()
    #expect(inspection.authStatus == .authenticated)
    #expect(inspection.nativeScope == "apiKey")
    #expect(try await adapter.readUsage() == nil)
    let error = await #expect(throws: WorkspaceError.self) { try await adapter.startLogin() }
    #expect(error?.code == .authModeConflict)
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op", text: "hello"))
    await adapter.dispose()
    #expect(try recordedParams("account/login/start", in: file).isEmpty)
    #expect(try recordedParams("account/rateLimits/read", in: file).isEmpty)
    #expect(try recordedParams("turn/start", in: file).count == 1)
  }

  @Test func wrongBillingModeRefusesEvenAWarmThreadAndIsolatedReaders() async throws {
    let file = paramsFile()
    let mode = paramsFile()
    defer {
      try? FileManager.default.removeItem(at: file)
      try? FileManager.default.removeItem(at: mode)
    }
    try "chatgpt".write(to: mode, atomically: true, encoding: .utf8)
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path, "FAKE_CODEX_MODE_FILE": mode.path])
    var ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp"))
    try "apiKey".write(to: mode, atomically: true, encoding: .utf8)
    let inspection = try await adapter.inspectConnection()
    #expect(inspection.error?.code == .authModeConflict)
    #expect(inspection.authStatus == .error)
    let error = await #expect(throws: WorkspaceError.self) {
      try await adapter.sendTurn(ref, input: TurnInput(operationId: "op", text: "hello"))
    }
    #expect(error?.code == .authModeConflict)
    await #expect(throws: WorkspaceError.self) { try await adapter.createSession(NewSessionInput()) }
    await #expect(throws: WorkspaceError.self) { try await adapter.discoverSessions(expectedScope: "apiKey") }
    ref.nativeScope = "apiKey"
    ref.importDirectory = "/tmp"
    await #expect(throws: WorkspaceError.self) { try await adapter.previewSession(ref) }
    await adapter.dispose()
    #expect(try recordedParams("thread/start", in: file).count == 1)
    for method in ["turn/start", "thread/list", "thread/read", "thread/resume"] {
      #expect(try recordedParams(method, in: file).isEmpty)
    }
  }

  @Test func unapprovedOAuthNeverLaunchesCodex() async throws {
    let adapter = CodexAdapter(connectionId: "oauth", executablePath: "/missing", authentication: .oauth)
    let error = await #expect(throws: WorkspaceError.self) { try await adapter.startLogin() }
    #expect(error?.code == .unsupportedCapability)
    let create = await #expect(throws: WorkspaceError.self) {
      try await adapter.createSession(NewSessionInput())
    }
    #expect(create?.code == .unsupportedCapability)
    await adapter.dispose()
  }
}
