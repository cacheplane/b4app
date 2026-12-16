import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceStorage

private func seedThread(_ db: WorkspaceDatabase, _ id: String = "t1") throws {
  if try db.connection(id: "c1") == nil {
    _ = try db.insertConnection(
      Connection(id: "c1", kind: .codex, label: "Codex", target: "/usr/local/bin/codex"))
  }
  _ = try db.insertThread(
    ConversationThread(
      id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: "First", context: "/tmp/p"))
}

private func insertTask(
  _ db: WorkspaceDatabase, id: String = "task1", threadId: String = "t1", nativeId: String = "native1"
) throws {
  try db.write { c in
    try c.execute(
      """
      INSERT INTO "backgroundTasks" ("id", "threadId", "runtime", "kind", "nativeId", "status", "title", "details", "startedAt", "updatedAt")
      VALUES ($1, $2, 'claude', 'terminal', $3, 'running', 'dev server', '{"v": 1, "command": "npm run dev"}'::jsonb, 'now', 'now')
      """, [id, threadId, nativeId])
  }
}

@Suite struct BackgroundTaskSchemaTests {
  @Test func theTableLogsItsChangesWholeRowThenPerColumn() throws {
    let db = try WorkspaceDatabase.temporary()
    try seedThread(db)
    try insertTask(db)
    try db.write { c in
      try c.execute("UPDATE \"backgroundTasks\" SET \"status\" = 'completed' WHERE \"id\" = 'task1'")
    }
    let changes = try db.changes(after: 0).filter { $0.table == "backgroundTasks" }
    #expect(changes.map(\.op) == ["insert", "update"])
    #expect(changes[0].rowId == "task1")
    #expect(changes[0].value?["details"]?["command"] == .string("npm run dev"))
    #expect(changes[1].column == "status")
    #expect(changes[1].value == .string("completed"))
  }

  @Test func deletingARowLogsATombstone() throws {
    let db = try WorkspaceDatabase.temporary()
    try seedThread(db)
    try insertTask(db)
    try db.write { c in try c.execute("DELETE FROM \"backgroundTasks\" WHERE \"id\" = 'task1'") }
    let last = try #require(try db.changes(after: 0).filter { $0.table == "backgroundTasks" }.last)
    #expect(last.op == "delete")
    #expect(last.rowId == "task1")
  }

  @Test func deletingAThreadRemovesItsTasks() throws {
    let db = try WorkspaceDatabase.temporary()
    try seedThread(db)
    try insertTask(db)
    try db.write { c in try c.execute("DELETE FROM \"threads\" WHERE \"id\" = 't1'") }
    let count = try db.read {
      try $0.execute("SELECT count(*) AS n FROM \"backgroundTasks\"").rows.first?.text("n")
    }
    #expect(count == "0")
  }

  @Test func nativeIdIsUniquePerThread() throws {
    let db = try WorkspaceDatabase.temporary()
    try seedThread(db)
    try seedThread(db, "t2")
    try insertTask(db)
    #expect(throws: (any Error).self) { try insertTask(db, id: "task2") }
    try insertTask(db, id: "task3", threadId: "t2")
  }

  @Test func noTaskColumnIsClocked() throws {
    let db = try WorkspaceDatabase.temporary()
    try seedThread(db)
    try insertTask(db)
    try db.write {
      try $0.execute("UPDATE \"backgroundTasks\" SET \"status\" = 'completed' WHERE \"id\" = 'task1'")
    }
    let count = try db.read {
      try $0.execute("SELECT count(*) AS n FROM \"columnClocks\" WHERE \"table\" = 'backgroundTasks'")
        .rows.first?.text("n")
    }
    #expect(count == "0")
  }

  @Test func tasksSeenAtIsClocked() throws {
    let db = try WorkspaceDatabase.temporary()
    try seedThread(db)
    let before = try #require(try db.columnClock(table: "threads", rowId: "t1", column: "tasksSeenAt"))
    try db.write {
      try $0.execute("UPDATE \"threads\" SET \"tasksSeenAt\" = 'now' WHERE \"id\" = 't1'")
    }
    let after = try #require(try db.columnClock(table: "threads", rowId: "t1", column: "tasksSeenAt"))
    #expect(after > before)
    #expect(try db.changes(after: 0).contains { $0.table == "threads" && $0.column == "tasksSeenAt" })
  }
}
