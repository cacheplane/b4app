#if os(macOS)
  import SwiftUI
  import UniformTypeIdentifiers
  import WorkspaceProtocol

  struct ProjectSyncView: View {
    @State private var session: ProjectSyncSession
    @State private var choosing = false
    @State private var finding = false
    @State private var projectID = ""
    @State private var pausing: ProjectSyncReceipt?
    @State private var phoneProject: ProjectSyncReceipt?
    @Environment(\.dismiss) private var dismiss

    init(model: WorkspaceModel) {
      _session = State(initialValue: ProjectSyncSession(model: model))
    }

    private var title: String {
      if session.previewReview != nil { return "Review private LangSmith previews" }
      if session.selfServePreviews && session.folder != nil { return "Review backup" }
      if session.restored != nil { return "Copy restored" }
      if session.selection != nil { return "Restore a copy" }
      if session.history != nil { return "Snapshot history" }
      return session.backups == nil ? "Project sync" : "Hub backups"
    }

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.l) {
        HStack(spacing: LLA.Space.m) {
          Text(title).llaTitle().accessibilityAddTraits(.isHeader)
          Spacer()
          if session.working {
            ProgressView().controlSize(.small).accessibilityLabel("Checking sync")
          }
          if session.folder == nil && session.selection == nil && session.previewReview == nil {
            Button("Refresh") { Task { await session.refresh() } }
              .buttonStyle(.llaOutline).keyboardShortcut("r").disabled(session.working)
          }
        }
        ScrollView {
          VStack(alignment: .leading, spacing: LLA.Space.m) {
            if let review = session.previewReview {
              HostedPreviewReview(session: session, project: review)
            } else if let history = session.history {
              ProjectHistoryView(session: session, history: history)
            } else if let backups = session.backups {
              ProjectBackupsView(session: session, page: backups)
            } else if let folder = session.folder {
              setup(folder)
            } else {
              if let origin = session.hostedOrigin {
                Text(verbatim: origin.absoluteString).font(LLAFont.codeSmall).textSelection(.enabled)
              }
              if session.selfServePreviews {
                if session.projects.isEmpty {
                  Text(
                    "Choose the supplied Release Team folder and approve a backup. Keep it unchanged until you see generation 1. You can then review private previews or keep backups only."
                  ).llaSmallMuted()
                }
              } else {
                Text(
                  "Back up trusted B4 projects from this Mac to your Hub. Sync continues when you close this window."
                )
                .llaSmallMuted()
              }
              findBackup
              if !session.selfServePreviews && session.projects.isEmpty && !session.working
                && session.failure == nil
              {
                Text("Browse existing backups or choose a folder to start a backup.").font(LLAFont.bodyStrong)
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
        .id(title)
        if let failure = session.failure {
          Text(failure).font(LLAFont.small).foregroundStyle(LLA.Color.danger)
        }
        HStack(spacing: LLA.Space.s) {
          if session.folder != nil || session.history != nil || session.backups != nil
            || session.previewReview != nil
          {
            Button("Back") { session.back() }.buttonStyle(.llaLink).disabled(session.working)
          } else {
            Button("Browse backups") { Task { await session.browse() } }
              .buttonStyle(.llaOutline).disabled(session.working)
              .accessibilityIdentifier("project-sync-backups")
          }
          Spacer()
          Button("Done") { dismiss() }.buttonStyle(.llaSecondary).keyboardShortcut(.cancelAction)
          if session.previewReview != nil {
            Button("Request previews…") { Task { await session.confirmPreview() } }
              .buttonStyle(.llaPrimary).disabled(!session.canConfirmPreview)
              .accessibilityIdentifier("project-preview-confirm")
          } else if session.selection != nil && session.restored == nil {
            Button("Restore copy…") { Task { await session.restore() } }
              .buttonStyle(.llaPrimary).disabled(!session.canRestore)
              .accessibilityIdentifier("project-sync-restore")
          } else if session.history == nil && session.backups == nil && session.folder == nil {
            Button("Choose folder…") { choosing = true }.buttonStyle(.llaPrimary)
              .disabled(session.working)
              .accessibilityIdentifier("project-sync-folder")
          } else if session.folder != nil {
            Button(session.selfServePreviews ? "Start backup…" : "Start sync…") {
              Task { await session.start() }
            }
            .buttonStyle(.llaPrimary).disabled(!session.canStart)
            .accessibilityIdentifier("project-sync-start")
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
      .sheet(item: $phoneProject) { project in
        HostedPhoneCodeSheet(session: session, project: project)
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
        if session.selfServePreviews && (project.preview || project.generation == 1) {
          Text(
            "Pause uploads from \(project.project)? This project can’t start any more previews in this trial. Backups remain and existing previews can stay online until cleanup. Wait for the Hub to confirm."
          )
        } else {
          Text(
            "Pause uploads from \(project.project). Existing snapshots and hosted deployments remain. The Hub must confirm the pause."
          )
        }
      }
      .task {
        await session.refresh()
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(5)) } catch { return }
          guard session.isCurrent else {
            session.close()
            dismiss()
            return
          }
          if session.folder == nil, session.history == nil, session.backups == nil, pausing == nil, !choosing,
            !finding, phoneProject == nil, session.previewReview == nil,
            !session.working, session.failure == nil
          {
            await session.refresh()
          }
        }
      }
      .onDisappear { session.close() }
    }

    private var findBackup: some View {
      DisclosureGroup("Find a backup by project ID", isExpanded: $finding) {
        VStack(alignment: .leading, spacing: LLA.Space.s) {
          Text("Use the project ID from the original Mac while signed in to the same Hub account.")
            .llaSmallMuted()
          HStack(spacing: LLA.Space.s) {
            LLAFormField(placeholder: "Project UUID", text: $projectID, mono: true)
              .accessibilityLabel("Backup project ID")
            let id = UUID(uuidString: projectID.trimmingCharacters(in: .whitespacesAndNewlines))
            Button("Show history") {
              if let id { Task { await session.showHistory(id) } }
            }.buttonStyle(.llaOutline).disabled(id == nil)
          }
        }.padding(.top, LLA.Space.s)
      }.font(LLAFont.smallStrong)
    }

    @ViewBuilder private func setup(_ folder: URL) -> some View {
      VStack(alignment: .leading, spacing: LLA.Space.s) {
        Text("Back up this project").font(LLAFont.bodyStrong)
        Text(verbatim: folder.path).font(LLAFont.codeSmall).textSelection(.enabled)
        if let origin = session.hostedOrigin {
          Text(verbatim: origin.absoluteString).font(LLAFont.codeSmall).textSelection(.enabled)
        }
        Text(
          "This Mac uploads eligible source, tests, project instructions, configuration and the npm lock after edits. Check those files for credentials first."
        )
        .llaSmallMuted()
        Text(
          "Local .env files, installed dependencies and the runtime workspace stay on this Mac. Only this Mac can write these snapshots."
        )
        .llaSmallMuted()
      }
      if session.selfServePreviews {
        LLACard(fill: .surface) {
          Text(
            "Backup only. Use the unmodified test sample. Check the folder and service in the Mac approval prompt. Previews stay off until you review and approve them separately."
          ).llaSmall()
        }
      } else {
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
    }

    @ViewBuilder private func row(_ project: ProjectSyncReceipt) -> some View {
      LLACard(fill: .surface) {
        VStack(alignment: .leading, spacing: LLA.Space.s) {
          HStack {
            Text(verbatim: B4ProjectSummary.folder(project.project))
              .font(LLAFont.bodyStrong).textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("History…") { Task { await session.showHistory(project.id) } }
              .buttonStyle(.llaOutline)
              .accessibilityLabel("Show snapshot history for \(project.project)")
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
          Text(ProjectSyncSummary.state(project, hosted: session.selfServePreviews)).font(
            LLAFont.smallStrong)
          Text(verbatim: project.message).llaSmallMuted()
          Text("Project \(project.id.uuidString)").font(LLAFont.codeSmall).textSelection(.enabled)
          if let digest = project.treeSha256 {
            Text("Last snapshot \(digest)").font(LLAFont.codeSmall)
              .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
          if session.selfServePreviews {
            Text(HostedProjectGuide.nextStep(project)).llaSmall()
              .accessibilityIdentifier("project-sync-next-step")
          }
          HStack(spacing: LLA.Space.s) {
            if session.canReviewPreview(project) {
              Button("Review previews…") { session.reviewPreview(project) }
                .buttonStyle(.llaPrimary)
                .accessibilityLabel("Review private previews for \(project.project)")
                .accessibilityIdentifier("project-preview-review")
            }
            if session.canShowPhoneCode(project) {
              Button("Show phone code…") { phoneProject = project }
                .buttonStyle(.llaOutline)
                .accessibilityLabel("Show phone status code for \(project.project)")
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private struct HostedPhoneCodeSheet: View {
    let session: ProjectSyncSession
    let project: ProjectSyncReceipt
    @Environment(\.dismiss) private var dismiss
    @State private var reference: HostedCodeReference?
    @State private var closed = false
    @State private var requested = false
    @State private var failure: String?
    @State private var revealed = false

    private func clear() {
      reference?.erase()
      reference = nil
      revealed = false
    }

    private func close() {
      closed = true
      clear()
      dismiss()
    }

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.m) {
        Text("View project status on iPhone").llaTitle()
        Text(verbatim: B4ProjectSummary.folder(project.project)).font(LLAFont.bodyStrong)
        Text(verbatim: project.id.uuidString.lowercased()).font(LLAFont.codeSmall)
          .accessibilityLabel("Project \(project.id.uuidString.lowercased())")
        Text("Last observed generation \(project.generation)").llaSmallMuted()
        if let origin = session.hostedOrigin { Text(verbatim: origin.absoluteString).llaSmallMuted() }
        if let reference, session.canShowPhoneCode(project), let code = reference.read() {
          Text(
            "In B4 Status, check the service, scan or enter the code, then tap View status. Keep the code private."
          )
          .llaSmallMuted()
          if let image = QRCode.image(for: code) {
            Image(decorative: image, scale: 1).interpolation(.none).resizable()
              .frame(width: 196, height: 196).frame(maxWidth: .infinity)
              .privacySensitive()
          }
          Text("Expires \(reference.expiresAt, style: .time)")
            .llaSmallMuted()
          Button(revealed ? "Hide code" : "Reveal for manual entry") { revealed.toggle() }
            .buttonStyle(.llaLink)
          if revealed {
            Text(verbatim: code).font(LLAFont.codeSmall).privacySensitive()
              .fixedSize(horizontal: false, vertical: true)
          }
        } else if let failure {
          Text(failure).font(LLAFont.small).foregroundStyle(LLA.Color.danger)
        } else if requested {
          ProgressView("Creating code…")
        } else {
          Text(
            "Anyone with this code can read this project’s status for 15 minutes. Creating a code replaces the previous one. The phone cannot read source files or make changes."
          )
          .llaSmallMuted().fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          Spacer()
          Button(requested ? "Done" : "Cancel") { close() }.keyboardShortcut(.cancelAction)
            .buttonStyle(.llaSecondary)
          if !requested {
            Button("Create code") { requested = true }.buttonStyle(.llaPrimary)
          }
        }
      }
      .padding(LLA.Space.xl)
      .frame(width: 440)
      .background(LLA.Color.bg)
      .task(id: requested) {
        guard requested, !closed else { return }
        defer { clear() }
        guard let issued = await session.issuePhoneCode(project) else {
          failure = "Couldn’t confirm the code. Check your connection and the saved project."
          return
        }
        defer { issued.erase() }
        guard !closed, !Task.isCancelled else { return }
        reference = issued
        while !closed, session.canShowPhoneCode(project), issued.read() != nil {
          let remaining = max(0, issued.expiresAt.timeIntervalSinceNow)
          do { try await Task.sleep(for: .seconds(min(1, remaining))) } catch { return }
        }
        failure = "This code is no longer available. Close this sheet to request another."
      }
      .onChange(of: session.canShowPhoneCode(project)) { _, allowed in
        if !allowed { close() }
      }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
        close()
      }
      .onDisappear {
        closed = true
        clear()
      }
    }
  }

  enum ProjectSyncSummary {
    static func state(_ receipt: ProjectSyncReceipt, hosted: Bool = false) -> String {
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
      if hosted && receipt.generation == 0 { return "\(state) · Waiting for the first backup" }
      if hosted && receipt.preview && receipt.phase == .pending && receipt.previewState == "disabled" {
        return "\(state) · \(generation) · Private preview requested"
      }
      let mode =
        receipt.preview
        ? (receipt.previewState.map { "Last preview · \($0)" } ?? "Private preview requested")
        : "Backup only"
      return "\(state) · \(generation) · \(mode)"
    }
  }
#endif
