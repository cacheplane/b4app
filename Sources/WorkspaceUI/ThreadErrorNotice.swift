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
  @State var detailsExpanded = false
  /// In a room too small for it the notice is as tall as the room, and all of it scrolls there, so the message
  /// field under it stays over the keyboard. The bar that holds both on the iPhone and the iPad offers it that
  /// room. The Mac's smallest window holds the notice.
  var givesWay = Self.givesWayHere

  #if os(iOS)
    private static let givesWayHere = true
  #else
    private static let givesWayHere = false
  #endif

  private var message: String { remedy?.message ?? failure?.message ?? error }

  var body: some View {
    Group {
      if givesWay {
        ViewThatFits(in: .vertical) {
          card
          scrollingCard
        }
      } else {
        card
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("error-banner")
  }

  private var card: some View {
    LLACard(fill: .surface, padding: LLA.Space.m) { parts(scrolling: false) }
  }

  private var scrollingCard: some View {
    LLACard(fill: .surface, padding: 0) {
      ScrollView { parts(scrolling: true).padding(LLA.Space.m) }
        .scrollIndicatorsFlash(onAppear: true)
        .clipShape(RoundedRectangle(cornerRadius: LLA.Radius.card, style: .continuous))
    }
  }

  private func parts(scrolling: Bool) -> some View {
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
          if scrolling {
            diagnostics(failure)
          } else {
            // A split view also measures us at zero width. Keep wrapped, selectable diagnostics
            // inside a bounded scroll region so expansion cannot become the window's minimum size.
            ScrollView { diagnostics(failure) }
              .frame(minHeight: LLA.Metrics.control, maxHeight: LLA.Metrics.diagnosticsMaxHeight)
          }
        } label: {
          Text("Details").frame(minHeight: scrolling ? LLA.Metrics.control : nil)
        }
        .font(LLAFont.small)
        .foregroundStyle(LLA.Color.muted)
        .accessibilityIdentifier("recovery-details")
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

  private func diagnostics(_ failure: WorkspaceError) -> some View {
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
