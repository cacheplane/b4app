import B4Adapter
import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

/// A catalog reader deliberately has no thread, execution, or process methods.
protocol ProtocolCatalogPeer: Sendable {
  func searchAgents(body: AgentProtocol.Value) async throws -> [AgentProtocol.Agent]
  func agent(id: String) async throws -> AgentProtocol.Agent
  func schemas(agentID: String) async throws -> AgentProtocol.Value
}

extension AgentProtocolClient: ProtocolCatalogPeer {}

typealias CatalogTransport = @Sendable (AgentProtocolClient) -> any ProtocolCatalogPeer

extension SessionService {
  static var settingsRefusal: WorkspaceError {
    WorkspaceError(.protocolInvalid, "Check the server, profile and authentication settings on this Mac.")
  }

  func connectionCatalog(
    _ params: ConnectionCatalog.Params, timeout: Duration = .seconds(45),
    transport: @escaping CatalogTransport = { $0 }
  ) async throws -> ConnectionCatalog.Result {
    let admission = try captureProjectionAdmission()
    let catalog = try await readCatalog(
      params, selected: nil, admission: admission, transport: transport, timeout: timeout)
    return ConnectionCatalog.Result(agents: catalog.agents)
  }

  /// Re-read the selected resource and schema on save. A prior picker result grants no authority.
  func readCatalog(
    _ params: ConnectionCatalog.Params, selected: String?, admission: ProtocolProjectionAdmission,
    transport: @escaping CatalogTransport, expectedTarget: String? = nil, timeout: Duration = .seconds(45)
  ) async throws -> (target: URL, agents: [ConnectionCatalog.Entry]) {
    // Bound the entire authenticated walk, including all pages and schemas. The UI waits 60s.
    let result = await Bounded.run(within: timeout) {
      try await self.loadCatalog(
        params, selected: selected, admission: admission, transport: transport,
        expectedTarget: expectedTarget)
    }
    guard let result, !Task.isCancelled, !closing else {
      throw WorkspaceError(.endpointUnavailable, "The agent catalog took too long to respond.")
    }
    return try result.get()
  }

  private func loadCatalog(
    _ params: ConnectionCatalog.Params, selected: String?, admission: ProtocolProjectionAdmission,
    transport: CatalogTransport, expectedTarget: String?
  ) async throws -> (target: URL, agents: [ConnectionCatalog.Entry]) {
    // A dev supervisor can outlive its HTTP worker. PID and launch arguments establish
    // process ownership, but cannot authenticate a replacement listener on a loopback port.
    if params.serverId != nil && params.authMode != .none {
      throw WorkspaceError(.unsupportedCapability, "Managed projects require explicit None authentication.")
    }
    let auth: AgentProtocolClient.Authentication
    let ref = params.authReference.flatMap(SecretRef.init(rawValue:))
    switch (params.authMode, params.authHeaderName, ref) {
    case (.none, nil, nil) where params.authReference == nil: auth = .none
    case (.bearer, nil, .some(let ref)): auth = .bearer(ref)
    case (.header, .some(let name), .some(let ref)):
      do { try AgentProtocolClient.validateHeaderName(name) } catch { throw Self.settingsRefusal }
      auth = .header(name: name, reference: ref)
    default: throw Self.settingsRefusal
    }
    try db.checkProtocolSettings(admission)
    let target: URL
    do {
      if let id = params.serverId {
        guard params.peerProfile == .b4, params.url == nil, let servers = context.servers else {
          throw Self.settingsRefusal
        }
        target = try AgentProtocolClient.normalize(await servers.catalogTarget(id: id))
      } else {
        target = try AgentProtocolClient.normalize(params.url ?? "")
      }
    } catch { throw Self.settingsRefusal }
    try db.checkProtocolSettings(admission)
    guard !closing, !Task.isCancelled else { throw Self.settingsRefusal }
    if let expectedTarget, !target.absoluteString.utf8.elementsEqual(expectedTarget.utf8) {
      throw Self.settingsRefusal
    }
    // A caller cannot supply another profile's or the account's reference. Pin a newly issued
    // reference to the first exact destination and scheme before any read of the credential.
    if let ref {
      let binding = try JSONEncoder().encode([
        target.absoluteString, params.peerProfile.rawValue, params.serverId, params.authMode.rawValue,
        params.authHeaderName,
      ])
      guard let prior = protocolCredentials[ref], prior.isEmpty || prior == binding,
        protocolCredentialsInUse.insert(ref).inserted
      else { throw Self.settingsRefusal }
      protocolCredentials[ref] = binding
    }
    defer { if let ref { releaseCredential(ref) } }
    let database = db
    let servers = context.servers
    let secrets = context.secretStore
    do {
      let secret: String?
      if let ref {
        guard let value = try await secrets.readHere(ref), !value.isEmpty,
          !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw Self.settingsRefusal }
        secret = value
      } else {
        secret = nil
      }
      try database.checkProtocolSettings(admission)
      let client = try AgentProtocolClient(
        baseURL: target.absoluteString, authentication: auth,
        decodingPolicy: params.peerProfile == .b4 ? .negotiatedB4V1 : .generic,
        resolveSecret: { requested in
          try database.checkProtocolSettings(admission)
          guard !Task.isCancelled, requested == ref else { throw Self.settingsRefusal }
          return secret
        })
      let peer = transport(client)
      var agents: [ConnectionCatalog.Entry] = []
      var seen = Set<Data>()
      repeat {
        try database.checkProtocolSettings(admission)
        guard !closing, !Task.isCancelled else { throw Self.settingsRefusal }
        if let id = params.serverId {
          guard let servers, try AgentProtocolClient.normalize(await servers.catalogTarget(id: id)) == target
          else { throw Self.settingsRefusal }
        }
        let page: [AgentProtocol.Agent]
        if let selected {
          let agent = try await peer.agent(id: selected)
          guard agent.agentID.utf8.elementsEqual(selected.utf8) else { throw Self.settingsRefusal }
          page = [agent]
        } else {
          page = try await peer.searchAgents(
            body: .object(["limit": .integer(10), "offset": .integer(Int64(seen.count))]))
        }
        guard page.count <= 10, seen.count + page.count <= 200 else {
          throw WorkspaceError(.unsupportedCapability, "The server returned too many agents to inspect.")
        }
        for agent in page {
          guard seen.insert(Data(agent.agentID.utf8)).inserted else { throw Self.settingsRefusal }
          if let secret, agent.name.contains(secret) || agent.agentID.contains(secret) {
            throw Self.settingsRefusal
          }
          guard ProtocolChat.supports(agent, profile: params.peerProfile) else { continue }
          if let id = params.serverId {
            guard let servers,
              try AgentProtocolClient.normalize(await servers.catalogTarget(id: id)) == target
            else { throw Self.settingsRefusal }
          }
          try database.checkProtocolSettings(admission)
          guard !closing, !Task.isCancelled else { throw Self.settingsRefusal }
          let schema = try await peer.schemas(agentID: agent.agentID)
          if ProtocolChat.accepts(schema, for: agent.agentID) {
            agents.append(.init(id: agent.agentID, name: agent.name))
          }
        }
        if selected != nil || page.count < 10 { break }
      } while true
      if let id = params.serverId {
        guard let servers = context.servers,
          try AgentProtocolClient.normalize(await servers.catalogTarget(id: id)) == target
        else { throw Self.settingsRefusal }
      }
      try database.checkProtocolSettings(admission)
      guard !closing, !Task.isCancelled else { throw Self.settingsRefusal }
      if selected != nil && agents.isEmpty {
        throw WorkspaceError(.unsupportedCapability, "Choose a chat agent with message input and output.")
      }
      return (target, agents)
    } catch let error as WorkspaceError {
      throw error
    } catch {
      throw WorkspaceError(.endpointUnavailable, "Could not verify the catalog. Check access and retry.")
    }
  }
}
