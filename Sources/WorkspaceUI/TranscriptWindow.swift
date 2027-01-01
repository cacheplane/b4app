import WorkspaceProtocol

/// Which of a thread's rows are drawn.
extension DenseTranscript {
  /// How many rows a thread draws before "Show earlier": the transcript lays out every row it draws.
  static let page = 150

  /// Compact pages also lay out both neighbours. Start with a few screens
  /// of recent messages. Show earlier still adds a full page.
  static let tabPage = 12

  /// The latest part of a thread's rows, and how many earlier ones it leaves out.
  struct Window: Equatable, Sendable {
    var hidden: Int
    var entries: [Entry]
    /// How many rows it leaves out below.
    var later = 0
    /// The id of the run the cut falls inside, which is its first entry's, above the cut. Nil when the first
    /// entry drawn begins its run.
    var firstRun: String? = nil
  }

  /// The last `shown` entries, begun at a user's message when one stands within a fifth of the window (at most 30 rows)
  /// before the cut, so a turn is not begun in its middle when its start is near.
  static func window(_ entries: [Entry], shown: Int) -> Window {
    guard entries.count > shown, shown > 0 else { return Window(hidden: 0, entries: entries) }
    var start = entries.count - shown
    let reach = max(start - min(page, shown) / 5, 0)
    if let turnStart = entries[reach..<start + 1].lastIndex(where: { entry in
      if case .item(let item) = entry { return item.role == .user }
      return false
    }) {
      start = turnStart
    }
    return Window(hidden: start, entries: Array(entries[start...]), firstRun: runCut(at: start, in: entries))
  }

  /// The id of the run that a cut before `start` falls inside; nil when a run begins there.
  private static func runCut(at start: Int, in entries: [Entry]) -> String? {
    var first = start
    while first > 0, joins(entries[first], after: entries[first - 1]) { first -= 1 }
    return first == start ? nil : entries[first].id
  }
}
