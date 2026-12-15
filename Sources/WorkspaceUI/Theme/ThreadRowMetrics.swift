import SwiftUI
import WorkspaceProtocol

/// A full-size thread row's numbers. `current` is this platform's.
struct ThreadRowMetrics: Equatable, Sendable {
  var height: CGFloat
  var verticalPadding: CGFloat
  var titleLine: CGFloat
  var lineGap: CGFloat
  var statusLine: CGFloat
  var columnGap: CGFloat
  var statusSize: CGFloat
  var statusStyle: Font.TextStyle
  var accessoryGlyph: CGFloat
  var accessoryText: CGFloat
  var accessoryStyle: Font.TextStyle
  /// Glyph to text, inside one accessory.
  var accessoryInnerGap: CGFloat
  /// Accessory to accessory.
  var accessorySpacing: CGFloat

  static let mac = ThreadRowMetrics(
    height: 44, verticalPadding: 6, titleLine: 16, lineGap: 2, statusLine: 14, columnGap: 8,
    statusSize: 11, statusStyle: .caption2, accessoryGlyph: 9, accessoryText: 10.5,
    accessoryStyle: .caption2, accessoryInnerGap: 3, accessorySpacing: 8)

  static let phone = ThreadRowMetrics(
    height: 60, verticalPadding: 9, titleLine: 22, lineGap: 2, statusLine: 18, columnGap: 10,
    statusSize: 13, statusStyle: .footnote, accessoryGlyph: 10, accessoryText: 12,
    accessoryStyle: .caption, accessoryInnerGap: 3, accessorySpacing: 8)

  static var current: ThreadRowMetrics {
    #if os(iOS)
      .phone
    #else
      .mac
    #endif
  }
}

enum ThreadRowSize: Equatable, Sendable {
  case full, quiet

  /// The one place that decides which rows are full-size. `rank` is the state the list ranks the
  /// thread by (`ListLayout.rank`), so a held selected thread keeps its size.
  static func of(_ thread: ConversationThread, selection: ListLayout.Selection?) -> ThreadRowSize {
    // Background tasks (a later plan) add: || runningTasks > 0 || failedTasks > 0
    ListLayout.rank(thread, selection: selection) == .quiet ? .quiet : .full
  }
}

extension LLAFont {
  /// A full-size row's status line.
  static var rowStatus: Font {
    let metrics = ThreadRowMetrics.current
    return sans(metrics.statusSize, relativeTo: metrics.statusStyle)
  }

  /// A full-size row's accessories (the diff, the counts).
  static var rowAccessory: Font {
    let metrics = ThreadRowMetrics.current
    return mono(metrics.accessoryText, relativeTo: metrics.accessoryStyle)
  }
}
