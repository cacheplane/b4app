import Foundation
import Synchronization
import Testing
import WorkspaceProtocol
import WorkspaceSync

@testable import Coordinator

private struct ReadOnlyProjects: ProjectSyncAPI {
  var backups: @Sendable (UUID?) throws -> ProjectBackupPage = { _ in throw Self.unexpected }
  var history: @Sendable (UUID, Int?) throws -> ProjectHistoryPage = { _, _ in throw Self.unexpected }
  var download: @Sendable (UUID, Int) throws -> ProjectRevision = { _, _ in throw Self.unexpected }

  private static var unexpected: WorkspaceError {
    Issue.record("Unexpected project request")
    return WorkspaceError(.authRequired, "Unexpected request")
  }
  func projectBackups(after: UUID?) async throws -> ProjectBackupPage { try backups(after) }
  func projectHistory(_ id: UUID, before: Int?) async throws -> ProjectHistoryPage { try history(id, before) }
  func projectRevision(_ id: UUID, generation: Int) async throws -> ProjectRevision {
    try download(id, generation)
  }
  func planProject(_ id: UUID, manifest: ProjectManifest) throws -> ProjectMissing { throw Self.unexpected }
  func commitProject(_ id: UUID, manifest: ProjectManifest) throws -> ProjectHead { throw Self.unexpected }
  func projectStatus(_ id: UUID) throws -> ProjectHead { throw Self.unexpected }
  func pauseProject(_ id: UUID, requestID: UUID) throws -> ProjectHead { throw Self.unexpected }
}

private extension SourceFixture {
  var copy: URL { root.appending(path: "Recovered project") }

  func reader(
    _ api: ReadOnlyProjects, gate: ScopeGate = ScopeGate(),
    approve: @escaping DeploymentService.Approval = { _ in
      Issue.record("Unexpected owner prompt")
      return false
    }
  ) async throws -> ProjectWatcher {
    let reader = ProjectWatcher(
      journal: journal(), gate: gate, hubURL: "https://hub.invalid", client: { api }, approve: approve)
    try await reader.restore()
    return reader
  }

  func backup() async throws -> ProjectRevision {
    let snapshot = try await ProjectSourceRoot(path: project.path).capture()
    return .init(generation: 4, treeSha256: snapshot.tree, files: snapshot.files, blobs: snapshot.contents)
  }

  func request(_ revision: ProjectRevision) -> ProjectSyncRestore.Params {
    .init(
      id: UUID(), generation: revision.generation, treeSha256: revision.treeSha256, destination: copy.path)
  }
}

struct ProjectRestoreTests {
  @Test func freshMacCanFindHistoryAndRestoreOnlyItsSource() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    try FileManager.default.copyItem(at: f.agent, to: f.project.appending(path: "src/app/copy.ts"))
    try Data().write(to: f.project.appending(path: "src/app/empty.md"))
    let revision = try await f.backup()
    let request = f.request(revision)
    let size = revision.files.reduce(0) { $0 + $1.size }
    let summary = ProjectRevisionSummary(
      generation: 4, treeSha256: revision.treeSha256, createdAt: "2026-12-28T11:23:00Z",
      fileCount: revision.files.count, byteCount: size, previewState: "ready")
    let api = ReadOnlyProjects(
      backups: { after in
        #expect(after == nil)
        return .init(backups: [.init(id: request.id, latest: summary)], nextAfter: nil)
      },
      history: { id, before in
        #expect(id == request.id && (before == 6 || before == 5))
        return .init(revisions: [summary], nextBefore: nil)
      },
      download: { id, generation in
        #expect(id == request.id && generation == 4)
        return revision
      })
    let approved = Mutex(false)
    let watcher = try await f.reader(api) { reason in
      #expect(reason.contains(DeploymentPack.localPath(f.copy.path)))
      #expect(reason.contains(request.id.uuidString) && reason.contains(request.treeSha256))
      approved.withLock { $0 = true }
      return true
    }
    let list = try await watcher.backups(.init())
    #expect(list.backups.first?.id == request.id)
    let page = try await watcher.history(.init(id: request.id, before: 6))
    #expect(page.revisions == [summary])
    #expect(!approved.withLock { $0 })
    try Data("local edit".utf8).write(to: f.agent)
    let receipt = try await watcher.restoreRevision(request)
    #expect(approved.withLock { $0 })
    #expect(receipt.id == request.id && receipt.generation == 4 && receipt.treeSha256 == revision.treeSha256)
    #expect(receipt.fileCount == revision.files.count && receipt.byteCount == size)
    #expect(receipt.destination == DeploymentPack.localPath(f.copy.path))
    let recovered = try await ProjectSourceRoot(path: f.copy.path).capture()
    #expect(recovered.tree == revision.treeSha256)
    #expect(recovered.contents == revision.blobs)
    #expect(try Data(contentsOf: f.agent) == Data("local edit".utf8))
    for path in [
      f.copy.path, f.copy.appending(path: "src/app").path, f.copy.appending(path: "package.json").path,
    ] {
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      #expect(attributes[.posixPermissions] as? Int == (path.hasSuffix(".json") ? 0o600 : 0o700))
    }
    #expect(try await watcher.status().projects.isEmpty)
    #expect(try f.journal().read().isEmpty)
    for method in [
      Method.projectSyncBackups, .projectSyncHistory, .projectSyncRestore, .projectSyncWriter,
      .projectSyncHandoff,
    ] {
      #expect(RelayMethod(rawValue: method.rawValue) == nil)
    }
    await watcher.shutdown()
  }

  @Test func revocationOrChangeDuringStagingLeavesNoCopy() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let revision = try await f.backup()
    let request = f.request(revision)
    for revoked in [true, false] {
      let api = ReadOnlyProjects(
        history: { id, before in
          #expect(id == request.id && before == revision.generation + 1)
          if revoked {
            throw HubError(kind: "request_error", code: "unauthorized", message: "signed out", status: 401)
          }
          return .init(revisions: [], nextBefore: nil)
        },
        download: { _, _ in revision })
      let reader = try await f.reader(api) { _ in true }
      let error = await #expect(throws: WorkspaceError.self) {
        try await reader.restoreRevision(request)
      }
      #expect(error?.code == (revoked ? .authRequired : .identityChanged))
      #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["project"])
      await reader.shutdown()
    }
  }

  @Test func historyAcceptsGapsAndBoundsUntrustedMetadata() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    func item(
      _ generation: Int, state: String = "disabled", date: String = "2026-12-28T00:00:00Z"
    ) -> ProjectRevisionSummary {
      .init(
        generation: generation, treeSha256: String(repeating: "a", count: 64),
        createdAt: date, fileCount: 10, byteCount: 500, previewState: state)
    }
    let valid = ProjectHistoryPage(revisions: (1...25).reversed().map { item($0 * 2) }, nextBefore: 2)
    let reader = try await f.reader(.init(history: { _, _ in valid }))
    #expect(try await reader.history(.init(id: UUID(), before: 51)) == valid)
    await reader.shutdown()
    let invalid: [ProjectHistoryPage] = [
      .init(revisions: [item(6)], nextBefore: nil),
      .init(revisions: [item(3), item(3)], nextBefore: nil),
      .init(revisions: [item(1), item(2)], nextBefore: nil),
      .init(revisions: [item(0)], nextBefore: nil),
      .init(revisions: [item(5)], nextBefore: 4),
      .init(revisions: [item(5, state: "private server message")], nextBefore: nil),
      .init(revisions: [item(4, date: "private server message")], nextBefore: nil),
      .init(revisions: [], nextBefore: 4),
    ]
    for page in invalid {
      let watcher = try await f.reader(.init(history: { _, _ in page }))
      let error = await #expect(throws: WorkspaceError.self) {
        try await watcher.history(.init(id: UUID(), before: 6))
      }
      #expect(error == ProjectRestore.invalidRevision)
      await watcher.shutdown()
    }
    let missing = try await f.reader(
      .init(history: { _, _ in
        throw HubError(
          kind: "request_error", code: "not_found", message: "private server message", status: 404)
      }))
    let error = await #expect(throws: WorkspaceError.self) { try await missing.history(.init(id: UUID())) }
    #expect(error?.code == .notFound)
    #expect(error?.message.contains("private") == false)
    await missing.shutdown()

    let ids = (0...26).map { _ in UUID() }.sorted { $0.uuidString < $1.uuidString }
    let entries = ids.map { ProjectBackupSummary(id: $0, latest: item(4)) }
    let first = ProjectBackupPage(backups: Array(entries[1...25]), nextAfter: ids[25])
    let list = try await f.reader(
      .init(backups: { after in
        #expect(after == ids[0])
        return first
      }))
    #expect(try await list.backups(.init(after: ids[0])) == first)
    await list.shutdown()
    let badPages: [ProjectBackupPage] = [
      .init(backups: Array(entries[1...26]), nextAfter: nil),
      .init(backups: [entries[2], entries[1]], nextAfter: nil),
      .init(backups: [entries[1], entries[1]], nextAfter: nil),
      .init(backups: [entries[0]], nextAfter: nil),
      .init(backups: [entries[1]], nextAfter: ids[2]),
      .init(backups: [.init(id: ids[1], latest: item(-1))], nextAfter: nil),
    ]
    for page in badPages {
      let watcher = try await f.reader(.init(backups: { _ in page }))
      let error = await #expect(throws: WorkspaceError.self) {
        try await watcher.backups(.init(after: ids[0]))
      }
      #expect(error == ProjectRestore.invalidRevision)
      await watcher.shutdown()
    }
  }

  @Test func declinedApprovalOrAccountCloseNeverPublishes() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let revision = try await f.backup()
    let request = f.request(revision)
    let declined = try await f.reader(.init()) { _ in false }
    let refusal = await #expect(throws: WorkspaceError.self) { try await declined.restoreRevision(request) }
    #expect(refusal?.code == .authRequired)
    await declined.shutdown()
    for duringApproval in [true, false] {
      let gate = ScopeGate()
      let api = ReadOnlyProjects(download: { _, _ in
        #expect(!duringApproval)
        gate.close()
        return revision
      })
      let reader = try await f.reader(api, gate: gate) { _ in
        if duringApproval { gate.close() }
        return true
      }
      let error = await #expect(throws: WorkspaceError.self) { try await reader.restoreRevision(request) }
      #expect(error?.code == .signedOut)
      await reader.shutdown()
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["project"])
  }

  @Test func rejectsLinkedParentsExistingTargetsAndOverlappingFolders() throws {
    let f = try SourceFixture()
    defer { f.close() }
    let watched = try ProjectSourceRoot(path: f.project.path)
    let link = f.root.appending(path: "alias")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.root)
    let journal = f.journal()
    try FileManager.default.createDirectory(atPath: journal.directory, withIntermediateDirectories: true)
    let moved = f.root.appending(path: "moved")
    try FileManager.default.moveItem(at: f.project, to: moved)
    for path in [
      "relative", f.root.path + "/../outside", f.root.path + "/./output", f.root.path + "/bad\0name",
      f.root.path + "/missing/output", link.path, link.path + "/output", moved.path, f.project.path,
      moved.path + "/src/app/restore", journal.directory + "/backup", journal.directory,
    ] {
      let request = ProjectSyncRestore.Params(
        id: UUID(), generation: 1, treeSha256: String(repeating: "a", count: 64), destination: path)
      #expect(throws: WorkspaceError.self) {
        try ProjectRestore(request, journal: journal, watched: [watched])
      }
    }
  }

  private enum Race: CaseIterable { case folder, file, link, parent, tamper, closed }

  @Test(arguments: Race.allCases)
  private func rejectsChangesDuringStagingAndRemovesPrivateFiles(_ race: Race) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let revision = try await f.backup()
    let gate = ScopeGate()
    let parent = f.root.appending(path: "parent")
    let old = f.root.appending(path: "old")
    let target = parent.appending(path: "copy")
    let fm = FileManager.default
    try fm.createDirectory(at: parent, withIntermediateDirectories: false)
    let request = ProjectSyncRestore.Params(
      id: UUID(), generation: 4, treeSha256: revision.treeSha256, destination: target.path)
    let selection = try ProjectRestore(request, journal: f.journal(), watched: [])
    await #expect(throws: WorkspaceError.self) {
      try await selection.publish(revision, gate: gate) {
        let fm = FileManager.default
        let stage = try #require(try fm.contentsOfDirectory(atPath: parent.path).first)
        #expect(stage.hasPrefix(".b4-restore-"))
        switch race {
        case .folder: try fm.createDirectory(at: target, withIntermediateDirectories: false)
        case .file: try Data("mine".utf8).write(to: target)
        case .link: try fm.createSymbolicLink(at: target, withDestinationURL: f.project)
        case .parent:
          try fm.moveItem(at: parent, to: old)
          try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        case .tamper: try Data("changed".utf8).write(to: parent.appending(path: stage + "/package.json"))
        case .closed: gate.close()
        }
      }
    }
    let contents = try fm.contentsOfDirectory(atPath: parent.path)
    switch race {
    case .folder: #expect(try fm.contentsOfDirectory(atPath: target.path).isEmpty)
    case .file: #expect(try Data(contentsOf: target) == Data("mine".utf8))
    case .link: #expect(try fm.destinationOfSymbolicLink(atPath: target.path) == f.project.path)
    case .parent: #expect(try fm.contentsOfDirectory(atPath: old.path).isEmpty)
    case .tamper, .closed: #expect(contents.isEmpty)
    }
    #expect(!contents.contains(where: { $0.hasPrefix(".b4-restore-") }))
  }

  @Test func malformedOrUntrustedRevisionsNeverReachStaging() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let good = try await f.backup()
    typealias File = LangSmithPack.File
    let sample = try #require(good.files.first)
    let blob = try #require(good.blobs[sample.sha256])
    func check(
      generation: Int = 4, digest: String? = nil, files: [File]? = nil, blobs: [String: Data]? = nil
    ) async throws {
      let manifest = files ?? good.files
      let bad = ProjectRevision(
        generation: generation, treeSha256: digest ?? LangSmithDeployment.digest(manifest),
        files: manifest, blobs: blobs ?? good.blobs)
      let request = f.request(files == nil ? good : bad)
      let destination = try ProjectRestore(request, journal: f.journal(), watched: [])
      let error = await #expect(throws: WorkspaceError.self) {
        try await destination.publish(bad, gate: ScopeGate()) { Issue.record("Invalid revision staged") }
      }
      #expect(error == ProjectRestore.invalidRevision)
      #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["project"])
    }
    try await check(generation: 3)
    try await check(digest: String(repeating: "0", count: 64))
    try await check(blobs: good.blobs.filter { $0.key != sample.sha256 })
    var changed = good.blobs
    changed[sample.sha256] = Data(repeating: 120, count: blob.count)
    try await check(blobs: changed)
    changed = good.blobs
    changed[String(repeating: "0", count: 64)] = Data()
    try await check(blobs: changed)
    func extra(_ path: String, size: Int? = nil, executable: Bool = false) -> File {
      File(path: path, sha256: sample.sha256, size: size ?? blob.count, executable: executable)
    }
    for path in [
      "../outside.ts", "src/app/../../outside.ts", "/tmp/absolute.ts", ".b4/build/auth.ts",
      "langgraph.json", "src/app/.env", "src/app/private/secret.ts", "src/App/other.ts", sample.path,
    ] {
      try await check(files: good.files + [extra(path)])
    }
    try await check(files: good.files + [extra("src/app/new.ts", executable: true)])
    try await check(files: good.files + [extra("src/app/new.ts", size: Int.max)])
    try await check(files: good.files + (0...1000).map { extra("test/\($0).md") })
    try await check(digest: good.treeSha256, files: good.files + [extra("test/valid.md")])
    for bytes in [
      Data("const password = 'private-literal'".utf8), Data(repeating: 0, count: 8),
      Data(repeating: 97, count: 2_097_153), Data(repeating: 97, count: 2_097_152),
    ] {
      let hash = ProjectSourceRoot.digest(bytes)
      var contents = good.blobs
      contents[hash] = bytes
      let files = (1...(bytes.count == 2_097_152 ? 4 : 1)).map {
        File(path: "test/\($0).md", sha256: hash, size: bytes.count, executable: false)
      }
      try await check(files: good.files + files, blobs: contents)
    }
  }
}
