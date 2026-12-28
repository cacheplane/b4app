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
    var preview = false

    init(model: WorkspaceModel) {
      self.model = model
      generation = model.accountGeneration
    }

    func choose(_ url: URL?) {
      guard !closed, !working else { return }
      folder = url
      preview = false
      failure = nil
    }

    private var path: String? {
      guard let folder, folder.isFileURL, (folder.host ?? "").isEmpty, folder.path != "/",
        folder.path.rangeOfCharacter(from: .controlCharacters) == nil
      else { return nil }
      return DeploymentPack.localPath(folder.path)
    }

    var canStart: Bool { !closed && !working && path != nil }

    func refresh() async {
      guard let listing = await send(ProjectSyncStatus.self, EmptyParams()) else { return }
      guard Set(listing.projects.map(\.id)).count == listing.projects.count else {
        failure = Self.mismatch
        return
      }
      projects = listing.projects
    }

    private static let mismatch = "The sync result changed. Refresh to check the original project."

    func start() async {
      guard canStart, let path else { return }
      let request = ProjectSyncStart.Params(project: path, preview: preview)
      guard let receipt = await send(ProjectSyncStart.self, request) else { return }
      guard receipt.project == path, receipt.preview == request.preview,
        receipt.phase != .stopped, receipt.phase != .stopping
      else {
        failure = Self.mismatch
        return
      }
      choose(nil)
      projects.removeAll { $0.id == receipt.id }
      projects.insert(receipt, at: 0)
    }

    func stop(_ project: ProjectSyncReceipt) async {
      guard projects.contains(project), project.phase != .stopped, project.phase != .stopping else { return }
      guard let result = await send(ProjectSyncStop.self, .init(id: project.id)) else { return }
      guard result.id == project.id, result.project == project.project,
        result.phase == .stopping || result.phase == .stopped,
        let index = projects.firstIndex(where: { $0.id == project.id })
      else {
        failure = Self.mismatch
        return
      }
      projects[index] = result
    }

    func close() {
      closed = true
      projects = []
      folder = nil
      preview = false
      failure = nil
    }

    private func send<C: WorkspaceCommand>(_ command: C.Type, _ params: C.Params) async -> C.Result? {
      guard !closed, !working, !Task.isCancelled else { return nil }
      guard model.accountGeneration == generation else {
        close()
        return nil
      }
      guard !model.relaysThroughHub, model.link == .ready, let client = model.client else {
        failure = "Reconnect to the Mac coordinator and refresh."
        return nil
      }
      working = true
      defer { working = false }
      let options = C.method.isMutation ? WorkspaceModel.mutation(timeout: .seconds(180)) : RequestOptions()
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
      guard !Task.isCancelled, model.client === client else {
        failure = Self.mismatch
        return nil
      }
      switch response {
      case .success(let result):
        failure = nil
        return result
      case .failure(let error):
        // Transport failures can include a local path or a provider diagnostic.
        failure =
          switch error.code {
          case .authRequired: "The Mac owner needs to approve sync."
          case .allowanceExceeded: "Pause another project before syncing this one."
          case .ownedProcessConflict:
            "Wait for approval or pause the existing sync before changing its settings."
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
