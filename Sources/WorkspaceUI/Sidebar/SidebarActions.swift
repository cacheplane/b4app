#if os(macOS)
  import SwiftUI

  /// The two buttons over the Mac sidebar's tiles, in the tiles' fill and corners: New thread, as wide as
  /// the column leaves it, and view options, a square. What they say and when they are on is
  /// `TopBarButton`'s.
  struct SidebarActions: View {
    @Bindable var model: WorkspaceModel
    @Environment(\.sidebarMetrics) private var metrics

    init(model: WorkspaceModel) { self.model = model }

    static func shape(_ metrics: SidebarMetrics) -> RoundedRectangle {
      RoundedRectangle(cornerRadius: metrics.tileRadius, style: .continuous)
    }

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
        HStack(spacing: metrics.markGap) {
          Image(systemName: button.systemImage)
          Text(button.title)
          Spacer(minLength: 0)
          // Named here only: the File menu's command is what answers it.
          Text(CommandCatalog.definition(.newThread).shortcutLabel ?? "")
            .font(LLAFont.mono(metrics.timeSize))
            .foregroundStyle(LLA.Color.muted)
        }
        .font(LLAFont.sans(metrics.titleSize, weight: .medium))
        .foregroundStyle(LLA.Color.ink)
        .lineLimit(1)
        .padding(.horizontal, metrics.tilePadding.leading)
        .frame(maxWidth: .infinity)
        .frame(height: metrics.actionHeight)
        .background(LLA.Color.surfaceRaised, in: Self.shape(metrics))
        .opacity(enabled ? 1 : 0.45)
        .contentShape(Self.shape(metrics))
      }
      .buttonStyle(.borderless)
      .disabled(!enabled)
      .help(button.help(entryReason: reason))
      .accessibilityLabel(button.accessibilityLabel)
      .accessibilityIdentifier(button.identifier)
    }
  }
#endif
