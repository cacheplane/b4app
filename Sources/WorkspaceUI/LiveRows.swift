import WorkspaceProtocol

/// The open thread's items as its events said them, and the one rule for them against a read or a page.
/// An item does not say how new it is, so each is kept with the sequence of the event it was heard by.
///
/// Against a `thread.read` taken at a position of the event stream:
/// - An item heard after the position stands, even if the read lacks it.
/// - Of an item heard at or before it, the read's row stands.
/// - One that the read lacks and that was not heard after it goes, if the read is whole (`local`). Any other
///   read holds only what was heard live, and removes nothing.
/// - A read from before the last one taken says nothing. An event at or before that one's position writes
///   no row, and its end is still noted where pages are read.
///
/// Against a page from the thread's Mac, which has no place in this stream but that of its asking:
/// - An item whose end was heard, or that was heard after the page was asked for, stands.
/// - Otherwise the page's copy stands, as for an item known only from a read, which may have gone on unheard.
///
/// Turns are not here: they say how new they are (`updatedAt`), and go by it in
/// `WorkspaceModel.upToDate(_:asked:)`.
nonisolated struct LiveRows {
  /// What an item's event says of its end. `unfinished` restates an old row after a gap
  /// (`MirrorTransport.cleared`).
  nonisolated enum End: Sendable { case open, ended, unfinished }

  /// An item of a page from the Mac, and the last event applied when the page was asked for.
  nonisolated struct Page: Equatable {
    var item: DisplayItem
    var askedAt: Int
  }

  /// `keptNewer`: at least one item heard after the read stood over it.
  nonisolated struct Adopted: Equatable {
    var items: [DisplayItem]
    var keptNewer: Bool
  }

  private nonisolated struct Row {
    var item: DisplayItem
    /// Where `item` itself is from: its event's sequence, or the position of the read that gave it.
    var itemAt: Int
    /// The last event that said something new of the item; 0 if none did.
    var heardAt: Int
    /// Whether the last event heard was the item's end.
    var ended: Bool
  }

  private var rows: [String: Row] = [:]
  /// The position of the last read taken, and whether it was whole.
  private var taken: Int?
  private var isWhole = false
  /// The items of the last read taken, while it is a whole one: of those it covers, `rows` holds none.
  private var whole: [String: DisplayItem] = [:]

  /// How many heard rows are held (for tests: a local thread must not grow it).
  var count: Int { rows.count }

  /// False when a read already covers the row, which must then not be written. Such a row may still be
  /// recorded, when that read was not whole, and the next `adopt` or `over` shows it. `unplaced`: the event
  /// has no sequence of its own, so its row is always taken.
  mutating func hear(_ item: DisplayItem, at sequence: Int, _ end: End, unplaced: Bool = false) -> Bool {
    let covered = !unplaced && taken.map { sequence <= $0 } ?? false
    if covered, isWhole { return false }
    var row = rows[item.id] ?? Row(item: item, itemAt: sequence, heardAt: 0, ended: false)
    // A covered event can still be newer than the row held, when the read that covers it lacked the item.
    if !covered || sequence > row.itemAt {
      row.item = item
      row.itemAt = sequence
    }
    if end != .unfinished { row.heardAt = sequence }
    row.ended = end == .ended
    rows[item.id] = row
    return !covered
  }

  /// Nil when a newer read was taken before: this one's items say nothing.
  mutating func adopt(_ read: ThreadRead.Result, at position: Int, over pages: [Page]) -> Adopted? {
    if let taken, position < taken { return nil }
    taken = position
    isWhole = read.history == .local
    let given = Dictionary(read.items.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    let keptNewer = rows.values.contains { $0.heardAt > position && given[$0.item.id] != $0.item }

    if isWhole {
      whole = given
      rows = rows.filter { $0.value.heardAt > position }
    } else {
      whole = [:]
      for (id, item) in given {
        var row = rows[id] ?? Row(item: item, itemAt: position, heardAt: 0, ended: false)
        if row.heardAt > position { continue }
        row.item = item
        row.itemAt = position
        rows[id] = row
      }
    }
    return Adopted(items: over(pages), keptNewer: keptNewer)
  }

  /// All that is known of the thread's items, by `(sequence, id)`: the last read's with those heard since over
  /// them if it was whole, and otherwise the pages with the live items over them.
  func over(_ pages: [Page]) -> [DisplayItem] {
    var items = rows.mapValues(\.item)
    if isWhole { return Self.ordered(whole.merging(items) { _, heard in heard }) }
    for page in pages {
      if let row = rows[page.item.id], row.ended || row.heardAt > page.askedAt { continue }
      items[page.item.id] = page.item
    }
    return Self.ordered(items)
  }

  private static func ordered(_ items: [String: DisplayItem]) -> [DisplayItem] {
    items.values.sorted { ($0.sequence, $0.id) < ($1.sequence, $1.id) }
  }
}
