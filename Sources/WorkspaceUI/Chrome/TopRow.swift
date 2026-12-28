import CoreGraphics

/// The numbers of the Mac window's top row: what each of the middle row's button groups takes and how
/// wide that leaves the centred search.
nonisolated enum TopRow {
  static let height: CGFloat = 52
  /// The padding at a row's ends: the sides' margin.
  static let edge = LLA.Metrics.sideMargin
  /// Between buttons (`LLA.Space.xs`).
  static let gap: CGFloat = 4
  /// From the window's edge to past the traffic lights (they end at 79 pt).
  static let lights: CGFloat = 88
  /// The search at its widest: the transcript's words, which are its column less its margins. The palette
  /// that opens over it is this wide too (`MacPalette.width`).
  static let searchMax = LLA.Metrics.column - 2 * padding

  /// A button's square target.
  static let button: CGFloat = 28
  /// How wide a side's toggle draws its glyph, centred in its square.
  private static let toggleGlyph: CGFloat = 16
  /// From a row's end to a toggle's square, which puts its glyph on the margin (`edge`).
  static let toggleInset = edge - (button - toggleGlyph) / 2
  /// What a group with no button takes: the transcript's margin, so the search's edges are its edges.
  private static let padding = LLA.Metrics.margin

  /// The leading group: padding while the left side shows; else the lights (not in full screen) and the
  /// left toggle, `toggle` wide (28 at least): its count of waiting threads widens it.
  static func leading(leftShown: Bool, fullScreen: Bool, toggle: CGFloat = button) -> CGFloat {
    if leftShown { return padding }
    return (fullScreen ? edge : lights) + max(button, toggle) + edge
  }

  /// The trailing group: padding while the right side shows; else the right toggle, `toggle` wide (28
  /// at least).
  static func trailing(rightShown: Bool, toggle: CGFloat) -> CGFloat {
    if rightShown { return padding }
    return edge + max(button, toggle) + edge
  }

  /// The search is centred, so it keeps the wider group's room on both sides.
  static func searchWidth(middle: CGFloat, leading: CGFloat, trailing: CGFloat) -> CGFloat {
    max(0, min(searchMax, middle - 2 * max(leading, trailing)))
  }
}
