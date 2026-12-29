#if os(macOS)
  import Foundation
  import Observation
  import WorkspaceClient
  import WorkspaceProtocol

  /// One presentation in Settings. A closed sheet relinquishes only its local observation.
  @MainActor @Observable final class DeploymentSession {
    private let model: WorkspaceModel
    private let generation: Int
    private var closed = false
    private var invalidated: Set<UUID> = []
    private(set) var request: WorkspaceProtocol.Method?
    private(set) var history: [DeploymentReceipt] = []
    private(set) var selected: DeploymentReceipt?
    private(set) var failure: String?
    private(set) var needsRefresh = false
    private(set) var workspaces: [UUID] = []
    private(set) var checkedWorkspace: UUID?
    var workspace = ""
    var savedWorkspace: UUID? {
      guard let id = UUID(uuidString: workspace), workspaces.contains(id) else { return nil }
      return id
    }
    var prefix = ""
    var stage: URL?
    var report: URL?

    enum Source { case project, package }
    var source: Source = .package {
      didSet { if oldValue != source { resetPacking() } }
    }
    var project: URL? {
      didSet { resetPacking() }
    }
    var outputParent: URL? {
      didSet { resetPacking() }
    }
    var outputName = "b4-package" {
      didSet { resetPacking() }
    }
    var trustProject = false
    private var selectionID = UUID()
    private(set) var packed: DeploymentPacked?

    var packIssue: String? {
      guard !outputName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !outputName.hasPrefix("."), !outputName.contains("/"), !outputName.contains(":"),
        outputName.rangeOfCharacter(from: .controlCharacters) == nil
      else { return "Enter a single new folder name." }
      guard let project, let outputParent else { return nil }
      guard
        [project, outputParent].allSatisfy({
          $0.isFileURL && ($0.host ?? "").isEmpty && $0.path.rangeOfCharacter(from: .controlCharacters) == nil
        })
      else { return "Choose two local folders." }
      guard project.path != "/", outputParent.path != project.path,
        !outputParent.path.hasPrefix(project.path + "/"),
        outputParent.appending(path: outputName).path != project.path
      else { return "Choose a new output folder outside this project." }
      return nil
    }

    var canPack: Bool {
      !closed && !working && source == .project && selected == nil && packed == nil
        && project != nil && outputParent != nil && trustProject && packIssue == nil
    }

    func resetPacking() {
      selectionID = UUID()
      trustProject = false
      packed = nil
      failure = nil
    }

    func pack() async {
      guard canPack, let project, let outputParent else { return }
      let selection = selectionID
      let output = DeploymentPack.localPath(
        outputParent.appending(path: outputName, directoryHint: .isDirectory).path)
      trustProject = false
      guard let result = await send(DeploymentPack.self, .init(project: project.path, output: output)),
        selection == selectionID
      else { return }
      guard result.inspection.verification == "unverified", result.inspection.fileCount == result.files.count,
        result.stage == output + "/stage", result.report == output + "/report.json"
      else {
        failure =
          "The package differs from the requested output. Inspect the folder and report before continuing."
        return
      }
      packed = result
      if prefix.isEmpty, let profile = result.profile { prefix = profile.rawValue }
    }

    init(model: WorkspaceModel) {
      self.model = model
      generation = model.accountGeneration
    }

    var working: Bool { request != nil }
    var canPlan: Bool {
      !working && inputs != nil
    }

    var requiresNewPlan: Bool {
      guard let selected, selected.phase == .planned else { return false }
      return !selected.configured || invalidated.contains(selected.id)
    }

    var canSubmit: Bool {
      !working && !needsRefresh && !requiresNewPlan && selected?.canSubmit == true
    }

    private var inputs: DeploymentPrepare.Params? {
      guard let id = UUID(uuidString: workspace.trimmingCharacters(in: .whitespacesAndNewlines)),
        prefix.wholeMatch(of: #/[a-z][a-z0-9-]{1,26}[a-z0-9]/#) != nil
      else { return nil }
      switch source {
      case .project:
        guard let packed, packed.profile != nil else { return nil }
        return .init(stage: packed.stage, report: packed.report, workspaceID: id, name: prefix)
      case .package:
        guard let stage, stage.isFileURL, let report, report.isFileURL else { return nil }
        return .init(stage: stage.path, report: report.path, workspaceID: id, name: prefix)
      }
    }

    func close() {
      closed = true
      project = nil
      outputParent = nil
      outputName = "b4-package"
      invalidated.removeAll()
      workspaces = []
      checkedWorkspace = nil
      history = []
      selected = nil
      failure = nil
      workspace = ""
      prefix = ""
      stage = nil
      report = nil
      request = nil
    }

    func list() async {
      guard !working else { return }
      resetPacking()
      selected = nil
      checkedWorkspace = nil
      workspaces = []
      guard let result = await send(DeploymentList.self, EmptyParams()) else {
        history = []
        return
      }
      needsRefresh = false
      history = result.receipts.sorted { $0.updatedAt > $1.updatedAt }
      workspaces = result.workspaceIDs ?? []
      if savedWorkspace == nil {
        workspace = workspaces.count == 1 ? workspaces[0].uuidString : ""
      }
    }

    private func invalidatePlans(_ id: UUID) {
      for plan in history where plan.workspaceID == id && plan.phase == .planned {
        invalidated.insert(plan.id)
      }
    }

    func connectWorkspace(_ id: UUID? = nil) async {
      guard !working else { return }
      checkedWorkspace = nil
      guard let result = await send(DeploymentConnect.self, .init(workspaceID: id)) else { return }
      guard id == nil || id == result.workspaceID else {
        failure = "The workspace changed. Refresh before continuing."
        return
      }
      if !workspaces.contains(result.workspaceID) { workspaces.append(result.workspaceID) }
      invalidatePlans(result.workspaceID)
      workspace = result.workspaceID.uuidString
      checkedWorkspace = result.workspaceID
    }

    func verifyWorkspace() async {
      guard !working, let id = savedWorkspace else { return }
      checkedWorkspace = nil
      guard let result = await send(DeploymentVerify.self, .init(workspaceID: id)) else { return }
      guard result.workspaceID == id else {
        failure = "The workspace changed. Refresh before continuing."
        return
      }
      checkedWorkspace = id
    }

    func disconnectWorkspace(_ id: UUID) async {
      guard !working, savedWorkspace == id else { return }
      checkedWorkspace = nil
      guard let result = await send(DeploymentDisconnect.self, .init(workspaceID: id)) else { return }
      guard result.workspaceID == id else {
        failure = "The workspace changed. Refresh before continuing."
        return
      }
      invalidatePlans(id)
      workspaces.removeAll { $0 == id }
      workspace = ""
    }

    func open(_ id: UUID) {
      guard !working else { return }
      selected = history.first { $0.id == id }
    }

    func beginReview() {
      guard !working else { return }
      if let selected {
        workspace = selected.workspaceID.uuidString
        if packed?.inspection != selected.inspection { resetPacking() }
      } else {
        source = .project
        resetPacking()
        prefix = ""
      }
      selected = nil
      failure = nil
      needsRefresh = false
    }

    func plan() async {
      let selection = selectionID
      guard let inputs, let result = await send(DeploymentPrepare.self, inputs),
        selection == selectionID
      else { return }
      if let packed,
        result.inspection != packed.inspection || result.files != packed.files
          || result.profile != packed.profile || (!packed.graphs.isEmpty && packed.graphs != result.graphs)
      {
        failure = "The local files changed after packaging. Pack the project again before reviewing."
        return
      }
      accept(result)
    }

    func submit() async {
      guard canSubmit, let selected else { return }
      await update(
        DeploymentSubmit.self, .init(id: selected.id, stageSha256: selected.inspection.stageSha256))
    }

    func refresh() async {
      guard let selected else { return }
      await update(DeploymentStatus.self, .init(id: selected.id))
    }

    func reconcile() async {
      guard !needsRefresh, let selected, selected.canReconcile else { return }
      await update(DeploymentReconcile.self, .init(id: selected.id))
    }

    func cleanup() async {
      guard !needsRefresh, let selected, selected.canCleanup else { return }
      await update(DeploymentCleanup.self, .init(id: selected.id))
    }

    private func update<C: WorkspaceCommand>(_ command: C.Type, _ params: C.Params) async
    where C.Result == DeploymentReceipt {
      guard let result = await send(command, params) else { return }
      guard let selected, result.id == selected.id, result.workspaceID == selected.workspaceID,
        result.name == selected.name, result.inspection == selected.inspection,
        result.files == selected.files, result.configured == selected.configured,
        selected.deploymentID == nil || result.deploymentID == selected.deploymentID,
        selected.revisionID == nil || result.revisionID == selected.revisionID,
        selected.assistantID == nil || result.assistantID == selected.assistantID,
        result.graphs.count == selected.graphs.count,
        zip(selected.graphs, result.graphs).allSatisfy({ original, current in
          original.route == current.route && original.graphID == current.graphID
            && original.probe == current.probe
            && (original.assistantID == nil || original.assistantID == current.assistantID)
        })
      else {
        needsRefresh = true
        failure = "The response belongs to a different review. Refresh this receipt."
        return
      }
      accept(result)
    }

    private func accept(_ result: DeploymentReceipt) {
      needsRefresh = false
      history.removeAll { $0.id == result.id }
      history.insert(result, at: 0)
      selected = result
    }

    /// Admit one request at a time. Never repeat a mutation after an uncertain result.
    /// Keep transport diagnostics out of both the sheet and the shared settings error line.
    private func send<C: WorkspaceCommand>(_ command: C.Type, _ params: C.Params) async -> C.Result? {
      guard !closed, !working, !Task.isCancelled else { return nil }
      guard generation == model.accountGeneration else {
        close()
        return nil
      }
      guard !model.relaysThroughHub, model.link == .ready, let client = model.client else {
        failure = "Reconnect to the Mac coordinator and try again."
        return nil
      }
      request = C.method
      defer { request = nil }
      failure = nil
      let options: RequestOptions
      switch C.method {
      case .deploymentConnect: options = WorkspaceModel.mutation(timeout: .seconds(600))
      case .deploymentVerify: options = RequestOptions(timeout: .seconds(270))
      default:
        options = C.method.isMutation ? WorkspaceModel.mutation(timeout: .seconds(180)) : RequestOptions()
      }
      let response: Result<C.Result, WorkspaceError>
      do {
        response = .success(try await client.request(command, params, options: options))
      } catch {
        response = .failure(WorkspaceError.from(error))
      }
      guard !closed, generation == model.accountGeneration else {
        close()
        return nil
      }
      guard !Task.isCancelled else { return nil }
      guard model.client === client else {
        failure = "The Mac coordinator reconnected. Refresh to check the original attempt."
        needsRefresh = selected != nil
        return nil
      }
      switch response {
      case .success(let result): return result
      case .failure(let error):
        if let selected, selected.phase == .planned,
          error.code == .identityChanged || error.code == .credentialRejected
        {
          invalidated.insert(selected.id)
        }
        needsRefresh = selected != nil && error.code != .authRequired
        failure = DeploymentFailure.describe(error.code, method: C.method)
        return nil
      }
    }
  }
#endif
