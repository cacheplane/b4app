import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceStorage

private func seeded() throws -> WorkspaceDatabase {
  let db = try WorkspaceDatabase.temporary()
  _ = try db.insertConnection(
    Connection(id: "c1", kind: .claude, label: "Claude", target: "/usr/local/bin/claude"))
  _ = try db.insertThread(
    ConversationThread(
      id: "t1", connectionId: "c1", nativeThreadId: "n1", title: "First", context: "/tmp/p",
      createdAt: "2026-10-31T09:00:00Z", updatedAt: "2026-10-31T09:00:00Z"))
  return db
}

private func task(
  _ id: String, native: String? = nil, status: String = "running", endedAt: String? = nil,
  started: String = "2026-10-31T09:00:00Z"
) -> BackgroundTask {
  BackgroundTask(
    id: id, threadId: "t1", runtime: "claude", nativeId: native ?? "n-\(id)", status: status,
    endReason: endedAt == nil ? nil : "exited", startedAt: started, endedAt: endedAt,
    updatedAt: "2026-10-31T09:00:00Z")
}

@Suite struct BackgroundTaskStoreTests {
  @Test func upsertInsertsThenFillsOnlyMissingFields() throws {
    let db = try seeded()
    var first = task("a", native: "x")
    first.title = ""
    first.details = .object(["v": .number(1), "command": .string("npm run dev")])
    try db.upsertBackgroundTask(first)
    var second = task("b", native: "x", status: "completed")
    second.title = "npm run dev"
    second.stopHandle = "p-1"
    second.details = .object([
      "v": .number(1), "command": .string("other"), "cwd": .string("/w"),
    ])
    let stored = try db.upsertBackgroundTask(second)
    #expect(stored.id == "a")
    #expect(stored.title == "npm run dev")
    #expect(stored.stopHandle == "p-1")
    #expect(stored.command == "npm run dev")
    #expect(stored.details.objectValue?["cwd"]?.stringValue == "/w")
    #expect(stored.status == "running")
    #expect(try db.openBackgroundTasks().count == 1)
    #expect(try db.backgroundTask(id: "b") == nil)
    #expect(try db.backgroundTask(threadId: "t1", nativeId: "x")?.id == "a")
  }

  @Test func upsertNeverRewritesTheTurnOrTheItem() throws {
    let db = try seeded()
    var first = task("a", native: "x")
    first.turnId = "t1"
    first.displayItemId = "i1"
    try db.upsertBackgroundTask(first)
    var second = task("b", native: "x")
    second.turnId = "t2"
    second.displayItemId = "i2"
    let stored = try db.upsertBackgroundTask(second)
    #expect(stored.turnId == "t1" && stored.displayItemId == "i1")
  }

  @Test func endWritesOnceAndTheSecondEndIsRefused() throws {
    let db = try seeded()
    try db.upsertBackgroundTask(task("a"))
    let ended = try #require(
      try db.endBackgroundTask(
        id: "a", status: "failed", endReason: "exited", endedAt: "2026-10-31T10:00:00Z", exitCode: 1))
    #expect(ended.status == "failed" && ended.exitCode == 1 && ended.endedAt == "2026-10-31T10:00:00Z")
    #expect(
      try db.endBackgroundTask(
        id: "a", status: "completed", endReason: "exited", endedAt: "2026-10-31T10:05:00Z", exitCode: 0)
        == nil)
    let row = try #require(try db.backgroundTask(id: "a"))
    #expect(row.status == "failed" && row.exitCode == 1 && row.endReason == "exited")
  }

  @Test func updateOpenRefusesATerminalRow() throws {
    let db = try seeded()
    try db.upsertBackgroundTask(task("a"))
    let changed = try db.updateOpenBackgroundTask(id: "a") { $0.status = "stopping" }
    #expect(changed?.status == "stopping")
    _ = try db.endBackgroundTask(
      id: "a", status: "stopped", endReason: "userStop", endedAt: "2026-10-31T10:00:00Z", exitCode: nil)
    #expect(try db.updateOpenBackgroundTask(id: "a") { $0.title = "nope" } == nil)
    #expect(try db.backgroundTask(id: "a")?.title == "")
    #expect(try db.updateOpenBackgroundTask(id: "missing") { $0.title = "x" } == nil)
  }

  @Test func tasksOfAThreadAreItsOpenRowsAndThoseEndedSince() throws {
    let db = try seeded()
    try db.upsertBackgroundTask(task("open", started: "2026-10-31T09:00:00Z"))
    try db.upsertBackgroundTask(
      task("recent", status: "completed", endedAt: "2026-11-01T08:00:00Z", started: "2026-10-31T09:01:00Z"))
    try db.upsertBackgroundTask(
      task("old", status: "completed", endedAt: "2026-10-31T08:00:00Z", started: "2026-10-31T09:02:00Z"))
    let rows = try db.backgroundTasks(threadId: "t1", endedSince: "2026-11-01T07:00:00Z")
    #expect(rows.map(\.id) == ["open", "recent"])
  }

  @Test func openRowsAreRunningAndStopping() throws {
    let db = try seeded()
    try db.upsertBackgroundTask(task("a", started: "2026-10-31T09:00:00Z"))
    try db.upsertBackgroundTask(task("b", status: "stopping", started: "2026-10-31T09:01:00Z"))
    try db.upsertBackgroundTask(
      task("c", status: "lost", endedAt: "2026-10-31T10:00:00Z", started: "2026-10-31T09:02:00Z"))
    #expect(try db.openBackgroundTasks().map(\.id) == ["a", "b"])
    #expect(try db.openBackgroundTasks(threadId: "t1").map(\.id) == ["a", "b"])
    #expect(try db.openBackgroundTasks(threadId: "other").isEmpty)
  }

  @Test func deleteEndedBeforeReturnsWhatItDeleted() throws {
    let db = try seeded()
    try db.upsertBackgroundTask(task("open"))
    try db.upsertBackgroundTask(task("new", status: "completed", endedAt: "2026-11-01T08:00:00Z"))
    try db.upsertBackgroundTask(task("old", status: "completed", endedAt: "2026-10-31T08:00:00Z"))
    let deleted = try db.deleteBackgroundTasks(endedBefore: "2026-11-01T07:00:00Z")
    #expect(deleted.map(\.id) == ["old"])
    #expect(try db.backgroundTask(id: "open") != nil)
    #expect(try db.backgroundTask(id: "new") != nil)
    #expect(try db.backgroundTask(id: "old") == nil)
  }
}
