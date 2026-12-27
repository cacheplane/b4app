import SwiftUI
import WorkspaceProtocol

/// One explanation followed by an aligned action row. Native diagnostics stay available without
/// competing with the recovery instructions for space.
struct ThreadErrorNotice: View {
  let error: String
  let failure: WorkspaceError?
  let remedy: Remediation?
  let perform: (Remediation.Action) -> Void
  let dismiss: () -> Void
  /// The details have just opened: in a small room they may be out of sight.
  var detailsOpened: () -> Void = {}
  @State var detailsExpanded = false
  /// The whole notice, and its Details row, to scroll to.
  static let id = "recovery-notice"
  static let detailsID = "recovery-details"

  #if os(iOS)
    /// The notice is in a scroll view, which asks for ideal heights: the one the open details take in a room
    /// that has it.
    private static let diagnosticsIdealHeight: CGFloat? = LLA.Metrics.diagnosticsMaxHeight
  #else
    private static let diagnosticsIdealHeight: CGFloat? = nil
  #endif

  private var message: String { remedy?.message ?? failure?.message ?? error }

  var body: some View {
    LLACard(fill: .surface, padding: LLA.Space.m) {
      VStack(alignment: .leading, spacing: LLA.Space.m) {
        Text(message)
          .font(LLAFont.small)
          .foregroundStyle(LLA.Color.danger)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          // Reserve the instructions' wrapped height before flexible diagnostics take space.
          .layoutPriority(1)
          .accessibilityIdentifier("recovery-message")
        if let failure {
          DisclosureGroup(isExpanded: $detailsExpanded) {
            // A split view also measures us at zero width. Keep wrapped, selectable diagnostics
            // inside a bounded scroll region so expansion cannot become the window's minimum size.
            ScrollView {
              VStack(alignment: .leading, spacing: LLA.Space.xs) {
                Text(failure.code.rawValue).llaCodeMuted()
                if let native = failure.details?["nativeMessage"]?.stringValue
                  ?? failure.details?["cause"]?["nativeMessage"]?.stringValue
                {
                  Text(native).llaSmallMuted()
                } else if failure.message != message {
                  Text(failure.message).llaSmallMuted()
                }
              }
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(
              minHeight: LLA.Metrics.control, idealHeight: Self.diagnosticsIdealHeight,
              maxHeight: LLA.Metrics.diagnosticsMaxHeight)
          } label: {
            #if os(iOS)
              // Up to the words above and the buttons below: 44 pt to touch, and the row no taller.
              Text("Details").contentShape(Rectangle().inset(by: -LLA.Space.m))
            #else
              Text("Details")
            #endif
          }
          .font(LLAFont.small)
          .foregroundStyle(LLA.Color.muted)
          .accessibilityIdentifier("recovery-details")
          .id(Self.detailsID)
          .onChange(of: detailsExpanded) { if detailsExpanded { detailsOpened() } }
        }
        RecoveryNoticeActions {
          if let remedy, let title = remedy.actionTitle, remedy.action != .none {
            Button(title) { perform(remedy.action) }
              .buttonStyle(.llaSecondary)
              .accessibilityIdentifier("remediation")
          }
          Button("Dismiss", action: dismiss).buttonStyle(.llaSecondary)
            .accessibilityIdentifier("recovery-dismiss")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("error-banner")
  }
}

/// Keep controls on one row when they fit, and stack them at narrow widths or large text sizes.
struct RecoveryNoticeActions<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: LLA.Space.s) { content() }.fixedSize(horizontal: true, vertical: false)
      VStack(alignment: .leading, spacing: LLA.Space.s) { content() }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
