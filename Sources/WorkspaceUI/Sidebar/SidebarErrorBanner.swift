import SwiftUI

extension WorkspaceModel {
  /// Whether the detail column is already showing `lastError`: an open, loaded thread shows it in the
  /// composer (or in place of the transcript). No thread, or one still loading, prints nothing.
  var detailShowsError: Bool {
    guard let id = selectedThreadId, threads.contains(where: { $0.id == id }) else { return false }
    return !detailLoading && cardSaysError
  }

  /// The Mac's card says one thing at a time, so a standing problem or a request can keep an error out of it.
  private var cardSaysError: Bool {
    #if os(macOS)
      guard drawsThreadCard, let detail, detail.thread.id == selectedThreadId else { return true }
      let card = WorkCard.of(detail, asking: asking(in: detail.thread))
      return CardProblem.isErrorSaid(
        card?.problem, isAsked: card?.asked?.isBlocking == true, in: detail, facts: cardFacts(detail.thread))
    #else
      return true
    #endif
  }

  /// The open thread's card has no room for the last error. While the list is hidden the thread's column says it.
  var openThreadLeavesErrorOut: Bool {
    guard let id = selectedThreadId, detail?.thread.id == id, !detailLoading else { return false }
    return sidebarError() != nil
  }

  /// The failure the list prints where the action happened: an environment or thread action failed and
  /// nothing else on screen says so. `detailVisible` is false where the detail is not on screen (the
  /// iPhone's single column). A sheet prints its own copy of the error, and the banner is hidden
  /// behind it, so the sheets are unaffected.
  func sidebarError(detailVisible: Bool = true) -> String? {
    guard let error = lastError else { return nil }
    return detailVisible && detailShowsError ? nil : (remediation?.message ?? error)
  }
}

/// A dismissible error line at the top of the thread list, in the style of the composer's banner.
struct SidebarErrorBanner: View {
  @Bindable var model: WorkspaceModel
  var detailVisible = true

  var body: some View {
    if let message = model.sidebarError(detailVisible: detailVisible) {
      LLACard(fill: .surface, padding: LLA.Space.m) {
        HStack(alignment: .top, spacing: LLA.Space.s) {
          Text(message).font(LLAFont.small).foregroundStyle(LLA.Color.danger)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
          Button("Dismiss") { model.lastError = nil }.buttonStyle(.llaLink).font(LLAFont.small)
        }
      }
      .padding(.vertical, LLA.Space.xs)
      .accessibilityIdentifier("sidebar-error")
    }
  }
}
