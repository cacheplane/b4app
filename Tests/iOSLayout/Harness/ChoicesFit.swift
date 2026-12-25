import SwiftUI
import WorkspaceProtocol

@testable import WorkspaceUI

/// The "choices-fit" screen: the iPhone's row of choices (`ComposerChoicesRow`) at every standard text size,
/// on a 375 pt phone and a 402 pt one, with the longest names each provider has. Under each row stand its
/// model and its permission with nothing to hold them in, so a test can tell from the widths which were cut.
struct ChoicesFit: View {
  static let widths: [CGFloat] = [375, 402]
  let model: WorkspaceModel
  @State private var drafts: [(name: String, draft: NewThreadDraft)] = []

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: LLA.Space.xl) {
        ForEach(drafts, id: \.name) { name, draft in
          ForEach(DynamicTypeSize.allCases.filter { !$0.isAccessibilitySize }, id: \.self) { size in
            ForEach(Self.widths, id: \.self) { width in
              row(draft, width)
                .dynamicTypeSize(size)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("fit \(name) \(size) \(Int(width))")
            }
          }
        }
      }
    }
    .background(LLA.Color.bg)
    .task {
      _ = await model.settledLink()
      drafts = [
        ("defaults", draft("conn-2", nil, nil)),
        ("claude", draft("conn-2", nil, "bypassPermissions")),
        ("codex", draft("conn-1", "gpt-6.3-astra", "full-access")),
      ]
    }
  }

  private func draft(_ connection: String, _ chosen: String?, _ permission: String?) -> NewThreadDraft {
    let draft = NewThreadDraft(model: model, environmentId: "project-1")
    draft.selectRuntime(connectionId: connection, model: chosen)
    draft.selectPermission(permission)
    return draft
  }

  private func row(_ draft: NewThreadDraft, _ width: CGFloat) -> some View {
    let choices = ComposerChoices.of(.draft(draft), in: model)
    return VStack(alignment: .leading, spacing: 0) {
      ComposerChoicesRow(model: model, .draft(draft), style: .phone)
        .frame(width: width - 2 * LLA.Metrics.margin)
      alone(choices.providerKind.map(ChoiceLabel.Icon.mark), choices.model?.short ?? "", "alone-runtime")
      alone(.shield, choices.permission?.text ?? "", "alone-permission")
    }
  }

  private func alone(_ icon: ChoiceLabel.Icon?, _ text: String, _ id: String) -> some View {
    ChoiceLabel(icon: icon, text: text, opens: true, style: .phone)
      .fixedSize()
      .accessibilityLabel(text)
      .accessibilityIdentifier(id)
  }
}
