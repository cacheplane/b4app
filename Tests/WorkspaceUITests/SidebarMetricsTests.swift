import SwiftUI
import Testing

@testable import WorkspaceUI

/// The thread list's numbers on each platform.
@Suite struct SidebarMetricsTests {
  /// The columns of a phone card's chip follow the list's width and the text's size, and stop at 32.
  @Test func thePhonesColumns() {
    func columns(_ width: CGFloat, _ scale: CGFloat = 1) -> Int {
      SidebarMetrics.phone.chipColumns(rowWidth: width, scale: scale)
    }
    #expect(columns(390) == 32)
    #expect(columns(1024) == 32)
    #expect(columns(0) == 0)
    #expect(columns(60) == 0)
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
