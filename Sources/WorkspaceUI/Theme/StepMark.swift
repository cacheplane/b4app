import SwiftUI

/// What a step's mark draws, in the 12 pt box: the step marks of a turn's rows and of a plan's steps.
enum StepMarkDrawing: Equatable, Sendable, CaseIterable {
  case check, working, pause, bang, slashedCircle, bar, pendingRing, unknownRing, none

  init(_ mark: DenseTranscript.StepRow.Mark) {
    switch mark {
    case .done: self = .check
    case .running: self = .working
    case .waiting: self = .pause
    case .failed: self = .bang
    case .declined: self = .slashedCircle
    case .unfinished: self = .bar
    case .none: self = .none
    }
  }

  init(_ mark: TaskStepMark) {
    switch mark {
    case .done: self = .check
    case .running: self = .working
    case .pending: self = .pendingRing
    case .unfinished: self = .bar
    case .unknown: self = .unknownRing
    }
  }

  /// The drawing as one filled outline in the 12 by 12 box scaled to `rect`, at step line `line`.
  /// `nil` for `working` (drawn by `ThreadMark`), `unknownRing` (a dashed stroke) and `none`.
  func path(in rect: CGRect, line: CGFloat) -> Path? {
    var path = Path()
    switch self {
    case .working, .unknownRing, .none:
      return nil
    case .check:
      var tick = Path()
      tick.move(to: CGPoint(x: 2.9, y: 6.3))
      tick.addLine(to: CGPoint(x: 5, y: 8.4))
      tick.addLine(to: CGPoint(x: 9.1, y: 3.8))
      path.addPath(Self.stroked(tick, line))
    case .pause:
      // Round-capped lines, not `addRoundedRect`, whose stored shape answers `contains` wrongly for
      // two bars in one path.
      let width = line + 0.15
      for x in [6 - (width / 2 + 0.85), 6 + (width / 2 + 0.85)] {
        path.addPath(Self.stroked(Self.line(from: (x, 3.4 + width / 2), to: (x, 8.6 - width / 2)), width))
      }
    case .bang:
      let width = line + 0.25
      path.addPath(Self.stroked(Self.line(from: (6, 2.5), to: (6, 6.8)), width))
      path.addPath(Self.dot(at: CGPoint(x: 6, y: 9.4), radius: 0.6 * width))
    case .slashedCircle:
      let width = line - 0.15
      path.addPath(Self.stroked(Path(ellipseIn: CGRect(x: 2, y: 2, width: 8, height: 8)), width))
      path.addPath(Self.stroked(Self.line(from: (3.25, 8.75), to: (8.75, 3.25)), width))
    case .bar:
      path.addPath(Self.stroked(Self.line(from: (2.5 + line / 2, 6), to: (9.5 - line / 2, 6)), line))
    case .pendingRing:
      path.addPath(Self.stroked(Path(ellipseIn: CGRect(x: 2.5, y: 2.5, width: 7, height: 7)), 1))
    }
    let scale = rect.width / 12
    return path.applying(
      CGAffineTransform(scaleX: scale, y: scale).concatenating(
        CGAffineTransform(translationX: rect.minX, y: rect.minY)))
  }

  private static func line(from a: (CGFloat, CGFloat), to b: (CGFloat, CGFloat)) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: a.0, y: a.1))
    path.addLine(to: CGPoint(x: b.0, y: b.1))
    return path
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

/// A step's mark in the 12 pt box, growing with the text as `ThreadMark` does. Muted, except the "!" in ink.
struct StepMarkView: View {
  let drawing: StepMarkDrawing
  let animated: Bool
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = LLA.Metrics.mark

  init(_ drawing: StepMarkDrawing, animated: Bool = true) {
    self.drawing = drawing
    self.animated = animated
  }

  var body: some View {
    Group {
      switch drawing {
      case .working:
        ThreadMark(state: .working, animated: animated)
      case .unknownRing:
        Circle().strokeBorder(LLA.Color.muted, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
          .frame(width: size * 8 / 12, height: size * 8 / 12)
      case .none:
        Color.clear
      default:
        if let path = drawing.path(
          in: CGRect(x: 0, y: 0, width: size, height: size), line: MarkMetrics.current.stepLine)
        {
          path.fill(drawing == .bang ? LLA.Color.ink : LLA.Color.muted)
        }
      }
    }
    .frame(width: size, height: size)
  }
}
