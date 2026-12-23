import SwiftUI

/// A card's buttons across the width it is given: side by side in equal shares, `gap` apart, or one under
/// another, each on the whole line, where a label would be cut in its share or `stacked` asks for it.
struct CardButtonRow: Layout {
  var gap: CGFloat
  /// Whether a button takes the whole of its share or its line, rather than no more than its own width.
  var fills: Bool
  /// Stacked whatever the width: at the accessibility text sizes.
  var stacked: Bool

  /// Whether buttons of these ideal widths stack in `width`: one is wider than an equal share.
  static func stacks(_ ideals: [CGFloat], width: CGFloat, gap: CGFloat) -> Bool {
    let share = share(of: width, among: ideals.count, gap: gap)
    return ideals.contains { $0 > share }
  }

  private static func share(of width: CGFloat, among count: Int, gap: CGFloat) -> CGFloat {
    (width - gap * CGFloat(count - 1)) / CGFloat(max(count, 1))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let frames = frames(of: subviews, width: proposal.width)
    let own = frames.map(\.maxX).max() ?? 0
    return CGSize(
      width: fills ? proposal.width ?? own : own, height: frames.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for (subview, frame) in zip(subviews, frames(of: subviews, width: bounds.width)) {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }

  /// Each button's place in `width`, or with none given in as much as every label needs side by side.
  private func frames(of subviews: Subviews, width: CGFloat?) -> [CGRect] {
    let ideals = subviews.map { $0.sizeThatFits(.unspecified).width }
    let count = CGFloat(ideals.count)
    let width = width ?? (ideals.max() ?? 0) * count + gap * max(count - 1, 0)
    let stacks = stacked || Self.stacks(ideals, width: width, gap: gap)
    let share = stacks ? width : Self.share(of: width, among: ideals.count, gap: gap)
    var origin = CGPoint.zero
    return zip(subviews, ideals).map { subview, ideal in
      let wide = fills ? share : min(ideal, share)
      let tall = subview.sizeThatFits(ProposedViewSize(width: wide, height: nil)).height
      defer {
        if stacks { origin.y += tall + gap } else { origin.x += wide + gap }
      }
      return CGRect(origin: origin, size: CGSize(width: wide, height: tall))
    }
  }
}
