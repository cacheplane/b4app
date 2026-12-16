import Foundation
import WorkspaceProtocol

extension MirrorStore {
  /// A thread's background tasks: those with no `endedAt` and those that ended at or after `endedSince`
  /// (bytewise, like every timestamp here), ordered by `startedAt`, then `id`.
  public func backgroundTasks(threadId: String, endedSince: String) throws -> [BackgroundTask] {
    try locked {
      try all(
        BackgroundTask.self, "backgroundTasks",
        """
        SELECT * FROM "backgroundTasks"
        WHERE "threadId" = ? AND ("endedAt" IS NULL OR "endedAt" >= ?)
        ORDER BY "startedAt", "id"
        """, [.text(threadId), .text(endedSince)])
    }
  }

  public func backgroundTask(id: String) throws -> BackgroundTask? {
    try locked {
      try one(
        BackgroundTask.self, "backgroundTasks", #"SELECT * FROM "backgroundTasks" WHERE "id" = ?"#,
        [.text(id)])
    }
  }
}
