import SwiftUI
import WorkspaceProtocol

/// The Mac sidebar's three count tiles, "Need you", "Working" and "Finished", in one row: equal width,
/// 6 pt apart, 12 pt from the sidebar's sides. Each shows its filter's mark and count on one line and
/// its title under it, on a radius-10 `surfaceRaised` fill; a zero count is `subtle`. A tile is a
/// toggle: pressing it filters the list to its threads, pressing it again shows everything, and at
/// most one is on. The pressed tile fills with ink and draws its mark and text in `surface`. Pressing
/// one changes only the list, never the selection.
struct SidebarTiles: View {
  let counts: SidebarLayout.Counts
  @Binding var filter: SidebarFilter?

  init(counts: SidebarLayout.Counts, filter: Binding<SidebarFilter?>) {
    self.counts = counts
    _filter = filter
  }

  static let spacing: CGFloat = 6
  static let inset: CGFloat = 12
  static let radius: CGFloat = 10

  /// The filter after `pressed` is pressed: it, or none when it was already on.
  static func next(current: SidebarFilter?, pressed: SidebarFilter) -> SidebarFilter? {
    current == pressed ? nil : pressed
  }

  /// "Need you, 3".
  static func accessibilityLabel(_ filter: SidebarFilter, count: Int) -> String {
    "\(filter.title), \(count)"
  }

  var body: some View {
    HStack(spacing: Self.spacing) {
      ForEach(SidebarFilter.allCases, id: \.self) { tile($0) }
    }
    .padding(.horizontal, Self.inset)
  }

  private func tile(_ tile: SidebarFilter) -> some View {
    let count = counts[tile]
    let on = filter == tile
    return Button {
      filter = Self.next(current: filter, pressed: tile)
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          // The working mark turns only while something works; the approval mark never pulses here.
          ThreadMark(
            state: tile.mark, acknowledged: true, animated: tile != .working || count > 0,
            ink: on ? LLA.Color.surface : LLA.Color.ink)
          Text("\(count)")
            .font(LLAFont.sans(18, weight: .semibold, relativeTo: .title3))
            .monospacedDigit()
            .foregroundStyle(on ? LLA.Color.surface : count == 0 ? LLA.Color.subtle : LLA.Color.ink)
            .lineLimit(1)
        }
        Text(tile.title)
          .font(LLAFont.sans(10.5, relativeTo: .caption2))
          .foregroundStyle(on ? LLA.Color.surface : LLA.Color.muted)
          .lineLimit(1)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
          .fill(on ? LLA.Color.ink : LLA.Color.surfaceRaised)
      )
      .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Self.accessibilityLabel(tile, count: count))
    .accessibilityHint("Shows only these threads")
    .accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
    .accessibilityIdentifier("sidebar-tile-\(tile.rawValue)")
  }
}
