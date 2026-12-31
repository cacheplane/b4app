#if os(macOS)
  import Foundation
  import Observation
  import WorkspaceClient
  import WorkspaceProtocol

  /// One local account and one presentation. Only the coordinator owns a watcher.
  @MainActor @Observable final class ProjectSyncSession {
    private let model: WorkspaceModel
    private let generation: Int
    private var closed = false
    private(set) var projects: [ProjectSyncReceipt] = []
    private(set) var working = false
    private(set) var failure: String?
    private(set) var folder: URL?
    private(set) var library: ProjectLibraryListing?
    private(set) var libraryIssue: String?
    private(set) var usageIssue: String?
    private(set) var inspection: ProjectInspection?
    private(set) var usage: ProjectUsageSummary?
    private(set) var retryStatus = false
    var preview = false
    private(set) var previewReview: ProjectSyncReceipt?
    var acceptedPreviewTerms = false

    struct History {
      let id: UUID
      var revisions: [ProjectRevisionSummary]
      var nextBefore: Int?
    }
    private(set) var backups: ProjectBackupPage?
    private(set) var history: History?
    private(set) var writer: ProjectWriter?
    private(set) var writerNote: String?
    private(set) var selection: ProjectRevisionSummary?
    private(set) var restored: ProjectRestoreReceipt?
    var restoreParent: URL?
    var restoreName = ""
    var isCurrent: Bool { !closed && model.accountGeneration == generation }

    init(model: WorkspaceModel) {
      self.model = model
      generation = model.accountGeneration
    }

    var canDropFolder: Bool {
      isCurrent && model.canOpenProjectSync && !working && folder == nil
        && history == nil && backups == nil && previewReview == nil
    }

    /// A drop only opens local review. The coordinator checks directory type and links.
    func drop(_ urls: [URL]) {
      guard canDropFolder else { return }
      guard urls.count == 1, let url = urls.first, url.isFileURL, (url.host ?? "").isEmpty,
        url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
        ProjectFolder.url(url.path) != nil
      else {
        failure = "Drop one local project folder to review it."
        return
      }
      choose(url)
    }

    func choose(_ url: URL?) {
      guard isCurrent, !working, history == nil, backups == nil, previewReview == nil else { return }
      folder = url
      inspection = nil
      preview = false
      failure = nil
    }

    var candidates: [ProjectCandidate] {
      let known = Set(projects.map(\.project))
      return library?.projects.filter { !known.contains($0.project) } ?? []
    }

    /// Only the coordinator reads the dedicated folder. A candidate is a path, never an upload.
    func discover(create: Bool = false) async {
      guard !working, folder == nil, history == nil, backups == nil, previewReview == nil else { return }
      let listing =
        create
        ? await send(ProjectLibraryCreate.self, EmptyParams())
        : await send(ProjectLibraryList.self, EmptyParams())
      guard let result = listing else { return }
      guard ProjectFolder.url(result.folder) != nil,
        result.exists || (!create && result.projects.isEmpty),
        Set(result.projects.map(\.project)).count == result.projects.count,
        result.projects.allSatisfy({ candidate in
          guard let url = ProjectFolder.url(candidate.project) else { return false }
          return url.deletingLastPathComponent().path == result.folder
        })
      else {
        library = nil
        failure = Self.mismatch
        return
      }
      libraryIssue = nil
      library = result
    }

    func checkUsage() async {
      guard !working, folder == nil, history == nil, backups == nil, previewReview == nil else { return }
      usage = nil
      usageIssue = nil
      guard let report = await send(ProjectUsage.self, EmptyParams()) else { return }
      usage = report
    }

    func inspect() async {
      guard !working, let path else { return }
      inspection = nil
      preview = false
      guard let result = await send(ProjectInspect.self, .init(project: path)) else { return }
      guard result.project == path, result.previewPolicy == nil else {
        failure = Self.mismatch
        return
      }
      inspection = result
    }

    private var path: String? {
      guard let folder, folder.isFileURL, (folder.host ?? "").isEmpty, folder.path != "/",
        folder.path.rangeOfCharacter(from: .controlCharacters) == nil
      else { return nil }
      return DeploymentPack.localPath(folder.path)
    }

    var hostedOrigin: URL? { model.signInConfiguration.hostedOrigin }
    var selfServePreviews: Bool { model.signInConfiguration.selfServePreviews }

    /// The regular beta shares the Hub address but cannot present hosted consent.
    var previewsRequireHostedApp: Bool {
      guard !selfServePreviews, let url = model.accountStatus?.account?.hubURL else { return false }
      return (try? HubURL.canonical(url)) == "https://hub.test.b4.run"
    }

    private var connectedToBeta: Bool {
      isCurrent && hostedOrigin != nil && model.canOpenProjectSync
    }

    var canStart: Bool {
      isCurrent && !working && model.canOpenProjectSync
        && inspection?.project == path && inspection?.canSync == true
        && inspection?.treeSha256?.wholeMatch(of: /[0-9a-f]{64}/) != nil
        && (!preview || (!selfServePreviews && !previewsRequireHostedApp && inspection?.canPreview == true))
    }

    func refresh() async {
      if let history {
        await showHistory(history.id)
        return
      }
      if backups != nil {
        await browse()
        return
      }
      guard !working else { return }
      retryStatus = false
      guard let listing = await send(ProjectSyncStatus.self, EmptyParams()) else {
        retryStatus = isCurrent
        return
      }
      guard Set(listing.projects.map(\.id)).count == listing.projects.count else {
        failure = Self.mismatch
        return
      }
      projects = listing.projects
      model.projectMenuStatus = ProjectMenuStatus(projects)
    }

    private static let mismatch = "The sync result changed. Refresh to check the original project."

    func start() async {
      guard canStart, let path, let digest = inspection?.treeSha256 else { return }
      await start(.init(project: path, preview: preview, reviewedTreeSha256: digest))
    }

    /// Only the original first-generation starter has fixed terms. All other
    /// saved projects require an exact, unexpired offer matching the current backup.
    private func starter(_ project: ProjectSyncReceipt) -> Bool {
      project.generation == 1 && project.treeSha256 == ProjectPreviewPolicy.starterTree
    }

    func canReviewPreview(_ project: ProjectSyncReceipt) -> Bool {
      selfServePreviews && connectedToBeta && failure == nil && folder == nil && history == nil
        && backups == nil
        && projects.contains(project) && project.phase == .saved && !project.preview
        && project.generation >= 1 && project.previewState == "disabled"
        && project.treeSha256?.wholeMatch(of: /[0-9a-f]{64}/) != nil
    }

    func reviewPreview(_ project: ProjectSyncReceipt) async {
      guard !working, previewReview == nil, canReviewPreview(project) else { return }
      acceptedPreviewTerms = false
      inspection = nil
      if !starter(project) {
        let request = ProjectInspect.Params(project: project.project, savedID: project.id)
        guard let report = await send(ProjectInspect.self, request) else { return }
        guard canReviewPreview(project), report.project == project.project,
          report.treeSha256 == project.treeSha256
        else {
          failure = Self.mismatch
          return
        }
        guard report.canPreview, let policy = report.previewPolicy,
          policy.treeSha256 == project.treeSha256, policy.terms == ProjectPreviewPolicy.projectTerms,
          policy.editable.sorted() == report.edits.sorted(), offerIsCurrent(policy)
        else {
          failure =
            "No active preview offer matches this backup. Check with the beta operator. Your backup is still available."
          return
        }
        inspection = report
      }
      previewReview = project
    }

    private func offerIsCurrent(_ policy: ProjectPreviewPolicy) -> Bool {
      let format = Date.ISO8601FormatStyle(includingFractionalSeconds: policy.expiresAt.contains("."))
      guard let expiry = try? format.parse(policy.expiresAt) else { return false }
      return expiry > model.now()
    }

    func expirePreviewOffer() {
      guard !working, previewReview != nil, let policy = inspection?.previewPolicy, !offerIsCurrent(policy)
      else { return }
      back()
      failure = "This preview offer expired. Refresh and review the project again."
    }

    var canConfirmPreview: Bool {
      guard let previewReview else { return false }
      return !working && acceptedPreviewTerms && canReviewPreview(previewReview)
        && (starter(previewReview)
          || inspection?.previewPolicy.map(offerIsCurrent) == true)
    }

    func confirmPreview() async {
      expirePreviewOffer()
      guard canConfirmPreview, let project = previewReview else { return }
      // Consume the choice once, even after a lost reply. A changed backup
      // needs a new review. Never use a folder alone to identify the grant.
      acceptedPreviewTerms = false
      defer {
        previewReview = nil
        inspection = nil
      }
      await refresh()
      guard failure == nil, canReviewPreview(project) else {
        if isCurrent && failure == nil { failure = Self.mismatch }
        return
      }
      let policy = inspection?.previewPolicy
      guard starter(project) || policy.map(offerIsCurrent) == true
      else {
        failure = "This preview offer expired. Refresh and review the project again."
        return
      }
      await start(
        .init(
          project: project.project, preview: true, consentProjectID: project.id,
          reviewedTreeSha256: policy?.treeSha256, previewPolicy: policy))
    }

    private func start(_ request: ProjectSyncStart.Params) async {
      guard let receipt = await send(ProjectSyncStart.self, request) else { return }
      guard receipt.project == request.project, receipt.preview == request.preview,
        receipt.phase != .stopped, receipt.phase != .stopping
      else {
        failure = Self.mismatch
        return
      }
      if let expected = previewReview {
        guard receipt.id == expected.id, receipt.phase == .pending, receipt.generation == expected.generation,
          receipt.treeSha256 == expected.treeSha256, receipt.previewState == "disabled"
        else {
          failure = Self.mismatch
          return
        }
      } else {
        choose(nil)
      }
      projects.removeAll { $0.id == receipt.id }
      projects.insert(receipt, at: 0)
      model.projectMenuStatus = ProjectMenuStatus(projects)
    }

    func canDisablePreviews(_ project: ProjectSyncReceipt) -> Bool {
      isCurrent && projects.contains(project) && project.preview
        && project.phase != .stopping && project.phase != .stopped
    }

    func disablePreviews(_ project: ProjectSyncReceipt) async {
      guard canDisablePreviews(project),
        let result = await send(ProjectSyncDisablePreviews.self, .init(id: project.id))
      else { return }
      guard result.id == project.id, result.project == project.project,
        result.phase == .stopping, result.resumeBackup == true,
        let index = projects.firstIndex(where: { $0.id == project.id })
      else {
        failure = Self.mismatch
        return
      }
      projects[index] = result
      model.projectMenuStatus = ProjectMenuStatus(projects)
    }

    func stop(_ project: ProjectSyncReceipt) async {
      guard projects.contains(project), project.phase != .stopped,
        project.phase != .stopping || project.resumeBackup == true
      else { return }
      guard let result = await send(ProjectSyncStop.self, .init(id: project.id)) else { return }
      guard result.id == project.id, result.project == project.project,
        result.phase == .stopping || result.phase == .stopped, result.resumeBackup != true,
        let index = projects.firstIndex(where: { $0.id == project.id })
      else {
        failure = Self.mismatch
        return
      }
      projects[index] = result
      model.projectMenuStatus = ProjectMenuStatus(projects)
    }

    func canShowPhoneCode(_ project: ProjectSyncReceipt) -> Bool {
      connectedToBeta && model.hostedPhoneCode != nil
        && projects.contains(project) && project.treeSha256 != nil && project.generation > 0
    }

    @ObservationIgnored private weak var issuedPhoneCode: HostedCodeReference?

    /// Only return a disposable reference to the sheet. Never retain a credential on the session.
    func issuePhoneCode(_ project: ProjectSyncReceipt) async -> HostedCodeReference? {
      issuedPhoneCode?.erase()
      guard !working, !Task.isCancelled, canShowPhoneCode(project),
        let issue = model.hostedPhoneCode, let accountID = model.accountStatus?.account?.id
      else { return nil }
      working = true
      defer { working = false }
      guard let answer = try? await issue(project.id, accountID), !Task.isCancelled,
        canShowPhoneCode(project), accountID == model.accountStatus?.account?.id,
        answer.isValid(at: Date())
      else { return nil }
      let reference = HostedCodeReference(
        answer.code, expiresAt: Date(timeIntervalSince1970: Double(answer.expiresAt)), owner: model)
      issuedPhoneCode = reference
      return reference
    }

    func browse(more: Bool = false) async {
      guard folder == nil, history == nil else { return }
      let after = more ? backups?.nextAfter : nil
      guard !more || after != nil,
        let page = await send(ProjectSyncBackups.self, .init(after: after))
      else { return }
      var previous = after
      for backup in page.backups {
        guard previous.map({ $0.uuidString < backup.id.uuidString }) ?? true else {
          failure = Self.mismatch
          return
        }
        previous = backup.id
      }
      guard page.nextAfter == nil || page.nextAfter == page.backups.last?.id else {
        failure = Self.mismatch
        return
      }
      let existing = more ? (backups?.backups ?? []) : []
      backups = ProjectBackupPage(backups: existing + page.backups, nextAfter: page.nextAfter)
    }

    /// A project ID from another Mac works even when this Mac has no local projects.
    func showHistory(_ id: UUID, older: Bool = false) async {
      guard folder == nil, selection == nil else { return }
      let before = older ? history?.nextBefore : nil
      guard !older || (history?.id == id && before != nil),
        let page = await send(ProjectSyncHistory.self, .init(id: id, before: before))
      else { return }
      var previous = before
      for revision in page.revisions {
        guard revision.generation > 0, previous.map({ revision.generation < $0 }) ?? true,
          revision.treeSha256.wholeMatch(of: /[0-9a-f]{64}/) != nil,
          revision.fileCount > 0, revision.byteCount >= 0
        else {
          failure = Self.mismatch
          return
        }
        previous = revision.generation
      }
      guard page.nextBefore == nil || page.nextBefore == page.revisions.last?.generation else {
        failure = Self.mismatch
        return
      }
      if older {
        history?.revisions.append(contentsOf: page.revisions)
        history?.nextBefore = page.nextBefore
      } else {
        writer = nil
        writerNote = nil
        history = History(id: id, revisions: page.revisions, nextBefore: page.nextBefore)
      }
    }

    func checkWriter() async {
      guard let history, selection == nil, !working else { return }
      writerNote = nil
      writer = nil
      guard let result = await send(ProjectSyncWriter.self, .init(id: history.id)) else { return }
      guard result.generation >= result.savedGeneration, result.generation < Int.max - 1,
        result.savedGeneration == history.revisions.first?.generation,
        result.treeSha256 == history.revisions.first?.treeSha256
      else { failure = Self.mismatch; return }
      writer = result
    }

    func handoff(_ action: ProjectSyncHandoff.Action, expected: ProjectWriter, folder: URL? = nil) async {
      guard let history, selection == nil, !working, writer == expected else { return }
      let path: String?
      if action == .claim {
        guard let folder, folder.isFileURL, (folder.host ?? "").isEmpty,
          expected.state == .released || expected.state == .revoked
            || (expected.state == .current && expected.writerGeneration == expected.generation)
        else { return }
        path = DeploymentPack.localPath(folder.path)
      } else {
        guard expected.state == .current, folder == nil else { return }
        path = nil
      }
      writer = nil
      writerNote = nil
      let request = ProjectSyncHandoff.Params(
        id: history.id, action: action,
        generation: expected.generation, treeSha256: expected.treeSha256, project: path)
      guard let result = await send(ProjectSyncHandoff.self, request) else { return }
      let resume = action == .claim && expected.state == .current
      guard result.state == (action == .claim ? .current : .released),
        result.generation == expected.generation + (resume ? 0 : 1),
        result.treeSha256 == expected.treeSha256, result.savedGeneration == expected.savedGeneration,
        action != .claim || result.writerGeneration == result.generation
      else {
        failure = Self.mismatch
        return
      }
      writer = result
      writerNote =
        action == .release
        ? "Released. Open this project’s history on the other Mac to claim it."
        : "Linked. Return to Project sync and start the selected folder when ready. Previews are off."
    }

    func review(_ revision: ProjectRevisionSummary) {
      guard !closed, !working, selection == nil, history?.revisions.contains(revision) == true else { return }
      selection = revision
      restoreName = "b4-restore-\(revision.generation)"
      failure = nil
    }

    var restoreIssue: String? {
      guard !restoreName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !restoreName.hasPrefix("."), !restoreName.contains("/"), !restoreName.contains(":"),
        restoreName.rangeOfCharacter(from: .controlCharacters) == nil
      else { return "Enter a single new folder name." }
      guard let restoreParent else { return nil }
      guard restoreParent.isFileURL, (restoreParent.host ?? "").isEmpty,
        restoreParent.path.rangeOfCharacter(from: .controlCharacters) == nil
      else { return "Choose a local folder." }
      let parent = DeploymentPack.localPath(restoreParent.path)
      if projects.contains(where: { parent == $0.project || parent.hasPrefix($0.project + "/") }) {
        return "Choose a folder outside your synced projects."
      }
      return nil
    }

    var canRestore: Bool {
      !closed && !working && selection != nil && restoreParent != nil && restoreIssue == nil
        && restored == nil
    }

    func restore() async {
      guard canRestore, let selection, let history, let restoreParent else { return }
      let destination = DeploymentPack.localPath(
        restoreParent.appending(path: restoreName, directoryHint: .isDirectory).path)
      let request = ProjectSyncRestore.Params(
        id: history.id, generation: selection.generation, treeSha256: selection.treeSha256,
        destination: destination)
      guard let receipt = await send(ProjectSyncRestore.self, request) else { return }
      guard receipt.id == history.id, receipt.generation == selection.generation,
        receipt.treeSha256 == selection.treeSha256, receipt.destination == destination,
        receipt.fileCount == selection.fileCount, receipt.byteCount == selection.byteCount
      else {
        failure = "Could not confirm this copy. Check the destination before trying again."
        return
      }
      restored = receipt
    }

    func back() {
      guard !working else { return }
      if previewReview != nil {
        previewReview = nil
        inspection = nil
        acceptedPreviewTerms = false
      } else if selection != nil {
        clearRestore()
      } else if history != nil {
        writer = nil
        writerNote = nil
        history = nil
      } else if backups != nil {
        backups = nil
      } else {
        choose(nil)
      }
      failure = nil
    }

    private func clearRestore() {
      restoreName = ""
      restoreParent = nil
      selection = nil
      restored = nil
    }

    func close() {
      issuedPhoneCode?.erase()
      closed = true
      projects = []
      library = nil
      libraryIssue = nil
      inspection = nil
      usage = nil
      usageIssue = nil
      retryStatus = false
      backups = nil
      history = nil
      writer = nil
      writerNote = nil
      clearRestore()
      folder = nil
      preview = false
      previewReview = nil
      acceptedPreviewTerms = false
      failure = nil
    }

    private func send<C: WorkspaceCommand>(_ command: C.Type, _ params: C.Params) async -> C.Result? {
      guard !closed, !working, !Task.isCancelled else { return nil }
      guard model.accountGeneration == generation else {
        close()
        return nil
      }
      guard model.canOpenProjectSync, let client = model.client else {
        failure = "Reconnect to the Mac coordinator and refresh."
        return nil
      }
      working = true
      defer { working = false }
      let options =
        C.method.isMutation
        ? WorkspaceModel.mutation(timeout: .seconds(180)) : RequestOptions(timeout: .seconds(45))
      let response: Result<C.Result, WorkspaceError>
      do {
        response = .success(try await client.request(command, params, options: options))
      } catch {
        response = .failure(WorkspaceError.from(error))
      }
      guard !closed, model.accountGeneration == generation else {
        close()
        return nil
      }
      guard !Task.isCancelled, model.client === client, model.canOpenProjectSync else {
        failure = Self.mismatch
        return nil
      }
      switch response {
      case .success(let result):
        failure = nil
        return result
      case .failure(let error):
        if C.method == .projectLibraryList || C.method == .projectLibraryCreate {
          // Optional library and usage failures must never stop status updates or recovery.
          library = nil
          libraryIssue = "Couldn’t check B4 Projects. Check folder access or choose an existing project."
          return nil
        }
        if C.method == .projectUsage {
          usageIssue = "Storage and activity are unavailable. Check your Hub connection and try again."
          return nil
        }
        if C.method == .projectInspect {
          if folder == nil, error.code == .notFound {
            failure =
              "No active offer matches this saved project. Ask the beta operator to check eligibility. Your backup is still available."
            return nil
          }
          failure =
            folder == nil
            ? "Couldn’t verify the preview offer. Check the saved backup and your Hub connection."
            : "Couldn’t inspect the folder. Check access, the B4 configuration and the npm lock."
          return nil
        }
        if C.method == .projectSyncStart, previewReview != nil {
          failure = HostedProjectGuide.previewFailure(error.code)
          return nil
        }
        if C.method == .projectSyncStart && error.code == .identityChanged {
          inspection = nil
          preview = false
        }
        if C.method == .projectSyncHandoff || C.method == .projectSyncWriter {
          failure =
            switch error.code {
            case .authRequired: "Check this Mac’s account access and approve the transfer."
            case .ownedProcessConflict:
              "Stop sync first. Wait for the pause to finish and choose a folder outside other projects."
            case .identityChanged, .protocolInvalid:
              "Refresh history and restore the latest saved files before claiming."
            default: "Check the writer again to confirm the current Mac and generation."
            }
          return nil
        }
        // Transport failures can include a local path or a provider diagnostic.
        if C.method == .projectSyncRestore || C.method == .projectSyncHistory
          || C.method == .projectSyncBackups
        {
          failure =
            switch error.code {
            case .signedOut: "Sign in to the same Hub account as the original Mac."
            case .authRequired:
              C.method == .projectSyncRestore
                ? "Approve the copy on this Mac." : "Check your Hub account access."
            case .workRunning: "Complete the other Mac approval or restore first."
            case .notFound: "No matching backup was found. Check the project ID and Hub account."
            case .identityChanged: "Source verification failed. Check the selected snapshot."
            case .unsupportedCapability, .methodUnknown: "Update the Mac coordinator and Hub to use history."
            case .ownedProcessConflict where C.method == .projectSyncRestore,
              .protocolInvalid where C.method == .projectSyncRestore:
              "Choose a new folder in a writable location outside your synced projects."
            default:
              C.method == .projectSyncRestore
                ? "Could not confirm this copy. Check the destination before trying again."
                : "Could not load snapshots. Check your Hub connection and try again."
            }
          return nil
        }
        failure =
          switch error.code {
          case .authRequired: "The Mac owner needs to approve sync."
          case .allowanceExceeded: "Pause another project before syncing this one."
          case .ownedProcessConflict:
            "Wait for approval or pause the existing sync before changing its settings."
          case .identityChanged where C.method == .projectSyncStart:
            "The project changed. Check the folder again before approving sync."
          case .protocolInvalid, .identityChanged:
            "Check the folder, npm lock, file sizes, links and credentials."
          case .signedOut: "Sign in on this Mac before starting sync."
          case .unsupportedCapability, .methodUnknown:
            "Project sync requires a compatible Mac coordinator and Hub."
          default: "Could not confirm the result. Refresh to check sync before trying again."
          }
        return nil
      }
    }
  }
#endif
