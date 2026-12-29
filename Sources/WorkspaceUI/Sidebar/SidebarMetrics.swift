import SwiftUI

/// The thread list's numbers: its gaps, tiles, cards, rows and headings, in points at the default text
/// size. Both platforms draw the same `SidebarLayout`, each at its own sizes; `current` is this
/// platform's. The views read them from the environment (`\.sidebarMetrics`), so a test on the Mac can
/// draw the phone's. On the phone the text, the lines it is set on and the marks all grow by the body
/// style's factor, so they keep their proportions; spaces do not grow.
struct SidebarMetrics: Equatable, Sendable {
  // MARK: Gaps

  /// Between the cards and what follows them.
  var cardsGap: CGFloat
  /// Between two sections of rows.
  var sectionGap: CGFloat
  /// Before the archived rows.
  var archivedGap: CGFloat
  /// Between two rows.
  var rowGap: CGFloat
  /// Above a heading, unless it is the list's first item.
  var headingSpace: CGFloat
  /// Above the empty line, and its text's size.
  var emptySpace: CGFloat
  var emptySize: CGFloat

  // MARK: Over the tiles

  /// A notice above the list, and the space under one.
  var notice: NoticeBox
  var noticeGap: CGFloat
  /// The height of New thread and view options, and the space under them; then New thread's own: from its
  /// box to what is in it, from its plus to its words, and the words' and the shortcut's text sizes. The
  /// phone has neither button.
  var actionHeight: CGFloat
  var actionsGap: CGFloat
  var actionPadding: CGFloat
  var actionMarkGap: CGFloat
  var actionSize: CGFloat
  var actionShortcutSize: CGFloat

  // MARK: Tiles

  /// From the list's sides to the tiles, between two tiles, and between the tiles and the list.
  var tilesSide: CGFloat
  var tilesSpacing: CGFloat
  var tilesGap: CGFloat
  var tileRadius: CGFloat
  /// The wash over a tile's fill, and over New thread's and view options', under the pointer.
  var tileHover: Double
  var tilePadding: EdgeInsets
  /// The height of the line with the mark leading and the count trailing; nil where the count follows
  /// the mark, on a line as tall as its text.
  var tileLine: CGFloat?
  /// The count's and the label's text sizes, and how small each is drawn when it does not fit, as a
  /// share of its size, before it is cut. With `tileLabelNarrow` the three labels shrink together
  /// instead, to the first of its sizes they all fit at.
  var tileCount: CGFloat
  var tileCountScale: CGFloat
  var tileLabel: CGFloat
  var tileLabelScale: CGFloat
  var tileLabelNarrow: [CGFloat]

  // MARK: Columns

  /// From the list's content edge to a row's or a heading's fill. Negative on the Mac, where the fill
  /// reaches past the margin the sidebar puts around the list (`SidebarRow.sidebarPadding`), so what is in
  /// it sits on the margin; the phone's list has no padding of its own.
  var fillPadding: CGFloat
  /// From the list's content edge to a card's box.
  var cardInset: CGFloat
  /// From a row's fill to what is in it, on both sides.
  var contentInset: CGFloat
  /// The width a leading mark is centred in, and the space between any two of a row's mark, title, task
  /// marker and time.
  var markSlot: CGFloat
  var markGap: CGFloat

  // MARK: Cards

  var cardRadius: CGFloat
  var cardPadding: CGFloat
  /// Between two cards.
  var cardGap: CGFloat
  /// How far a lit card's light reaches past it.
  var cardReach: CalloutEdge.Reach
  /// Whether a card's title follows its thread's status mark, which its text is then indented under.
  var cardShowsMark: Bool
  /// Whether a card's title line ends with its thread's task marker.
  var cardShowsTasks: Bool
  /// The height of a card's title line.
  var headerLine: CGFloat
  /// The ask's text size and line height, and the space above it.
  var askSize: CGFloat
  var askLine: CGFloat
  var askSpacing: CGFloat
  /// The project line's text size and line height, and the space under it.
  var projectSize: CGFloat
  var projectLine: CGFloat
  var projectSpacing: CGFloat
  /// The chip's text size and line height, the space above it, its padding (at the sides, and above and
  /// below) and its corners.
  var chipSize: CGFloat
  var chipLine: CGFloat
  var chipSpacing: CGFloat
  var chipPadding: CGSize
  var chipRadius: CGFloat
  /// The text size and line height of the lines under the ask other than the chip's: the directory, "and
  /// N more" and a refusal's.
  var detailSize: CGFloat
  var detailLine: CGFloat
  /// Above the directory, above "and N more", and above a refusal's words.
  var directorySpacing: CGFloat
  var moreSpacing: CGFloat
  var refusalSpacing: CGFloat
  /// Between two buttons.
  var buttonGap: CGFloat
  /// Above the buttons, then a button's height and text size.
  var buttonsSpacing: CGFloat
  var buttonHeight: CGFloat
  var buttonSize: CGFloat
  /// Whether the buttons fill the width under the title, stacked where a label would be cut
  /// (`CardButtonRow`), rather than hugging their words.
  var buttonsFill: Bool
  /// Whether the card draws a Hide button in its button row.
  var hidesByButton: Bool

  // MARK: Rows and headings

  var rowHeight: CGFloat
  /// A title's and a time's text sizes, in rows and cards alike.
  var titleSize: CGFloat
  var timeSize: CGFloat
  /// Whether a row, a card and a collapsed heading's roll-up draw their thread's time.
  var showsTime: Bool
  /// Whether a row's mark comes last, its disc ending where the row's content does, rather than first in
  /// the marks' column.
  var markTrails: Bool
  /// A working row's plan (`PlanStrip`).
  var planStripWidth: CGFloat = 40
  var planStripHeight: CGFloat = 4
  var headingHeight: CGFloat
  var headingSize: CGFloat
  /// From a heading's name to its chevron.
  var chevronGap: CGFloat
  /// Whether a heading always draws its chevron, rather than only under the pointer.
  var chevronStays: Bool

  /// A Mac row's fill reaches past the margin by what its content is in from the fill, so the content is on
  /// the margin.
  private static let macRowInset: CGFloat = 8

  static let mac = SidebarMetrics(
    cardsGap: 8, sectionGap: 14, archivedGap: 24, rowGap: 1, headingSpace: 6, emptySpace: 22, emptySize: 12,
    notice: NoticeBox(side: LLA.Metrics.sideMargin, padding: 10, radius: 10), noticeGap: 8, actionHeight: 32,
    actionsGap: 8,
    actionPadding: 10, actionMarkGap: 8, actionSize: 13, actionShortcutSize: 10.5,
    tilesSide: LLA.Metrics.sideMargin, tilesSpacing: 6, tilesGap: 12, tileRadius: 10, tileHover: 0.06,
    tilePadding: EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10), tileLine: nil, tileCount: 18,
    tileCountScale: 1, tileLabel: 10.5, tileLabelScale: 1, tileLabelNarrow: [10, 9.5],
    fillPadding: -macRowInset, cardInset: 0, contentInset: macRowInset, markSlot: 12, markGap: 8,
    cardRadius: 10, cardPadding: 10, cardGap: 6, cardReach: .macList, cardShowsMark: false,
    cardShowsTasks: true, headerLine: 18,
    askSize: 11.5, askLine: 16, askSpacing: 2,
    projectSize: 10.5, projectLine: 14, projectSpacing: 2,
    chipSize: 10.5, chipLine: 14, chipSpacing: 4, chipPadding: CGSize(width: 6, height: 4), chipRadius: 6,
    detailSize: 10.5, detailLine: 14, directorySpacing: 3, moreSpacing: 2, refusalSpacing: 6,
    buttonGap: 4, buttonsSpacing: 8, buttonHeight: 24, buttonSize: 11.5, buttonsFill: false,
    hidesByButton: true,
    rowHeight: 30, titleSize: 13, timeSize: 10.5, showsTime: false, markTrails: true, headingHeight: 28,
    headingSize: 12, chevronGap: 4, chevronStays: false)

  static let phone = SidebarMetrics(
    cardsGap: 16, sectionGap: 16, archivedGap: 24, rowGap: 0, headingSpace: 0, emptySpace: 44, emptySize: 14,
    notice: NoticeBox(side: 0, padding: 16, radius: 0), noticeGap: 0, actionHeight: 0, actionsGap: 0,
    actionPadding: 0, actionMarkGap: 0, actionSize: 0, actionShortcutSize: 0,
    tilesSide: 16, tilesSpacing: 8, tilesGap: 14, tileRadius: 14, tileHover: 0,
    tilePadding: EdgeInsets(top: 10, leading: 12, bottom: 9, trailing: 12), tileLine: 26, tileCount: 22,
    tileCountScale: 0.7, tileLabel: 12.5, tileLabelScale: 0.7, tileLabelNarrow: [],
    fillPadding: 16, cardInset: 16, contentInset: 12, markSlot: 14, markGap: 9,
    cardRadius: 18, cardPadding: 12, cardGap: 10, cardReach: .phoneList, cardShowsMark: true,
    cardShowsTasks: false, headerLine: 22,
    askSize: 15, askLine: 20, askSpacing: 4,
    projectSize: 12.5, projectLine: 16, projectSpacing: 3,
    chipSize: 13, chipLine: 18, chipSpacing: 8, chipPadding: CGSize(width: 8, height: 6), chipRadius: 8,
    detailSize: 12.5, detailLine: 16, directorySpacing: 4, moreSpacing: 3, refusalSpacing: 8,
    buttonGap: 8, buttonsSpacing: 12, buttonHeight: 44, buttonSize: 15, buttonsFill: true,
    hidesByButton: false,
    rowHeight: 44, titleSize: 17, timeSize: 12.5, showsTime: true, markTrails: false, headingHeight: 44,
    headingSize: 14, chevronGap: 6, chevronStays: true)

  static var current: SidebarMetrics {
    #if os(iOS)
      .phone
    #else
      .mac
    #endif
  }

  /// The columns of the mono face that a card's chip has room for in a list `rowWidth` wide, with text
  /// grown by `scale` (`BodyScale`, never a rounded one): the whole characters that fit under the title
  /// less the chip's padding, and never more than `CardContent.phoneChipColumns`. Text is drawn at a
  /// whole point size, so the next one up is what is measured: a line of this many is never cut.
  func chipColumns(rowWidth: CGFloat, scale: CGFloat) -> Int {
    let sides = 2 * (cardInset + cardPadding + chipPadding.width)
    let indent = cardShowsMark ? markSlot * scale + markGap : 0
    let room = (rowWidth - sides - indent).rounded(.down)
    guard room > 0 else { return 0 }
    let column = LLAFont.monoAdvance((chipSize * scale).rounded(.up))
    return Int(min(room / column, CGFloat(CardContent.phoneChipColumns)))
  }

  /// The most a held row's preview is wide: a card on a phone held sideways is far wider than its words
  /// need.
  static let previewMost: CGFloat = 400

  /// How wide a held row's preview is in a list `listWidth` wide: as a card, up to `previewMost`.
  func previewWidth(listWidth: CGFloat) -> CGFloat {
    max(min(listWidth - 2 * cardInset, Self.previewMost), 0)
  }

  /// The columns of a command in that preview, and in the answers of its menu: a card's of the same width.
  func previewColumns(listWidth: CGFloat, scale: CGFloat) -> Int {
    chipColumns(rowWidth: previewWidth(listWidth: listWidth) + 2 * cardInset, scale: scale)
  }
}

/// A notice's box: from the column's sides to it, from its sides to what is in it, and its corners.
struct NoticeBox: Equatable, Sendable {
  var side: CGFloat
  var padding: CGFloat
  var radius: CGFloat

  /// Across the whole column, its words on the page's margin.
  static let page = NoticeBox(side: 0, padding: LLA.Metrics.margin, radius: 0)
}

/// The room the list has: on the phone how wide its rows are and what their text has grown by
/// (`BodyScale`), on the Mac the list's width and 1.
nonisolated struct ListRoom: Equatable, Sendable {
  var width: CGFloat
  var scale: CGFloat
}

/// The width the cards' chips are broken into lines for. It follows a list that narrows in the same pass,
/// and one that widens only when the hold the change began is over: turning the phone, the system draws a
/// card growing from its old width with what it says already set for the new one, and a longer line would
/// be cut there beside Allow once. Kept outside the view's state, as `AnswerHoldBox` is.
final class ChipWidth {
  /// The width when no answer was last held. Not the narrowest since: a turning phone lays the list out
  /// once in passing, narrower than it ever is.
  private var settled: CGFloat = 0
  private var drawn: CGFloat = 0

  /// The width to break lines for in a pass that draws the list `width` wide; `held` is whether the
  /// answers are held, before what this pass draws is noted.
  func note(_ width: CGFloat, held: Bool) -> CGFloat {
    if settled == 0 || (width == drawn && !held) { settled = width }
    drawn = width
    return min(settled, width)
  }
}

/// What the body style's text has grown by at the current text size; 1 on the Mac and at the phone's
/// default size. A `ScaledMetric` is rounded to a pixel, so one of 1 is out by up to a sixth: at the size
/// after the default it still says 1. One of 100 is as good as exact.
@propertyWrapper struct BodyScale: DynamicProperty {
  @ScaledMetric(relativeTo: .body) private var hundred: CGFloat = 100

  init() {}

  var wrappedValue: CGFloat { hundred / 100 }
}

extension EnvironmentValues {
  /// The numbers the thread list draws by.
  @Entry var sidebarMetrics: SidebarMetrics = .current
  /// How often a relative time in the thread list is read again; only a test gives another.
  @Entry var listMinute: TimeInterval = 60
}
