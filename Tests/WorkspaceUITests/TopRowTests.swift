import CoreGraphics
import Testing

@testable import WorkspaceUI

/// The top row's numbers: how wide the centred search is between the middle row's two button groups.
@Suite struct TopRowTests {
  private func width(
    middle: CGFloat, leftShown: Bool, rightShown: Bool, fullScreen: Bool = false
  ) -> CGFloat {
    TopRow.searchWidth(
      middle: middle,
      leading: TopRow.leading(leftShown: leftShown, fullScreen: fullScreen),
      trailing: TopRow.trailing(rightShown: rightShown, toggle: 28))
  }

  /// As wide as the transcript's words, which are 24 pt in from the middle's edges until its column is at
  /// its widest.
  @Test func theSearchIsTheTranscriptsWidth() {
    #expect(TopRow.searchMax == 672)
    #expect(TopRow.leading(leftShown: true, fullScreen: false) == 24)
    #expect(TopRow.searchWidth(middle: 660, leading: 24, trailing: 24) == 612)
    #expect(TopRow.searchWidth(middle: 1200, leading: 24, trailing: 24) == 672)
    #expect(width(middle: 720, leftShown: true, rightShown: true) == 672)
    #expect(width(middle: 760, leftShown: true, rightShown: true) == 672)
  }

  @Test func theSearchKeepsClearOfTheWiderGroupOnBothSides() {
    #expect(TopRow.leading(leftShown: false, fullScreen: false) == 128)
    #expect(TopRow.trailing(rightShown: true, toggle: 28) == 24)
    #expect(width(middle: 480, leftShown: false, rightShown: true) == 224)
  }

  /// The count of waiting threads widens the toggle, and the search gives way to it on both sides.
  @Test func theSearchGivesWayToTheSidebarsCount() {
    #expect(TopRow.leading(leftShown: false, fullScreen: false, toggle: 20) == 128)
    #expect(TopRow.leading(leftShown: false, fullScreen: false, toggle: 44) == 144)
    #expect(TopRow.leading(leftShown: true, fullScreen: false, toggle: 44) == 24)
    #expect(TopRow.searchWidth(middle: 480, leading: 144, trailing: 24) == 192)
  }

  @Test func fullScreenGivesBackTheLightsRoom() {
    #expect(TopRow.leading(leftShown: false, fullScreen: true) == 52)
    #expect(width(middle: 480, leftShown: false, rightShown: true, fullScreen: true) == 376)
  }

  @Test func aHiddenRightSideLeavesRoomForItsToggle() {
    #expect(TopRow.trailing(rightShown: false, toggle: 20) == 52)
    #expect(TopRow.trailing(rightShown: false, toggle: 44) == 68)
  }

  @Test func theSearchIsNeverNarrowerThanNothing() {
    #expect(TopRow.searchWidth(middle: 100, leading: 160, trailing: 16) == 0)
  }

  @Test func theSearchNeverOverlapsAButtonAtAnyLayout() {
    let sides = [false, true]
    for window in stride(from: WindowColumns.minimumWindow.width, through: 2000, by: 1) {
      for wantsLeft in sides {
        for wantsRight in sides {
          for pick in [WindowColumns.Side.left, .right] {
            let columns = WindowColumns.resolve(
              WindowColumns.Input(
                width: window, wantsLeft: wantsLeft, wantsRight: wantsRight, narrowPick: pick))
            for fullScreen in sides {
              let leading = TopRow.leading(leftShown: columns.left != nil, fullScreen: fullScreen)
              let trailing = TopRow.trailing(rightShown: columns.right != nil, toggle: 28)
              let search = TopRow.searchWidth(
                middle: columns.middle, leading: leading, trailing: trailing)
              #expect((columns.middle - search) / 2 >= max(leading, trailing))
            }
          }
        }
      }
    }
  }
}
