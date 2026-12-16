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
