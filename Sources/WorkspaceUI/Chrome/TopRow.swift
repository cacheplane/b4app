import CoreGraphics

/// The numbers of the Mac window's top row: what each of the middle row's button groups takes and how
/// wide that leaves the centred search.
nonisolated enum TopRow {
  static let height: CGFloat = 52
  /// The padding at a row's ends.
  static let edge: CGFloat = 12
  /// Between buttons (`LLA.Space.xs`).
  static let gap: CGFloat = 4
  /// From the window's edge to past the traffic lights (they end at 79 pt).
  static let lights: CGFloat = 88
  /// The palette's width (`MacPalette.width`).
  static let searchMax: CGFloat = 600

  private static let button: CGFloat = 28
  /// What a group with no button takes: nothing but padding.
  private static let padding: CGFloat = 16

  /// The leading group: padding while the left side shows; else the lights (not in full screen), the
  /// left toggle and New thread.
  static func leading(leftShown: Bool, fullScreen: Bool) -> CGFloat {
    if leftShown { return padding }
    return (fullScreen ? edge : lights) + button + gap + button + edge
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
