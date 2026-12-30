import SwiftUI

/// One small shape that moves for as long as something goes on: an arc going round, a ring spreading out, a bar
/// coming and going. Core Animation moves it. SwiftUI's own repeating animation has the main thread draw the whole
/// window again for each frame, which cost near half a processor core with a few agents at work.
struct LayerMotion {
  enum Shape: Equatable {
    /// So much of a circle's line, from twelve o'clock.
    case arc(share: Double, line: CGFloat)
    case bar(radius: CGFloat)
  }

  enum Motion: Equatable {
    /// Once round in so many seconds.
    case turns(seconds: Double)
    /// Out to 1.6 times its size as it goes.
    case spreads
    /// Down to under half its strength and back.
    case breathes
  }

  let shape: Shape
  let motion: Motion
  let size: CGSize
  let color: Color
  /// Off, it stands where it is, and goes on from there.
  var isMoving = true

  static let key = "motion"

  @MainActor fileprivate func show(on layer: CAShapeLayer, in environment: EnvironmentValues) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.bounds = CGRect(origin: .zero, size: size)
    layer.position = CGPoint(x: size.width / 2, y: size.height / 2)
    let color = color.resolve(in: environment).cgColor
    switch shape {
    case .arc(let share, let line):
      let path = CGMutablePath()
      let start = -Self.clockwise * .pi / 2
      path.addArc(
        center: layer.position, radius: (size.width - line) / 2, startAngle: start,
        endAngle: start + Self.clockwise * 2 * .pi * share, clockwise: Self.clockwise < 0)
      layer.path = path
      layer.fillColor = nil
      layer.lineWidth = line
      layer.lineCap = .round
      layer.strokeColor = color
    case .bar(let radius):
      layer.backgroundColor = color
      layer.cornerRadius = radius
    }
    CATransaction.commit()
    move(layer)
  }

  private func move(_ layer: CALayer) {
    if layer.animation(forKey: Self.key) == nil {
      guard isMoving else { return }
      let animation = animation
      animation.repeatCount = .infinity
      // Leaving the screen for a moment does not end it.
      animation.isRemovedOnCompletion = false
      layer.add(animation, forKey: Self.key)
    }
    if isMoving, layer.speed == 0 {
      let stoodAt = layer.timeOffset
      layer.speed = 1
      layer.timeOffset = 0
      layer.beginTime = 0
      layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - stoodAt
    } else if !isMoving, layer.speed != 0 {
      let now = layer.convertTime(CACurrentMediaTime(), from: nil)
      layer.speed = 0
      layer.timeOffset = now
    }
  }

  private var animation: CAAnimation {
    switch motion {
    case .turns(let seconds):
      let turn = CABasicAnimation(keyPath: "transform.rotation.z")
      turn.byValue = Self.clockwise * 2 * Double.pi
      turn.duration = seconds
      return turn
    case .spreads:
      let grows = CABasicAnimation(keyPath: "transform.scale")
      (grows.fromValue, grows.toValue) = (1, 1.6)
      let fades = CABasicAnimation(keyPath: "opacity")
      (fades.fromValue, fades.toValue) = (1, 0)
      let both = CAAnimationGroup()
      both.animations = [grows, fades]
      both.duration = 1.25
      both.timingFunction = CAMediaTimingFunction(name: .easeOut)
      return both
    case .breathes:
      let breath = CABasicAnimation(keyPath: "opacity")
      (breath.fromValue, breath.toValue) = (1, 0.45)
      breath.duration = 0.9
      breath.autoreverses = true
      breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      return breath
    }
  }
}

#if os(macOS)
  extension LayerMotion: NSViewRepresentable {
    /// A layer's y goes up here.
    fileprivate static let clockwise = -1.0

    final class Stage: NSView {
      let shape = CAShapeLayer()

      init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(shape)
      }
      required init?(coder: NSCoder) { nil }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Stage { Stage() }
    func updateNSView(_ view: Stage, context: Context) { show(on: view.shape, in: context.environment) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Stage, context: Context) -> CGSize? { size }
  }
#else
  extension LayerMotion: UIViewRepresentable {
    fileprivate static let clockwise = 1.0

    final class Stage: UIView {
      let shape = CAShapeLayer()

      init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.addSublayer(shape)
      }
      required init?(coder: NSCoder) { nil }
    }

    func makeUIView(context: Context) -> Stage { Stage() }
    func updateUIView(_ view: Stage, context: Context) { show(on: view.shape, in: context.environment) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Stage, context: Context) -> CGSize? { size }
  }
#endif
