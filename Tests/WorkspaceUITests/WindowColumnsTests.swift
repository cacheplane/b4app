import CoreGraphics
import Testing

@testable import WorkspaceUI

/// The Mac window's three columns: which sides show at a width, how wide each column is, and how far
/// a divider may be dragged.
@Suite struct WindowColumnsTests {
  private func input(
    _ width: CGFloat, left: Bool = true, right: Bool = true, leftWidth: CGFloat = 240,
    rightWidth: CGFloat = 300, pick: WindowColumns.Side = .left
  ) -> WindowColumns.Input {
    WindowColumns.Input(
      width: width, wantsLeft: left, wantsRight: right, leftWidth: leftWidth, rightWidth: rightWidth,
      narrowPick: pick)
  }

  private func columns(_ left: CGFloat?, _ middle: CGFloat, _ right: CGFloat?) -> WindowColumns {
    WindowColumns(left: left, right: right, middle: middle)
  }

  @Test func theRuleKeepsItsNumbers() {
    #expect(WindowColumns.leftRange == 220...400)
    #expect(WindowColumns.rightRange == 260...420)
    #expect(WindowColumns.leftDefault == 240)
    #expect(WindowColumns.rightDefault == 300)
    #expect(WindowColumns.middleFloor == 480)
    #expect(WindowColumns.minimumWindow == CGSize(width: 740, height: 600))
  }

  @Test func anInputStartsWithTheLeftWantedAtTheDefaultWidths() {
    #expect(
      WindowColumns.Input(width: 1_300)
        == input(1_300, left: true, right: false, leftWidth: 240, rightWidth: 300, pick: .left))
  }

  @Test func bothShowAtTheirChosenWidthsWhenThereIsRoom() {
    #expect(WindowColumns.resolve(input(1_300)) == columns(240, 760, 300))
  }

  @Test func theRightShrinksFirstThenTheLeft() {
    #expect(WindowColumns.resolve(input(1_000)) == columns(240, 480, 280))
    #expect(WindowColumns.resolve(input(970)) == columns(230, 480, 260))
    #expect(WindowColumns.resolve(input(960)) == columns(220, 480, 260))
  }

  @Test func theRightGivesWayFirst() {
    #expect(WindowColumns.resolve(input(900)) == columns(240, 660, nil))
    #expect(WindowColumns.resolve(input(959)) == columns(240, 719, nil))
  }

  @Test func theRightShowsWhenItWasPickedWhileNarrow() {
    #expect(WindowColumns.resolve(input(900, pick: .right)) == columns(nil, 600, 300))
  }

  @Test func theNarrowPickChangesNothingWhenBothFit() {
    #expect(WindowColumns.resolve(input(1_300, pick: .right)) == columns(240, 760, 300))
  }

  @Test func bothSidesFitFrom960() {
    #expect(!WindowColumns.fitsBoth(959))
    #expect(WindowColumns.fitsBoth(960))
  }

  @Test func eitherSideFitsAloneAtTheMinimum() {
    #expect(WindowColumns.resolve(input(740, right: false)) == columns(240, 500, nil))
    #expect(WindowColumns.resolve(input(740, left: false)) == columns(nil, 480, 260))
  }

  @Test func aWindowUnderTheMinimumHidesItsSides() {
    #expect(WindowColumns.resolve(input(600)) == columns(nil, 600, nil))
    #expect(WindowColumns.resolve(input(0)) == columns(nil, 0, nil))
    #expect(WindowColumns.resolve(input(-10)) == columns(nil, 0, nil))
  }

  @Test func widthsOutOfRangeAreClamped() {
    #expect(WindowColumns.resolve(input(1_800, leftWidth: 900)).left == 400)
    #expect(WindowColumns.resolve(input(1_800, leftWidth: 10)).left == 220)
    #expect(WindowColumns.resolve(input(1_800, leftWidth: .nan)).left == 240)
    #expect(WindowColumns.resolve(input(1_800, rightWidth: 900)).right == 420)
    #expect(WindowColumns.resolve(input(1_800, rightWidth: 10)).right == 260)
    #expect(WindowColumns.resolve(input(1_800, rightWidth: .nan)).right == 300)
    #expect(WindowColumns.clamp(.nan, .left) == 240)
    #expect(WindowColumns.clamp(.nan, .right) == 300)
  }

  @Test func aDragStopsAtTheMiddlesFloorAndNeverMovesTheOtherSide() throws {
    let narrow = input(1_000)
    let left = try #require(WindowColumns.dragRange(.left, in: narrow))
    let right = try #require(WindowColumns.dragRange(.right, in: narrow))
    #expect(left == 220...240)
    #expect(right == 260...280)

    // Anywhere a drag may end, the other side is no narrower than it was drawn.
    let drawn = WindowColumns.resolve(narrow)
    for width in [left.lowerBound, left.upperBound] {
      let after = WindowColumns.resolve(input(1_000, leftWidth: width))
      #expect(after.left == width)
      #expect(try #require(after.right) >= #require(drawn.right))
    }
    for width in [right.lowerBound, right.upperBound] {
      let after = WindowColumns.resolve(input(1_000, leftWidth: 240, rightWidth: width))
      #expect(after.right == width)
      #expect(try #require(after.left) >= #require(drawn.left))
    }
  }

  @Test func aDragReachesTheWholeRangeWhenThereIsRoom() {
    #expect(WindowColumns.dragRange(.left, in: input(1_800)) == 220...400)
    #expect(WindowColumns.dragRange(.right, in: input(1_800)) == 260...420)
    #expect(WindowColumns.dragRange(.left, in: input(740, right: false)) == 220...260)
  }

  @Test func aSideThatIsNotShownCannotBeDragged() {
    #expect(WindowColumns.dragRange(.right, in: input(900)) == nil)
    #expect(WindowColumns.dragRange(.left, in: input(900, pick: .right)) == nil)
    #expect(WindowColumns.dragRange(.right, in: input(1_800, right: false)) == nil)
  }

  @Test func aDragRangeSurvivesFractionalWidthsAtTheFloor() throws {
    let asked = input(1025.5, leftWidth: 325.733535960391, rightWidth: 270.4373241930015)
    let right = try #require(WindowColumns.dragRange(.right, in: asked))
    #expect(right.lowerBound == 260)
    #expect(right.upperBound == 260)
  }

  @Test func everyWidthAddsUp() {
    var failures: [String] = []
    for width in stride(from: CGFloat(740), through: 1_800, by: 0.5) {
      for wantsLeft in [false, true] {
        for wantsRight in [false, true] {
          for pick in [WindowColumns.Side.left, .right] {
            for leftWidth: CGFloat in [220, 240, 325.733535960391, 400] {
              for rightWidth: CGFloat in [260, 270.4373241930015, 300, 420] {
                let asked = input(
                  width, left: wantsLeft, right: wantsRight, leftWidth: leftWidth,
                  rightWidth: rightWidth, pick: pick)
                let result = WindowColumns.resolve(asked)
                let sum = (result.left ?? 0) + result.middle + (result.right ?? 0)
                let inRange =
                  result.left.map(WindowColumns.leftRange.contains) ?? true
                  && result.right.map(WindowColumns.rightRange.contains) ?? true
                let shownAsWanted =
                  !WindowColumns.fitsBoth(width)
                  || ((result.left != nil) == wantsLeft && (result.right != nil) == wantsRight)
                // Fractional widths may be off by rounding in the last place.
                let slack: CGFloat = 1e-9
                let dragsAsShown = [
                  (WindowColumns.Side.left, result.left, WindowColumns.leftRange),
                  (.right, result.right, WindowColumns.rightRange),
                ].allSatisfy { side, shown, allowed in
                  let drag = WindowColumns.dragRange(side, in: asked)
                  guard let shown else { return drag == nil }
                  guard let drag else { return false }
                  return drag.lowerBound == allowed.lowerBound && drag.upperBound <= allowed.upperBound
                    && shown <= drag.upperBound + slack
                }
                if abs(sum - width) > slack || result.middle < 480 - slack || !inRange
                  || !shownAsWanted || !dragsAsShown
                {
                  failures.append("\(asked) gave \(result)")
                }
              }
            }
          }
        }
      }
    }
    #expect(failures.isEmpty, "\(failures.count) failures, first: \(failures.first ?? "")")
  }
}
