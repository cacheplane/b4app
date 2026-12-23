import SwiftUI
import WorkspaceProtocol

/// The thread list's three count tiles, "Need you", "Working" and "Finished", in one row of equal
/// widths. Each shows its filter's mark and count on one line (side by side on the Mac, at the line's
/// two ends on the phone) and its title under it, on a `surfaceRaised` fill; a zero count is `subtle`.
/// At accessibility text sizes the tiles stack, each one full-width line: mark, title, count. A tile is
/// a toggle: pressing it filters the list to its threads, pressing it again shows everything, and at
/// most one is on. The pressed tile fills with ink and draws its mark and text in `surface`. Pressing
/// one changes only the list, never the selection. The sizes are the environment's `sidebarMetrics`.
struct SidebarTiles: View {
  let counts: SidebarLayout.Counts
  @Binding var filter: SidebarFilter?
  @Environment(\.sidebarMetrics) private var metrics
  @Environment(\.dynamicTypeSize) private var typeSize
  /// What the text has grown by; 1 on the Mac.
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

  init(counts: SidebarLayout.Counts, filter: Binding<SidebarFilter?>) {
    self.counts = counts
    _filter = filter
  }

  /// The filter after `pressed` is pressed: it, or none when it was already on.
  static func next(current: SidebarFilter?, pressed: SidebarFilter) -> SidebarFilter? {
    current == pressed ? nil : pressed
  }

  /// "Need you, 3".
  static func accessibilityLabel(_ filter: SidebarFilter, count: Int) -> String {
    "\(filter.title), \(count)"
  }

  var body: some View {
    let row =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: metrics.tilesSpacing))
      : AnyLayout(HStackLayout(spacing: metrics.tilesSpacing))
    row {
      ForEach(SidebarFilter.allCases, id: \.self) { tile($0) }
    }
    .padding(.horizontal, metrics.tilesSide)
  }

  private func tile(_ tile: SidebarFilter) -> some View {
    let count = counts[tile]
    let on = filter == tile
    let shape = RoundedRectangle(cornerRadius: metrics.tileRadius, style: .continuous)
    return Button {
      filter = Self.next(current: filter, pressed: tile)
    } label: {
      face(tile, count: count, on: on)
        .padding(metrics.tilePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(on ? LLA.Color.ink : LLA.Color.surfaceRaised))
        .contentShape(shape)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Self.accessibilityLabel(tile, count: count))
    .accessibilityHint("Shows only these threads")
    .accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
    .accessibilityIdentifier("sidebar-tile-\(tile.rawValue)")
  }

  /// What a tile draws inside its padding.
  @ViewBuilder private func face(_ tile: SidebarFilter, count: Int, on: Bool) -> some View {
    // The working mark turns only while something works; the approval mark never pulses here.
    let mark = MarkSlot {
      ThreadMark(
        state: tile.mark, acknowledged: true, animated: tile != .working || count > 0,
        ink: on ? LLA.Color.surface : LLA.Color.ink)
    }
    let number = Text("\(count)")
      .font(LLAFont.sans(metrics.tileCount, weight: .semibold))
      .monospacedDigit()
      .foregroundStyle(on ? LLA.Color.surface : count == 0 ? LLA.Color.subtle : LLA.Color.ink)
      .lineLimit(1)
      .minimumScaleFactor(metrics.tileCountScale)
    let label = Text(tile.title)
      .font(LLAFont.sans(metrics.tileLabel))
      .foregroundStyle(on ? LLA.Color.surface : LLA.Color.muted)
      .lineLimit(1)
      .minimumScaleFactor(metrics.tileLabelScale)
    if typeSize.isAccessibilitySize {
      HStack(spacing: metrics.markGap) {
        mark
        label
        Spacer(minLength: 0)
        number
      }
    } else {
      VStack(alignment: .leading, spacing: 2) {
        if let line = metrics.tileLine {
          HStack(spacing: 0) {
            mark
            Spacer(minLength: 0)
            // At its own height, which is a little over the line's: only a narrow tile shrinks it.
            number.fixedSize(horizontal: false, vertical: true)
          }
          .frame(height: line * scale)
        } else {
          HStack(spacing: 6) {
            mark
            number
          }
        }
        label
      }
    }
  }
}
