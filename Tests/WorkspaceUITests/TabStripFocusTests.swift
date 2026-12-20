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
}
