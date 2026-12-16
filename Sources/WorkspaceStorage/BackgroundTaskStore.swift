import Foundation
import WorkspaceProtocol

/// The `backgroundTasks` table (migration 0018): one row per long-running process a runtime left behind,
/// unique on (`threadId`, `nativeId`). `BackgroundTaskService` is the only caller that writes. Timestamps
/// are ISO-8601 text, compared bytewise (`COLLATE "C"`).
extension WorkspaceDatabase {
  private static let openStatuses = "('running', 'stopping')"

  /// Insert the task, or when its (`threadId`, `nativeId`) is already there fill only what the stored row
  /// lacks: `turnId`, `displayItemId` and `stopHandle` when null, `title` when empty, and `details` keys
  /// it has not got (stored keys win). It never touches `id`, `status`, `endReason`, `startedAt` or
  /// `endedAt`, and `updatedAt` moves only when something changed. Returns the row as stored.
  @discardableResult
  public func upsertBackgroundTask(_ task: BackgroundTask) throws -> BackgroundTask {
    let details = try Self.detailsText(task.details)
    return try write { c in
      let sql = """
        INSERT INTO "backgroundTasks" (
          "id", "threadId", "turnId", "displayItemId", "parentTaskId", "runtime", "kind", "nativeId",
          "stopHandle", "status", "endReason", "title", "details", "stopRequestedAt", "startedAt",
          "endedAt", "updatedAt")
        VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13::jsonb, $14, $15, $16, $17)
        ON CONFLICT ("threadId", "nativeId") DO UPDATE SET
          "turnId" = COALESCE("backgroundTasks"."turnId", EXCLUDED."turnId"),
          "displayItemId" = COALESCE("backgroundTasks"."displayItemId", EXCLUDED."displayItemId"),
          "stopHandle" = COALESCE("backgroundTasks"."stopHandle", EXCLUDED."stopHandle"),
          "title" = CASE WHEN "backgroundTasks"."title" = '' THEN EXCLUDED."title"
            ELSE "backgroundTasks"."title" END,
          "details" = EXCLUDED."details" || "backgroundTasks"."details",
          "updatedAt" = CASE WHEN
              ("backgroundTasks"."turnId" IS NULL AND EXCLUDED."turnId" IS NOT NULL)
              OR ("backgroundTasks"."displayItemId" IS NULL AND EXCLUDED."displayItemId" IS NOT NULL)
              OR ("backgroundTasks"."stopHandle" IS NULL AND EXCLUDED."stopHandle" IS NOT NULL)
              OR ("backgroundTasks"."title" = '' AND EXCLUDED."title" <> '')
              OR (EXCLUDED."details" || "backgroundTasks"."details") IS DISTINCT FROM "backgroundTasks"."details"
            THEN EXCLUDED."updatedAt" ELSE "backgroundTasks"."updatedAt" END
        RETURNING *
        """
      let params: [String?] = [
        task.id, task.threadId, task.turnId, task.displayItemId, task.parentTaskId, task.runtime,
        task.kind, task.nativeId, task.stopHandle, task.status, task.endReason, task.title, details,
        task.stopRequestedAt, task.startedAt, task.endedAt, task.updatedAt,
      ]
      guard let stored = try one(c, BackgroundTask.self, sql, params) else {
        throw WorkspaceError(.internalError, "The task upsert returned no row.")
      }
      return stored
    }
  }

  public func backgroundTask(id: String) throws -> BackgroundTask? {
    try read { try byId($0, BackgroundTask.self, "backgroundTasks", id) }
  }

  public func backgroundTask(threadId: String, nativeId: String) throws -> BackgroundTask? {
    try read {
      try one(
        $0, BackgroundTask.self,
        "SELECT * FROM \"backgroundTasks\" WHERE \"threadId\" = $1 AND \"nativeId\" = $2",
        [threadId, nativeId])
    }
  }

  /// The thread's open rows and those that ended at or after `endedSince`, oldest start first.
  public func backgroundTasks(threadId: String, endedSince: String) throws -> [BackgroundTask] {
    try read {
      try all(
        $0, BackgroundTask.self,
        """
        SELECT * FROM "backgroundTasks" WHERE "threadId" = $1
          AND ("status" IN \(Self.openStatuses) OR "endedAt" COLLATE "C" >= $2 COLLATE "C")
        ORDER BY "startedAt" COLLATE "C", "id" COLLATE "C"
        """, [threadId, endedSince])
    }
  }

  public func openBackgroundTasks() throws -> [BackgroundTask] {
    try read {
      try all(
        $0, BackgroundTask.self,
        """
        SELECT * FROM "backgroundTasks" WHERE "status" IN \(Self.openStatuses)
        ORDER BY "startedAt" COLLATE "C", "id" COLLATE "C"
        """)
    }
  }

  public func openBackgroundTasks(threadId: String) throws -> [BackgroundTask] {
    try read {
      try all(
        $0, BackgroundTask.self,
        """
        SELECT * FROM "backgroundTasks" WHERE "threadId" = $1 AND "status" IN \(Self.openStatuses)
        ORDER BY "startedAt" COLLATE "C", "id" COLLATE "C"
        """, [threadId])
    }
  }

  /// Delete the rows that ended before `endedBefore` and return them. An open row (no `endedAt`) stays.
  public func deleteBackgroundTasks(endedBefore: String) throws -> [BackgroundTask] {
    try write { c in
      try all(
        c, BackgroundTask.self,
        """
        DELETE FROM "backgroundTasks" WHERE "endedAt" COLLATE "C" < $1 COLLATE "C" RETURNING *
        """, [endedBefore]
      ).sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }
  }

  /// Read the row, let `mutate` change it, and write it back in one transaction guarded by the status, so
  /// an end that lands first wins. nil when the row is missing or already terminal (nothing is written),
  /// and when `mutate` changes nothing the row is returned as it is. `updatedAt` moves when it changed.
  public func updateOpenBackgroundTask(
    id: String, _ mutate: @Sendable (inout BackgroundTask) -> Void
  ) throws -> BackgroundTask? {
    try write { c in
      guard
        let before = try one(
          c, BackgroundTask.self,
          "SELECT * FROM \"backgroundTasks\" WHERE \"id\" = $1 FOR UPDATE", [id]),
        before.isOpen
      else { return nil }
      var after = before
      mutate(&after)
      if after == before { return before }
      after.updatedAt = Timestamp.now()
      let sql = """
        UPDATE "backgroundTasks" SET "turnId" = $2, "displayItemId" = $3, "parentTaskId" = $4,
          "stopHandle" = $5, "status" = $6, "endReason" = $7, "title" = $8, "details" = $9::jsonb,
          "stopRequestedAt" = $10, "endedAt" = $11, "updatedAt" = $12
        WHERE "id" = $1 AND "status" IN \(Self.openStatuses) RETURNING *
        """
      return try one(
        c, BackgroundTask.self, sql,
        [
          id, after.turnId, after.displayItemId, after.parentTaskId, after.stopHandle, after.status,
          after.endReason, after.title, try Self.detailsText(after.details), after.stopRequestedAt,
          after.endedAt, after.updatedAt,
        ])
    }
  }

  /// End an open task in one statement guarded by its status; nil when it wrote nothing (the row is
  /// missing or already ended). `exitCode`, when given, is set into `details` (with `v` 1, so it reads).
  public func endBackgroundTask(
    id: String, status: String, endReason: String, endedAt: String, exitCode: Int?
  ) throws -> BackgroundTask? {
    try write { c in
      let details =
        exitCode == nil
        ? "\"details\"" : "\"details\" || jsonb_build_object('v', 1, 'exitCode', $5::int)"
      let sql = """
        UPDATE "backgroundTasks" SET "status" = $2, "endReason" = $3, "endedAt" = $4, "updatedAt" = $4,
          "details" = \(details)
        WHERE "id" = $1 AND "status" IN \(Self.openStatuses) RETURNING *
        """
      var params: [String?] = [id, status, endReason, endedAt]
      if let exitCode { params.append(String(exitCode)) }
      return try one(c, BackgroundTask.self, sql, params)
    }
  }

  private static func detailsText(_ details: JSONValue) throws -> String {
    String(decoding: try JSONCoding.encoder.encode(details), as: UTF8.self)
  }
}
