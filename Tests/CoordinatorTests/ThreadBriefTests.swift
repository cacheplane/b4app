import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

@Suite struct ThreadBriefTests {
  private func brief(
    _ h: Harness, _ threadId: String, details: Bool? = nil
  ) async throws -> ThreadBrief.Result {
    try await h.client.request(
      ThreadBrief.self, ThreadBrief.Params(threadId: threadId, details: details),
      options: RequestOptions(timeout: .seconds(30)))
  }

  /// `Tests/Fixtures/sidebar/brief-rows.json`: rows and the briefs they give, here and on the phone's
  /// mirror (`MirrorBriefTests`).
  private struct SharedBriefs: Decodable {
    struct Case: Decodable {
      var name: String
      var threadId: String
      var details: Bool?
      var result: ThreadBrief.Result
    }
    var threads: [ConversationThread]
    var turns: [Turn]
    var displayItems: [DisplayItem]
    var runtimeRequests: [RuntimeRequest]
    var cases: [Case]
  }

  @Test func theSharedRowsGiveTheSharedBriefs() async throws {
    let url = URL(fileURLWithPath: "\(#filePath)")
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sidebar/brief-rows.json")
    let shared = try JSONCoding.decoder.decode(SharedBriefs.self, from: Data(contentsOf: url))
    #expect(!shared.cases.isEmpty)
    let h = try await Harness.start()
    let db = h.coordinator.database
    for id in Set(shared.threads.map(\.connectionId)) {
      _ = try db.insertConnection(
        Connection(id: id, kind: .codex, label: "Codex", target: "/nonexistent/codex"))
    }
    for thread in shared.threads { _ = try db.insertThread(thread) }
    for turn in shared.turns { _ = try db.insertTurn(turn) }
    for item in shared.displayItems { _ = try db.insertDisplayItem(item) }
    for request in shared.runtimeRequests { _ = try db.insertRuntimeRequest(request) }
    for expected in shared.cases {
      let result = try await brief(h, expected.threadId, details: expected.details)
      #expect(result == expected.result, "\(expected.name)")
    }
    await h.stop()
  }

  /// Sends `text` and waits for its turn to end.
  private func finish(_ h: Harness, _ thread: ConversationThread, _ text: String) async throws -> Turn {
    let turn = try await h.send(thread, text)
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    return turn
  }

  private func addStep(
    _ h: Harness, _ turn: Turn, _ nativeId: String, _ status: String, parent: String? = nil
  ) throws {
    var payload: [String: JSONValue] = ["status": .string(status), "command": "ls"]
    if let parent { payload["parentNativeItemId"] = .string(parent) }
    _ = try h.coordinator.database.upsertDisplayItem(
      threadId: turn.threadId, turnId: turn.id, nativeItemId: nativeId, role: .tool, type: "commandExecution",
      payload: .object(payload), provenance: .live)
  }

  /// A Codex thread with one pending command approval.
  private func blocked(_ h: Harness) async throws -> (ConversationThread, RuntimeRequest) {
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    _ = try await h.send(thread, "please approve this")
    let opened = try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }
    return (thread, try #require(try opened.payload["runtimeRequest"]?.decode(RuntimeRequest.self)))
  }

  @Test func aBriefListsTheThreadsPendingRequestsOldestFirst() async throws {
    let h = try await Harness.start()
    let (thread, opened) = try await blocked(h)
    let result = try await brief(h, thread.id)
    let read = try await h.read(thread)
    #expect(result.threadId == thread.id)
    #expect(result.requests.count == 1)
    let request = try #require(result.requests.first)
    #expect(request.id == opened.id)
    #expect(request.kind == .commandApproval)
    #expect(request.state == .pending)
    #expect(request.payload["request"]?["command"]?.stringValue == "ls -la")
    #expect(request.payload["request"]?["cwd"]?.stringValue == "/tmp")
    let listed = try #require(read.requests.first)
    #expect(request.nativeRequestId == listed.nativeRequestId)
    #expect(request.adapterGeneration == listed.adapterGeneration)
    #expect(result.requests.map(\.createdAt) == result.requests.map(\.createdAt).sorted())
    await h.stop()
  }

  @Test func anAnsweredRequestLeavesTheBrief() async throws {
    let h = try await Harness.start()
    let (thread, request) = try await blocked(h)
    _ = try await h.client.request(
      RequestRespond.self, RequestRespond.Params(requestId: request.id, decision: .allowOnce),
      options: RequestOptions(operationId: UUID().uuidString))
    let result = try await brief(h, thread.id)
    #expect(result.requests.isEmpty)
    await h.stop()
  }

  @Test func aBriefChangesNothing() async throws {
    let h = try await Harness.start()
    let (thread, _) = try await blocked(h)
    let before = try await h.read(thread)
    _ = try await brief(h, thread.id)
    _ = try await brief(h, thread.id)
    let after = try await h.read(thread)
    #expect(after.thread.readTurnId == before.thread.readTurnId)
    #expect(after.thread.activity == before.thread.activity)
    #expect(after.turns == before.turns)
    #expect(after.items == before.items)
    await h.stop()
  }

  @Test func aMissingOrDeletedThreadIsNotFound() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    do {
      _ = try await brief(h, "no-such-thread")
      Issue.record("an unknown thread must be not found")
    } catch let error as WorkspaceError {
      #expect(error.code == .notFound)
    }
    _ = try await h.client.request(
      ThreadDelete.self, ThreadDelete.Params(threadId: thread.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    do {
      _ = try await brief(h, thread.id)
      Issue.record("a deleted thread must be not found")
    } catch let error as WorkspaceError {
      #expect(error.code == .notFound)
    }
    await h.stop()
  }

  @Test func detailsAreOnlyGivenWhenAskedFor() async throws {
    let h = try await Harness.start()
    let (thread, request) = try await blocked(h)
    for details in [nil, false] {
      let plain = try await brief(h, thread.id, details: details)
      #expect(plain.requests.map(\.id) == [request.id])
      #expect(plain.turn == nil)
      #expect(plain.steps == nil)
      #expect(plain.excerpt == nil)
    }
    let detailed = try await brief(h, thread.id, details: true)
    #expect(detailed.requests.map(\.id) == [request.id])
    #expect(detailed.turn?.status == .waitingForUser)
    #expect(detailed.steps != nil)
    await h.stop()
  }

  @Test func aThreadWithNoTurnHasNoStepsAndNoExcerpt() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let result = try await brief(h, thread.id, details: true)
    #expect(result.turn == nil)
    #expect(result.steps == [])
    #expect(result.excerpt == nil)
    await h.stop()
  }

  @Test func aWorkingTurnsStepsAreGivenUntilItEnds() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let first = try await finish(h, thread, "hello there")
    let ended = try await brief(h, thread.id, details: true)
    #expect(ended.turn?.id == first.id)
    #expect(ended.turn?.status == .terminal)
    #expect(ended.steps == [])
    #expect(ended.excerpt == "Hello from fake Codex.")

    let second = try await h.send(thread, "run it in the background")
    try await h.events.waitFor { $0.kind == .toolStarted && $0.turnId == second.id }
    let working = try await brief(h, thread.id, details: true)
    #expect(working.turn?.id == second.id)
    #expect(working.steps?.map(\.type) == ["commandExecution"])
    #expect(working.steps?.first?.payload["command"]?.stringValue == "sleep 60")
    #expect(working.steps?.first?.payload["status"]?.stringValue == "inProgress")
    #expect(working.excerpt == "Hello from fake Codex.")
    await h.stop()
  }

  @Test func anOpenAgentsStepsAreGivenAfterItsTurnEnds() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let turn = try await finish(h, thread, "start a subagent")
    try addStep(h, turn, "sibling", "completed")
    let result = try await brief(h, thread.id, details: true)
    #expect(result.turn?.status == .terminal)
    #expect(result.turn?.openWork == 1)
    let steps = try #require(result.steps)
    #expect(steps.count == 2)
    let agent = try #require(steps.first)
    #expect(agent.payload["agent"]?.boolValue == true)
    #expect(steps.last?.payload["parentNativeItemId"]?.stringValue == agent.nativeItemId)
    #expect(steps.last?.payload["command"]?.stringValue == "sleep 60")
    await h.stop()
  }

  /// Everything under and above a step in progress comes with it, at any depth, in sequence order.
  @Test func aStepInProgressBringsWhatIsUnderAndAboveIt() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let turn = try await h.send(thread, "hang around")
    // Under a step in progress, whatever its own status, two levels down; a child may come first.
    try addStep(h, turn, "early", "completed", parent: "open")
    try addStep(h, turn, "open", "inProgress")
    try addStep(h, turn, "under", "completed", parent: "open")
    try addStep(h, turn, "deeper", "completed", parent: "under")
    // Above a step in progress, two levels up; its finished sibling is neither above nor under it.
    try addStep(h, turn, "top", "completed")
    try addStep(h, turn, "middle", "completed", parent: "top")
    try addStep(h, turn, "running", "inProgress", parent: "middle")
    try addStep(h, turn, "finished", "completed", parent: "middle")
    // No part of any work in progress, and two that name each other.
    try addStep(h, turn, "alone", "completed")
    try addStep(h, turn, "a", "inProgress", parent: "b")
    try addStep(h, turn, "b", "completed", parent: "a")
    let result = try await brief(h, thread.id, details: true)
    #expect(
      result.steps?.map(\.nativeItemId) == [
        "early", "open", "under", "deeper", "top", "middle", "running", "a", "b",
      ])
    await h.stop()
  }

  @Test func aReplyThatFailsTheScreenIsNotReturned() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let turn = try await finish(h, thread, "hello there")
    _ = try h.coordinator.database.upsertDisplayItem(
      threadId: thread.id, turnId: turn.id, nativeItemId: "secret", role: .assistant, type: "agentMessage",
      payload: ["text": "token: abc123defgh"], provenance: .live)
    let result = try await brief(h, thread.id, details: true)
    #expect(result.excerpt == nil)
    await h.stop()
  }

  @Test func aDetailedBriefChangesNoRow() async throws {
    let h = try await Harness.start()
    let (thread, _) = try await blocked(h)
    let db = h.coordinator.database
    let row = try db.thread(id: thread.id)
    let turns = try db.turns(threadId: thread.id)
    let items = try db.displayItems(threadId: thread.id)
    let requests = try db.pendingRuntimeRequests(threadId: thread.id)
    _ = try await brief(h, thread.id, details: true)
    _ = try await brief(h, thread.id, details: true)
    #expect(try db.thread(id: thread.id) == row)
    #expect(try db.turns(threadId: thread.id) == turns)
    #expect(try db.displayItems(threadId: thread.id) == items)
    #expect(try db.pendingRuntimeRequests(threadId: thread.id) == requests)
    await h.stop()
  }
}
