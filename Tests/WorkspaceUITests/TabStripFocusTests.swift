import Foundation
import Testing

@testable import WorkspaceUI

@Suite struct TabStripFocusTests {
  @Test func startsInFocusAndWaitsToRest() {
    let focus = TabStripFocus()
    #expect(focus.isFocused)
    #expect(focus.waits)
  }

  @Test func restsWhenTheLingerRunsOut() {
    var focus = TabStripFocus()
    focus.rest(after: focus.interaction)
    #expect(!focus.isFocused)
    #expect(!focus.waits)
  }

  @Test func aLaterInteractionVoidsAnEarlierRest() {
    var focus = TabStripFocus()
    let earlier = focus.interaction
    focus.wake()
    focus.rest(after: earlier)
    #expect(focus.isFocused)
    focus.rest(after: focus.interaction)
    #expect(!focus.isFocused)
  }

  @Test func wakingBringsARestedStripBack() {
    var focus = TabStripFocus()
    focus.rest(after: focus.interaction)
    focus.wake()
    #expect(focus.isFocused)
    #expect(focus.waits)
  }

  @Test func neverRestsUnderAFinger() {
    var focus = TabStripFocus()
    focus.rest(after: focus.interaction)
    focus.hold()
    #expect(focus.isFocused)
    #expect(!focus.waits)
    focus.rest(after: focus.interaction)
    #expect(focus.isFocused)
  }

  @Test func releasingStartsTheLingerOver() {
    var focus = TabStripFocus()
    focus.hold()
    let held = focus.interaction
    focus.release()
    #expect(focus.waits)
    #expect(focus.interaction != held)
    focus.rest(after: held)
    #expect(focus.isFocused)
    focus.rest(after: focus.interaction)
    #expect(!focus.isFocused)
  }

  @Test func turningAwayRestsAtOnceAndVoidsTheLinger() {
    var focus = TabStripFocus()
    let lingering = focus.interaction
    focus.turnAway()
    #expect(!focus.isFocused)
    #expect(focus.interaction != lingering)
    focus.wake()
    focus.rest(after: lingering)
    #expect(focus.isFocused)
  }

  @Test func turningAwayLeavesAHeldStripInFocus() {
    var focus = TabStripFocus()
    focus.hold()
    focus.turnAway()
    #expect(focus.isFocused)
    #expect(focus.isHeld)
  }

  @Test func theSelectedTabStaysTheBrighterAtRest() {
    #expect(TabStripFocus.opacity(active: true, focused: true) == 1)
    #expect(TabStripFocus.opacity(active: false, focused: true) == 1)
    let selected = TabStripFocus.opacity(active: true, focused: false)
    let other = TabStripFocus.opacity(active: false, focused: false)
    #expect(selected < 1)
    #expect(other < selected)
  }

  /// What each move of one touch said, then what its lift said.
  private func read(_ moves: [(dx: Double, dy: Double)]) -> (moves: [Bool], lift: Bool) {
    var touch = OffStripTouch()
    var said: [Bool] = []
    for move in moves { said.append(touch.moved(dx: move.dx, dy: move.dy)) }
    return (said, touch.lifted())
  }

  @Test func aTapElsewhereTurnsAwayWhenItLifts() {
    let tap = read([(3, -4)])
    #expect(tap.moves == [false])
    #expect(tap.lift)
  }

  @Test func aDragUpOrDownTurnsAwayOnceItPassesTheSlop() {
    let scroll = read([(1, 8), (2, 14), (2, 60)])
    #expect(scroll.moves == [false, true, false])
    #expect(!scroll.lift)
  }

  @Test func aSidewaysDragSaysNothing() {
    let swipe = read([(-12, 3), (-40, 90)])
    #expect(swipe.moves == [false, false])
    #expect(!swipe.lift)
  }

  /// What puts a new thread's keyboard away: a drag down, past the slop, more down than sideways.
  @Test func onlyADragDownCountsAsDown() {
    func down(_ moves: [(dx: Double, dy: Double)]) -> [Bool] {
      var touch = OffStripTouch()
      return moves.map { touch.movedDown(dx: $0.dx, dy: $0.dy) }
    }
    #expect(down([(0, 10), (1, 11), (1, 90)]) == [false, true, false])
    #expect(down([(9, 12)]) == [true])
    // Up, or sideways first: turning down later changes nothing.
    #expect(down([(0, -11), (0, 90)]) == [false, false])
    #expect(down([(12, 5), (12, 90)]) == [false, false])
    #expect(down([(-12, 11), (-12, 90)]) == [false, false])
  }

  @Test func theFirstMovePastTheSlopDecides() {
    #expect(read([(9, -11)]).moves == [true])
    #expect(read([(11, -9), (11, -200)]).moves == [false, false])
  }
}
