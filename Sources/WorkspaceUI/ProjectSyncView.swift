#if os(macOS)
  import SwiftUI
  import UniformTypeIdentifiers
  import WorkspaceProtocol

  struct ProjectSyncView: View {
    @State private var session: ProjectSyncSession
    @State private var choosing = false
    @State private var pausing: ProjectSyncReceipt?
    @Environment(\.dismiss) private var dismiss

    init(model: WorkspaceModel) {
      _session = State(initialValue: ProjectSyncSession(model: model))
    }

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.l) {
        HStack(spacing: LLA.Space.m) {
          Text("Project sync").llaTitle().accessibilityAddTraits(.isHeader)
          Spacer()
          if session.working {
            ProgressView().controlSize(.small).accessibilityLabel("Checking sync")
          }
          if session.folder == nil {
            Button("Refresh") { Task { await session.refresh() } }
              .buttonStyle(.llaOutline).keyboardShortcut("r").disabled(session.working)
          }
        }
        ScrollView {
          VStack(alignment: .leading, spacing: LLA.Space.m) {
            if let folder = session.folder {
              setup(folder)
            } else {
              Text(
                "Back up trusted B4 projects from this Mac to your Hub. Sync continues when you close this window."
              )
              .llaSmallMuted()
              if session.projects.isEmpty && !session.working && session.failure == nil {
                Text("Choose a folder to start your first backup.").font(LLAFont.bodyStrong)
              }
              ForEach(session.projects) { project in
                row(project)
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .disabled(session.working)
        }
        .scrollBounceBehavior(.basedOnSize)
        if let failure = session.failure {
          Text(failure).font(LLAFont.small).foregroundStyle(LLA.Color.danger)
        }
        HStack(spacing: LLA.Space.s) {
          if session.folder != nil {
            Button("Back") { session.choose(nil) }.buttonStyle(.llaLink).disabled(session.working)
          }
          Spacer()
          Button("Done") { dismiss() }.buttonStyle(.llaSecondary).keyboardShortcut(.cancelAction)
          if session.folder == nil {
            Button("Choose folder…") { choosing = true }.buttonStyle(.llaPrimary)
              .disabled(session.working)
          } else {
            Button("Start sync…") { Task { await session.start() } }
              .buttonStyle(.llaPrimary).disabled(!session.canStart)
          }
        }
      }
      .padding(LLA.Space.xl)
      .frame(width: 604, height: 520)
      .foregroundStyle(LLA.Color.ink)
      .background(LLA.Color.bg)
      .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) {
        if case .success(let url) = $0 { session.choose(url) }
      }
      .alert(
        "Pause project sync?",
        isPresented: .init(
          get: { pausing != nil },
          set: {
            if !$0 { pausing = nil }
          }), presenting: pausing
      ) { project in
        Button("Pause sync") { Task { await session.stop(project) } }
        Button("Cancel", role: .cancel) {}
      } message: { project in
        Text(
          "Pause uploads from \(project.project). Existing snapshots and hosted deployments remain. The Hub must confirm the pause."
        )
      }
      .task {
        await session.refresh()
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(5)) } catch { return }
          if session.folder == nil, pausing == nil, !choosing, !session.working, session.failure == nil {
            await session.refresh()
          }
        }
      }
      .onDisappear { session.close() }
    }

    @ViewBuilder private func setup(_ folder: URL) -> some View {
      VStack(alignment: .leading, spacing: LLA.Space.s) {
        Text("Back up this project").font(LLAFont.bodyStrong)
        Text(verbatim: folder.path).font(LLAFont.codeSmall).textSelection(.enabled)
        Text(
          "This Mac uploads eligible source, tests, project instructions, configuration and the npm lock after edits. Check those files for credentials first."
        )
        .llaSmallMuted()
        Text(
          "Local .env files, installed dependencies and the runtime workspace stay on this Mac. Only this Mac can write these snapshots."
        )
        .llaSmallMuted()
      }
      LLACard(fill: .surface) {
        VStack(alignment: .leading, spacing: LLA.Space.s) {
          Toggle("Also request automatic private LangSmith previews", isOn: $session.preview)
            .font(LLAFont.bodyStrong).toggleStyle(.checkbox)
          Text(
            session.preview
              ? "Previews require separate Mac approval and a grant from the Hub operator. The server builds and deploys approved edits with test access. Previews may incur charges. Publishing stays manual."
              : "Backup only. Saving a file will not create a deployment."
          )
          .llaSmallMuted()
        }
      }
    }

    @ViewBuilder private func row(_ project: ProjectSyncReceipt) -> some View {
      LLACard(fill: .surface) {
        VStack(alignment: .leading, spacing: LLA.Space.s) {
          HStack {
            Text(verbatim: B4ProjectSummary.folder(project.project))
              .font(LLAFont.bodyStrong).textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
            Spacer()
            switch project.phase {
            case .stopped:
              Button("Set up again…") {
                session.choose(URL(filePath: project.project, directoryHint: .isDirectory))
              }
              .buttonStyle(.llaOutline)
            case .stopping:
              EmptyView()
            default:
              Button("Pause…") { pausing = project }.buttonStyle(.llaOutline)
                .accessibilityLabel("Pause sync for \(project.project)")
            }
          }
          Text(ProjectSyncSummary.state(project)).font(LLAFont.smallStrong)
          Text(verbatim: project.message).llaSmallMuted()
          Text("Project \(project.id.uuidString)").font(LLAFont.codeSmall).textSelection(.enabled)
          if let digest = project.treeSha256 {
            Text("Last snapshot \(digest)").font(LLAFont.codeSmall)
              .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  enum ProjectSyncSummary {
    static func state(_ receipt: ProjectSyncReceipt) -> String {
      let state =
        switch receipt.phase {
        case .watching: "Watching"
        case .pending: "Waiting to sync"
        case .saved: "Saved"
        case .blocked: "Needs attention"
        case .stopping: "Waiting for Hub pause"
        case .stopped: "Paused"
        }
      let generation = "Generation \(receipt.generation)"
      let mode =
        receipt.preview
        ? (receipt.previewState.map { "Last preview · \($0)" } ?? "Private preview requested")
        : "Backup only"
      return "\(state) · \(generation) · \(mode)"
    }
  }
#endif
