import Foundation
import Testing
import WorkspaceProtocol

@testable import B4Adapter

private let agentID = "/chat#agent"

@Suite(.serialized, .timeLimit(.minutes(1))) struct B4AdapterSessionTests {
  @Test func genericUsesOnlyStandardRequests() async throws {
    try await ProtocolFixture.withFixture { fixture in
      try await fixture.run(["FAKE_B4_TOKEN": "fixture-only"]) { client in
        let agents = try await client.searchAgents()
        #expect(agents.map(\.agentID) == [agentID])
        let agent = try await client.agent(id: agentID)
        #expect(agent.metadata?["b4"] == nil)
        #expect(AgentProtocol.PermissionPolicy(agent: agent, selected: agentID) == nil)
        _ = try await client.schemas(agentID: agentID)
        let id = UUID()
        let key = id.uuidString.lowercased()
        let created = try await client.createThread(.init(threadID: id))
        #expect(created.threadID == id)
        #expect(created.metadata["b4"] == nil)
        let replay = try AgentProtocol.Replay(
          recovery: nil, channels: ["messages", "lifecycle"], namespaces: [[]])
        let stream = try await client.observe(threadID: key, body: replay.body)
        defer { stream.cancel() }
        let ack = try await client.submit(
          .init(
            id: UUID(), thread: id, generation: nil, agent: agentID,
            action: .start(message: UUID(), text: "hello")))
        #expect(ack.root == nil && ack.receipt == nil)
        var events: [String] = []
        var streamed = ""
        for try await sample in stream.events {
          guard case .event(let event) = sample.frame,
            case .string(let name) = event.params["data"]?["event"]
          else { throw AgentProtocolTransportError.invalidResponse }
          #expect(event.seq == nil && event.correlation == nil)
          events.append(name)
          if name == "content-block-delta" {
            let delta = event.params["data"]?["delta"]
            guard delta?["type"] == .string("text-delta"), case .string(let text) = delta?["text"] else {
              throw AgentProtocolTransportError.invalidResponse
            }
            streamed += text
          }
          if name == "completed" { break }
        }
        #expect(
          events == [
            "started", "message-start", "content-block-start", "content-block-delta",
            "content-block-finish", "content-block-start", "content-block-delta", "content-block-finish",
            "message-finish", "completed",
          ])
        let run = try await client.run(id: ack.run)
        #expect(run.threadID == id && run.status == .success)
        let thread = try await client.thread(id: id)
        #expect(thread.messages?.map(\.role) == ["user", "assistant"])
        #expect(streamed == "Hello from fake B4.")
        #expect(thread.messages?.last?.content.publicText == streamed)
        let ledger = try fixture.ledger()
        let routes = ledger.requests.map { "\($0.method) \($0.path)" }
        #expect(
          routes == [
            "POST /agents/search", "GET /agents/%2Fchat%23agent", "GET /agents/%2Fchat%23agent/schemas",
            "POST /threads", "POST /threads/\(key)/stream", "POST /threads/\(key)/commands",
            "GET /runs/\(ack.run.uuidString.lowercased())", "GET /threads/\(key)",
          ])
        #expect(ledger.requests.allSatisfy { $0.query.isEmpty })
        #expect(ledger.requests.compactMap(\.command) == ["run.start"])
        #expect(ledger.effects.filter { $0.value > 0 } == ["create": 1, "run.start": 1])
      }
    }
  }

  @Test func lostAcknowledgementReconcilesAndReplaysAfterRestart() async throws {
    try await ProtocolFixture.withFixture(.negotiatedB4V1) { fixture in
      let id = UUID()
      let key = id.uuidString.lowercased()
      var baseline: AgentProtocol.Recovery?
      let operation = UUID()
      let message = UUID()
      func start(_ image: AgentProtocol.Recovery) throws -> AgentProtocol.Outgoing {
        try .init(
          id: operation, thread: id, generation: image.generation.rawValue, agent: agentID,
          action: .start(message: message, text: "hello"))
      }
      try await fixture.run(["FAKE_B4_DROP_ACK": "1"]) { client in
        _ = try await client.createThread(.init(threadID: id))
        let image = try await client.recovery(id)
        baseline = image
        do {
          _ = try await client.submit(start(image))
          Issue.record("Expected transport loss after admission")
        } catch AgentProtocolTransportError.unavailable {}
      }
      let image = try #require(baseline)
      try await fixture.run { client in
        let outgoing = try start(image)
        let matches = try await client.lookupOperation(outgoing.lookup)
        let ack = try #require(try outgoing.reconcile(matches))
        #expect(ack.run == ack.root && ack.destination == id)
        #expect(ack.receipt?.submissionID?.rawValue == operation)
        let current = try await client.recovery(id)
        #expect(current.turn?.state == .completed)
        #expect(current.run?.runID.rawValue == ack.run)
        let replay = try AgentProtocol.Replay(
          recovery: image, channels: ["lifecycle", "messages"], namespaces: [[]])
        let stream = try await client.observe(threadID: key, body: replay.body)
        defer { stream.cancel() }
        var cursor = replay.through
        for try await sample in stream.events {
          let next = try #require(try replay.next(sample.frame, after: cursor))
          #expect(next == cursor + 1)
          guard case .event(let event) = sample.frame else {
            throw AgentProtocolTransportError.invalidResponse
          }
          #expect(event.correlation?.runID?.rawValue == ack.run)
          #expect(event.correlation?.turnID?.rawValue == ack.root)
          #expect(sample.lastEventID == event.eventID)
          cursor = next
          if cursor == current.throughSeq.rawValue { break }
        }
        #expect(cursor == current.throughSeq.rawValue && cursor > 0)
        let value = try await client.request(.get, .threadHistory(key))
        let rows = try JSONDecoder().decode(
          [AgentProtocol.B4ThreadState].self, from: JSONEncoder().encode(value))
        #expect(rows.count == 1)
        #expect(rows.first?.history.lineage.originRunID?.rawValue == ack.run)
        #expect(rows.first?.state.messages?.last?.content.publicText == "Hello from fake B4.")
        let ledger = try fixture.ledger()
        #expect(ledger.requests.compactMap(\.command) == ["run.start"])
        #expect(ledger.effects["run.start"] == 1)
      }
    }
  }

  @Test func completePermissionSetResumesUnderOriginalRoot() async throws {
    try await ProtocolFixture.withFixture(.negotiatedB4V1) { fixture in
      let id = UUID()
      var original: UUID?
      try await fixture.run { client in
        _ = try await client.createThread(.init(threadID: id))
        let image = try await client.recovery(id)
        let ack = try await client.submit(
          .init(
            id: UUID(), thread: id, generation: image.generation.rawValue, agent: agentID,
            action: .start(message: UUID(), text: "approve")))
        original = ack.run
      }
      let root = try #require(original)
      try await fixture.run { client in
        let agent = try await client.agent(id: agentID)
        let policy = try #require(AgentProtocol.PermissionPolicy(agent: agent, selected: agentID))
        let waiting = try await client.recovery(id)
        #expect(waiting.pending.count == 2 && waiting.turn?.state == .waiting)
        #expect(waiting.run?.runID.rawValue == root)
        let op = UUID()
        #expect(throws: AgentProtocolTransportError.invalidResponse) {
          try AgentProtocol.response(waiting, policy: policy, id: op, choices: [.once], now: Date())
        }
        let answer = try AgentProtocol.response(
          waiting, policy: policy, id: op, choices: [.once, .deny], now: Date())
        let frame = try await client.command(threadID: id.uuidString.lowercased(), command: answer)
        let receipt = try AgentProtocol.responseReceipt(frame, command: answer, id: op, root: root)
        #expect(receipt.turnID.rawValue == root && receipt.runID.rawValue != root)
        let completed = try await client.recovery(id)
        #expect(completed.pending.isEmpty && completed.turn?.state == .completed)
        #expect(completed.turn?.turnID.rawValue == root)
        #expect(completed.run?.runID == receipt.runID)
        let before = try #require(completed.history.nextBefore)
        let older = try await client.history(thread: id, before: before)
        #expect(older.first?.history.lineage.originRunID?.rawValue == root)
        #expect(try await client.run(id: root).status == .interrupted)
        let retry = try await client.command(threadID: id.uuidString.lowercased(), command: answer)
        let same = try AgentProtocol.responseReceipt(retry, command: answer, id: op, root: root)
        #expect(same.replayed && same.runID == receipt.runID)
        let ledger = try fixture.ledger()
        #expect(ledger.effects["input.respond"] == 1)
        let counts = waiting.pending.map { ledger.effects["tool." + $0.data.interruptID] }
        #expect(counts == [1, 0])
        let calls = waiting.pending.compactMap { $0.data.payload["request"]?["toolCallId"] }
        let tools = completed.activity.filter { $0.type == "tool" }
        #expect(tools.map { AgentProtocol.Value.string($0.id) } == calls)
        #expect(tools.map(\.state) == [.completed, .denied])
        #expect(tools.allSatisfy { $0.turnID.rawValue == root && $0.runID == receipt.runID })
        let value = try await client.request(.get, .threadHistory(id.uuidString.lowercased()))
        let rows = try JSONDecoder().decode(
          [AgentProtocol.B4ThreadState].self, from: JSONEncoder().encode(value))
        let latest = try #require(rows.first)
        let saved = latest.history.activity.filter { $0.type == "tool" }
        #expect(saved.map(\.raw) == tools.map(\.raw))
      }
    }
  }

  @Test(arguments: ["hang", "approve", "fail"])
  func exactRunSettlement(text: String) async throws {
    try await ProtocolFixture.withFixture(.negotiatedB4V1) { fixture in
      try await fixture.run { client in
        let id = UUID()
        _ = try await client.createThread(.init(threadID: id))
        let generation = try await client.recovery(id).generation.rawValue
        let ack = try await client.submit(
          .init(
            id: UUID(), thread: id, generation: generation, agent: agentID,
            action: .start(message: UUID(), text: text)))
        if text == "hang" {
          let inject = try AgentProtocol.Outgoing(
            id: UUID(), thread: id, generation: generation, agent: agentID,
            action: .inject(run: ack.run, text: "continue"))
          let accepted = try await client.submit(inject)
          #expect(accepted.run == ack.run && accepted.root == ack.root)
          let matches = try await client.lookupOperation(inject.lookup)
          #expect(try inject.reconcile(matches)?.run == ack.run)
          #expect(try fixture.ledger().effects["input.inject"] == 1)
        }
        if text != "fail" { try await client.cancelRun(id: ack.run) }
        let run = try await client.run(id: ack.run)
        let snapshot = try await client.recovery(id)
        #expect(run.status == (text == "fail" ? .error : .interrupted))
        #expect(snapshot.turn?.state == (text == "fail" ? .error : .stopped))
        #expect(snapshot.pending.isEmpty)
        #expect(try fixture.ledger().effects["cancel"] == (text == "fail" ? 0 : 1))
      }
    }
  }
}
