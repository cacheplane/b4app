import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

// A message sent during a turn, through the adapter and the fake replaying the 2026-12-10 recordings
// (`docs/verification/2026-12-10-mid-turn-send-recordings.md`): the fake pauses at each recorded
// `turn/steer` until the adapter sends one, answers it as recorded, and goes on.

private func makeAdapter(_ environment: [String: String] = [:]) -> CodexAdapter {
  CodexAdapter(
    connectionId: "c1", executablePath: fakeCodexPath(),
    environment: ProcessInfo.processInfo.environment.merging(environment) { $1 }, clientVersion: "test")
}

private func paramsFile() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("fake-codex-steer-\(UUID().uuidString).jsonl")
}

private func recorded(_ method: String, in file: URL) throws -> [JSONValue] {
  guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
  return try text.split(separator: "\n").compactMap { line in
    let entry = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
    return entry["method"]?.stringValue == method ? entry["params"] : nil
  }
}

private let banana = "Also say the word banana at the end."

@Suite(.serialized) struct CodexSteerTests {
  @Test func steerMidTurnJoinsTheTurn() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    #expect(adapter.canSteer)
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let turn = "01a2635c-0618-7a73-ad11-5f7e0fddbf97"
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "replay steer-mid-turn"))
    try await collector.waitFor {
      $0.kind == .toolStarted && $0.nativeIds["itemId"] == "exec-ae3d09ad-83ee-49e0-a0b8-b06acccba7fd"
    }
    try await adapter.steer(ref, turn: ActiveTurnRef(nativeTurnId: turn), text: banana, itemId: "item-steer")
    try await collector.waitFor { $0.kind == .turnFinished }

    let sent = try #require(try recorded("turn/steer", in: file).first)
    #expect(sent["threadId"]?.stringValue == ref.nativeSessionId)
    #expect(sent["expectedTurnId"]?.stringValue == turn)
    #expect(sent["clientUserMessageId"]?.stringValue == "item-steer")
    #expect(sent["input"]?.arrayValue?.first?["type"]?.stringValue == "text")
    #expect(sent["input"]?.arrayValue?.first?["text"]?.stringValue == banana)

    let events = await collector.events
    let echo = try #require(
      events.first {
        $0.kind == .messageCompleted && $0.payload["role"]?.stringValue == "user"
          && $0.payload["item"]?["clientId"]?.stringValue == "item-steer"
      })
    #expect(echo.payload["clientId"]?.stringValue == "item-steer")
    #expect(echo.nativeIds["turnId"] == turn)
    #expect(events.filter { $0.kind == .turnFinished }.count == 1)
    let acknowledged = events.filter { $0.kind == .turnAcknowledged }
    #expect(acknowledged.count == 1)
    #expect(acknowledged.allSatisfy { $0.payload["origin"] == nil && $0.payload["userItemId"] == nil })
    #expect(try recorded("turn/start", in: file).count == 1)
    await adapter.dispose()
  }

  @Test func steerNearEndGivesTwoAnswersTheLastIsTheAnswer() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let turn = "01a2635c-c764-7c91-9801-14804bd23888"
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "replay steer-near-end"))
    try await collector.waitFor {
      $0.kind == .messageCompleted
        && $0.nativeIds["itemId"] == "msg_007e51d4a6279574016b1b7c1e6b1087d1862ce4d0c1c6a259"
    }
    try await adapter.steer(ref, turn: ActiveTurnRef(nativeTurnId: turn), text: banana, itemId: "item-steer")
    try await collector.waitFor { $0.kind == .turnFinished }

    let events = await collector.events
    let finals = events.filter {
      $0.kind == .messageCompleted && $0.payload["type"]?.stringValue == "agentMessage"
    }
    #expect(finals.count == 2)
    #expect(finals.allSatisfy { $0.payload["abandoned"] == nil })
    #expect(finals.last?.payload["item"]?["text"]?.stringValue?.hasSuffix("yellow banana.") == true)
    #expect(events.filter { $0.kind == .turnFinished }.count == 1)
    await adapter.dispose()
  }

  @Test func steerAtFirstDeltaCompletesTheAbandonedReplyBeforeTheFinish() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let turn = "01a2635d-86f9-7ea2-983f-77d25d0f6440"
    let abandoned = "msg_088d2c0927136d2f016b1b7c4e3fa487d18a8ed2f063ea1fd8"
    _ = try await adapter.sendTurn(
      ref, input: TurnInput(operationId: "op1", text: "replay steer-first-delta"))
    try await collector.waitFor {
      $0.kind == .messageDelta && $0.nativeIds["itemId"] == abandoned
        && $0.payload["delta"]?.stringValue == " the"
    }
    try await adapter.steer(ref, turn: ActiveTurnRef(nativeTurnId: turn), text: banana, itemId: "item-steer")
    try await collector.waitFor { $0.kind == .turnFinished }

    let events = await collector.events
    let completion = try #require(
      events.firstIndex { $0.kind == .messageCompleted && $0.nativeIds["itemId"] == abandoned })
    let finish = try #require(events.firstIndex { $0.kind == .turnFinished })
    #expect(completion < finish)
    let completed = events[completion]
    #expect(completed.payload["abandoned"]?.boolValue == true)
    #expect(completed.payload["item"]?["abandoned"]?.boolValue == true)
    #expect(completed.payload["item"]?["text"]?.stringValue == "Blue is the")
    #expect(completed.payload["item"]?["type"]?.stringValue == "agentMessage")
    #expect(completed.payload["role"]?.stringValue == "assistant")
    #expect(completed.nativeIds["turnId"] == turn)
    // The reply that followed is completed by Codex, not abandoned.
    let answer = events.first {
      $0.kind == .messageCompleted
        && $0.nativeIds["itemId"] == "msg_088d2c0927136d2f016b1b7c5043bc87d1868c69c86d1bafab"
    }
    #expect(answer?.payload["abandoned"] == nil)
    #expect(answer?.payload["item"]?["text"]?.stringValue?.hasSuffix("for a banana.") == true)
    #expect(events.filter { $0.kind == .messageCompleted && $0.nativeIds["itemId"] == abandoned }.count == 1)
    await adapter.dispose()
  }

  @Test func steerAfterTheTurnStartsItsOwnAndAWrongTurnIsRefused() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let first = "01a2635c-711b-7ba3-82c6-359fb7f0cf79"
    let second = "01a2635c-89c3-7083-832f-b534f249306f"
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "replay steer-after-turn"))
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == first }

    // The turn has ended: `no active turn to steer`, and the message starts a turn of its own.
    try await adapter.steer(
      ref, turn: ActiveTurnRef(nativeTurnId: first), text: "Reply with the single word LATE.",
      itemId: "item-late")
    let acknowledged = try await collector.waitFor {
      $0.kind == .turnAcknowledged && $0.nativeIds["turnId"] == second
    }
    #expect(acknowledged.payload["userItemId"]?.stringValue == "item-late")
    #expect(acknowledged.payload["origin"] == nil)
    let starts = try recorded("turn/start", in: file)
    #expect(starts.count == 2)
    #expect(
      starts.last?["input"]?.arrayValue?.first?["text"]?.stringValue == "Reply with the single word LATE.")
    #expect(starts.last?["threadId"]?.stringValue == ref.nativeSessionId)

    // Another turn runs than the one named: refused, and never a `turn/start`.
    try await collector.waitFor {
      $0.kind == .toolStarted && $0.nativeIds["itemId"] == "exec-a4273daa-3c88-4a6f-8fbd-aaf9742c4f7e"
    }
    do {
      try await adapter.steer(
        ref, turn: ActiveTurnRef(nativeTurnId: first), text: banana, itemId: "item-wrong")
      Issue.record("a steer naming the wrong turn should be refused")
    } catch {
      let failure = WorkspaceError.from(error)
      #expect(failure.details?["reason"]?.stringValue == "steer_refused")
    }
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == second }
    #expect(try recorded("turn/start", in: file).count == 2)
    #expect(try recorded("turn/steer", in: file).count == 2)
    let events = await collector.events
    #expect(events.filter { $0.kind == .turnAcknowledged }.allSatisfy { $0.payload["origin"] == nil })
    await adapter.dispose()
  }

  /// Codex refuses a steer while it compacts the thread (`activeTurnNotSteerable`, seen live 2026-12-11):
  /// refused in the app's words, as the wrong-turn refusal is, never Codex's own as an internal error.
  @Test func aSteerDuringACompactionIsRefusedInTheAppsWords() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(
      ref, input: TurnInput(operationId: "op1", text: "hang compacting"))
    let turn = try #require(receipt.nativeTurnId)
    do {
      try await adapter.steer(ref, turn: ActiveTurnRef(nativeTurnId: turn), text: banana, itemId: "item-1")
      Issue.record("a steer during a compaction should be refused")
    } catch {
      let failure = WorkspaceError.from(error)
      #expect(failure.code == .protocolInvalid)
      #expect(failure.details?["reason"]?.stringValue == "steer_refused")
      #expect(failure.details?["nativeMessage"]?.stringValue == "cannot steer a compact turn")
      #expect(failure.message == "Codex is compacting this thread, so the message was not sent.")
    }
    #expect(try recorded("turn/start", in: file).count == 1)
    await adapter.dispose()
  }

  @Test func aCommandDuringATurnIsRefusedAndSendsNothing() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "hang"))
    let turn = try #require(receipt.nativeTurnId)
    try await collector.waitFor { $0.kind == .turnAcknowledged }
    do {
      try await adapter.steer(
        ref, turn: ActiveTurnRef(nativeTurnId: turn), text: "/compact", itemId: "item-cmd")
      Issue.record("a command during a turn should be refused")
    } catch {
      #expect(WorkspaceError.from(error).details?["reason"]?.stringValue == "command_during_turn")
    }
    #expect(try recorded("turn/steer", in: file).isEmpty)
    #expect(try recorded("turn/start", in: file).count == 1)
    #expect(try recorded("thread/compact/start", in: file).isEmpty)
    await adapter.dispose()
  }

  @Test func aTimedOutFallbackKeepsItsPendingSend() async throws {
    // No turn runs, so the steer falls back to `turn/start`, which answers only after the timeout: the
    // turn it then starts is still the message's, not a runtime turn.
    let adapter = makeAdapter(["B4APP_CODEX_REQUEST_TIMEOUT": "1"])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    do {
      try await adapter.steer(
        ref, turn: ActiveTurnRef(nativeTurnId: "gone"), text: "late start", itemId: "item-late")
      Issue.record("the fallback should have timed out")
    } catch {
      #expect(WorkspaceError.from(error).code == .submissionUnknown)
    }
    let acknowledged = try await collector.waitFor { $0.kind == .turnAcknowledged }
    #expect(acknowledged.payload["userItemId"]?.stringValue == "item-late")
    #expect(acknowledged.payload["origin"] == nil)
    await adapter.dispose()
  }

  @Test func aFailedFallbackGivesItsPendingSendBack() async throws {
    let adapter = makeAdapter(["FAKE_CODEX_TURN_FAIL_ONCE": "1"])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    await #expect(throws: WorkspaceError.self) {
      try await adapter.steer(ref, turn: ActiveTurnRef(nativeTurnId: "gone"), text: "hello", itemId: "item-1")
    }
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op2", text: "unsent"))
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == "turn_2" }
    let acknowledged = await collector.events.filter { $0.kind == .turnAcknowledged }
    #expect(acknowledged.count == 2)
    #expect(acknowledged.allSatisfy { $0.payload["userItemId"] == nil })
    #expect(acknowledged.first?.payload["origin"] == nil)
    #expect(acknowledged.last?.payload["origin"]?.stringValue == "runtime")
    await adapter.dispose()
  }
}
