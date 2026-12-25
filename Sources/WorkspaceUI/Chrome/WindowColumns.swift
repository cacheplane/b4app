import CoreGraphics
import Foundation

/// The Mac window's three columns at one width: which sides show and how wide each column is. A pure
/// rule, the only place that decides either.
nonisolated struct WindowColumns: Equatable, Sendable {
  enum Side: String, Codable, Sendable { case left, right }

  /// The window's width and what the owner wants of it.
  struct Input: Equatable, Sendable {
    var width: CGFloat
    var wantsLeft = true, wantsRight = false
    var leftWidth = WindowColumns.leftDefault, rightWidth = WindowColumns.rightDefault
    /// Which side shows when both are wanted and do not fit.
    var narrowPick: Side = .left
  }

  /// Nil when the side is not shown.
  var left: CGFloat?
  var right: CGFloat?
  var middle: CGFloat

  static let leftRange: ClosedRange<CGFloat> = 220...400
  static let rightRange: ClosedRange<CGFloat> = 260...420
  static let leftDefault: CGFloat = 240
  static let rightDefault: CGFloat = 300
  static let middleFloor: CGFloat = 480
  static let minimumWindow = CGSize(width: 740, height: 600)

  /// A shown side has its chosen width, clamped to its range, unless the middle would go under
  /// `middleFloor`: then the right gives up width first, and the left after it.
  static func resolve(_ input: Input) -> WindowColumns {
    var left = input.wantsLeft ? clamp(input.leftWidth, .left) : nil
    var right = input.wantsRight ? clamp(input.rightWidth, .right) : nil

    if left != nil, right != nil, !fitsBoth(input.width) {
      if input.narrowPick == .left { right = nil } else { left = nil }
    }
    if input.width < middleFloor + leftRange.lowerBound { left = nil }
    if input.width < middleFloor + rightRange.lowerBound { right = nil }

    var shortfall = max(0, middleFloor + (left ?? 0) + (right ?? 0) - input.width)
    if let chosen = right {
      let taken = min(shortfall, chosen - rightRange.lowerBound)
      right = chosen - taken
      shortfall -= taken
    }
    if let chosen = left {
      left = chosen - min(shortfall, chosen - leftRange.lowerBound)
    }

    let middle = max(0, input.width - (left ?? 0) - (right ?? 0))
    return WindowColumns(left: left, right: right, middle: middle)
  }

  /// A width inside `side`'s range; not a number is the side's default width.
  static func clamp(_ width: CGFloat, _ side: Side) -> CGFloat {
    guard !width.isNaN else { return side == .left ? leftDefault : rightDefault }
    let range = range(side)
    return min(max(width, range.lowerBound), range.upperBound)
  }

  /// The widths a drag of `side` may reach: its range, cut so the middle keeps `middleFloor` beside
  /// the other side as `resolve(input)` draws it now. Nil when `side` is not shown.
  static func dragRange(_ side: Side, in input: Input) -> ClosedRange<CGFloat>? {
    let drawn = resolve(input)
    let (own, other) = side == .left ? (drawn.left, drawn.right) : (drawn.right, drawn.left)
    guard own != nil else { return nil }
    let range = range(side)
    // `resolve` and this reach the same room by different sums, which at fractional widths can
    // differ in the last place: the upper bound never goes under the lower one.
    let room = input.width - middleFloor - (other ?? 0)
    return range.lowerBound...max(range.lowerBound, min(range.upperBound, room))
  }

  /// Whether both sides fit at their least widths beside the middle's.
  static func fitsBoth(_ width: CGFloat) -> Bool {
    width >= middleFloor + leftRange.lowerBound + rightRange.lowerBound
  }

  private static func range(_ side: Side) -> ClosedRange<CGFloat> {
    side == .left ? leftRange : rightRange
  }
}
