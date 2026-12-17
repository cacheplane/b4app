import Foundation
import WorkspaceProtocol

extension MirrorStore {
  /// The subset of `keys` whose notification still announces something open, so the app removes the
  /// delivered ones that are not in it (the backstop for a withdrawal push that never arrived).
  ///
  /// - `request:<id>`: the request exists and is `pending`, and its thread is not deleted.
  /// - `turn:<id>`: the turn exists, its thread is not deleted, and the thread's `readTurnId` is nil
  ///   or names a turn created before it (`createdAt`, then `id`, bytewise, as the hub compares).
  ///   A read turn the mirror does not hold cannot be compared and leaves the notification up.
  /// - `task:<id>`: the task exists, is a failure (`failed`, or `lost` with `vanished` or
  ///   `runtimeExited`; the Mac's `failedTasks`), its thread is not deleted, and the thread's
  ///   `tasksSeenAt` is nil or before the task's `endedAt` (bytewise, as the hub withdraws: seen at or
  ///   after the end withdraws). A failure with no `endedAt` stays up only while nothing is seen. While
  ///   `snapshotOwed` (a file upgraded from before schema 13, which skipped task rows) every `task:`
  ///   key is outstanding, since a missing row proves nothing until the snapshot arrives.
  /// - Archiving a thread ends neither kind of notification (the hub withdraws only when a request is
  ///   answered or expires, when a turn is read, or when the thread or request is deleted); it only
  ///   takes the thread out of the badge and the list.
  /// - Anything else (an unknown id, another prefix, a malformed key) is not outstanding.
  public func stillOutstanding(keys: [String]) throws -> Set<String> {
    try locked {
      var outstanding = Set<String>()
      let owed =
        try query(#"SELECT "snapshotOwed" FROM "syncState" WHERE "id" = 1"#).first?["snapshotOwed"]
        == .integer(1)
      for key in Set(keys) {
        let isOutstanding: Bool
        if let id = Self.id(in: key, prefix: "request:") {
          isOutstanding = try requestIsOutstanding(id)
        } else if let id = Self.id(in: key, prefix: "turn:") {
          isOutstanding = try turnIsOutstanding(id)
        } else if let id = Self.id(in: key, prefix: "task:") {
          isOutstanding = try owed || taskIsOutstanding(id)
        } else {
          isOutstanding = false
        }
        if isOutstanding { outstanding.insert(key) }
      }
      return outstanding
    }
  }

  /// How many threads need the owner: non-archived, non-deleted threads that
  /// `Attention.countsTowardBadge` (approve, reply on a pending request, finished, and failed while
  /// unread). It reads the threads the list reads, so `activity` is populated and the state is the one
  /// the list shows. This is the app icon's badge, the same count as the hub's.
  public func needsYouCount() throws -> Int {
    try threads(includeArchived: false, connectionId: nil, query: nil)
      .filter(Attention.countsTowardBadge)
      .count
  }

  private static func id(in key: String, prefix: String) -> String? {
    guard key.hasPrefix(prefix) else { return nil }
    let id = String(key.dropFirst(prefix.count))
    return id.isEmpty ? nil : id
  }

  private func requestIsOutstanding(_ id: String) throws -> Bool {
    let rows = try query(
      """
      SELECT r."state" = 'pending' AND t."userDeletedAt" IS NULL AND NOT \(Self.queuedDismissal) AS "open"
      FROM "runtimeRequests" r JOIN "threads" t ON t."id" = r."threadId" WHERE r."id" = ?
      """, [.text(id)])
    return rows.first?["open"] == .integer(1)
  }

  private func taskIsOutstanding(_ id: String) throws -> Bool {
    // Text comparison is SQLite's BINARY collation, the bytewise order the hub and the Mac use.
    let rows = try query(
      """
      SELECT t."userDeletedAt" IS NULL
        AND (k."status" = 'failed'
          OR (k."status" = 'lost' AND k."endReason" IN ('vanished', 'runtimeExited')))
        AND (t."tasksSeenAt" IS NULL OR (k."endedAt" IS NOT NULL AND t."tasksSeenAt" < k."endedAt"))
        AS "open"
      FROM "backgroundTasks" k JOIN "threads" t ON t."id" = k."threadId" WHERE k."id" = ?
      """, [.text(id)])
    return rows.first?["open"] == .integer(1)
  }

  private func turnIsOutstanding(_ id: String) throws -> Bool {
    // `isRead`: the thread's read turn exists and is this turn or a later one. Plain `>` on text is
    // SQLite's default BINARY collation, the same bytewise order the hub uses.
    let rows = try query(
      """
      SELECT t."userDeletedAt" IS NULL AS "live",
        (rt."id" IS NOT NULL AND (rt."createdAt" > u."createdAt"
          OR (rt."createdAt" = u."createdAt" AND rt."id" >= u."id"))) AS "isRead"
      FROM "turns" u JOIN "threads" t ON t."id" = u."threadId"
      LEFT JOIN "turns" rt ON rt."id" = t."readTurnId" WHERE u."id" = ?
      """, [.text(id)])
    guard let row = rows.first else { return false }
    return row["live"] == .integer(1) && row["isRead"] != .integer(1)
  }
}
