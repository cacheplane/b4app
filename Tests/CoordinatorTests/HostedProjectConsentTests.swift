import Foundation
import Synchronization
import Testing
import WorkspaceProtocol
import WorkspaceSync

@testable import Coordinator

/// The real watcher and journal, with only the Hub and local confirmation replaced.
/// Project eligibility and provider limits belong to the service's own tests.
private actor ConsentHub: ProjectSyncAPI {
  let refusal: Int?
  private(set) var requests: [(id: UUID, tree: String)] = []
  private(set) var commits: [ProjectManifest] = []
  private var head: ProjectHead?

  init(refusal: Int? = nil) { self.refusal = refusal }

  func consentProject(_ id: UUID, tree: String) throws {
    requests.append((id, tree))
    if let refusal {
      throw HubError(kind: "fixture", code: "refused", message: "private diagnostics", status: refusal)
    }
  }

  func planProject(_ id: UUID, manifest: ProjectManifest) -> ProjectMissing {
    .init(missing: head == nil ? Array(Set(manifest.files.map(\.sha256))) : [])
  }

  func commitProject(_ id: UUID, manifest: ProjectManifest) -> ProjectHead {
    commits.append(manifest)
    let receipt = ProjectHead(
      generation: manifest.baseGeneration + 1, treeSha256: manifest.treeSha256,
      previewState: manifest.preview ? "queued" : "disabled")
    head = receipt
    return receipt
  }

  func projectStatus(_ id: UUID) throws -> ProjectHead {
    guard let head else { throw WorkspaceError(.notFound, "No backup yet.") }
    return head
  }

  func pauseProject(_ id: UUID, requestID: UUID) throws -> ProjectHead {
    throw WorkspaceError(.unsupportedCapability, "Preview consent must not pause sync.")
  }
}

struct HostedProjectConsentTests {
  private func backup(
    _ fixture: SourceFixture, hub: ConsentHub, approve: @escaping DeploymentService.Approval
  ) async throws -> (ProjectWatcher, ProjectSyncReceipt) {
    let watcher = ProjectWatcher(
      journal: fixture.journal(), gate: ScopeGate(), hubURL: "https://hub.test.b4.run",
      client: { hub }, approve: approve, interval: .milliseconds(40))
    do {
      try await watcher.restore()
      let starter = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Preview/example/project")
      let folder = fixture.root.appending(path: "Release Team")
      try FileManager.default.copyItem(at: starter, to: folder)
      let started = try await watcher.start(.init(project: folder.path))
      try await waitForSync { try await watcher.status().projects.first?.phase == .saved }
      let initial = try await watcher.status()
      let saved = try #require(initial.projects.first)
      try #require(saved.treeSha256 == ProjectPreviewPolicy.starterTree)
      try #require(saved.id == started.id && saved.generation == 1 && saved.previewState == "disabled")
      let requests = await hub.requests
      #expect(requests.isEmpty)
      return (watcher, saved)
    } catch {
      await watcher.shutdown()
      throw error
    }
  }

  @Test func approvalBindsTheSavedTreeAndReturnsPendingBeforeQueueingTheNextGeneration() async throws {
    let fixture = try SourceFixture()
    defer { fixture.close() }
    let hub = ConsentHub()
    let prompts = Mutex([String]())
    let (watcher, saved) = try await backup(fixture, hub: hub) { reason in
      prompts.withLock { $0.append(reason) }
      return true
    }
    do {
      await #expect(throws: ProjectWatcher.conflict) {
        _ = try await watcher.start(.init(project: saved.project, preview: true, consentProjectID: UUID()))
      }
      #expect(prompts.withLock { $0.count } == 1)
      let request = ProjectSyncStart.Params(project: saved.project, preview: true, consentProjectID: saved.id)
      let pending = try await watcher.start(request)
      #expect(pending.id == saved.id && pending.project == saved.project)
      #expect(pending.preview && pending.phase == .pending && pending.generation == 1)
      #expect(pending.treeSha256 == saved.treeSha256 && pending.previewState == "disabled")
      let approval = try #require(prompts.withLock { $0.last })
      #expect(approval.contains(saved.project) && approval.contains("LangSmith"))
      #expect(
        approval.contains("45-minute") && approval.contains("30 minutes") && approval.contains("US$0.30"))
      try await waitForSync { try await watcher.status().projects.first?.generation == 2 }
      let updated = try await watcher.status()
      let next = try #require(updated.projects.first)
      #expect(next.phase == .saved && next.previewState == "queued" && next.treeSha256 == saved.treeSha256)
      await #expect(throws: ProjectWatcher.conflict) { _ = try await watcher.start(request) }
      let consents = await hub.requests
      #expect(
        consents.count == 1 && consents.first?.id == saved.id && consents.first?.tree == saved.treeSha256)
      let commits = await hub.commits
      #expect(commits.map(\.preview) == [false, true] && commits.last?.baseGeneration == 1)
      #expect(commits.last?.blobs?.isEmpty == true)
    } catch {
      await watcher.shutdown()
      throw error
    }
    await watcher.shutdown()
  }

  enum Failure: CaseIterable, Sendable {
    case declined, editedDuringApproval, refused, lostReply
  }

  @Test(arguments: Failure.allCases)
  func failedConsentLeavesOnlyBackupActive(_ failure: Failure) async throws {
    let fixture = try SourceFixture()
    defer { fixture.close() }
    let hub = ConsentHub(refusal: failure == .refused ? 403 : failure == .lostReply ? 0 : nil)
    let expected: ErrorCode =
      switch failure {
      case .declined: .authRequired
      case .editedDuringApproval: .identityChanged
      case .refused: .unsupportedCapability
      case .lostReply: .endpointUnavailable
      }
    let (watcher, saved) = try await backup(fixture, hub: hub) { reason in
      guard reason.contains("LangSmith") else { return true }
      if failure == .editedDuringApproval {
        do {
          let entry = fixture.root.appending(path: "Release Team/src/app/release-notes/index.ts")
          try Data("changed prompt".utf8).write(to: entry, options: .atomic)
        } catch {
          Issue.record(error)
          return false
        }
      }
      return failure != .declined
    }
    do {
      let request = ProjectSyncStart.Params(project: saved.project, preview: true, consentProjectID: saved.id)
      let refusal = await #expect(throws: WorkspaceError.self) { _ = try await watcher.start(request) }
      #expect(refusal?.code == expected)
      #expect(refusal?.message.contains("private diagnostics") == false)
      if failure == .editedDuringApproval {
        try await waitForSync { try await watcher.status().projects.first?.generation == 2 }
      }
      let listing = try await watcher.status()
      let current = try #require(listing.projects.first)
      #expect(current.id == saved.id && !current.preview && current.previewState == "disabled")
      let recorded = try fixture.journal().read()[saved.id]
      #expect(recorded?.preview == false)
      let attempts = failure == .refused || failure == .lostReply ? 1 : 0
      let requests = await hub.requests
      let commits = await hub.commits
      #expect(requests.count == attempts)
      #expect(commits.allSatisfy { !$0.preview })
    } catch {
      await watcher.shutdown()
      throw error
    }
    await watcher.shutdown()
  }
}
