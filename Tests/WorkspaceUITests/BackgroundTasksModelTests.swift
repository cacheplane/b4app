import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// Background task rows for tests, built by decoding JSON as the wire does.
enum BackgroundTaskFixture {
  static func task(
    _ id: String, thread: String = "t1", status: String = "running", endReason: String? = nil,
    title: String = "npm run dev", details: JSONValue = ["v": 1, "command": "npm run dev"],
    startedAt: String = PhoneFixture.at(0), endedAt: String? = nil,
    updatedAt: String = PhoneFixture.at(0)
  ) -> BackgroundTask {
    var object: [String: JSONValue] = [
      "id": .string(id), "threadId": .string(thread), "runtime": "claude", "kind": "terminal",
      "nativeId": .string("n-\(id)"), "status": .string(status), "title": .string(title),
      "details": details, "startedAt": .string(startedAt), "updatedAt": .string(updatedAt),
    ]
    if let endReason { object["endReason"] = .string(endReason) }
    if let endedAt { object["endedAt"] = .string(endedAt) }
    return try! JSONValue.object(object).decode(BackgroundTask.self)
  }

  static func event(_ kind: EventKind, _ task: BackgroundTask) -> AdapterEvent {
    if kind == .backgroundTaskRemoved {
      return AdapterEvent.backgroundTaskRemoved(id: task.id, threadId: task.threadId, connectionId: "c1")
    }
    return try! AdapterEvent.backgroundTaskChanged(task, connectionId: "c1")
  }
}

@Suite(.serialized) @MainActor struct BackgroundTasksModelTests {
  private func read(
    _ thread: ConversationThread = PhoneFixture.thread(), tasks: [BackgroundTask] = []
  ) -> ThreadRead.Result {
    ThreadRead.Result(thread: thread, turns: [], items: [], requests: [], backgroundTasks: tasks)
  }

  private func open(
    tasks: [BackgroundTask] = [], threads: [ConversationThread] = [PhoneFixture.thread()],
    refetchDelay: Duration = .zero
  ) async throws -> (WorkspaceModel, ScriptedTransport) {
    let transport = PhoneFixture.transport(threads: threads)
    transport.setRead(read(tasks: tasks))
    let model = try await PhoneFixture.model(transport, clock: TestClock())
    model.refetchDelay = refetchDelay
    return (model, transport)
  }

  @Test func threadReadFillsTheDetailsTasks() async throws {
    let b = BackgroundTaskFixture.task("b", startedAt: PhoneFixture.at(10))
    let a = BackgroundTaskFixture.task("a", startedAt: PhoneFixture.at(5))
    let (model, _) = try await open(tasks: [b, a])
    #expect(model.detail?.backgroundTasks.map(\.id) == ["a", "b"])
    await model.disconnect()
  }

  // The next four tests hold the refetch back for a minute, so `detail` shows only the event's patch.

  @Test func aChangedEventUpsertsTheRow() async throws {
    let (model, transport) = try await open(refetchDelay: .seconds(60))
    transport.emit(BackgroundTaskFixture.event(.backgroundTaskChanged, BackgroundTaskFixture.task("a")))
    try await waitUntil("the row") { model.detail?.backgroundTasks.count == 1 }
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged,
        BackgroundTaskFixture.task("a", status: "stopping", updatedAt: PhoneFixture.at(5))))
    try await waitUntil("stopping") { model.detail?.backgroundTasks.first?.state == .stopping }
    #expect(model.detail?.backgroundTasks.count == 1)
    await model.disconnect()
  }

  @Test func aRemovedEventDropsTheRow() async throws {
    let task = BackgroundTaskFixture.task("a")
    // The read keeps returning the row, so only the removal patch can empty the detail.
    let (model, transport) = try await open(tasks: [task], refetchDelay: .seconds(60))
    #expect(model.detail?.backgroundTasks.count == 1)
    transport.emit(BackgroundTaskFixture.event(.backgroundTaskRemoved, task))
    try await waitUntil("gone") { model.detail?.backgroundTasks.isEmpty == true }
    await model.disconnect()
  }

  @Test func aTerminalRowNeverReopens() async throws {
    let failed = BackgroundTaskFixture.task(
      "a", status: "failed", endedAt: PhoneFixture.at(5), updatedAt: PhoneFixture.at(5))
    let (model, transport) = try await open(tasks: [failed], refetchDelay: .seconds(60))
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged, BackgroundTaskFixture.task("a", updatedAt: PhoneFixture.at(9))))
    // Events apply in order: once the marker row is in, the reopening event has been applied.
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged, BackgroundTaskFixture.task("m", startedAt: PhoneFixture.at(50))))
    try await waitUntil("the marker") { model.detail?.backgroundTasks.count == 2 }
    #expect(model.detail?.backgroundTasks.first?.state == .failed)
    await model.disconnect()
  }

  @Test func anOlderRowDoesNotReplaceANewerOne() async throws {
    let current = BackgroundTaskFixture.task("a", updatedAt: PhoneFixture.at(20))
    let (model, transport) = try await open(tasks: [current], refetchDelay: .seconds(60))
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged,
        BackgroundTaskFixture.task("a", title: "old", updatedAt: PhoneFixture.at(10))))
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged, BackgroundTaskFixture.task("m", startedAt: PhoneFixture.at(50))))
    try await waitUntil("the marker") { model.detail?.backgroundTasks.count == 2 }
    #expect(model.detail?.backgroundTasks.first?.title == "npm run dev")
    await model.disconnect()
  }

  @Test func aRefetchReplacesTheTasksFromTheRead() async throws {
    let (model, transport) = try await open()
    transport.setRead(read(tasks: [BackgroundTaskFixture.task("z")]))
    transport.emit(
      AdapterEvent(
        kind: .threadUpdated, connectionId: "c1", threadId: "t1",
        payload: ["thread": try JSONValue(encoding: PhoneFixture.thread())]))
    try await waitUntil("the read's row") { model.detail?.backgroundTasks.map(\.id) == ["z"] }
    await model.disconnect()
  }

  @Test func anEventForAnotherThreadLeavesTheDetailAndRereadsItsRow() async throws {
    let mine = BackgroundTaskFixture.task("a")
    let (model, transport) = try await open(
      tasks: [mine], threads: [PhoneFixture.thread(), PhoneFixture.thread("t2")])
    let before = transport.recorded(.threadRead).count
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged, BackgroundTaskFixture.task("b", thread: "t2")))
    try await waitUntil("a read of t2") {
      transport.recorded(.threadRead).dropFirst(before).contains {
        $0.params["threadId"] == "t2" && $0.params["peek"] == true
      }
    }
    #expect(model.detail?.backgroundTasks.map(\.id) == ["a"])
    await model.disconnect()
  }
}

@Suite struct BackgroundTaskMergeTests {
  private typealias F = BackgroundTaskFixture

  @Test func insertsSortedByStart() {
    let late = F.task("a", startedAt: PhoneFixture.at(9))
    let early = F.task("b", startedAt: PhoneFixture.at(1))
    let merged = BackgroundTaskMerge.merged([late], with: early)
    #expect(merged.map(\.id) == ["b", "a"])
  }

  @Test func keepsATerminalRowAgainstAnOpenOne() {
    let done = F.task("a", status: "completed", endedAt: PhoneFixture.at(2), updatedAt: PhoneFixture.at(2))
    let merged = BackgroundTaskMerge.merged([done], with: F.task("a", updatedAt: PhoneFixture.at(8)))
    #expect(merged == [done])
  }

  @Test func anOverlayRowWinsUntilTheReadCatchesUp() {
    let overlay = F.task("a", status: "stopping", updatedAt: PhoneFixture.at(20))
    let older = F.task("a", updatedAt: PhoneFixture.at(10))
    let equal = F.task("a", updatedAt: PhoneFixture.at(20))
    let newer = F.task("a", updatedAt: PhoneFixture.at(30))
    #expect(BackgroundTaskMerge.merged(read: [older], over: ["a": overlay]) == [overlay])
    #expect(BackgroundTaskMerge.merged(read: [equal], over: ["a": overlay]) == [equal])
    #expect(BackgroundTaskMerge.merged(read: [newer], over: ["a": overlay]) == [newer])
  }

  @Test func anOverlayRowNotInTheReadIsDropped() {
    let overlay = F.task("gone", updatedAt: PhoneFixture.at(20))
    #expect(BackgroundTaskMerge.merged(read: [], over: ["gone": overlay]).isEmpty)
  }
}
