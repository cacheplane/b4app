import CryptoKit
import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

/// Outside database backups. A restore cannot start a watcher. The pending ID survives
/// offline and restart without retaining source bytes. Always recapture current contents.
struct ProjectJournal: Sendable {
  struct Pending: Codable, Equatable {
    let requestId: UUID
    let tree: String
    var dispatched = false
  }

  struct Record: Codable, Equatable {
    let id: UUID
    let root: ProjectSourceRoot
    let preview: Bool
    let policy: String
    var resumeBackup: Bool?
    var firstPlanOverQuota: Bool?
    var approvedFiles: [String]?
    var frozenTree: String?
    var previewDeadline: Date?
    var writerGeneration: Int?
    var released: Bool?
    var generation = 0
    var tree: String?
    var previewState: String?
    var pending: Pending?
    // Only hashes and IDs, never cached contents. Any of these dispatched attempts could
    // still win the compare-and-swap against this generation after a network timeout.
    var unresolved: [Pending]?
    var pauseID: UUID?
    var phase: ProjectSyncPhase = .watching
    var message = "Watching for a stable snapshot."

    var receipt: ProjectSyncReceipt {
      ProjectSyncReceipt(
        id: id, project: root.path, preview: preview, phase: phase, generation: generation,
        treeSha256: tree, previewState: previewState, message: message, resumeBackup: resumeBackup)
    }

    mutating func observe(_ head: ProjectHead) throws {
      guard head.generation >= generation, head.generation < Int.max,
        head.treeSha256.wholeMatch(of: /[0-9a-f]{64}/) != nil
      else { throw ProjectWatcher.conflict }
      generation = head.generation
      tree = head.treeSha256 == LangSmithDeployment.digest([]) ? nil : head.treeSha256
      previewState = ProjectJournal.previewStates.contains(head.previewState) ? head.previewState : "unknown"
    }
  }

  static let previewStates: Set<String> = [
    "disabled", "queued", "building", "submitting", "unconfirmed", "failed", "ready", "superseded",
    "removing", "removed",
  ]

  private let file: URL
  static let problem = WorkspaceError(.internalError, "Cannot access the local project sync journal.")

  init(directory: String, account: AccountRow) {
    var key = SHA256()
    // A fresh sign-in on this Mac may have the same device and user IDs. A new
    // credential reference must never inherit a prior session's upload permission.
    for field in [account.id, account.hubURL, account.hubUserId, account.deviceId, account.tokenRef ?? ""] {
      key.update(data: Data(field.utf8))
      key.update(data: Data([0]))
    }
    let name = key.finalize().map { String(format: "%02x", $0) }.joined()
    file = URL(filePath: directory).appending(path: "project-sync/\(name).json")
  }

  var directory: String {
    DeploymentPack.localPath(file.deletingLastPathComponent().resolvingSymlinksInPath().path)
  }

  func validateLocation(_ root: ProjectSourceRoot) throws {
    guard !root.overlaps(directory) else {
      throw WorkspaceError(.protocolInvalid, "Select a project outside the Mac sync journal.")
    }
  }

  func read() throws -> [UUID: Record] {
    do {
      if !FileManager.default.fileExists(atPath: file.path) { return [:] }
      let rows = try JSONCoding.decoder.decode([Record].self, from: Data(contentsOf: file))
      var result: [UUID: Record] = [:]
      for row in rows {
        try validateLocation(row.root)
        guard row.generation >= 0, row.generation < Int.max, result.updateValue(row, forKey: row.id) == nil
        else { throw Self.problem }
      }
      return result
    } catch { throw Self.problem }
  }

  func write(_ records: [UUID: Record]) throws {
    do {
      try PrivateFiles.ensurePrivateDirectory(file.deletingLastPathComponent().path)
      let rows = records.values.sorted { $0.id.uuidString < $1.id.uuidString }
      try JSONCoding.encoder.encode(rows).write(to: file, options: .atomic)
      try PrivateFiles.restrictFile(file.path)
    } catch { throw Self.problem }
  }

  func remove() { try? FileManager.default.removeItem(at: file) }
}
