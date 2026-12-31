import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol

@testable import B4Adapter
@testable import Coordinator
@testable import WorkspaceStorage

private actor CatalogPeer: ProtocolCatalogPeer {
  private(set) var reads = 0
  var slow = false
  func delayDiscovery() { slow = true }
  private(set) var schemasRead: [String] = []

  func searchAgents(body: AgentProtocol.Value) async throws -> [AgentProtocol.Agent] {
    reads += 1
    if slow { try await Task.sleep(for: .seconds(60)) }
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
  @Test func b4ChatRequiresTheNegotiatedTransportsAndRecovery() async throws {
    let selected = try await RecoveryPeer().agent(id: "/chat#agent")
    #expect(!ProtocolChat.supports(selected, profile: .b4))
    var row = selected.raw
    row["capabilities"]?["run.b4.protocol"] = .object([
      "v": .integer(1), "openapi": .string("0.1.6"), "cddl": .string("0.0.20"),
      "profile": .string("node-sqlite"), "backgroundRuns": .bool(true),
      "continueAfterDisconnect": .bool(true), "webhooks": .bool(false),
      "transports": .object(["commands": .bool(true), "sse": .bool(true), "websocket": .bool(false)]),
    ])
    row["capabilities"]?["run.b4.recovery"] = .object([
      "v": .integer(1), "threadMetadata": .string("b4"), "historyMetadata": .string("b4"),
      "eventEnvelope": .string("b4"), "replaySeconds": .integer(60), "replayBytes": .integer(1024),
      "resultSecondsAfterTemporaryCleanup": .integer(60), "receiptSecondsAfterSettlement": .integer(60),
    ])
    row["metadata"]?["b4"]?["schemas"]?["recovery"] = .object([:])
    row["metadata"]?["b4"]?["limits"]?["viewer"] = .object(["events": .integer(10), "bytes": .integer(1024)])
    let verified = try JSONDecoder().decode(AgentProtocol.Agent.self, from: JSONEncoder().encode(row))
    #expect(ProtocolChat.supports(verified, profile: .b4))
    row["capabilities"]?["run.b4.protocol"]?["transports"]?["commands"] = .bool(false)
    let runsOnly = try JSONDecoder().decode(AgentProtocol.Agent.self, from: JSONEncoder().encode(row))
    #expect(ProtocolChat.supports(runsOnly, profile: .b4))
    row["capabilities"]?["run.b4.protocol"]?["profile"] = .string("host-reduced")
    row["capabilities"]?["run.b4.protocol"]?["backgroundRuns"] = .bool(false)
    row["capabilities"]?["run.b4.protocol"]?["continueAfterDisconnect"] = .bool(false)
    let reduced = try JSONDecoder().decode(AgentProtocol.Agent.self, from: JSONEncoder().encode(row))
    #expect(!ProtocolChat.supports(reduced, profile: .b4))
  }

  @Test func incompatibleMessageSchemasAndUnnegotiatedPeersAreExcluded() async throws {
    let peer = CatalogPeer()
    let agent = try await peer.agent(id: "chat")
    var malformed = await peer.schemas(agentID: "chat")
    let content: AgentProtocol.Value = .object(["type": .string("integer")])
    malformed["output_schema"]?["properties"]?["messages"]?["items"] = .object([
      "properties": .object(["content": content])
    ])
    #expect(!ProtocolChat.accepts(malformed, for: "chat"))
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
    #expect(accepts(.object(["required": .array([.string("id")])])))
    let number: AgentProtocol.Value = .object(["type": .string("integer")])
    #expect(!accepts(.object(["properties": .object(["id": number])])))
    let closed: AgentProtocol.Value = .object([
      "additionalProperties": .bool(false),
      "properties": .object(["role": .object([:]), "content": .object([:])]),
    ])
    #expect(!accepts(closed))
    let role: AgentProtocol.Value = .object(["const": .string("assistant")])
    #expect(!accepts(.object(["properties": .object(["role": role])])))
    #expect(!accepts(.object(["$ref": .string("https://example.invalid/message")])))
  }
}

enum ProtocolSettingsChecks {
  static func verify(in scope: AccountScope) async throws -> Connection {
    let sessions = scope.sessions
    let peer = CatalogPeer()
    let key = try await sessions.credentialAdd(
      .init(label: "Test", value: "example-only", temporary: true)
    ).reference
    let params = ConnectionCatalog.Params(
      url: "https://EXAMPLE.invalid:443/Path/", peerProfile: .agentProtocol,
      authMode: .header, authHeaderName: "X-Api-Key", authReference: key)
    let managed = ConnectionCatalog.Params(
      serverId: "project", peerProfile: .b4, authMode: .bearer, authReference: key)
    let refusal = await #expect(throws: WorkspaceError.self) {
      try await sessions.connectionCatalog(managed) { _ in peer }
    }
    #expect(refusal?.code == .unsupportedCapability)
    let slow = CatalogPeer()
    await slow.delayDiscovery()
    let anonymous = ConnectionCatalog.Params(
      url: "https://example.invalid", peerProfile: .agentProtocol, authMode: .none)
    let deadline = await #expect(throws: WorkspaceError.self) {
      try await sessions.connectionCatalog(anonymous, timeout: .milliseconds(20)) { _ in slow }
    }
    #expect(deadline?.code == .endpointUnavailable)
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
    return added
  }

  static func verifyAfterSignIn(
    _ added: Connection, in scope: AccountScope, secrets: MemorySecretStore
  ) async throws {
    let sessions = scope.sessions
    let peer = CatalogPeer()
    let key = try #require(added.authReference)
    let current = try await sessions.enrollmentReference(added)
    let freshSeal = try await secrets.readHere(current)
    #expect(freshSeal == nil)
    let edited = try await sessions.editProtocolConnection(
      added, .init(connectionId: added.id, label: "Renamed", authMode: .some(.none))
    ) { _ in peer }
    let replacement = try await sessions.enrollmentReference(edited.connection)
    let verified = try await secrets.readHere(replacement)
    #expect(verified == "protocol-enrolled-v1")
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
