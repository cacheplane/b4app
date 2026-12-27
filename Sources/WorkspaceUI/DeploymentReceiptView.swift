#if os(macOS)
  import SwiftUI
  import WorkspaceProtocol

  struct DeploymentStatusLabel: View {
    let receipt: DeploymentReceipt

    private var title: String {
      switch receipt.phase {
      case .planned: receipt.configured ? "Pending approval" : "Keys required"
      case .submitting: "Submitting"
      case .uploading: "Uploading"
      case .deploying: "Deploying"
      case .verifying: "Verifying"
      case .verified: "Verified"
      case .unconfirmed: "Unconfirmed"
      case .failed: "Failed"
      case .removing: "Removing"
      case .removed: "Removed"
      }
    }

    private var color: Color {
      switch receipt.phase {
      case .failed, .unconfirmed: LLA.Color.danger
      case .verified: LLA.Color.accent
      default: LLA.Color.ink
      }
    }

    var body: some View {
      Text(title).font(LLAFont.smallStrong).foregroundStyle(color)
    }
  }

  struct DeploymentReceiptView: View {
    let receipt: DeploymentReceipt
    let requiresNewPlan: Bool

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.l) {
        VStack(alignment: .leading, spacing: LLA.Space.xs) {
          HStack(spacing: LLA.Space.s) {
            DeploymentStatusLabel(receipt: receipt)
            Text(receipt.updatedAt, format: .dateTime.month().day().year().hour().minute().second())
              .llaCaption()
            Spacer(minLength: LLA.Space.s)
            if let console = receipt.consoleURL {
              Link("Open in LangSmith", destination: console)
                .font(LLAFont.smallStrong).tint(LLA.Color.accent)
                .accessibilityHint("Open the workspace’s deployments in your browser.")
            }
          }
          Text(verbatim: receipt.message).llaSmall()
          if receipt.phase == .planned && !receipt.configured {
            DeploymentSetupHelp(workspace: receipt.workspaceID)
          } else if requiresNewPlan {
            Text("The package or workspace keys changed. Review a new plan before deploying.").llaSmallMuted()
          } else if receipt.phase == .unconfirmed {
            Text("Compare any saved IDs with LangSmith. A matching name alone cannot confirm this attempt.")
              .llaSmallMuted()
          } else if receipt.canSubmit {
            Text("Deploy asks the Mac owner to approve this package and its estimated costs.").llaSmallMuted()
          }
        }
        LLAFormGroup {
          if receipt.phase == .planned {
            value("Name", receipt.name)
          }
          value("Workspace", receipt.workspaceID.uuidString, code: true)
          value("Destination", "LangSmith US · Private · Small Serverless")
          value("Estimate", receipt.cost)
          if let id = receipt.deploymentID { value("Deployment", id.uuidString, code: true) }
          if let id = receipt.revisionID { value("Revision", id.uuidString, code: true) }
          if let id = receipt.assistantID { value("Assistant", id.uuidString, code: true) }
          value("Review ID", receipt.id.uuidString, code: true)
        }
        LLAFormGroup {
          value("Graphs", receipt.inspection.graphs.joined(separator: "\n"), code: true)
          value(
            "Test",
            "The test owner asks Hello to greet Ada. A second user and an anonymous caller must be denied access to this thread."
          )
          value("Bindings", receipt.bindings.joined(separator: "\n"), code: true)
          value("Stage SHA-256", receipt.inspection.stageSha256, code: true)
        }
        DisclosureGroup("Included files (\(receipt.files.count))") {
          VStack(alignment: .leading, spacing: LLA.Space.xs) {
            ForEach(receipt.files, id: \.self) { file in Text(verbatim: file) }
          }
          .font(LLAFont.codeSmall).textSelection(.enabled)
          .padding(.top, LLA.Space.s)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        DisclosureGroup("Source and recipe hashes") {
          LLAFormGroup {
            value("Source", receipt.inspection.treeSha256, code: true)
            value("Recipe", receipt.inspection.recipeSha256, code: true)
          }
          .padding(.top, LLA.Space.s)
        }
      }
      .font(LLAFont.smallStrong)
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func value(_ label: String, _ text: String, code: Bool = false) -> some View {
      LLAFormRow(label: label) {
        Text(verbatim: text)
          .font(code ? LLAFont.codeSmall : LLAFont.small)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.vertical, LLA.Space.s)
      }
      .accessibilityElement(children: .combine)
    }
  }
#endif
