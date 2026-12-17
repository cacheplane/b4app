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

  /// SQL true for a request the phone has queued a dismissal of (`r` is `runtimeRequests`).
  static let queuedDismissal = #"r."id" IN (SELECT "requestId" FROM "questionDismissals")"#

  /// Queue the dismissal a swiped notification stands for. Only a `request:<id>` key whose request is a
  /// pending Codex async question is queued; any other notification queues nothing (false). True when
  /// the dismissal is queued, now or by an earlier swipe.
  public func queueQuestionDismissal(notificationKey key: String) throws -> Bool {
    guard key.hasPrefix("request:") else { return false }
    let id = String(key.dropFirst("request:".count))
    guard !id.isEmpty else { return false }
    return try locked {
      try transaction {
        let rows = try query(
          """
          SELECT "threadId" FROM "runtimeRequests"
          WHERE "id" = ? AND "state" = 'pending' AND "kind" = 'user_question'
            AND json_extract("payload", '$.request.async') = 1
          """, [.text(id)])
        guard case .text(let threadId)? = rows.first?["threadId"] else { return false }
        try run(
          #"INSERT OR IGNORE INTO "questionDismissals" ("requestId", "threadId", "createdAt") VALUES (?, ?, ?)"#,
          [.text(id), .text(threadId), .text(Timestamp.now())])
        return true
      }
    }
  }

  /// The dismissals still to send, oldest first. Entries whose request is no longer pending, or gone,
  /// are removed first: that answer already stands.
  public func queuedQuestionDismissals() throws -> [QueuedDismissal] {
    try locked {
      try run(
        """
        DELETE FROM "questionDismissals" WHERE "requestId" NOT IN (
          SELECT "id" FROM "runtimeRequests" WHERE "state" = 'pending')
        """)
      return try query(
        #"SELECT "requestId", "threadId" FROM "questionDismissals" ORDER BY "createdAt", "requestId""#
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
