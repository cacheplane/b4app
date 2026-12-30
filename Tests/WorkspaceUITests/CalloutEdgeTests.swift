import Foundation
import SwiftUI
import Testing

@testable import WorkspaceUI

/// A card's edge as a pure function of time: the arrival's laps, the hold, the breath and the release.
@MainActor struct CalloutEdgeTests {
  private static func frame(
    sinceShown: TimeInterval, arrivalElapsed: TimeInterval? = nil, laps: Bool = true,
    sinceAcknowledged: TimeInterval? = nil, reduceMotion: Bool = false
  ) -> CalloutEdgeFrame {
    CalloutEdgeFrame(
      sinceShown: sinceShown, arrivalElapsed: arrivalElapsed, laps: laps,
      sinceAcknowledged: sinceAcknowledged, reduceMotion: reduceMotion)
  }

  private static func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
  private static func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(Double(a - b)) < 1e-9 }

  @Test func aCardThatDidNotArriveGoesStraightToTheHold() {
    let edge = Self.frame(sinceShown: 2)
    #expect(Self.near(edge.offset, 0))
    #expect(Self.near(edge.light, 0))
    #expect(Self.near(edge.head, 0))
    #expect(Self.near(edge.lit, 1))
  }

  @Test func theLineFadesUpOverHalfASecond() {
    #expect(Self.near(Self.frame(sinceShown: 0).lit, 0))
    #expect(Self.near(Self.frame(sinceShown: 0.25).lit, 0.5))
    #expect(Self.near(Self.frame(sinceShown: 0.5).lit, 1))
  }

  @Test func anArrivalLapsTwiceThenHolds() {
    let halfway = Self.frame(sinceShown: 1.75, arrivalElapsed: 1.75)
    #expect(Self.near(halfway.head, 1))
    #expect(Self.near(halfway.light, 1))
    let lapped = Self.frame(sinceShown: 3.5, arrivalElapsed: 3.5)
    #expect(Self.near(lapped.head, 2))
    #expect(Self.near(lapped.light, 0))
    let held = Self.frame(sinceShown: 5, arrivalElapsed: 5)
    #expect(Self.near(held.light, 0))
    #expect(Self.near(held.lit, 1))
    #expect(Self.near(held.offset, 0))
  }

  @Test func theShadowSettlesAsTheLapEnds() {
    #expect(Self.near(Self.frame(sinceShown: 1, arrivalElapsed: 1).lit, 0))
    #expect(Self.near(Self.frame(sinceShown: 2.9, arrivalElapsed: 2.9).lit, 0))
    #expect(Self.near(Self.frame(sinceShown: 3.3, arrivalElapsed: 3.3).lit, 0.5))
    #expect(Self.near(Self.frame(sinceShown: 3.7, arrivalElapsed: 3.7).lit, 1))
  }

  @Test func aSecondArrivalSlidesInWithoutALap() {
    for sinceShown in [0.1, 0.25, 2.0] {
      let edge = Self.frame(sinceShown: sinceShown, arrivalElapsed: 0.1, laps: false)
      #expect(edge.offset > 0)
      #expect(Self.near(edge.light, 0))
      #expect(Self.near(edge.head, 0))
      #expect(Self.near(edge.lit, min(sinceShown / 0.5, 1)), "sinceShown \(sinceShown)")
    }
  }

  /// The first breath begins 8 to 14 s after the card, with the breath every other card is at.
  @Test func everyCardBreathesOnOneClock() {
    for shown in [0.0, 1, 2.5, 3.999, 4, 4.75, 123_456.5] {
      let shownAt = Date(timeIntervalSinceReferenceDate: shown)
      let start = CalloutEdgeBreath.start(shownAt: shownAt)
      let wait = start.timeIntervalSince(shownAt)
      #expect(wait >= 8 && wait < 14, "\(shown)")
      #expect(start.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) == 0, "\(shown)")
    }
    #expect(CalloutEdgeBreath.depth == 0.18)
  }

  /// The coloured line comes up with the spill, as the second lap ends: the light that travelled is the
  /// light that stays.
  @Test func theLineWaitsForTheLaps() {
    #expect(Self.near(Self.frame(sinceShown: 1, arrivalElapsed: 1).lit, 0))
    #expect(Self.near(Self.frame(sinceShown: 3.3, arrivalElapsed: 3.3).lit, 0.5))
    #expect(Self.near(Self.frame(sinceShown: 3.3, arrivalElapsed: 3.3).spread, 0.5))
    #expect(Self.near(Self.frame(sinceShown: 3.7, arrivalElapsed: 3.7).spread, 1))
  }

  @Test func lightFallsFromAbove() {
    #expect(CalloutEdge.strength(at: 0, contrast: false) == 1)
    #expect(CalloutEdge.strength(at: 0.5, contrast: false) == 0.38)
    #expect(CalloutEdge.strength(at: 1, contrast: false) == 0.14)
    #expect(CalloutEdge.strength(at: 1, contrast: true) == 1)
  }

  @Test func moreContrastLeavesTheLineItsOwnColour() {
    #expect(CalloutEdge.highlight(contrast: false) == 1)
    #expect(CalloutEdge.highlight(contrast: true) == 0)
  }

  @Test func theSpillGivesWay() {
    #expect(CalloutEdge.spill(dark: true, contrast: false, reduceTransparency: false) == 0.5)
    #expect(CalloutEdge.spill(dark: false, contrast: false, reduceTransparency: false) == 0.3)
    #expect(CalloutEdge.spill(dark: true, contrast: true, reduceTransparency: false) == 0)
    #expect(CalloutEdge.spill(dark: true, contrast: false, reduceTransparency: true) == 0)
  }

  @Test func openingTheThreadReleasesInUnderHalfASecond() {
    let halfway = Self.frame(sinceShown: 2, sinceAcknowledged: 0.225)
    #expect(Self.near(halfway.lit, 0.5))
    let released = Self.frame(sinceShown: 2, sinceAcknowledged: 0.45)
    #expect(Self.near(released.lit, 0))
    let later = Self.frame(sinceShown: 2, sinceAcknowledged: 60)
    #expect(Self.near(later.lit, 0))
    // Mid-lap, the light fades with the line.
    let lapping = Self.frame(sinceShown: 1.75, arrivalElapsed: 1.75, sinceAcknowledged: 0.225)
    #expect(Self.near(lapping.light, 0.5))
  }

  @Test func underReduceMotionNothingMoves() {
    for elapsed in [0.0, 0.1, 0.25, 1.75, 3.3, 5, 9.5] {
      let edge = Self.frame(sinceShown: elapsed, arrivalElapsed: elapsed, reduceMotion: true)
      #expect(Self.near(edge.offset, 0), "arrival \(elapsed)")
      #expect(Self.near(edge.light, 0), "arrival \(elapsed)")
      #expect(Self.near(edge.head, 0), "arrival \(elapsed)")
    }
    // At strength from the first frame: the line does not fade up either.
    for sinceShown in [0, 0.1, 0.5, 2, 11, 20, 300] {
      #expect(Self.near(Self.frame(sinceShown: sinceShown, reduceMotion: true).lit, 1), "\(sinceShown)")
    }
    // A lapping arrival does not hold the shadow back either.
    #expect(Self.near(Self.frame(sinceShown: 1, arrivalElapsed: 1, reduceMotion: true).lit, 1))
  }

  @Test func theCadenceIsEveryFrameOnlyWhileSomethingTravels() {
    func cadence(
      shown: TimeInterval = 20, arrival: TimeInterval? = nil, laps: Bool = true, asking: Bool = true,
      acknowledged: TimeInterval? = nil, reduceMotion: Bool = false, visible: Bool = true
    ) -> CalloutEdge.Cadence {
      CalloutEdge.cadence(
        sinceShown: shown, arrivalElapsed: arrival, laps: laps, asksForAttention: asking,
        sinceAcknowledged: acknowledged, reduceMotion: reduceMotion, visible: visible)
    }
    #expect(cadence(arrival: 1) == .everyFrame)
    #expect(cadence(arrival: 3.6) == .everyFrame)
    #expect(cadence(arrival: 3.7) == .still)
    #expect(cadence() == .still)
    #expect(cadence(reduceMotion: true) == .still)
    #expect(cadence(asking: false, acknowledged: 0.2) == .everyFrame)
    #expect(cadence(asking: false, acknowledged: 1) == .still)
    #expect(cadence(asking: false, acknowledged: 0.45) == .still)
    // (a) The arrival's slide plays whether or not the card asks: every frame for its 0.5 s.
    #expect(cadence(arrival: 0.2, laps: false, asking: false, acknowledged: 5) == .everyFrame)
    #expect(cadence(arrival: 0.6, laps: false, asking: false, acknowledged: 5) == .still)
    // (b) A lap is every frame only while it has something to draw: once a release has finished it is
    // still, even inside its 3.7 s.
    #expect(cadence(arrival: 2, asking: false, acknowledged: 0.2) == .everyFrame)
    #expect(cadence(arrival: 2, asking: false, acknowledged: 0.5) == .still)
    #expect(cadence(arrival: 2, laps: false) == .still)
    // (c) A release, under Reduce Motion too: it is opacity, not motion.
    #expect(cadence(asking: false, acknowledged: 0.2, reduceMotion: true) == .everyFrame)
    // (d) While the line comes up, with motion on.
    #expect(cadence(shown: 0.2) == .everyFrame)
    #expect(cadence(shown: 0.5) == .still)
    #expect(cadence(shown: 0.2, asking: false, acknowledged: 5) == .still)
    #expect(cadence(shown: 0.2, reduceMotion: true) == .still)
    // Never every frame for an arrival under Reduce Motion.
    for arrival in [0.1, 0.4, 1, 3.6] {
      #expect(cadence(shown: arrival, arrival: arrival, reduceMotion: true) == .still, "\(arrival)")
    }
    // A window that is not visible draws nothing new, whatever else holds.
    #expect(cadence(arrival: 1, visible: false) == .still)
    #expect(cadence(visible: false) == .still)
    #expect(cadence(asking: false, acknowledged: 0.2, visible: false) == .still)
    #expect(cadence(shown: 0.2, visible: false) == .still)
  }

  /// Every moment the cadence can change is one the live edge wakes for: the line's end, the slide's,
  /// the lap's and the release's.
  @Test func theEdgeWakesAtEveryChangeOfCadence() {
    let shown = Date(timeIntervalSince1970: 1_000)
    let arrival = Arrival(threadId: "t", at: shown.addingTimeInterval(0.2), laps: true)
    let acknowledged = shown.addingTimeInterval(1)
    func next(after seconds: TimeInterval) -> TimeInterval? {
      CalloutEdge.nextChange(
        after: shown.addingTimeInterval(seconds), shownAt: shown, arrival: arrival,
        acknowledgedAt: acknowledged
      )
      .map { ($0.timeIntervalSince(shown) * 1000).rounded() / 1000 }
    }
    #expect(next(after: 0) == 0.5)
    #expect(next(after: 0.6) == 0.7)
    #expect(next(after: 0.8) == 1.45)
    #expect(next(after: 1.5) == 3.9)
    #expect(next(after: 4) == nil)
  }

  // MARK: While the list is covered or the app is away

  private static let start = Date(timeIntervalSince1970: 1_000)
  private static func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
  private static let covered = ListPresence(onScreen: false, compact: true)
  private static let inactive = ListPresence(active: false)

  @Test func theMacsPresenceIsAlwaysInFront() {
    let presence = ListPresence()
    #expect(presence.inFront)
    #expect(presence.since == nil)
    #expect(EnvironmentValues().listPresence == presence)
    let arrival = Arrival(threadId: "t", at: Self.start, laps: true)
    #expect(arrival.shown(by: presence) == arrival)
  }

  /// A thread closing or the app coming back each bring the list back, and the time is the later one's:
  /// one of them alone, with the other still away, does not.
  @Test func theListIsBackOnlyWhenBothAre() {
    var presence = ListPresence(compact: true)
    presence.update(onScreen: false, now: Self.at(1))
    #expect(presence == Self.covered)
    presence.update(active: false, now: Self.at(2))
    presence.update(onScreen: true, now: Self.at(3))
    #expect(presence == ListPresence(compact: true, active: false))
    presence.update(active: true, now: Self.at(4))
    #expect(presence == ListPresence(compact: true, since: Self.at(4)))
    presence.update(onScreen: true, active: true, now: Self.at(5))
    #expect(
      presence == ListPresence(compact: true, since: Self.at(4)), "Saying the same again is not a return")
    presence.update(onScreen: false, now: Self.at(6))
    #expect(presence.covered && presence.since == Self.at(4), "Leaving keeps the last return")
    presence.update(onScreen: true, now: Self.at(7))
    #expect(presence == ListPresence(compact: true, since: Self.at(7), uncoveredAt: Self.at(7)))
  }

  /// A window widened with a thread open puts the list beside it: the list is back, held no longer,
  /// whether its return to the screen is told before the width or after it.
  @Test func aWiderWindowUncoversTheList() {
    var presence = Self.covered
    presence.update(compact: true, now: Self.at(2))
    #expect(presence == Self.covered, "A narrow window's thread still covers it")
    var shownFirst = presence
    presence.update(compact: false, now: Self.at(3))
    #expect(!presence.covered && presence.since == Self.at(3))
    presence.update(onScreen: true, now: Self.at(4))
    #expect(presence == ListPresence(since: Self.at(3)), "A list already in front does not come back")
    shownFirst.update(onScreen: true, now: Self.at(3))
    shownFirst.update(compact: false, now: Self.at(4))
    #expect(shownFirst == presence)
  }

  /// A wide window can hide its list. Narrowed, its thread covers the list, until Back shows it.
  @Test func aListHiddenBeforeTheWindowNarrowsIsCovered() {
    var presence = ListPresence()
    presence.update(onScreen: false, now: Self.at(1))
    #expect(!presence.covered)
    presence.update(compact: true, now: Self.at(2))
    #expect(presence.covered && !presence.inFront && presence.since == nil)
    presence.update(onScreen: true, now: Self.at(3))
    #expect(presence.inFront && presence.since == Self.at(3))
  }

  @Test func aWideListIsNeverCovered() {
    var presence = ListPresence()
    presence.update(compact: false, now: Self.at(1))
    for (index, onScreen) in [false, true, false].enumerated() {
      presence.update(onScreen: onScreen, now: Self.at(Double(index + 2)))
      #expect(!presence.covered && presence.inFront)
    }
    #expect(presence.since == nil, "Hiding the sidebar and showing it is no return")
  }

  /// The app coming back in front, or a wider window, is not Back.
  @Test func onlyBackUncoversTheListForAMoment() {
    var presence = ListPresence(compact: true)
    presence.update(active: false, now: Self.at(1))
    presence.update(active: true, now: Self.at(2))
    #expect(presence.since == Self.at(2) && !presence.uncovered(within: 0.5, now: Self.at(2)))
    presence.update(onScreen: false, now: Self.at(3))
    var (widened, shownFirst) = (presence, presence)
    widened.update(compact: false, now: Self.at(4))
    widened.update(onScreen: true, now: Self.at(4))
    #expect(!widened.uncovered(within: 0.5, now: Self.at(4)))
    shownFirst.update(onScreen: true, now: Self.at(4))
    shownFirst.update(compact: false, now: Self.at(4))
    #expect(!shownFirst.uncovered(within: 0.5, now: Self.at(4)))
    presence.update(onScreen: true, now: Self.at(4))
    #expect(presence.uncovered(within: 0.5, now: Self.at(4)))
    #expect(presence.uncovered(within: 0.5, now: Self.at(4.4)))
    #expect(!presence.uncovered(within: 0.5, now: Self.at(4.5)))
    #expect(!presence.uncovered(within: 0.5, now: Self.at(1)), "The clock was set back")
  }

  /// For a moment after Back the phone's list is only brought up to date, and nothing in it eases, until
  /// the owner chooses to see something else. A later Back begins again.
  @Test func theOwnersOwnChangeEndsTheStillTimeAfterBack() {
    let motion = ListMotion()
    /// What the list reads: half a second, unless the layout harness says otherwise.
    let time = EnvironmentValues().listCatchUp
    #expect(time == 0.5)
    let chosen = ListChoices(filter: nil, collapsed: "", hidden: [:])
    var presence = ListPresence(compact: true)
    #expect(!motion.catchesUp(chosen, after: presence, within: time, now: Self.at(1)))
    presence.update(onScreen: false, now: Self.at(2))
    presence.update(onScreen: true, now: Self.at(3))
    #expect(motion.catchesUp(chosen, after: presence, within: time, now: Self.at(3)))
    #expect(motion.catchesUp(chosen, after: presence, within: time, now: Self.at(3.2)))

    var folded = chosen
    folded.collapsed = "project-1"
    #expect(
      !motion.catchesUp(folded, after: presence, within: time, now: Self.at(3.3)),
      "The owner folded a project")
    #expect(!motion.catchesUp(folded, after: presence, within: time, now: Self.at(3.4)))

    presence.update(onScreen: false, now: Self.at(5))
    presence.update(onScreen: true, now: Self.at(6))
    #expect(motion.catchesUp(folded, after: presence, within: time, now: Self.at(6.1)))
    #expect(!motion.catchesUp(folded, after: presence, within: time, now: Self.at(6.5)))
  }

  @Test func anArrivalWhileAwayDoesNotLap() {
    let arrival = Arrival(threadId: "t", at: Self.start, laps: true)
    #expect(arrival.shown(by: ListPresence(since: Self.at(1))) == nil)
    #expect(arrival.shown(by: ListPresence(since: Self.start)) == arrival)
    #expect(arrival.shown(by: ListPresence(since: Self.at(-1))) == arrival)
    for away in [Self.covered, Self.inactive, ListPresence(onScreen: false, compact: true, active: false)] {
      #expect(!away.inFront)
      #expect(arrival.shown(by: away) == nil)
      var back = away
      back.since = Self.at(-1)
      #expect(arrival.shown(by: back) == nil)
    }
  }

  @Test func aReleaseWhileAwayIsNotDrawn() {
    let now = Self.start
    #expect(CalloutEdge.releasedAt(now, presence: ListPresence(), wasInFront: true) == now)
    #expect(CalloutEdge.releasedAt(now, presence: ListPresence(since: Self.at(-60)), wasInFront: true) == now)
    #expect(CalloutEdge.releasedAt(now, presence: ListPresence(), wasInFront: false) == .distantPast)
    #expect(CalloutEdge.releasedAt(now, presence: Self.covered, wasInFront: true) == .distantPast)
    #expect(CalloutEdge.releasedAt(now, presence: Self.inactive, wasInFront: true) == .distantPast)
    let since = now.timeIntervalSince(.distantPast)
    #expect(Self.frame(sinceShown: 20, sinceAcknowledged: since) == .rest)
  }

  @Test func nothingIsRedrawnWhileTheListIsAway() {
    for presence in [Self.covered, Self.inactive] {
      func cadence(
        shown: TimeInterval = 20, arrival: TimeInterval? = nil, asking: Bool = true,
        acknowledged: TimeInterval? = nil
      ) -> CalloutEdge.Cadence {
        CalloutEdge.cadence(
          sinceShown: shown, arrivalElapsed: arrival, laps: true, asksForAttention: asking,
          sinceAcknowledged: acknowledged, reduceMotion: false, visible: presence.inFront)
      }
      #expect(cadence(shown: 1, arrival: 1) == .still)
      #expect(cadence() == .still)
      #expect(cadence(shown: 0.2) == .still)
      #expect(cadence(asking: false, acknowledged: 0.2) == .still)
    }
  }

  /// The edge's times after `steps`, each what one update of the card brings and when.
  private static func times(
    from first: CalloutEdgeTimes.Watched, _ steps: [(TimeInterval, CalloutEdgeTimes.Watched)]
  ) -> CalloutEdgeTimes {
    var times = CalloutEdgeTimes(first, now: start)
    var last = first
    for (seconds, next) in steps {
      times.note(next, after: last, now: at(seconds))
      last = next
    }
    return times
  }

  /// How lit an edge is at `seconds`.
  private static func lit(_ times: CalloutEdgeTimes, _ seconds: TimeInterval) -> Double {
    frame(times, seconds).lit
  }

  private static func frame(_ times: CalloutEdgeTimes, _ seconds: TimeInterval) -> CalloutEdgeFrame {
    let now = at(seconds)
    return CalloutEdgeFrame(
      sinceShown: now.timeIntervalSince(times.shownAt), arrivalElapsed: nil, laps: false,
      sinceAcknowledged: times.acknowledgedAt.map { now.timeIntervalSince($0) },
      reduceMotion: false, spreadFrom: times.spreadFrom)
  }

  /// A second request that comes while the first one's light still goes takes it up where it is.
  @Test(arguments: [0.3, 5.0, 40.0], [0.05, 0.2, 0.44, 2])
  func askingAgainNeverDipsTheLight(answered: TimeInterval, later: TimeInterval) {
    let (asks, rests) = (Self.watched(true, ListPresence()), Self.watched(false, ListPresence()))
    let again = answered + later
    let before = Self.times(from: asks, [(answered, rests)])
    let after = Self.times(from: asks, [(answered, rests), (again, asks)])
    #expect(abs(Self.lit(after, again) - Self.lit(before, again)) < 0.001)
    var last = Self.lit(after, again)
    for step in stride(from: 0.02, through: 0.6, by: 0.02) {
      let now = Self.lit(after, again + step)
      #expect(now >= last - 0.001, "\(step)")
      last = now
    }
    #expect(last == 1)
    if later < CalloutEdgeFrame.release {
      // The light on its top edge keeps its width.
      #expect(Self.frame(after, again).spread == Self.frame(before, again).spread)
    }
    // Taken up, it goes on breathing as it was; gone, it starts anew.
    let kept = after.breathesFrom == before.breathesFrom
    #expect(kept == (later < CalloutEdgeFrame.release))
  }

  private static func watched(_ asks: Bool, _ presence: ListPresence) -> CalloutEdgeTimes.Watched {
    CalloutEdgeTimes.Watched(asks: asks, presence: presence)
  }

  /// A card whose thread was opened from somewhere else while the list was away is at rest when the list
  /// returns, however the two changes reach the card.
  @Test func aCardOpenedElsewhereIsAtRestWhenTheListReturns() {
    let front = ListPresence()
    for away in [Self.covered, Self.inactive] {
      let back = ListPresence(since: Self.at(60))
      let orders: [(String, [(TimeInterval, CalloutEdgeTimes.Watched)])] = [
        ("together", [(30, Self.watched(true, away)), (60, Self.watched(false, back))]),
        (
          "the thread first",
          [(30, Self.watched(true, away)), (40, Self.watched(false, away)), (60, Self.watched(false, back))]
        ),
        (
          "the list first",
          [
            (30, Self.watched(true, away)), (60, Self.watched(true, back)),
            (60.02, Self.watched(false, back)),
          ]
        ),
        ("away and back unseen", [(60, Self.watched(false, back))]),
        ("away with it", [(30, Self.watched(false, away)), (60, Self.watched(false, back))]),
      ]
      for (name, steps) in orders {
        let times = Self.times(from: Self.watched(true, front), steps)
        #expect(times.acknowledgedAt == .distantPast, "\(name)")
        #expect(times.shownAt == Self.start, "\(name)")
      }
    }
  }

  /// Opening a card in front of the owner is released as it always was, and the list leaving during the
  /// release ends it.
  @Test func aCardOpenedInFrontIsReleased() {
    let front = ListPresence()
    let opened = Self.times(from: Self.watched(true, front), [(30, Self.watched(false, front))])
    #expect(opened.acknowledgedAt == Self.at(30))
    #expect(opened.shownAt == Self.start)
    let covered = Self.times(
      from: Self.watched(true, front),
      [(30, Self.watched(false, front)), (30.2, Self.watched(false, Self.covered))])
    #expect(covered.acknowledgedAt == .distantPast)
    // Long after the list came back it is the owner's own opening again.
    let back = ListPresence(since: Self.at(60))
    let later = Self.times(
      from: Self.watched(true, front),
      [
        (30, Self.watched(true, Self.covered)), (60, Self.watched(true, back)),
        (62, Self.watched(false, back)),
      ])
    #expect(later.acknowledgedAt == Self.at(62))
  }

  /// A card seen before the list left goes on where it was: no new line, hold or lap.
  @Test func aCardStillAskingWhenTheListReturnsGoesOn() {
    let back = ListPresence(since: Self.at(60))
    let times = Self.times(
      from: Self.watched(true, ListPresence()),
      [(30, Self.watched(true, Self.covered)), (60, Self.watched(true, back))])
    #expect(times.acknowledgedAt == nil)
    #expect(times.shownAt == Self.start)
  }

  /// A card that began asking while the list was away begins when the list returns, at the hold rather
  /// than already breathing.
  @Test func aCardThatBeganAskingWhileAwayBeginsWhenTheListReturns() {
    let back = ListPresence(since: Self.at(60))
    // It came on screen while the app was away.
    let new = Self.times(from: Self.watched(true, Self.inactive), [(60, Self.watched(true, back))])
    #expect(new.shownAt == Self.at(60))
    #expect(new.acknowledgedAt == nil)
    // It was there, at rest, and asked while the app was away, or in the update the list returned.
    let front = Self.watched(false, ListPresence())
    let asked = Self.times(
      from: front,
      [
        (30, Self.watched(false, Self.inactive)), (40, Self.watched(true, Self.inactive)),
        (60, Self.watched(true, back)),
      ])
    #expect(asked.shownAt == Self.at(60))
    #expect(asked.acknowledgedAt == nil)
    let together = Self.times(
      from: front, [(30, Self.watched(false, Self.covered)), (60, Self.watched(true, back))])
    #expect(together.shownAt == Self.at(60))
    #expect(together.acknowledgedAt == nil)
    // Away once more, it has been seen and goes on.
    let again = Self.times(
      from: Self.watched(true, Self.inactive),
      [
        (60, Self.watched(true, back)), (70, Self.watched(true, Self.inactive)),
        (80, Self.watched(true, ListPresence(since: Self.at(80)))),
      ])
    #expect(again.shownAt == Self.at(60))
  }

  /// The Mac's card, whose list never leaves: only what it asks moves its times.
  @Test func theMacsTimesFollowTheCardAlone() {
    let front = ListPresence()
    let first = Self.times(from: Self.watched(true, front), [])
    #expect(first.shownAt == Self.start)
    #expect(first.acknowledgedAt == nil)
    let atRest = Self.times(from: Self.watched(false, front), [])
    #expect(atRest.acknowledgedAt == .distantPast)
    let again = Self.times(
      from: Self.watched(true, front), [(5, Self.watched(false, front)), (9, Self.watched(true, front))])
    #expect(again.acknowledgedAt == nil)
    #expect(again.shownAt == Self.at(9))
  }

  /// The values `ArrivalTrackerTests` pins, so sharing the light's drawing changed nothing on a row.
  @Test func aRowsArrivalTraceIsUnchanged() {
    func at(_ t: TimeInterval) -> ArrivalTraceFrame {
      ArrivalTraceFrame(elapsed: t, laps: true, reduceMotion: false)
    }
    #expect(at(0) == ArrivalTraceFrame(offset: 12, hairline: 0, light: 0, head: 0))
    #expect(at(1.75) == ArrivalTraceFrame(offset: 0, hairline: 1, light: 1, head: 1))
    #expect(at(3.5) == ArrivalTraceFrame(offset: 0, hairline: 1, light: 0, head: 2))
    let nine = at(9)
    #expect(Self.near(nine.offset, 0))
    #expect(Self.near(nine.hairline, 1 / 1.5))
    #expect(Self.near(nine.light, 0))
    #expect(Self.near(nine.head, 2))
    #expect(at(10) == .rest)
    #expect(ArrivalTraceFrame.segment == 0.12)
  }
}

#if os(macOS)
  import AppKit
  import QuartzCore

  /// A lit edge in a window.
  @MainActor @Suite(.serialized) struct CalloutEdgeWindowTests {
    @Observable final class Card {
      var tone = CalloutEdge.Tone.asks
      var asks = true
      var presence = ListPresence()
    }

    private struct Probe: View {
      let card: Card
      var body: some View {
        Rectangle().fill(LLA.Color.surfaceRaised)
          .calloutEdge(
            arrival: nil, asksForAttention: card.asks,
            style: CalloutEdgeStyle(tone: card.tone, radius: 10, reach: .threadCard), presence: card.presence
          )
          .padding(20)
          // GitHub's Macs have Reduce Transparency on, and there a card has no light around it.
          .environment(\._accessibilityReduceTransparency, false)
      }
    }

    /// Under Control Center the app is not in front, and its list is still there to be seen.
    @Test func aCardBreathesOnlyWithTheAppInFront() async throws {
      SystemMotion.on()
      let card = Card()
      let screen = HostedScreen(
        Probe(card: card), size: CGSize(width: 240, height: 140), simulatesVisibleWindow: true)
      defer { screen.close() }
      try await screen.until("its light breathes") { LayerMotionTests.moving(screen).count == 2 }
      card.presence.update(active: false, now: .now)
      try await screen.until("it stands", timeout: .seconds(5)) { LayerMotionTests.moving(screen).isEmpty }
      card.presence.update(active: true, now: .now)
      try await screen.until("it breathes again") { LayerMotionTests.moving(screen).count == 2 }
    }

    /// Once its line is up a waiting card is drawn no more: the renderer dims its light and brings it back, the
    /// spill and the line together, 18% deep every 6 s from the first whole 6 s after 8.
    @Test func aWaitingCardBreathesByTheRenderer() async throws {
      SystemMotion.on()
      let card = Card()
      let hidden = HostedScreen(Probe(card: card), size: CGSize(width: 240, height: 140))
      defer { hidden.close() }
      let screen = HostedScreen(
        Probe(card: card), size: CGSize(width: 240, height: 140), simulatesVisibleWindow: true)
      defer { screen.close() }
      try await screen.until("its light breathes") { LayerMotionTests.moving(screen).count == 2 }
      let breaths = LayerMotionTests.moving(screen).compactMap {
        $0.animation(forKey: LayerMotion.key) as? CABasicAnimation
      }
      try #require(breaths.count == 2)
      for breath in breaths {
        #expect(breath.keyPath == "opacity" && breath.duration == 3 && breath.autoreverses)
        #expect(
          (breath.toValue as? Double).map { abs($0 - 0.82) < 1e-9 } == true && breath.repeatCount == .infinity
        )
        let wait = breath.beginTime - CACurrentMediaTime()
        let phase = (Date().timeIntervalSinceReferenceDate + wait).truncatingRemainder(dividingBy: 6)
        #expect(min(phase, 6 - phase) < 0.05, "\(phase)")
      }
      try await hidden.until("nothing in the hidden window") { LayerMotionTests.moving(hidden).isEmpty }
      card.asks = false
      try await screen.until("at rest") { LayerMotionTests.moving(screen).isEmpty }
    }

    /// With its list hidden the light stops where it is, not at full strength in one step.
    @Test func aLightThatStopsKeepsItsStrength() throws {
      let layer = CALayer()
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 40, height: 40), styleMask: [], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      window.contentView?.wantsLayer = true
      window.contentView?.layer?.addSublayer(layer)
      window.orderFrontRegardless()
      // Half a breath in: at its least.
      BreathingLight(from: .now.addingTimeInterval(-3), isMoving: true) { EmptyView() }.move(layer)
      CATransaction.flush()
      let least = try #require(layer.presentation()?.opacity)
      #expect(least < 0.9)
      BreathingLight(from: .now.addingTimeInterval(-3), isMoving: false) { EmptyView() }.move(layer)
      #expect(layer.animation(forKey: LayerMotion.key) == nil)
      #expect(abs(layer.opacity - least) < 0.03)
      BreathingLight(from: .now.addingTimeInterval(-3), isMoving: true) { EmptyView() }.move(layer)
      #expect(layer.animation(forKey: LayerMotion.key) != nil && layer.opacity == 1)
    }

    @Test func aWaitingCardIsStillUnderReduceMotion() async throws {
      let screen = HostedScreen(
        Probe(card: Card()).environment(\._accessibilityReduceMotion, true),
        size: CGSize(width: 240, height: 140), simulatesVisibleWindow: true)
      defer { screen.close() }
      try await Task.sleep(for: .milliseconds(700))
      screen.window.host.layoutSubtreeIfNeeded()
      #expect(LayerMotionTests.moving(screen).isEmpty)
    }

    /// A request whose thread then fails: the line goes from one colour to the other without going out.
    @Test func aLitCardChangesColourInPlace() async throws {
      let card = Card()
      let screen = HostedScreen(Probe(card: card), size: CGSize(width: 240, height: 140))
      defer { screen.close() }
      screen.window.appearance = NSAppearance(named: .darkAqua)
      func line() throws -> SidebarPixels.RGB {
        screen.window.host.layoutSubtreeIfNeeded()
        return try #require(
          SidebarPixels.rgb(of: screen.window.host, at: [CGPoint(x: 20.5, y: 45)]).first ?? nil)
      }
      func off(_ colour: SidebarPixels.RGB) -> Int {
        max(abs(colour.red - colour.green), abs(colour.blue - colour.green))
      }
      try await screen.until("the line") { (try? line()).map { $0.blue > $0.red + 60 } == true }
      try await Task.sleep(for: .milliseconds(600))
      let asks = try line()
      card.tone = .failed
      var least = 255
      var seen: Set<String> = []
      let end = ContinuousClock.now + .milliseconds(500)
      while ContinuousClock.now < end {
        let now = try line()
        least = min(least, max(now.red, now.blue))
        seen.insert(now.description)
        try await Task.sleep(for: .milliseconds(8))
      }
      let failed = try line()
      #expect(failed.red > failed.blue + 60, "\(failed)")
      #expect(seen.count > 2, "it turned at once: \(seen)")
      // The line's strongest component never falls much under what the two colours have between them.
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      let half = (min(asks.blue, failed.red) + max(fill.red, fill.blue)) / 2
      #expect(least > half, "\(asks) to \(failed), \(least) at the least; \(seen)")
    }
  }
#endif
