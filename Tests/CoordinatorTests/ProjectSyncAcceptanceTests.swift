import Darwin
import Foundation
import Testing
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

@testable import Coordinator

/// Operator-only fixture. A temporary Hub companion accepts a backup, then the
/// coordinator watcher captures an edited copy for an existing fixture project.
/// No production account, registered Mac session, grant or runtime key is used here.
struct ProjectSyncAcceptanceTests {
  private struct Fixture: Decodable {
    let owner: UUID
    let device: UUID
    let token: String
    let hubUrl: String
  }
  private enum Failure: Error { case invalidInput, transfer, timeout }
  private static let env = ProcessInfo.processInfo.environment
  private static let enabled =
    env["B4_PROJECT_TEST_MODE"] == "local-only" && env["CI"] == nil && env["GITHUB_ACTIONS"] == nil

  private func localFixture(_ path: String) throws -> Fixture {
    let fd = open(DeploymentPack.localPath(path), O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw Failure.invalidInput }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
      info.st_mode & 0o777 == 0o600, info.st_size < 8192,
      let bytes = try file.read(upToCount: 8192),
      let fixture = try? JSONDecoder().decode(Fixture.self, from: bytes),
      fixture.hubUrl.wholeMatch(of: #/http:\/\/127\.0\.0\.1:[0-9]{1,5}/#) != nil
    else { throw Failure.invalidInput }
    return fixture
  }

  @Test(.enabled(if: enabled)) func backupThenPreviewEdit() async throws {
    guard let path = Self.env["B4_PROJECT_TEST_FIXTURE"],
      let source = Self.env["B4_PROJECT_TEST_SOURCE"], let raw = Self.env["B4_PROJECT_TEST_ID"],
      let id = UUID(uuidString: raw)
    else { throw Failure.invalidInput }
    let fixture = try localFixture(path)
    let client = HTTPHubAPI(baseURL: try HubURL.validate(fixture.hubUrl), token: { fixture.token })
    let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let dir = temp.appending(path: "project")
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: temp) }
    let original = try await ProjectSourceRoot(path: source).capture()
    // Copy just eligible bytes. Never mutate the supplied fixture or copy credentials.
    for file in original.files {
      let target = dir.appending(path: file.path)
      try FileManager.default.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      guard let data = original.contents[file.sha256] else { throw Failure.invalidInput }
      try data.write(to: target)
    }
    let root = try ProjectSourceRoot(path: dir.path)
    let agent = dir.appending(path: "src/app/release-notes/index.ts")
    let draft = try String(contentsOf: agent, encoding: .utf8)
    let updated = draft.replacingOccurrences(
      of: "Draft release notes from the changes.", with: "Draft release notes as a bullet list.")
    guard draft != updated, original.files.count == 11, try await root.capture().tree == original.tree else {
      throw Failure.invalidInput
    }

    let account = AccountRow(
      id: "fixture", hubURL: fixture.hubUrl, hubUserId: fixture.owner.uuidString,
      deviceId: fixture.device.uuidString, database: "fixture", displayName: "", orgName: "")
    let journal = ProjectJournal(directory: temp.path, account: account)
    let watcher = ProjectWatcher(
      journal: journal, gate: ScopeGate(), hubURL: fixture.hubUrl,
      client: { client }, approve: { _ in true }, interval: .milliseconds(200))
    do {
      var manifest = ProjectManifest(
        id: UUID(), generation: 0, tree: original.tree, files: original.files, preview: false)
      let missing = try await client.planProject(id, manifest: manifest)
      guard Set(missing.missing) == Set(original.contents.keys) else { throw Failure.transfer }
      manifest.blobs = original.contents
      let backup = try await client.commitProject(id, manifest: manifest)
      guard backup.generation == 1, backup.previewState == "disabled", backup.treeSha256 == original.tree
      else {
        throw Failure.transfer
      }
      // Seed only the ownership link and prior receipt from the external fixture.
      var record = ProjectJournal.Record(id: id, root: root, preview: false, policy: original.policy)
      try record.observe(backup)
      record.phase = .stopped
      try journal.write([id: record])
      try Data(updated.utf8).write(to: agent, options: .atomic)
      let edited = try await root.capture()
      guard edited.tree != original.tree,
        Set(edited.contents.keys).subtracting(original.contents.keys).count == 1
      else {
        throw Failure.invalidInput
      }
      try await watcher.restore()
      let receipt = try await watcher.start(.init(project: dir.path, preview: true))
      guard receipt.id == id else { throw Failure.transfer }
      let deadline = ContinuousClock.now + .seconds(60)
      while true {
        guard let status = try await watcher.status().projects.first, status.phase != .blocked else {
          throw Failure.transfer
        }
        if status.phase == .saved {
          let remote = try await client.projectStatus(id)
          guard status.generation == 2, status.treeSha256 == edited.tree,
            status.previewState == "queued", remote.generation == 2, remote.treeSha256 == edited.tree,
            remote.previewState == "queued"
          else { throw Failure.transfer }
          print(
            "Project acceptance · Generation 1 backed up. Generation 2 queued after one source edit. Hub status matched both fingerprints."
          )
          break
        }
        guard ContinuousClock.now < deadline else { throw Failure.timeout }
        try await Task.sleep(for: .milliseconds(100))
      }
    } catch {
      await watcher.shutdown()
      throw Failure.transfer
    }
    await watcher.shutdown()
  }
}
