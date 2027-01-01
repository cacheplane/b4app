#if os(macOS)
  import SwiftUI
  import WorkspaceClient
  import WorkspaceProtocol

  /// A local status read is enough for the menu. No paths, project IDs, source or Hub calls.
  enum ProjectMenuStatus: Equatable {
    case unavailable, empty, attention(Int), waiting(Int), paused(Int), saved(Int)

    init(_ projects: [ProjectSyncReceipt]) {
      let blocked = projects.filter {
        $0.phase == .blocked || ($0.phase == .saved && $0.preview && $0.previewState == "failed")
      }.count
      let waiting = projects.filter {
        $0.phase == .watching || $0.phase == .pending || $0.phase == .stopping
      }.count
      let saved = projects.filter { $0.phase == .saved }.count
      if projects.isEmpty {
        self = .empty
      } else if blocked > 0 {
        self = .attention(blocked)
      } else if waiting > 0 {
        self = .waiting(waiting)
      } else if saved > 0 {
        self = .saved(saved)
      } else {
        self = .paused(projects.count)
      }
    }

    var glyph: Glyph {
      switch self {
      case .unavailable, .attention: .warning
      case .empty, .paused: .folder
      case .waiting: .checkAgain
      case .saved: .folderChosen
      }
    }

    var text: String {
      switch self {
      case .unavailable: "Sync status unavailable"
      case .empty: "No projects syncing"
      case .attention(let count):
        count == 1 ? "1 project needs attention" : "\(count) projects need attention"
      case .waiting(let count): count == 1 ? "1 project waiting" : "\(count) projects waiting"
      case .paused(let count): count == 1 ? "1 project paused" : "\(count) projects paused"
      case .saved(let count): count == 1 ? "1 project backed up" : "\(count) projects backed up"
      }
    }
  }

  extension WorkspaceModel {
    var canOpenProjectSync: Bool {
      guard accountState == .signedIn, !relaysThroughHub, link == .ready else { return false }
      guard let origin = signInConfiguration.hostedOrigin else { return true }
      return accountStatus?.account?.hubURL == origin.absoluteString
    }

    var currentProjectStatus: ProjectMenuStatus {
      canOpenProjectSync ? projectMenuStatus : .unavailable
    }

    public var projectMenuGlyph: Glyph { currentProjectStatus.glyph }

    public func monitorProjectStatus() async {
      while !Task.isCancelled {
        await readProjectStatus()
        do { try await Task.sleep(for: .seconds(15)) } catch { return }
      }
    }

    func readProjectStatus() async {
      guard canOpenProjectSync, let client else {
        projectMenuStatus = .unavailable
        return
      }
      let generation = accountGeneration
      let initial = projectMenuStatus
      let listing = try? await client.request(
        ProjectSyncStatus.self, EmptyParams(), options: RequestOptions(timeout: .seconds(5)))
      guard !Task.isCancelled, generation == accountGeneration, self.client === client,
        canOpenProjectSync, projectMenuStatus == initial
      else { return }
      projectMenuStatus = listing.map { ProjectMenuStatus($0.projects) } ?? .unavailable
    }
  }

  public struct ProjectSyncMenu: View {
    @Environment(\.openSettings) private var openSettings
    let model: WorkspaceModel

    public init(model: WorkspaceModel) { self.model = model }

    public var body: some View {
      Text(model.signInConfiguration.badge ?? "B4 projects")
      Text(model.currentProjectStatus.text)
      Divider()
      Button("Open Project Sync…") {
        guard model.canOpenProjectSync else { return }
        model.settingsPage = .servers
        model.projectSyncRequested = true
        NSApplication.shared.activate()
        openSettings()
      }
      .disabled(!model.canOpenProjectSync)
    }
  }
#endif
