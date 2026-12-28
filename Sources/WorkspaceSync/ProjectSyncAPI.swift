import Foundation
import WorkspaceProtocol

/// Only the Mac's authenticated HTTP client and in-process test doubles opt into this capability.
package protocol ProjectSyncAPI: Sendable {
  func planProject(_ id: UUID, manifest: ProjectManifest) async throws -> ProjectMissing
  func commitProject(_ id: UUID, manifest: ProjectManifest) async throws -> ProjectHead
  func projectStatus(_ id: UUID) async throws -> ProjectHead
  func pauseProject(_ id: UUID, requestID: UUID) async throws -> ProjectHead
}

package struct ProjectManifest: Encodable, Sendable {
  package let requestId: String
  package let baseGeneration: Int
  package let treeSha256: String
  package let files: [LangSmithPack.File]
  package let preview: Bool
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
