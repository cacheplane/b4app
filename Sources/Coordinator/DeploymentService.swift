import Foundation
import LocalAuthentication
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

/// Jobs survive a client disconnect. One service belongs to one admitted account.
actor DeploymentService {
  typealias Approval = @Sendable (String) async -> Bool
  private let database: WorkspaceDatabase
  private let secrets: any SecretStore
  private let gate: ScopeGate
  private let account: String
  private let cloud: any DeploymentCloud
  private let approve: Approval
  private let connection: LangSmithConnection
  private var changingProfile = false
  private var disconnecting: UUID?
  private static let busy = WorkspaceError(.workRunning, "Finish the current workspace operation.")
  private let pollInterval: Duration
  private var workers: [UUID: Task<Void, Never>] = [:]
  private var confirming = Set<UUID>()
  private var closed = false
  private let buildProject: DeploymentProject.Build
  private var localBuild: Task<DeploymentPacked, Error>?
  private var packing = false
  private static let changed = WorkspaceError(.identityChanged, "Review the package and bindings again.")
  private static let missing = WorkspaceError(
    .credentialRejected, "Configure this workspace and review again.")

  init(
    database: WorkspaceDatabase, secrets: any SecretStore, gate: ScopeGate, account: String,
    cloud: any DeploymentCloud = LangSmithCloud(),
    connection: LangSmithConnection = LangSmithConnection(),
    approve: @escaping Approval = DeploymentService.confirmOwner,
    environment: [String: String] = [:], buildProject: DeploymentProject.Build? = nil,
    pollInterval: Duration = .seconds(5)
  ) {
    self.database = database
    self.secrets = secrets
    self.gate = gate
    self.account = account
    self.cloud = cloud
    self.connection = connection
    self.approve = approve
    self.pollInterval = pollInterval
    let packager = DeploymentPackager(environment: environment)
    self.buildProject =
      buildProject ?? { project, stage in
        try await packager.run(project: project, stage: stage)
      }
  }

  static func confirmOwner(_ reason: String) async -> Bool {
    let context = LAContext()
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
  }

  /// A process restart loses outstanding tasks. Keep the pinned receipts
  /// and require explicit reconciliation before any more work.
  func recoverInterrupted() throws {
    try checkOpen()
    for var record in try database.deployments() where workers[record.receipt.id] == nil {
      switch record.receipt.phase {
      case .submitting, .uploading, .deploying, .verifying, .removing:
        try advance(
          &record, .unconfirmed, "Deployment monitoring stopped. Reconcile to check the original attempt.")
      default: continue
      }
    }
  }

  func shutdown() {
    closed = true
    localBuild?.cancel()
    for worker in workers.values { worker.cancel() }
  }

  /// Permanent account deletion has already succeeded upstream. Do not issue
  /// provider mutations during sign-out or remove another account's keys.
  func forgetAccountSecrets() async {
    shutdown()
    for version in (try? database.deploymentCredentialVersions()) ?? [] {
      _ = try? await secrets.remove(ref(version, "control"))
      _ = try? await secrets.remove(ref(version, "model"))
    }
    for record in (try? database.deployments()) ?? [] {
      _ = try? await secrets.remove(ref(record.threadID, "owner"))
      _ = try? await secrets.remove(ref(record.threadID, "peer"))
    }
  }

  private func checkOpen() throws {
    guard !closed, !gate.isClosing, !Task.isCancelled else {
      throw WorkspaceError(.signedOut, "This account is closed.")
    }
  }

  private func read(_ id: UUID) throws -> DeploymentRecord {
    try checkOpen()
    guard let record = try database.deployment(id: id) else {
      throw WorkspaceError(.notFound, "No such deployment in this account.")
    }
    return record
  }

  func status(id: UUID) throws -> DeploymentReceipt { try read(id).receipt }

  func list() throws -> DeploymentListing {
    try checkOpen()
    return try .init(
      receipts: database.deployments().map(\.receipt), workspaceIDs: database.deploymentWorkspaces())
  }

  private func ref(_ version: UUID, _ purpose: String) -> SecretRef {
    SecretRef(rawValue: "secret:deploy/\(account)/\(version.uuidString)/\(purpose)")!
  }

  /// Serialize profile changes across the native prompts, Keychain waits and provider reads.
  /// A late connection attempt must never revive a disconnected binding.
  private func beginProfileChange() throws {
    try checkOpen()
    guard !changingProfile else { throw Self.busy }
    changingProfile = true
  }

  func connect(_ params: DeploymentConnect.Params) async throws -> DeploymentConfigured {
    try beginProfileChange()
    defer { changingProfile = false }
    guard let control = await connection.prompt(.discover, gate) else { throw LangSmithConnection.canceled }
    let choices = try await connection.discover(
      key: control.value, workspace: params.workspaceID, authorize: checkOpen)
    try checkOpen()
    guard let model = await connection.prompt(.select(choices), gate) else {
      throw LangSmithConnection.canceled
    }
    guard let workspace = model.selection, choices.contains(where: { $0.id == workspace }),
      model.value.hasPrefix("sk-"), LangSmithCloud.validCredential(model.value)
    else { throw LangSmithConnection.rejected }
    try await connection.check(key: control.value, workspace: workspace, authorize: checkOpen)
    try checkOpen()
    let action = try database.deploymentCredentials(workspaceID: workspace) == nil ? "Save" : "Replace"
    guard
      await approve(
        "\(action) LangSmith and OpenAI keys on this Mac for B4 account \(account), US workspace \(workspace). Pending plans need a new review. No deployment will start."
      )
    else { throw LangSmithConnection.canceled }
    return try await store(.init(workspaceID: workspace, apiKey: control.value, modelKey: model.value))
  }

  /// Both local bindings must be present. Only the control credential leaves the Mac.
  func verify(_ params: DeploymentVerify.Params) async throws -> DeploymentConfigured {
    // A read may migrate a legacy item. Do not let it recreate a key after a rotation or disconnect.
    try beginProfileChange()
    defer { changingProfile = false }
    let workspace = params.workspaceID
    guard let version = try database.deploymentCredentials(workspaceID: workspace) else {
      throw WorkspaceError(.notFound, "No saved workspace.")
    }
    func authorize() throws {
      try checkOpen()
      guard disconnecting != workspace, try database.deploymentCredentials(workspaceID: workspace) == version
      else { throw Self.changed }
    }
    try authorize()
    let key = try await credential(version, "control")
    let model = try await credential(version, "model")
    guard key != model, LangSmithCloud.validCredential(model) else { throw Self.missing }
    _ = try await connection.discover(key: key, workspace: workspace, authorize: authorize)
    try await connection.check(key: key, workspace: workspace, authorize: authorize)
    try authorize()
    return params
  }

  func disconnect(_ params: DeploymentDisconnect.Params) async throws -> DeploymentConfigured {
    try beginProfileChange()
    defer { changingProfile = false; disconnecting = nil }
    let workspace = params.workspaceID
    guard let version = try database.deploymentCredentials(workspaceID: workspace) else {
      throw WorkspaceError(.notFound, "No saved workspace.")
    }
    guard
      await approve(
        "Remove both local keys for B4 account \(account), US workspace \(workspace)? Existing deployments stay online and may incur charges. Reconnect to manage them."
      )
    else { throw LangSmithConnection.canceled }
    try checkOpen()
    guard try database.deploymentCredentials(workspaceID: workspace) == version else { throw Self.changed }
    guard
      try !database.deployments().contains(where: {
        let id = $0.receipt.id
        return $0.receipt.workspaceID == workspace && (workers[id] != nil || confirming.contains(id))
      })
    else { throw Self.busy }
    disconnecting = workspace
    // Keep the version reachable for a retry if Keychain is locked or the process stops here.
    // Removing the control key first prevents a partial disconnect from authorizing a new job.
    do {
      try await secrets.removeAllCopies(ref(version, "control"))
      try await secrets.removeAllCopies(ref(version, "model"))
    } catch {
      throw WorkspaceError(.internalError, "Unlock Keychain and retry disconnecting.")
    }
    try checkOpen()
    guard try database.removeDeploymentCredentials(workspaceID: workspace, version: version)
    else { throw Self.changed }
    return params
  }

  func configure(_ params: DeploymentConfigure.Params) async throws -> DeploymentConfigured {
    try beginProfileChange()
    defer { changingProfile = false }
    return try await store(params)
  }

  private func store(_ params: DeploymentConfigure.Params) async throws -> DeploymentConfigured {
    try checkOpen()
    guard params.apiKey != params.modelKey,
      [params.apiKey, params.modelKey].allSatisfy({ value in
        (1...4096).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
      })
    else { throw Self.missing }
    let version = UUID()
    let api = ref(version, "control")
    let model = ref(version, "model")
    do {
      try await secrets.put(api, value: params.apiKey)
      try checkOpen()
      try await secrets.put(model, value: params.modelKey)
      try checkOpen()
      let previous = try database.deploymentCredentials(workspaceID: params.workspaceID)
      try database.setDeploymentCredentials(workspaceID: params.workspaceID, version: version)
      if let previous {
        _ = try? await secrets.remove(ref(previous, "control"))
        _ = try? await secrets.remove(ref(previous, "model"))
      }
    } catch {
      _ = try? await secrets.remove(api)
      _ = try? await secrets.remove(model)
      throw Self.missing
    }
    try checkOpen()
    return .init(workspaceID: params.workspaceID)
  }

  private func credential(_ version: UUID, _ purpose: String) async throws -> String {
    guard let value = try? await secrets.read(ref(version, purpose)), !value.isEmpty else {
      throw Self.missing
    }
    try checkOpen()
    return value
  }

  /// Local project execution requires separate trust from the later upload.
  /// Do not resolve any deployment credentials while building.
  func pack(_ params: DeploymentPack.Params) async throws -> DeploymentPacked {
    try checkOpen()
    guard !packing else { throw WorkspaceError(.ownedProcessConflict, "Finish the current package first.") }
    packing = true
    defer { packing = false; localBuild = nil }
    do {
      let project = try DeploymentProject(params)
      guard await approve(project.reason) else {
        throw WorkspaceError(.authRequired, "Mac owner approval was not granted.")
      }
      try checkOpen()
      let task = Task { [gate, buildProject] in
        try await project.publish(build: buildProject) {
          guard !gate.isClosing, !Task.isCancelled else {
            throw WorkspaceError(.signedOut, "This account is closed.")
          }
        }
      }
      localBuild = task
      let result = try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
      try checkOpen()
      return result
    } catch {
      let code = (error as? WorkspaceError)?.code ?? .protocolInvalid
      throw WorkspaceError(code, DeploymentFailure.describe(code, method: .deploymentPack))
    }
  }

  func plan(_ params: DeploymentPrepare.Params, id: UUID) async throws -> DeploymentReceipt {
    try checkOpen()
    guard params.name.wholeMatch(of: /[a-z][a-z0-9-]{1,26}[a-z0-9]/) != nil else {
      throw WorkspaceError(.protocolInvalid, "Choose a 3–28 character lowercase deployment prefix.")
    }
    let path = DeploymentInspect.Params(stage: params.stage, report: params.report)
    let package = try await DeploymentPackage.load(path)
    try checkOpen()
    let version = try database.deploymentCredentials(workspaceID: params.workspaceID)
    if let prior = try database.deployment(id: id) {
      guard prior.path == path, prior.receipt.workspaceID == params.workspaceID,
        String(prior.receipt.name.dropLast(17)) == params.name,
        prior.receipt.inspection == package.inspection,
        prior.receipt.graphs.map({ $0.probe }) == package.graphs.map({ $0.probe }),
        (prior.receipt.configured ? prior.credentialVersion : nil) == version
      else { throw Self.changed }
      return prior.receipt
    }
    let suffix = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16)
    let receipt = DeploymentReceipt(
      id: id, workspaceID: params.workspaceID, name: "\(params.name)-\(suffix)", phase: .planned,
      inspection: package.inspection, files: package.paths, configured: version != nil, updatedAt: Date(),
      message: version == nil
        ? "Configure LangSmith and OpenAI keys on this Mac, then create a new plan."
        : "Only submit trusted code. The project receives the model key at runtime.", graphs: package.graphs)
    let threadID = UUID()
    let single = package.graphs.count == 1
    let witnesses = package.markers.mapValues { DeploymentRecord.Witness(marker: $0, threadID: UUID()) }
    let record = DeploymentRecord(
      receipt: receipt, version: 0, path: path, credentialVersion: version ?? UUID(),
      marker: single ? package.markers.values.first : nil, threadID: threadID,
      witnesses: single ? nil : witnesses)
    guard try database.saveDeployment(record, replacing: nil) else { throw Self.changed }
    return receipt
  }

  private func advance(_ record: inout DeploymentRecord, _ phase: DeploymentPhase, _ message: String) throws {
    try checkOpen()
    var next = record
    next.version += 1
    next.receipt.phase = phase
    next.receipt.message = message
    next.receipt.updatedAt = Date()
    guard try database.saveDeployment(next, replacing: record.version) else { throw Self.changed }
    record = next
  }

  private func requireApproval(_ record: DeploymentRecord, deleting: Bool) async throws {
    let receipt = record.receipt
    let action =
      deleting
      ? "Delete this server and its linked tracing project"
      : "Upload trusted \(receipt.profile.title) code and bind the model key. \(receipt.probeDescription)"
    let reason = """
      \(action) in US workspace \(receipt.workspaceID.uuidString).
      \(receipt.name) · \(receipt.inspection.stageSha256)
      \(deleting ? "This permanently removes the hosted project and all its agents." : receipt.cost)
      """
    guard await approve(reason) else {
      throw WorkspaceError(.authRequired, "Mac owner approval was not granted.")
    }
    guard try read(receipt.id).version == record.version else { throw Self.changed }
  }

  private func currentVersion(_ receipt: DeploymentReceipt) throws -> UUID {
    try checkOpen()
    guard disconnecting != receipt.workspaceID else { throw Self.busy }
    guard let version = try database.deploymentCredentials(workspaceID: receipt.workspaceID) else {
      throw Self.missing
    }
    return version
  }

  private func destination(_ receipt: DeploymentReceipt) async throws -> CloudDestination {
    let version = try currentVersion(receipt)
    let key = try await credential(version, "control")
    return CloudDestination(
      workspaceID: receipt.workspaceID, name: receipt.name, apiKey: key,
      authorize: { [gate, database] in
        guard !Task.isCancelled, !gate.isClosing,
          try database.deploymentCredentials(workspaceID: receipt.workspaceID) == version
        else { throw CloudFailure.unavailable }
      }, expectedRevision: receipt.revisionID, profile: receipt.profile)
  }

  func submit(_ params: DeploymentSubmit.Params) async throws -> DeploymentReceipt {
    var record = try read(params.id)
    let receipt = record.receipt
    guard params.stageSha256 == receipt.inspection.stageSha256 else { throw Self.changed }
    guard receipt.phase == .planned else { return receipt }
    guard receipt.configured else { throw Self.missing }
    guard try currentVersion(receipt) == record.credentialVersion else { throw Self.changed }
    guard confirming.insert(receipt.id).inserted else { return receipt }
    defer { confirming.remove(receipt.id) }
    try await requireApproval(record, deleting: false)
    let package: DeploymentPackage
    do { package = try await DeploymentPackage.load(record.path) } catch { throw Self.changed }
    guard package.inspection == receipt.inspection, package.paths == receipt.files,
      package.graphs == receipt.graphs,
      package.graphs.allSatisfy({ graph in
        package.markers[graph.route] == record.witness(for: graph.route)?.marker
          && (graph.probe == nil) == (package.markers[graph.route] == nil)
      })
    else { throw Self.changed }
    let target = try await destination(receipt)
    let model = try await credential(record.credentialVersion, "model")
    let bindings = CloudBindings(
      modelKey: model, owner: UUID().uuidString + UUID().uuidString,
      peer: UUID().uuidString + UUID().uuidString)
    let owner = ref(record.threadID, "owner")
    let peer = ref(record.threadID, "peer")
    do {
      try await secrets.put(owner, value: bindings.owner)
      try await secrets.put(peer, value: bindings.peer)
      guard try currentVersion(receipt) == record.credentialVersion else { throw Self.changed }
      try advance(&record, .submitting, "Checking the destination before creating a private server.")
    } catch {
      _ = try? await secrets.remove(owner)
      _ = try? await secrets.remove(peer)
      throw Self.changed
    }
    start(record, job: .submit(target, bindings, package.archive))
    return record.receipt
  }

  /// Recovery carries no bytes or permission to repeat create, publish or delete.
  func reconcile(id: UUID) async throws -> DeploymentReceipt {
    var record = try read(id)
    guard record.receipt.canReconcile, workers[id] == nil, confirming.insert(id).inserted else {
      return record.receipt
    }
    defer { confirming.remove(id) }
    let target = try await destination(record.receipt)
    let phase: DeploymentPhase = record.cleanupStarted ? .removing : .deploying
    try advance(&record, phase, "Checking only the original attempt in LangSmith.")
    start(record, job: .observe(target))
    return record.receipt
  }

  func cleanup(id: UUID) async throws -> DeploymentReceipt {
    var record = try read(id)
    guard record.receipt.canCleanup, let server = record.receipt.deploymentID,
      workers[id] == nil, confirming.insert(id).inserted
    else { return record.receipt }
    defer { confirming.remove(id) }
    try await requireApproval(record, deleting: true)
    let target = try await destination(record.receipt)
    record.cleanupStarted = true
    try advance(&record, .removing, "Removing the confirmed server and linked tracing project.")
    start(record, job: .remove(target, server))
    return record.receipt
  }

  private enum Job: Sendable {
    case submit(CloudDestination, CloudBindings, Data)
    case observe(CloudDestination)
    case remove(CloudDestination, UUID)
  }

  private func start(_ record: DeploymentRecord, job: Job) {
    workers[record.receipt.id] = Task {
      defer { workers[record.receipt.id] = nil }
      do { try gate.enter() } catch { return }
      defer { gate.leave() }
      await run(record, job: job)
    }
  }

  private func run(_ original: DeploymentRecord, job: Job) async {
    var record = original
    do {
      try checkOpen()
      let destination: CloudDestination
      switch job {
      case .submit(let target, let bindings, let archive):
        destination = target
        guard try await cloud.lookup(target) == nil else {
          try advance(&record, .failed, "A server already uses this name. No changes made.")
          return
        }
        guard try currentVersion(record.receipt) == record.credentialVersion else { throw Self.changed }
        record.checkedVacant = true
        try advance(&record, .submitting, "Creating a private Small Serverless deployment.")
        let server = try await cloud.create(target)
        record.receipt.deploymentID = server
        try advance(&record, .uploading, "Uploading the reviewed files to the new server.")
        guard try currentVersion(record.receipt) == record.credentialVersion else { throw Self.changed }
        let revision = try await cloud.publish(target, id: server, archive: archive, bindings: bindings)
        record.receipt.revisionID = revision
        try advance(&record, .deploying, "Waiting for the submitted revision to become active.")
      case .observe(let target):
        destination = target
      case .remove(let target, let server):
        destination = target
        if let live = try await cloud.inspect(target, id: server) {
          guard live.id == server, live.latest == record.receipt.revisionID,
            live.active == nil || live.active == record.receipt.revisionID
          else { throw CloudFailure.drift }
          try checkOpen()
          try await cloud.remove(target, id: server)
        }
      }
      try await observe(&record, destination)
    } catch {
      guard !gate.isClosing, !closed, !Task.isCancelled else { return }
      let outcome: (DeploymentPhase, String)
      switch error {
      case CloudFailure.verification:
        outcome = (.failed, "The hosted agent or access checks failed. Inspect or remove this server.")
      case CloudFailure.refused where !record.cleanupStarted:
        outcome = (.failed, "LangSmith refused the operation. Check credentials and any allocated resources.")
      case CloudFailure.drift:
        outcome = (
          .unconfirmed,
          "The server or revision could not be matched. Check LangSmith before taking further action."
        )
      default:
        outcome = (
          .unconfirmed, "The provider outcome is uncertain. Reconcile this attempt before starting another."
        )
      }
      try? advance(&record, outcome.0, outcome.1)
    }
  }

  private func observe(_ record: inout DeploymentRecord, _ destination: CloudDestination) async throws {
    guard let id = record.receipt.deploymentID else {
      // No acknowledged create. A matching name merits manual inspection,
      // but can never grant rights to upload to or delete that server.
      let found = try await cloud.lookup(destination)
      try advance(
        &record, .unconfirmed,
        found == nil
          ? "No matching server was found. No create was retried."
          : "A name match without a creation receipt needs review in LangSmith. No remote change made.")
      return
    }
    for attempt in 0..<180 {
      if attempt != 0 { try await Task.sleep(for: pollInterval) }
      try checkOpen()
      let server = try await cloud.inspect(destination, id: id)
      try checkOpen()
      if record.cleanupStarted {
        if server == nil {
          try advance(
            &record, .removed,
            "Server removal confirmed. Separate tracing environments may remain in LangSmith.")
          _ = try? await secrets.remove(ref(record.threadID, "owner"))
          _ = try? await secrets.remove(ref(record.threadID, "peer"))
          return
        }
        if attempt >= 11 { throw CloudFailure.unavailable }
        continue
      }
      guard let server, server.id == id, let revision = record.receipt.revisionID,
        server.latest == revision
      else { throw CloudFailure.drift }
      if server.failed {
        try advance(
          &record, .failed, "The submitted revision failed to build or start. Review LangSmith and clean up.")
        return
      }
      if let active = server.active, active != revision { throw CloudFailure.drift }
      guard server.active == revision, server.endpoint != nil else { continue }

      let owner = try await credential(record.threadID, "owner")
      let peer = try await credential(record.threadID, "peer")
      let proof = CloudBindings(modelKey: "", owner: owner, peer: peer)
      try await checkGraphs(
        &record, destination, revision: .init(deploymentId: id, revisionId: revision), bindings: proof)
      return
    }
    throw CloudFailure.unavailable
  }

  /// All graphs must belong to the same pinned revision. Before issuing any
  /// model call, commit its exact thread. On restart an already-started
  /// probe can only read that thread. The other routes keep their own intent.
  private func checkGraphs(
    _ record: inout DeploymentRecord, _ destination: CloudDestination,
    revision: LangSmithDeployment.Revision, bindings: CloudBindings
  ) async throws {
    let graphs = record.receipt.graphs
    guard !graphs.isEmpty, graphs.map(\.route) == record.receipt.inspection.graphs,
      Set(graphs.map(\.graphID)).count == graphs.count
    else { throw CloudFailure.verification }
    // Resolve the whole inventory before a single prompt. On recovery even
    // an assistant whose response went missing must retain its original ID.
    if graphs.count > 1 || graphs[0].probe == nil {
      try advance(&record, .verifying, "Checking each assistant and private access before any invocation.")
      var found: [String: UUID] = [:]
      var identities = Set<UUID>()
      for graph in graphs {
        try checkOpen()
        let id = try await cloud.discover(
          destination, revision: revision, bindings: bindings, graphID: graph.graphID)
        guard identities.insert(id).inserted, graph.assistantID == nil || graph.assistantID == id
        else { throw CloudFailure.verification }
        found[graph.route] = id
      }
      guard record.pinnedAssistants == nil || record.pinnedAssistants == found
      else { throw CloudFailure.verification }
      record.pinnedAssistants = found
      for (index, graph) in graphs.enumerated() where graph.probe == nil {
        record.receipt.graphs[index].assistantID = found[graph.route]
      }
      if graphs.count == 1 { record.receipt.assistantID = found[graphs[0].route] }
      try advance(&record, .verifying, "Confirmed the reviewed agent list and private access.")
    }
    for (index, graph) in graphs.enumerated() {
      try checkOpen()
      let progress = "Agent \(index + 1) of \(graphs.count)"
      guard let probe = graph.probe else { continue }
      guard probe != .project, graph.graphID == probe.rawValue,
        graph.route == "/\(probe.rawValue)#agent",
        let witness = record.witness(for: graph.route)
      else { throw CloudFailure.verification }
      let recover = record.hasStarted(graph.route)
      record.markStarted(graph.route)
      let status = recover ? "Checking the saved run." : "Checking access, tool use and the reply."
      try advance(&record, .verifying, "\(progress) · \(probe.title). \(status)")
      var target = destination
      target.profile = probe
      target.expectedAssistant = record.pinnedAssistants?[graph.route] ?? graph.assistantID
      let result = try await cloud.verify(
        target, revision: revision, bindings: bindings, marker: witness.marker,
        threadID: witness.threadID, recover: recover)
      guard result.matches(marker: witness.marker),
        target.expectedAssistant == nil || target.expectedAssistant == result.invoked
      else { throw CloudFailure.verification }
      record.receipt.graphs[index].assistantID = result.invoked
      if graphs.count == 1 { record.receipt.assistantID = result.invoked }
      // Save progress before any further provider request, including after
      // the last result if the service stops before the final state change.
      try advance(&record, .verifying, "\(progress) · Check passed.")
    }
    let invoked = graphs.compactMap(\.probe).count
    if invoked == graphs.count {
      try advance(
        &record, .verified,
        "All \(graphs.count) agent checks passed, including saved replies, tools and private access.")
    } else {
      try advance(
        &record, .ready,
        "All \(graphs.count) assistants are available. Private access checks passed. \(invoked) of \(graphs.count) agents were invoked."
      )
    }
  }
}
