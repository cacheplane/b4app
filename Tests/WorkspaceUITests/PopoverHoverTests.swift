import Foundation
import Testing

@testable import WorkspaceUI

@Suite @MainActor struct PopoverHoverTests {
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

  /// A's popover, opened by the pointer that entered its row at `start` and is still on it.
  private func openOnA() -> PopoverHover {
    var hover = PopoverHover()
    hover.rowHover("A", inside: true, selected: nil, now: start)
    hover.tick(now: at(0.5))
    return hover
  }

  // MARK: Opening

  @Test func restingOnARowForHalfASecondOpensItsPopover() {
    var hover = PopoverHover()
    #expect(hover.deadline == nil)
    hover.rowHover("A", inside: true, selected: nil, now: start)
    #expect(hover.deadline == at(0.5))
    hover.tick(now: at(0.49))
    #expect(hover.shown == nil)
    #expect(hover.deadline == at(0.5))
    hover.tick(now: at(0.5))
    #expect(hover.shown == "A")
    #expect(hover.deadline == nil)
  }

  @Test func leavingBeforeHalfASecondOpensNothing() {
    var hover = PopoverHover()
    hover.rowHover("A", inside: true, selected: nil, now: start)
    hover.rowHover("A", inside: false, selected: nil, now: at(0.4))
    #expect(hover.deadline == nil)
    hover.tick(now: at(1))
    #expect(hover.shown == nil)
  }

  @Test func movingToAnotherRowBeforeOpeningStartsTheRestAgain() {
    var hover = PopoverHover()
    hover.rowHover("A", inside: true, selected: nil, now: start)
    hover.rowHover("B", inside: true, selected: nil, now: at(0.4))
    hover.rowHover("A", inside: false, selected: nil, now: at(0.4))
    #expect(hover.deadline == at(0.4).addingTimeInterval(0.5))
    hover.tick(now: at(0.6))
    #expect(hover.shown == nil)
    hover.tick(now: at(1))
    #expect(hover.shown == "B")
  }

  // MARK: Moving

  @Test func movingToAnotherRowWhileOpenMovesItAtOnce() {
    var hover = openOnA()
    hover.rowHover("B", inside: true, selected: nil, now: at(1))
    #expect(hover.shown == "B")
    #expect(hover.deadline == nil)
  }

  @Test func movingToAnotherRowWithinTheCloseDelayMovesIt() {
    var hover = openOnA()
    hover.rowHover("A", inside: false, selected: nil, now: at(1))
    hover.rowHover("B", inside: true, selected: nil, now: at(1.1))
    #expect(hover.shown == "B")
    hover.tick(now: at(2))
    #expect(hover.shown == "B")
  }

  @Test func aLateLeaveOfTheRowBeforeChangesNothing() {
    var hover = openOnA()
    hover.rowHover("B", inside: true, selected: nil, now: at(1))
    let before = hover
    hover.rowHover("A", inside: false, selected: nil, now: at(1.01))
    #expect(hover == before)
  }

  // MARK: Closing

  @Test func thePointerMayCrossToThePopover() {
    var hover = openOnA()
    hover.rowHover("A", inside: false, selected: nil, now: at(1))
    hover.popoverHover(inside: true, now: at(1.1))
    #expect(hover.deadline == nil)
    hover.tick(now: at(2))
    #expect(hover.shown == "A")
    hover.popoverHover(inside: false, now: at(3))
    hover.tick(now: at(3.14))
    #expect(hover.shown == "A")
    hover.tick(now: at(3).addingTimeInterval(0.15))
    #expect(hover.shown == nil)
  }

  /// The row and the popover are separate views, so either's event may come first.
  @Test func enteringOneBeforeLeavingTheOtherKeepsItOpen() {
    var hover = openOnA()
    hover.popoverHover(inside: true, now: at(1))
    hover.rowHover("A", inside: false, selected: nil, now: at(1))
    hover.tick(now: at(2))
    #expect(hover.shown == "A")
    hover.rowHover("A", inside: true, selected: nil, now: at(3))
    hover.popoverHover(inside: false, now: at(3))
    hover.tick(now: at(4))
    #expect(hover.shown == "A")
  }

  @Test func leavingBothClosesAfterTheDelay() {
    var hover = openOnA()
    hover.rowHover("A", inside: false, selected: nil, now: at(1))
    #expect(hover.deadline == at(1).addingTimeInterval(0.15))
    hover.tick(now: at(1.14))
    #expect(hover.shown == "A")
    hover.tick(now: at(1).addingTimeInterval(0.15))
    #expect(hover.shown == nil)
    #expect(hover.deadline == nil)
  }

  @Test func enteringTheRowAgainWithinTheDelayKeepsItOpen() {
    var hover = openOnA()
    hover.rowHover("A", inside: false, selected: nil, now: at(1))
    hover.rowHover("A", inside: true, selected: nil, now: at(1.1))
    #expect(hover.deadline == nil)
    hover.tick(now: at(2))
    #expect(hover.shown == "A")
  }

  // MARK: Dismissing

  @Test func aClickAScrollOrLosingKeyClosesAtOnce() {
    var hover = openOnA()
    hover.dismiss()
    #expect(hover.shown == nil)
    #expect(hover.deadline == nil)

    // The pointer is still on the row: another enter without a leave opens nothing.
    hover.rowHover("A", inside: true, selected: nil, now: at(1))
    hover.tick(now: at(5))
    #expect(hover.shown == nil)

    hover.rowHover("A", inside: false, selected: nil, now: at(6))
    hover.rowHover("A", inside: true, selected: nil, now: at(7))
    hover.tick(now: at(7.5))
    #expect(hover.shown == "A")
  }

  @Test func dismissingBeforeItOpensOpensNothing() {
    var hover = PopoverHover()
    hover.rowHover("A", inside: true, selected: nil, now: start)
    hover.dismiss()
    #expect(hover.deadline == nil)
    hover.tick(now: at(1))
    #expect(hover.shown == nil)
  }

  @Test func anotherRowAfterADismissRestsAsUsual() {
    var hover = openOnA()
    hover.dismiss()
    hover.rowHover("B", inside: true, selected: nil, now: at(1))
    #expect(hover.shown == nil)
    hover.tick(now: at(1.5))
    #expect(hover.shown == "B")
  }

  /// A popover that closed under the pointer sends its leave late, or not at all.
  @Test func aPopoverDismissedUnderThePointerLeavesNothingBehind() {
    var hover = openOnA()
    hover.rowHover("A", inside: false, selected: nil, now: at(1))
    hover.popoverHover(inside: true, now: at(1.1))
    hover.dismiss()
    hover.popoverHover(inside: false, now: at(1.2))
    #expect(hover == PopoverHover())
  }

  // MARK: The selection and the rows

  @Test func aSelectedThreadNeverHasAPopover() {
    var hover = PopoverHover()
    hover.rowHover("A", inside: true, selected: "A", now: start)
    #expect(hover.deadline == nil)
    hover.tick(now: at(1))
    #expect(hover.shown == nil)
    hover.toggle("A", selected: "A")
    #expect(hover.shown == nil)

    hover = openOnA()
    hover.rowsChanged(["A", "B"], selected: "A", needingOwner: [])
    #expect(hover.shown == nil)
  }

  @Test func aRestingRowThatIsSelectedOrGoneOpensNothing() {
    for (rows, selected) in [(["A", "B"], "A"), (["B"], nil)] as [(Set<String>, String?)] {
      var hover = PopoverHover()
      hover.rowHover("A", inside: true, selected: nil, now: start)
      hover.rowsChanged(rows, selected: selected, needingOwner: [])
      #expect(hover.deadline == nil)
      hover.tick(now: at(1))
      #expect(hover.shown == nil)
    }
  }

  @Test func movingToTheSelectedRowClosesByTheUsualDelay() {
    var hover = openOnA()
    hover.rowHover("S", inside: true, selected: "S", now: at(1))
    hover.rowHover("A", inside: false, selected: "S", now: at(1.05))
    #expect(hover.shown == "A")
    #expect(hover.deadline == at(1).addingTimeInterval(0.15))
    hover.tick(now: at(1.2))
    #expect(hover.shown == nil)
  }

  /// The delay counts from the leave, not from the entry of the selected row after it.
  @Test func enteringTheSelectedRowDoesNotPutTheCloseOff() {
    var hover = openOnA()
    hover.rowHover("A", inside: false, selected: "S", now: at(1))
    hover.rowHover("S", inside: true, selected: "S", now: at(1.1))
    #expect(hover.deadline == at(1).addingTimeInterval(0.15))
  }

  @Test func aRowThatIsGoneClosesItsPopover() {
    var hover = openOnA()
    hover.rowsChanged(["B"], selected: nil, needingOwner: [])
    #expect(hover.shown == nil)
    #expect(hover.deadline == nil)
  }

  @Test func rowsThatStillHoldItChangeNothing() {
    var hover = openOnA()
    let before = hover
    hover.rowsChanged(["A"], selected: "B", needingOwner: [])
    #expect(hover == before)
  }

  // MARK: A thread that stops needing the owner

  /// The popover answered its request: it closes rather than offer something else in the same place, and
  /// the pointer still on its row opens nothing until it has left and come back.
  @Test func aThreadThatStopsNeedingTheOwnerClosesItsPopover() {
    var hover = PopoverHover()
    hover.rowsChanged(["A", "B"], selected: nil, needingOwner: ["A", "B"])
    hover.rowHover("A", inside: true, selected: nil, now: start)
    hover.tick(now: at(0.5))
    #expect(hover.shown == "A")
    hover.rowsChanged(["A", "B"], selected: nil, needingOwner: ["B"])
    #expect(hover.shown == nil)
    #expect(hover.deadline == nil)

    hover.rowHover("A", inside: true, selected: nil, now: at(1))
    hover.tick(now: at(5))
    #expect(hover.shown == nil)
    hover.rowHover("A", inside: false, selected: nil, now: at(6))
    hover.rowHover("A", inside: true, selected: nil, now: at(7))
    hover.tick(now: at(7.5))
    #expect(hover.shown == "A")
  }

  /// Another request on the same row, or another thread that is done, leaves the popover open.
  @Test func aThreadThatStillNeedsTheOwnerKeepsItsPopover() {
    var hover = PopoverHover()
    hover.rowsChanged(["A", "B"], selected: nil, needingOwner: ["A", "B"])
    hover.toggle("A", selected: nil)
    hover.rowsChanged(["A", "B", "C"], selected: nil, needingOwner: ["A", "B"])
    hover.rowsChanged(["A", "B", "C"], selected: nil, needingOwner: ["A"])
    #expect(hover.shown == "A")
  }

  /// A thread that never needed the owner while it was shown is not closed by the rule, nor is one that
  /// begins to: only one that then stops.
  @Test func aThreadThatNeverNeededTheOwnerIsNotClosed() {
    var hover = PopoverHover()
    hover.rowsChanged(["A", "B"], selected: nil, needingOwner: ["B"])
    hover.toggle("A", selected: nil)
    hover.rowsChanged(["A", "B"], selected: nil, needingOwner: [])
    #expect(hover.shown == "A")
    hover.rowsChanged(["A", "B"], selected: nil, needingOwner: ["A"])
    #expect(hover.shown == "A")
    hover.rowsChanged(["A", "B"], selected: nil, needingOwner: [])
    #expect(hover.shown == nil)
  }

  /// What counts is the thread shown now, not the one the popover came from.
  @Test func movingToAThreadThatNeedsNothingIsNotClosedByTheOneItLeft() {
    var hover = PopoverHover()
    hover.rowsChanged(["A", "B"], selected: nil, needingOwner: ["A"])
    hover.toggle("A", selected: nil)
    hover.rowHover("B", inside: true, selected: nil, now: start)
    hover.rowsChanged(["A", "B"], selected: nil, needingOwner: [])
    #expect(hover.shown == "B")
  }

  // MARK: Show details

  @Test func showDetailsOpensWithoutThePointer() {
    var hover = PopoverHover()
    hover.toggle("A", selected: nil)
    #expect(hover.shown == "A")
    #expect(hover.deadline == nil)
    hover.tick(now: at(1000))
    #expect(hover.shown == "A")
    hover.toggle("A", selected: nil)
    #expect(hover.shown == nil)

    hover.toggle("A", selected: nil)
    hover.toggle("B", selected: nil)
    #expect(hover.shown == "B")

    hover.toggle("A", selected: nil)
    hover.rowHover("A", inside: true, selected: nil, now: at(2000))
    hover.rowHover("A", inside: false, selected: nil, now: at(2001))
    hover.tick(now: at(2001.14))
    #expect(hover.shown == "A")
    hover.tick(now: at(2001).addingTimeInterval(0.15))
    #expect(hover.shown == nil)
  }

  @Test func aPointerThatNeverReachedShownDetailsDoesNotCloseThem() {
    var hover = PopoverHover()
    hover.rowHover("B", inside: true, selected: nil, now: start)
    hover.toggle("A", selected: "S")
    hover.rowHover("B", inside: false, selected: "S", now: at(0.1))
    hover.rowHover("S", inside: true, selected: "S", now: at(0.2))
    hover.rowHover("S", inside: false, selected: "S", now: at(0.3))
    #expect(hover.deadline == nil)
    hover.tick(now: at(100))
    #expect(hover.shown == "A")
  }

  /// The one popover moves away from a pointer that was in it, and that place's leave comes after: the
  /// popover "Show details" just opened stays.
  @Test func showDetailsOutlivesTheLeaveOfThePlaceItMovedFrom() {
    var hover = openOnA()
    hover.popoverHover(inside: true, now: at(1))
    hover.rowHover("A", inside: false, selected: nil, now: at(1))
    hover.toggle("B", selected: nil)
    hover.popoverHover(inside: false, now: at(1.01))
    #expect(hover.deadline == nil)
    hover.tick(now: at(2))
    #expect(hover.shown == "B")
  }

  @Test func showDetailsDuringTheCloseDelayStaysOpen() {
    var hover = openOnA()
    hover.rowHover("A", inside: false, selected: nil, now: at(1))
    hover.toggle("B", selected: nil)
    #expect(hover.deadline == nil)
    hover.tick(now: at(2))
    #expect(hover.shown == "B")
  }

  /// Its leave was never sent; the next enter counts as a new one.
  @Test func aRowThatGoesAndComesBackUnderThePointerOpensAfterTheUsualRest() {
    var hover = openOnA()
    hover.rowsChanged(["B"], selected: nil, needingOwner: [])
    hover.rowsChanged(["A", "B"], selected: nil, needingOwner: [])
    #expect(hover.shown == nil)
    hover.rowHover("A", inside: true, selected: nil, now: at(2))
    #expect(hover.shown == nil)
    #expect(hover.deadline == at(2.5))
    hover.tick(now: at(2.5))
    #expect(hover.shown == "A")
  }
}
