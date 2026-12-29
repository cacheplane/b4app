import Foundation

/// The base includes administrative transitions. Only savedGeneration can be downloaded.
public struct ProjectWriter: Codable, Sendable, Equatable {
  public enum State: String, Codable, Sendable { case current, active, released, revoked }
  public let state: State
  public let generation: Int
  public let savedGeneration: Int
  public let treeSha256: String
  public let writerGeneration: Int

  public init(state: State, generation: Int, savedGeneration: Int, treeSha256: String, writerGeneration: Int)
  {
    self.state = state
    self.generation = generation
    self.savedGeneration = savedGeneration
    self.treeSha256 = treeSha256
    self.writerGeneration = writerGeneration
  }
}

public enum ProjectSyncWriter: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let id: UUID
    public init(id: UUID) { self.id = id }
  }
  public typealias Result = ProjectWriter
  public static let method = Method.projectSyncWriter
}

public enum ProjectSyncHandoff: WorkspaceCommand {
  public enum Action: String, Codable, Sendable { case release, claim }
  public struct Params: Codable, Sendable, Equatable {
    public let id: UUID
    public let action: Action
    public let generation: Int
    public let treeSha256: String
    public let project: String?
    public init(id: UUID, action: Action, generation: Int, treeSha256: String, project: String? = nil) {
      self.id = id
      self.action = action
      self.generation = generation
      self.treeSha256 = treeSha256
      self.project = project
    }
  }
  public typealias Result = ProjectWriter
  public static let method = Method.projectSyncHandoff
}
