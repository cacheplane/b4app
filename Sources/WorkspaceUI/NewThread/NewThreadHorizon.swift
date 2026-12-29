import SwiftUI

/// Where an empty new thread's light goes: under the field, or over the words on the iPhone.
enum HorizonPlace {
  /// The least it is drawn in, under the words and over them.
  private static let least: CGFloat = 40
  private static let leastOver: CGFloat = 140

  /// The top of its curve, from the screen's; nil where it is not drawn. Three quarters of the way down, and
  /// clear of the words, which end at `contentBottom` (nil until they have been laid out). An iPad's keyboard
  /// takes room from the screen, and the curve stands in what is left.
  static func top(
    height: CGFloat, contentBottom: CGFloat?, contrast: Bool, reduceTransparency: Bool
  ) -> CGFloat? {
    guard let contentBottom, !contrast, !reduceTransparency else { return nil }
    let top = max(height * 0.75, contentBottom + LLA.Space.xl)
    return height - top >= least ? top : nil
  }

  /// The same on the iPhone (a compact width, D-415), whose words are at the bottom: low in the empty `room` over
  /// them, with the curve's lower ends clear of the headline. A notice or a phone on its side can leave too little.
  static func top(over room: CGSize, contrast: Bool, reduceTransparency: Bool) -> CGFloat? {
    guard room.height >= leastOver, !contrast, !reduceTransparency else { return nil }
    return room.height - room.width * NewThreadHorizon.falls - LLA.Space.l
  }
}

/// The top of a very wide, shallow curve with light along it, behind an empty new thread's words (D-412, D-415), in the
/// sky's colours at that hour, brightest where the sun is (`HorizonSky`, D-413). It sinks away once there is
/// text and rises again when the draft is emptied, and animates for nothing else: not as the screen opens, nor
/// as the window is resized, nor as the minutes change its colours.
struct NewThreadHorizon: View {
  /// The curve's top (`HorizonPlace`), from this view's.
  let top: CGFloat?
  let isShown: Bool
  /// Whether there is a soft shade under the line; not over the iPhone's headline.
  var shaded = true
  /// The moment whose sky it has; nil for now, kept up by the minute.
  var moment: Date?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.timeZone) private var timeZone
  @Environment(\.colorScheme) private var scheme

  /// The curve's ellipse, in widths of the screen, and how far its ends there are under its top.
  private static let wide = 2.1
  private static let tall = wide / 2.7
  static let falls = tall / 2 * (1 - (1 - 1 / (wide * wide)).squareRoot())

  private static let sinks: CGFloat = 26

  var body: some View {
    // As large as the screen and no larger, however wide the curve: what it draws outside itself would count
    // in the screen's own frame.
    ZStack {
      if let top {
        TimelineView(.everyMinute) { now in
          let sky = HorizonSky.at(moment ?? now.date, in: timeZone)
          Canvas { context, size in draw(sky, top: top, in: size, context) }
            .mask { Self.sides(around: sky.spot) }
        }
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

  /// Nothing at either side, and whole at the bright spot, with no crease there.
  private static func sides(around spot: Double) -> LinearGradient {
    let steps = (0...8).map { Double($0) / 8 }
    func stop(_ step: Double, at place: Double) -> Gradient.Stop {
      Gradient.Stop(color: .black.opacity((1 - cos(step * .pi)) / 2), location: place)
    }
    let stops =
      steps.map { stop($0, at: $0 * spot) } + steps.reversed().map { stop($0, at: 1 - $0 * (1 - spot)) }
    return LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
  }

  private func draw(_ sky: HorizonSky, top: CGFloat, in size: CGSize, _ context: GraphicsContext) {
    let width = size.width * Self.wide
    let box = CGRect(x: (size.width - width) / 2, y: top, width: width, height: size.width * Self.tall)
    let curve = Path(ellipseIn: box)

    // On white a pale bright spot would be a gap: there it is the line's colour, deeper, and the rest is fainter.
    let onWhite = scheme == .light
    let (tones, soft) = onWhite ? (sky.tones.onWhite, sky.tones.onWhite) : (sky.tones, sky.tones.soft)

    /// Along the curve: the line's colour, and the light's at the bright spot.
    func along(_ tones: LLA.SkyTones, _ opacity: Double) -> GraphicsContext.Shading {
      let line = tones.lineColor.opacity(onWhite ? opacity * 0.6 : opacity)
      let stops: [Gradient.Stop] = [
        .init(color: line, location: max(sky.spot - 0.3, 0)),
        .init(color: tones.lightColor.opacity(opacity), location: sky.spot),
        .init(color: line, location: min(sky.spot + 0.3, 1)),
      ]
      return .linearGradient(
        Gradient(stops: stops), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
    }

    // The light is over the curve only: under it is the shade.
    var above = context
    above.clip(to: curve, options: .inverse)
    for (blur, opacity) in [(55.0, 0.3), (11.0, 0.45)] {
      var glow = above
      glow.addFilter(.blur(radius: blur))
      glow.fill(curve.offsetBy(dx: 0, dy: -blur / 2), with: along(soft, opacity))
    }
    if shaded {
      // The shade is gone by the screen's end, or an iPad's keyboard would cut it off.
      context.drawLayer { shade in
        shade.fill(curve, with: along(soft, 0.24))
        shade.blendMode = .destinationIn
        shade.fill(
          Path(CGRect(origin: .zero, size: size)),
          with: .linearGradient(
            Gradient(colors: [.black, .clear]), startPoint: CGPoint(x: 0, y: box.minY),
            endPoint: CGPoint(x: 0, y: min(box.minY + box.height * 0.24, size.height))))
      }
    }
    context.stroke(
      Path(ellipseIn: box.insetBy(dx: 0.75, dy: 0.75)), with: along(tones, 0.9), lineWidth: 1.5)
  }
}
