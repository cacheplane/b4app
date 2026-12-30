import SwiftUI

/// A waiting card's light, dimmed a little and brought back for as long as the card waits. SwiftUI draws the light
/// once, in a view of its own, and Core Animation moves that view's opacity: redrawn by SwiftUI, a breath had the
/// whole window drawn with it each time, a quarter of a processor core for one waiting card.
struct BreathingLight<Content: View> {
  /// When the first breath begins (`CalloutEdgeBreath.start`).
  let from: Date
  /// Off where nobody can see it, and then it stops as it is; on again, it is where it would have been.
  let isMoving: Bool
  /// How far the light goes past this view on each side. The view itself is no larger than the card, whose frame
  /// for VoiceOver would grow with it.
  var reach = EdgeInsets()
  @ViewBuilder let content: Content

  @MainActor func move(_ layer: CALayer) {
    let running = layer.animation(forKey: LayerMotion.key) as? CABasicAnimation
    guard isMoving else {
      if running != nil {
        strength(layer.presentation()?.opacity ?? 1, of: layer)
        layer.removeAnimation(forKey: LayerMotion.key)
      }
      return
    }
    let begins = layer.convertTime(CACurrentMediaTime(), from: nil) + from.timeIntervalSinceNow
    if let running, abs(running.beginTime - begins) < 0.05 { return }
    strength(1, of: layer)
    let breath = CABasicAnimation(keyPath: "opacity")
    (breath.fromValue, breath.toValue) = (1, 1 - CalloutEdgeBreath.depth)
    breath.duration = CalloutEdgeBreath.period / 2
    breath.autoreverses = true
    breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    breath.repeatCount = .infinity
    breath.beginTime = begins
    // Leaving the screen for a moment does not end it.
    breath.isRemovedOnCompletion = false
    layer.add(breath, forKey: LayerMotion.key)
  }

  private func strength(_ opacity: Float, of layer: CALayer) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = opacity
    CATransaction.commit()
  }

  /// The hosted view has no surroundings but these.
  fileprivate func root(_ environment: EnvironmentValues) -> AnyView {
    AnyView(content.padding(reach).environment(\.self, environment))
  }

  fileprivate static func spread(_ bounds: CGRect, by reach: EdgeInsets) -> CGRect {
    CGRect(
      x: bounds.minX - reach.leading, y: bounds.minY - reach.top,
      width: bounds.width + reach.leading + reach.trailing,
      height: bounds.height + reach.top + reach.bottom)
  }
}

/// When a waiting card's light breathes.
enum CalloutEdgeBreath {
  /// How long the light holds before the first breath.
  static let hold: TimeInterval = 8
  /// One breath, and how far the light dims at its low point.
  static let period: TimeInterval = 6
  static let depth = 0.18

  /// Every card breathes on one clock, so the first breath waits for the next one to begin, at full strength.
  static func start(shownAt: Date) -> Date {
    let held = shownAt.timeIntervalSinceReferenceDate + hold
    return Date(timeIntervalSinceReferenceDate: (held / period).rounded(.up) * period)
  }
}

#if os(macOS)
  extension BreathingLight: NSViewRepresentable {
    final class Stage: NSView {
      let host = NSHostingView(rootView: AnyView(EmptyView()))
      var reach = EdgeInsets() { didSet { if reach != oldValue { needsLayout = true } } }

      init() {
        super.init(frame: .zero)
        wantsLayer = true
        host.safeAreaRegions = []
        host.sizingOptions = []
        addSubview(host)
      }
      required init?(coder: NSCoder) { nil }
      override var isFlipped: Bool { true }
      override func layout() {
        super.layout()
        host.frame = BreathingLight.spread(bounds, by: reach)
      }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      override func isAccessibilityElement() -> Bool { false }
      override func accessibilityChildren() -> [Any]? { [] }
    }

    func makeNSView(context: Context) -> Stage { Stage() }
    func updateNSView(_ view: Stage, context: Context) {
      view.reach = reach
      view.host.rootView = root(context.environment)
      if let layer = view.layer { move(layer) }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Stage, context: Context) -> CGSize? {
      proposal.replacingUnspecifiedDimensions()
    }
  }
#else
  extension BreathingLight: UIViewRepresentable {
    final class Stage: UIView {
      let host = UIHostingController(rootView: AnyView(EmptyView()))
      var reach = EdgeInsets() { didSet { if reach != oldValue { setNeedsLayout() } } }

      init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        addSubview(host.view)
      }
      required init?(coder: NSCoder) { nil }
      override func layoutSubviews() {
        super.layoutSubviews()
        host.view.frame = BreathingLight.spread(bounds, by: reach)
      }
    }

    func makeUIView(context: Context) -> Stage { Stage() }
    func updateUIView(_ view: Stage, context: Context) {
      view.reach = reach
      view.host.rootView = root(context.environment)
      move(view.layer)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Stage, context: Context) -> CGSize? {
      proposal.replacingUnspecifiedDimensions()
    }
  }
#endif
