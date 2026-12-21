import SwiftUI

/// The pieces the status marks, step marks and step glyphs are drawn from, each in a 12 by 12 box.
///
/// A drawing is one `Path` of filled outlines, filled with the non-zero rule (and, in a disc, cut out
/// of it by subtraction). Pieces that overlap must wind the same way or be unioned: a bare `addPath` of
/// a shape (an ellipse, a rectangle) winds its own way, and where it meets a stroked outline the two
/// cancel to a hole. So every piece here is a stroked outline, including `dot`, a zero-length
/// round-capped stroke, and they all wind alike.
enum MarkPath {
  /// A round-capped, round-joined stroke of `path`, as a filled outline.
  static func stroked(_ path: Path, _ width: CGFloat) -> Path {
    path.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
  }

  /// A dot as a stroked outline, so it winds like the lines it meets.
  static func dot(at center: CGPoint, radius: CGFloat) -> Path {
    var point = Path()
    point.move(to: center)
    point.addLine(to: center)
    return stroked(point, radius * 2)
  }

  /// The open line (or closed shape) through `points`.
  static func poly(_ points: [(CGFloat, CGFloat)], closed: Bool = false) -> Path {
    var path = Path()
    for (index, point) in points.enumerated() {
      let at = CGPoint(x: point.0, y: point.1)
      if index == 0 { path.move(to: at) } else { path.addLine(to: at) }
    }
    if closed { path.closeSubpath() }
    return path
  }

  /// A straight line from `a` to `b`.
  static func line(from a: (CGFloat, CGFloat), to b: (CGFloat, CGFloat)) -> Path {
    poly([a, b])
  }

  /// `path`, drawn in the 12 by 12 box, scaled and moved to `rect`.
  static func scaled(_ path: Path, to rect: CGRect) -> Path {
    let scale = rect.width / 12
    return path.applying(
      CGAffineTransform(scaleX: scale, y: scale).concatenating(
        CGAffineTransform(translationX: rect.minX, y: rect.minY)))
  }
}

/// A bare ring of the family: `diameter` across, with the family's line scaled to the box. It is the
/// working mark's track without its arc (a pending Stop) and the idle connection's ghost ring.
struct MarkRing: View {
  /// The side of the box the ring is drawn in; 12 is the family's own size.
  let box: CGFloat
  /// The line in the family's own 12 pt units (`MarkMetrics.ringLine` or `.workingLine`).
  let line: CGFloat
  let color: Color

  var body: some View {
    let scale = box / 12
    Circle()
      .strokeBorder(color, lineWidth: line * scale)
      .frame(width: MarkMetrics.current.disc * scale, height: MarkMetrics.current.disc * scale)
      .frame(width: box, height: box)
  }
}
