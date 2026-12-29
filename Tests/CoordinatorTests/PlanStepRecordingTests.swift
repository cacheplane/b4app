import Testing
import WorkspaceClient
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// Each item of a turn with a plan keeps the step it belongs to, and the owner's message keeps why its turn
/// failed.
@Suite struct PlanStepRecordingTests {
  typealias Rig = SteerTests.Rig
  private static let read = PlanStep(index: 0, text: "Read")
  private static let write = PlanStep(index: 1, text: "Write")

  private func plan(
    _ rig: Rig, _ first: TaskList.Status, _ second: TaskList.Status, with calls: [String] = []
  ) -> AdapterEvent {
    let list = TaskList(steps: [.init(text: "Read", status: first), .init(text: "Write", status: second)])
    var payload: [String: JSONValue] = ["item": list.payload, "role": "tool", "type": "taskList"]
    if !calls.isEmpty { payload["sentTogether"] = .array(calls.map(JSONValue.string)) }
    return rig.event(.toolCompleted, turn: "n-1", item: "tasks:n-1", payload: .object(payload))
  }

  private func item(
    _ rig: Rig, _ kind: EventKind, _ id: String, type: String = "commandExecution", role: String = "tool",
    parent: String? = nil, _ fields: [String: JSONValue] = [:]
  ) -> AdapterEvent {
    var body = fields
    body["type"] = .string(type)
    body["parentNativeItemId"] = parent.map(JSONValue.string)
    return rig.event(
      kind, turn: "n-1", item: id,
      payload: ["item": .object(body), "role": .string(role), "type": .string(type)])
  }

  private func step(_ rig: Rig, _ id: String) throws -> PlanStep? {
    try #require(try rig.db.displayItem(threadId: rig.thread.id, nativeItemId: id)).planStep
  }

  @Test func eachItemKeepsTheStepItRanIn() async throws {
    let (rig, _) = try await Rig.make()
    await rig.settle(
      item(rig, .toolStarted, "before", ["status": "inProgress"]),
      plan(rig, .inProgress, .pending),
      item(rig, .toolStarted, "c1", ["status": "inProgress"]),
      item(rig, .messageStarted, "m1", type: "agentMessage", role: "assistant", ["text": ""]),
      item(rig, .toolStarted, "t1", type: "thinking", role: "assistant", ["text": ""]),
      plan(rig, .completed, .pending),
      item(rig, .toolStarted, "between", ["status": "inProgress"]),
      plan(rig, .completed, .inProgress),
      item(rig, .toolStarted, "c2", ["status": "inProgress"]))
    #expect(try step(rig, "before") == nil)
    for id in ["c1", "m1", "t1", "between"] { #expect(try step(rig, id) == Self.read) }
    #expect(try step(rig, "c2") == Self.write)
    #expect(try step(rig, "tasks:n-1") == nil)

    // The runtime's later writes replace the payload and leave the step.
    await rig.settle(
      item(rig, .toolCompleted, "before", ["status": "completed"]),
      item(rig, .toolCompleted, "c1", ["status": "completed", "aggregatedOutput": "done"]),
      item(rig, .messageCompleted, "m1", type: "agentMessage", role: "assistant", ["text": "Reading."]),
      item(rig, .toolCompleted, "t1", type: "thinking", role: "assistant", ["text": "Hm."]))
    #expect(try step(rig, "before") == nil)
    for id in ["c1", "m1", "t1"] { #expect(try step(rig, id) == Self.read) }
    let c1 = try #require(try rig.db.displayItem(threadId: rig.thread.id, nativeItemId: "c1"))
    #expect(c1.payload["aggregatedOutput"] == "done")
    await rig.h.stop()
  }

  /// The thread list shows how far along the plan is: it hears when that moves, after the plan itself, and
  /// never of a plan written again, or reworded.
  @Test func theListHearsOfAStepOnce() async throws {
    let (rig, _) = try await Rig.make()
    let reworded = TaskList(steps: [
      .init(text: "Read it all", status: .inProgress), .init(text: "Write", status: .pending),
    ])
    let before = await rig.h.events.events.count
    await rig.settle(
      plan(rig, .inProgress, .pending), plan(rig, .inProgress, .pending),
      rig.event(
        .toolCompleted, turn: "n-1", item: "tasks:n-1",
        payload: ["item": reworded.payload, "role": "tool", "type": "taskList"]),
      plan(rig, .completed, .inProgress))
    let heard = await rig.h.events.events.map(\.event).dropFirst(before)
      .filter { $0.kind == .toolCompleted || $0.kind == .threadUpdated }
    #expect(
      heard.map(\.kind) == [
        .toolCompleted, .threadUpdated, .toolCompleted, .toolCompleted, .toolCompleted, .threadUpdated,
      ])
    let told = heard.filter { $0.kind == .threadUpdated }
      .map { $0.payload["thread"]?["activity"]?["planProgress"] }
    #expect(told == [["done": 0, "total": 2], ["done": 1, "total": 2]])

    // Nothing about a deleted thread reaches a client.
    _ = try rig.db.updateThread(id: rig.thread.id) { $0.userDeletedAt = Timestamp.now() }
    let count = await rig.h.events.events.count
    await rig.settle(plan(rig, .inProgress, .pending))
    let after = await rig.h.events.events.map(\.event).dropFirst(count)
    #expect(!after.contains { $0.kind == .toolCompleted || $0.kind == .threadUpdated })
    await rig.h.stop()
  }

  @Test func aCallSentWithTheChangeMovesToTheNewStep() async throws {
    let (rig, _) = try await Rig.make()
    await rig.settle(
      plan(rig, .inProgress, .pending),
      item(rig, .toolStarted, "old", ["status": "inProgress"]),
      item(rig, .toolStarted, "open", ["status": "inProgress"]),
      item(rig, .toolStarted, "done", ["status": "inProgress"]),
      item(rig, .toolCompleted, "done", ["status": "completed"]),
      plan(rig, .completed, .inProgress, with: ["open", "done", "unknown"]))
    #expect(try step(rig, "old") == Self.read)
    #expect(try step(rig, "open") == Self.write)
    #expect(try step(rig, "done") == Self.write)
    // Clients hear of both, each by the kind that fits its state.
    let moved = await rig.h.events.events.map(\.event).filter {
      $0.payload["displayItem"]?["payload"]?["planStep"]?["text"] == "Write"
    }
    #expect(moved.map(\.kind) == [.toolStarted, .toolCompleted])
    #expect(moved.compactMap { $0.nativeIds["itemId"] } == ["open", "done"])
    await rig.h.stop()
  }

  /// A cleared plan, or a new one with nothing begun, has no current step: the old one is not kept.
  @Test(arguments: [TaskList(steps: []), TaskList(steps: [.init(text: "Other", status: .pending)])])
  func workAfterAPlanWithNoCurrentStepRecordsNone(_ list: TaskList) async throws {
    let (rig, _) = try await Rig.make()
    await rig.settle(
      plan(rig, .inProgress, .pending),
      item(rig, .toolStarted, "old", ["status": "inProgress"]),
      item(rig, .toolStarted, "with", ["status": "inProgress"]),
      rig.event(
        .toolCompleted, turn: "n-1", item: "tasks:n-1",
        payload: ["item": list.payload, "role": "tool", "type": "taskList", "sentTogether": ["with"]]),
      item(rig, .toolStarted, "tool", ["status": "inProgress"]),
      item(rig, .messageStarted, "message", type: "agentMessage", role: "assistant", ["text": ""]),
      item(rig, .toolStarted, "thought", type: "thinking", role: "assistant", ["text": ""]))
    #expect(try step(rig, "old") == Self.read)
    for id in ["with", "tool", "message", "thought"] { #expect(try step(rig, id) == nil) }
    // The next step to begin is followed as ever.
    await rig.settle(
      plan(rig, .completed, .inProgress), item(rig, .toolStarted, "next", ["status": "inProgress"]))
    #expect(try step(rig, "next") == Self.write)
    await rig.h.stop()
  }

  @Test func anAgentsWorkFollowsTheCallThatStartedIt() async throws {
    let (rig, _) = try await Rig.make()
    await rig.settle(
      plan(rig, .inProgress, .pending),
      item(rig, .toolStarted, "agent", ["status": "inProgress"]),
      plan(rig, .completed, .inProgress),
      item(rig, .toolStarted, "child", parent: "agent", ["status": "inProgress"]),
      item(rig, .toolStarted, "own", ["status": "inProgress"]))
    #expect(try step(rig, "child") == Self.read)
    #expect(try step(rig, "own") == Self.write)
    await rig.h.stop()
  }

  @Test func aTurnWithNoPlanRecordsNone() async throws {
    let (rig, _) = try await Rig.make()
    await rig.settle(plan(rig, .completed, .inProgress))
    await rig.finish("n-1")
    _ = try await rig.send("next", operationId: "op-2")
    await rig.settle(
      rig.event(
        .toolStarted, turn: "n-2", item: "c9",
        payload: ["item": ["type": "commandExecution"], "role": "tool", "type": "commandExecution"]))
    #expect(try step(rig, "c9") == nil)
    await rig.h.stop()
  }

  private func fail(_ rig: Rig, turn: String = "n-1", _ payload: [String: JSONValue]) async {
    await rig.settle(
      rig.event(.turnFinished, turn: turn, payload: .object(payload.merging(["outcome": "failed"]) { $1 })))
  }

  @Test func theMessageKeepsWhyItsTurnFailed() async throws {
    let (rig, first) = try await Rig.make()
    // A message that joined the turn did not make it.
    _ = try await rig.send("also", operationId: "op-2")
    await fail(
      rig,
      ["turnFailure": "usage_limit", "errorCode": "allowance_exceeded", "error": ["message": "secret words"]])
    let messages = try rig.userItems()
    #expect(messages.map(\.turnFailure) == [.usageLimit, nil])
    #expect(messages[0].sentWith != nil)
    #expect(!String(describing: messages[0].payload).contains("secret words"))
    // It is told before the end is.
    let events = await rig.h.events.events.map(\.event)
    let told = try #require(
      events.firstIndex { $0.payload["displayItem"]?["payload"]?["turnFailure"] != nil })
    let ended = try #require(events.firstIndex { $0.kind == .turnFinished && $0.turnId == first.id })
    #expect(told < ended)
    await rig.h.stop()
  }

  @Test func aCodeAloneSaysOnlyWhatItCan() async throws {
    let (rig, _) = try await Rig.make()
    await fail(rig, ["errorCode": "auth_required"])
    _ = try await rig.send("again", operationId: "op-2")
    await fail(rig, turn: "n-2", ["errorCode": "allowance_exceeded"])
    _ = try await rig.send("and again", operationId: "op-3")
    await fail(rig, turn: "n-3", ["turnFailure": "a word this build does not know"])
    #expect(try rig.userItems().map(\.turnFailure) == [.signedOut, nil, nil])
    await rig.h.stop()
  }

  @Test func aStoppedTurnHasNoCause() async throws {
    let (rig, _) = try await Rig.make()
    await rig.settle(
      rig.event(.turnFinished, turn: "n-1", payload: ["outcome": "cancelled", "turnFailure": "connection"]))
    #expect(try rig.userItems().map(\.turnFailure) == [nil])
    await rig.h.stop()
  }

  /// Through the real adapters and their fake runtimes.
  @Test func theAdaptersSayWhy() async throws {
    let h = try await Harness.start()
    let codex = try await h.newThread(try await h.addCodex())
    let limited = try await h.send(codex, "fail please")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == limited.id }
    #expect(try await h.read(codex).items.first?.turnFailure == .usageLimit)

    let claude = try await h.newThread(try await h.addClaude())
    let crashed = try? await h.send(claude, "crash now")
    if let crashed {
      try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == crashed.id }
      #expect(try await h.read(claude).items.first?.turnFailure == .runtimeExited)
    }
    await h.stop()
  }
}
