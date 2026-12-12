import Foundation

/// Discovery runs only on the owning Mac. No schema, private authority or raw peer metadata is
/// returned to the picker. The server and agent identities are revalidated on save.
public enum ConnectionCatalog: WorkspaceCommand {
  public static let method = Method.connectionCatalog

  public struct Params: Codable, Sendable, Equatable {
    public var url: String?
    public var serverId: String?
    public var peerProfile: ProtocolPeerProfile
    public var authMode: ConnectionAuthMode
    public var authHeaderName: String?
    public var authReference: String?

    public init(
      url: String? = nil, serverId: String? = nil, peerProfile: ProtocolPeerProfile,
      authMode: ConnectionAuthMode, authHeaderName: String? = nil, authReference: String? = nil
    ) {
      self.url = url
      self.serverId = serverId
      self.peerProfile = peerProfile
      self.authMode = authMode
      self.authHeaderName = authHeaderName
      self.authReference = authReference
    }

    public func add(agentId: String, label: String?) -> ConnectionAdd.Params {
      ConnectionAdd.Params(
        kind: .agentProtocol, label: label, url: url, authReference: authReference, serverId: serverId,
        peerProfile: peerProfile, agentId: agentId, authMode: authMode, authHeaderName: authHeaderName)
    }
  }

  public struct Entry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public init(id: String, name: String) {
      self.id = id
      self.name = name
    }
  }

  public struct Result: Codable, Sendable, Equatable {
    public let agents: [Entry]
    public init(agents: [Entry]) { self.agents = agents }
  }
}
