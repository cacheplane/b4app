import SwiftUI

/// How tall the parts of the `/` list's card are at a text size. The card is drawn at these heights and
/// placed by them (`SlashFit`), so the two agree. At the standard text sizes a row is one line in a fixed
/// height, as in the palettes. At the accessibility sizes every part is as tall as its words, and a row
/// stacks: the command, its title, then its note, value and "Current" on one line. A value whose title is made
/// of two names (`ChoiceParts`) has a line for each.
struct SlashHeights: Equatable {
  /// One line of each of the card's faces, as tall as it is drawn at the text size.
  struct Lines: Equatable {
    var command: CGFloat
    var title: CGFloat
    /// The smaller words: under a row's title, and in the footer.
    var note: CGFloat
    var heading: CGFloat
  }

  /// Nil at the standard text sizes.
  private let lines: Lines?
  /// The footer says why a pick failed. Where rows stack it then has a second line, which takes the place of
  /// the first heading.
  private var failing = false

  init(_ typeSize: DynamicTypeSize, lines: Lines) {
    self.lines = typeSize.isAccessibilitySize ? lines : nil
  }

  /// The heights while the footer says why a pick failed, or not.
  func failing(_ failing: Bool) -> SlashHeights {
    var heights = self
    heights.failing = failing && stacks
    return heights
  }

  /// Whether a row's parts stand one under the other.
  var stacks: Bool { lines != nil }

  /// Rows seen at once, with room to spare.
  static let visibleRows = 8

  func row(_ item: SlashController.Item) -> CGFloat {
    let least = max(LLA.Metrics.row, PickerMetrics.rowHeight)
    guard let lines, let first = firstLine(item) else { return least }
    let hasNotes = item.secondary != nil || item.trailing != nil || item.isCurrent
    // Under a command its title, and under a value's first name its second.
    let hasSecond = item.command != nil || item.parts != nil
    let words = first + (hasSecond ? lines.title : 0) + (hasNotes ? lines.note : 0)
    return max(words + 2 * LLA.Space.xs, least)
  }

  /// The height of a stacked row's first line, its command or else its title; nil where a row is one line.
  func firstLine(_ item: SlashController.Item) -> CGFloat? {
    lines.map { item.command == nil ? $0.title : $0.command }
  }

  var heading: CGFloat { max(PickerMetrics.sectionHeight, lines.map { $0.heading + 2 * LLA.Space.xs } ?? 0) }

  var footer: CGFloat {
    max(PickerMetrics.footerHeight, lines.map { $0.note * (failing ? 2 : 1) + 2 * LLA.Space.xs } ?? 0)
  }

  /// The hairline and the footer under the rows.
  var underRows: CGFloat { 1 + footer }

  /// The whole card's height with room to spare, for placing it before it is drawn: its rows and headings, up
  /// to `visibleRows` rows under three headings (the thread's commands, the workspace's and the runtime's),
  /// and its footer.
  func full(_ sections: [SlashController.Section]) -> CGFloat {
    let rows = sections.flatMap(\.items).map(row)
    let headings = CGFloat(sections.filter { $0.title != nil }.count)
    let most = rows.prefix(Self.visibleRows).reduce(0, +) + 3 * heading
    return min(rows.reduce(0, +) + headings * heading, most) + 2 * PickerMetrics.inset + underRows
  }

  /// The least the card is cut to: one heading and one whole row, whichever it is, over the footer, so every
  /// command can be scrolled to, read and picked. Where rows stack this can cover the field, so a list with
  /// no heading then leaves no room for one.
  func least(_ sections: [SlashController.Section]) -> CGFloat {
    let hasHeading = lines == nil || sections.contains { $0.title != nil }
    return (hasHeading && !failing ? heading : 0) + (sections.flatMap(\.items).map(row).max() ?? 0)
      + 2 * PickerMetrics.inset + underRows
  }

  /// What stands over the first row: the card's inset and a heading.
  func head(_ sections: [SlashController.Section]) -> CGFloat {
    PickerMetrics.inset + (sections.first?.title == nil || failing ? 0 : heading)
  }
}

extension SlashFit {
  /// Where the card stands and the heights its parts are drawn at. `failing` says the footer has a failure to
  /// say: its second line is there only where it puts no more of the card over the field. In a smaller room
  /// the footer keeps its ordinary height, and the words are drawn smaller in it.
  static func of(
    _ placement: SlashPlacement, field: CGRect, screen: CGFloat, sections: [SlashController.Section],
    heights: SlashHeights, failing: Bool
  ) -> (fit: SlashFit, heights: SlashHeights) {
    func fit(_ heights: SlashHeights) -> SlashFit {
      of(
        placement, field: field, screen: screen, full: heights.full(sections), least: heights.least(sections),
        head: heights.head(sections))
    }
    let plain = fit(heights)
    guard failing else { return (plain, heights) }
    let failingHeights = heights.failing(true)
    let withFailure = fit(failingHeights)
    return withFailure.overField > plain.overField ? (plain, heights) : (withFailure, failingHeights)
  }
}

/// The `/` list's heights at the text size of the view that reads them. Each line grows with the text style
/// its face does.
@propertyWrapper struct ScaledSlashHeights: DynamicProperty {
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .callout) private var command = LLAFont.scale.code * LLAFont.monoLine
  @ScaledMetric(relativeTo: LLAFont.scale.rowStyle) private var title = LLAFont.scale.row * LLAFont.sansLine
  @ScaledMetric(relativeTo: .caption) private var note = LLAFont.scale.caption * LLAFont.sansLine
  /// A runtime command's argument, in the mono face.
  @ScaledMetric(relativeTo: .footnote) private var argument = LLAFont.scale.codeSmall * LLAFont.monoLine
  @ScaledMetric(relativeTo: .subheadline) private var heading = LLAFont.scale.small * LLAFont.sansLine

  var wrappedValue: SlashHeights {
    SlashHeights(
      typeSize,
      lines: SlashHeights.Lines(
        command: command.rounded(.up), title: title.rounded(.up), note: max(note, argument).rounded(.up),
        heading: heading.rounded(.up)))
  }
}
