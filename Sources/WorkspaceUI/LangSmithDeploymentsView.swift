#if os(macOS)
  import SwiftUI
  import UniformTypeIdentifiers
  import WorkspaceProtocol

  /// Account-local history includes reviews created from the CLI. Only an open, active receipt
  /// polls the coordinator. The coordinator owns the work even after this sheet goes away.
  struct LangSmithDeploymentsView: View {
    @State private var session: DeploymentSession
    @State private var creating = false
    @State private var confirmingRemoval = false
    @Environment(\.dismiss) private var dismiss

    init(model: WorkspaceModel) {
      _session = State(initialValue: DeploymentSession(model: model))
    }

    private var title: String {
      if let receipt = session.selected {
        return receipt.phase == .planned ? "Review private deployment" : receipt.name
      }
      return creating ? "New LangSmith deployment" : "LangSmith deployments"
    }

    private var pollingID: UUID? {
      guard let receipt = session.selected, !session.needsRefresh else { return nil }
      switch receipt.phase {
      case .submitting, .uploading, .deploying, .verifying, .removing: return receipt.id
      default: return nil
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.l) {
        HStack(spacing: LLA.Space.m) {
          Text(title).llaTitle().accessibilityAddTraits(.isHeader)
          Spacer(minLength: 0)
          if session.working {
            ProgressView().controlSize(.small).accessibilityLabel(
              session.request == .deploymentPack ? "Packing project" : "Checking deployment")
          }
          if !creating {
            Button("Refresh") { Task { await refresh() } }
              .buttonStyle(.llaOutline).keyboardShortcut("r").disabled(session.working)
          }
        }
        ScrollView {
          Group {
            if let receipt = session.selected {
              DeploymentReceiptView(receipt: receipt, requiresNewPlan: session.requiresNewPlan)
            } else if creating {
              DeploymentSetup(session: session).disabled(session.working)
            } else {
              history
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        if let failure = session.failure {
          Text(failure).font(LLAFont.small).foregroundStyle(LLA.Color.danger)
            .fixedSize(horizontal: false, vertical: true)
        }
        actions
      }
      .padding(LLA.Space.xl)
      .frame(width: 604, height: 520)
      .foregroundStyle(LLA.Color.ink)
      .background(LLA.Color.bg)
      .task { await session.list() }
      .task(id: pollingID) {
        guard let id = pollingID else { return }
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(6)) } catch { return }
          guard pollingID == id else { return }
          if !session.working { await session.refresh() }
        }
      }
      .onDisappear { session.close() }
      .alert("Remove this deployment?", isPresented: $confirmingRemoval, presenting: session.selected) {
        _ in
        Button("Remove", role: .destructive) { Task { await session.cleanup() } }
        Button("Cancel", role: .cancel) {}
      } message: { receipt in
        Text(
          "LangSmith will stop serving \(receipt.name). This removes the hosted deployment \(receipt.deploymentID?.uuidString ?? "") and its linked tracing project. The local receipt stays on this Mac."
        )
      }
    }

    private func beginReview() {
      session.beginReview()
      creating = true
    }

    private func refresh() async {
      if session.selected != nil { await session.refresh() } else { await session.list() }
    }

    private var history: some View {
      VStack(alignment: .leading, spacing: LLA.Space.m) {
        LangSmithWorkspaceControls(session: session)
        Text(
          "Reviews and deployment receipts for this account on this Mac. Choose one to check its progress or recover an interrupted deployment."
        )
        .llaSmallMuted()
        if session.history.isEmpty {
          if !session.working && session.failure == nil {
            LLACard(fill: .surface) {
              VStack(alignment: .leading, spacing: LLA.Space.s) {
                Text("No deployments yet").font(LLAFont.bodyStrong)
                Text(
                  "Pack a trusted B4 project or open a staged package. You can review the files, destination and estimated costs before anything is uploaded."
                ).llaSmallMuted()
              }
            }
          }
        } else {
          LLAFormGroup {
            ForEach(session.history) { receipt in
              Button {
                session.open(receipt.id)
                Task { await session.refresh() }
              } label: {
                HStack(spacing: LLA.Space.m) {
                  VStack(alignment: .leading, spacing: LLA.Space.xs) {
                    Text(receipt.name).font(LLAFont.bodyStrong)
                    Text(receipt.updatedAt, format: .dateTime.month().day().year().hour().minute())
                      .llaCaption()
                  }
                  Spacer(minLength: LLA.Space.s)
                  DeploymentStatusLabel(receipt: receipt)
                  GlyphImage(.disclosureClosed, role: .indicator)
                    .foregroundStyle(LLA.Color.muted).accessibilityHidden(true)
                }
                .padding(LLA.Space.m)
                .contentShape(Rectangle())
              }
              .buttonStyle(.llaRow)
              .accessibilityHint("Open deployment receipt")
            }
          }
          .disabled(session.working)
        }
      }
    }

    private var actions: some View {
      HStack(spacing: LLA.Space.s) {
        if creating || session.selected != nil {
          Button("All deployments") {
            creating = false
            Task { await session.list() }
          }
          .buttonStyle(.llaLink).disabled(session.working)
        }
        Spacer(minLength: 0)
        Button("Done") { dismiss() }.buttonStyle(.llaSecondary).keyboardShortcut(.cancelAction)
        Group {
          if let receipt = session.selected {
            if receipt.canCleanup {
              Button("Remove…") { confirmingRemoval = true }
                .buttonStyle(.llaDanger).disabled(session.needsRefresh)
            }
            if receipt.canReconcile {
              Button("Reconcile") { Task { await session.reconcile() } }
                .buttonStyle(.llaPrimary).disabled(session.needsRefresh)
                .help("Check the existing attempt in LangSmith without creating a new deployment.")
            }
            if session.requiresNewPlan {
              Button("New plan…") { beginReview() }.buttonStyle(.llaPrimary)
            } else if receipt.canSubmit {
              Button("Deploy…") { Task { await session.submit() } }
                .buttonStyle(.llaPrimary).disabled(!session.canSubmit)
                .accessibilityIdentifier("langsmith-submit")
                .accessibilityHint("Ask the Mac owner to approve this package and destination.")
            }
          } else if creating && session.source == .project && session.packed == nil {
            Button(session.request == .deploymentPack ? "Packing…" : "Pack project…") {
              Task { await session.pack() }
            }
            .buttonStyle(.llaPrimary)
            .disabled(!session.canPack)
            .accessibilityIdentifier("langsmith-pack")
            .accessibilityHint("Ask the Mac owner to approve running this local project.")
          } else if creating && (session.source == .package || session.packed?.profile != nil) {
            Button("Review package") {
              Task {
                await session.plan()
                if session.selected != nil { creating = false }
              }
            }
            .buttonStyle(.llaPrimary).keyboardShortcut(.defaultAction)
            .disabled(!session.canPlan)
          } else if !creating {
            Button("New deployment…") { beginReview() }
              .buttonStyle(.llaPrimary).accessibilityIdentifier("langsmith-new-deployment")
          }
        }
        .disabled(session.working)
      }
    }
  }

  private struct DeploymentSetup: View {
    @Bindable var session: DeploymentSession
    @State private var choosingFolder = false
    @State private var choosingReport = false

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.m) {
        Picker("Source", selection: $session.source) {
          Text("Project folder").tag(DeploymentSession.Source.project)
          Text("Existing package").tag(DeploymentSession.Source.package)
        }.pickerStyle(.segmented).labelsHidden()
        if session.source == .project {
          if let packed = session.packed {
            DeploymentPackedView(package: packed) { session.resetPacking() }
          } else {
            DeploymentProjectView(session: session)
          }
        } else {
          Text(
            "Choose the package folder and separate JSON report from b4 pack. Review each graph before deploying a supported v2 package. Only recognized examples run during verification."
          )
          .llaSmallMuted()
          LLAFormGroup {
            picker(.folder, selection: $session.stage, showing: $choosingFolder)
            picker(.report, selection: $session.report, showing: $choosingReport)
          }
        }
        if session.source == .package || session.packed?.profile != nil {
          destination
        }
      }
    }

    private var destination: some View {
      VStack(alignment: .leading, spacing: LLA.Space.m) {
        LLAFormGroup {
          LLAFormRow(label: "Workspace") {
            LLAFormField(placeholder: "US LangSmith workspace UUID", text: $session.workspace, mono: true)
              .accessibilityLabel("LangSmith workspace UUID")
          }
          LLAFormRow(label: "Name prefix") {
            LLAFormField(placeholder: "my-project", text: $session.prefix)
              .accessibilityLabel("Deployment name prefix")
          }
        }
        Text(
          "Use 3–28 lowercase letters, numbers or hyphens. Start with a letter and end with a letter or number. Your Mac adds a unique suffix."
        ).llaCaption()
        LangSmithWorkspaceControls(session: session)
      }
    }

    private func picker(
      _ input: DeploymentReview.Input, selection: Binding<URL?>, showing: Binding<Bool>
    ) -> some View {
      LLAFormRow(label: input.label) {
        HStack(spacing: LLA.Space.s) {
          Text(selection.wrappedValue?.lastPathComponent ?? "Not selected")
            .llaSmallMuted().lineLimit(1).truncationMode(.middle)
          Spacer(minLength: LLA.Space.s)
          Button(selection.wrappedValue == nil ? "Choose…" : "Change…") { showing.wrappedValue = true }
            .buttonStyle(.llaOutline)
            .accessibilityLabel("Choose \(input.label)")
            .fileImporter(isPresented: showing, allowedContentTypes: [input == .folder ? .folder : .json]) {
              if case .success(let url) = $0 { selection.wrappedValue = url }
            }
        }
      }
    }
  }

  private struct LangSmithWorkspaceControls: View {
    @Bindable var session: DeploymentSession
    @State private var disconnecting: UUID?

    var body: some View {
      LLACard(fill: .surface) {
        VStack(alignment: .leading, spacing: LLA.Space.s) {
          HStack(spacing: LLA.Space.s) {
            Text("LangSmith US").font(LLAFont.bodyStrong)
            Spacer()
            Button("Connect workspace…") { Task { await session.connectWorkspace() } }
              .buttonStyle(.llaOutline)
              .accessibilityIdentifier("langsmith-connect")
          }
          if session.workspaces.isEmpty {
            Text(
              "Use a dedicated LangSmith key. Choose a workspace and enter your OpenAI key in secure Mac prompts. B4 saves both keys in Keychain for this account."
            ).llaSmallMuted()
          } else {
            Picker(
              "Saved workspace",
              selection: Binding<UUID?>(
                get: { session.savedWorkspace },
                set: { if let id = $0 { session.workspace = id.uuidString } }
              )
            ) {
              if session.savedWorkspace == nil {
                Text("Choose a workspace").tag(nil as UUID?)
              }
              ForEach(session.workspaces, id: \.self) { id in
                Text(verbatim: id.uuidString).tag(Optional(id))
              }
            }
            .font(LLAFont.codeSmall)
            .accessibilityIdentifier("langsmith-workspace")
            if let id = session.savedWorkspace {
              HStack(spacing: LLA.Space.m) {
                Button("Check access") { Task { await session.verifyWorkspace() } }
                  .buttonStyle(.llaOutline)
                Button("Replace keys…") { Task { await session.connectWorkspace(id) } }
                  .buttonStyle(.llaLink)
                Spacer()
                Button("Disconnect…") { disconnecting = id }.buttonStyle(.llaLink)
              }
              if session.checkedWorkspace == id {
                Text("Deployment read access confirmed. Writes and model access remain untested.")
                  .llaSmallMuted()
              }
            }
          }
          if session.request == .deploymentConnect {
            Text("Follow the secure prompts on this Mac, then approve saving your keys.").llaCaption()
          } else {
            Text("Connecting checks read access only. Deployment needs a separate review.").llaCaption()
          }
        }
      }
      .disabled(session.working)
      .alert(
        "Disconnect this workspace?",
        isPresented: Binding(
          get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }),
        presenting: disconnecting
      ) { id in
        Button("Disconnect", role: .destructive) { Task { await session.disconnectWorkspace(id) } }
        Button("Cancel", role: .cancel) {}
      } message: { id in
        Text(
          "This removes both local keys for \(id.uuidString). Existing deployments stay online and may incur charges. Reconnect to manage them. Revoke the original keys at their providers."
        )
      }
    }
  }

  struct DeploymentSetupHelp: View {
    let workspace: UUID?
    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.xs) {
        Text("Choose New plan, connect this workspace, then review the package again.").llaSmallMuted()
        Text(verbatim: "agent-workspace deploy connect --workspace \(workspace?.uuidString ?? "<UUID>")")
          .font(LLAFont.codeSmall).textSelection(.enabled)
      }
    }
  }
#endif
