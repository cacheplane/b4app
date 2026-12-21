import SwiftUI
import WorkspaceProtocol

/// What kind of work a step row did, drawn in the 12 pt box between its mark and its title.
enum StepGlyph: String, CaseIterable, Sendable {
  case command, edit, read, web, tool, agents, plan, think

  /// The glyph a row takes; `nil` for a message row and a plan row, which draw as themselves.
  static func of(_ row: DenseTranscript.StepRow) -> StepGlyph? {
    switch row.kind {
    case .message, .plan: return nil
    case .thought: return .think
    case .agent: return .agents
    case .step, .other: break
    }
    switch row.item.type {
    case "subAgent", "collabAgentToolCall": return .agents
    case "commandExecution": return .command
    case "fileChange": return .edit
    case "imageView": return .read
    case "webSearch": return .web
    case "toolUse":
      guard let name = row.item.payload["name"]?.stringValue else { return .tool }
      switch name {
      case "Bash": return .command
      case "Edit", "Write", "MultiEdit", "NotebookEdit": return .edit
      case "Read", "Grep", "Glob", "LS": return .read
      case "WebSearch", "WebFetch": return .web
      case "Task", "Agent": return .agents
      default: return DenseTranscript.workingToolNames.contains(name) ? .plan : .tool
      }
    default: return .tool
    }
  }

  /// One filled outline in the 12 by 12 box scaled to `rect`, at glyph line `line`.
  func path(in rect: CGRect, line: CGFloat) -> Path {
    var path = Path()
    switch self {
    case .command:
      path.addPath(Self.stroked(Self.poly([(2.4, 3.5), (5.3, 6), (2.4, 8.5)]), line + 0.1))
      path.addPath(Self.stroked(Self.poly([(6.6, 8.9), (9.8, 8.9)]), line + 0.1))
    case .edit:
      path.addPath(
        Self.stroked(
          Self.poly([(8.3, 2.2), (9.8, 3.7), (4.3, 9.2), (2.3, 9.7), (2.8, 7.7)], closed: true), line))
    case .read:
      var page = Path()
      page.move(to: CGPoint(x: 3.3, y: 1.8))
      page.addLine(to: CGPoint(x: 6.8, y: 1.8))
      page.addLine(to: CGPoint(x: 8.8, y: 3.8))
      page.addLine(to: CGPoint(x: 8.8, y: 9.6))
      page.addQuadCurve(to: CGPoint(x: 8.2, y: 10.2), control: CGPoint(x: 8.8, y: 10.2))
      page.addLine(to: CGPoint(x: 3.3, y: 10.2))
      page.addQuadCurve(to: CGPoint(x: 2.7, y: 9.6), control: CGPoint(x: 2.7, y: 10.2))
      page.addLine(to: CGPoint(x: 2.7, y: 2.4))
      page.addQuadCurve(to: CGPoint(x: 3.3, y: 1.8), control: CGPoint(x: 2.7, y: 1.8))
      page.closeSubpath()
      path.addPath(Self.stroked(page, line))
      path.addPath(Self.stroked(Self.poly([(4.5, 6), (7.5, 6)]), line))
      path.addPath(Self.stroked(Self.poly([(4.5, 7.9), (7.5, 7.9)]), line))
    case .web:
      path.addPath(Self.stroked(Self.ellipse(radiusX: 4.3, radiusY: 4.3), line))
      path.addPath(Self.stroked(Self.ellipse(radiusX: 1.9, radiusY: 4.3), line))
      path.addPath(Self.stroked(Self.poly([(1.8, 6), (10.2, 6)]), line))
    case .tool:
      path.addPath(
        Self.stroked(
          Self.poly([(6, 1.6), (9.8, 3.8), (9.8, 8.2), (6, 10.4), (2.2, 8.2), (2.2, 3.8)], closed: true),
          line))
      path.addPath(Self.stroked(Self.poly([(9.8, 3.8), (6, 6), (6, 10.4)]), line))
      path.addPath(Self.stroked(Self.poly([(6, 6), (2.2, 3.8)]), line))
    case .agents:
      path.addPath(Self.stroked(Self.poly([(3.4, 4), (3.4, 8)]), line))
      var branch = Path()
      branch.move(to: CGPoint(x: 3.4, y: 6.2))
      branch.addLine(to: CGPoint(x: 6.6, y: 6.2))
      branch.addArc(
        center: CGPoint(x: 6.6, y: 4.2), radius: 2, startAngle: .degrees(90), endAngle: .degrees(0),
        clockwise: true)
      branch.addLine(to: CGPoint(x: 8.6, y: 4.0))
      path.addPath(Self.stroked(branch, line))
      for (x, y) in [(3.4, 2.9), (3.4, 9.1), (8.6, 2.9)] {
        path.addPath(Self.dot(at: CGPoint(x: x, y: y), radius: 1.1))
      }
    case .plan:
      path.addPath(Self.stroked(Self.poly([(2.2, 3.5), (3.1, 4.4), (4.6, 2.7)]), line))
      path.addPath(Self.stroked(Self.poly([(6.4, 3.7), (9.8, 3.7)]), line))
      path.addPath(Self.stroked(Self.poly([(2.2, 7.9), (3.1, 8.8), (4.6, 7.1)]), line))
      path.addPath(Self.stroked(Self.poly([(6.4, 8.1), (9.8, 8.1)]), line))
    case .think:
      var star = Path()
      star.move(to: CGPoint(x: 6, y: 1.6))
      star.addCurve(
        to: CGPoint(x: 10.4, y: 6), control1: CGPoint(x: 6.45, y: 4.1), control2: CGPoint(x: 7.9, y: 5.55))
      star.addCurve(
        to: CGPoint(x: 6, y: 10.4), control1: CGPoint(x: 7.9, y: 6.45), control2: CGPoint(x: 6.45, y: 7.9))
      star.addCurve(
        to: CGPoint(x: 1.6, y: 6), control1: CGPoint(x: 5.55, y: 7.9), control2: CGPoint(x: 4.1, y: 6.45))
      star.addCurve(
        to: CGPoint(x: 6, y: 1.6), control1: CGPoint(x: 4.1, y: 5.55), control2: CGPoint(x: 5.55, y: 4.1))
      star.closeSubpath()
      path.addPath(Self.stroked(star, line))
    }
    let scale = rect.width / 12
    return path.applying(
      CGAffineTransform(scaleX: scale, y: scale).concatenating(
        CGAffineTransform(translationX: rect.minX, y: rect.minY)))
  }

  private static func poly(_ points: [(CGFloat, CGFloat)], closed: Bool = false) -> Path {
    var path = Path()
    for (index, point) in points.enumerated() {
      let at = CGPoint(x: point.0, y: point.1)
      if index == 0 { path.move(to: at) } else { path.addLine(to: at) }
    }
    if closed { path.closeSubpath() }
    return path
  }

  private static func ellipse(radiusX: CGFloat, radiusY: CGFloat) -> Path {
    Path(ellipseIn: CGRect(x: 6 - radiusX, y: 6 - radiusY, width: radiusX * 2, height: radiusY * 2))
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

/// A glyph in its own 12 pt box, growing with the text. Hidden from accessibility: the title says it.
struct StepGlyphView: View {
  let glyph: StepGlyph
  let color: Color
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = LLA.Metrics.mark

  init(_ glyph: StepGlyph, color: Color = LLA.Color.muted) {
    self.glyph = glyph
    self.color = color
  }

  var body: some View {
    glyph.path(in: CGRect(x: 0, y: 0, width: size, height: size), line: MarkMetrics.current.glyphLine)
      .fill(color)
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}
