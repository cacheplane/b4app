import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol

@testable import B4Adapter
@testable import Coordinator
@testable import WorkspaceStorage

private actor CatalogPeer: ProtocolCatalogPeer {
  private(set) var reads = 0
  private(set) var schemasRead: [String] = []

  func searchAgents(body: AgentProtocol.Value) throws -> [AgentProtocol.Agent] {
    reads += 1
    return try ["chat/#agent", "wrong", "disabled", "raw"].map { try agent(id: $0) }
  }

  func agent(id: String) throws -> AgentProtocol.Agent {
    let flags: AgentProtocol.Object = id == "disabled" ? ["ap.io.streaming": .bool(false)] : [:]
    let raw: AgentProtocol.Object = [
      "name": .string("Example"), "agent_id": .string(id), "capabilities": .object(flags),
    ]
    return try JSONDecoder().decode(AgentProtocol.Agent.self, from: JSONEncoder().encode(raw))
  }

  func schemas(agentID: String) -> AgentProtocol.Value {
    schemasRead.append(agentID)
    let messages: AgentProtocol.Value = .object([
      "type": .string("object"),
      "properties": .object(["messages": .object(["type": .string("array")])]),
    ])
    return .object([
      "agent_id": .string(agentID == "wrong" ? "other" : agentID),
      "input_schema": messages, "output_schema": agentID == "raw" ? .object([:]) : messages,
    ])
  }
}

@Suite struct ProtocolChatTests {
  @Test func incompatibleMessageSchemasAndUnnegotiatedPeersAreExcluded() async throws {
    let agent = try await CatalogPeer().agent(id: "chat")
    #expect(ProtocolChat.supports(agent, profile: .agentProtocol))
    #expect(!ProtocolChat.supports(agent, profile: .b4))
    func accepts(_ items: AgentProtocol.Value, maximum: Int64 = 10) -> Bool {
      let list: AgentProtocol.Value = .object([
        "type": .string("array"), "items": items, "maxItems": .integer(maximum),
      ])
      let document: AgentProtocol.Value = .object(["properties": .object(["messages": list])])
      return ProtocolChat.accepts(
        .object(["agent_id": .string("chat"), "input_schema": document, "output_schema": document]),
        for: "chat")
    }
    #expect(accepts(.object(["type": .string("object")])))
    #expect(!accepts(.object([:]), maximum: 0))
    #expect(!accepts(.object(["required": .array([.string("invoice")])])))
    #expect(!accepts(.object(["additionalProperties": .bool(false)])))
    let role: AgentProtocol.Value = .object(["const": .string("assistant")])
    #expect(!accepts(.object(["properties": .object(["role": role])])))
    #expect(!accepts(.object(["$ref": .string("https://example.invalid/message")])))
  }
}

enum ProtocolSettingsChecks {
  static func verify(in scope: AccountScope, secrets: MemorySecretStore) async throws {
    let sessions = scope.sessions
    let peer = CatalogPeer()
    let key = try await sessions.credentialAdd(.init(label: "Test", value: "example-only")).reference
    let params = ConnectionCatalog.Params(
      url: "https://EXAMPLE.invalid:443/Path/", peerProfile: .agentProtocol,
      authMode: .header, authHeaderName: "X-Api-Key", authReference: key)
    let result = try await sessions.connectionCatalog(params) { _ in peer }
    #expect(result.agents.map(\.id) == ["chat/#agent"])
    #expect(await peer.schemasRead == ["chat/#agent", "wrong", "raw"])
    var moved = params
    moved.url = "https://elsewhere.invalid"
    let other = moved
    await #expect(throws: WorkspaceError.self) {
      try await sessions.connectionCatalog(other) { _ in peer }
    }
    #expect(await peer.reads == 1)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.addProtocolConnection(params.add(agentId: "wrong", label: nil)) { _ in peer }
    }
    let added = try await sessions.addProtocolConnection(params.add(agentId: "chat/#agent", label: nil)) {
      _ in peer
    }.connection
    #expect(added.agentId == "chat/#agent" && added.routeKey == nil && added.b4Mode == nil)
    #expect(added.target == "https://example.invalid/Path")
    #expect(added.authReference == key && added.authMode == .header)
    #expect(added.status != .ready)
    await #expect(throws: WorkspaceError.self) { try await sessions.adapter(for: added) }
    let edited = try await sessions.editProtocolConnection(
      added, .init(connectionId: added.id, label: "Renamed", authMode: .some(.none))
    ) { _ in peer }
    #expect(edited.connection.label == "Renamed" && edited.connection.authReference == nil)
    #expect(edited.connection.nativeScope == added.nativeScope && edited.connection.agentId == added.agentId)
    let ref = try #require(SecretRef(rawValue: key))
    let removed = try await secrets.read(ref) == nil
    #expect(removed)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.editProtocolConnection(added, .init(connectionId: added.id, label: "Stale")) {
        _ in peer
      }
    }
    #expect(try scope.database.connection(id: added.id)?.label == "Renamed")
  }
}
