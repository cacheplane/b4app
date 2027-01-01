import Foundation
import WorkspaceProtocol

/// Only the Mac's authenticated HTTP client and in-process test doubles opt into this capability.
package protocol ProjectSyncAPI: Sendable {
  func projectUsage() async throws -> ProjectUsageSummary
  func projectOffer(_ id: UUID) async throws -> ProjectPreviewOffer
  func consentProject(_ id: UUID, offer: ProjectPreviewOffer) async throws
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
  package func projectUsage() async throws -> ProjectUsageSummary {
    throw WorkspaceError(.unsupportedCapability, "This Hub does not report project usage.")
  }
  package func projectOffer(_ id: UUID) async throws -> ProjectPreviewOffer {
    throw WorkspaceError(.unsupportedCapability, "This Hub does not offer project reviews.")
  }
  package func consentProject(_ id: UUID, offer: ProjectPreviewOffer) async throws {
    throw WorkspaceError(.unsupportedCapability, "This Hub does not accept project approvals.")
  }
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

package struct ProjectPreviewOffer: Decodable, Sendable, Equatable {
  package let grantId: UUID
  package let treeSha256: String
  package let terms: String
  package let expiresAt: String
  package let maxSubmissions: Int
  package let editable: [String]

  package var deadline: Date? {
    guard
      expiresAt.wholeMatch(
        of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?(?:Z|\+00:00)/#) != nil
    else { return nil }
    return try? Date(
      expiresAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: expiresAt.contains(".")))
  }

  package func policy(for id: UUID, at now: Date) throws -> ProjectPreviewPolicy {
    guard grantId != id, terms == ProjectPreviewPolicy.projectTerms,
      treeSha256.wholeMatch(of: /[0-9a-f]{64}/) != nil, (1...2).contains(maxSubmissions),
      let deadline, deadline > now, deadline.timeIntervalSince(now) <= 45 * 60,
      (1...32).contains(editable.count), editable == Set(editable).sorted(),
      editable.allSatisfy({
        $0.utf8.count <= 1024
          && $0.wholeMatch(
            of: #/src/app/(?:(?:[a-zA-Z0-9_-]+|\([a-zA-Z0-9_ -]+\))/)*index\.ts/#) != nil
      })
    else { throw WorkspaceError(.unsupportedCapability, "Review a current project offer on the beta Hub.") }
    return .init(
      treeSha256: treeSha256, editable: editable, maxSubmissions: maxSubmissions,
      maxCents: 15 * maxSubmissions, grantID: grantId, expiresAt: expiresAt)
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
