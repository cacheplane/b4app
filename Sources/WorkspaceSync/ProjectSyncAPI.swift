import Foundation
import WorkspaceProtocol

/// Only the Mac's authenticated HTTP client and in-process test doubles opt into this capability.
package protocol ProjectSyncAPI: Sendable {
  func consentProject(_ id: UUID, tree: String) async throws
  func projectWriter(_ id: UUID) async throws -> ProjectWriter
  func handoffProject(
    _ id: UUID, action: ProjectSyncHandoff.Action, request: ProjectTransfer
  ) async throws -> ProjectHead
  func pauseProject(_ id: UUID, requestID: UUID, writerGeneration: Int) async throws -> ProjectHead
  func planProject(_ id: UUID, manifest: ProjectManifest) async throws -> ProjectMissing
  func commitProject(_ id: UUID, manifest: ProjectManifest) async throws -> ProjectHead
  func projectStatus(_ id: UUID) async throws -> ProjectHead
  func projectBackups(after: UUID?) async throws -> ProjectBackupPage
  func projectHistory(_ id: UUID, before: Int?) async throws -> ProjectHistoryPage
  func projectRevision(_ id: UUID, generation: Int) async throws -> ProjectRevision
  func pauseProject(_ id: UUID, requestID: UUID) async throws -> ProjectHead
}

// The write-only pilot and older test clients have no read capability.
package struct ProjectTransfer: Encodable, Sendable {
  package let requestId: UUID
  package let baseGeneration: Int
  package let treeSha256: String
  package init(requestId: UUID, baseGeneration: Int, treeSha256: String) {
    self.requestId = requestId
    self.baseGeneration = baseGeneration
    self.treeSha256 = treeSha256
  }
}

extension ProjectSyncAPI {
  package func consentProject(_ id: UUID, tree: String) async throws {
    throw WorkspaceError(.unsupportedCapability, "This Hub does not offer private beta previews.")
  }
  package func projectWriter(_ id: UUID) async throws -> ProjectWriter { throw Self.unsupportedTransfer }
  package func handoffProject(
    _ id: UUID, action: ProjectSyncHandoff.Action, request: ProjectTransfer
  ) async throws -> ProjectHead { throw Self.unsupportedTransfer }
  package func pauseProject(_ id: UUID, requestID: UUID, writerGeneration: Int) async throws -> ProjectHead {
    guard writerGeneration == 0 else { throw Self.unsupportedTransfer }
    return try await pauseProject(id, requestID: requestID)
  }
  private static var unsupportedTransfer: WorkspaceError {
    .init(.unsupportedCapability, "Update the Hub for writer transfer.")
  }

  package func projectBackups(after: UUID?) async throws -> ProjectBackupPage {
    throw WorkspaceError(.unsupportedCapability, "Project backups are unavailable.")
  }

  package func projectHistory(_ id: UUID, before: Int?) async throws -> ProjectHistoryPage {
    throw WorkspaceError(.unsupportedCapability, "Project history is unavailable.")
  }

  package func projectRevision(_ id: UUID, generation: Int) async throws -> ProjectRevision {
    throw WorkspaceError(.unsupportedCapability, "Project restore is unavailable.")
  }
}

/// Local to the authenticated Mac transport. Never forward file contents in a command response.
package struct ProjectRevision: Decodable, Sendable {
  package let generation: Int
  package let treeSha256: String
  package let files: [LangSmithPack.File]
  package let blobs: [String: Data]

  package init(generation: Int, treeSha256: String, files: [LangSmithPack.File], blobs: [String: Data]) {
    self.generation = generation
    self.treeSha256 = treeSha256
    self.files = files
    self.blobs = blobs
  }
}

package struct ProjectManifest: Encodable, Sendable {
  package let requestId: String
  package let baseGeneration: Int
  package let treeSha256: String
  package let files: [LangSmithPack.File]
  package let preview: Bool
  package var writerGeneration: Int?
  package var blobs: [String: Data]?

  package init(id: UUID, generation: Int, tree: String, files: [LangSmithPack.File], preview: Bool) {
    requestId = id.uuidString.lowercased()
    baseGeneration = generation
    treeSha256 = tree
    self.files = files
    self.preview = preview
  }
}

package struct ProjectMissing: Decodable, Sendable {
  package let missing: [String]
  package init(missing: [String]) { self.missing = missing }
}

package struct ProjectHead: Decodable, Sendable {
  package let generation: Int
  package let treeSha256: String
  package let previewState: String

  package init(generation: Int, treeSha256: String, previewState: String) {
    self.generation = generation
    self.treeSha256 = treeSha256
    self.previewState = previewState
  }
}
