import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

/// Codex's async questions through the coordinator (the Codex async questions design): a pending
/// `user_question` request that only the owner ends, answered with a message.
@Suite struct AsyncQuestionTests {
  /// Polls until `condition` holds, or fails after `seconds`.
  private func poll(_ what: String, seconds: Double = 30, _ condition: () throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while try !condition() {
      guard ContinuousClock.now < deadline else { throw WorkspaceError(.internalError, "never: \(what)") }
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  private func options() -> RequestOptions {
    RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
  }

  /// Sends `text` and returns the thread's async requests once `count` are open.
  private func ask(
    _ h: Harness, _ thread: ConversationThread, _ text: String, count: Int = 1
  ) async throws -> (Turn, [RuntimeRequest]) {
    let turn = try await h.send(thread, text)
    _ = await h.events.until { events in
      events.filter { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }.count >= count
    }
    let requests = try h.coordinator.database.pendingRuntimeRequests(threadId: thread.id)
    #expect(requests.count == count)
    return (turn, requests)
  }

  private func respond(
    _ h: Harness, _ request: RuntimeRequest, answers: [String: [String]]? = nil, decline: Bool? = nil
  ) async throws -> RuntimeRequest {
    try await h.client.request(
      RequestRespond.self, RequestRespond.Params(requestId: request.id, answers: answers, decline: decline),
      options: options()
    ).request
  }

  private func resolvedSource(_ h: Harness, _ request: RuntimeRequest) async throws -> String? {
    let event = try await h.events.waitFor {
      $0.kind == .runtimeRequestResolved && $0.payload["runtimeRequest"]?["id"]?.stringValue == request.id
    }
    return event.payload["source"]?.stringValue
  }

  private func userTexts(_ h: Harness, _ thread: ConversationThread) async throws -> [String] {
    try await h.read(thread).items.filter { $0.role == .user }.compactMap { $0.payload["text"]?.stringValue }
  }

  @Test func openingLeavesTheTurnRunning() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (turn, requests) = try await ask(h, thread, "async ask")
    #expect(requests[0].kind == .userQuestion)
    #expect(AsyncQuestions.isAsync(requests[0].payload))
    #expect(try h.coordinator.database.turn(id: turn.id)?.status == .running)
    await h.stop()
  }

  @Test func answeringWhileRunningSteers() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (turn, requests) = try await ask(h, thread, "async ask")
    let answered = try await respond(h, requests[0], answers: ["q0": ["POSIX shell"]])
    #expect(answered.state == .resolved)
    #expect(try await resolvedSource(h, requests[0]) == "user")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let read = try await h.read(thread)
    let answers = read.items.filter { $0.role == .user && $0.turnId == turn.id }
    #expect(
      answers.compactMap { $0.payload["text"]?.stringValue } == [
        "async ask", "Which language should the script use? POSIX shell",
      ])
    #expect(read.turns.count == 1)
    #expect(read.requests.isEmpty)
    await h.stop()
  }

  @Test func answeringAfterTheTurnStartsANewTurn() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (turn, requests) = try await ask(h, thread, "async moveon")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    #expect(try h.coordinator.database.runtimeRequest(id: requests[0].id)?.state == .pending)
    _ = try await respond(h, requests[0], answers: ["q0": ["Python"]])
    let read = try await h.read(thread)
    #expect(read.turns.count == 2)
    #expect(try await userTexts(h, thread).last == "Which language should the script use? Python")
    await h.stop()
  }

  @Test func aRefusedAnswerLeavesItPending() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (turn, requests) = try await ask(h, thread, "async moveon")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    try FileManager.default.removeItem(atPath: h.workDir)
    do {
      _ = try await respond(h, requests[0], answers: ["q0": ["Python"]])
      Issue.record("an answer to a thread whose folder is gone must be refused")
    } catch let error as WorkspaceError {
      #expect(error.details?["reason"]?.stringValue == "folder_gone")
    }
    #expect(try h.coordinator.database.runtimeRequest(id: requests[0].id)?.state == .pending)
    await h.stop()
  }

  @Test func anEmptyAnswerIsRefused() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (_, requests) = try await ask(h, thread, "async ask")
    await #expect(throws: WorkspaceError.self) {
      _ = try await respond(h, requests[0], answers: ["q0": [" "]])
    }
    #expect(try h.coordinator.database.runtimeRequest(id: requests[0].id)?.state == .pending)
    await h.stop()
  }

  @Test func dismissResolvesWithoutAMessage() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (_, requests) = try await ask(h, thread, "async ask")
    let dismissed = try await respond(h, requests[0], decline: true)
    #expect(dismissed.state == .resolved)
    #expect(try await resolvedSource(h, requests[0]) == "dismissed")
    #expect(try await userTexts(h, thread) == ["async ask"])
    await h.stop()
  }

  @Test func anyMessageResolvesTheThreadsQuestions() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (_, requests) = try await ask(h, thread, "async ask")
    _ = try await h.send(thread, "use whatever you think")
    #expect(try await resolvedSource(h, requests[0]) == "message")
    #expect(try h.coordinator.database.runtimeRequest(id: requests[0].id)?.state == .resolved)
    await h.stop()
  }

  /// A message resolves only the questions open when it was sent: one Codex asks while a steer is on
  /// its way stays pending.
  @Test func aQuestionAskedDuringASteerStaysPending() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let turn = try await h.send(thread, "hang")
    try await poll("turn running") { try h.coordinator.database.turn(id: turn.id)?.nativeTurnId != nil }
    _ = try await h.send(thread, "ask now, please")
    let opened = try await h.events.waitFor {
      $0.kind == .runtimeRequestOpened && $0.threadId == thread.id
    }
    let id = try #require(opened.payload["runtimeRequest"]?["id"]?.stringValue)
    try await Task.sleep(for: .milliseconds(300))
    #expect(try h.coordinator.database.runtimeRequest(id: id)?.state == .pending)
    await h.stop()
  }

  @Test func aFailedMessageResolvesNothing() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (turn, requests) = try await ask(h, thread, "async moveon")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    try FileManager.default.removeItem(atPath: h.workDir)
    await #expect(throws: WorkspaceError.self) { _ = try await h.send(thread, "hello") }
    #expect(try h.coordinator.database.runtimeRequest(id: requests[0].id)?.state == .pending)
    await h.stop()
  }

  /// An answer is to its own question: another open question keeps its card.
  @Test func answeringOneQuestionLeavesTheOther() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (_, requests) = try await ask(h, thread, "async two", count: 2)
    _ = try await respond(h, requests[0], answers: ["q0": ["Python"]])
    #expect(try h.coordinator.database.runtimeRequest(id: requests[0].id)?.state == .resolved)
    #expect(try h.coordinator.database.runtimeRequest(id: requests[1].id)?.state == .pending)
    await h.stop()
  }

  @Test func theTurnEndingKeepsItPending() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (turn, requests) = try await ask(h, thread, "async moveon")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let read = try await h.read(thread)
    #expect(read.requests.map(\.id) == [requests[0].id])
    #expect(read.turns[0].status == .terminal)
    await h.stop()
  }

  /// The runtime exiting (another thread crashes the shared process) and the abandoned turn that leaves
  /// keep the question: its answer is a message, which a new turn can carry.
  @Test func aRuntimeExitAndAbandonKeepItPending() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    let (turn, requests) = try await ask(h, thread, "async ask")
    let other = try await h.newThread(connection)
    _ = try? await h.send(other, "crash now")
    try await poll("the turn waits for reconciliation") {
      try h.coordinator.database.turn(id: turn.id)?.status == .reconciling
    }
    #expect(try h.coordinator.database.runtimeRequest(id: requests[0].id)?.state == .pending)
    _ = try await h.client.request(
      TurnAbandon.self, TurnInterrupt.Params(threadId: thread.id), options: options())
    #expect(try h.coordinator.database.runtimeRequest(id: requests[0].id)?.state == .pending)
    await h.stop()
  }

  @Test func anAsyncQuestionSurvivesARestart() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (turn, requests) = try await ask(h, thread, "async moveon")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let paths = h.coordinator.paths
    await h.stop()
    let back = try await Harness.start(paths: paths)
    #expect(try back.coordinator.database.runtimeRequest(id: requests[0].id)?.state == .pending)
    _ = try await respond(back, requests[0], answers: ["q0": ["Python"]])
    #expect(try await userTexts(back, thread).last == "Which language should the script use? Python")
    await back.stop()
  }

  @Test func deletingTheThreadClearsIt() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (turn, requests) = try await ask(h, thread, "async moveon")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    _ = try await h.delete(thread)
    try await poll("the question ends with its thread") {
      try h.coordinator.database.runtimeRequest(id: requests[0].id)?.state == .expired
    }
    await h.stop()
  }

  @Test func aDecisionIsRefused() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let (_, requests) = try await ask(h, thread, "async ask")
    await #expect(throws: WorkspaceError.self) {
      _ = try await h.client.request(
        RequestRespond.self, RequestRespond.Params(requestId: requests[0].id, decision: .allowOnce),
        options: options())
    }
    await h.stop()
  }
}
