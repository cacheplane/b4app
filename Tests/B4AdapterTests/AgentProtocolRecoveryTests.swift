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

  @Test func expiredPermissionCanOnlyBeDeniedAndUnknownSchemasStayReadOnly() throws {
    var image = try protocolFixture("recovery")
    var entry = try protocolFixture("pending")
    entry["data"]?["b4"]?["status"] = .string("expired")
    image["pending"] = .array([entry])
    let current = try recovery(image)
    let now = Date()
    #expect(AgentProtocol.Proposal(current.pending[0], now: now).choices == [.deny])
    #expect(throws: AgentProtocolTransportError.self) {
      try AgentProtocol.response(current, id: UUID(), choices: [.once], now: now)
    }
    let command = try AgentProtocol.response(current, id: UUID(), choices: [.deny], now: now)
    #expect(command.method == .inputRespond)
    #expect(command.params["response"]?["decision"] == .string("deny"))
    #expect(command.params["responses"] == nil)
    entry["data"]?["payload"]?["type"] = .string("future")
    image["pending"] = .array([entry])
    let unknown = try recovery(image)
    #expect(AgentProtocol.Proposal(unknown.pending[0], now: now).choices.isEmpty)
  }
}
