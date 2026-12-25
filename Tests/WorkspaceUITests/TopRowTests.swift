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

  @Test func theSearchIsThePalettesWidthWhenTheMiddleHasRoom() {
    #expect(width(middle: 760, leftShown: true, rightShown: true) == 600)
  }

  @Test func theSearchKeepsClearOfTheWiderGroupOnBothSides() {
    #expect(TopRow.leading(leftShown: false, fullScreen: false) == 160)
    #expect(TopRow.trailing(rightShown: true, toggle: 28) == 16)
    #expect(width(middle: 480, leftShown: false, rightShown: true) == 160)
  }

  @Test func fullScreenGivesBackTheLightsRoom() {
    #expect(TopRow.leading(leftShown: false, fullScreen: true) == 84)
    #expect(width(middle: 480, leftShown: false, rightShown: true, fullScreen: true) == 312)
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
