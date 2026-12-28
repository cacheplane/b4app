import Foundation

/// Local commands only. No code, source bytes, credentials or upload URLs cross the socket.
public enum ProjectSyncStart: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let project: String
    public let preview: Bool
    public init(project: String, preview: Bool = false) {
      self.project = project
      self.preview = preview
    }
  }
  public typealias Result = ProjectSyncReceipt
  public static let method = Method.projectSyncStart
}

public enum ProjectSyncStatus: WorkspaceCommand {
  public typealias Params = EmptyParams
  public typealias Result = ProjectSyncListing
  public static let method = Method.projectSyncStatus
}

public enum ProjectSyncStop: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let id: UUID
    public init(id: UUID) { self.id = id }
  }
  public typealias Result = ProjectSyncReceipt
  public static let method = Method.projectSyncStop
}

public enum ProjectSyncPhase: String, Codable, Sendable {
  case watching, pending, saved, blocked, stopping, stopped
}

public struct ProjectSyncReceipt: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let project: String
  public let preview: Bool
  public let phase: ProjectSyncPhase
  public let generation: Int
  public let treeSha256: String?
  /// Last observed preview state. A source commit alone cannot establish readiness.
  public let previewState: String?
  public let message: String

  public init(
    id: UUID, project: String, preview: Bool, phase: ProjectSyncPhase, generation: Int,
    treeSha256: String?, previewState: String?, message: String
  ) {
    self.id = id
    self.project = project
    self.preview = preview
    self.phase = phase
    self.generation = generation
    self.treeSha256 = treeSha256
    self.previewState = previewState
    self.message = message
  }
}

public struct ProjectSyncListing: Codable, Sendable, Equatable {
  public let projects: [ProjectSyncReceipt]
  public init(projects: [ProjectSyncReceipt]) { self.projects = projects }
}
