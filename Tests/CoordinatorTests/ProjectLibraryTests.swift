import Foundation
import Testing
import WorkspaceProtocol
import WorkspaceSync

@testable import Coordinator

struct ProjectLibraryTests {
  @Test func discoveryIsExplicitLimitedAndDoesNotFollowLinks() throws {
    let f = try SourceFixture()
    defer { f.close() }
    let home = f.root.path
    let manager = FileManager.default
    let absent = try ProjectLibrary.list(home: home, create: false)
    #expect(!absent.exists && !manager.fileExists(atPath: absent.folder))
    let library = try ProjectLibrary.list(home: home, create: true)
    #expect(library.exists && library.projects.isEmpty)
    let folder = URL(filePath: library.folder)
    try manager.createSymbolicLink(at: folder.appending(path: "link"), withDestinationURL: f.project)
    for child in ["empty", ".hidden", "node_modules", "linkedConfig", "B", "A"] {
      let url = folder.appending(path: child)
      try manager.createDirectory(at: url, withIntermediateDirectories: false)
      let marker = url.appending(path: "b4.config.ts")
      if child == "linkedConfig" {
        try manager.createSymbolicLink(
          at: marker, withDestinationURL: f.project.appending(path: "b4.config.ts"))
      } else if child != "empty" {
        try Data().write(to: marker)
      }
    }
    let result = try ProjectLibrary.list(home: home, create: false)
    #expect(result.projects.map(\.project) == ["A", "B"].map { library.folder + "/" + $0 })
    for index in 0..<ProjectLibrary.limit {
      let path = folder.appending(path: "item \(index)")
      try manager.createDirectory(at: path, withIntermediateDirectories: false)
      try Data().write(to: path.appending(path: "b4.config.ts"))
    }
    let capped = try ProjectLibrary.list(home: home, create: false)
    #expect(capped.truncated && capped.projects.count == ProjectLibrary.limit)
    try manager.moveItem(at: folder, to: f.root.appending(path: "old"))
    try manager.createSymbolicLink(at: folder, withDestinationURL: f.project)
    #expect(throws: WorkspaceError.self) { try ProjectLibrary.list(home: home, create: true) }
  }

  @Test func localReviewKeepsBackupSeparateFromPreviewAndNeverRunsProjectCode() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let watcher = try await f.reviewWatcher(OfferHub())
    let path = f.project.path
    let starter = try await watcher.inspect(.init(project: path))
    #expect(starter.canSync && !starter.canPreview)
    #expect(starter.tools == ["src/app/hello/tools/greet.ts"])
    #expect(starter.dependencies.contains("@b4run/cli@0.15.16"))
    try f.upgrade(version: "0.15.20")
    let report = try await watcher.inspect(.init(project: path))
    #expect(report.canSync && report.canPreview && report.previewPolicy == nil)
    #expect(report.agents == ["/docs/weekly#agent", "/hello#agent"])
    #expect(report.edits.count == 2 && report.fileCount > 2 && report.byteCount > 100)
    try Data("changed".utf8).write(to: f.agent, options: .atomic)
    await #expect(throws: ProjectWatcher.conflict) {
      try await watcher.start(.init(project: path, reviewedTreeSha256: report.treeSha256))
    }
    let duplicate = f.project.appending(path: "src/app/(other)/hello")
    try FileManager.default.createDirectory(at: duplicate, withIntermediateDirectories: true)
    try Data().write(to: duplicate.appending(path: "index.ts"))
    let ambiguous = try await watcher.inspect(.init(project: path))
    #expect(ambiguous.canSync && !ambiguous.canPreview)
    try Data("const password = 'private-literal'".utf8).write(to: f.agent, options: .atomic)
    let unsafe = try await watcher.inspect(.init(project: path))
    #expect(!unsafe.canSync && !unsafe.canPreview && unsafe.treeSha256 == nil)
    #expect(!unsafe.issues.joined().contains("private-literal"))
    #expect(try await watcher.status().projects.isEmpty)
    await watcher.shutdown()
  }
}

extension SourceFixture {
  /// Synthetic lock data. Nothing in this tree is installed or executed.
  fileprivate func upgrade(version: String = "0.15.19") throws {
    for name in ["package.json", "package-lock.json"] {
      let url = project.appending(path: name)
      let before = try String(contentsOf: url, encoding: .utf8)
      try Data(before.replacingOccurrences(of: "0.15.16", with: version).utf8).write(to: url)
    }
    let folder = project.appending(path: "src/app/(group)/docs/weekly")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("throw new Error('review must never execute the project')".utf8)
      .write(to: folder.appending(path: "index.ts"))
  }

  fileprivate func reviewWatcher(
    _ hub: OfferHub, approve: @escaping DeploymentService.Approval = { _ in true }
  ) async throws -> ProjectWatcher {
    let result = ProjectWatcher(
      journal: journal(), gate: ScopeGate(), hubURL: "https://hub.test.b4.run",
      client: { hub }, approve: approve, interval: .milliseconds(40))
    try await result.restore()
    return result
  }
}

private actor OfferHub: ProjectSyncAPI {
  private var id = UUID()
  private var deadline = Date().addingTimeInterval(600)
  private var head: ProjectHead?
  private(set) var approvals = 0
  private(set) var pauses = 0
  private(set) var previews = [Bool]()

  func change() { id = UUID() }

  func projectOffer(_ project: UUID) throws -> ProjectPreviewOffer {
    let tree = try projectStatus(project).treeSha256
    let expires = deadline.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    let body = """
      {"grantId":"\(id)","treeSha256":"\(tree)","terms":"b4run-us-project-v2",
       "maxSubmissions":2,"expiresAt":"\(expires)",
       "editable":["src/app/(group)/docs/weekly/index.ts","src/app/hello/index.ts"]}
      """
    return try JSONDecoder().decode(ProjectPreviewOffer.self, from: Data(body.utf8))
  }

  func consentProject(_ id: UUID, offer: ProjectPreviewOffer) throws {
    guard try projectOffer(id) == offer else { throw ProjectWatcher.conflict }
    approvals += 1
  }

  func projectStatus(_ id: UUID) throws -> ProjectHead {
    guard let head else { throw ProjectWatcher.conflict }
    return head
  }

  func planProject(_ id: UUID, manifest: ProjectManifest) -> ProjectMissing { .init(missing: []) }

  func commitProject(_ id: UUID, manifest: ProjectManifest) throws -> ProjectHead {
    guard manifest.baseGeneration == (head?.generation ?? 0) else { throw ProjectWatcher.conflict }
    previews.append(manifest.preview)
    let current = ProjectHead(
      generation: manifest.baseGeneration + 1, treeSha256: manifest.treeSha256,
      previewState: manifest.preview ? "queued" : "disabled")
    head = current
    return current
  }

  func pauseProject(_ id: UUID, requestID: UUID) throws -> ProjectHead {
    let previous = try projectStatus(id)
    let receipt = ProjectHead(
      generation: previous.generation + 1, treeSha256: previous.treeSha256, previewState: "disabled")
    pauses += 1
    head = receipt
    return receipt
  }
}

struct ProjectOfferTests {
  enum Outcome: CaseIterable, Sendable { case changed, edited, disable, toolEdit, expired }

  @Test(arguments: Outcome.allCases)
  func approvalsAreBoundAndRestrictedEditsFallBackToBackup(_ outcome: Outcome) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    try f.upgrade()
    let api = OfferHub()
    let watcher = try await f.reviewWatcher(api) { prompt in
      if prompt.contains("LangSmith") {
        #expect(prompt.contains("US$0.30") && prompt.contains("src/app/(group)/docs/weekly/index.ts"))
        if outcome == .edited { try? Data("changed".utf8).write(to: f.agent) }
      }
      return true
    }
    do {
      let path = f.project.path
      await #expect(throws: WorkspaceError.self) {
        try await watcher.start(.init(project: path, preview: true))
      }
      let id = try await watcher.start(.init(project: path)).id
      try await waitForSync { try await watcher.status().projects.first?.phase == .saved }
      await #expect(throws: WorkspaceError.self) {
        try await watcher.start(.init(project: path, preview: true, consentProjectID: id))
      }
      let report = try await watcher.inspect(.init(project: path, savedID: id))
      let policy = try #require(report.previewPolicy)
      let request = ProjectSyncStart.Params(
        project: path, preview: true, consentProjectID: id,
        reviewedTreeSha256: report.treeSha256, previewPolicy: policy)
      if outcome == .changed { await api.change() }
      if outcome == .changed || outcome == .edited {
        await #expect(throws: ProjectWatcher.conflict) { try await watcher.start(request) }
        #expect(await api.approvals == 0)
        #expect(try await watcher.status().projects.first?.preview == false)
        await watcher.shutdown()
        return
      }
      _ = try await watcher.start(request)
      try await waitForSync { try await watcher.status().projects.first?.generation == 2 }
      try Data("safe change".utf8).write(to: f.agent, options: .atomic)
      try await waitForSync { try await watcher.status().projects.first?.generation == 3 }
      await watcher.shutdown()
      if outcome == .expired {
        var records = try f.journal().read()
        records[id]?.previewDeadline = Date().addingTimeInterval(-30)
        try f.journal().write(records)
      }
      let resumed = try await f.reviewWatcher(api)
      do {
        if outcome == .toolEdit {
          try Data("changed".utf8).write(
            to: f.agent.deletingLastPathComponent().appending(path: "tools/greet.ts"))
        } else if outcome == .disable {
          let status = try await resumed.disablePreviews(id)
          #expect(status.resumeBackup == true && status.phase == .stopping)
        }
        try await waitForSync { try await resumed.status().projects.first?.generation == 5 }
        #expect(try await resumed.status().projects.first?.preview == false)
        #expect(await api.previews == [false, true, true, false])
        #expect(await api.pauses == 1)
        #expect(await api.approvals == 1)
      } catch {
        await resumed.shutdown()
        throw error
      }
      await resumed.shutdown()
    } catch {
      await watcher.shutdown()
      throw error
    }
    await watcher.shutdown()
  }
}
