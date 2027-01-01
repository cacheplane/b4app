import Foundation
import Testing
import WorkspaceProtocol

@testable import B4Adapter

@Suite struct B4TranslatorTests {
  @Test func onlyCompletePublicTextIsRenderable() throws {
    let text: AgentProtocol.Object = ["type": .string("text"), "text": .string("visible")]
    let reasoning: AgentProtocol.Object = ["type": .string("reasoning"), "text": .string("private")]
    #expect(AgentProtocol.Message.Content.text("plain").publicText == "plain")
    #expect(AgentProtocol.Message.Content.blocks([text, text]).publicText == "visiblevisible")
    #expect(AgentProtocol.Message.Content.blocks([]).publicText == nil)
    #expect(AgentProtocol.Message.Content.blocks([["type": .string("text")]]).publicText == nil)
    let mixed = AgentProtocol.Message.Content.blocks([text, reasoning])
    let wire = try JSONEncoder().encode(mixed)
    let decoded = try JSONDecoder().decode(AgentProtocol.Message.Content.self, from: wire)
    #expect(decoded == mixed)
    #expect(decoded.publicText == nil)
  }

  @Test func emptyThinkingEnvelopeDoesNotHideTheRecoveredAnswer() throws {
    let envelope: AgentProtocol.Object = [
      "index": .integer(0), "type": .string("thinking"), "thinking": .string(""),
      "signature": .string("private-signature"),
    ]
    let answer: AgentProtocol.Object = [
      "index": .integer(1), "type": .string("text"), "text": .string("recovered"),
    ]
    let message = AgentProtocol.Message.Content.blocks([envelope, answer])
    let decoded = try JSONDecoder().decode(
      AgentProtocol.Message.Content.self, from: JSONEncoder().encode(message))
    #expect(decoded == message)
    #expect(decoded.publicText == "recovered")
    #expect(AgentProtocol.Message.Content.blocks([envelope]).publicText == nil)
    var privateBlock = envelope
    privateBlock["thinking"] = .string("private")
    #expect(AgentProtocol.Message.Content.blocks([privateBlock, answer]).publicText == nil)
    var unsigned = envelope
    unsigned["signature"] = nil
    #expect(AgentProtocol.Message.Content.blocks([unsigned, answer]).publicText == nil)
    let tool: AgentProtocol.Object = ["type": .string("tool_use")]
    #expect(AgentProtocol.Message.Content.blocks([envelope, answer, tool]).publicText == nil)
  }

  @Test func checkpointForkHasItsOwnRootAndOneEffectAcrossExactRetry() async throws {
    try await ProtocolFixture.withFixture(.negotiatedB4V1) { fixture in
      try await fixture.run { client in
        let id = UUID()
        _ = try await client.createThread(.init(threadID: id))
        let generation = try await client.recovery(id).generation.rawValue
        let source = try await client.submit(
          .init(
            id: UUID(), thread: id, generation: generation, agent: "/chat#agent",
            action: .start(message: UUID(), text: "source")))
        let image = try await client.recovery(id)
        let checkpoint = try #require(image.checkpoint?.checkpointID.rawValue)
        let fork = try AgentProtocol.Outgoing(
          id: UUID(), thread: id, generation: generation, agent: "/chat#agent",
          action: .fork(checkpoint: checkpoint))
        let ack = try await client.submit(fork)
        #expect(ack.destination != id && ack.run != source.run)
        #expect(ack.root == ack.run)
        let retry = try await client.submit(fork)
        #expect(retry.receipt?.replayed == true && retry.run == ack.run)
        let matches = try await client.lookupOperation(fork.lookup)
        #expect(try fork.reconcile(matches)?.destination == ack.destination)
        #expect(try await client.recovery(id).turn?.turnID.rawValue == source.run)
        #expect(try await client.recovery(ack.destination).turn?.turnID.rawValue == ack.run)
        let ledger = try fixture.ledger()
        #expect(ledger.requests.compactMap(\.command) == ["run.start", "state.fork", "state.fork"])
        #expect(ledger.effects["state.fork"] == 1)
      }
    }
  }
}
