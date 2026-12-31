import Foundation
import Testing

@testable import B4Adapter

@Suite struct AgentProtocolSubmissionTests {
  private let id = UUID()
  private let source = UUID()
  private let generation = UUID()

  private func request(_ action: AgentProtocol.Action) throws -> AgentProtocol.Outgoing {
    try AgentProtocol.Outgoing(
      id: id, thread: source, generation: generation, agent: "fixture", action: action)
  }

  @Test func runAdmissionRequiresTheExactSubmissionAndGeneration() throws {
    let outgoing = try request(.start(message: UUID(), text: "hello"))
    let command = try #require(outgoing.command)
    let submission = try AgentProtocol.RunSubmission(thread: source, agent: "fixture", command: command)
    #expect(submission.body["metadata"] == command.params["metadata"])
    #expect(submission.body["input"] == command.params["input"])
    #expect(submission.body["agent_id"] == .string("fixture"))
    #expect(submission.body["thread_id"] == .string(source.uuidString.lowercased()))
    #expect(submission.body["method"] == nil)
    let run = AgentProtocol.Value.string(UUID().uuidString.lowercased())
    let stamp = AgentProtocol.Value.string("2026-11-05T12:00:00Z")
    var row: AgentProtocol.Value = .object([
      "run_id": run, "thread_id": .string(source.uuidString.lowercased()), "agent_id": .string("fixture"),
      "created_at": stamp, "updated_at": stamp, "status": .string("pending"),
      "metadata": .object([
        "b4": .object([
          "v": .integer(1), "generation": .string(generation.uuidString.lowercased()), "turnId": run,
          "phase": .string("running"), "continuation": .string("none"), "acceptedAt": stamp,
          "effectsUncertain": .bool(false), "submissionId": .string(id.uuidString.lowercased()),
          "submissionKind": .string("b4"),
        ])
      ]),
    ])
    func validate() throws {
      let result = try JSONDecoder().decode(AgentProtocol.B4Run.self, from: JSONEncoder().encode(row))
      try submission.validate(result, root: nil)
    }
    try validate()
    for key in ["generation", "submissionId", "turnId"] {
      let original = row
      row["metadata"]?["b4"]?[key] = .string(UUID().uuidString.lowercased())
      #expect(throws: AgentProtocolTransportError.correlationMismatch) { try validate() }
      row = original
    }
  }

  @Test func forkLooksUpSourceAndReceivesDestinationWhileInjectionUsesSharedRun() throws {
    let run = try #require(UUID(uuidString: "871e7ea2-7a46-4678-bcac-3a912de1b008"))
    let token = AgentProtocol.Value.string(id.uuidString.lowercased())
    let fork = try request(.fork(checkpoint: UUID()))
    #expect(fork.command?.raw["b4"]?["submissionId"] == token)
    #expect(fork.command?.params["metadata"] == nil)
    #expect(fork.lookup.body["metadata"]?["b4.operationThreadId"] == .string(source.uuidString.lowercased()))
    #expect(fork.lookup.body["thread_id"] == nil)
    let inject = try request(.inject(run: run, text: "more"))
    #expect(inject.command?.params["message"]?["b4"]?["submissionId"] == token)
    #expect(inject.lookup.body["metadata"]?["b4.targetRunId"] == .string(run.uuidString.lowercased()))
    #expect(inject.lookup.body["metadata"]?["b4.submissionKind"] == .string("b4"))
    #expect(inject.lookup.body["offset"] == .integer(0))
    #expect(inject.lookup.body["limit"] == .integer(1))

    var receipt = try protocolFixture("receipt")
    receipt["submissionId"] = token
    let destination = UUID()
    var row: AgentProtocol.Value = .object([
      "run_id": .string(run.uuidString.lowercased()),
      "thread_id": .string(destination.uuidString.lowercased()),
      "created_at": .string("2026-11-05T12:00:00Z"), "updated_at": .string("2026-11-05T12:00:00Z"),
      "status": .string("pending"),
      "metadata": .object([
        "b4": .object([
          "v": .integer(1), "generation": .string(UUID().uuidString.lowercased()),
          "turnId": .string(run.uuidString.lowercased()), "phase": .string("running"),
          "continuation": .string("none"), "effectsUncertain": .bool(false),
          "acceptedAt": .string("2026-11-05T12:00:00Z"), "submissionId": token,
          "lookup": .object([
            "submissionId": token, "submissionKind": .string("b4"), "state": .string("accepted"),
            "receipt": receipt,
          ]),
        ])
      ]),
    ])
    func result() throws -> AgentProtocol.B4Run {
      try JSONDecoder().decode(AgentProtocol.B4Run.self, from: JSONEncoder().encode(row))
    }
    #expect(try fork.reconcile([result()])?.destination == destination)
    #expect(throws: AgentProtocolTransportError.self) { try inject.reconcile([result()]) }
    row["thread_id"] = .string(source.uuidString.lowercased())
    row["metadata"]?["b4"]?["generation"] = .string(generation.uuidString.lowercased())
    row["metadata"]?["b4"]?["submissionId"] = .string(UUID().uuidString.lowercased())
    #expect(try inject.reconcile([result()])?.run == run)
    #expect(throws: AgentProtocolTransportError.self) { try fork.reconcile([result()]) }
    row["metadata"]?["b4"]?["lookup"]?["receipt"]?["submissionId"] = .string(UUID().uuidString.lowercased())
    #expect(throws: AgentProtocolTransportError.self) { try inject.reconcile([result()]) }
    row["metadata"]?["b4"]?["lookup"]?["receipt"] = nil
    row["metadata"]?["b4"]?["lookup"]?["state"] = .string("expired")
    #expect(throws: AgentProtocolDiagnostic.receiptExpired) { try inject.reconcile([result()]) }
    #expect(try inject.reconcile([]) == nil)
  }

  @Test func directReceiptRequiresTheOriginalTokenAndResultRun() throws {
    let outgoing = try request(.start(message: UUID(), text: "hello"))
    var receipt = try protocolFixture("receipt")
    receipt["submissionId"] = .string(id.uuidString.lowercased())
    let run = try #require(receipt["runId"])
    var frame = AgentProtocol.Value.object([
      "type": .string("success"), "id": .integer(1), "result": .object(["runId": run]),
      "meta": .object(["b4": .object(["v": .integer(1), "receipt": receipt])]),
    ])
    func acknowledge() throws -> AgentProtocol.Acknowledgement {
      let data = try JSONEncoder().encode(frame)
      return try outgoing.acknowledge(AgentProtocolDecoder.decode(data, policy: .negotiatedB4V1))
    }
    #expect(try acknowledge().receipt?.submissionID?.rawValue == id)
    frame["result"]?["runId"] = .string(UUID().uuidString.lowercased())
    #expect(throws: AgentProtocolTransportError.self) { try acknowledge() }
    frame["result"]?["runId"] = run
    frame["meta"]?["b4"]?["receipt"]?["submissionId"] = .string(UUID().uuidString.lowercased())
    #expect(throws: AgentProtocolTransportError.self) { try acknowledge() }
  }

  @Test func genericSuccessNeedsRunIdentityAndDoesNotSendPrivateExtensions() throws {
    let request = try AgentProtocol.Outgoing(
      id: id, thread: source, generation: nil, agent: "fixture", action: .start(message: UUID(), text: "hi"))
    #expect(request.command?.params["metadata"] == nil)
    let frame = try AgentProtocolDecoder.decode(
      Data(#"{"type":"success","id":1,"result":{}}"#.utf8), policy: .generic)
    #expect(throws: AgentProtocolTransportError.self) { try request.acknowledge(frame) }
  }
}
