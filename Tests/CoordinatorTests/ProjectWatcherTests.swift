import Foundation
import Synchronization
import Testing
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

@testable import Coordinator

private actor ProjectStub: ProjectSyncAPI {
  enum Fault {
    case none, loseReply, impossiblePlan, conflict, quota, suspended, offline, delayed, lateCommit, lostPause
  }
  private let fault: Fault
  private var objects = Set<String>()
  private var head: ProjectHead?
  private(set) var plans: [ProjectManifest] = []
  private(set) var commits: [ProjectManifest] = []
  private(set) var statusCalls = 0
  private(set) var pauses = 0
  private(set) var pauseAttempts = [UUID]()
  private(set) var writerReads = 0
  private var pauseRefusal: (status: Int, writer: ProjectWriter?)?
  private var pauseReceipts = [UUID: ProjectHead]()
  private var unblock: CheckedContinuation<Void, Never>?
  private var released = false
  init(_ fault: Fault) { self.fault = fault }
  func release() {
    released = true
    unblock?.resume()
    unblock = nil
  }
  func planProject(_ id: UUID, manifest: ProjectManifest) async throws -> ProjectMissing {
    plans.append(manifest)
    switch fault {
    case .suspended where !released:
      throw HubError(
        kind: "request_error", code: "account_suspended", message: "private details", status: 403)
    case .quota:
      throw HubError(kind: "request_error", code: "project_quota", message: "private details", status: 409)
    case .conflict:
      throw HubError(
        kind: "request_error", code: "project_conflict", message: "private server diagnostics", status: 409)
    case .offline where !released:
      throw HubError(kind: "network", code: "offline", message: "private server diagnostics", status: 0)
    case .delayed where !released:
      await withCheckedContinuation { unblock = $0 }
    case .impossiblePlan: return .init(missing: ["unknown"])
    default: break
    }
    return .init(missing: Array(Set(manifest.files.map(\.sha256)).subtracting(objects)))
  }
  func commitProject(_ id: UUID, manifest: ProjectManifest) async throws -> ProjectHead {
    commits.append(manifest)
    if fault == .lateCommit && !released {
      // First transfer times out. The next status still says 404, then the
      // first transfer wins the race against the second transfer.
      if commits[0].requestId == manifest.requestId {
        throw HubError(kind: "network", code: "lost", message: "", status: 0)
      }
      head = .init(generation: 1, treeSha256: commits[0].treeSha256, previewState: "disabled")
      throw HubError(kind: "request_error", code: "project_conflict", message: "", status: 409)
    }
    if let head, commits.count > 1, commits[0].requestId == manifest.requestId { return head }
    objects.formUnion(manifest.blobs?.keys.map { $0 } ?? [])
    let new = ProjectHead(
      generation: manifest.baseGeneration + 1, treeSha256: manifest.treeSha256,
      previewState: manifest.preview ? "queued" : "disabled")
    head = new
    if fault == .loseReply && !released {
      throw HubError(kind: "network", code: "lost", message: "private server diagnostics", status: 0)
    }
    return new
  }
  func projectStatus(_ id: UUID) throws -> ProjectHead {
    statusCalls += 1
    if fault == .lateCommit && head != nil && !released {
      throw HubError(kind: "network", code: "lost", message: "", status: 0)
    }
    guard let head else {
      throw HubError(kind: "request_error", code: "not_found", message: "", status: 404)
    }
    return head
  }
  func refusePause(status: Int, writer: ProjectWriter?) {
    pauseRefusal = (status, writer)
  }
  func projectWriter(_ id: UUID) throws -> ProjectWriter {
    writerReads += 1
    guard let writer = pauseRefusal?.writer else {
      throw HubError(
        kind: "request_error", code: "not_found", message: "private server diagnostics", status: 404)
    }
    return writer
  }
  func pauseProject(_ id: UUID, requestID: UUID) throws -> ProjectHead {
    pauseAttempts.append(requestID)
    if let pauseRefusal, !released {
      throw HubError(
        kind: "request_error", code: "refused", message: "private server diagnostics",
        status: pauseRefusal.status)
    }
    if fault == .lostPause && !released, pauseReceipts[requestID] != nil {
      throw HubError(kind: "network", code: "lost", message: "", status: 0)
    }
    if let receipt = pauseReceipts[requestID] { return receipt }
    pauses += 1
    let new = ProjectHead(
      generation: (head?.generation ?? 0) + 1,
      treeSha256: head?.treeSha256 ?? LangSmithDeployment.digest([]), previewState: "disabled")
    head = new
    pauseReceipts[requestID] = new
    if fault == .lostPause && !released {
      throw HubError(kind: "network", code: "lost", message: "", status: 0)
    }
    return new
  }
}

extension SourceFixture {
  func journal(
    device: String = "mac", directory: String? = nil, reference: String = "session"
  ) -> ProjectJournal {
    ProjectJournal(
      directory: directory ?? root.path,
      account: AccountRow(
        id: "test", hubURL: "https://hub.invalid", hubUserId: "owner",
        deviceId: device, database: "test", displayName: "", orgName: "", tokenRef: reference))
  }
  fileprivate func watcher(
    _ api: ProjectStub, approve: @escaping DeploymentService.Approval = { _ in true }
  ) async throws -> ProjectWatcher {
    let watcher = ProjectWatcher(
      journal: journal(), gate: ScopeGate(), hubURL: "https://hub.invalid",
      client: { api }, approve: approve, interval: .milliseconds(40))
    try await watcher.restore()
    return watcher
  }
}

func waitForSync(_ check: () async throws -> Bool) async throws {
  let limit = ContinuousClock.now + .seconds(12)
  while try await !check() {
    guard ContinuousClock.now < limit else {
      throw WorkspaceError(.internalError, "Timed out waiting for project sync.")
    }
    try await Task.sleep(for: .milliseconds(10))
  }
}

struct ProjectWatcherTests {
  @Test func privateStateAndDuplicateWatchersStayOutsideTheSource() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.none)
    let root = try ProjectSourceRoot(path: f.project.path)
    let internalJournal = f.journal(directory: f.project.appending(path: "src").path)
    #expect(throws: WorkspaceError.self) { try internalJournal.validateLocation(root) }
    let watcher = try await f.watcher(api)
    let started = try await watcher.start(.init(project: f.project.path))
    #expect(try await watcher.start(.init(project: f.project.path)).id == started.id)
    await #expect(throws: WorkspaceError.self) {
      _ = try await watcher.start(.init(project: f.project.path, preview: true))
    }
    await #expect(throws: WorkspaceError.self) {
      _ = try await watcher.start(.init(project: f.project.appending(path: "src").path))
    }
    try FileManager.default.moveItem(at: f.project, to: f.root.appending(path: "previous"))
    try FileManager.default.copyItem(at: f.sample.appending(path: "stage"), to: f.project)
    await #expect(throws: WorkspaceError.self) {
      _ = try await watcher.start(.init(project: f.project.path))
    }
    #expect(try await watcher.status().projects.count == 1)
    await watcher.shutdown()
  }

  @Test func signOutDuringApprovalPreventsRegistration() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.none)
    let gate = ScopeGate()
    let watcher = ProjectWatcher(
      journal: f.journal(), gate: gate, hubURL: "https://hub.invalid", client: { api },
      approve: { _ in
        gate.close(); return true
      })
    try await watcher.restore()
    await #expect(throws: WorkspaceError.self) {
      _ = try await watcher.start(.init(project: f.project.path))
    }
    #expect(try f.journal().read().isEmpty)
    #expect(await api.plans.isEmpty)
    await watcher.shutdown()
  }

  @Test func rechecksAdmissionAfterPlanAndRedactsLocalDiagnostics() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.none)
    let admitted = Mutex(true)
    let watcher = ProjectWatcher(
      journal: f.journal(), gate: ScopeGate(), hubURL: "https://hub.invalid",
      client: {
        let first = admitted.withLock { value in
          defer { value = false }
          return value
        }
        guard first else { throw WorkspaceError(.authRequired, "private credential details") }
        return api
      }, approve: { _ in true }, interval: .milliseconds(40))
    try await watcher.restore()
    let id = try await watcher.start(.init(project: f.project.path)).id
    try await waitForSync { try await watcher.status().projects.first?.phase == .blocked }
    let record = try #require(f.journal().read()[id])
    #expect(record.pending?.dispatched == false)
    #expect(!record.message.contains("private credential details"))
    #expect(await api.plans.count == 1)
    #expect(await api.commits.isEmpty)
    await watcher.shutdown()
  }

  @Test func previewConsentIsSeparateFromSourceUpload() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.none)
    let prompts = Mutex([String]())
    let watcher = try await f.watcher(api) { reason in
      prompts.withLock { $0.append(reason) }
      return !reason.contains("LangSmith")
    }
    await #expect(throws: WorkspaceError.self) {
      _ = try await watcher.start(.init(project: f.project.path, preview: true))
    }
    #expect(prompts.withLock { $0.count } == 2)
    #expect(try await watcher.status().projects.isEmpty)
    #expect(await api.plans.isEmpty)
    #expect(try f.journal().read().isEmpty)
    await watcher.shutdown()
  }

  @Test func detectsEditsUploadsOnlyMissingObjectsAndResumesAfterPause() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.none)
    let watcher = try await f.watcher(api)
    let first = try await watcher.start(.init(project: f.project.path))
    try await waitForSync { try await watcher.status().projects.first?.generation == 1 }
    #expect(try f.journal(device: "other").read().isEmpty)
    #expect(try f.journal(reference: "new-login").read().isEmpty)
    #expect(await api.commits.first?.preview == false)
    #expect(await api.plans.first?.blobs == nil)
    for i in 0..<5 { try Data("edit \(i)".utf8).write(to: f.agent, options: .atomic) }
    try await waitForSync { try await watcher.status().projects.first?.generation == 2 }
    let second = try #require(await api.commits.last)
    #expect(second.baseGeneration == 1 && second.blobs?.values.map({ $0 }) == [Data("edit 4".utf8)])
    _ = try await watcher.stop(first.id)
    try await waitForSync { try await watcher.status().projects.first?.phase == .stopped }
    let resumed = try await watcher.start(.init(project: f.project.path, preview: true))
    #expect(resumed.id == first.id && resumed.generation == 3)
    try await waitForSync { try await watcher.status().projects.first?.generation == 4 }
    #expect(await api.commits.count == 3)
    #expect(await api.commits.last?.blobs?.isEmpty == true)
    #expect(try await watcher.status().projects.first?.previewState == "queued")
    try Data("new policy".utf8).write(to: f.project.appending(path: "src/auth.ts"))
    try await waitForSync { try await watcher.status().projects.first?.phase == .blocked }
    #expect(await api.commits.count == 3)
    await watcher.shutdown(deleting: true)
    #expect(try f.journal().read().isEmpty)
  }

  @Test(arguments: [false, true]) func lostResponseSurvivesRestart(newEdit: Bool) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.loseReply)
    let original = try await f.watcher(api)
    let id = try await original.start(.init(project: f.project.path, preview: true)).id
    try await waitForSync { await !api.commits.isEmpty }
    await original.shutdown()
    let pending = try #require(f.journal().read()[id]?.pending)
    #expect(pending.dispatched)
    if newEdit { try Data("next".utf8).write(to: f.agent, options: .atomic) }
    await api.release()
    let watcher = try await f.watcher(api)
    try await waitForSync { try await watcher.status().projects.first?.phase == .saved }
    let commits = await api.commits
    if newEdit {
      #expect(await api.statusCalls >= 1)
      #expect(commits.last?.baseGeneration == 1)
      #expect(commits.last?.requestId != commits.first?.requestId)
    } else {
      #expect(commits.count >= 2)
      #expect(commits.allSatisfy { $0.requestId == pending.requestId.uuidString.lowercased() })
    }
    await watcher.shutdown()
  }

  @Test func aFullAccountCanStopARejectedFirstPlanWithoutCreatingAHead() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.quota)
    let watcher = try await f.watcher(api)
    let id = try await watcher.start(.init(project: f.project.path)).id
    try await waitForSync { try await watcher.status().projects.first?.phase == .blocked }
    let stopped = try await watcher.stop(id)
    #expect(stopped.phase == .stopped && stopped.generation == 0 && stopped.treeSha256 == nil)
    #expect(try f.journal().read()[id]?.pending == nil)
    #expect(await api.commits.isEmpty)
    #expect(await api.pauseAttempts.isEmpty)
    await watcher.shutdown()
  }

  @Test func offlinePendingTreeIsSupersededByTheLatestEdit() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.offline)
    let watcher = try await f.watcher(api)
    let id = try await watcher.start(.init(project: f.project.path)).id
    try await waitForSync { await !api.plans.isEmpty }
    let old = try #require(f.journal().read()[id]?.pending)
    try Data("replacement".utf8).write(to: f.agent, options: .atomic)
    try await waitForSync { try f.journal().read()[id]?.pending?.tree != old.tree }
    await api.release()
    try await waitForSync { try await watcher.status().projects.first?.generation == 1 }
    #expect(await api.commits.count == 1)
    #expect(await api.commits.first?.treeSha256 != old.tree)
    await watcher.shutdown()
  }

  @Test func aSuspendedAccountKeepsThePendingTreeUntilAccessReturns() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.suspended)
    let watcher = try await f.watcher(api)
    _ = try await watcher.start(.init(project: f.project.path))
    try await waitForSync { try await watcher.status().projects.first?.phase == .blocked }
    let receipt = try #require(await watcher.status().projects.first)
    #expect(receipt.message.contains("suspended") && !receipt.message.contains("private details"))
    #expect(await api.commits.isEmpty)
    await api.release()
    try await waitForSync { try await watcher.status().projects.first?.phase == .saved }
    #expect(await api.commits.count == 1)
    await watcher.shutdown()
  }

  @Test func staleParentAndInvalidRequestsNeverSendSource() async throws {
    for fault in [ProjectStub.Fault.conflict, .impossiblePlan] {
      let f = try SourceFixture()
      defer { f.close() }
      let api = ProjectStub(fault)
      let watcher = try await f.watcher(api)
      _ = try await watcher.start(.init(project: f.project.path))
      try await waitForSync { try await watcher.status().projects.first?.phase == .blocked }
      let receipt = try #require(await watcher.status().projects.first)
      #expect(receipt.generation == 0 && !receipt.message.contains("private server diagnostics"))
      #expect(await api.commits.isEmpty)
      await watcher.shutdown()
    }
  }

  @Test func delayedCommitCanWinAfterAnEmptyStatusWithoutLosingTheNewerEdit() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.lateCommit)
    let first = try await f.watcher(api)
    let id = try await first.start(.init(project: f.project.path)).id
    try await waitForSync { await !api.commits.isEmpty }
    await first.shutdown()
    let predecessor = try #require(f.journal().read()[id]?.pending)
    try Data("newer source".utf8).write(to: f.agent, options: .atomic)
    let latest = try await ProjectSourceRoot(path: f.project.path).capture()
    let next = try await f.watcher(api)
    try await waitForSync { await api.commits.contains { $0.treeSha256 == latest.tree } }
    await next.shutdown()
    let journal = try #require(f.journal().read()[id])
    #expect(journal.unresolved == [predecessor])
    #expect(journal.pending?.tree == latest.tree)
    #expect(journal.pending?.dispatched == true)
    await api.release()
    let recovered = try await f.watcher(api)
    try await waitForSync { try await recovered.status().projects.first?.generation == 2 }
    let result = try #require(f.journal().read()[id])
    #expect(result.tree == latest.tree && result.unresolved == nil && result.pending == nil)
    #expect(await api.commits.last?.baseGeneration == 1)
    #expect(await api.commits.last?.requestId != journal.pending?.requestId.uuidString.lowercased())
    await recovered.shutdown()
  }

  @Test func pauseUsesOneDurableRequestEvenIfItsReplyWasLost() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.lostPause)
    let first = try await f.watcher(api)
    let id = try await first.start(.init(project: f.project.path, preview: true)).id
    try await waitForSync { try await first.status().projects.first?.generation == 1 }
    _ = try await first.stop(id)
    try await waitForSync { await !api.pauseAttempts.isEmpty }
    await first.shutdown()
    let requestID = try #require(f.journal().read()[id]?.pauseID)
    await api.release()
    let next = try await f.watcher(api)
    try await waitForSync { try await next.status().projects.first?.phase == .stopped }
    #expect(try await next.status().projects.first?.generation == 2)
    #expect(await api.pauseAttempts.count >= 2)
    #expect(await api.pauseAttempts.allSatisfy { $0 == requestID })
    #expect(await api.pauses == 1)
    #expect(try f.journal().read()[id]?.pauseID == nil)
    _ = try await next.start(.init(project: f.project.path, preview: true))
    try await waitForSync { try await next.status().projects.first?.generation == 3 }
    _ = try await api.pauseProject(id, requestID: requestID)
    #expect(try await api.projectStatus(id).previewState == "queued")
    await next.shutdown()
  }

  @Test(arguments: [ProjectWriter.State.released, .active, .current, .revoked])
  func stopAfterLostHandoffConfirmationRetiresOnlyTheOldWriter(state: ProjectWriter.State) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.none)
    let watcher = try await f.watcher(api)
    let id = try await watcher.start(.init(project: f.project.path, preview: true)).id
    try await waitForSync { try await watcher.status().projects.first?.phase == .saved }
    let tree = try #require(f.journal().read()[id]?.tree)
    let claimed = state == .current || state == .active
    let binding = ProjectWriter(
      state: state, generation: claimed ? 3 : 2, savedGeneration: 1, treeSha256: tree,
      writerGeneration: claimed ? 3 : 0)
    await api.refusePause(status: state == .current ? 409 : 403, writer: binding)
    _ = try await watcher.stop(id)
    try await waitForSync { try await watcher.status().projects.first?.phase == .stopped }
    await watcher.shutdown()
    let stopped = try #require(f.journal().read()[id])
    #expect(stopped.released == true && stopped.pauseID == nil && stopped.previewState == nil)
    #expect(stopped.writerGeneration == nil && stopped.generation == 1)
    #expect(!stopped.message.contains("private server diagnostics"))
    #expect(await api.pauseAttempts.count == 1)
    #expect(await api.pauses == 0)
    let restarted = try await f.watcher(api)
    await #expect(throws: WorkspaceError.self) {
      _ = try await restarted.start(.init(project: f.project.path))
    }
    if state == .current {
      _ = try await restarted.handoff(
        .init(id: id, action: .claim, generation: 3, treeSha256: tree, project: f.project.path))
      let linked = try #require(f.journal().read()[id])
      #expect(linked.writerGeneration == 3 && linked.phase == .stopped && !linked.preview)
    }
    await restarted.shutdown()
  }

  @Test(arguments: [false, true])
  func refusedPauseStillRetriesUnlessWriterChangeIsConfirmed(unavailable: Bool) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.none)
    let watcher = try await f.watcher(api)
    let id = try await watcher.start(.init(project: f.project.path)).id
    try await waitForSync { try await watcher.status().projects.first?.phase == .saved }
    let tree = try #require(f.journal().read()[id]?.tree)
    let binding = ProjectWriter(
      state: .current, generation: 1, savedGeneration: 1, treeSha256: tree, writerGeneration: 0)
    await api.refusePause(status: 409, writer: unavailable ? nil : binding)
    _ = try await watcher.stop(id)
    try await waitForSync { await api.writerReads >= 2 }
    let stopping = try #require(f.journal().read()[id])
    #expect(stopping.phase == .stopping && stopping.released != true)
    #expect(!stopping.message.contains("private server diagnostics"))
    let requestID = try #require(stopping.pauseID)
    await api.release()
    try await waitForSync { try await watcher.status().projects.first?.phase == .stopped }
    #expect(await api.pauseAttempts.allSatisfy { $0 == requestID })
    #expect(await api.pauses == 1)
    #expect(try f.journal().read()[id]?.released != true)
    await watcher.shutdown()
  }

  @Test func stopFencesPendingPlanAndSurvivesRestart() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let api = ProjectStub(.delayed)
    let watcher = try await f.watcher(api)
    let id = try await watcher.start(.init(project: f.project.path, preview: true)).id
    try await waitForSync { await !api.plans.isEmpty }
    let stop = try await watcher.stop(id)
    #expect(stop.phase == .stopping)
    await api.release()
    try await waitForSync { try await watcher.status().projects.first?.phase == .stopped }
    await watcher.shutdown()
    let restored = try await f.watcher(api)
    #expect(try await restored.status().projects.first?.phase == .stopped)
    #expect(await api.commits.isEmpty)
    #expect(await api.pauses == 1)
    await restored.shutdown()
  }
}
