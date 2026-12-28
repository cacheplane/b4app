#if os(macOS)
  import SwiftUI
  import UniformTypeIdentifiers
  import WorkspaceProtocol

  struct DeploymentProjectView: View {
    @Bindable var session: DeploymentSession
    @State private var choosingProject = false
    @State private var choosingParent = false

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.m) {
        Text(
          "Choose a standalone B4 project with its dependencies installed. The package and report stay on this Mac."
        )
        .llaSmallMuted()
        LLAFormGroup {
          folder("Project", selection: $session.project, showing: $choosingProject)
          folder("Save in", selection: $session.outputParent, showing: $choosingParent)
          LLAFormRow(label: "New folder") {
            LLAFormField(placeholder: "b4-package", text: $session.outputName)
              .accessibilityLabel("New package folder name")
          }
        }
        if let issue = session.packIssue {
          Text(issue).font(LLAFont.small).foregroundStyle(LLA.Color.danger)
        } else {
          Text("Use a new folder outside the project. It will contain stage and report.json.").llaCaption()
        }
        Toggle(
          "I trust this project and its dependencies to run code on this Mac.", isOn: $session.trustProject
        )
        .toggleStyle(.checkbox).font(LLAFont.smallStrong)
        .disabled(session.project == nil || session.outputParent == nil || session.packIssue != nil)
        .accessibilityIdentifier("langsmith-trust-project")
        Text(
          "Packing runs the project’s local CLI after Mac owner approval. Deployment requires a separate review."
        )
        .llaSmallMuted()
      }
    }

    private func folder(
      _ label: String, selection: Binding<URL?>, showing: Binding<Bool>
    ) -> some View {
      LLAFormRow(label: label) {
        HStack(spacing: LLA.Space.s) {
          Text(verbatim: selection.wrappedValue?.path ?? "Not selected")
            .llaSmallMuted().fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, LLA.Space.xs)
          Spacer(minLength: LLA.Space.s)
          Button(selection.wrappedValue == nil ? "Choose…" : "Change…") { showing.wrappedValue = true }
            .buttonStyle(.llaOutline)
            .accessibilityLabel("Choose \(label) folder")
            .fileImporter(isPresented: showing, allowedContentTypes: [.folder]) {
              if case .success(let url) = $0 { selection.wrappedValue = url }
            }
        }
      }
    }
  }

  struct DeploymentPackedView: View {
    let package: DeploymentPacked
    let chooseAgain: () -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.m) {
        HStack {
          Text("\(package.inspection.fileCount) files packed locally").font(LLAFont.bodyStrong)
          Spacer()
          Button("Pack another…", action: chooseAgain).buttonStyle(.llaLink)
        }
        if let profile = package.profile {
          Text("\(profile.title) is ready for review. Hosted status is unverified.").llaSmallMuted()
        } else {
          Text(
            "Local package only. Check the v2 deployment requirements for routes, authentication and dependencies."
          )
          .llaSmallMuted()
        }
        LLAFormGroup {
          row("Package folder", package.stage)
          row("JSON report", package.report)
        }
        if package.profile != nil && !package.graphs.isEmpty {
          DeploymentGraphList(graphs: package.graphs)
        }
        DisclosureGroup("Package details and included files") {
          LLAFormGroup {
            if package.profile == nil || package.graphs.isEmpty {
              row("Graphs", package.inspection.graphs.joined(separator: "\n"))
            }
            row("Stage", package.inspection.stageSha256)
            row("Source", package.inspection.treeSha256)
            row("Recipe", package.inspection.recipeSha256)
          }
          LazyVStack(alignment: .leading, spacing: LLA.Space.xs) {
            ForEach(package.files, id: \.self) { file in
              Text(verbatim: file).font(LLAFont.codeSmall).textSelection(.enabled)
            }
          }
        }.font(LLAFont.smallStrong)
      }
    }

    private func row(_ label: String, _ value: String) -> some View {
      LLAFormRow(label: label) {
        Text(verbatim: value).font(LLAFont.codeSmall).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.vertical, LLA.Space.s)
      }
    }
  }
#endif
