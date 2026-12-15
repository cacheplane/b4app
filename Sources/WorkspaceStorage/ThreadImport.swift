import Foundation
import WorkspaceProtocol

extension WorkspaceDatabase {
  // This Mac's settings are included in backups but never enter the change log. A binding survives
  // an empty display cache and predates any turn sent by this app.
  private static func importKey(_ threadId: String) -> String { "thread.import.\(threadId)" }

  public func importDirectory(threadId: String) throws -> String? {
    guard let value = try settings(key: Self.importKey(threadId)) else { return nil }
    guard let directory = value.stringValue, directory.hasPrefix("/") else {
      throw WorkspaceError(.protocolInvalid, "The imported session's folder record is invalid.")
    }
    return directory
  }

  /// The hub acknowledges a prefix of changes by sequence. A later writer must not publish
  /// a higher sequence while these rows are still uncommitted. Protect error output too:
  /// a rejected jsonb value can include part of the transcript in the database diagnostic.
  func writeImportedHistory<T>(_ body: (PostgresConnection) throws -> T) throws -> T {
    try write(exclusive: true) { c in
      try ProtocolGrantProtection.establish(c)
      do {
        return try body(c)
      } catch let error as PostgresError {
        if Self.isDataError(error) {
          throw WorkspaceError(
            .protocolInvalid, "This session contains data the workspace cannot store.",
            details: ["reason": "invalid_history"])
        }
        throw WorkspaceError(.internalError, "The workspace could not save the imported session.")
      }
    }
  }

  /// Recheck ownership under the connection lock. A different caller may have finished an import
  /// during the runtime read. The event router resolves a native id within a connection, even across
  /// scope changes, so an existing owner (including a tombstone) always wins.
  public func commitImport(
    _ thread: ConversationThread, connection: Connection, directory: String, groupByFolder: Bool,
    items: [SnapshotItem]
  ) throws -> (thread: ConversationThread, createdEnvironmentId: String?) {
    try writeImportedHistory { c in
      guard
        let current = try one(
          c, Connection.self, #"SELECT * FROM connections WHERE id = $1 FOR UPDATE"#, [connection.id]),
        current.id == thread.connectionId, current.enabled, current.kind == connection.kind,
        current.target == connection.target, current.profileRevision == connection.profileRevision,
        current.nativeScope == thread.nativeScope, !thread.nativeScope.isEmpty
      else {
        throw WorkspaceError(.identityChanged, "The connection changed during import. Check it and retry.")
      }
      if let owner = try one(
        c, ConversationThread.self,
        #"SELECT * FROM threads WHERE "connectionId" = $1 AND "nativeThreadId" = $2 LIMIT 1"#,
        [connection.id, thread.nativeThreadId])
      {
        throw Self.alreadyImported(owner)
      }

      var bound = thread
      var created: String?
      if groupByFolder {
        if let id = try c.execute(
          #"SELECT "environmentId" FROM "environmentFolders" WHERE path = $1 FOR SHARE"#, [directory]
        ).rows.first?.text("environmentId") {
          bound.environmentId = id
        } else {
          let environment = WorkEnvironment(id: UUID().uuidString.lowercased())
          let folder = EnvironmentFolder(
            id: UUID().uuidString.lowercased(), environmentId: environment.id, path: directory)
          try insert(c, "environments", environment)
          try insert(c, "environmentFolders", folder)
          bound.environmentId = environment.id
          created = environment.id
        }
      }
      try insert(c, "threads", bound)
      try c.execute(
        #"INSERT INTO settings ("key", "value") VALUES ($1, to_jsonb($2::text))"#,
        [Self.importKey(bound.id), directory])
      _ = try mergeSnapshotItems(c, threadId: bound.id, items: items)
      return (bound, created)
    }
  }

  public static func alreadyImported(_ existing: ConversationThread) -> WorkspaceError {
    let message =
      existing.userDeletedAt == nil
      ? "Session \(existing.nativeThreadId) is already the thread \"\(existing.title)\"."
      : "Session \(existing.nativeThreadId) was the thread \"\(existing.title)\", which was deleted."
    return WorkspaceError(.protocolInvalid, message, details: ["threadId": .string(existing.id)])
  }
}
