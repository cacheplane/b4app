import Foundation
import WorkspaceProtocol

/// Swiping away a Codex question's notification dismisses it (the Codex async questions design). The
/// phone records the dismissal here at once, in a local table never synced, and from then on draws and
/// counts the question as gone; `QuestionDismissalFlusher` sends it to the Mac when it can. An entry
/// leaves once the Mac took it, or once the synced row is no longer pending (answered anywhere).
extension MirrorStore {
  /// A queued dismissal: the request and its thread.
  public struct QueuedDismissal: Equatable, Sendable {
    public var requestId: String
    public var threadId: String
  }

  /// SQL true for a Codex async question the phone has queued a dismissal of (`r` is
  /// `runtimeRequests`). The kind is checked here too, since an entry can be queued before its row is
  /// known (below) and must never hide any other request.
  static let queuedDismissal = """
    (r."id" IN (SELECT "requestId" FROM "questionDismissals") AND r."kind" = 'user_question' \
    AND coalesce(json_extract(r."payload", '$.request.async'), 0) = 1)
    """

  /// Whether `request` is a Codex async question the phone has queued a dismissal of: the same rule as
  /// `queuedDismissal`, for a request the relay announced before (or without) its row.
  public func isQueuedDismissal(_ request: RuntimeRequest) throws -> Bool {
    guard request.kind == .userQuestion, AsyncQuestions.isAsync(request.payload) else { return false }
    return try locked {
      try !query(
        #"SELECT 1 FROM "questionDismissals" WHERE "requestId" = ?"#, [.text(request.id)]
      ).isEmpty
    }
  }

  /// How long a dismissal queued before its request's row reached the mirror waits for the row.
  static let unconfirmedLifetime: TimeInterval = 24 * 3600

  /// Queue the dismissal a swiped notification stands for. A `request:<id>` key whose request is a
  /// pending Codex async question is queued; one whose request is anything else queues nothing (false).
  /// One whose row has not reached the mirror yet (the push's wake came late, or never) is queued
  /// unconfirmed: it takes effect when the row arrives as a pending async question, is dropped if the
  /// row is anything else, and lapses after `unconfirmedLifetime`. True when the dismissal is queued,
  /// now or by an earlier swipe.
  public func queueQuestionDismissal(notificationKey key: String) throws -> Bool {
    guard key.hasPrefix("request:") else { return false }
    let id = String(key.dropFirst("request:".count))
    guard !id.isEmpty else { return false }
    return try locked {
      try transaction {
        let rows = try query(
          """
          SELECT "threadId", "state" = 'pending' AND "kind" = 'user_question'
            AND coalesce(json_extract("payload", '$.request.async'), 0) = 1 AS "open"
          FROM "runtimeRequests" WHERE "id" = ?
          """, [.text(id)])
        var threadId = ""
        if let row = rows.first {
          guard row["open"] == .integer(1), case .text(let thread)? = row["threadId"] else { return false }
          threadId = thread
        }
        try run(
          #"INSERT OR IGNORE INTO "questionDismissals" ("requestId", "threadId", "createdAt") VALUES (?, ?, ?)"#,
          [.text(id), .text(threadId), .text(Timestamp.now())])
        return true
      }
    }
  }

  /// The dismissals to send, oldest first: those whose row is in the mirror as a pending async
  /// question. Entries whose row is anything else (answered elsewhere, or not an async question) are
  /// removed first, as are unconfirmed ones older than `unconfirmedLifetime`; unconfirmed ones younger
  /// than that are kept and not returned.
  public func queuedQuestionDismissals(now: Date = Date()) throws -> [QueuedDismissal] {
    try locked {
      try run(
        """
        DELETE FROM "questionDismissals" WHERE "requestId" IN (
          SELECT "id" FROM "runtimeRequests" WHERE NOT ("state" = 'pending' AND "kind" = 'user_question'
            AND coalesce(json_extract("payload", '$.request.async'), 0) = 1))
        """)
      try run(
        """
        DELETE FROM "questionDismissals" WHERE "createdAt" < ?
          AND "requestId" NOT IN (SELECT "id" FROM "runtimeRequests")
        """, [.text(Timestamp.string(from: now.addingTimeInterval(-Self.unconfirmedLifetime)))])
      return try query(
        """
        SELECT d."requestId", r."threadId" FROM "questionDismissals" d
        JOIN "runtimeRequests" r ON r."id" = d."requestId"
        ORDER BY d."createdAt", d."requestId"
        """
      )
      .compactMap { row in
        guard case .text(let requestId)? = row["requestId"], case .text(let threadId)? = row["threadId"]
        else { return nil }
        return QueuedDismissal(requestId: requestId, threadId: threadId)
      }
    }
  }

  public func removeQuestionDismissal(requestId: String) throws {
    try locked { try run(#"DELETE FROM "questionDismissals" WHERE "requestId" = ?"#, [.text(requestId)]) }
  }
}

/// Sends the queued dismissals to the Mac, each as a relayed `request.respond` with `decline: true`.
/// Sent, already answered (`staleRuntimeRequest`) or gone (`notFound`): the entry leaves. Anything else
/// (the Mac offline, no link, a timeout) keeps it for the next flush: after a swipe, when the relay
/// connects, and at every refresh. Nothing limits the tries; the entry leaves anyway once the synced
/// row is no longer pending.
public struct QuestionDismissalFlusher: Sendable {
  let store: MirrorStore
  let send: @Sendable (RequestRespond.Params) async throws -> Void

  public init(store: MirrorStore, send: @escaping @Sendable (RequestRespond.Params) async throws -> Void) {
    self.store = store
    self.send = send
  }

  public func flush() async {
    guard let queued = try? store.queuedQuestionDismissals() else { return }
    for entry in queued {
      do {
        try await send(RequestRespond.Params(requestId: entry.requestId, decline: true))
        try? store.removeQuestionDismissal(requestId: entry.requestId)
      } catch {
        let code = WorkspaceError.from(error).code
        if code == .staleRuntimeRequest || code == .notFound {
          try? store.removeQuestionDismissal(requestId: entry.requestId)
        }
      }
    }
  }
}
