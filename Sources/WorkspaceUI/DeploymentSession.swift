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
    var workspace = ""
    var prefix = ""
    var stage: URL?
    var report: URL?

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
      guard let stage, stage.isFileURL, let report, report.isFileURL,
        let id = UUID(uuidString: workspace.trimmingCharacters(in: .whitespacesAndNewlines)),
        prefix.wholeMatch(of: #/[a-z][a-z0-9-]{1,26}[a-z0-9]/#) != nil
      else { return nil }
      return .init(stage: stage.path, report: report.path, workspaceID: id, name: prefix)
    }

    func close() {
      closed = true
      invalidated.removeAll()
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
      selected = nil
      guard let result = await send(DeploymentList.self, EmptyParams()) else {
        history = []
        return
      }
      needsRefresh = false
      history = result.receipts.sorted { $0.updatedAt > $1.updatedAt }
    }

    func open(_ id: UUID) {
      guard !working else { return }
      selected = history.first { $0.id == id }
    }

    func beginReview() {
      guard !working else { return }
      if let selected {
        workspace = selected.workspaceID.uuidString
      }
      selected = nil
      failure = nil
      needsRefresh = false
    }

    func plan() async {
      guard let inputs, let result = await send(DeploymentPrepare.self, inputs) else { return }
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
      guard result.id == selected?.id, result.workspaceID == selected?.workspaceID,
        result.name == selected?.name, result.inspection == selected?.inspection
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
      let options = C.method.isMutation ? WorkspaceModel.mutation(timeout: .seconds(180)) : RequestOptions()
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
