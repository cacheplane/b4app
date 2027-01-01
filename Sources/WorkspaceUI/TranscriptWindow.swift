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

  /// Which rows a window draws.
  enum Extent {
    /// The last rows, this many of them.
    case latest(Int)
    /// The rows a reader had, wherever the thread has gone since.
    case held(Place)
  }

  /// The rows drawn when a reader stopped following the thread.
  struct Place: Equatable {
    /// The first row drawn then.
    var first: String
    /// Every row drawn then.
    var rows: Set<String>
    /// How many rows were asked for above them since.
    var earlier = 0
  }

  /// The most rows a held window draws below the last one the reader had; later ones wait. 300 is a choice, not a
  /// measurement.
  static let heldLimit = 2 * page

  /// The last `shown` entries.
  static func window(_ entries: [Entry], shown: Int) -> Window {
    window(entries, .latest(shown))
  }

  /// The entries an extent draws.
  ///
  /// The latest ones begin at a user's message when one stands within a fifth of the window (at most 30 rows) before
  /// the cut, so a turn is not begun in its middle when its start is near.
  ///
  /// A held window begins at the first of the reader's rows still there, less the earlier ones asked for. It looks
  /// back in the same way only when that is not the row the hold began with, since otherwise the start would move
  /// under the reader. With none of the reader's rows left, it is the latest page.
  static func window(_ entries: [Entry], _ extent: Extent) -> Window {
    switch extent {
    case .latest(let shown):
      guard entries.count > shown, shown > 0 else { return Window(hidden: 0, entries: entries) }
      let start = turnStart(before: entries.count - shown, window: shown, in: entries)
      return Window(
        hidden: start, entries: Array(entries[start...]), firstRun: runCut(at: start, in: entries))
    case .held(let place):
      guard let first = entries.firstIndex(where: { place.rows.contains($0.id) }),
        let last = entries.lastIndex(where: { place.rows.contains($0.id) })
      else { return window(entries, .latest(page)) }
      var start = max(first - place.earlier, 0)
      if place.earlier > 0 || entries[first].id != place.first {
        start = turnStart(before: start, window: place.rows.count, in: entries)
      }
      let end = min(last + 1 + heldLimit, entries.count)
      return Window(
        hidden: start, entries: Array(entries[start..<end]), later: entries.count - end,
        firstRun: runCut(at: start, in: entries))
    }
  }

  /// The nearest user's message at or before `start`, no further back than a fifth of a window of `count` rows (at most
  /// a fifth of a page); `start` when there is none.
  private static func turnStart(before start: Int, window count: Int, in entries: [Entry]) -> Int {
    let reach = max(start - min(page, count) / 5, 0)
    return entries[reach..<start + 1].lastIndex { entry in
      if case .item(let item) = entry { return item.role == .user }
      return false
    } ?? start
  }

  /// The id of the run that a cut before `start` falls inside; nil when a run begins there.
  private static func runCut(at start: Int, in entries: [Entry]) -> String? {
    var first = start
    while first > 0, joins(entries[first], after: entries[first - 1]) { first -= 1 }
    return first == start ? nil : entries[first].id
  }
}
