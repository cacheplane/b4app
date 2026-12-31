import Foundation

/// Local library discovery never starts a watcher or reads a remote project.
public enum ProjectLibraryList: WorkspaceCommand {
  public typealias Params = EmptyParams
  public typealias Result = ProjectLibraryListing
  public static let method = Method.projectLibraryList
}

public enum ProjectLibraryCreate: WorkspaceCommand {
  public typealias Params = EmptyParams
  public typealias Result = ProjectLibraryListing
  public static let method = Method.projectLibraryCreate
}

public struct ProjectCandidate: Codable, Equatable, Identifiable, Sendable {
  public let project: String
  public var id: String { project }
  public init(project: String) { self.project = project }
}

public struct ProjectLibraryListing: Codable, Equatable, Sendable {
  public let folder: String
  public let exists: Bool
  public let projects: [ProjectCandidate]
  public let truncated: Bool
  public init(folder: String, exists: Bool, projects: [ProjectCandidate], truncated: Bool = false) {
    self.folder = folder
    self.exists = exists
    self.projects = projects
    self.truncated = truncated
  }
}

public enum ProjectInspect: WorkspaceCommand {
  public struct Params: Codable, Equatable, Sendable {
    public let project: String
    public let savedID: UUID?
    public init(project: String, savedID: UUID? = nil) {
      self.project = project
      self.savedID = savedID
    }
  }
  public typealias Result = ProjectInspection
  public static let method = Method.projectInspect
}

public struct ProjectInspection: Codable, Sendable, Equatable {
  public let project: String
  public let treeSha256: String?
  public let fileCount: Int
  public let byteCount: Int
  public let agents: [String]
  public let tools: [String]
  public let dependencies: [String]
  public let edits: [String]
  public let issues: [String]
  public let canSync: Bool
  public var canPreview: Bool { canSync && issues.isEmpty && !edits.isEmpty }
  public let previewPolicy: ProjectPreviewPolicy?

  public init(
    project: String, treeSha256: String? = nil, fileCount: Int = 0, byteCount: Int = 0,
    agents: [String] = [], tools: [String] = [], dependencies: [String] = [],
    edits: [String] = [], issues: [String] = [],
    canSync: Bool = false, previewPolicy: ProjectPreviewPolicy? = nil
  ) {
    self.project = project
    self.treeSha256 = treeSha256
    self.fileCount = fileCount
    self.byteCount = byteCount
    self.agents = agents
    self.tools = tools
    self.dependencies = dependencies
    self.edits = edits
    self.issues = issues
    self.canSync = canSync
    self.previewPolicy = previewPolicy
  }
}

/// Reconstructed from the Mac's captured files and a short-lived project-specific Hub offer.
public struct ProjectPreviewPolicy: Codable, Sendable, Equatable {
  public static let starterTree = "b48f73e0e181bcc2ec4961b79753b50c2ca4a7d25b40cd7a16068f5fe23e74b4"
  public static let projectTerms = "b4run-us-project-v2"
  public let terms: String
  public let treeSha256: String
  public let editable: [String]
  public let maxSubmissions: Int
  public let maxCents: Int
  public let maxMinutes: Int
  public let windowMinutes: Int
  public let grantID: UUID
  public let expiresAt: String

  public init(
    terms: String = Self.projectTerms, treeSha256: String, editable: [String],
    maxSubmissions: Int, maxCents: Int, maxMinutes: Int = 30, windowMinutes: Int = 45,
    grantID: UUID, expiresAt: String
  ) {
    self.terms = terms
    self.treeSha256 = treeSha256
    self.editable = editable
    self.maxSubmissions = maxSubmissions
    self.maxCents = maxCents
    self.maxMinutes = maxMinutes
    self.windowMinutes = windowMinutes
    self.grantID = grantID
    self.expiresAt = expiresAt
  }
}

public enum ProjectUsage: WorkspaceCommand {
  public typealias Params = EmptyParams
  public typealias Result = ProjectUsageSummary
  public static let method = Method.projectUsage
}

/// An absent limit means the account has none.
public struct ProjectUsageSummary: Codable, Sendable, Equatable {
  public let projectCount: Int
  public let projectLimit: Int?
  public let storedBytes: Int
  public let storageLimitBytes: Int?
  public let queuedJobs: Int
  public let inFlightJobs: Int
  public let cleanupPending: Int

  public init(
    projectCount: Int, projectLimit: Int?, storedBytes: Int, storageLimitBytes: Int?,
    queuedJobs: Int, inFlightJobs: Int, cleanupPending: Int
  ) {
    self.projectCount = projectCount
    self.projectLimit = projectLimit
    self.storedBytes = storedBytes
    self.storageLimitBytes = storageLimitBytes
    self.queuedJobs = queuedJobs
    self.inFlightJobs = inFlightJobs
    self.cleanupPending = cleanupPending
  }
}
