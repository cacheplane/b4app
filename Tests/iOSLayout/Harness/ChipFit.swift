import SwiftUI
import WorkspaceProtocol

@testable import WorkspaceUI

/// The "chip-fit" screen: whether a full line of a command, as many characters as the list gives a chip
/// (`SidebarMetrics.chipColumns`), is drawn whole in its card at every text size and list width. The width
/// the line's ink takes in the card is measured against the same line with nothing to hold it in: a line
/// that is cut ends in an ellipsis, short of its last character.
struct ChipFit: View {
  static let widths: [CGFloat] = [240, 320, 375, 390, 430]
  let thread: ConversationThread
  let model: WorkspaceModel
  /// What was found: "60 of 60 fit", or the cases that do not.
  @State private var result = ""

  var body: some View {
    LLA.Color.surface.ignoresSafeArea()
      .accessibilityElement()
      .accessibilityIdentifier("fixture.chip-fit")
      .accessibilityLabel("Chip fit")
      .accessibilityValue(result)
      .task { result = measure() }
  }

  private func measure() -> String {
    var cut: [String] = []
    for size in DynamicTypeSize.allCases {
      for width in Self.widths {
        let line = drawnCard(size, width)
        if abs(line.inCard - line.alone) > 1 { cut.append("\(size) at \(width): \(line)") }
      }
    }
    // The measure itself: a line four characters too long is cut.
    let long = drawnCard(.large, 240, extra: 4)
    if long.alone - long.inCard < 8 { cut.append("a longer line is not cut: \(long)") }
    let count = DynamicTypeSize.allCases.count * Self.widths.count
    return cut.isEmpty ? "\(count) of \(count) fit" : cut.joined(separator: "\n")
  }

  private struct Line {
    var columns: Int
    var inCard: CGFloat
    var alone: CGFloat
  }

  /// The ink of a line of the most columns, and `extra` more, in its card and by itself.
  private func drawnCard(_ size: DynamicTypeSize, _ width: CGFloat, extra: Int = 0) -> Line {
    let metrics = SidebarMetrics.phone
    var columns = 0
    var scale: CGFloat = 1
    let card = image(
      FullLine(model: model, thread: thread, width: width, extra: extra) {
        columns = $0
        scale = $1
      }, size)
    let words = String(repeating: "W", count: columns + extra)
    let alone = image(SidebarCard.chip(words, lines: [words]).fixedSize(), size)
    // The chip is the card's last part, over the space for the buttons it does not have.
    let line = metrics.chipLine * scale
    return Line(
      columns: columns,
      inCard: inkWidth(
        card, bottom: metrics.cardPadding + metrics.buttonsSpacing + metrics.chipPadding.height, height: line),
      alone: inkWidth(alone, bottom: metrics.chipPadding.height, height: line))
  }

  private func image<V: View>(_ view: V, _ size: DynamicTypeSize) -> CGImage? {
    let renderer = ImageRenderer(
      content: view.background(LLA.Color.surface).environment(\.dynamicTypeSize, size)
        // A card shows its alerts through the list's.
        .environment(ThreadAlerts())
        .environment(\.colorScheme, .light))
    renderer.scale = 3
    return renderer.cgImage
  }

  /// From the first dark pixel to the last, in points, in the `height` that ends `bottom` over the
  /// picture's own bottom.
  private func inkWidth(_ image: CGImage?, bottom: CGFloat, height: CGFloat) -> CGFloat {
    guard let image else { return -1 }
    var pixels = [UInt8](repeating: 0, count: image.width * image.height)
    let context = CGContext(
      data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGImageAlphaInfo.none.rawValue)
    context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let last = image.height - Int(bottom * 3)
    var ink: ClosedRange<Int>?
    for y in max(last - Int(height * 3), 0)..<max(last, 0) {
      for x in 0..<image.width where pixels[y * image.width + x] < 128 {
        ink = min(ink?.lowerBound ?? x, x)...max(ink?.upperBound ?? x, x)
      }
    }
    return ink.map { CGFloat($0.count) / 3 } ?? 0
  }
}

/// A card whose command is one line of the most columns a list this wide gives it, by the text size it is
/// drawn at.
private struct FullLine: View {
  let model: WorkspaceModel
  let thread: ConversationThread
  let width: CGFloat
  let extra: Int
  let note: (Int, CGFloat) -> Void
  @BodyScale() private var scale: CGFloat

  var body: some View {
    let columns = SidebarMetrics.phone.chipColumns(rowWidth: width, scale: scale)
    let _ = note(columns, scale)
    SidebarCard(
      model: model, thread: thread, project: nil,
      content: CardContent(
        ask: "Run it?", chip: String(repeating: "W", count: columns + extra), columns: columns + extra,
        buttons: []),
      edge: .rest
    )
    .frame(width: width)
  }
}
