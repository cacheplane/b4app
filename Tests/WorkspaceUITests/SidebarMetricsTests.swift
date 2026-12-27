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
    #expect(m.actionHeight == 32 && m.actionsGap == 8 && m.actionPadding == 10 && m.actionMarkGap == 8)
    #expect(m.actionSize == 13 && m.actionShortcutSize == 10.5)
    #expect(m.notice == NoticeBox(side: 12, padding: 10, radius: 10))
    #expect(m.tileCount == 18 && m.tileLabel == 10.5 && m.tileHover == 0.06)
    #expect(m.tileLabelNarrow == [10, 9.5])

    // What is in a row is on the margin: its fill reaches past it by the row's own inset.
    #expect(m.fillPadding == -m.contentInset)
    #expect(m.fillPadding == -8 && m.contentInset == 8 && m.cardInset == 0)
    #expect(m.markSlot == 12 && m.markGap == 8)

    #expect(m.cardRadius == 10 && m.cardPadding == 10 && m.cardGap == 6 && m.headerLine == 18)
    #expect(m.askSize == 11.5 && m.askLine == 16 && m.askSpacing == 2)
    #expect(m.projectSize == 10.5 && m.projectLine == 14 && m.projectSpacing == 2)
    #expect(m.buttonsSpacing == 8 && m.buttonHeight == 24 && m.buttonSize == 11.5)
    #expect(!m.buttonsFill && m.hidesByButton && !m.cardShowsMark && m.cardShowsTasks)
    #expect(m.chipSize == 10.5 && m.chipLine == 14 && m.chipSpacing == 4 && m.chipRadius == 6)
    #expect(m.chipPadding == CGSize(width: 6, height: 4))
    #expect(m.detailSize == 10.5 && m.detailLine == 14)
    #expect(m.directorySpacing == 3 && m.moreSpacing == 2)
    #expect(m.buttonGap == 4 && m.refusalSpacing == 6)

    #expect(m.rowHeight == 30 && m.titleSize == 13 && m.timeSize == 10.5)
    #expect(!m.showsTime && m.markTrails)
    #expect(m.headingHeight == 28 && m.headingSize == 12)
  }

  /// Marks start 28 pt from the screen's edge in tiles, cards and rows, titles at 51.
  @Test func thePhonesColumnsLineUp() {
    let m = SidebarMetrics.phone
    #expect(m.fillPadding == 16 && m.cardInset == 16 && m.showsTime && !m.markTrails)
    #expect(m.cardShowsMark && !m.cardShowsTasks && !m.hidesByButton)
    #expect(m.cardInset + m.cardPadding == 28 && m.fillPadding + m.contentInset == 28)
    #expect(m.tilesSide + m.tilePadding.leading == 28)
    #expect(28 + m.markSlot + m.markGap == 51)
    // A tile there does not answer the pointer, and its label shrinks alone.
    #expect(m.tileHover == 0 && m.tileLabelNarrow.isEmpty && m.tileLabelScale == 0.7)
    // Across the whole screen, its words on the phone's page margin. `NoticeBox.page` says the same there;
    // in this process it is the Mac's page.
    #expect(m.notice == NoticeBox(side: 0, padding: 16, radius: 0) && m.noticeGap == 0)
  }

  /// The columns of a phone card's chip follow the list's width and the text's size, and stop at 32.
  @Test func thePhonesColumns() {
    func columns(_ width: CGFloat, _ scale: CGFloat = 1) -> Int {
      SidebarMetrics.phone.chipColumns(rowWidth: width, scale: scale)
    }
    #expect(columns(390) == 32)
    #expect(columns(1024) == 32)
    #expect(columns(240) < 24 && columns(240) > 12)
    #expect(columns(390, 2) < 24 && columns(390, 2) > 12)
    #expect(columns(0) == 0)
    #expect(columns(60) == 0)
  }

  /// At every width and text size a full line of the columns fits what the card leaves its chip, at the
  /// whole point size the text is drawn at, and one more would not, but for the 32 they stop at and the
  /// point the room is rounded down to.
  @Test func theColumnsAreWhatFits() {
    let m = SidebarMetrics.phone
    // The body style's line heights, from its 22 pt at the default size: what its text and metrics grow by.
    for line: CGFloat in [19, 20, 21, 22, 24, 26, 29, 34, 40, 48, 56, 62] {
      let scale = line / 22
      let column = LLAFont.monoAdvance((m.chipSize * scale).rounded(.up))
      for width in stride(from: CGFloat(240), through: 430, by: 1) {
        let columns = CGFloat(m.chipColumns(rowWidth: width, scale: scale))
        // The card's sides, its padding, the mark's column and the chip's own padding.
        let room = width - 2 * 16 - 2 * 12 - (14 * scale + 9) - 2 * 8
        #expect(columns * column <= room, "\(width) at \(scale)")
        #expect(columns == 32 || (columns + 1) * column > room - 1, "\(width) at \(scale)")
      }
    }
  }
  @Test func aPreviewIsAsWideAsACardUpToItsMost() {
    let widths = [402, 240, 874, 0].map { SidebarMetrics.phone.previewWidth(listWidth: $0) }
    #expect(widths == [370, 208, 400, 0])
  }

  /// The menu offers Allow once for a command of the columns a preview is given, so a full line of them
  /// fits its chip.
  @Test func aPreviewsColumnsFitItsWidth() {
    let m = SidebarMetrics.phone
    for width: CGFloat in [240, 402, 874] {
      for scale: CGFloat in [1, 1.35, 3.1] {
        let columns = m.previewColumns(listWidth: width, scale: scale)
        let room =
          m.previewWidth(listWidth: width) - 2 * SidebarPreview.padding - 2 * m.chipPadding.width
        #expect(columns > 0, "\(width) at \(scale)")
        #expect(
          CGFloat(columns) * LLAFont.monoAdvance((m.chipSize * scale).rounded(.up)) <= room,
          "\(width) at \(scale)")
      }
    }
  }
}
