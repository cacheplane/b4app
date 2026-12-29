import SwiftUI
import WorkspaceProtocol

/// Where a plan's strip draws what: a segment a step up to eight, and from nine one bar in up to three parts.
/// It draws the count and not each step's place, since steps can finish out of order: the done ones first, then
/// the one under way.
struct PlanStripLayout: Equatable {
  struct Piece: Equatable {
    enum Kind { case done, now, next }
    var kind: Kind
    var x: CGFloat
    var width: CGFloat
  }

  static let mostSegments = 8
  static let segmentGap: CGFloat = 2
  private static let leastNow: CGFloat = 3

  static func pieces(_ progress: PlanProgress, width: CGFloat) -> [Piece] {
    let total = CGFloat(progress.total)
    if progress.total <= mostSegments {
      let segment = (width - segmentGap * (total - 1)) / total
      return (0..<progress.total).map { index in
        Piece(
          kind: index < progress.done ? .done : index == progress.done ? .now : .next,
          x: CGFloat(index) * (segment + segmentGap), width: segment)
      }
    }
    let now = max(width / total, leastNow)
    // Near the end the done part gives way, so the step under way keeps its width.
    let done = min(width * CGFloat(progress.done) / total, width - now)
    return [
      Piece(kind: .done, x: 0, width: done), Piece(kind: .now, x: done, width: now),
      Piece(kind: .next, x: done + now, width: width - done - now),
    ].filter { $0.width > 0.001 }
  }
}

/// How far a working thread is through its plan, in its row. A step changes colour where it stands. With
/// `breathes` the step under way does, unless motion is reduced or the Mac's sidebar is hidden.
struct PlanStrip: View {
  let progress: PlanProgress
  let breathes: Bool
  @Environment(\.sidebarMetrics) private var metrics
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.sidebarShown) private var sidebarShown

  var body: some View {
    let segmented = progress.total <= PlanStripLayout.mostSegments
    let pieces = PlanStripLayout.pieces(progress, width: metrics.planStripWidth)
    ZStack(alignment: .leading) {
      ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
        ZStack {
          switch piece.kind {
          case .done: LLA.Color.muted
          case .now: Breath(on: breathes && !reduceMotion && sidebarShown) { LLA.Color.working }
          case .next: LLA.Color.ghost
          }
        }
        .frame(width: piece.width)
        .clipShape(RoundedRectangle(cornerRadius: segmented ? 1 : 0))
        .offset(x: piece.x)
      }
    }
    .frame(width: metrics.planStripWidth, height: metrics.planStripHeight, alignment: .leading)
    .clipShape(RoundedRectangle(cornerRadius: segmented ? 0 : metrics.planStripHeight / 2))
    .animation(.easeOut(duration: 0.2), value: progress)
    // The row says it.
    .accessibilityHidden(true)
  }
}

/// `content` at full strength, and while `on` down to under half of it and back.
private struct Breath<Content: View>: View {
  let on: Bool
  @ViewBuilder let content: Content
  @State private var low = false

  var body: some View {
    content.opacity(low ? 0.45 : 1)
      // As the thread's mark does (`ThreadMark`): each change begins from rest.
      .task(id: on) {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { low = false }
        guard on else { return }
        try? await Task.sleep(for: .milliseconds(30))
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { low = true }
      }
  }
}
