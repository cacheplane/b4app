import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

@Suite(.serialized) struct DeploymentServiceTests {
  @Test func customAgentNamedHelloNeverReceivesASamplePrompt() async throws {
    try await exercise(customOnly: true) { trial in
      let request = try await trial.review()
      let plan = try await trial.service.status(id: request.id)
      #expect(plan.profile == .project && plan.graphs.count == 1)
      #expect(plan.graphs[0].route == "/hello#agent" && plan.graphs[0].probe == nil)
      _ = try await trial.service.submit(request)
      let ready = try await trial.waitFor(.ready)
      #expect(ready.assistantID == trial.cloud.assistant && ready.canCleanup)
      await trial.restart()
      _ = try await trial.service.reconcile(id: request.id)
      let restored = try await trial.waitFor(.ready)
      #expect(restored.graphs == ready.graphs)
      #expect(await trial.cloud.threads.isEmpty)
      #expect(await trial.cloud.actions == [.create, .publish, .discover, .discover])
    }
  }

  @Test func threeGraphsRecoverOneLostResponseAndKeepDistinctAssistants() async throws {
    try await exercise(.lostLast, multi: true) { trial in
      let request = try await trial.review()
      let plan = try await trial.service.status(id: request.id)
      #expect(plan.profile == .project)
      #expect(plan.graphs.map(\.route) == plan.inspection.graphs)
      #expect(plan.graphs.map(\.graphID) == ["hello", "ops_striage_utoday", "release-notes"])
      #expect(plan.graphs.map(\.probe) == [.hello, nil, .releaseNotes])
      _ = try await trial.service.submit(request)
      let before = try await trial.waitFor(.unconfirmed)
      #expect(before.graphs.map(\.assistantID) == [trial.cloud.assistant, trial.cloud.triage, nil])
      #expect(
        await trial.cloud.actions == [.create, .publish, .discover, .discover, .discover, .invoke, .invoke])
      try FileManager.default.moveItem(
        at: trial.root.appending(path: "stage"), to: trial.root.appending(path: "moved"))
      await trial.restart()
      #expect(try await trial.service.submit(request) == before)
      _ = try await trial.service.reconcile(id: request.id)
      let after = try await trial.waitFor(.ready)
      #expect(after.canCleanup && after.canReconcile && !after.canSubmit)
      #expect(after.deploymentID == before.deploymentID && after.revisionID == before.revisionID)
      #expect(after.assistantID == nil)
      #expect(
        after.graphs.map(\.assistantID) == [trial.cloud.assistant, trial.cloud.triage, trial.cloud.notes])
      let threads = await trial.cloud.threads
      #expect(threads.count == 4 && Set(threads).count == 2)
      #expect(Array(threads.prefix(2)) == Array(threads.suffix(2)))
      #expect(
        await trial.cloud.actions == [
          .create, .publish, .discover, .discover, .discover, .invoke, .invoke,
          .discover, .discover, .discover, .recover, .recover,
        ])
      _ = try await trial.service.cleanup(id: request.id)
      _ = try await trial.waitFor(.removed)
    }
  }

  @Test func reusedOrChangedAssistantCannotCompleteAProject() async throws {
    try await exercise(.duplicateAssistant, multi: true) { trial in
      let request = try await trial.review()
      _ = try await trial.service.submit(request)
      let failed = try await trial.waitFor(.failed)
      #expect(failed.canCleanup && !failed.canSubmit)
      #expect(await trial.cloud.actions == [.create, .publish, .discover, .discover])
    }
    try await exercise(.changedAssistant, multi: true) { trial in
      let request = try await trial.review()
      _ = try await trial.service.submit(request)
      let initial = try await trial.waitFor(.ready)
      _ = try await trial.service.reconcile(id: request.id)
      let failed = try await trial.waitFor(.failed)
      #expect(failed.graphs == initial.graphs)
      #expect(await trial.cloud.actions.filter { $0 == .invoke }.count == 2)
    }
  }

  @Test func duplicateClicksAndRestartUseTheOriginalReceipt() async throws {
    try await exercise { trial in
      let request = try await trial.review()
      let accepted = try await trial.service.submit(request)
      #expect(accepted.id == request.id)
      #expect(try await trial.service.submit(request).id == request.id)
      let verified = try await trial.waitFor(.verified)
      #expect(verified.deploymentID == trial.cloud.deployment)
      #expect(verified.revisionID == trial.cloud.revision)
      #expect(verified.assistantID == trial.cloud.assistant)
      #expect(try trial.db.deployment(id: request.id)?.receipt == verified)
      await trial.restart()
      #expect(try await trial.service.submit(request) == verified)
      #expect(try await trial.service.list().receipts == [verified])
      let changed = DeploymentSubmit.Params(id: request.id, stageSha256: String(repeating: "a", count: 64))
      let refusal = await #expect(throws: WorkspaceError.self) { try await trial.service.submit(changed) }
      #expect(refusal?.code == .identityChanged)
      #expect(await trial.cloud.actions == [.create, .publish, .invoke])
      let text = String(decoding: try JSONCoding.encoder.encode(verified), as: UTF8.self)
      #expect(!text.contains("fixture-private-"))
      #expect(!text.contains(trial.root.path))

      _ = try await trial.service.cleanup(id: request.id)
      let removed = try await trial.waitFor(.removed)
      #expect(!removed.canCleanup)
      #expect(await trial.cloud.actions == [.create, .publish, .invoke, .remove])
    }
  }

  @Test func ownerRefusalDoesNotContactTheProvider() async throws {
    try await exercise(approve: false) { trial in
      let request = try await trial.review()
      let refusal = await #expect(throws: WorkspaceError.self) { try await trial.service.submit(request) }
      #expect(refusal?.code == .authRequired)
      #expect(await trial.cloud.untouched)
    }
  }

  @Test func accountDeletionRemovesKeysWithoutDeletingHostedResources() async throws {
    try await exercise { trial in
      let request = try await trial.review()
      _ = try await trial.service.submit(request)
      _ = try await trial.waitFor(.verified)
      let record = try #require(try trial.db.deployment(id: request.id))
      let keys = ["control", "model", "owner", "peer"].map { purpose in
        let version = ["control", "model"].contains(purpose) ? record.credentialVersion : record.threadID
        return SecretRef(rawValue: "secret:deploy/fixture/\(version.uuidString)/\(purpose)")!
      }
      for key in keys { #expect(try await trial.secrets.read(key) != nil) }
      await trial.service.forgetAccountSecrets()
      for key in keys { #expect(try await trial.secrets.read(key) == nil) }
      #expect(await trial.cloud.actions == [.create, .publish, .invoke])
    }
  }

  @Test func disconnectFencesPendingPlansAndRetainsLocalHistory() async throws {
    try await exercise { trial in
      let request = try await trial.review()
      let plan = try await trial.service.status(id: request.id)
      _ = try await trial.service.disconnect(.init(workspaceID: plan.workspaceID))
      #expect(try await trial.service.list().receipts == [plan])
      await #expect(throws: WorkspaceError.self) { try await trial.service.submit(request) }
      try await trial.configure(suffix: "reconnected")
      await #expect(throws: WorkspaceError.self) { try await trial.service.submit(request) }
      #expect(await trial.cloud.untouched)
    }
  }

  @Test func rotatedCredentialsInvalidateTheReview() async throws {
    try await exercise { trial in
      let request = try await trial.review()
      try await trial.configure(suffix: "rotated")
      await #expect(throws: WorkspaceError.self) { try await trial.service.submit(request) }
      #expect(await trial.cloud.untouched)
    }
  }

  @Test func editedStageCannotBeSubmittedUnderTheOriginalDigest() async throws {
    try await exercise { trial in
      let request = try await trial.review()
      try Data("changed".utf8).write(to: trial.root.appending(path: "stage/src/app/hello/index.ts"))
      await #expect(throws: WorkspaceError.self) { try await trial.service.submit(request) }
      #expect(await trial.cloud.untouched)
    }
  }

  @Test func lostPublishResponseCannotBeReplacedWithTheLatestRevision() async throws {
    try await exercise(.lostPublish) { trial in
      let request = try await trial.review()
      _ = try await trial.service.submit(request)
      let unknown = try await trial.waitFor(.unconfirmed)
      #expect(unknown.deploymentID == trial.cloud.deployment)
      #expect(unknown.revisionID == nil)
      await trial.restart()
      _ = try await trial.service.reconcile(id: request.id)
      let after = try await trial.waitFor(.unconfirmed)
      #expect(after.revisionID == nil)
      #expect(await trial.cloud.actions == [.create, .publish])
    }
  }

  @Test func driftRetainsThePinnedRevisionAndNeverInvokesAnother() async throws {
    try await exercise(.drift) { trial in
      let request = try await trial.review()
      _ = try await trial.service.submit(request)
      let unknown = try await trial.waitFor(.unconfirmed)
      #expect(unknown.revisionID == trial.cloud.revision)
      #expect(unknown.assistantID == nil)
      #expect(await trial.cloud.actions == [.create, .publish])
    }
  }

  @Test func incompleteAccessEvidenceFailsAndRetainsTheResource() async throws {
    try await exercise(.accessGap) { trial in
      let request = try await trial.review()
      _ = try await trial.service.submit(request)
      let failed = try await trial.waitFor(.failed)
      #expect(failed.deploymentID == trial.cloud.deployment)
      #expect(failed.canCleanup)
      #expect(await trial.cloud.actions == [.create, .publish, .invoke])
    }
  }

  @Test func interruptedVerificationRecoversTheSameThreadWithoutInvokingAgain() async throws {
    try await exercise(.lostSmoke) { trial in
      let request = try await trial.review()
      _ = try await trial.service.submit(request)
      _ = try await trial.waitFor(.unconfirmed)
      let original = try #require(try trial.db.deployment(id: request.id))
      #expect(original.verificationStarted)
      await trial.restart()
      _ = try await trial.service.reconcile(id: request.id)
      let verified = try await trial.waitFor(.verified)
      #expect(verified.revisionID == trial.cloud.revision)
      #expect(await trial.cloud.threads == [original.threadID, original.threadID])
      #expect(await trial.cloud.actions == [.create, .publish, .invoke, .recover])
    }
  }

  @Test func signOutFencesALateVerificationResponse() async throws {
    try await exercise(.signOut) { trial in
      let request = try await trial.review()
      _ = try await trial.service.submit(request)
      try await wait { trial.gate.isClosing }
      await trial.service.shutdown()
      let record = try #require(try trial.db.deployment(id: request.id))
      #expect(record.verificationStarted)
      #expect(record.receipt.phase != .verified)
      #expect(record.receipt.assistantID == nil)
      #expect(await trial.cloud.actions == [.create, .publish, .invoke])
      await trial.restart()
      try await trial.service.recoverInterrupted()
      let interrupted = try await trial.service.status(id: request.id)
      #expect(interrupted.phase == .unconfirmed && interrupted.canReconcile)
      #expect(interrupted.revisionID == trial.cloud.revision)
      #expect(await trial.cloud.actions == [.create, .publish, .invoke])
    }
  }
}

private func wait(_ condition: () async throws -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(30)
  while try await !condition() {
    guard ContinuousClock.now < deadline else {
      throw WorkspaceError(.internalError, "Timed out waiting for the deployment observer.")
    }
    try await Task.sleep(for: .milliseconds(10))
  }
}

private func exercise(
  _ fault: TestDeploymentCloud.Fault = .none, approve: Bool = true, multi: Bool = false,
  customOnly: Bool = false,
  _ body: (DeploymentTrial) async throws -> Void
) async throws {
  let db = try WorkspaceDatabase.temporary()
  defer { try? db.close() }
  let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  if multi || customOnly {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try DeploymentArchiveTests.project(at: root.appending(path: "stage"), customOnly: customOnly).write(
      to: root.appending(path: "report.json"))
  } else {
    try FileManager.default.copyItem(at: base.appending(path: "Fixtures/deployments/hello-v2"), to: root)
  }
  let trial = DeploymentTrial(db: db, root: root, fault: fault, approve: approve)
  do {
    try await body(trial)
  } catch {
    await trial.service.shutdown()
    throw error
  }
  await trial.service.shutdown()
}

private final class DeploymentTrial {
  let root: URL
  let db: WorkspaceDatabase
  let cloud: TestDeploymentCloud
  let gate = ScopeGate()
  let secrets = MemorySecretStore()
  let workspace = UUID()
  let id = UUID()
  private(set) var service: DeploymentService

  init(db: WorkspaceDatabase, root: URL, fault: TestDeploymentCloud.Fault, approve: Bool) {
    self.root = root
    self.db = db
    cloud = TestDeploymentCloud(db: db, id: id, gate: gate, fault: fault)
    service = DeploymentService(
      database: db, secrets: secrets, gate: gate, account: "fixture", cloud: cloud,
      approve: { _ in approve }, pollInterval: .milliseconds(5))
  }

  func restart() async {
    await service.shutdown()
    service = DeploymentService(
      database: db, secrets: secrets, gate: ScopeGate(), account: "fixture", cloud: cloud,
      approve: { _ in true }, pollInterval: .milliseconds(5))
  }

  func configure(suffix: String) async throws {
    _ = try await service.configure(
      .init(
        workspaceID: workspace, apiKey: "fixture-private-control-\(suffix)",
        modelKey: "fixture-private-model-\(suffix)"))
  }

  func review() async throws -> DeploymentSubmit.Params {
    try await configure(suffix: "initial")
    let plan = try await service.plan(
      .init(
        stage: root.appending(path: "stage").path, report: root.appending(path: "report.json").path,
        workspaceID: workspace, name: "fixture"), id: id)
    try #require(plan.id == id && plan.canSubmit)
    return DeploymentSubmit.Params(id: id, stageSha256: plan.inspection.stageSha256)
  }

  func waitFor(_ phase: DeploymentPhase) async throws -> DeploymentReceipt {
    try await wait {
      let status = try await self.service.status(id: self.id)
      if status.phase == phase { return true }
      switch status.phase {
      case .verified, .ready, .failed, .removed:
        throw WorkspaceError(.internalError, "Expected \(phase), observed \(status.phase).")
      default: return false
      }
    }
    return try await service.status(id: id)
  }
}

/// The real ledger must already contain the intent each time the provider is called.
/// A lost response changes remote state, just as it could after the real request.
private actor TestDeploymentCloud: DeploymentCloud {
  enum Fault {
    case none, lostPublish, drift, accessGap, lostSmoke, signOut, lostLast, duplicateAssistant,
      changedAssistant
  }
  enum Action { case create, publish, invoke, discover, recover, remove }

  private let db: WorkspaceDatabase
  private let id: UUID
  private let gate: ScopeGate
  private let fault: Fault
  let deployment = UUID()
  let revision = UUID()
  let assistant = UUID()
  let triage = UUID()
  let notes = UUID()
  private var exists = false
  private var published = false
  private var reads = 0
  private(set) var actions: [Action] = []
  private(set) var threads: [UUID] = []
  var untouched: Bool { reads == 0 && actions.isEmpty }

  init(db: WorkspaceDatabase, id: UUID, gate: ScopeGate, fault: Fault) {
    self.db = db
    self.id = id
    self.gate = gate
    self.fault = fault
  }

  private var snapshot: CloudSnapshot? {
    guard exists else { return nil }
    let serving = published ? (fault == .drift ? UUID() : revision) : nil
    return CloudSnapshot(
      id: deployment, latest: serving, active: serving, failed: false,
      endpoint: URL(string: "https://fixture.invalid"))
  }

  func lookup(_ destination: CloudDestination) async throws -> CloudSnapshot? {
    reads += 1
    return snapshot
  }

  func create(_ destination: CloudDestination) async throws -> UUID {
    actions.append(.create)
    let intent = try #require(try db.deployment(id: id))
    #expect(intent.receipt.phase == .submitting)
    #expect(intent.receipt.workspaceID == destination.workspaceID)
    #expect(intent.checkedVacant)
    exists = true
    return deployment
  }

  func publish(
    _ destination: CloudDestination, id: UUID, archive: Data, bindings: CloudBindings
  ) async throws -> UUID {
    actions.append(.publish)
    let intent = try #require(try db.deployment(id: self.id))
    #expect(intent.receipt.phase == .uploading)
    #expect(intent.receipt.deploymentID == deployment)
    #expect(id == deployment)
    #expect(archive.starts(with: [0x1F, 0x8B]))
    published = true
    if fault == .lostPublish { throw CloudFailure.unavailable }
    return revision
  }

  func inspect(_ destination: CloudDestination, id: UUID) async throws -> CloudSnapshot? {
    reads += 1
    #expect(id == deployment)
    return snapshot
  }

  func discover(
    _ destination: CloudDestination, revision: LangSmithDeployment.Revision,
    bindings: CloudBindings, graphID: String
  ) async throws -> UUID {
    let repeated = actions.contains(.invoke)
    actions.append(.discover)
    if graphID == "hello" { return assistant }
    if graphID == "release-notes" { return notes }
    #expect(graphID == "ops_striage_utoday")
    #expect(bindings.modelKey.isEmpty)
    #expect(revision.revisionId == self.revision)
    if fault == .duplicateAssistant { return assistant }
    if repeated && fault == .changedAssistant { return UUID() }
    return triage
  }

  func verify(
    _ destination: CloudDestination, revision: LangSmithDeployment.Revision, bindings: CloudBindings,
    marker: UUID, threadID: UUID, recover: Bool
  ) async throws -> LangSmithDeployment.Smoke {
    actions.append(recover ? .recover : .invoke)
    threads.append(threadID)
    let intent = try #require(try db.deployment(id: id))
    #expect(intent.verificationStarted)
    #expect(intent.receipt.revisionID == self.revision)
    #expect(revision.deploymentId == deployment)
    #expect(revision.revisionId == self.revision)
    let route = "/\(destination.profile.rawValue)#agent"
    let witness = try #require(intent.witness(for: route))
    #expect(intent.hasStarted(route))
    #expect(marker == witness.marker && threadID == witness.threadID)
    let assistant = destination.profile == .releaseNotes ? notes : self.assistant
    if fault == .lostLast && !recover && destination.profile == .releaseNotes {
      throw CloudFailure.unavailable
    }
    if fault == .lostSmoke && !recover { throw CloudFailure.unavailable }
    if fault == .signOut { gate.close() }
    var denied = Set(LangSmithDeployment.AccessProbe.allCases)
    if fault == .accessGap { denied.remove(.unrelatedReadThread) }
    return .init(
      discovered: [assistant], invoked: assistant, marker: marker, authenticated: true,
      toolObserved: true, replyVerified: true, denied: denied)
  }

  func remove(_ destination: CloudDestination, id: UUID) async throws {
    actions.append(.remove)
    #expect(id == deployment)
    #expect(try db.deployment(id: self.id)?.cleanupStarted == true)
    exists = false
  }
}
