import SwiftUI
import WorkspaceProtocol

/// What a thread row draws inside its fill, from plain values: `full` is the title and the mark over
/// the status and the accessories; `quiet` is the title and the mark on one line (`tiny` on the Mac).
/// It sets no accessibility label: `ThreadRow`'s label on the button covers it.
struct ThreadRowContent: View {
  /// Already "Untitled" when empty.
  var title: String
  /// The real state: the mark, the title's weight, colour and shimmer.
  var state: ThreadState
  var size: ThreadRowSize
  /// Quiet rows only: the Mac's 20 pt row, 11 pt title and 8 pt mark.
  var tiny: Bool
  var status: String
  var accessories: [ThreadAccessory]
  var acknowledged: Bool
  var quietOpacity: Double
  var metrics: ThreadRowMetrics

  @Environment(\.dynamicTypeSize) private var typeSize
  /// The two lines' heights, scaled with the text on the iPhone.
  @ScaledMetric private var titleLine: CGFloat
  @ScaledMetric private var statusLine: CGFloat
  /// The accessories' scale with the text (1 at the default size and on the Mac).
  @ScaledMetric private var scale: CGFloat
  /// Line two's width, measured only while the row has accessories to fit.
  @State private var lineWidth: CGFloat = 0

  init(
    title: String, state: ThreadState, size: ThreadRowSize, tiny: Bool = false, status: String = "",
    accessories: [ThreadAccessory] = [], acknowledged: Bool = false, quietOpacity: Double = 1,
    metrics: ThreadRowMetrics = .current
  ) {
    self.title = title
    self.state = state
    self.size = size
    self.tiny = tiny
    self.status = status
    self.accessories = accessories
    self.acknowledged = acknowledged
    self.quietOpacity = quietOpacity
    self.metrics = metrics
    _titleLine = ScaledMetric(wrappedValue: metrics.titleLine, relativeTo: .body)
    _statusLine = ScaledMetric(wrappedValue: metrics.statusLine, relativeTo: metrics.statusStyle)
    _scale = ScaledMetric(wrappedValue: 1, relativeTo: metrics.accessoryStyle)
  }

  var body: some View {
    switch size {
    case .full: full
    case .quiet: quiet
    }
  }

  // MARK: Full

  private var large: Bool { typeSize.isAccessibilitySize }

  private var kept: [ThreadAccessory] {
    ThreadAccessoryLayout.kept(
      accessories, line: lineWidth, metrics: metrics, scale: scale, reservesStatus: !large)
  }

  private var full: some View {
    let kept = kept
    return VStack(alignment: .leading, spacing: metrics.lineGap) {
      HStack(spacing: metrics.columnGap) {
        titleText.frame(maxWidth: .infinity, alignment: .leading)
        ThreadMark(state: state, acknowledged: acknowledged)
      }
      .lineFrame(titleLine, grows: large)
      HStack(spacing: metrics.columnGap) {
        statusText.frame(maxWidth: .infinity, alignment: .leading)
        if !large && !kept.isEmpty { run(kept) }
      }
      .lineFrame(statusLine, grows: large)
      .modifier(MeasuresWidth(active: !accessories.isEmpty, width: $lineWidth))
      if large && !kept.isEmpty {
        run(kept).lineFrame(statusLine, grows: true)
      }
    }
    .padding(.vertical, metrics.verticalPadding)
    // Exact below the accessibility sizes on the Mac, so every full row is 44 pt; at them the lines
    // wrap and the row grows. The phone's row grows with the scaled lines at any size.
    .frame(
      minHeight: metrics.height,
      maxHeight: Self.exactHeight && !large ? metrics.height : nil)
  }

  private static var exactHeight: Bool {
    #if os(macOS)
      true
    #else
      false
    #endif
  }

  private var statusText: some View {
    Text(status)
      .font(LLAFont.rowStatus)
      .foregroundStyle(LLA.Color.subtle)
      .lineLimit(large ? 2 : 1)
      .truncationMode(.tail)
  }

  /// The kept accessories, lowest priority first, each exactly its computed width.
  private func run(_ items: [ThreadAccessory]) -> some View {
    HStack(spacing: metrics.accessorySpacing * scale) {
      ForEach(items) { item in
        HStack(spacing: metrics.accessoryInnerGap * scale) {
          Image(systemName: item.symbol)
            .font(.system(size: metrics.accessoryGlyph * scale))
            .foregroundStyle(Self.tint(item.tint))
            .frame(width: metrics.accessoryGlyph * scale, height: metrics.accessoryGlyph * scale)
          if !item.text.isEmpty {
            Text(item.text)
              .font(LLAFont.rowAccessory)
              .foregroundStyle(LLA.Color.muted)
              .lineLimit(1)
              .fixedSize()
          }
        }
        .frame(
          width: ThreadAccessoryLayout.width(of: item, metrics: metrics, scale: scale), alignment: .trailing)
      }
    }
    .layoutPriority(1)
  }

  private static func tint(_ tint: ThreadAccessory.Tint) -> Color {
    switch tint {
    case .running: LLA.Color.workingGlyph
    case .danger: LLA.Color.danger
    case .muted: LLA.Color.muted
    }
  }

  // MARK: Quiet

  private var quiet: some View {
    HStack(spacing: metrics.columnGap) {
      titleText.frame(maxWidth: .infinity, alignment: .leading)
      // A tiny row's 8 pt mark is centred in the full mark's 12 pt column, so every mark in the list
      // shares one column.
      ThreadMark(state: state, acknowledged: acknowledged, tiny: tiny)
        .frame(width: tiny ? LLA.Metrics.mark : nil)
    }
    #if os(iOS)
      .padding(.vertical, 6)
    #endif
    .frame(minHeight: tiny ? LLA.Metrics.threadRowTiny : LLA.Metrics.threadRow)
  }

  // MARK: The title

  /// The title, in the state's weight and colour: a working title shimmers, a quiet one is muted and
  /// fades with age. The text itself never blinks.
  private var titleText: some View {
    Text(title)
      .font(titleFont(medium: ThreadRow.titleWeight(for: state) == .medium))
      .lineLimit(large ? 3 : 1)
      .workingShimmer(active: state == .working)
      .foregroundStyle(state == .quiet ? LLA.Color.muted : LLA.Color.ink)
      .opacity(state == .quiet ? quietOpacity : 1)
  }

  private func titleFont(medium: Bool) -> Font {
    if tiny { return medium ? LLAFont.rowTinyMedium : LLAFont.rowTiny }
    return medium ? LLAFont.rowMedium : LLAFont.row
  }
}

extension View {
  /// One line of a full row: exactly `height` high, or at least that high where the text wraps.
  fileprivate func lineFrame(_ height: CGFloat, grows: Bool) -> some View {
    frame(minHeight: height, maxHeight: grows ? nil : height)
  }
}

/// Keeps `width` at the view's width while `active`; inactive, the view holds no measurement.
private struct MeasuresWidth: ViewModifier {
  let active: Bool
  @Binding var width: CGFloat

  func body(content: Content) -> some View {
    if active {
      content.onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        width = $0
      }
    } else {
      content
    }
  }
}
