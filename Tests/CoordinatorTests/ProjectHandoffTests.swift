import Foundation
import Synchronization
import Testing
import WorkspaceProtocol
import WorkspaceSync

@testable import Coordinator

private actor HandoffHub: ProjectSyncAPI {
  enum Reply { case received, lost, stale }

  let expected: ProjectSyncHandoff.Params
  let reply: Reply
  let confirm: Bool
  let duringTransfer: @Sendable () throws -> Void
  private var writer: ProjectWriter
  private(set) var reads = 0
  private(set) var transfers = 0

  init(
    _ expected: ProjectSyncHandoff.Params, reply: Reply = .received, confirm: Bool = true,
    duringTransfer: @escaping @Sendable () throws -> Void = {}
  ) {
    self.expected = expected
    self.reply = reply
    self.confirm = confirm
    self.duringTransfer = duringTransfer
    writer = .init(
      state: expected.action == .claim ? .released : .current, generation: expected.generation,
      savedGeneration: 4, treeSha256: expected.treeSha256, writerGeneration: 0)
  }

  func projectWriter(_ id: UUID) async throws -> ProjectWriter {
    #expect(id == expected.id)
    reads += 1
    return writer
  }

  func handoffProject(
    _ id: UUID, action: ProjectSyncHandoff.Action, request: ProjectTransfer
  ) async throws -> ProjectHead {
    transfers += 1
    #expect(id == expected.id && action == expected.action)
    #expect(request.baseGeneration == expected.generation && request.treeSha256 == expected.treeSha256)
    try duringTransfer()
    let next = expected.generation + 1
    if confirm {
      writer = .init(
        state: action == .claim ? .current : .released, generation: next,
        savedGeneration: 4, treeSha256: expected.treeSha256, writerGeneration: action == .claim ? next : 0)
    }
    if reply == .lost {
      throw HubError(kind: "network", code: "offline", message: "private diagnostics", status: 0)
    }
    return .init(
      generation: reply == .stale ? expected.generation : next, treeSha256: expected.treeSha256,
      previewState: "disabled")
  }

  private var unexpected: WorkspaceError {
    Issue.record("Writer transfer must not start sync")
    return WorkspaceError(.internalError, "Unexpected sync request")
  }
  func planProject(_ id: UUID, manifest: ProjectManifest) throws -> ProjectMissing { throw unexpected }
  func commitProject(_ id: UUID, manifest: ProjectManifest) throws -> ProjectHead { throw unexpected }
  func projectStatus(_ id: UUID) throws -> ProjectHead { throw unexpected }
  func pauseProject(_ id: UUID, requestID: UUID) throws -> ProjectHead { throw unexpected }
}

private extension SourceFixture {
  func handoffWatcher(
    _ api: HandoffHub, approve: @escaping DeploymentService.Approval = { _ in true }
  ) async throws -> ProjectWatcher {
    let watcher = ProjectWatcher(
      journal: journal(), gate: ScopeGate(), hubURL: "https://hub.invalid", client: { api }, approve: approve)
    try await watcher.restore()
    return watcher
  }

  func restoredClaim() async throws -> ProjectSyncHandoff.Params {
    let snapshot = try await ProjectSourceRoot(path: project.path).capture()
    let revision = ProjectRevision(
      generation: 4, treeSha256: snapshot.tree, files: snapshot.files, blobs: snapshot.contents)
    let request = ProjectSyncRestore.Params(
      id: UUID(), generation: 4, treeSha256: snapshot.tree, destination: root.appending(path: "copy").path)
    let restore = try ProjectRestore(request, journal: journal(), watched: [])
    let copy = try await restore.publish(revision, gate: ScopeGate()) {}
    // Pause and release advanced the head, while generation 4 is still the saved source.
    return .init(
      id: copy.id, action: .claim, generation: 6, treeSha256: copy.treeSha256, project: copy.destination)
  }
}

struct ProjectHandoffTests {
  @Test func staleSelectionNeverPromptsOrTransfers() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let claim = try await f.restoredClaim()
    let api = HandoffHub(claim)
    let watcher = try await f.handoffWatcher(api) { _ in
      Issue.record("Unexpected prompt for a stale selection")
      return true
    }
    for (generation, tree) in [(5, claim.treeSha256), (6, String(repeating: "0", count: 64))] {
      let error = await #expect(throws: WorkspaceError.self) {
        try await watcher.handoff(
          .init(
            id: claim.id, action: .claim, generation: generation, treeSha256: tree, project: claim.project))
      }
      #expect(error == ProjectWatcher.conflict)
    }
    #expect(await api.reads == 2)
    #expect(await api.transfers == 0)
    #expect(try f.journal().read().isEmpty)
    await watcher.shutdown()
  }

  @Test(arguments: [ProjectSyncHandoff.Action.claim, .release])
  func declinedConsentLeavesWriterAndJournalUntouched(action: ProjectSyncHandoff.Action) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let claim = try await f.restoredClaim()
    let request = ProjectSyncHandoff.Params(
      id: claim.id, action: action, generation: 6, treeSha256: claim.treeSha256,
      project: action == .claim ? claim.project : nil)
    let api = HandoffHub(request)
    let prompted = Mutex(false)
    let watcher = try await f.handoffWatcher(api) { reason in
      prompted.withLock { $0 = true }
      #expect(reason.contains(request.id.uuidString) && reason.contains(request.treeSha256))
      #expect(reason.contains("https://hub.invalid"))
      if let folder = request.project { #expect(reason.contains(folder)) }
      return false
    }
    let error = await #expect(throws: WorkspaceError.self) { try await watcher.handoff(request) }
    #expect(error?.code == .authRequired)
    #expect(prompted.withLock { $0 })
    #expect(await api.transfers == 0)
    #expect(try f.journal().read().isEmpty)
    await watcher.shutdown()
  }

  @Test(arguments: [false, true])
  func changedRestoredFolderNeverLinks(duringTransfer: Bool) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let claim = try await f.restoredClaim()
    let file = URL(filePath: try #require(claim.project)).appending(path: "src/app/hello/index.ts")
    let edit = Data("local change".utf8)
    if !duringTransfer { try edit.write(to: file, options: .atomic) }
    let api = HandoffHub(claim) {
      if duringTransfer { try edit.write(to: file, options: .atomic) }
    }
    let watcher = try await f.handoffWatcher(api)
    let error = await #expect(throws: WorkspaceError.self) { try await watcher.handoff(claim) }
    #expect(error == ProjectWatcher.conflict)
    #expect(await api.transfers == (duringTransfer ? 1 : 0))
    #expect(try Data(contentsOf: file) == edit)
    #expect(try f.journal().read().isEmpty)
    await watcher.shutdown()
  }

  @Test(arguments: [HandoffHub.Reply.received, .lost, .stale])
  private func unconfirmedClaimNeverLinksOrResends(reply: HandoffHub.Reply) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let claim = try await f.restoredClaim()
    let api = HandoffHub(claim, reply: reply, confirm: reply == .stale)
    let watcher = try await f.handoffWatcher(api)
    let error = await #expect(throws: WorkspaceError.self) { try await watcher.handoff(claim) }
    if reply != .stale {
      #expect(error == ProjectWatcher.conflict)
      #expect(await api.reads == 2)
    }
    #expect(error?.message.contains("private diagnostics") == false)
    #expect(await api.transfers == 1)
    #expect(try await watcher.status().projects.isEmpty)
    #expect(try f.journal().read().isEmpty)
    await watcher.shutdown()
  }

  @Test(arguments: [HandoffHub.Reply.received, .lost])
  private func confirmedClaimStaysStoppedAcrossRestart(reply: HandoffHub.Reply) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let claim = try await f.restoredClaim()
    let api = HandoffHub(claim, reply: reply)
    let watcher = try await f.handoffWatcher(api)
    let writer = try await watcher.handoff(claim)
    #expect(writer.state == .current && writer.generation == 7 && writer.writerGeneration == 7)
    #expect(writer.savedGeneration == 4 && writer.treeSha256 == claim.treeSha256)
    #expect(await api.reads == 2)
    #expect(await api.transfers == 1)
    await watcher.shutdown()
    let record = try #require(f.journal().read()[claim.id])
    #expect(record.root.path == claim.project && record.phase == .stopped && !record.preview)
    #expect(record.generation == 7 && record.writerGeneration == 7 && record.tree == claim.treeSha256)
    #expect(record.previewState == "disabled" && record.pending == nil && record.unresolved == nil)
    let restarted = try await f.handoffWatcher(api) { _ in false }
    #expect(try await restarted.status().projects == [record.receipt])
    let folder = try #require(claim.project)
    let denied = await #expect(throws: WorkspaceError.self) {
      try await restarted.start(.init(project: folder))
    }
    #expect(denied?.code == .authRequired)
    #expect(try f.journal().read()[claim.id] == record)
    await restarted.shutdown()
  }

  @Test func releasedWriterCannotResumeAfterRestart() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let root = try ProjectSourceRoot(path: f.project.path)
    let source = try await root.capture()
    let release = ProjectSyncHandoff.Params(
      id: UUID(), action: .release, generation: 5, treeSha256: source.tree)
    var stopped = ProjectJournal.Record(id: release.id, root: root, preview: true, policy: source.policy)
    stopped.generation = release.generation
    stopped.tree = source.tree
    stopped.phase = .stopped
    try f.journal().write([release.id: stopped])
    let api = HandoffHub(release, reply: .lost)
    let watcher = try await f.handoffWatcher(api)
    let writer = try await watcher.handoff(release)
    #expect(writer.state == .released && writer.generation == 6)
    #expect(await api.reads == 2)
    #expect(await api.transfers == 1)
    await watcher.shutdown()
    let record = try #require(f.journal().read()[release.id])
    #expect(record.released == true && record.phase == .stopped && record.generation == 6)
    #expect(record.previewState == "disabled")
    let restarted = try await f.handoffWatcher(api)
    let error = await #expect(throws: WorkspaceError.self) {
      try await restarted.start(.init(project: root.path))
    }
    #expect(error == ProjectWatcher.conflict)
    #expect(try f.journal().read()[release.id] == record)
    await restarted.shutdown()
  }
}
