import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

/// One writer and at most one pending tree per project. Polling also rescans after
/// wake and dropped events. Network retries use the original durable operation ID.
actor ProjectWatcher {
  typealias Client = @Sendable () async throws -> any ProjectSyncAPI
  typealias Record = ProjectJournal.Record
  static let conflict = WorkspaceError(
    .identityChanged, "The Hub has a different project revision. Stop sync and review the folder.")
  private static let policyChanged = WorkspaceError(
    .identityChanged, "Preview configuration or dependencies changed. Stop and reapprove sync.")
  private static let active = WorkspaceError(
    .ownedProcessConflict, "Stop the existing project sync before changing settings.")
  private let gate: ScopeGate
  private let journal: ProjectJournal
  private let hubURL: String
  private let client: Client
  private let approve: DeploymentService.Approval
  private let interval: Duration
  private var records = [UUID: Record]()
  private var workers = [UUID: Task<Void, Never>]()
  private var confirming = false
  private var opened = false
  private var closed = false

  init(
    journal: ProjectJournal, gate: ScopeGate, hubURL: String, client: @escaping Client,
    approve: @escaping DeploymentService.Approval = DeploymentService.confirmOwner,
    interval: Duration = .seconds(2)
  ) {
    self.journal = journal
    self.gate = gate
    self.hubURL = hubURL
    self.client = client
    self.approve = approve
    self.interval = interval
  }

  func restore() throws {
    guard !opened, !closed else { return }
    records = try journal.read()
    opened = true
    for record in records.values where record.phase != .stopped { schedule(record.id) }
  }

  func shutdown(deleting: Bool = false) {
    closed = true
    for task in workers.values { task.cancel() }
    workers.removeAll()
    if deleting { journal.remove() }
  }

  private func check() throws {
    guard !closed, !gate.isClosing, !Task.isCancelled else {
      throw WorkspaceError(.signedOut, "The account has closed.")
    }
    guard opened else { throw ProjectJournal.problem }
  }

  private func save(_ record: Record) throws {
    try check()
    if records[record.id] == record { return }
    var next = records
    next[record.id] = record
    try journal.write(next)
    records = next
  }

  func status() throws -> ProjectSyncListing {
    try check()
    return .init(projects: records.values.map(\.receipt).sorted { $0.project < $1.project })
  }

  func start(_ request: ProjectSyncStart.Params) async throws -> ProjectSyncReceipt {
    try check()
    guard !confirming else { throw Self.active }
    confirming = true
    defer { confirming = false }
    let root = try ProjectSourceRoot(path: request.project)
    try journal.validateLocation(root)
    let old = records.values.first { $0.root.sameFolder(root) }
    guard old?.released != true else { throw Self.conflict }
    if let expected = request.consentProjectID {
      guard request.preview, HubURL.hostedOrigin(hubURL) != nil, let old, old.id == expected,
        old.root == root, old.phase == .saved, !old.preview, old.generation == 1,
        old.previewState == "disabled", old.pending == nil, old.unresolved == nil, let tree = old.tree
      else { throw Self.conflict }
      let reason = """
        Allow automatic private LangSmith previews of \(root.path) in the US b4run workspace?
        The reviewed Release Notes starter and changes to src/app/release-notes/index.ts may be sent.
        Up to two submissions in the current 45-minute window, up to 30 minutes each.
        Estimated reservation up to US$0.30. No publishing or model credentials.
        """
      guard await approve(reason) else {
        throw WorkspaceError(.authRequired, "Private previews were not approved.")
      }
      try check()
      let snapshot = try await root.capture()
      try check()
      guard records[expected] == old, snapshot.tree == tree, snapshot.policy == old.policy else {
        throw Self.conflict
      }
      let api = try await client()
      try check()
      guard records[expected] == old else { throw Self.conflict }
      do {
        try await api.consentProject(expected, tree: tree)
      } catch let error as HubError where error.status == 0 || error.status >= 500 {
        throw WorkspaceError(
          .endpointUnavailable, "Cannot confirm beta approval. Try the same project again.")
      } catch {
        throw WorkspaceError(
          .unsupportedCapability, "Check that the reviewed starter and beta window are still eligible.")
      }
      try check()
      guard records[expected] == old else { throw Self.conflict }
      var record = Record(id: expected, root: root, preview: true, policy: old.policy)
      record.writerGeneration = old.writerGeneration
      record.generation = old.generation
      record.tree = tree
      record.previewState = "disabled"
      record.phase = .pending
      record.pending = .init(requestId: UUID(), tree: tree)
      record.message = "Approved. Waiting for the Hub to queue the private preview."
      try save(record)
      schedule(expected)
      return record.receipt
    }
    if let old, old.phase != .stopped {
      guard old.root == root, old.preview == request.preview, old.phase != .stopping else {
        throw Self.active
      }
      return old.receipt
    }
    let running = records.values.filter { $0.phase != .stopped }
    guard !running.contains(where: { root.overlaps($0.root.path) }) else { throw Self.active }
    guard running.count < 8 else {
      throw WorkspaceError(.allowanceExceeded, "This Mac can watch up to eight active projects.")
    }
    let url = try HubURL.validate(hubURL)
    guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
      throw Self.conflict
    }
    let reason = """
      Continuously upload B4 source, tests, configuration and npm lock to \(url.absoluteString).
      Folder: \(root.path)
      .env, dependencies and runtime workspace are excluded. Check for secrets in the files.
      """
    guard await approve(reason) else { throw WorkspaceError(.authRequired, "Project sync was not approved.") }
    try check()
    let snapshot: ProjectSourceRoot.Snapshot
    do {
      snapshot = try await root.capture()
    } catch {
      try check()
      throw ProjectSourceRoot.unsafe
    }
    try check()
    if request.preview {
      let reason = """
        Also allow automatic private LangSmith previews for \(root.path)?
        The Hub operator must grant this project access. Builds and runs can incur charges.
        This does not authorize publishing.
        """
      guard await approve(reason) else {
        throw WorkspaceError(.authRequired, "Private previews were not approved.")
      }
      try check()
    }
    var record = Record(id: old?.id ?? UUID(), root: root, preview: request.preview, policy: snapshot.policy)
    if let old {
      record.writerGeneration = old.writerGeneration
      record.generation = old.generation
      record.tree = old.tree
      record.previewState = old.previewState
    }
    record.pending = .init(requestId: UUID(), tree: snapshot.tree)
    try save(record)
    schedule(record.id)
    return record.receipt
  }

  func stop(_ id: UUID) throws -> ProjectSyncReceipt {
    try check()
    guard var current = records[id] else { throw WorkspaceError(.notFound, "Unknown project sync ID.") }
    if current.phase == .stopped || current.phase == .stopping { return current.receipt }
    current.phase = .stopping
    current.pauseID = UUID()
    current.pending = nil
    current.unresolved = nil
    current.message = "Local sync stopped. Waiting for the Hub to confirm pause. Existing deployments remain."
    try save(current)
    schedule(id)
    return current.receipt
  }

  private func schedule(_ id: UUID) {
    workers[id]?.cancel()
    workers[id] = Task { [weak self] in await self?.watch(id) }
  }

  private func watch(_ id: UUID) async {
    var last: String?
    var saved: ProjectSourceRoot.Fingerprint?
    var nextStatus = ContinuousClock.now
    var failures = 0
    while !closed, !Task.isCancelled, var record = records[id], record.phase != .stopped {
      do {
        try check()
        if record.phase == .stopping {
          let api = try await client()
          try check()
          let requestID = record.pauseID ?? UUID()
          record.pauseID = requestID
          try save(record)
          let generation = record.writerGeneration ?? 0
          do {
            let head = try await api.pauseProject(id, requestID: requestID, writerGeneration: generation)
            try check()
            guard head.previewState == "disabled", head.generation > record.generation else {
              throw Self.conflict
            }
            try record.observe(head)
            record.message = "Sync paused at the Hub. Existing deployments remain."
          } catch let error as HubError where error.status == 403 || error.status == 409 {
            // A lost release reply may leave a journal that can never pause.
            // A refusal alone does not prove the binding changed. Never adopt
            // a new writer generation or pause the replacement writer.
            let binding = try await writer(id)
            try check()
            guard binding.generation >= record.generation, binding.writerGeneration >= generation,
              binding.state != .current || binding.writerGeneration > generation
            else { throw Self.conflict }
            record.released = true
            record.previewState = nil
            record.message = "Local sync stopped. Writer permission changed. Check the current writer."
          }
          record.phase = .stopped
          record.pauseID = nil
          try save(record)
          return
        }
        if record.phase == .saved, let saved, nextStatus > .now, try await record.root.matches(saved) {
          try await Task.sleep(for: interval)
          continue
        }
        let source = try await record.root.capture()
        try check()
        guard !record.preview || source.policy == record.policy else {
          throw Self.policyChanged
        }
        if record.unresolved != nil
          || (record.pending?.dispatched == true && record.pending?.tree != source.tree)
        {
          try await resolve(&record)
        }
        if record.tree == source.tree && record.pending == nil {
          if nextStatus <= .now {
            let api = try await client()
            try check()
            let head = try await api.projectStatus(id)
            try check()
            guard head.generation == record.generation, head.treeSha256 == record.tree else {
              throw Self.conflict
            }
            try record.observe(head)
            nextStatus = .now + .seconds(30)
          }
          record.phase = .saved
          record.message = "The Hub has this snapshot."
        } else {
          if record.pending?.tree != source.tree {
            if let old = record.pending, old.dispatched {
              // A 404 or unchanged status is only an observation. Keep evidence until
              // the base advances, even if this save races a delayed earlier commit.
              var unresolved = record.unresolved ?? []
              if !unresolved.contains(where: { $0.tree == old.tree }) {
                guard unresolved.count < 64 else { throw Self.conflict }
                unresolved.append(old)
              }
              record.unresolved = unresolved
            }
            record.pending = .init(requestId: UUID(), tree: source.tree)
          }
          record.phase = .pending
          record.message = "Waiting for a stable project."
          try save(record)
          if source.tree == last {
            try await upload(source, record: &record)
            nextStatus = .now + .seconds(5)
          }
        }
        if record.phase == .saved { saved = source.fingerprint }
        last = source.tree
        try save(record)
        failures = 0
      } catch {
        guard !closed, !Task.isCancelled else { return }
        failures = min(failures + 1, 5)
        if record.phase != .stopping {
          if let failure = error as? HubError {
            let transient = failure.status == 0 || failure.status >= 500 || failure.status == 429
            if failure.status == 409, record.unresolved != nil {
              record.phase = .pending
              record.message = "Checking whether an earlier save reached the Hub."
            } else {
              record.phase = transient ? .pending : .blocked
              record.message =
                transient
                ? "Waiting to reconnect to the Hub."
                : failure.status == 409
                  ? Self.conflict.message
                  : "The Hub refused sync. Check project access, preview grants and the Hub version."
            }
          } else {
            record.phase = .blocked
            // Never persist arbitrary credential, database or transport diagnostics.
            let known = [
              Self.conflict, Self.policyChanged, ProjectJournal.problem, ProjectSourceRoot.changed,
            ]
            if let failure = error as? WorkspaceError {
              record.message =
                known.contains(failure) || failure == ProjectSourceRoot.unsafe
                ? failure.message : "Check that this Mac is signed in to the original Hub."
            } else {
              record.message = ProjectSourceRoot.unsafe.message
            }
          }
          try? save(record)
        }
      }
      try? await Task.sleep(for: interval * (1 << failures))
    }
  }

  /// A prior commit may have succeeded while its reply went missing. If a new save
  /// superseded that tree, resolve its parent first. Never overwrite an unknown head.
  private func resolve(_ record: inout Record) async throws {
    let api = try await client()
    try check()
    do {
      let head = try await api.projectStatus(record.id)
      try check()
      if head.generation == record.generation && head.treeSha256 == record.tree { return }
      let current = record.pending?.dispatched == true && head.treeSha256 == record.pending?.tree
      let earlier = record.unresolved?.contains { $0.tree == head.treeSha256 && $0.dispatched } == true
      guard head.generation == record.generation + 1, current || earlier else { throw Self.conflict }
      try record.observe(head)
      record.pending = nil
      record.unresolved = nil
    } catch let error as HubError where error.status == 404 && record.generation == 0 {
      try check()
    }
  }

  private func upload(_ source: ProjectSourceRoot.Snapshot, record: inout Record) async throws {
    guard let pending = record.pending, pending.tree == source.tree else { throw Self.conflict }
    var manifest = ProjectManifest(
      id: pending.requestId, generation: record.generation, tree: source.tree,
      files: source.files, preview: record.preview)
    manifest.writerGeneration = record.writerGeneration
    let api = try await client()
    try check()
    let response = try await api.planProject(record.id, manifest: manifest)
    try check()
    let missing = Set(response.missing)
    guard missing.count == response.missing.count, missing.isSubset(of: source.contents.keys) else {
      throw Self.conflict
    }
    manifest.blobs = source.contents.filter { missing.contains($0.key) }
    guard try await record.root.matches(source.fingerprint) else { throw ProjectSourceRoot.changed }
    let writer = try await client()
    try check()
    record.pending?.dispatched = true
    record.message = "Sending the source snapshot."
    try save(record)
    let head = try await writer.commitProject(record.id, manifest: manifest)
    try check()
    let unchanged = head.generation == record.generation && record.tree == source.tree
    guard unchanged || head.generation == record.generation + 1, head.treeSha256 == source.tree else {
      throw Self.conflict
    }
    try record.observe(head)
    if !unchanged { record.unresolved = nil }
    record.pending = nil
    record.phase = .saved
    record.message = "The Hub has this snapshot."
  }
}

extension ProjectWatcher {
  /// Reads belong to the current Hub account. A new Mac may have no local record of this UUID.
  func backups(_ request: ProjectSyncBackups.Params) async throws -> ProjectBackupPage {
    let page = try await readBackup { try await $0.projectBackups(after: request.after) }
    guard page.backups.count <= 25 else { throw ProjectRestore.invalidRevision }
    var lower = request.after?.uuidString ?? ""
    for backup in page.backups {
      try validate(backup.latest)
      guard backup.id.uuidString > lower else { throw ProjectRestore.invalidRevision }
      lower = backup.id.uuidString
    }
    if let next = page.nextAfter {
      guard next == page.backups.last?.id else { throw ProjectRestore.invalidRevision }
    }
    return page
  }

  private func validate(_ entry: ProjectRevisionSummary) throws {
    let timestamp = Date.ISO8601FormatStyle()
    guard (1..<Int.max).contains(entry.generation), entry.treeSha256.wholeMatch(of: /[0-9a-f]{64}/) != nil,
      (1...ProjectSourceRoot.maxFiles).contains(entry.fileCount),
      (1...ProjectSourceRoot.maxTotalBytes).contains(entry.byteCount),
      ProjectJournal.previewStates.contains(entry.previewState),
      entry.createdAt.utf8.count == 20, let created = try? timestamp.parse(entry.createdAt),
      timestamp.format(created) == entry.createdAt
    else { throw ProjectRestore.invalidRevision }
  }

  func history(_ request: ProjectSyncHistory.Params) async throws -> ProjectHistoryPage {
    try check()
    var upper = request.before ?? Int.max
    guard upper > 0 else { throw ProjectRestore.invalidRevision }
    let page = try await readBackup { try await $0.projectHistory(request.id, before: request.before) }
    guard page.revisions.count <= 25 else { throw ProjectRestore.invalidRevision }
    for entry in page.revisions {
      try validate(entry)
      guard entry.generation < upper else { throw ProjectRestore.invalidRevision }
      upper = entry.generation
    }
    if let next = page.nextBefore {
      guard next > 1, next == page.revisions.last?.generation else { throw ProjectRestore.invalidRevision }
    }
    return page
  }

  func writer(_ id: UUID) async throws -> ProjectWriter {
    let result = try await readBackup { try await $0.projectWriter(id) }
    guard result.generation < Int.max - 1, result.savedGeneration > 0,
      result.savedGeneration <= result.generation,
      (0...result.generation).contains(result.writerGeneration),
      result.treeSha256.wholeMatch(of: /[0-9a-f]{64}/) != nil
    else { throw Self.conflict }
    return result
  }

  /// Both Macs approve an exact base. A lost reply is recovered by reading the binding.
  /// Claim links a stopped folder only. Starting it still needs the normal approvals.
  func handoff(_ request: ProjectSyncHandoff.Params) async throws -> ProjectWriter {
    try check()
    let id = request.id
    guard !confirming, records[id] == nil || records[id]?.phase == .stopped else {
      throw WorkspaceError(
        .ownedProcessConflict, "Stop sync and wait for the Hub to confirm the pause first.")
    }
    confirming = true
    defer { confirming = false }
    let prior = try await writer(id)
    guard prior.generation == request.generation, prior.treeSha256 == request.treeSha256,
      let url = try? HubURL.validate(hubURL), url.user == nil, url.password == nil,
      url.query == nil, url.fragment == nil
    else { throw Self.conflict }

    let target: ProjectSourceRoot?
    let effect: String
    switch request.action {
    case .release:
      guard request.project == nil, prior.state == .current else { throw Self.conflict }
      target = nil
      effect = "Release this Mac’s right to save. Another Mac on your account can claim the project."
    case .claim:
      // A retry after a dropped claim reply can finish saving the local link.
      guard
        prior.state == .released || prior.state == .revoked
          || (prior.state == .current && prior.writerGeneration > 0
            && prior.writerGeneration == prior.generation),
        let path = request.project
      else { throw Self.conflict }
      let folder = try ProjectSourceRoot(path: path)
      try journal.validateLocation(folder)
      guard
        !records.values.contains(where: {
          $0.id != id && ($0.root.sameFolder(folder) || folder.overlaps($0.root.path))
        })
      else {
        throw Self.active
      }
      target = folder
      effect = "Give only this Mac permission to save from \(folder.path). Start sync separately when ready."
    }
    let reason = """
      \(effect)
      Project \(id.uuidString) on \(url.absoluteString)
      Head \(prior.generation), saved source \(prior.savedGeneration)
      \(prior.treeSha256)
      Automatic previews stay off. Existing deployments remain.
      """
    guard await approve(reason) else {
      throw WorkspaceError(.authRequired, "The Mac owner declined the transfer.")
    }
    try check()
    let snapshot = try await target?.capture()
    try check()
    if let snapshot, snapshot.tree != prior.treeSha256 { throw Self.conflict }

    let isClaim = request.action == .claim
    let alreadyClaimed = isClaim && prior.state == .current
    if !alreadyClaimed {
      let transfer = ProjectTransfer(
        requestId: UUID(), baseGeneration: prior.generation, treeSha256: prior.treeSha256)
      let api = try await backupClient()
      do {
        let receipt = try await api.handoffProject(id, action: request.action, request: transfer)
        guard receipt.generation == prior.generation + 1, receipt.treeSha256 == prior.treeSha256,
          receipt.previewState == "disabled"
        else { throw Self.conflict }
      } catch {
        try check()
        // Do not retransmit an ambiguous write. A subsequent read can establish the result.
        guard let failure = error as? HubError else {
          throw WorkspaceError(.endpointUnavailable, "Refresh the writer status before trying again.")
        }
        guard failure.status == 0 || failure.status >= 500 else { throw Self.conflict }
      }
    }
    let confirmed = try await writer(id)
    guard confirmed.generation == prior.generation + (alreadyClaimed ? 0 : 1),
      confirmed.savedGeneration == prior.savedGeneration, confirmed.treeSha256 == prior.treeSha256,
      confirmed.state == (isClaim ? .current : .released),
      !isClaim || confirmed.writerGeneration == confirmed.generation
    else { throw Self.conflict }
    if let target, let snapshot {
      guard try await target.matches(snapshot.fingerprint) else { throw Self.conflict }
      var record = Record(id: id, root: target, preview: false, policy: snapshot.policy)
      record.writerGeneration = confirmed.writerGeneration
      record.generation = confirmed.generation
      record.tree = confirmed.treeSha256
      record.previewState = "disabled"
      record.phase = .stopped
      record.message = "This Mac can save. Start sync when ready."
      try save(record)
    } else if var old = records[id] {
      old.released = true
      old.generation = confirmed.generation
      old.tree = confirmed.treeSha256
      old.previewState = "disabled"
      old.message = "Writer released. Check the project history before resuming on another Mac."
      try save(old)
    }
    return confirmed
  }

  func restoreRevision(_ request: ProjectSyncRestore.Params) async throws -> ProjectRestoreReceipt {
    try check()
    guard !confirming else {
      throw WorkspaceError(.workRunning, "Finish the other project approval or restore first.")
    }
    // Starting a watcher must not race the destination checks or the private staging directory.
    confirming = true
    defer { confirming = false }
    let destination = try ProjectRestore(
      request, journal: journal, watched: records.values.filter { $0.phase != .stopped }.map(\.root))
    let url = try HubURL.validate(hubURL)
    guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
      throw Self.conflict
    }
    let reason = """
      Restore revision \(request.generation) of project \(request.id.uuidString) from \(url.absoluteString).
      New folder: \(destination.path)
      Source digest: \(request.treeSha256)
      This saves files only. No code runs and sync stays off for this copy.
      """
    let approved = await approve(reason)
    try check()
    guard approved else { throw WorkspaceError(.authRequired, "The Mac owner declined the restore.") }
    let revision = try await readBackup {
      try await $0.projectRevision(request.id, generation: request.generation)
    }
    return try await destination.publish(revision, gate: gate) {
      // A cached protocol check cannot observe revocation during download or staging.
      // A newer save need not invalidate an explicit request for an older snapshot.
      let page = try await self.history(.init(id: request.id, before: request.generation + 1))
      guard let saved = page.revisions.first, saved.generation == request.generation,
        saved.treeSha256 == request.treeSha256, saved.fileCount == revision.files.count,
        saved.byteCount == revision.files.reduce(0, { $0 + $1.size })
      else { throw ProjectRestore.invalidRevision }
    }
  }

  /// Never pass through Hub, storage or transport details, including during re-admission.
  private func backupClient() async throws -> any ProjectSyncAPI {
    try check()
    do {
      let api = try await client()
      try check()
      return api
    } catch {
      try check()
      throw WorkspaceError(.authRequired, "Sign in to the original Hub on this Mac.")
    }
  }

  private func readBackup<T: Sendable>(
    _ read: @Sendable (any ProjectSyncAPI) async throws -> T
  ) async throws -> T {
    let api = try await backupClient()
    let result: T
    do {
      result = try await read(api)
    } catch {
      try check()
      switch (error as? HubError)?.status {
      case 404: throw WorkspaceError(.notFound, "No matching backup was found in this account.")
      case 401, 403: throw WorkspaceError(.authRequired, "Check this Mac’s access to the backup.")
      case 400, 409, 413: throw ProjectRestore.invalidRevision
      default: throw WorkspaceError(.endpointUnavailable, "Could not read the backup. Try again later.")
      }
    }
    _ = try await backupClient()
    return result
  }
}
