#if os(macOS)
  import SwiftUI
  import UniformTypeIdentifiers
  import WorkspaceProtocol

  struct ProjectSyncView: View {
    @State private var session: ProjectSyncSession
    @State private var choosing = false
    @State private var targeting = false
    @State private var finding = false
    @State private var projectID = ""
    @State private var pausing: ProjectSyncReceipt?
    @State private var disabling: ProjectSyncReceipt?
    @State private var phoneProject: ProjectSyncReceipt?
    @Environment(\.dismiss) private var dismiss

    init(model: WorkspaceModel) {
      _session = State(initialValue: ProjectSyncSession(model: model))
    }

    private var title: String {
      if session.previewReview != nil { return "Review private LangSmith previews" }
      if session.folder != nil { return "Review backup" }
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
            Button("Refresh") { Task { await refreshView() } }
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
              if session.projects.isEmpty {
                Text(
                  "Sync backs up edits to your Hub while this Mac is awake. A private LangSmith deployment needs separate approval."
                )
                .llaSmallMuted()
              }
              ForEach(session.projects) { project in
                row(project)
              }
              ProjectLibraryView(session: session)
              ProjectUsageView(session: session)
              findBackup
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .disabled(session.working)
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay {
          if targeting {
            RoundedRectangle(cornerRadius: LLA.Space.m)
              .strokeBorder(LLA.Color.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
              .allowsHitTesting(false)
          }
        }
        .dropDestination(
          for: URL.self,
          isEnabled: session.canDropFolder && !choosing && pausing == nil
            && disabling == nil && phoneProject == nil
        ) { urls, _ in
          targeting = false
          session.drop(urls)
        }
        .dropConfiguration { drop in
          DropConfiguration(operation: drop.itemsCount == 1 ? .copy : .forbidden)
        }
        .onDropSessionUpdated { drop in
          targeting = drop.itemsCount == 1 && (drop.phase == .entering || drop.phase == .active)
        }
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
        if project.resumeBackup == true {
          Text("Keep backups paused after the Hub turns off private previews for \(project.project)?")
        } else if session.selfServePreviews && (project.preview || project.generation == 1) {
          Text(
            "Pause uploads from \(project.project)? Pausing ends the current authorization. Backups remain and existing previews can stay online until cleanup. Wait for the Hub to confirm."
          )
        } else {
          Text(
            "Pause uploads from \(project.project). Existing snapshots and hosted deployments remain. The Hub must confirm the pause."
          )
        }
      }
      .alert(
        "Turn off automatic previews?",
        isPresented: .init(
          get: { disabling != nil },
          set: { if !$0 { disabling = nil } }), presenting: disabling
      ) { project in
        Button("Turn off previews") { Task { await session.disablePreviews(project) } }
        Button("Cancel", role: .cancel) {}
      } message: { project in
        Text(
          "Stop requesting deployments for \(project.project). Backups pause briefly and resume when the Hub confirms. Existing previews can stay online until cleanup."
        )
      }
      .task {
        await refreshView()
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(5)) } catch { return }
          guard session.isCurrent else {
            session.close()
            dismiss()
            return
          }
          session.expirePreviewOffer()
          if session.folder == nil, session.history == nil, session.backups == nil, pausing == nil,
            disabling == nil, !choosing, !finding, !targeting, phoneProject == nil,
            session.previewReview == nil,
            !session.working, session.failure == nil || session.retryStatus
          {
            await refreshView()
          }
        }
      }
      .onDisappear { session.close() }
    }

    private func refreshView() async {
      await session.refresh()
      if session.failure == nil { await session.discover() }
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
        HStack {
          Text("Back up this project").font(LLAFont.bodyStrong)
          Spacer()
          RevealProject(path: folder.path)
        }
        Text(verbatim: folder.path).font(LLAFont.codeSmall).textSelection(.enabled)
          .task(id: folder) { await session.inspect() }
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
      if let inspection = session.inspection {
        ProjectInspectionView(report: inspection)
      }
      Button("Check folder again") { Task { await session.inspect() } }
        .buttonStyle(.llaLink).accessibilityIdentifier("project-sync-reinspect")
      if session.selfServePreviews {
        Text(
          "Backup only. To request previews, wait for a saved backup and review the terms for that exact version."
        ).llaSmall()
      } else if session.previewsRequireHostedApp {
        Text("Backup only. Automatic previews on this Hub require the invitation-only hosted beta app.")
          .llaSmall()
      } else if session.inspection?.canPreview == true {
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
                session.choose(ProjectFolder.url(project.project))
              }
              .buttonStyle(.llaOutline)
            case .stopping:
              if project.resumeBackup == true {
                Button("Cancel resume…") { pausing = project }.buttonStyle(.llaOutline)
              }
            default:
              Button("Pause…") { pausing = project }.buttonStyle(.llaOutline)
                .accessibilityLabel("Pause sync for \(project.project)")
            }
          }
          Text(ProjectSyncSummary.state(project, hosted: session.selfServePreviews)).font(
            LLAFont.smallStrong)
          Text(verbatim: project.message).llaSmallMuted()
          HStack(spacing: LLA.Space.m) {
            RevealProject(path: project.project)
            if session.canDisablePreviews(project) {
              Button("Turn off previews…") { disabling = project }
                .buttonStyle(.llaLink)
                .accessibilityLabel("Turn off automatic previews for \(project.project)")
                .accessibilityIdentifier("project-disable-previews")
            }
          }
          DisclosureGroup("Project and snapshot IDs") {
            VStack(alignment: .leading, spacing: LLA.Space.xs) {
              Text("Project \(project.id.uuidString)").font(LLAFont.codeSmall)
              if let digest = project.treeSha256 {
                Text("Last snapshot \(digest)").font(LLAFont.codeSmall)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
          }.font(LLAFont.smallStrong)
          if session.selfServePreviews || project.phase != .saved {
            Text(HostedProjectGuide.nextStep(project)).llaSmall()
              .accessibilityIdentifier("project-sync-next-step")
          }
          HStack(spacing: LLA.Space.s) {
            if session.canReviewPreview(project) {
              Button("Review previews…") { Task { await session.reviewPreview(project) } }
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
      if receipt.phase == .stopping && receipt.resumeBackup == true {
        return "Turning off previews · Waiting to resume backups"
      }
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
