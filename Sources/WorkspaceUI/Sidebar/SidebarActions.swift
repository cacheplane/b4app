#if os(macOS)
  import SwiftUI

  /// The two buttons over the Mac sidebar's tiles, in the tiles' fill and corners: New thread, as wide as
  /// the column leaves it, and view options, a square. What they say and when they are on is
  /// `TopBarButton`'s. Both answer the pointer and a press as a tile does (`TileFill`).
  struct SidebarActions: View {
    @Bindable var model: WorkspaceModel
    @Environment(\.sidebarMetrics) private var metrics
    /// The pointer is over New thread, and New thread is held.
    @State private var hovering = false
    @State private var pressed = false

    init(model: WorkspaceModel) { self.model = model }

    var body: some View {
      HStack(spacing: metrics.tilesSpacing) {
        newThread
        MoreMenu(model: model)
      }
      .padding(.horizontal, metrics.tilesSide)
    }

    private var newThread: some View {
      let button = TopBarButton.newThread
      let reason = model.newThreadEntryReason
      let enabled = button.isEnabled(entryReason: reason)
      return Button {
        Task { await model.openNewThread() }
      } label: {
        HStack(spacing: metrics.actionMarkGap) {
          // As wide as its drawing: in the lead column it would start right of the tiles' marks (D-365).
          Image(systemName: button.systemImage.symbol)
          Text(button.title)
          Spacer(minLength: 0)
          // Named here only: the File menu's command is what answers it.
          Text(CommandCatalog.definition(.newThread).shortcutLabel ?? "")
            .font(LLAFont.mono(metrics.actionShortcutSize))
            .foregroundStyle(LLA.Color.muted)
        }
        .font(LLAFont.sans(metrics.actionSize, weight: .medium))
        .foregroundStyle(LLA.Color.ink)
        .lineLimit(1)
        .padding(.horizontal, metrics.actionPadding)
        .frame(maxWidth: .infinity)
        .frame(height: metrics.actionHeight)
        // The words fade and the box does not, so it stays the tiles'.
        .opacity(enabled ? 1 : 0.45)
        .background { TileFill(hovering: hovering && enabled) }
        .opacity(pressed ? TileFill.pressedOpacity : 1)
        .contentShape(TileFill.shape(metrics))
      }
      .buttonStyle(.borderless)
      .watchesPress($pressed)
      .onHover { hovering = $0 }
      .disabled(!enabled)
      .help(button.help(entryReason: reason))
      .accessibilityLabel(button.accessibilityLabel)
      .accessibilityIdentifier(button.identifier)
    }
  }
#endif
