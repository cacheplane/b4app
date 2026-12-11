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
    "fake-codex-open-work-\(UUID().uuidString).jsonl")
}

private func recorded(_ method: String, in file: URL) throws -> [JSONValue] {
  guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
  return try text.split(separator: "\n").compactMap { line in
    let entry = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
    return entry["method"]?.stringValue == method ? entry["params"] : nil
  }
}

private func isAgent(_ event: AdapterEvent, _ kind: EventKind) -> Bool {
  event.kind == kind && event.payload["item"]?["type"]?.stringValue == "subAgent"
}

@Suite(.serialized) struct CodexOpenWorkAdapterTests {
  @Test func stopOpenWorkWithNothingOpenSendsNothing() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "hello"))
    try await adapter.stopOpenWork(ref)
    await adapter.dispose()
    #expect(try recorded("turn/interrupt", in: file).isEmpty)
  }

  @Test func stopEndsARunningSubAgent() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    let receipt = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "subagent"))
    try await collector.waitFor { $0.kind == .turnFinished }
    let started = try await collector.waitFor { isAgent($0, .toolStarted) }
    #expect(started.nativeIds["threadId"] == ref.nativeSessionId)
    #expect(started.nativeIds["turnId"] == receipt.nativeTurnId)
    #expect(started.payload["item"]?["status"]?.stringValue == "inProgress")
    let agentId = try #require(started.nativeIds["itemId"])
    #expect(await collector.events.filter { isAgent($0, .toolCompleted) }.isEmpty)

    try await adapter.stopOpenWork(ref)
    let ended = try await collector.waitFor { isAgent($0, .toolCompleted) }
    #expect(ended.payload["item"]?["status"]?.stringValue == "stopped")
    #expect(ended.nativeIds["itemId"] == agentId)

    let interrupts = try recorded("turn/interrupt", in: file)
    #expect(interrupts.count == 1)
    #expect(interrupts.first?["threadId"]?.stringValue == "thr_agent_\(receipt.nativeTurnId ?? "")")
    #expect(interrupts.first?["turnId"]?.stringValue == "turn_agent_\(receipt.nativeTurnId ?? "")")

    // The agent closed once; a second stop has nothing to interrupt, and nothing more arrives.
    try await adapter.stopOpenWork(ref)
    try await Task.sleep(for: .milliseconds(300))
    #expect(await collector.events.filter { isAgent($0, .toolCompleted) }.count == 1)
    #expect(try recorded("turn/interrupt", in: file).count == 1)
    await adapter.dispose()
  }

  @Test func aPendingChildRequestResolvesWhenTheAgentEnds() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "subagent approve"))
    let opened = try await collector.waitFor { $0.kind == .runtimeRequestOpened }
    // The child's request reaches the owner on the parent's thread.
    #expect(opened.nativeIds["threadId"] == ref.nativeSessionId)
    #expect(opened.nativeIds["requestId"] == "21")

    try await adapter.stopOpenWork(ref)
    let resolved = try await collector.waitFor { $0.kind == .runtimeRequestResolved }
    #expect(resolved.payload["source"]?.stringValue == "agent_ended")
    #expect(resolved.nativeIds["requestId"] == "21")
    #expect(resolved.nativeIds["threadId"] == ref.nativeSessionId)
    // It is no longer pending: answering it is stale.
    await #expect(throws: WorkspaceError.self) {
      try await adapter.respond(
        RuntimeRequestRef(
          nativeRequestId: "21", kind: .commandApproval, adapterGeneration: opened.adapterGeneration),
        response: .decline(reason: "no"))
    }
    await adapter.dispose()
  }

  @Test func aTurnNobodySentIsRuntime() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "unsent"))
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == "turn_2" }
    let acknowledged = await collector.events.filter { $0.kind == .turnAcknowledged }
    #expect(acknowledged.count == 2)
    #expect(acknowledged.first?.payload["origin"] == nil)
    #expect(acknowledged.last?.payload["origin"]?.stringValue == "runtime")
    await adapter.dispose()
  }

  @Test func aFailedSendLeavesNoPendingAck() async throws {
    let adapter = makeAdapter(["FAKE_CODEX_TURN_FAIL_ONCE": "1"])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    await #expect(throws: WorkspaceError.self) {
      _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "hello"))
    }
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op2", text: "unsent"))
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == "turn_2" }
    let acknowledged = await collector.events.filter { $0.kind == .turnAcknowledged }
    #expect(acknowledged.count == 2)
    #expect(acknowledged.first?.payload["origin"] == nil)
    #expect(acknowledged.last?.payload["origin"]?.stringValue == "runtime")
    await adapter.dispose()
  }

  @Test func aTimedOutSendKeepsItsPendingAck() async throws {
    let adapter = makeAdapter(["B4APP_CODEX_REQUEST_TIMEOUT": "1"])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    do {
      _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "late start"))
      Issue.record("the send should have timed out")
    } catch {
      #expect(WorkspaceError.from(error).code == .submissionUnknown)
    }
    // The turn did start, after the timeout: it is the owner's, not a runtime turn.
    let acknowledged = try await collector.waitFor { $0.kind == .turnAcknowledged }
    #expect(acknowledged.payload["origin"] == nil)
    await adapter.dispose()
  }

  @Test func stopEndsAnAgentWithNoTurnAndResolvesItsRequest() async throws {
    let file = paramsFile()
    defer { try? FileManager.default.removeItem(at: file) }
    let adapter = makeAdapter(["FAKE_CODEX_PARAMS": file.path])
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "subagent noturn approve"))
    try await collector.waitFor { $0.kind == .turnFinished }
    try await collector.waitFor { $0.kind == .runtimeRequestOpened }
    #expect(await collector.events.filter { isAgent($0, .toolCompleted) }.isEmpty)

    try await adapter.stopOpenWork(ref)
    let ended = try await collector.waitFor { isAgent($0, .toolCompleted) }
    #expect(ended.payload["item"]?["status"]?.stringValue == "stopped")
    let resolved = try await collector.waitFor { $0.kind == .runtimeRequestResolved }
    #expect(resolved.payload["source"]?.stringValue == "agent_ended")
    #expect(try recorded("turn/interrupt", in: file).isEmpty)
    await adapter.dispose()
  }

  @Test func aReplayedRecordingDrawsOneAgentRow() async throws {
    let adapter = makeAdapter()
    let collector = EventCollector(adapter.events())
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: "/tmp/work"))
    _ = try await adapter.sendTurn(ref, input: TurnInput(operationId: "op1", text: "replay subagent-run"))
    try await collector.waitFor { $0.kind == .turnFinished }
    let events = await collector.events
    let started = events.filter { isAgent($0, .toolStarted) }
    let ended = events.filter { isAgent($0, .toolCompleted) }
    #expect(started.count == 1)
    #expect(ended.count == 1)
    #expect(ended.first?.payload["item"]?["status"]?.stringValue == "completed")
    #expect(
      events.allSatisfy { $0.nativeIds["threadId"] == nil || $0.nativeIds["threadId"] == ref.nativeSessionId }
    )
    #expect(events.filter { $0.kind == .turnAcknowledged }.allSatisfy { $0.payload["origin"] == nil })
    await adapter.dispose()
  }

  @Test func historyDrawsOneAgentRow() throws {
    func activity(_ kind: String, id: String) -> JSONValue {
      [
        "type": "subAgentActivity", "id": .string(id), "kind": .string(kind), "agentThreadId": "child-1",
        "agentPath": "/root/read_swift",
      ]
    }
    let wait: JSONValue = ["type": "collabAgentToolCall", "id": "w1", "tool": "wait", "prompt": .null]
    let page: JSONValue = [
      "data": [
        ["id": "t1", "status": "completed", "items": [activity("started", id: "a1"), wait]],
        ["id": "t2", "status": "completed", "items": [activity("completed", id: "a2")]],
      ]
    ]
    let items = CodexEventTranslator.snapshotItems(turnsListResult: page)
    #expect(items.map(\.nativeItemId) == ["agent:child-1", "w1"])
    let agent = try #require(items.first)
    #expect(agent.type == "subAgent")
    #expect(agent.payload["agent"]?.boolValue == true)
    #expect(agent.payload["title"]?.stringValue == "read_swift")
    #expect(agent.payload["status"]?.stringValue == "completed")
    #expect(agent.payload["agentThreadId"]?.stringValue == "child-1")
    #expect(agent.payload["agentPath"]?.stringValue == "/root/read_swift")
    #expect(items.last?.payload == wait)

    let open: JSONValue = [
      "data": [["id": "t1", "status": "inProgress", "items": [activity("started", id: "a1")]]]
    ]
    let running = CodexEventTranslator.snapshotItems(turnsListResult: open)
    #expect(running.map(\.nativeItemId) == ["agent:child-1"])
    #expect(running.first?.payload["status"]?.stringValue == "inProgress")
  }
}
