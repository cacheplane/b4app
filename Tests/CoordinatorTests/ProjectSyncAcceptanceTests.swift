import Darwin
import Foundation
import Testing
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

@testable import Coordinator

/// Operator-only fixture. A temporary Hub companion (local or through SSM) accepts a backup, then the
/// coordinator watcher captures an edited copy for an existing fixture project.
/// No production account, registered Mac session, grant or runtime key is used here.
struct ProjectSyncAcceptanceTests {
  private struct Fixture: Decodable {
    let owner: UUID
    let device: UUID
    let token: String
    let readerDevice: UUID
    let readerToken: String
    let hubUrl: String
  }
  private enum Failure: Error { case invalidInput, transfer, timeout }
  private static let env = ProcessInfo.processInfo.environment
  private static let enabled =
    (env["B4_PROJECT_TEST_MODE"] == "local-only" || env["B4_PROJECT_TEST_MODE"] == "isolated-ssm")
    && env["CI"] == nil && env["GITHUB_ACTIONS"] == nil

  /// A hosted worker can claim this exact revision while the second identity restores it.
  /// The original Mac must still have a queued receipt and the head must not change.
  private func expectedHead(_ state: String) -> Bool {
    if state == "queued" { return true }
    return Self.env["B4_PROJECT_TEST_MODE"] == "isolated-ssm"
      && ["building", "submitting", "unconfirmed", "ready"].contains(state)
  }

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
    let hosted = Self.env["B4_PROJECT_TEST_MODE"] == "isolated-ssm"
    guard hosted == (fixture.hubUrl == HubURL.hostedBeta.absoluteString) else { throw Failure.invalidInput }
    return fixture
  }

  @Test(.enabled(if: enabled && env["B4_PROJECT_TRANSFER_TEST"] == "after-cleanup"))
  func transferAfterRemoval() async throws {
    guard let path = Self.env["B4_PROJECT_TEST_FIXTURE"], let raw = Self.env["B4_PROJECT_TEST_ID"],
      let id = UUID(uuidString: raw)
    else { throw Failure.invalidInput }
    let fixture = try localFixture(path)
    let url = try HubURL.validate(fixture.hubUrl)
    let source = HTTPHubAPI(baseURL: url, token: { fixture.token })
    let destination = HTTPHubAPI(baseURL: url, token: { fixture.readerToken })
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    func session(_ device: UUID, _ client: HTTPHubAPI) -> ProjectWatcher {
      let account = AccountRow(
        id: device.uuidString, hubURL: fixture.hubUrl, hubUserId: fixture.owner.uuidString,
        deviceId: device.uuidString, database: "fixture", displayName: "", orgName: "")
      return ProjectWatcher(
        journal: ProjectJournal(directory: dir.path, account: account),
        gate: ScopeGate(), hubURL: fixture.hubUrl, client: { client }, approve: { _ in true },
        interval: .milliseconds(50))
    }
    let sender = session(fixture.device, source)
    let reader = session(fixture.readerDevice, destination)
    let restarted = session(fixture.readerDevice, destination)
    do {
      try await sender.restore()
      try await reader.restore()
      let head = try await reader.writer(id)
      guard head.state == .active, head.generation == 5, head.savedGeneration == 4 else {
        throw Failure.transfer
      }
      let copy = dir.appending(path: "New writer")
      let restored = try await reader.restoreRevision(
        .init(
          id: id, generation: head.savedGeneration,
          treeSha256: head.treeSha256, destination: copy.path))
      let released = try await sender.handoff(
        .init(id: id, action: .release, generation: head.generation, treeSha256: head.treeSha256))
      guard released.generation == 6, released.state == .released else { throw Failure.transfer }
      let claimed = try await reader.handoff(
        .init(
          id: id, action: .claim, generation: released.generation,
          treeSha256: head.treeSha256, project: restored.destination))
      guard claimed.writerGeneration == 7, claimed.state == .current,
        try await source.projectWriter(id).state == .active,
        try await reader.status().projects.first?.phase == .stopped
      else { throw Failure.transfer }
      do {
        _ = try await source.pauseProject(id, requestID: UUID())
        throw Failure.transfer
      } catch let error as HubError where error.status == 403 || error.status == 409 {}
      await reader.shutdown()
      try await restarted.restore()
      let receipt = try await restarted.start(.init(project: restored.destination))
      guard receipt.id == id, !receipt.preview else { throw Failure.transfer }
      try await waitForSync { try await restarted.status().projects.first?.phase == .saved }
      let saved = try await destination.projectStatus(id)
      guard saved.generation == 8, saved.treeSha256 == head.treeSha256, saved.previewState == "disabled"
      else { throw Failure.transfer }
      _ = try await restarted.stop(id)
      try await waitForSync { try await restarted.status().projects.first?.phase == .stopped }
      guard try await destination.projectWriter(id).generation == 9 else { throw Failure.transfer }
      print(
        "Writer transfer · Release, claim, stale writer rejection, restart, backup and pause succeeded. Previews remained disabled."
      )
    } catch {
      await sender.shutdown()
      await reader.shutdown()
      await restarted.shutdown()
      throw Failure.transfer
    }
    await sender.shutdown()
    await reader.shutdown()
    await restarted.shutdown()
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
            expectedHead(remote.previewState)
          else { throw Failure.transfer }
          print(
            "Project acceptance · Generation 1 backed up. Generation 2 queued after one source edit. Hub status matched both fingerprints."
          )
          break
        }
        guard ContinuousClock.now < deadline else { throw Failure.timeout }
        try await Task.sleep(for: .milliseconds(100))
      }
      await watcher.shutdown()

      // A fresh Mac has no local watcher, access to the original checkout or stored blobs.
      // It can recover an older revision using the project ID and owner account alone.
      guard fixture.readerDevice != fixture.device, fixture.readerToken != fixture.token else {
        throw Failure.invalidInput
      }
      try FileManager.default.removeItem(at: dir)
      let readerAPI = HTTPHubAPI(
        baseURL: try HubURL.validate(fixture.hubUrl), token: { fixture.readerToken })
      let readerAccount = AccountRow(
        id: "reader", hubURL: fixture.hubUrl, hubUserId: fixture.owner.uuidString,
        deviceId: fixture.readerDevice.uuidString, database: "fixture", displayName: "", orgName: "")
      let reader = ProjectWatcher(
        journal: ProjectJournal(directory: temp.path, account: readerAccount),
        gate: ScopeGate(), hubURL: fixture.hubUrl, client: { readerAPI }, approve: { _ in true })
      try await reader.restore()
      let backups = try await reader.backups(.init(after: nil))
      guard backups.backups.map(\.id) == [id],
        backups.backups.first?.latest.treeSha256 == edited.tree
      else { throw Failure.transfer }
      let history = try await reader.history(.init(id: id))
      let older = try await reader.history(.init(id: id, before: 2))
      guard history.revisions.map(\.generation) == [2, 1], history.nextBefore == nil,
        older.revisions.count == 1, let first = older.revisions.first,
        first.generation == 1, first.previewState == "disabled",
        first.treeSha256 == original.tree, first.fileCount == 11
      else { throw Failure.transfer }
      let restored = temp.appending(path: "Restored Release Team")
      let result = try await reader.restoreRevision(
        .init(
          id: id, generation: first.generation, treeSha256: first.treeSha256, destination: restored.path))
      let snapshot = try await ProjectSourceRoot(path: restored.path).capture()
      let current = try await client.projectStatus(id)
      guard result.treeSha256 == original.tree, snapshot.tree == original.tree,
        snapshot.contents == original.contents, current.treeSha256 == edited.tree,
        current.generation == 2, expectedHead(current.previewState),
        try await reader.status().projects.isEmpty
      else { throw Failure.transfer }
      await reader.shutdown()
      print(
        "Project recovery · A second Mac restored generation 1 from storage. Generation 2 remained current and no watcher started."
      )
    } catch {
      await watcher.shutdown()
      throw Failure.transfer
    }
    await watcher.shutdown()
  }
}
