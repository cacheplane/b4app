import Foundation

/// Local commands only. No code, source bytes, credentials or upload URLs cross the socket.
public enum ProjectSyncStart: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let project: String
    public let preview: Bool
    /// Explicit opt-in for an already saved, reviewed hosted beta project.
    public let consentProjectID: UUID?
    public let reviewedTreeSha256: String?
    public let previewPolicy: ProjectPreviewPolicy?
    public init(
      project: String, preview: Bool = false, consentProjectID: UUID? = nil,
      reviewedTreeSha256: String? = nil, previewPolicy: ProjectPreviewPolicy? = nil
    ) {
      self.project = project
      self.preview = preview
      self.consentProjectID = consentProjectID
      self.reviewedTreeSha256 = reviewedTreeSha256
      self.previewPolicy = previewPolicy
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

public enum ProjectSyncDisablePreviews: WorkspaceCommand {
  public typealias Params = ProjectSyncStop.Params
  public typealias Result = ProjectSyncReceipt
  public static let method = Method.projectSyncDisablePreviews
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
  public let resumeBackup: Bool?

  public init(
    id: UUID, project: String, preview: Bool, phase: ProjectSyncPhase, generation: Int,
    treeSha256: String?, previewState: String?, message: String, resumeBackup: Bool? = nil
  ) {
    self.id = id
    self.project = project
    self.preview = preview
    self.phase = phase
    self.generation = generation
    self.treeSha256 = treeSha256
    self.previewState = previewState
    self.message = message
    self.resumeBackup = resumeBackup
  }
}

public struct ProjectSyncListing: Codable, Sendable, Equatable {
  public let projects: [ProjectSyncReceipt]
  public init(projects: [ProjectSyncReceipt]) { self.projects = projects }
}

/// The Hub account authorizes this read, including from a Mac with no local watcher.
public enum ProjectSyncHistory: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let id: UUID
    public let before: Int?
    public init(id: UUID, before: Int? = nil) {
      self.id = id
      self.before = before
    }
  }
  public typealias Result = ProjectHistoryPage
  public static let method = Method.projectSyncHistory
}

public struct ProjectHistoryPage: Codable, Sendable, Equatable {
  public let revisions: [ProjectRevisionSummary]
  /// Exclusive generation cursor for the next page of older revisions.
  public let nextBefore: Int?
  public init(revisions: [ProjectRevisionSummary], nextBefore: Int?) {
    self.revisions = revisions
    self.nextBefore = nextBefore
  }
}

public struct ProjectRevisionSummary: Codable, Sendable, Equatable {
  public let generation: Int
  public let treeSha256: String
  public let createdAt: String
  public let fileCount: Int
  public let byteCount: Int
  public let previewState: String

  public init(
    generation: Int, treeSha256: String, createdAt: String, fileCount: Int, byteCount: Int,
    previewState: String
  ) {
    self.generation = generation
    self.treeSha256 = treeSha256
    self.createdAt = createdAt
    self.fileCount = fileCount
    self.byteCount = byteCount
    self.previewState = previewState
  }
}

/// Restore only the selected immutable source tree after local approval. Never starts a watcher.
public enum ProjectSyncRestore: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let id: UUID
    public let generation: Int
    public let treeSha256: String
    public let destination: String
    public init(id: UUID, generation: Int, treeSha256: String, destination: String) {
      self.id = id
      self.generation = generation
      self.treeSha256 = treeSha256
      self.destination = destination
    }
  }
  public typealias Result = ProjectRestoreReceipt
  public static let method = Method.projectSyncRestore
}

public struct ProjectRestoreReceipt: Codable, Sendable, Equatable {
  public let id: UUID
  public let generation: Int
  public let treeSha256: String
  public let destination: String
  public let fileCount: Int
  public let byteCount: Int
  public init(
    id: UUID, generation: Int, treeSha256: String, destination: String, fileCount: Int, byteCount: Int
  ) {
    self.id = id
    self.generation = generation
    self.treeSha256 = treeSha256
    self.destination = destination
    self.fileCount = fileCount
    self.byteCount = byteCount
  }
}

/// Owner-scoped list of projects with saved source, independent of this Mac's journal.
public enum ProjectSyncBackups: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let after: UUID?
    public init(after: UUID? = nil) { self.after = after }
  }
  public typealias Result = ProjectBackupPage
  public static let method = Method.projectSyncBackups
}

public struct ProjectBackupPage: Codable, Sendable, Equatable {
  public let backups: [ProjectBackupSummary]
  public let nextAfter: UUID?
  public init(backups: [ProjectBackupSummary], nextAfter: UUID?) {
    self.backups = backups
    self.nextAfter = nextAfter
  }
}

public struct ProjectBackupSummary: Codable, Sendable, Equatable, Identifiable {
  public let id: UUID
  public let latest: ProjectRevisionSummary
  public init(id: UUID, latest: ProjectRevisionSummary) {
    self.id = id
    self.latest = latest
  }
}
