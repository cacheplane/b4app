import SwiftUI

/// A fifth of a circle's line, turning once in six seconds. Core Animation turns it: SwiftUI's own repeating animation
/// has the main thread draw the whole window again for each frame.
struct TurningArc {
  let size: CGFloat
  let line: CGFloat
  let color: Color
  let turns: Bool

  static let key = "turn"

  @MainActor fileprivate func show(on arc: CAShapeLayer, in environment: EnvironmentValues) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    arc.frame = CGRect(x: 0, y: 0, width: size, height: size)
    let box = arc.bounds.insetBy(dx: line / 2, dy: line / 2)
    arc.path = CGPath(ellipseIn: box, transform: nil)
    arc.strokeEnd = 0.2
    arc.fillColor = nil
    arc.lineWidth = line
    arc.lineCap = .round
    arc.strokeColor = color.resolve(in: environment).cgColor
    CATransaction.commit()
    guard turns else { return arc.removeAnimation(forKey: Self.key) }
    guard arc.animation(forKey: Self.key) == nil else { return }
    let turn = CABasicAnimation(keyPath: "transform.rotation.z")
    turn.byValue = Self.clockwise * 2 * Double.pi
    turn.duration = 6
    turn.repeatCount = .infinity
    // Leaving the screen for a moment does not end it.
    turn.isRemovedOnCompletion = false
    arc.add(turn, forKey: Self.key)
  }
}

#if os(macOS)
  extension TurningArc: NSViewRepresentable {
    /// A layer's y goes up here.
    fileprivate static let clockwise = -1.0

    final class ArcView: NSView {
      let arc = CAShapeLayer()

      init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(arc)
      }
      required init?(coder: NSCoder) { nil }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> ArcView { ArcView() }
    func updateNSView(_ view: ArcView, context: Context) { show(on: view.arc, in: context.environment) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ArcView, context: Context) -> CGSize? {
      CGSize(width: size, height: size)
    }
  }
#else
  extension TurningArc: UIViewRepresentable {
    fileprivate static let clockwise = 1.0

    final class ArcView: UIView {
      let arc = CAShapeLayer()

      init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.addSublayer(arc)
      }
      required init?(coder: NSCoder) { nil }
    }

    func makeUIView(context: Context) -> ArcView { ArcView() }
    func updateUIView(_ view: ArcView, context: Context) { show(on: view.arc, in: context.environment) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ArcView, context: Context) -> CGSize? {
      CGSize(width: size, height: size)
    }
  }
#endif
