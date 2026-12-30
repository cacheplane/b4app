import SwiftUI

/// Agents at work: a ring filled as far as their plans have got, with a fainter arc going round it while it turns. With
/// no plan there is only the arc.
struct ProgressRing: View {
  let progress: Double?
  /// It turns once in six seconds. Never under Reduce Motion.
  let isTurning: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var turned = false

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
      // By the renderer's own repeating animation, as a thread's mark: the page is not drawn again for it.
      arc(0.2, 0.4).rotationEffect(.degrees(turned ? 360 : 0))
      if let progress, progress > 0 {
        arc(progress, 1).animation(.easeOut(duration: 0.6), value: progress)
      }
    }
    .frame(width: Self.size, height: Self.size)
    .task(id: turns) {
      var still = Transaction()
      still.disablesAnimations = true
      withTransaction(still) { turned = false }
      guard turns, (try? await Task.sleep(for: .milliseconds(30))) != nil else { return }
      withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { turned = true }
    }
    // What holds it says it.
    .accessibilityHidden(true)
  }
}
