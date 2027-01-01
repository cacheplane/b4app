#if os(macOS)
  import SwiftUI
  import WorkspaceProtocol

  extension SignInConfiguration {
    /// Only the shared beta offers project consent. Other pinned builds use
    /// operator grants and still support phone status.
    var selfServePreviews: Bool { hostedOrigin?.absoluteString == "https://hub.test.b4.run" }
  }

  /// Visible after enrollment even if the account already has threads or connections.
  struct HostedProjectEntry: View {
    let model: WorkspaceModel
    @State private var showingSync = false

    var body: some View {
      HStack(spacing: LLA.Space.m) {
        VStack(alignment: .leading, spacing: LLA.Space.xs) {
          Text("Private beta").font(LLAFont.smallStrong)
          Text(
            model.canOpenProjectSync
              ? "Back up a project and review private previews." : "Waiting for this Mac to reconnect."
          ).llaSmallMuted()
        }
        Spacer()
        Button("Project sync…") { showingSync = true }
          .buttonStyle(.llaPrimary)
          .accessibilityIdentifier("hosted-project-sync")
          .disabled(!model.canOpenProjectSync)
      }
      .padding(.horizontal, LLA.Metrics.margin)
      .padding(.vertical, LLA.Space.s)
      .background(LLA.Color.surface)
      .sheet(isPresented: $showingSync) { ProjectSyncView(model: model) }
    }
  }

  enum HostedProjectGuide {
    static let edit = "src/app/release-notes/index.ts"
    static let access =
      "The beta service checks the saved sample and deploys it privately to the b4run workspace on LangSmith US. No model calls or publishing."
    static let changes =
      "Saving an edit can replace the preview automatically. Only change the Release Notes prompt in \(edit). Keep this Mac awake and the app open to sync."
    static let automaticStop =
      "Changing any other file in the backup or reaching the offer’s expiry turns off automatic previews. Backups resume after the Hub confirms."
    static let limits =
      "One project, up to two submissions including a replacement. Each preview lasts up to 30 minutes. The 45-minute window may already be running when you opt in."
    static let cost =
      "The beta reserves up to US$0.30 for submissions. Actual charges may differ. Pausing ends this preview authorization. Existing previews can remain until cleanup."

    static func previewFailure(_ code: ErrorCode) -> String {
      switch code {
      case .authRequired:
        "Preview approval wasn’t confirmed. Refresh and review the request on this Mac."
      case .unsupportedCapability, .allowanceExceeded:
        "Previews are unavailable. Check the project and refresh. The beta window may have closed or the submission limit may have been reached."
      case .identityChanged, .ownedProcessConflict, .protocolInvalid, .notFound:
        "The project or writer changed. Refresh and check the saved generation in History."
      case .signedOut:
        "Sign in to the original beta account and refresh."
      default:
        "Couldn’t confirm preview approval. Refresh and check History before trying again."
      }
    }

    static func nextStep(_ project: ProjectSyncReceipt) -> String {
      switch project.phase {
      case .watching, .pending:
        return
          "Keep the app open and this Mac awake. If offline, reconnect to the Hub. Sync retries automatically."
      case .blocked:
        return
          "Keep your local edits. Check the writer in History and restore a separate copy to compare before changing folders. Sync retries once the issue is fixed."
      case .stopping:
        if project.resumeBackup == true {
          return "Stay online until the Hub confirms. Choose Cancel resume to keep backups paused."
        }
        return "Stay signed in and online until the Hub confirms the pause."
      case .stopped:
        return "Check History to restore a separate copy or transfer writing to another Mac."
      case .saved:
        break
      }
      guard project.preview else {
        return project.generation == 1 && project.treeSha256 == ProjectPreviewPolicy.starterTree
          ? "Backup saved. Keep it unchanged to request an optional private preview."
          : "Backup saved. Only projects with a matching offer can request private previews."
      }
      switch project.previewState {
      case "queued", "building", "submitting":
        return "Wait for LangSmith to confirm the new preview before editing again."
      case "ready":
        return project.generation == 2 && project.treeSha256 == ProjectPreviewPolicy.starterTree
          ? "LangSmith reported this generation ready. To try a replacement, edit the Release Notes prompt in \(edit)."
          : "LangSmith reported this generation ready. Check History to compare it with the previous preview."
      case "failed":
        return
          "The Hub saved the files. The preview failed or reached a beta limit. Check History before making another edit."
      case "removed", "removing":
        return "The preview is retiring or has ended. You can still restore the backup from History."
      case "superseded":
        return "A newer save replaced this request. Open History to check the latest generation."
      default:
        return "Preview status is unconfirmed. Refresh and check History before another edit."
      }
    }
  }

  struct HostedPreviewReview: View {
    @Bindable var session: ProjectSyncSession
    let project: ProjectSyncReceipt

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.s) {
        Text(verbatim: project.project).font(LLAFont.bodyStrong)
        Text("Project \(project.id.uuidString) · Generation \(project.generation)").font(LLAFont.codeSmall)
        Text(verbatim: project.treeSha256 ?? "").font(LLAFont.codeSmall)
        Text(verbatim: session.hostedOrigin?.absoluteString ?? "").llaSmallMuted()
      }
      .textSelection(.enabled)
      LLACard(fill: .surface) {
        VStack(alignment: .leading, spacing: LLA.Space.s) {
          if let policy = session.inspection?.previewPolicy {
            Text(
              "B4 builds this project and deploys it privately to b4run on LangSmith US. Saving approved edits can automatically replace the preview. Publishing stays manual."
            ).llaSmall()
            Text("Approved files").font(LLAFont.smallStrong)
            Text(verbatim: policy.editable.joined(separator: "\n"))
              .font(LLAFont.codeSmall).textSelection(.enabled)
            Text(HostedProjectGuide.automaticStop).llaSmall()
            Text(
              "Up to \(policy.maxSubmissions) submissions during a \(policy.windowMinutes)-minute window. Each preview lasts up to \(policy.maxMinutes) minutes. Offer expires \(policy.expiresAt)."
            ).llaSmall()
            let cost = String(format: "%.2f", Double(policy.maxCents) / 100)
            Text(
              "Estimated reservation up to US$\(cost). Actual charges may differ. Turning previews off ends this authorization. Existing previews may stay online until cleanup."
            ).llaSmall()
          } else {
            Text(HostedProjectGuide.access).llaSmall()
            Text(HostedProjectGuide.changes).llaSmall()
            Text(HostedProjectGuide.limits).llaSmall()
            Text(HostedProjectGuide.cost).llaSmall()
          }
          Toggle("Allow automatic private previews for this project", isOn: $session.acceptedPreviewTerms)
            .toggleStyle(.checkbox).font(LLAFont.bodyStrong)
            .accessibilityIdentifier("project-preview-terms")
        }
      }
    }
  }
#endif
