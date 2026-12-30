import SwiftUI

/// Where a new thread's horizon is: under the field, or on the iPhone over it.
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

  /// The middle of the projects' capsules, which rest on the curve and go by the room alone: with no light they are
  /// still there.
  static func capsules(height: CGFloat, contentBottom: CGFloat?) -> CGFloat? {
    top(height: height, contentBottom: contentBottom, contrast: false, reduceTransparency: false)
  }

  /// The same on the iPhone (a compact width, D-415), whose field is at the bottom: low in the empty `room` over
  /// it, with the curve's lower ends clear of the field. A notice or a phone on its side can leave too little.
  static func top(over room: CGSize, contrast: Bool, reduceTransparency: Bool) -> CGFloat? {
    guard room.height >= leastOver, !contrast, !reduceTransparency else { return nil }
    return room.height - room.width * NewThreadHorizon.falls - LLA.Space.l
  }
}

/// The top of a very wide, shallow curve with light along it, behind a new thread's page at rest (D-412, D-415), in the
/// sky's colours at that hour, brightest where the sun is (`HorizonSky`, D-413). As the owner starts, the light runs
/// down to the field and lies under it while they write (`HorizonGather`); when they leave it runs back. It moves for
/// nothing else but the field and the empty room moving under it: not as the page opens, nor as the window is resized,
/// nor as the minutes change its colours.
struct NewThreadHorizon: View {
  /// The curve's top (`HorizonPlace`), from this view's; nil for no horizon.
  let top: CGFloat?
  /// The field, in this view's space; nil and there is nothing to gather under.
  var field: CGRect?
  var isGathered = false
  /// Whether there is a soft shade under the horizon; not on the iPhone.
  var shaded = true
  /// The moment whose sky it has; nil for now, kept up by the minute.
  var moment: Date?
  @State private var held = HeldTop()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// The curve's ellipse, in widths of the screen, and how far its ends there are under its top.
  private static let wide = 2.1
  private static let tall = wide / 2.7
  static let falls = drop(at: 0)

  /// How long the light is on its way, and when, coming back, it is all but there.
  static let travels = 0.9
  static let lands = 0.7

  /// How far the curve is under its top at a `share` of the screen's width, in widths.
  static func drop(at share: Double) -> Double {
    let out = (share - 0.5) * 2 / wide
    return tall / 2 * (1 - (1 - out * out).squareRoot())
  }

  var body: some View {
    ZStack {
      if reduceMotion {
        // Nothing travels: the one goes and the other comes.
        light(0).opacity(isGathered ? 0 : 1)
        light(1).opacity(isGathered ? 1 : 0)
      } else {
        light(isGathered ? 1 : 0)
      }
    }
    .animation(
      reduceMotion ? .easeOut(duration: 0.2) : .timingCurve(0.65, 0, 0.35, 1, duration: Self.travels),
      value: isGathered
    )
    // The first is in its place at once, whatever else moves then.
    .transaction { if held.isFirst { $0.animation = nil } }
    .onChange(of: top, initial: true) { held.take(top) }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // What it draws outside itself would count in the screen's own frame.
    .clipped()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func light(_ progress: Double) -> some View {
    let place = held.place(top, isGathered: isGathered)
    return GatheringLight(
      progress: progress, top: place?.top ?? 0, field: field ?? .zero, hasTop: place?.isDrawn == true,
      hasField: field != nil,
      shaded: shaded, moment: moment)
  }
}

/// The light at one moment of its way.
private struct GatheringLight: View, Animatable {
  var progress: Double
  var top: CGFloat
  var field: CGRect
  let hasTop: Bool
  let hasField: Bool
  let shaded: Bool
  let moment: Date?
  @Environment(\.timeZone) private var timeZone
  @Environment(\.colorScheme) private var scheme

  var animatableData: AnimatablePair<Double, AnimatablePair<CGFloat, CGRect.AnimatableData>> {
    get { AnimatablePair(progress, AnimatablePair(top, field.animatableData)) }
    set {
      progress = newValue.first
      top = newValue.second.first
      field.animatableData = newValue.second.second
    }
  }

  var body: some View {
    TimelineView(.everyMinute) { now in
      let sky = HorizonSky.at(moment ?? now.date, in: timeZone)
      Canvas { context, size in
        let line = HorizonGather.at(
          min(max(progress, 0), 1), top: hasTop ? top : nil, page: size, field: hasField ? field : nil,
          spot: sky.spot)
        guard let line else { return }
        draw(line, sky, in: size, context)
        if line.gathered < 1 { fade(line, in: size, context) }
      }
    }
  }

  /// At rest its glow and its ends are gone by the page's own ends, which would cut them off.
  private func fade(_ line: HorizonGather, in size: CGSize, _ context: GraphicsContext) {
    guard size.height > 0, size.width > 0 else { return }
    var context = context
    context.blendMode = .destinationIn
    let end = Color.black.opacity(line.gathered)
    /// `first` and `last`: how far from either end it is whole, of `length`.
    func ends(_ first: CGFloat, _ last: CGFloat, of length: CGFloat, to point: CGPoint) {
      context.fill(
        Path(CGRect(origin: .zero, size: size)),
        with: .linearGradient(
          Gradient(stops: [
            .init(color: end, location: 0), .init(color: .black, location: min(first / length, 0.5)),
            .init(color: .black, location: 1 - min(last / length, 0.5)), .init(color: end, location: 1),
          ]), startPoint: .zero, endPoint: point))
    }
    ends(48, 28, of: size.height, to: CGPoint(x: 0, y: size.height))
    ends(64, 64, of: size.width, to: CGPoint(x: size.width, y: 0))
  }

  private func draw(_ line: HorizonGather, _ sky: HorizonSky, in size: CGSize, _ context: GraphicsContext) {
    var context = context
    context.opacity = line.strength
    // On white a pale bright spot would be a gap: there it is the line's colour, deeper, and the rest is fainter.
    let onWhite = scheme == .light
    let (tones, soft) = onWhite ? (sky.tones.onWhite, sky.tones.onWhite) : (sky.tones, sky.tones.soft)
    let (from, to) = (line.points[0].x, line.points[0].x + line.width)

    /// Along the line: its colour, and the light's at the bright spot. Nothing at either end, and whole at the spot,
    /// with no crease there.
    func along(_ tones: LLA.SkyTones, _ opacity: Double) -> GraphicsContext.Shading {
      let edge = tones.lineColor.opacity(onWhite ? opacity * 0.6 : opacity)
      let light = tones.lightColor.opacity(opacity)
      let spot = line.spot
      func stop(_ place: Double) -> Gradient.Stop {
        let near = max(1 - abs(place - spot) / 0.3, 0)
        let share = place < spot ? place / spot : (1 - place) / (1 - spot)
        return Gradient.Stop(
          color: edge.mix(with: light, by: near, in: .device).opacity((1 - cos(share * .pi)) / 2),
          location: place)
      }
      let places = Set((0...24).map { Double($0) / 24 } + [spot]).sorted()
      return .linearGradient(
        Gradient(stops: places.map(stop)), startPoint: CGPoint(x: from, y: 0), endPoint: CGPoint(x: to, y: 0))
    }

    var curve = Path()
    curve.addLines(line.points)
    // What is under the line, and past its ends, so no blur has an edge there.
    var ground = Path()
    let (first, last) = (line.points[0], line.points[line.points.count - 1])
    ground.addLines(
      [CGPoint(x: first.x - 200, y: first.y)] + line.points + [
        CGPoint(x: last.x + 200, y: last.y), CGPoint(x: last.x + 200, y: size.height + 200),
        CGPoint(x: first.x - 200, y: size.height + 200),
      ])
    ground.closeSubpath()

    // At the horizon the light is over the curve only: under it is the shade.
    if line.gathered < 1 {
      var above = context
      above.opacity *= 1 - line.gathered
      above.clip(to: ground, options: .inverse)
      for (blur, opacity) in [(55.0, 0.3), (11.0, 0.45)] {
        var glow = above
        glow.addFilter(.blur(radius: blur))
        glow.fill(ground.offsetBy(dx: 0, dy: -blur / 2), with: along(soft, opacity))
      }
    }
    // Under the field it is all around the line, less on the iPhone, whose keyboard is just below.
    if line.gathered > 0 {
      var around = context
      around.opacity *= line.gathered * 0.8
      let near = shaded ? 1 : 0.7
      for (blur, width, opacity) in [(26.0, 27.0, 0.42), (6, 4, 0.75)] {
        var glow = around
        glow.addFilter(.blur(radius: blur * near))
        glow.stroke(
          curve, with: along(soft, opacity), style: StrokeStyle(lineWidth: width * near, lineCap: .round))
      }
    }
    if shaded, line.shade > 0 {
      // The shade is gone by the screen's end, or an iPad's keyboard would cut it off.
      context.drawLayer { shade in
        shade.opacity = line.shade
        shade.fill(ground, with: along(soft, 0.24))
        shade.blendMode = .destinationIn
        let middle = line.middle.y
        shade.fill(
          Path(CGRect(origin: .zero, size: size)),
          with: .linearGradient(
            Gradient(colors: [.black, .clear]), startPoint: CGPoint(x: 0, y: middle),
            endPoint: CGPoint(x: 0, y: min(middle + size.width * 0.187, size.height))))
      }
    }
    context.stroke(curve, with: along(tones, 0.9), lineWidth: 1.5)

    // The bright spot, seen on its way.
    let passing = sin(line.gathered * .pi)
    if passing > 0.01, line.strength == 1 {
      let place = line.points[Int((line.spot * Double(line.points.count - 1)).rounded())]
      let glow = tones.lightColor
      context.fill(
        Path(ellipseIn: CGRect(x: place.x - 46, y: place.y - 46, width: 92, height: 92)),
        with: .radialGradient(
          Gradient(colors: [glow.opacity(0.55 * passing), glow.opacity(0)]), center: place, startRadius: 0,
          endRadius: 46))
    }
  }
}
