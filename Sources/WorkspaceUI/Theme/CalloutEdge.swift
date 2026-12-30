import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// Whether the thread list is in front of the owner. The iPhone's list stays mounted under an open thread,
/// so its cards and rows have to be told. The view that owns the list sets it, whole, in one change; the
/// Mac leaves it as it is here, always in front, and goes by its window's visibility.
struct ListPresence: Equatable {
  /// The list is on screen: a thread pushed over it takes it off, and so does hiding a wide window's
  /// sidebar.
  var onScreen = true
  /// The window shows one column, so a list off screen has a thread over it.
  var compact = false
  /// The app is in front.
  var active = true
  /// When the list last came back in front; nil until it has been away.
  var since: Date? = nil
  /// When Back last took a thread off the list, with the app in front; nil in a wide window, which shows
  /// the list beside its thread without a Back.
  var uncoveredAt: Date? = nil

  /// A thread covers the list. In a wide window the thread is beside it.
  var covered: Bool { compact && !onScreen }

  var inFront: Bool { active && !covered }

  /// Notes that the list came on screen or left it, that the window became one column or more, or that
  /// the app came in front or left, and when that brings the list back, `now` as the time it did.
  mutating func update(
    onScreen: Bool? = nil, compact: Bool? = nil, active: Bool? = nil, now: Date
  ) {
    let wasInFront = inFront
    let wasCovered = covered
    self.onScreen = onScreen ?? self.onScreen
    self.compact = compact ?? self.compact
    self.active = active ?? self.active
    if inFront, !wasInFront { since = now }
    if !self.compact {
      uncoveredAt = nil
    } else if wasCovered, inFront {
      uncoveredAt = now
    }
  }

  /// Whether Back showed the list less than `time` ago.
  func uncovered(within time: TimeInterval, now: Date = .now) -> Bool {
    uncoveredAt.map { (0..<time).contains(now.timeIntervalSince($0)) } ?? false
  }
}

extension EnvironmentValues {
  @Entry var listPresence = ListPresence()
}

extension Arrival {
  /// The arrival to draw: nil while the list is not in front, and for one that happened before the list
  /// came back, whose card starts at the hold instead of lapping late.
  func shown(by presence: ListPresence) -> Arrival? {
    guard presence.inFront else { return nil }
    if let since = presence.since, at < since { return nil }
    return self
  }
}

/// A card's edge at one moment: a pure function of time. When its thread arrives, a point of light laps
/// the edge twice; as the second lap ends the coloured line and its spill come up and stay until the owner opens
/// the thread and the edge eases back to rest. That they breathe meanwhile is `BreathingLight`'s.
struct CalloutEdgeFrame: Equatable {
  /// The arrival's slide, points below its place.
  var offset: CGFloat
  /// How lit the edge is, its line and its spill alike, 0 to 1.
  var lit: Double
  /// How far the light on the top edge has widened from the corner the laps end at, 0 to 1.
  var spread: Double
  /// The travelling light's strength, 0 to 1.
  var light: Double
  /// Laps the light has travelled, 0 to 2.
  var head: Double

  /// How long the edge takes to ease back to rest once the card stops asking.
  static let release: TimeInterval = 0.45
  /// How long the edge takes to light on a card that did not lap.
  static let lineIn: TimeInterval = 0.5
  /// A lapping card's edge lights as the second lap ends: from 2.9 s over 0.8 s.
  static let settleFrom: TimeInterval = 2.9
  static let settleOver: TimeInterval = 0.8

  /// A card at rest: what a card draws once it no longer asks.
  static let rest = CalloutEdgeFrame(offset: 0, lit: 0, spread: 0, light: 0, head: 0)

  init(offset: CGFloat, lit: Double, spread: Double, light: Double, head: Double) {
    self.offset = offset
    self.lit = lit
    self.spread = spread
    self.light = light
    self.head = head
  }

  /// - sinceShown: seconds since this card came on screen.
  /// - arrivalElapsed: seconds since the thread's arrival, nil when it did not arrive (first load, a
  ///   filter change, a card brought back) or its arrival is over.
  /// - laps: whether this arrival's light laps (only one does at a time).
  /// - spreadFrom: how wide the light on the top edge was as the line began.
  /// - sinceAcknowledged: nil while the card asks for attention; else seconds since it stopped.
  init(
    sinceShown: TimeInterval, arrivalElapsed: TimeInterval?, laps: Bool,
    sinceAcknowledged: TimeInterval?, reduceMotion: Bool, spreadFrom: Double = 0
  ) {
    let strength = sinceAcknowledged.map { min(max(1 - $0 / Self.release, 0), 1) } ?? 1
    // Under Reduce Motion the edge is lit from the first frame.
    let shown = reduceMotion ? 1 : min(max(sinceShown, 0) / Self.lineIn, 1)
    let settling: Double
    if let arrivalElapsed, laps, !reduceMotion {
      settling = min(max((arrivalElapsed - Self.settleFrom) / Self.settleOver, 0), 1)
    } else {
      settling = shown
    }
    lit = settling * strength
    // With no light there is no width: a card at rest is `rest`.
    spread = lit > 0 ? max(settling, spreadFrom) : 0
    let trace =
      arrivalElapsed.map { ArrivalTraceFrame(elapsed: $0, laps: laps, reduceMotion: reduceMotion) } ?? .rest
    offset = trace.offset
    light = trace.light * strength
    head = trace.head
  }
}

enum CalloutEdge {
  /// How often a card's edge is drawn anew.
  enum Cadence: Equatable { case everyFrame, still }

  /// How long an arrival is drawn every frame: through its laps and its edge settling.
  static let travel: TimeInterval = CalloutEdgeFrame.settleFrom + CalloutEdgeFrame.settleOver

  /// Every frame only while something travels: the arrival's 0.5 s slide (whether or not the card
  /// asks), a lapping arrival's 3.7 s unless a release has already finished, a release under way, or the
  /// line coming up; never an arrival under Reduce Motion, where nothing slides or laps. Otherwise, and
  /// whenever the card cannot be seen, still.
  static func cadence(
    sinceShown: TimeInterval, arrivalElapsed: TimeInterval?, laps: Bool, asksForAttention: Bool,
    sinceAcknowledged: TimeInterval?, reduceMotion: Bool, visible: Bool
  ) -> Cadence {
    guard visible else { return .still }
    let released = sinceAcknowledged.map { $0 >= CalloutEdgeFrame.release } ?? false
    if let arrivalElapsed, !reduceMotion {
      if arrivalElapsed < ArrivalTraceFrame.slideDuration { return .everyFrame }
      if laps && arrivalElapsed < travel && !released { return .everyFrame }
    }
    if let sinceAcknowledged, sinceAcknowledged < CalloutEdgeFrame.release { return .everyFrame }
    guard asksForAttention && !reduceMotion else { return .still }
    return sinceShown < CalloutEdgeFrame.lineIn ? .everyFrame : .still
  }

  /// The next moment after `now` at which a phase ends, so the cadence can change: the line in, the
  /// arrival's slide, its travel, the release.
  static func nextChange(after now: Date, shownAt: Date, arrival: Arrival?, acknowledgedAt: Date?) -> Date? {
    [
      shownAt.addingTimeInterval(CalloutEdgeFrame.lineIn),
      arrival?.at.addingTimeInterval(ArrivalTraceFrame.slideDuration),
      arrival?.at.addingTimeInterval(CalloutEdge.travel),
      acknowledgedAt?.addingTimeInterval(CalloutEdgeFrame.release),
    ]
    .compactMap { $0 }
    .filter { $0 > now }
    .min()
  }

  /// When the release of a card that stopped asking at `now` began: `now`, drawn from there, or long ago,
  /// at rest with no release drawn, when the list was or is not in front. A thread opened while the list
  /// was away can reach the card just after the list's return does, so what stops within a release's
  /// length of the return is taken to have stopped while it was away. A card pressed that soon after the
  /// return cannot be told apart from one: it goes to rest at once too, since a release drawn for a
  /// thread the owner did not just open is the worse mistake.
  static func releasedAt(_ now: Date, presence: ListPresence, wasInFront: Bool) -> Date {
    guard wasInFront, presence.inFront else { return .distantPast }
    if let since = presence.since, now >= since, now < since.addingTimeInterval(CalloutEdgeFrame.release) {
      return .distantPast
    }
    return now
  }

  /// The card's edge line at rest: black 10% in light, white 10% in dark.
  static func restLine(dark: Bool) -> Color { dark ? Color.white.opacity(0.1) : Color.black.opacity(0.1) }

  /// What a lit edge says: the thread asks the owner something, or it failed.
  enum Tone: Equatable, Sendable {
    case asks, failed

    var line: LLA.Dynamic { self == .asks ? LLA.Palette.edgeAsksLine : LLA.Palette.edgeFailedLine }
    var highlight: LLA.Dynamic {
      self == .asks ? LLA.Palette.edgeAsksHighlight : LLA.Palette.edgeFailedHighlight
    }
  }

  /// How far the spill may reach past the card, in points: never onto another card, a word or a button.
  struct Reach: Equatable, Sendable {
    var top: CGFloat
    var sides: CGFloat
    var bottom: CGFloat

    /// Up behind the card above, which covers it (`SidebarList`), and down to the 6 pt gap's end.
    static let macList = Reach(top: 12, sides: 12, bottom: 6)
    /// Within the 10 pt gap: which of two rows of a `List` is drawn over the other is the system's to say.
    static let phoneList = Reach(top: 10, sides: 10, bottom: 10)
    /// Within the card's own space, clear of the reply's last line and of the field.
    static let threadCard = Reach(top: LLA.Space.s, sides: 12, bottom: LLA.Space.s)
  }

  /// The line's strength at `y`, 0 at the card's top and 1 at its bottom: light falls from above. With Increase
  /// Contrast it is whole all the way round.
  static func strength(at y: Double, contrast: Bool) -> Double {
    if contrast { return 1 }
    let (middle, bottom) = (0.38, 0.14)
    return y <= 0.5 ? 1 - (1 - middle) * y / 0.5 : middle - (middle - bottom) * (y - 0.5) / 0.5
  }

  /// The strength of the brighter light on the top edge: none with Increase Contrast, where it would pale the line.
  static func highlight(contrast: Bool) -> Double { contrast ? 0 : 1 }

  /// The spill's strength where the edge is lit.
  static func spill(dark: Bool, contrast: Bool, reduceTransparency: Bool) -> Double {
    contrast || reduceTransparency ? 0 : dark ? 0.5 : 0.3
  }

  /// How long an edge that is lit takes to change its tone.
  static let toneChange: TimeInterval = 0.2
}

/// What a card's edge is drawn as, whatever the moment.
struct CalloutEdgeStyle {
  var tone: CalloutEdge.Tone
  var radius: CGFloat
  var reach: CalloutEdge.Reach
  var corners: RoundedCornerStyle = .continuous
  /// The line under the light, there at rest too: nil for `CalloutEdge.restLine`, one device pixel wide.
  var rest: (color: Color, width: CGFloat)?

  var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: corners) }
}

/// When a card's edge began and when it stopped asking, from what the card asks and whether its list is in
/// front. A pure value: the two can change in one update or in two, in either order, and it ends the same.
struct CalloutEdgeTimes: Equatable {
  /// What moves the times, watched as one value so a change of both is seen as one.
  struct Watched: Equatable {
    var asks: Bool
    var presence: ListPresence
  }

  /// When the line began to come up.
  private(set) var shownAt: Date
  /// How wide the light on its top edge was then: something only for a card that asked again as its light went.
  private(set) var spreadFrom = 0.0
  /// When its light begins to breathe.
  private(set) var breathesFrom: Date
  /// When the card stopped asking, nil while it asks; long ago for a card that came on screen not asking
  /// or stopped while its list was away, so it draws at rest.
  private(set) var acknowledgedAt: Date?
  /// The line began while the list was away, so it begins again when the list comes back.
  private var unseen: Bool

  init(_ first: Watched, now: Date) {
    shownAt = now
    breathesFrom = CalloutEdgeBreath.start(shownAt: now)
    acknowledgedAt = first.asks ? nil : .distantPast
    unseen = !first.presence.inFront
  }

  /// The edge, arrivals apart.
  private func edge(at now: Date) -> CalloutEdgeFrame {
    CalloutEdgeFrame(
      sinceShown: now.timeIntervalSince(shownAt), arrivalElapsed: nil, laps: false,
      sinceAcknowledged: acknowledgedAt.map { now.timeIntervalSince($0) },
      reduceMotion: false, spreadFrom: spreadFrom)
  }

  mutating func note(_ new: Watched, after old: Watched, now: Date) {
    // A return is told by `since` too: the list can go and come back between two updates.
    let stayed =
      old.presence.inFront && new.presence.inFront && old.presence.since == new.presence.since
    if new.asks != old.asks {
      if new.asks {
        // Asking again: the line comes up anew, from what is left of the light it had.
        let edge = stayed ? edge(at: now) : .rest
        let left = edge.lit
        spreadFrom = edge.spread
        shownAt = now.addingTimeInterval(-CalloutEdgeFrame.lineIn * left)
        if left == 0 { breathesFrom = CalloutEdgeBreath.start(shownAt: now) }
        acknowledgedAt = nil
        unseen = !new.presence.inFront
      } else {
        acknowledgedAt = CalloutEdge.releasedAt(now, presence: new.presence, wasInFront: stayed)
      }
    } else if !new.asks, !stayed {
      // The list left during a release, which is not taken up when it comes back.
      acknowledgedAt = .distantPast
    }
    if unseen, new.presence.inFront {
      shownAt = now
      spreadFrom = 0
      breathesFrom = CalloutEdgeBreath.start(shownAt: now)
      unseen = false
    }
  }
}

extension View {
  /// A card's edge, live: its arrival's laps, the light and its breath while it asks for attention, and
  /// the release when it stops. Apply it to the view that draws the card's fill on its own frame; the
  /// shape and its colours are `style`'s. It draws the card's rest line, the light over it, and the spill
  /// behind the card, which the fill covers; the card's own shadows are left as they
  /// are. While `presence` is not in front, the window is not
  /// visible or its sidebar is hidden (the Mac), or the card's row is off screen (iOS), nothing is redrawn.
  func calloutEdge(
    arrival: Arrival?, asksForAttention: Bool, style: CalloutEdgeStyle,
    presence: ListPresence = ListPresence()
  ) -> some View {
    modifier(
      CalloutEdgeModifier(
        arrival: arrival, watched: CalloutEdgeTimes.Watched(asks: asksForAttention, presence: presence),
        style: style))
  }

  /// A card's edge at one given moment, with no clock.
  func calloutEdge(frame: CalloutEdgeFrame, style: CalloutEdgeStyle) -> some View {
    modifier(CalloutEdgeDrawing(frame: frame, style: style))
  }
}

/// Draws one frame on the card's shape: the spill behind the card; the rest line, the coloured line, the light on
/// its top edge and the travelling light over it; and the arrival's slide.
private struct CalloutEdgeDrawing: ViewModifier {
  let frame: CalloutEdgeFrame
  let style: CalloutEdgeStyle
  /// When its light breathes, and whether anyone can see it; nil for one that never does.
  var breath: (from: Date, isMoving: Bool)? = nil
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.pixelLength) private var pixelLength

  func body(content: Content) -> some View {
    let dark = colorScheme == .dark
    let whole = contrast == .increased
    let rest = style.rest ?? (CalloutEdge.restLine(dark: dark), pixelLength)
    let spill = CalloutEdge.spill(dark: dark, contrast: whole, reduceTransparency: reduceTransparency)
    let toneChange = Animation.smooth(duration: CalloutEdge.toneChange)
    content
      .background {
        if spill > 0, frame.lit > 0 {
          // Flattened under its opacity, so that alone changes and the blur is not made again.
          breathing(style.reach) {
            EdgeSpill(style: style).compositingGroup().animation(toneChange, value: style.tone)
          }
          .opacity(spill * frame.lit)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
      }
      .overlay {
        ZStack {
          style.shape.strokeBorder(rest.color, lineWidth: rest.width)
          if frame.lit > 0 {
            breathing(CalloutEdge.Reach(top: 0, sides: 0, bottom: 0)) {
              EdgeLight(style: style, spread: frame.spread, contrast: whole)
                .animation(toneChange, value: style.tone)
            }
            .opacity(frame.lit)
          }
          if frame.light > 0 {
            TravellingLight(cornerRadius: style.radius, head: frame.head, color: style.tone.highlight.color)
              .opacity(frame.light)
          }
        }
        .animation(toneChange, value: style.tone)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
      .offset(y: frame.offset)
  }

  /// `reach` is how far what it draws goes past its own frame.
  @ViewBuilder private func breathing(
    _ reach: CalloutEdge.Reach, @ViewBuilder _ light: () -> some View
  ) -> some View {
    if let breath {
      let light = light()
      BreathingLight(from: breath.from, isMoving: breath.isMoving) { light.padding(reach.insets) }
        .padding(reach.insets.negated)
    } else {
      light()
    }
  }
}

extension CalloutEdge.Reach {
  fileprivate var insets: EdgeInsets { .init(top: top, leading: sides, bottom: bottom, trailing: sides) }
}

extension EdgeInsets {
  fileprivate var negated: EdgeInsets {
    .init(top: -top, leading: -leading, bottom: -bottom, trailing: -trailing)
  }
}

extension CalloutEdgeStyle {
  /// The tone's line from the card's top to its bottom.
  fileprivate func falling(contrast: Bool) -> LinearGradient {
    LinearGradient(
      stops: [0, 0.5, 1].map {
        Gradient.Stop(
          color: tone.line.color.opacity(CalloutEdge.strength(at: $0, contrast: contrast)), location: $0)
      }, startPoint: .top, endPoint: .bottom)
  }
}

/// The coloured line, 1 pt inside the card's edge, and the light on its top.
private struct EdgeLight: View {
  let style: CalloutEdgeStyle
  let spread: Double
  let contrast: Bool

  /// Where on the top edge the light is brightest, and how far from there it is gone, as shares of the width.
  static let brightest = 0.24
  static let fades = 0.5

  var body: some View {
    let spread = max(spread, 0.01)
    let color = style.tone.highlight.color
    ZStack {
      style.shape.strokeBorder(style.falling(contrast: contrast), lineWidth: 1)
      style.shape
        .strokeBorder(
          LinearGradient(
            stops: [
              .init(color: color.opacity(1 - Self.brightest / Self.fades), location: 0),
              .init(color: color, location: Self.brightest * spread),
              .init(color: color.opacity(0), location: (Self.brightest + Self.fades) * spread),
            ], startPoint: .leading, endPoint: .trailing), lineWidth: 1
        )
        .opacity(CalloutEdge.highlight(contrast: contrast))
        .mask(alignment: .top) {
          LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
            .frame(height: style.radius)
        }
    }
  }
}

/// The line's light outside the card, at full strength. The card's fill covers what is under it.
private struct EdgeSpill: View {
  let style: CalloutEdgeStyle
  static let blur: CGFloat = 6
  /// How far the cut at the reach's end takes to fade.
  static let fade: CGFloat = 4

  var body: some View {
    let reach = style.reach
    style.shape.fill(style.falling(contrast: false))
      .blur(radius: Self.blur)
      // Before the mask, whose frame is the reach: a mask is cut to what it masks.
      .padding(reach.insets)
      .mask {
        RoundedRectangle(cornerRadius: style.radius + reach.sides - Self.fade, style: style.corners)
          .padding(Self.fade / 2)
          .blur(radius: Self.fade / 4)
      }
      .padding(reach.insets.negated)
  }
}

/// Keeps when the card came on screen and when it stopped asking, and draws the frame for the time a
/// `TimelineView` gives, at the cadence the moment needs. One timeline throughout, paused when still,
/// so a change of cadence never rebuilds the card.
private struct CalloutEdgeModifier: ViewModifier {
  let arrival: Arrival?
  let watched: CalloutEdgeTimes.Watched
  let style: CalloutEdgeStyle
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.sidebarShown) private var sidebarShown
  @State private var times: CalloutEdgeTimes
  /// Whether the card can be seen, its list apart: the Mac's window, or iOS's row on screen. It only stops
  /// the drawing; the times go on, so a row that comes back is where it would have been.
  /// On iOS nothing is on screen until its row says so: a list makes the next row before it is scrolled to.
  #if os(macOS)
    @State private var visible = true
  #else
    @State private var visible = false
  #endif
  /// The last moment one of the edge's phases ended (the line in, the lap, the release), or iOS's row came
  /// back on screen: a paused timeline draws no earlier than this, so a card that goes still shows where
  /// the phase ended.
  @State private var settledAt = Date.distantPast

  init(arrival: Arrival?, watched: CalloutEdgeTimes.Watched, style: CalloutEdgeStyle) {
    self.arrival = arrival
    self.watched = watched
    self.style = style
    _times = State(initialValue: CalloutEdgeTimes(watched, now: Date()))
  }

  func body(content: Content) -> some View {
    let now = max(Date(), settledAt)
    let seen = visible && sidebarShown && watched.presence.inFront
    let cadence = CalloutEdge.cadence(
      sinceShown: now.timeIntervalSince(times.shownAt), arrivalElapsed: arrivalElapsed(at: now),
      laps: arrival?.laps ?? false,
      asksForAttention: watched.asks,
      sinceAcknowledged: times.acknowledgedAt.map { now.timeIntervalSince($0) },
      reduceMotion: reduceMotion, visible: seen)
    TimelineView(.animation(minimumInterval: nil, paused: cadence == .still)) { context in
      content.modifier(
        CalloutEdgeDrawing(
          frame: frame(at: max(context.date, settledAt)), style: style,
          breath: reduceMotion
            ? nil : (times.breathesFrom, visible && sidebarShown && !watched.presence.covered)))
    }
    // Wakes once at the next phase's end, so the cadence is read again; no timer otherwise.
    .task(id: nextChange(after: now)) {
      guard let deadline = nextChange(after: now) else { return }
      try? await Task.sleep(for: .seconds(max(deadline.timeIntervalSinceNow, 0)))
      guard !Task.isCancelled else { return }
      // Never back: a row that came on screen since has moved it on to then.
      settledAt = max(settledAt, deadline)
    }
    .onChange(of: watched) { old, new in times.note(new, after: old, now: Date()) }
    #if os(macOS)
      .background {
        WindowVisibility(visible: $visible).frame(width: 0, height: 0).accessibilityHidden(true)
      }
    #else
      // A row's own: it fires when the row is scrolled away and when a thread is pushed over the list.
      // A phase can have ended meanwhile, with the task that wakes for it stopped too: the edge draws no
      // earlier than now.
      .onAppear {
        visible = true
        settledAt = Date()
      }
      .onDisappear { visible = false }
    #endif
  }

  /// Seconds since the arrival, while it lasts.
  private func arrivalElapsed(at date: Date) -> TimeInterval? {
    guard let arrival else { return nil }
    let elapsed = date.timeIntervalSince(arrival.at)
    return elapsed < Arrival.lifetime ? elapsed : nil
  }

  private func frame(at date: Date) -> CalloutEdgeFrame {
    CalloutEdgeFrame(
      sinceShown: date.timeIntervalSince(times.shownAt), arrivalElapsed: arrivalElapsed(at: date),
      laps: arrival?.laps ?? false,
      sinceAcknowledged: times.acknowledgedAt.map { date.timeIntervalSince($0) },
      reduceMotion: reduceMotion, spreadFrom: times.spreadFrom)
  }

  /// None while the list is not in front, where nothing is redrawn.
  private func nextChange(after now: Date) -> Date? {
    guard watched.presence.inFront else { return nil }
    return CalloutEdge.nextChange(
      after: now, shownAt: times.shownAt, arrival: arrival, acknowledgedAt: times.acknowledgedAt)
  }
}

#if os(macOS)
  /// Whether the window this view is in can be seen: AppKit's occlusion state, which turns off while
  /// the window is minimised, its app hidden, it is wholly covered by other windows, on another Space,
  /// or the display sleeps. Told by notification, never polled.
  private struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> Observer { Observer(report: report) }
    func updateNSView(_ view: Observer, context: Context) { view.report = report }

    private var report: (Bool) -> Void {
      let binding = $visible
      return { if binding.wrappedValue != $0 { binding.wrappedValue = $0 } }
    }

    final class Observer: NSView {
      var report: (Bool) -> Void

      init(report: @escaping (Bool) -> Void) {
        self.report = report
        super.init(frame: .zero)
      }
      required init?(coder: NSCoder) { nil }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let window {
          NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(
          self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification,
          object: window)
        occlusionChanged()
      }

      @objc private func occlusionChanged() {
        let visible = window?.occlusionState.contains(.visible) ?? true
        // After the update that moved the view, never during it.
        DispatchQueue.main.async { [report] in report(visible) }
      }
    }
  }
#endif
