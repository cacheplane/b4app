import SwiftUI
import WorkspaceProtocol

/// The thread list's three count tiles, "Need you", "Working" and "Finished", in one row of equal
/// widths. Each shows its filter's mark and count on one line (side by side on the Mac, at the line's
/// two ends on the phone) and its title under it, on a `surfaceRaised` fill; a zero count is `subtle`.
/// At accessibility text sizes the tiles stack, each one full-width line: mark, title, count. A tile is
/// a toggle: pressing it filters the list to its threads, pressing it again shows everything, and at
/// most one is on. The pressed tile fills with ink and draws its mark and text in `surface`. On the Mac a
/// tile's fill is a step stronger under the pointer (`TileFill`). Pressing one changes only the list, never
/// the selection. The three are one height at every width and text size. The sizes are the environment's
/// `sidebarMetrics`.
struct SidebarTiles: View {
  let counts: SidebarLayout.Counts
  @Binding var filter: SidebarFilter?
  @Environment(\.sidebarMetrics) private var metrics
  @Environment(\.dynamicTypeSize) private var typeSize
  /// What the text has grown by; 1 on the Mac.
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
  /// The tile the pointer is over.
  @State private var hovered: SidebarFilter?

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

  /// What pressing a tile does, which is to show everything again when it is `on`.
  static func accessibilityHint(on: Bool) -> String { on ? "Shows every thread" : "Shows only these threads" }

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
    return Button {
      filter = Self.next(current: filter, pressed: tile)
    } label: {
      face(tile, count: count, on: on)
        .padding(metrics.tilePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { TileFill(on: on, hovering: hovered == tile) }
        .contentShape(TileFill.shape(metrics))
    }
    .buttonStyle(.plain)
    .onHover { inside in
      if inside { hovered = tile } else if hovered == tile { hovered = nil }
    }
    .accessibilityLabel(Self.accessibilityLabel(tile, count: count))
    .accessibilityHint(Self.accessibilityHint(on: on))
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
    let numberFont = LLAFont.sans(metrics.tileCount, weight: .semibold)
    let number = Text("\(count)")
      .font(numberFont)
      .monospacedDigit()
      .foregroundStyle(on ? LLA.Color.surface : count == 0 ? LLA.Color.subtle : LLA.Color.ink)
      .lineLimit(1)
      .minimumScaleFactor(metrics.tileCountScale)
    let labelFont = LLAFont.sans(metrics.tileLabel)
    let label = label(tile, font: labelFont)
      .foregroundStyle(on ? LLA.Color.surface : LLA.Color.muted)
      .lineLimit(1)
    if typeSize.isAccessibilitySize {
      HStack(spacing: metrics.markGap) {
        mark
        fullLine(labelFont) { label }
        Spacer(minLength: 0)
        fullLine(numberFont) { number }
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
        fullLine(labelFont) { label }
      }
    }
  }

  /// A tile's title. Where the metrics give sizes for a narrow tile it is drawn at the first that the widest
  /// of the three titles fits at, so the three, whose tiles are one width, are one size.
  @ViewBuilder private func label(_ tile: SidebarFilter, font: Font) -> some View {
    if metrics.tileLabelNarrow.isEmpty {
      Text(tile.title).font(font).minimumScaleFactor(metrics.tileLabelScale)
    } else {
      ViewThatFits(in: .horizontal) {
        // The narrow sizes are fixed ones: text that follows the text size is drawn at a whole point.
        ForEach([font] + metrics.tileLabelNarrow.map { LLAFont.sans(fixed: $0) }, id: \.self) { font in
          ZStack(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
            ForEach(SidebarFilter.allCases, id: \.self) { Text($0.title).hidden() }
            Text(tile.title)
          }
          .font(font)
        }
      }
    }
  }

  /// `text` on a line as tall as `font`'s at its full size, on the same baseline: words shrunk to fit a
  /// narrow column leave their tile as tall as the others.
  private func fullLine(_ font: Font, @ViewBuilder _ text: () -> some View) -> some View {
    ZStack(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
      Text(" ").font(font).hidden()
      text()
    }
  }
}
