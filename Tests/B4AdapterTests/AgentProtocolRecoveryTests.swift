import Foundation
import Testing

@testable import B4Adapter

@Suite struct AgentProtocolRecoveryTests {
  private func recovery(_ value: AgentProtocol.Value) throws -> AgentProtocol.Recovery {
    try JSONDecoder().decode(AgentProtocol.Recovery.self, from: JSONEncoder().encode(value))
  }

  @Test func replayIsScopedToTheCommittedImageAndGenericRequiresNoExtensions() throws {
    let generic = try AgentProtocol.Replay(recovery: nil, channels: ["messages"], namespaces: [[]])
    #expect(generic.body["since"] == nil)
    #expect(generic.body["b4"] == nil)
    let image = try recovery(protocolFixture("recovery"))
    let replay = try AgentProtocol.Replay(recovery: image, channels: ["messages"], namespaces: [[]])
    let generation = image.generation.rawValue.uuidString.lowercased()
    #expect(replay.body["since"] == .unsignedInteger(2))
    #expect(replay.body["b4"]?["generation"] == .string(generation))
    func event(_ sequence: Int, _ epoch: String) throws -> AgentProtocolFrame {
      let json = """
        {"type":"event","method":"custom","params":{},"eventId":"b4e1.\(epoch).\(sequence)",
         "seq":\(sequence),"b4":{"v":1,"generation":"\(epoch)"}}
        """
      return try AgentProtocolDecoder.decode(Data(json.utf8), policy: .negotiatedB4V1)
    }
    #expect(try replay.next(event(2, generation), after: 2) == nil)
    #expect(try replay.next(event(7, generation), after: 2) == 7)
    #expect(throws: AgentProtocolDiagnostic.resyncRequired) {
      try replay.next(event(8, UUID().uuidString.lowercased()), after: 7)
    }
    var empty = try protocolFixture("empty recovery boundary")
    empty["activity"] = .array([])
    let zero = try AgentProtocol.Replay(recovery: recovery(empty), channels: ["messages"], namespaces: [[]])
    #expect(zero.body["since"] == .unsignedInteger(0))
  }

  @Test func resumeAndSuspensionInvalidateOnlyNewerImages() throws {
    let image = try recovery(protocolFixture("recovery"))
    let replay = try AgentProtocol.Replay(recovery: image, channels: ["input", "messages"], namespaces: [[]])
    let epoch = image.generation.rawValue.uuidString.lowercased()
    for (method, data) in [
      ("input.answered", #"{"interruptIds":["one","two"]}"#),
      ("messages", #"{"event":"message-finish","finishState":"suspended"}"#),
    ] {
      let json = """
        {"type":"event","method":"\(method)","params":{"timestamp":1,"namespace":[],"data":\(data)},
         "eventId":"b4e1.\(epoch).7","seq":7,"b4":{"v":1,"generation":"\(epoch)"}}
        """
      let frame = try AgentProtocolDecoder.decode(Data(json.utf8), policy: .negotiatedB4V1)
      #expect(try replay.next(frame, after: 2) == 7)
      #expect(try replay.next(frame, after: 7) == nil)
      #expect(replay.through == 2)
    }
  }

  private func permissions(_ grants: String = "required") throws -> AgentProtocol.PermissionPolicy {
    var agent = try protocolFixture("supported injection advertises schema and limits")
    agent["capabilities"]?["run.b4.permissions"] = .object([
      "v": .integer(1), "completeSet": .bool(true), "allowAlways": .bool(false),
      "decisions": .array([.string("once"), .string("always"), .string("deny")]),
      "grants": .string(grants), "responseSchema": .object(["type": .string("object")]),
    ])
    let value = try JSONDecoder().decode(AgentProtocol.Agent.self, from: JSONEncoder().encode(agent))
    return try #require(AgentProtocol.PermissionPolicy(agent: value, selected: "/chat#agent"))
  }

  @Test func permissionChoicesRequireBothAgentAndPromptAuthority() throws {
    var image = try protocolFixture("recovery")
    var entry = try protocolFixture("pending")
    entry["data"]?["payload"]?["allowAlways"] = .bool(true)
    image["pending"] = .array([entry])
    let item = try recovery(image).pending[0]
    let policy = try permissions()
    let now = Date()
    #expect(AgentProtocol.Proposal(item, policy: nil, now: now).choices.isEmpty)
    #expect(AgentProtocol.Proposal(item, policy: policy, now: now).choices == [.once, .deny])
    let off = try permissions("off")
    #expect(AgentProtocol.Proposal(item, policy: off, now: now).choices.isEmpty)
    entry["data"]?["b4"]?["grant"] = nil
    image["pending"] = .array([entry])
    let missing = try recovery(image).pending[0]
    #expect(AgentProtocol.Proposal(missing, policy: policy, now: now).choices.isEmpty)
    #expect(AgentProtocol.Proposal(missing, policy: off, now: now).choices == [.once, .deny])
  }

  @Test func structuredPermissionDetailsRenderOnlyKnownShapes() throws {
    let policy = try permissions()
    let now = Date()
    func proposal(_ kind: String, _ fields: AgentProtocol.Object) throws -> AgentProtocol.Proposal {
      var image = try protocolFixture("recovery")
      var entry = try protocolFixture("pending")
      entry["data"]?["payload"]?["request"] = .object([
        "kind": .string(kind), "detail": .object(fields),
      ])
      image["pending"] = .array([entry])
      return try AgentProtocol.Proposal(recovery(image).pending[0], policy: policy, now: now)
    }
    let tool: AgentProtocol.Object = [
      "toolName": .string("deployProd"), "argsPreview": .string("{}"),
      "suggestedPattern": .string("deployProd"),
    ]
    let prompt = try proposal("tool", tool)
    #expect(prompt.choices == [.once, .deny])
    #expect(prompt.detail.contains("deployProd"))
    #expect(prompt.detail.contains("argsPreview"))
    #expect(try proposal("future", tool).choices.isEmpty)
    #expect(try proposal("command", tool).choices.isEmpty)
    var invalid = tool
    invalid["argsPreview"] = .integer(42)
    #expect(try proposal("tool", invalid).choices.isEmpty)
    invalid = tool
    invalid["grant"] = .string("hidden")
    let unsupported = try proposal("tool", invalid)
    #expect(unsupported.choices.isEmpty)
    #expect(!unsupported.detail.contains("hidden"))
  }

  @Test func expiredPermissionCanOnlyBeDeniedAndUnknownSchemasStayReadOnly() throws {
    var image = try protocolFixture("recovery")
    var entry = try protocolFixture("pending")
    entry["data"]?["b4"]?["status"] = .string("expired")
    image["pending"] = .array([entry])
    let current = try recovery(image)
    let policy = try permissions()
    let now = Date()
    #expect(AgentProtocol.Proposal(current.pending[0], policy: policy, now: now).choices == [.deny])
    #expect(throws: AgentProtocolTransportError.self) {
      try AgentProtocol.response(current, policy: policy, id: UUID(), choices: [.once], now: now)
    }
    let command = try AgentProtocol.response(current, policy: policy, id: UUID(), choices: [.deny], now: now)
    #expect(command.method == .inputRespond)
    #expect(command.params["response"]?["decision"] == .string("deny"))
    #expect(command.params["responses"] == nil)
    let denial = try AgentProtocol.RunSubmission(thread: UUID(), agent: "fixture", command: command)
    #expect(denial.body["input"] == command.params["response"])
    #expect(denial.body["metadata"] == command.params["metadata"])
    var second = entry
    second["data"]?["interruptId"] = .string(UUID().uuidString.lowercased())
    image["pending"] = .array([entry, second])
    let batch = try AgentProtocol.response(
      recovery(image), policy: policy, id: UUID(), choices: [.deny, .deny], now: now)
    let resume = try AgentProtocol.RunSubmission(thread: UUID(), agent: "fixture", command: batch)
    #expect(resume.body["input"]?["responses"] == batch.params["responses"])
    #expect(resume.body["metadata"] == batch.params["metadata"])
    var stale = batch.params
    stale["metadata"]?["b4"]?["expected"]?["pausedGeneration"] = nil
    #expect(throws: AgentProtocolTransportError.invalidResponse) {
      try AgentProtocol.RunSubmission(
        thread: UUID(), agent: "fixture", command: .init(id: batch.id, method: .inputRespond, params: stale))
    }
    entry["data"]?["payload"]?["type"] = .string("future")
    image["pending"] = .array([entry])
    let unknown = try recovery(image)
    #expect(AgentProtocol.Proposal(unknown.pending[0], policy: policy, now: now).choices.isEmpty)
  }
}
