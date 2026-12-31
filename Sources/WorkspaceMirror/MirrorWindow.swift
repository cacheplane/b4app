import Foundation
import WorkspaceProtocol
import WorkspaceSync

/// The hub's window on the phone. The hub leaves the transcripts (`displayItems`) of threads outside an
/// account's window out of what it serves, and says which. The mirror drops a transcript as its thread is
/// withdrawn, and owes a fetch of it once it is served again, because the feed only moves forward.
///
/// These writes follow the hub, so they queue nothing in the outbox and delete nothing for the user.
extension MirrorStore {
  /// Follows a pull's window entries, in one transaction. An entry for a thread the mirror does not hold
  /// is ignored. A thread that is served is always owed a fetch, whatever was stored: a page can stop
  /// short of the withdrawal it already obeys, so the phone may have missed items it was never told of.
  public func applyWindow(_ entries: [WindowEntry]) throws {
    guard !entries.isEmpty else { return }
    try locked {
      try transaction {
        for entry in entries {
          if !entry.served { try deleteTranscript(entry.threadId) }
          try storeWindow(entry)
        }
        try forgetUndecodableItems()
      }
    }
  }

  /// Where the thread's transcript is. A thread with no state is `local`, and so is a withheld one that
  /// never had messages: there is nothing on the Mac to read. The hub says `hasTranscript` only as a thread
  /// is withheld, so a turn that has come since means there are messages now.
  public func historyState(threadId: String) throws -> ThreadHistoryState {
    try locked { try historyStateLocked(threadId: threadId) }
  }

  /// The items the mirror holds and where the transcript is, read together: a transcript that lands or goes
  /// between the two would look like a thread with no messages.
  func transcript(threadId: String) throws -> (items: [DisplayItem], history: ThreadHistoryState) {
    try locked { (try itemsLocked(threadId: threadId), try historyStateLocked(threadId: threadId)) }
  }

  func historyStateLocked(threadId: String) throws -> ThreadHistoryState {
    let row = try query(
      #"SELECT "served", "hasTranscript" FROM "threadWindow" WHERE "threadId" = ?"#, [.text(threadId)]
    ).first
    guard let row else { return .local }
    guard row["served"] == .integer(0) else { return .loading }
    if row["hasTranscript"] == .integer(1) { return .onMac }
    // The hub re-sends the flag only when `served` changes, so false may be stale: a turn means messages.
    let turns = try query(#"SELECT 1 FROM "turns" WHERE "threadId" = ? LIMIT 1"#, [.text(threadId)])
    return turns.isEmpty ? .local : .onMac
  }

  /// The threads whose transcript is to be fetched.
  func owedTranscripts() throws -> [String] {
    try locked {
      try query(#"SELECT "threadId" FROM "threadWindow" WHERE "fetchOwed" = 1 ORDER BY "threadId""#)
        .compactMap { if case .text(let id)? = $0["threadId"] { id } else { nil } }
    }
  }

  /// Empties the thread's transcript before its pages arrive, so an item the hub deleted meanwhile goes.
  func beginTranscript(threadId: String) throws {
    try locked {
      try transaction {
        try deleteTranscript(threadId)
        try forgetUndecodableItems()
      }
    }
  }

  /// Applies a page of the transcript, unless the thread is no longer owed one (nil): it was withdrawn
  /// while the page was on its way.
  ///
  /// The page may be ahead of the feed and name a turn that has not arrived. That item is stored without
  /// its turn rather than refused; the feed brings the turn, and then the change that named it.
  func applyTranscript(_ changes: [StoredChange], threadId: String) throws -> AppliedBatch? {
    try locked {
      try transaction {
        let owed = try query(
          #"SELECT 1 FROM "threadWindow" WHERE "threadId" = ? AND "fetchOwed" = 1"#, [.text(threadId)])
        guard !owed.isEmpty else { return nil }
        var state = BatchState()
        try applyChanges(try changes.map(withoutMissingTurn), into: &state)
        return try finish(state)
      }
    }
  }

  /// The fetch is over, because every page is applied or the hub does not have the thread: the thread has
  /// no state any more.
  func finishTranscript(threadId: String) throws {
    try locked {
      try run(#"DELETE FROM "threadWindow" WHERE "threadId" = ? AND "fetchOwed" = 1"#, [.text(threadId)])
    }
  }

  // MARK: - Inside the open transaction

  /// Stores the entry, owing a fetch when it is served, if the mirror holds its thread.
  func storeWindow(_ entry: WindowEntry) throws {
    let served: Bind = .integer(entry.served ? 1 : 0)
    try run(
      """
      INSERT INTO "threadWindow" ("threadId", "served", "hasTranscript", "fetchOwed")
      SELECT "id", ?, ?, ? FROM "threads" WHERE "id" = ?
      ON CONFLICT ("threadId") DO UPDATE SET "served" = excluded."served",
        "hasTranscript" = excluded."hasTranscript", "fetchOwed" = excluded."fetchOwed"
      """, [served, .integer(entry.hasTranscript ? 1 : 0), served, .text(entry.threadId)])
  }

  private func deleteTranscript(_ threadId: String) throws {
    try run(#"DELETE FROM "displayItems" WHERE "threadId" = ?"#, [.text(threadId)])
  }

  private func forgetUndecodableItems() throws {
    try exec(
      """
      DELETE FROM "undecodableRows" WHERE "table" = 'displayItems' AND NOT EXISTS (
        SELECT 1 FROM "displayItems" WHERE "id" = "undecodableRows"."rowId")
      """)
  }

  private func withoutMissingTurn(_ change: StoredChange) throws -> StoredChange {
    guard var row = change.value?.objectValue, let turnId = row["turnId"]?.stringValue,
      try !exists("turns", key: "id", turnId)
    else { return change }
    var change = change
    row["turnId"] = .null
    change.value = .object(row)
    return change
  }
}

extension AppliedBatch {
  /// Follows the window entries applied after the batch: each thread is touched, so an open one is read
  /// again, and an item whose transcript has gone is not announced.
  mutating func follow(_ window: [WindowEntry]) {
    guard !window.isEmpty else { return }
    touchedThreadIds.formUnion(window.map(\.threadId))
    let withheld = Set(window.filter { !$0.served }.map(\.threadId))
    touchedItems.removeAll { withheld.contains($0.threadId) }
  }
}
