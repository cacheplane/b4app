import SwiftUI

/// Where the light under an empty new thread's field goes.
enum HorizonPlace {
  /// The least it is drawn in.
  private static let least: CGFloat = 40

  /// Less than any keyboard takes under the screen, and more than the home indicator or the thin bar the system
  /// keeps there while the field is focused and no keyboard shows.
  private static let keyboard: CGFloat = 120

  /// The top of its curve, from the screen's; nil where it is not drawn. Three quarters of the way down, and
  /// clear of the words, which end at `contentBottom` (nil until they have been laid out). A keyboard,
  /// which adds to the safe area `under` the screen, sends it away. The light
  /// appearance has none: on white there is no light to add, and the curve reads as a hill.
  static func top(
    height: CGFloat, contentBottom: CGFloat?, under: CGFloat, light: Bool, compact: Bool, contrast: Bool,
    reduceTransparency: Bool
  ) -> CGFloat? {
    guard let contentBottom, under < keyboard, !light, !compact, !contrast, !reduceTransparency else {
      return nil
    }
    let top = max(height * 0.75, contentBottom + LLA.Space.xl)
    return height - top >= least ? top : nil
  }
}

/// The top of a very wide, shallow curve with light along it, behind an empty new thread's words (D-412). It
/// sinks away once there is text and rises again when the draft is emptied, and animates for nothing else:
/// not as the screen opens, nor as the window is resized.
struct NewThreadHorizon: View {
  /// The curve's top (`HorizonPlace`), from this view's.
  let top: CGFloat?
  let isShown: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let sinks: CGFloat = 26

  var body: some View {
    // As large as the screen and no larger, however wide the curve: what it draws outside itself would count
    // in the screen's own frame.
    ZStack {
      if let top {
        Canvas { context, size in Self.draw(top: top, in: size, context) }
          .mask { Self.sides }
          .offset(y: isShown || reduceMotion ? 0 : Self.sinks)
          .opacity(isShown ? 1 : 0)
          .animation(.easeOut(duration: reduceMotion ? 0.2 : 1.1), value: isShown)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// Nothing at either side and whole in the middle, with no crease where the two halves meet.
  private static let sides = LinearGradient(
    stops: (0...16).map { index in
      let place = Double(index) / 16
      return .init(color: .black.opacity((1 - cos(place * 2 * .pi)) / 2), location: place)
    }, startPoint: .leading, endPoint: .trailing)

  private static func draw(top: CGFloat, in size: CGSize, _ context: GraphicsContext) {
    let width = size.width * 2.1
    let box = CGRect(x: (size.width - width) / 2, y: top, width: width, height: width / 2.7)
    let curve = Path(ellipseIn: box)
    let light = LLA.Color.horizon

    // The light is over the curve only: under it is the shade.
    var above = context
    above.clip(to: curve, options: .inverse)
    for (blur, opacity) in [(55.0, 0.17), (11.0, 0.24)] {
      var glow = above
      glow.addFilter(.blur(radius: blur))
      glow.fill(curve.offsetBy(dx: 0, dy: -blur / 2), with: .color(light.opacity(opacity)))
    }
    context.fill(
      curve,
      with: .linearGradient(
        Gradient(colors: [light.opacity(0.2), light.opacity(0)]),
        startPoint: CGPoint(x: box.midX, y: box.minY),
        endPoint: CGPoint(x: box.midX, y: box.minY + box.height * 0.24)))
    context.stroke(
      Path(ellipseIn: box.insetBy(dx: 0.75, dy: 0.75)), with: .color(light.opacity(0.75)), lineWidth: 1.5)
  }
}
