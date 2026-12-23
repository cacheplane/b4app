import SwiftUI
import Testing

@testable import WorkspaceUI

/// The thread list's numbers on each platform.
@Suite struct SidebarMetricsTests {
  @Test func theMacsNumbersAreTodays() {
    let m = SidebarMetrics.mac
    #expect(SidebarMetrics.current == m)

    #expect(m.cardsGap == 8 && m.sectionGap == 14 && m.archivedGap == 24)
    #expect(m.rowGap == 1 && m.headingSpace == 6)
    #expect(m.emptySpace == 22 && m.emptySize == 12)

    #expect(m.tilesSide == 12 && m.tilesSpacing == 6 && m.tilesGap == 12 && m.tileRadius == 10)
    #expect(m.tilePadding == EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
    #expect(m.tileCount == 18 && m.tileLabel == 10.5)

    #expect(m.fillPadding == -2 && m.contentInset == 8)
    #expect(m.markSlot == 12 && m.markGap == 8)

    #expect(m.cardRadius == 10 && m.cardPadding == 11 && m.cardGap == 6 && m.headerLine == 18)
    #expect(m.askSize == 11.5 && m.askLine == 16 && m.askSpacing == 2)
    #expect(m.projectSize == 10.5 && m.projectLine == 14 && m.projectSpacing == 2)
    #expect(m.buttonsSpacing == 8 && m.buttonHeight == 24 && m.buttonSize == 11.5)
    #expect(!m.buttonsFill && m.hidesByButton)

    #expect(m.rowHeight == 30 && m.titleSize == 13 && m.timeSize == 10.5)
    #expect(m.headingHeight == 28 && m.headingSize == 12)
  }

  /// Marks start 28 pt from the screen's edge in tiles, cards and rows, titles at 51.
  @Test func thePhonesColumnsLineUp() {
    let m = SidebarMetrics.phone
    #expect(m.fillPadding + m.cardPadding == 28 && m.fillPadding + m.contentInset == 28)
    #expect(m.tilesSide + m.tilePadding.leading == 28)
    #expect(28 + m.markSlot + m.markGap == 51)
  }
}
