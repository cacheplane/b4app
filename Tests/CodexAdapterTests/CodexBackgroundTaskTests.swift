import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

private func makeAdapter(_ environment: [String: String] = [:]) -> CodexAdapter {
  CodexAdapter(
    connectionId: "c1", executablePath: fakeCodexPath(),
    environment: ProcessInfo.processInfo.environment.merging(environment) { $1 }, clientVersion: "test")
}

private func paramsFile() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent(
    "fake-codex-background-\(UUID().uuidString).jsonl")
}

private func recorded(_ method: String, in file: URL) throws -> [JSONValue] {
  guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
  return try text.split(separator: "\n").compactMap { line in
    let entry = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
    return entry["method"]?.stringValue == method ? entry["params"] : nil
  }
}

private func isTaskEvent(_ event: AdapterEvent) -> Bool {
  event.kind == .backgroundTaskReported || event.kind == .backgroundTaskSnapshot
}

/// Codex's background terminals (the background tasks design, "Codex"): a command still running when
/// its turn completes, and named by the thread's terminal list, is reported as a task before the turn
/// finishes.
@Suite(.serialized) struct CodexBackgroundTaskTests {
  @Test func aCommandStillRunningAtTurnEndIsReportedBeforeTheTurnFinishes() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    let turnId = try #require(receipt.nativeTurnId)
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId }
    let events = await collector.events
    let order = events.filter { isTaskEvent($0) || $0.kind == .turnFinished }.map(\.kind)
    #expect(order == [.backgroundTaskReported, .backgroundTaskSnapshot, .turnFinished])

    let reportEvent = try #require(events.first { $0.kind == .backgroundTaskReported })
    #expect(reportEvent.nativeIds["threadId"] == ref.nativeSessionId)
    let report = try #require(reportEvent.backgroundTaskReport)
    #expect(report.phase == .started)
    #expect(report.kind == "terminal")
    #expect(report.nativeId == "exec-\(turnId)")
    #expect(report.nativeItemId == "exec-\(turnId)")
    #expect(report.stopHandle == "p-\(turnId)")
    #expect(report.nativeTurnId == turnId)
    #expect(report.title == "npm run dev")
    #expect(
      report.details
        == [
          "v": 1, "command": "npm run dev", "cwd": "/tmp", "monitor": false, "backgroundedBy": "model",
        ])

    let snapshot = try #require(events.first { $0.kind == .backgroundTaskSnapshot })
    #expect(snapshot.nativeIds["threadId"] == ref.nativeSessionId)
    #expect(snapshot.payload["reported"]?.boolValue == true)
    #expect(snapshot.payload["nativeIds"] == .array([.string("exec-\(turnId)")]))
    await adapter.dispose()
  }

  @Test func theListIsAskedOnceAtTurnEnd() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    try await collector.waitFor { $0.kind == .turnFinished }
    let lists = try recorded("thread/backgroundTerminals/list", in: file)
    #expect(lists.count == 1)
    #expect(lists.first?["threadId"]?.stringValue == ref.nativeSessionId)
    await adapter.dispose()
  }

  @Test func anItemTheListDoesNotConfirmIsNotReported() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave gone"))
    try await collector.waitFor { $0.kind == .turnFinished }
    let events = await collector.events
    #expect(events.filter { $0.kind == .backgroundTaskReported }.isEmpty)
    let snapshot = try #require(events.first { $0.kind == .backgroundTaskSnapshot })
    #expect(snapshot.payload["reported"]?.boolValue == true)
    #expect(snapshot.payload["nativeIds"] == [])
    await adapter.dispose()
  }

  @Test func aFailedListReportsNothingAndAnUnreportedSnapshot() async throws {
    let adapter = makeAdapter(["FAKE_CODEX_LIST_FAIL": "1"])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    try await collector.waitFor { $0.kind == .turnFinished }
    let events = await collector.events
    #expect(events.filter { $0.kind == .backgroundTaskReported }.isEmpty)
    let snapshot = try #require(events.first { $0.kind == .backgroundTaskSnapshot })
    #expect(snapshot.nativeIds["threadId"] == ref.nativeSessionId)
    #expect(snapshot.payload["reported"]?.boolValue == false)
    #expect(snapshot.payload["nativeIds"] == [])
    await adapter.dispose()
  }

  @Test func aCommandThatFinishedInItsTurnIsNotATask() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "ordinary"))
    try await collector.waitFor { $0.kind == .turnFinished }
    #expect(await collector.events.contains { $0.kind == .toolCompleted })
    #expect(await collector.events.filter(isTaskEvent).isEmpty)
    #expect(try recorded("thread/backgroundTerminals/list", in: file).isEmpty)
    await adapter.dispose()
  }

  @Test func anInterruptedTurnsCommandsAreNotHandedOver() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "background"))
    let turnId = try #require(receipt.nativeTurnId)
    try await collector.waitFor { $0.kind == .toolStarted && $0.nativeIds["turnId"] == turnId }
    _ = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: turnId))
    try await collector.waitFor { $0.kind == .turnFinished }
    // D-267: the stopped turn's command is ended, not handed over.
    let ended = try recorded("thread/backgroundTerminals/terminate", in: file)
    #expect(ended.map { $0["processId"]?.stringValue } == ["p-\(turnId)"])
    try await Task.sleep(for: .milliseconds(200))
    #expect(await collector.events.filter(isTaskEvent).isEmpty)
    await adapter.dispose()
  }

  /// A Stop of the turn that arrives while its end waits for the list: the command the list hands over
  /// is the task's, and the turn's interrupt never terminates it (D-267 ends only what is not a task).
  @Test func aStopDuringTheListSparesTheHandedOverCommand() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path, "FAKE_CODEX_LIST_DELAY": "0.5"])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    let turnId = try #require(receipt.nativeTurnId)
    // The turn's end is waiting for the list once the fake has read the request.
    let deadline = ContinuousClock.now + .seconds(30)
    while try recorded("thread/backgroundTerminals/list", in: file).isEmpty {
      try #require(ContinuousClock.now < deadline, "the list was never asked")
      try await Task.sleep(for: .milliseconds(10))
    }
    _ = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: turnId))
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId }
    #expect(try recorded("thread/backgroundTerminals/terminate", in: file).isEmpty)
    let reports = await collector.events.compactMap(\.backgroundTaskReport)
    #expect(reports.map(\.phase) == [.started])
    #expect(reports.first?.nativeId == "exec-\(turnId)")
    await adapter.dispose()
  }

  @Test func aSubAgentsTerminalIsLeftAlone() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    // The agent's turn completes while its command runs, and Codex lists it under the agent's thread.
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "subagent returns"))
    try await collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["threadId"] == ref.nativeSessionId
    }
    #expect(await collector.events.filter(isTaskEvent).isEmpty)
    #expect(try recorded("thread/backgroundTerminals/list", in: file).isEmpty)
    await adapter.dispose()
  }

  // MARK: The late completion and late output

  /// Codex 0.166.0's late completions (`docs/verification/2026-12-15-codex-background-terminal-live-checks.md`):
  /// every one reads `failed`, so the exit code decides.
  @Test func theOutcomeOfALateCompletion() {
    typealias Outcome = (outcome: String, endReason: String, exitCode: Int?)
    let cases: [(String?, Int?, Outcome)] = [
      ("completed", 0, ("completed", "exited", 0)),
      ("failed", 0, ("completed", "exited", 0)),
      ("failed", 3, ("failed", "exited", 3)),
      ("failed", 1, ("failed", "exited", 1)),
      ("completed", 255, ("failed", "exited", 255)),
      ("failed", -1, ("stopped", "unknown", nil)),
      ("completed", -1, ("stopped", "unknown", nil)),
      ("failed", 130, ("stopped", "modelStop", 130)),
      ("failed", 137, ("stopped", "unknown", 137)),
      ("failed", 143, ("stopped", "unknown", 143)),
      ("failed", nil, ("stopped", "unknown", nil)),
      (nil, nil, ("stopped", "unknown", nil)),
      ("completed", nil, ("completed", "exited", nil)),
    ]
    for (status, exitCode, expected) in cases {
      let outcome = CodexTerminalTracker.outcome(status: status, exitCode: exitCode)
      #expect(
        outcome.outcome == expected.outcome && outcome.endReason == expected.endReason
          && outcome.exitCode == expected.exitCode,
        "\(status ?? "nil"), \(exitCode.map(String.init) ?? "nil") gave \(outcome)")
    }
  }

  /// The events for the task's item after its turn finished.
  private func afterTheTurn(_ collector: EventCollector, turnId: String) async -> [AdapterEvent] {
    let events = await collector.events
    guard
      let finished = events.firstIndex(where: { $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId }
      )
    else { return [] }
    return Array(events[(finished + 1)...])
  }

  private func ended(_ collector: EventCollector) async throws -> BackgroundTaskReport {
    try await collector.waitFor { $0.backgroundTaskReport?.phase == .ended }
    return try #require(
      await collector.events.compactMap(\.backgroundTaskReport).first { $0.phase == .ended })
  }

  /// Delay discovery past the old 300 ms completion timer. The task must be handed over
  /// before the turn finishes, with the late frames attributed to that same task.
  @Test(arguments: ["leave quick", "leave fail", "leave clean"])
  func aSlowListStillConfirmsTheTerminalBeforeItsLateFrames(text: String) async throws {
    let adapter = makeAdapter(["FAKE_CODEX_LIST_DELAY": "0.5"])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: text))
    let turnId = try #require(receipt.nativeTurnId)
    let itemId = "exec-\(turnId)"
    let first = try await collector.waitFor { $0.kind == .backgroundTaskSnapshot }
    try #require(first.payload["nativeIds"] == .array([.string(itemId)]))
    _ = try await ended(collector)
    let reports = await collector.events.compactMap(\.backgroundTaskReport)
    #expect(reports.map(\.phase) == [.started, .updated, .ended])
    #expect(reports.allSatisfy { $0.nativeId == itemId })
    let late = await afterTheTurn(collector, turnId: turnId)
    #expect(late.compactMap { $0.backgroundTaskReport?.phase } == [.updated, .ended])
    await adapter.dispose()
  }

  @Test func aLateCompletionEndsTheTaskAndIsNotAToolEvent() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave quick"))
    let turnId = try #require(receipt.nativeTurnId)
    let report = try await ended(collector)
    #expect(report.nativeId == "exec-\(turnId)")
    #expect(report.outcome == "completed")
    #expect(report.endReason == "exited")
    #expect(report.details == ["exitCode": 0])
    let ended = try #require(
      await collector.events.first { $0.backgroundTaskReport?.phase == .ended })
    #expect(ended.nativeIds["threadId"] == ref.nativeSessionId)
    let late = await afterTheTurn(collector, turnId: turnId)
    #expect(!late.contains { $0.kind == .toolCompleted && $0.nativeIds["itemId"] == "exec-\(turnId)" })
    await adapter.dispose()
  }

  @Test func aFailedLateCompletionCarriesItsExitCode() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave fail"))
    let turnId = try #require(receipt.nativeTurnId)
    let report = try await ended(collector)
    #expect(report.outcome == "failed")
    #expect(report.endReason == "exited")
    #expect(report.details == ["exitCode": 3])
    await adapter.dispose()
  }

  @Test func lateOutputFeedsTheTaskAndIsNotStored() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave quick"))
    let turnId = try #require(receipt.nativeTurnId)
    _ = try await ended(collector)
    let reports = await collector.events.compactMap(\.backgroundTaskReport)
    #expect(reports.map(\.phase) == [.started, .updated, .ended])
    let update = try #require(reports.first { $0.phase == .updated })
    #expect(update.nativeId == "exec-\(turnId)")
    #expect(update.outputDelta == "  Local: http://localhost:5173/\n")
    let late = await afterTheTurn(collector, turnId: turnId)
    #expect(!late.contains { $0.kind == .toolOutputDelta && $0.nativeIds["itemId"] == "exec-\(turnId)" })
    await adapter.dispose()
  }

  @Test func outputDuringTheTurnIsStillAToolOutputDelta() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave quick"))
    let turnId = try #require(receipt.nativeTurnId)
    _ = try await ended(collector)
    let events = await collector.events
    let finished = try #require(
      events.firstIndex { $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId })
    let deltas = events[..<finished].filter {
      $0.kind == .toolOutputDelta && $0.nativeIds["itemId"] == "exec-\(turnId)"
    }
    #expect(deltas.map { $0.payload["delta"]?.stringValue } == ["> vite\n"])
    await adapter.dispose()
  }

  // MARK: Membership by polling

  /// The snapshots so far.
  private func snapshots(_ collector: EventCollector) async -> [AdapterEvent] {
    await collector.events.filter { $0.kind == .backgroundTaskSnapshot }
  }

  /// Waits until `condition` holds, checking every 20 ms; the budget only ends a test that would hang.
  private func eventually(
    _ what: String, budget: Duration = .seconds(30), _ condition: () async throws -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + budget
    while try await !condition() {
      try #require(ContinuousClock.now < deadline, "never: \(what)")
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  private func pollingAdapter(_ environment: [String: String] = [:]) async -> CodexAdapter {
    let adapter = makeAdapter(environment)
    await adapter.setTerminalPoll(.milliseconds(100))
    return adapter
  }

  @Test(arguments: [
    ("0", Duration.seconds(10)), ("-1", .seconds(10)), ("soon", .seconds(10)), ("0.5", .milliseconds(500)),
  ])
  func aPollOfZeroOrLessKeepsTheDefault(value: String, poll: Duration) async {
    #expect(await makeAdapter(["B4APP_CODEX_TERMINAL_POLL": value]).terminalPoll == poll)
  }

  /// Both environment durations are finite, above zero and at most 600 s, or the default: "inf" and
  /// 1e30 would trap in `Duration`.
  @Test(arguments: [
    ("inf", nil), ("1e30", nil), ("nan", nil), ("601", nil), ("600", Duration.seconds(600)),
    ("2.5", .milliseconds(2500)),
  ])
  func anEnvironmentDurationIsFiniteAndBounded(value: String, expected: Duration?) async {
    #expect(CodexAdapter.seconds(value) == expected)
    let adapter = makeAdapter(["B4APP_CODEX_TERMINAL_POLL": value, "B4APP_CODEX_SHUTDOWN_GRACE": value])
    #expect(await adapter.terminalPoll == expected ?? .seconds(10))
    #expect(await adapter.shutdownGrace == expected ?? CodexAdapter.shutdownGrace)
  }

  @Test func theListIsPolledWhileATaskIsOpen() async throws {
    let adapter = await pollingAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    let turnId = try #require(receipt.nativeTurnId)
    try await eventually("three snapshots") { await snapshots(collector).count >= 3 }
    for snapshot in await snapshots(collector) {
      #expect(snapshot.nativeIds["threadId"] == ref.nativeSessionId)
      #expect(snapshot.payload["reported"]?.boolValue == true)
      #expect(snapshot.payload["nativeIds"] == .array([.string("exec-\(turnId)")]))
    }
    await adapter.dispose()
  }

  @Test func pollingStopsWhenTheLastTaskEnds() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = await pollingAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    let turnId = try #require(receipt.nativeTurnId)
    // Exercise a real poll before ending the terminal, even when completion could arrive immediately.
    try await eventually("a poll after discovery") { await snapshots(collector).count >= 2 }
    try await adapter.stopBackgroundTask(ref, nativeId: "exec-\(turnId)", stopHandle: "p-\(turnId)")
    _ = try await ended(collector)
    // Counted from the ended report: at most the one list already asked when the end arrived (recorded
    // late under load), and none after it.
    let atEnd = try recorded("thread/backgroundTerminals/list", in: file).count
    try await Task.sleep(for: .milliseconds(500))
    let settled = try recorded("thread/backgroundTerminals/list", in: file).count
    #expect(settled <= atEnd + 1)
    try await Task.sleep(for: .milliseconds(400))
    #expect(try recorded("thread/backgroundTerminals/list", in: file).count == settled)
    await adapter.dispose()
  }

  @Test func aTerminalThatVanishesIsReportedAbsent() async throws {
    let adapter = await pollingAdapter(["FAKE_CODEX_VANISH_AFTER_LIST": "1", "FAKE_CODEX_LIST_DELAY": "0.5"])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    let turnId = try #require(receipt.nativeTurnId)
    let first = try await collector.waitFor { $0.kind == .backgroundTaskSnapshot }
    #expect(first.payload["nativeIds"] == .array([.string("exec-\(turnId)")]))
    let absent = try await collector.waitFor {
      $0.kind == .backgroundTaskSnapshot && $0.payload["nativeIds"] == []
    }
    #expect(absent.nativeIds["threadId"] == ref.nativeSessionId)
    #expect(absent.payload["reported"]?.boolValue == true)
    try await Task.sleep(for: .milliseconds(300))
    #expect(!(await collector.events.contains { $0.backgroundTaskReport?.phase == .ended }))
    await adapter.dispose()
  }

  @Test func aPollThatFailsIsAnUnreportedSnapshot() async throws {
    let adapter = await pollingAdapter(["FAKE_CODEX_LIST_FAIL_AFTER": "1"])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    let failed = try await collector.waitFor {
      $0.kind == .backgroundTaskSnapshot && $0.payload["reported"]?.boolValue == false
    }
    #expect(failed.nativeIds["threadId"] == ref.nativeSessionId)
    #expect(failed.payload["nativeIds"] == [])
    // The discovery's list was answered, and the task is still open: it is no reason to report an end.
    #expect(await snapshots(collector).first?.payload["reported"]?.boolValue == true)
    #expect(!(await collector.events.contains { $0.backgroundTaskReport?.phase == .ended }))
    await adapter.dispose()
  }

  @Test func aResumeListsOnce() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = await pollingAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = NativeSessionRef(nativeSessionId: "thr_existing", nativeScope: "owner@example.com")
    _ = try await adapter.loadSession(ref)
    try await eventually("a snapshot after the resume") { await !snapshots(collector).isEmpty }
    try await Task.sleep(for: .milliseconds(400))
    let lists = try recorded("thread/backgroundTerminals/list", in: file)
    #expect(lists.map { $0["threadId"]?.stringValue } == ["thr_existing"])
    let seen = await snapshots(collector)
    #expect(seen.count == 1)
    #expect(seen.first?.nativeIds["threadId"] == "thr_existing")
    #expect(seen.first?.payload["reported"]?.boolValue == true)
    #expect(seen.first?.payload["nativeIds"] == [])
    // The list came after the resume.
    let text = try String(contentsOf: file, encoding: .utf8)
    let resume = try #require(text.range(of: "\"thread/resume\""))
    let list = try #require(text.range(of: "\"thread/backgroundTerminals/list\""))
    #expect(resume.lowerBound < list.lowerBound)
    await adapter.dispose()
  }

  @Test func anAppServerExitStopsThePoll() async throws {
    let pidfile = FileManager.default.temporaryDirectory.appendingPathComponent(
      "fake-codex-poll-\(UUID().uuidString).pid")
    defer { try? FileManager.default.removeItem(at: pidfile) }
    let adapter = await pollingAdapter(["FAKE_CODEX_PIDFILE": pidfile.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    try await eventually("a polled snapshot") { await snapshots(collector).count >= 2 }
    let pid = try #require(Int32(String(contentsOf: pidfile, encoding: .utf8)))
    kill(pid, SIGKILL)
    try await collector.waitFor { $0.kind == .connectionChanged && $0.payload["status"] == "offline" }
    let count = await snapshots(collector).count
    try await Task.sleep(for: .milliseconds(400))
    #expect(await snapshots(collector).count == count)
    await adapter.dispose()
  }

  @Test func deletingTheThreadStopsThePoll() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = await pollingAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    try await eventually("a polled snapshot") { await snapshots(collector).count >= 2 }
    _ = try await adapter.deleteSession(ref)
    let count = await snapshots(collector).count
    try await Task.sleep(for: .milliseconds(400))
    #expect(await snapshots(collector).count == count)
    await adapter.dispose()
  }

  @Test func disposeStopsThePoll() async throws {
    let adapter = await pollingAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    try await eventually("a polled snapshot") { await snapshots(collector).count >= 2 }
    await adapter.dispose()
    let count = await snapshots(collector).count
    try await Task.sleep(for: .milliseconds(400))
    #expect(await snapshots(collector).count == count)
  }

  // MARK: Stop

  /// The methods the adapter asked, in order, except the account reads it makes on its own meanwhile.
  private func methods(in file: URL) throws -> [String] {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
    return try text.split(separator: "\n").compactMap { line in
      try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))["method"]?.stringValue
    }.filter { !$0.hasPrefix("account/") }
  }

  /// A "leave" turn whose terminal is handed over: the adapter, its events, the thread and the turn id.
  private func leftTerminal(
    _ environment: [String: String] = [:]
  ) async throws -> (CodexAdapter, EventCollector, NativeSessionRef, String) {
    let adapter = makeAdapter(environment)
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    let turnId = try #require(receipt.nativeTurnId)
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId }
    return (adapter, collector, ref, turnId)
  }

  // MARK: Dispose

  /// With no task open, `dispose` gives app-server the ordinary 2 s; with one open it waits the longer
  /// shutdown grace (set here), and says the exit was forced when app-server outstayed it.
  @Test func disposeWaitsLongerOnlyWhileATaskIsOpen() async throws {
    // With no task the long grace (8 s here) is not waited: the close ends after the ordinary 2 s,
    // with room for a loaded runner.
    let idle = makeAdapter(["FAKE_CODEX_IGNORE_EOF": "1", "B4APP_CODEX_SHUTDOWN_GRACE": "8"])
    _ = try await idle.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    var start = ContinuousClock.now
    await idle.dispose()
    let idleTook = ContinuousClock.now - start
    #expect(idleTook >= .seconds(2) && idleTook < .milliseconds(7500))
    #expect(await idle.forcedExitWithTasks == false)

    let (busy, _, _, _) = try await leftTerminal([
      "FAKE_CODEX_IGNORE_EOF": "1", "B4APP_CODEX_SHUTDOWN_GRACE": "3",
    ])
    start = ContinuousClock.now
    await busy.dispose()
    #expect(ContinuousClock.now - start >= .seconds(3))
    #expect(await busy.forcedExitWithTasks)

    // App-server that leaves by itself is a clean exit, task or not.
    let (clean, _, _, _) = try await leftTerminal()
    await clean.dispose()
    #expect(await clean.forcedExitWithTasks == false)
  }

  /// A terminal the latest list no longer names is not waited for: `dispose` takes the ordinary 2 s,
  /// and the exit is not a forced exit with tasks.
  @Test func disposeDoesNotWaitForAVanishedTerminal() async throws {
    let adapter = await pollingAdapter([
      "FAKE_CODEX_VANISH_AFTER_LIST": "1", "FAKE_CODEX_IGNORE_EOF": "1", "B4APP_CODEX_SHUTDOWN_GRACE": "8",
    ])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "leave"))
    _ = try await collector.waitFor {
      $0.kind == .backgroundTaskSnapshot && $0.payload["nativeIds"] == []
    }
    let start = ContinuousClock.now
    await adapter.dispose()
    #expect(ContinuousClock.now - start < .milliseconds(7500))
    #expect(await adapter.forcedExitWithTasks == false)
  }

  @Test func theTrackerForgetsAVanishedTerminalUntilAListNamesItAgain() {
    var tracker = CodexTerminalTracker()
    tracker.note(
      .notification(
        method: "item/started",
        params: [
          "threadId": "th", "turnId": "tu",
          "item": ["type": "commandExecution", "id": "i1", "command": "sleep 60"],
        ]), isAgentThread: { _ in false })
    tracker.handOver(itemId: "i1", processId: "p1")
    #expect(tracker.hasTasks)
    tracker.listed(threadId: "other", itemIds: [])
    #expect(tracker.hasTasks)
    tracker.listed(threadId: "th", itemIds: [])
    #expect(!tracker.hasTasks)
    #expect(tracker.isTask("i1"))
    tracker.listed(threadId: "th", itemIds: ["i1"])
    #expect(tracker.hasTasks)
    tracker.listed(threadId: "th", itemIds: [])
    tracker.ended(itemId: "i1")
    #expect(!tracker.hasTasks)
    #expect(!tracker.isTask("i1"))
  }

  @Test func stopListsThenTerminatesByProcessId() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let (adapter, collector, ref, turnId) = try await leftTerminal(["FAKE_CODEX_PARAMS": file.path])
    let before = try methods(in: file).count
    try await adapter.stopBackgroundTask(ref, nativeId: "exec-\(turnId)", stopHandle: "p-\(turnId)")
    let asked = Array(try methods(in: file).dropFirst(before))
    #expect(asked == ["thread/backgroundTerminals/list", "thread/backgroundTerminals/terminate"])
    let terminate = try #require(try recorded("thread/backgroundTerminals/terminate", in: file).first)
    #expect(terminate == ["threadId": .string(ref.nativeSessionId), "processId": .string("p-\(turnId)")])
    let report = try await ended(collector)
    #expect(report.nativeId == "exec-\(turnId)")
    #expect(report.outcome == "stopped")
    #expect(report.endReason == "unknown")
    await adapter.dispose()
  }

  @Test func stopOfATerminalAlreadyGoneSendsNoTerminate() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let (adapter, collector, ref, turnId) = try await leftTerminal([
      "FAKE_CODEX_PARAMS": file.path, "FAKE_CODEX_VANISH_AFTER_LIST": "1",
    ])
    let before = await snapshots(collector).count
    try await adapter.stopBackgroundTask(ref, nativeId: "exec-\(turnId)", stopHandle: "p-\(turnId)")
    #expect(try recorded("thread/backgroundTerminals/terminate", in: file).isEmpty)
    try await eventually("the stop's snapshot") { await snapshots(collector).count >= before + 1 }
    let after = await snapshots(collector)
    #expect(after.count == before + 1)
    #expect(after.last?.payload["reported"]?.boolValue == true)
    #expect(after.last?.payload["nativeIds"] == [])
    await adapter.dispose()
  }

  @Test func terminatedFalseReportsASnapshotAtOnce() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let (adapter, collector, ref, turnId) = try await leftTerminal([
      "FAKE_CODEX_PARAMS": file.path, "FAKE_CODEX_TERMINATE_FALSE": "1",
    ])
    let before = await snapshots(collector).count
    try await adapter.stopBackgroundTask(ref, nativeId: "exec-\(turnId)", stopHandle: "p-\(turnId)")
    #expect(try recorded("thread/backgroundTerminals/terminate", in: file).count == 1)
    // The stop's own list named the task; the list after `terminated: false` does not.
    try await eventually("both snapshots") { await snapshots(collector).count >= before + 2 }
    let after = Array(await snapshots(collector).dropFirst(before))
    #expect(after.map { $0.payload["nativeIds"] } == [.array([.string("exec-\(turnId)")]), []])
    #expect(after.last?.payload["reported"]?.boolValue == true)
    #expect(!(await collector.events.contains { $0.backgroundTaskReport?.phase == .ended }))
    await adapter.dispose()
  }

  @Test func stopWithoutAHandleIsUnconfirmed() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let (adapter, _, ref, turnId) = try await leftTerminal(["FAKE_CODEX_PARAMS": file.path])
    let before = try methods(in: file).count
    let error = await #expect(throws: WorkspaceError.self) {
      try await adapter.stopBackgroundTask(ref, nativeId: "exec-\(turnId)", stopHandle: nil)
    }
    #expect(error?.code == .cancellationUnconfirmed)
    #expect(try methods(in: file).count == before)
    await adapter.dispose()
  }

  @Test func aRefusedTerminateIsUnconfirmed() async throws {
    let (adapter, collector, ref, turnId) = try await leftTerminal(["FAKE_CODEX_TERMINATE_FAIL": "1"])
    let error = await #expect(throws: WorkspaceError.self) {
      try await adapter.stopBackgroundTask(ref, nativeId: "exec-\(turnId)", stopHandle: "p-\(turnId)")
    }
    #expect(error?.code == .cancellationUnconfirmed)
    #expect(error?.message.hasPrefix("Codex did not confirm the stop of a background command: ") == true)
    #expect(!(await collector.events.contains { $0.backgroundTaskReport?.phase == .ended }))
    await adapter.dispose()
  }

  /// A later turn's interrupt ends only that turn's commands: the terminal an earlier turn handed over is
  /// the task's, and only its own Stop ends it.
  @Test func interruptingALaterTurnLeavesAHandedOverTerminal() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let (adapter, collector, ref, first) = try await leftTerminal(["FAKE_CODEX_PARAMS": file.path])
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op2", text: "background"))
    let second = try #require(receipt.nativeTurnId)
    try await collector.waitFor { $0.kind == .toolStarted && $0.nativeIds["turnId"] == second }
    _ = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: second))
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == second }
    let ended = try recorded("thread/backgroundTerminals/terminate", in: file)
    #expect(ended.map { $0["processId"]?.stringValue } == ["p-\(second)"])
    #expect(!ended.contains { $0["processId"]?.stringValue == "p-\(first)" })
    #expect(!(await collector.events.contains { $0.backgroundTaskReport?.phase == .ended }))
    await adapter.dispose()
  }

  @Test(arguments: [
    ("/bin/zsh -lc 'npm run dev'", "npm run dev"),
    ("/bin/zsh -lc ls", "ls"),
    ("/bin/bash -c 'echo '\\''hi'\\'''", "echo 'hi'"),
    ("sh -c \"say \\\"hi\\\"\"", "say \"hi\""),
    ("npm run dev", "npm run dev"),
    ("/bin/zsh -lc", "/bin/zsh -lc"),
  ])
  func aShellWrappedCommandIsUnwrapped(wrapped: String, command: String) {
    #expect(CodexTerminalTracker.unwrap(wrapped) == command)
  }

  @Test func aTitleIsTheFirstLine() {
    #expect(CodexTerminalTracker.title("  npm run dev  ") == "npm run dev")
    #expect(CodexTerminalTracker.title("\ncd web\nnpm run dev\n") == "cd web …")
  }
}
