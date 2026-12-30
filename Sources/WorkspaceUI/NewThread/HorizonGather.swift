import CoreGraphics

/// The line of a new thread's light on its way from the horizon to its place under the field, where it lies along the
/// field's lower edge and up its round ends. Each point of the line goes straight from the one to the other.
struct HorizonGather: Equatable {
  /// The line, from left to right, in the page's space.
  var points: [CGPoint]
  /// Where it is brightest, as a share of the line: the sun's place on the horizon, the middle under the field.
  var spot: Double
  /// How much of the horizon's shade under it is left.
  var shade: Double
  /// How far it has come, and how strongly it is drawn.
  var gathered: Double
  var strength = 1.0

  var middle: CGPoint { points[points.count / 2] }
  var width: CGFloat { (points.last?.x ?? 0) - (points.first?.x ?? 0) }
  /// How far its ends are under its middle.
  var fall: CGFloat { (points.first?.y ?? 0) - middle.y }

  private static let steps = 90
  /// The field's round ends.
  private static let corner: CGFloat = 22

  /// `progress` is 0 at the horizon, whose top is `top`, and 1 under the `field`. With no horizon (no room for one) the
  /// light only comes and goes where it gathers. Nil where there is nothing to draw.
  static func at(
    _ progress: Double, top: CGFloat?, page: CGSize, field: CGRect?, spot: Double
  ) -> HorizonGather? {
    guard progress > 0 || top != nil else { return nil }
    guard let field, !field.isEmpty else {
      return progress == 0 ? horizon(top, page, spot) : nil
    }
    let end = (0...steps).map { under(field, at: CGFloat($0) / CGFloat(steps)) }
    guard let start = horizon(top, page, spot) else {
      return HorizonGather(points: end, spot: 0.5, shade: 0, gathered: 1, strength: progress)
    }
    let share = CGFloat(progress)
    return HorizonGather(
      points: zip(start.points, end).map {
        CGPoint(x: $0.x + ($1.x - $0.x) * share, y: $0.y + ($1.y - $0.y) * share)
      },
      spot: spot + (0.5 - spot) * progress, shade: max(1 - 4 * progress, 0), gathered: progress)
  }

  private static func horizon(_ top: CGFloat?, _ page: CGSize, _ spot: Double) -> HorizonGather? {
    guard let top else { return nil }
    let points = (0...steps).map { step in
      let share = CGFloat(step) / CGFloat(steps)
      return CGPoint(
        x: share * page.width, y: top + NewThreadHorizon.drop(at: Double(share)) * page.width)
    }
    return HorizonGather(points: points, spot: spot, shade: 1, gathered: 0)
  }

  /// The point at `share` of the way along the field's lower edge, its two lower corners included.
  private static func under(_ field: CGRect, at share: CGFloat) -> CGPoint {
    let round = min(corner, field.height / 2, field.width / 2)
    let arc = .pi / 2 * round
    let flat = field.width - 2 * round
    let along = share * (flat + 2 * arc)
    let floor = field.maxY - round
    if along < arc {
      let angle = along / round
      return CGPoint(x: field.minX + round - round * cos(angle), y: floor + round * sin(angle))
    }
    if along <= arc + flat { return CGPoint(x: field.minX + round + along - arc, y: field.maxY) }
    let angle = (along - arc - flat) / round
    return CGPoint(x: field.maxX - round + round * sin(angle), y: floor + round * cos(angle))
  }
}

/// The top of the curve, kept while there is none. A light on its way to the field, or under it, still comes from there
/// when a long paste takes the room; and one that comes back has not to come from the page's own top.
struct HeldTop: Equatable {
  struct Place: Equatable {
    var top: CGFloat
    var isDrawn: Bool
  }

  private var last: CGFloat?
  /// There has been none yet.
  var isFirst: Bool { last == nil }

  /// Where the curve is, and whether there is a horizon; nil before there has been one.
  func place(_ top: CGFloat?, isGathered: Bool) -> Place? {
    guard let place = top ?? last else { return nil }
    return Place(top: place, isDrawn: top != nil || isGathered)
  }

  mutating func take(_ top: CGFloat?) { last = top ?? last }
}
