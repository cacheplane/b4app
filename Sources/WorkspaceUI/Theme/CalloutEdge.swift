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
/// the edge twice; the attention line and shadow then hold, and from 8 s they breathe, 18% deep on a 6 s
/// cycle that every card shares, until the owner opens the thread and the edge eases back to rest.
struct CalloutEdgeFrame: Equatable {
  /// The arrival's slide, points below its place.
  var offset: CGFloat
  /// The attention line's opacity, 0 to `lineLight` or `lineDark`.
  var line: Double
  /// The attention shadow's strength, 0 to 1.
  var shadow: Double
  /// The travelling light's strength, 0 to 1.
  var light: Double
  /// Laps the light has travelled, 0 to 2.
  var head: Double

  /// The attention line's ink, in light and in dark.
  static let lineLight = 0.32
  static let lineDark = 0.37
  /// The breath begins 8 s after the card came on screen and eases in over 6 s.
  static let breathStart: TimeInterval = 8
  static let breathEase: TimeInterval = 6
  /// One breath, and how far the line and shadow dim at its low point.
  static let breathPeriod: TimeInterval = 6
  static let breathDepth = 0.18
  /// How long the edge takes to ease back to rest once the card stops asking.
  static let release: TimeInterval = 0.45
  /// How long the line and shadow take to come up on a card that did not lap.
  static let lineIn: TimeInterval = 0.5
  /// A lapping card's shadow comes up as the second lap ends: from 2.9 s over 0.8 s.
  static let settleFrom: TimeInterval = 2.9
  static let settleOver: TimeInterval = 0.8

  /// A card at rest: what a card draws once it no longer asks.
  static let rest = CalloutEdgeFrame(offset: 0, line: 0, shadow: 0, light: 0, head: 0)

  init(offset: CGFloat, line: Double, shadow: Double, light: Double, head: Double) {
    self.offset = offset
    self.line = line
    self.shadow = shadow
    self.light = light
    self.head = head
  }

  /// - sinceShown: seconds since this card came on screen.
  /// - arrivalElapsed: seconds since the thread's arrival, nil when it did not arrive (first load, a
  ///   filter change, a card brought back) or its arrival is over.
  /// - laps: whether this arrival's light laps (only one does at a time).
  /// - sinceAcknowledged: nil while the card asks for attention; else seconds since it stopped.
  /// - clock: seconds on the one clock every card breathes on.
  init(
    sinceShown: TimeInterval, arrivalElapsed: TimeInterval?, laps: Bool,
    sinceAcknowledged: TimeInterval?, clock: TimeInterval, dark: Bool, reduceMotion: Bool
  ) {
    let strength = sinceAcknowledged.map { min(max(1 - $0 / Self.release, 0), 1) } ?? 1
    let breath: Double
    if reduceMotion {
      breath = 1
    } else {
      let ease = min(max((sinceShown - Self.breathStart) / Self.breathEase, 0), 1)
      let wave = 0.5 - 0.5 * cos(2 * .pi * clock / Self.breathPeriod)
      breath = 1 - Self.breathDepth * ease * wave
    }
    // Under Reduce Motion the line and shadow are at strength from the first frame.
    let shown = reduceMotion ? 1 : min(max(sinceShown, 0) / Self.lineIn, 1)
    line = (dark ? Self.lineDark : Self.lineLight) * shown * breath * strength
    let settling: Double
    if let arrivalElapsed, laps, !reduceMotion {
      settling = min(max((arrivalElapsed - Self.settleFrom) / Self.settleOver, 0), 1)
    } else {
      settling = shown
    }
    shadow = settling * breath * strength
    let trace =
      arrivalElapsed.map { ArrivalTraceFrame(elapsed: $0, laps: laps, reduceMotion: reduceMotion) } ?? .rest
    offset = trace.offset
    light = trace.light * strength
    head = trace.head
  }
}

enum CalloutEdge {
  /// How often a card's edge is drawn anew.
  enum Cadence: Equatable { case everyFrame, twelveASecond, still }

  /// How long an arrival is drawn every frame: through its laps and its shadow settling.
  static let travel: TimeInterval = CalloutEdgeFrame.settleFrom + CalloutEdgeFrame.settleOver

  /// Every frame only while something travels: the arrival's 0.5 s slide (whether or not the card
  /// asks), a lapping arrival's 3.7 s unless a release has already finished, a release under way, or the
  /// line coming up; never an arrival under Reduce Motion, where nothing slides or laps. Twelve a second
  /// while the card asks and breathes; otherwise, and whenever the card cannot be seen, still.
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
    return sinceShown < CalloutEdgeFrame.lineIn ? .everyFrame : .twelveASecond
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

  /// The attention shadow at full strength: in light, black 10% with radius 5, 2 pt down; in dark,
  /// white 8% with radius 4.5.
  static func shadow(dark: Bool) -> (color: Color, opacity: Double, radius: CGFloat, y: CGFloat) {
    dark ? (.white, 0.08, 4.5, 0) : (.black, 0.10, 5, 2)
  }
}

/// When a card's edge began and when it stopped asking, from what the card asks and whether its list is in
/// front. A pure value: the two can change in one update or in two, in either order, and it ends the same.
struct CalloutEdgeTimes: Equatable {
  /// What moves the times, watched as one value so a change of both is seen as one.
  struct Watched: Equatable {
    var asks: Bool
    var presence: ListPresence
  }

  /// When the line began to come up: the hold and the breath count from it.
  private(set) var shownAt: Date
  /// When the card stopped asking, nil while it asks; long ago for a card that came on screen not asking
  /// or stopped while its list was away, so it draws at rest.
  private(set) var acknowledgedAt: Date?
  /// The line began while the list was away, so it begins again when the list comes back.
  private var unseen: Bool

  init(_ first: Watched, now: Date) {
    shownAt = now
    acknowledgedAt = first.asks ? nil : .distantPast
    unseen = !first.presence.inFront
  }

  mutating func note(_ new: Watched, after old: Watched, now: Date) {
    // A return is told by `since` too: the list can go and come back between two updates.
    let stayed =
      old.presence.inFront && new.presence.inFront && old.presence.since == new.presence.since
    if new.asks != old.asks {
      if new.asks {
        // Asking again: the line comes up anew.
        acknowledgedAt = nil
        shownAt = now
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
      unseen = false
    }
  }
}

extension View {
  /// A card's edge, live: its arrival's laps, the hold and the breath while it asks for attention, and
  /// the release when it stops. Apply it to the view that draws the card's fill on its own frame; the
  /// shape is a continuous rounded rectangle of `radius`. It draws the card's one edge line, the rest
  /// line giving way to the attention line as it comes up; the card's own shadows are left as they
  /// are, and the attention shadow adds to them. While `presence` is not in front, the window is not
  /// visible or its sidebar is hidden (the Mac), or the card's row is off screen (iOS), nothing is redrawn.
  func calloutEdge(
    arrival: Arrival?, asksForAttention: Bool, radius: CGFloat, presence: ListPresence = ListPresence()
  ) -> some View {
    modifier(
      CalloutEdgeModifier(
        arrival: arrival, watched: CalloutEdgeTimes.Watched(asks: asksForAttention, presence: presence),
        radius: radius))
  }

  /// A card's edge at one given moment, with no clock.
  func calloutEdge(frame: CalloutEdgeFrame, radius: CGFloat) -> some View {
    modifier(CalloutEdgeDrawing(frame: frame, radius: radius))
  }
}

/// Draws one frame on the card's shape: the attention shadow under the card, the edge line (one device
/// pixel, inset) and the travelling light over it, and the arrival's slide. The edge is one line: the
/// rest line fades out as the attention line comes up, so at the hold it is ink at the attention
/// line's strength over the fill, never the two stacked.
private struct CalloutEdgeDrawing: ViewModifier {
  let frame: CalloutEdgeFrame
  let radius: CGFloat
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.pixelLength) private var pixelLength

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let dark = colorScheme == .dark
    let shadow = CalloutEdge.shadow(dark: dark)
    let full = dark ? CalloutEdgeFrame.lineDark : CalloutEdgeFrame.lineLight
    let attention = min(max(frame.line / full, 0), 1)
    content
      // Flattened, so the shadow is the card's outline alone (cast by its opaque fill), never one per
      // line of text.
      .compositingGroup()
      .shadow(
        color: shadow.color.opacity(shadow.opacity * frame.shadow), radius: shadow.radius, y: shadow.y
      )
      .overlay {
        ZStack {
          shape.strokeBorder(CalloutEdge.restLine(dark: dark).opacity(1 - attention), lineWidth: pixelLength)
          shape.strokeBorder(LLA.Color.ink.opacity(frame.line), lineWidth: pixelLength)
          if frame.light > 0 {
            TravellingLight(cornerRadius: radius, head: frame.head).opacity(frame.light)
          }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
      .offset(y: frame.offset)
  }
}

/// Keeps when the card came on screen and when it stopped asking, and draws the frame for the time a
/// `TimelineView` gives, at the cadence the moment needs. One timeline throughout, paused when still,
/// so a change of cadence never rebuilds the card.
private struct CalloutEdgeModifier: ViewModifier {
  let arrival: Arrival?
  let watched: CalloutEdgeTimes.Watched
  let radius: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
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

  init(arrival: Arrival?, watched: CalloutEdgeTimes.Watched, radius: CGFloat) {
    self.arrival = arrival
    self.watched = watched
    self.radius = radius
    _times = State(initialValue: CalloutEdgeTimes(watched, now: Date()))
  }

  func body(content: Content) -> some View {
    let now = max(Date(), settledAt)
    let cadence = CalloutEdge.cadence(
      sinceShown: now.timeIntervalSince(times.shownAt), arrivalElapsed: arrivalElapsed(at: now),
      laps: arrival?.laps ?? false,
      asksForAttention: watched.asks,
      sinceAcknowledged: times.acknowledgedAt.map { now.timeIntervalSince($0) },
      reduceMotion: reduceMotion, visible: visible && sidebarShown && watched.presence.inFront)
    TimelineView(
      .animation(minimumInterval: cadence == .twelveASecond ? 1.0 / 12 : nil, paused: cadence == .still)
    ) { context in
      content.calloutEdge(frame: frame(at: max(context.date, settledAt)), radius: radius)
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
      clock: date.timeIntervalSinceReferenceDate, dark: colorScheme == .dark, reduceMotion: reduceMotion)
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
