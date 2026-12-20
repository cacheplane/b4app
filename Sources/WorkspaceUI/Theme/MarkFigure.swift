import SwiftUI

/// The figures the status marks carry, each drawn in a 12 by 12 box.
enum MarkFigure: CaseIterable, Sendable {
  case pause, question, bang, check

  /// The figure as one filled outline. `rect` is the 12 by 12 box scaled to any size; `line` is the
  /// figure's line weight in the box's own units (before any disc scaling).
  func path(in rect: CGRect, line: CGFloat) -> Path {
    var path = Path()
    switch self {
    case .pause:
      // A bar is a 1.2-wide round-capped line from y 4.6 to 7.4, so 4.0 tall with a 0.6 radius. It is
      // built as an outline, not `addRoundedRect`, whose stored shape answers `contains` wrongly
      // for two bars in one path.
      for x in [4.75, 7.25] {
        var bar = Path()
        bar.move(to: CGPoint(x: x, y: 4.6))
        bar.addLine(to: CGPoint(x: x, y: 7.4))
        path.addPath(Self.stroked(bar, 1.2))
      }
    case .question:
      var hook = Path()
      hook.addArc(
        center: CGPoint(x: 6.05, y: 4.8), radius: 1.45,
        startAngle: .degrees(180), endAngle: endAngle, clockwise: false)
      hook.addCurve(
        to: CGPoint(x: 6.0, y: 7.25), control1: CGPoint(x: 6.38, y: 6.34),
        control2: CGPoint(x: 6.0, y: 6.66))
      path.addPath(Self.stroked(hook, line))
      path.addPath(Self.dot(at: CGPoint(x: 6, y: 8.8), radius: 0.56 * line))
    case .bang:
      var stem = Path()
      stem.move(to: CGPoint(x: 6, y: 3.4))
      stem.addLine(to: CGPoint(x: 6, y: 6.6))
      let width = line + 0.2
      path.addPath(Self.stroked(stem, width))
      path.addPath(Self.dot(at: CGPoint(x: 6, y: 8.6), radius: 0.6 * width))
    case .check:
      var tick = Path()
      tick.move(to: CGPoint(x: 3.85, y: 6.15))
      tick.addLine(to: CGPoint(x: 5.35, y: 7.65))
      tick.addLine(to: CGPoint(x: 8.2, y: 4.5))
      path.addPath(Self.stroked(tick, line + 0.1))
    }
    let scale = rect.width / 12
    return path.applying(
      CGAffineTransform(scaleX: scale, y: scale).concatenating(
        CGAffineTransform(translationX: rect.minX, y: rect.minY)))
  }

  /// The angle (y down) of the point (6.9, 5.98) on the question mark's arc.
  private var endAngle: Angle {
    .radians(atan2(5.98 - 4.8, 6.9 - 6.05))
  }

  private static func stroked(_ path: Path, _ width: CGFloat) -> Path {
    path.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
  }

  private static func dot(at center: CGPoint, radius: CGFloat) -> Path {
    Path(
      ellipseIn: CGRect(
        x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
  }
}
