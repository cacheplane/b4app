import SwiftUI

/// Agents at work: a ring filled as far as their plans have got, with a fainter arc going round it while it turns. With
/// no plan there is only the arc.
struct ProgressRing: View {
  let progress: Double?
  /// It turns once in six seconds. Never under Reduce Motion.
  let isTurning: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let size: CGFloat = 13
  private static let line: CGFloat = 1.8

  private var turns: Bool { isTurning && !reduceMotion }

  private func arc(_ share: Double, _ opacity: Double) -> some View {
    Circle().inset(by: Self.line / 2).trim(from: 0, to: share)
      .stroke(LLA.Color.ink.opacity(opacity), style: StrokeStyle(lineWidth: Self.line, lineCap: .round))
      .rotationEffect(.degrees(-90))
  }

  var body: some View {
    ZStack {
      arc(1, 0.22)
      LayerMotion(
        shape: .arc(share: 0.2, line: Self.line), motion: .turns(seconds: 6),
        size: CGSize(width: Self.size, height: Self.size), color: LLA.Color.ink.opacity(0.4), isMoving: turns)
      if let progress, progress > 0 {
        arc(progress, 1).animation(.easeOut(duration: 0.6), value: progress)
      }
    }
    .frame(width: Self.size, height: Self.size)
    // What holds it says it.
    .accessibilityHidden(true)
  }
}
