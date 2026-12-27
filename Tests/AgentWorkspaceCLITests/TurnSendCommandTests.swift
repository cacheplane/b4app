import ArgumentParser
import Foundation
import Testing
import WorkspaceProtocol

@testable import AgentWorkspaceCLI

@Suite struct TurnSendCommandTests {
  private actor Completion {
    var returned = false

    func markReturned() { returned = true }
  }

  @Test func allowRestartIsSentOnlyWhenGiven() throws {
    let plain = try TurnCommand.Send.parse(["t1", "hello", "there"])
    #expect(plain.sendParams == TurnSend.Params(threadId: "t1", text: "hello there"))
    let consented = try TurnCommand.Send.parse(["t1", "hello", "--allow-restart"])
    #expect(consented.sendParams == TurnSend.Params(threadId: "t1", text: "hello", allowRestart: true))
  }

  @Test func followTimesOutWhileEventStreamRemainsOpen() async throws {
    let (events, continuation) = AsyncStream<EventEnvelope>.makeStream()
    let completion = Completion()
    let follow = Task {
      let outcome = try await Self.printer(.codex, json: true)
        .follow(events, timeout: .milliseconds(50))
      await completion.markReturned()
      return outcome
    }
    defer {
      continuation.finish()
      follow.cancel()
    }

    // Under a busy suite the test task itself may not be scheduled for several seconds. Observe the
    // return with a generous watchdog; the stream stays open until after that observation.
    let deadline = ContinuousClock.now + .seconds(30)
    var returnedBeforeStreamClosed = await completion.returned
    while !returnedBeforeStreamClosed, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(100))
      returnedBeforeStreamClosed = await completion.returned
    }
    continuation.finish()
    let outcome = try await follow.value
    #expect(returnedBeforeStreamClosed)
    #expect(outcome == nil)
  }
}

extension TurnSendCommandTests {
  private static func printer(
    _ kind: ConnectionKind, json: Bool = false, outcome: TurnOutcome? = nil
  ) -> EventPrinter {
    let connection = Connection(id: "b4", kind: kind, label: "Test", target: "test")
    let thread = ConversationThread(id: "thread", connectionId: connection.id, nativeThreadId: "native")
    let turn = Turn(
      id: "turn", threadId: thread.id, operationId: "op",
      status: outcome == nil ? .running : .terminal, outcome: outcome)
    return EventPrinter(
      turn: turn,
      snapshot: .init(epoch: "epoch", sequence: 0, connections: [connection], threads: [thread]),
      json: json)
  }

  private func update(
    _ status: TurnStatus, _ outcome: TurnOutcome? = nil, threadId: String = "thread",
    turnId: String = "turn", connectionId: String = "b4"
  ) throws -> AdapterEvent {
    try .threadUpdated(
      ConversationThread(
        id: threadId, connectionId: connectionId, nativeThreadId: "native",
        activity: ThreadActivity(
          latestTurnId: turnId, latestTurnStatus: status, latestTurnOutcome: outcome,
          lastActivityAt: Timestamp.now())))
  }

  // Close these fixtures so a missed event fails immediately. Leave room for a busy
  // runner to schedule the reader. The open-stream test covers the actual deadline.
  @Test(arguments: TurnOutcome.allCases)
  func protocolThreadUpdateFinishesTheSentTurn(outcome: TurnOutcome) async throws {
    let (events, continuation) = AsyncStream<EventEnvelope>.makeStream()
    let updates = try [
      update(.terminal, .failed, threadId: "other"),
      update(.terminal, .failed, turnId: "previous"),
      update(.terminal, .failed, connectionId: "other"),
      update(.running), update(.waitingForUser), update(.stopping), update(.terminal),
      update(.terminal, outcome),
    ]
    for (index, event) in updates.enumerated() {
      continuation.yield(EventEnvelope(epoch: "epoch", sequence: index + 1, event: event))
    }
    continuation.finish()
    let printer = Self.printer(.agentProtocol)
    let result = try await printer.follow(events, timeout: .seconds(120))
    #expect(result == outcome)
  }

  @Test func harnessWaitsForItsOwnFinishEvent() async throws {
    let (events, continuation) = AsyncStream<EventEnvelope>.makeStream()
    let early = try update(.terminal, .completed, connectionId: "b4")
    let finished = AdapterEvent(
      kind: .turnFinished, connectionId: "b4", threadId: "thread", turnId: "turn",
      payload: ["outcome": "failed"])
    continuation.yield(EventEnvelope(epoch: "epoch", sequence: 1, event: early))
    continuation.yield(EventEnvelope(epoch: "epoch", sequence: 2, event: finished))
    continuation.finish()
    let printer = Self.printer(.codex, json: true)
    let result = try await printer.follow(events, timeout: .seconds(120))
    #expect(result == .failed)
  }

  @Test func protocolSendAlreadySettled() async throws {
    let (events, continuation) = AsyncStream<EventEnvelope>.makeStream()
    defer { continuation.finish() }
    let printer = Self.printer(.agentProtocol, json: true, outcome: .failed)
    let result = try await printer.follow(events, timeout: .zero)
    #expect(result == .failed)
  }

  @Test func settledSendReadsTheReconciledReply() async throws {
    let printer = Self.printer(.agentProtocol, outcome: .completed)
    let (events, continuation) = AsyncStream<EventEnvelope>.makeStream()
    defer { continuation.finish() }
    let outcome = try await printer.follow(events, timeout: .zero)
    #expect(outcome == .completed)
    let replies = try await printer.finalProtocolReplies(outcome: .completed) { params in
      #expect(params.threadId == "thread")
      return [
        DisplayItem(
          id: "reply", threadId: params.threadId, turnId: "turn", role: .assistant,
          type: "agentMessage", payload: ["text": .string("final reply")], sequence: 2,
          provenance: .snapshot)
      ]
    }
    #expect(replies == ["final reply"])
  }

  @Test func missingTranscriptDoesNotMaskTheOutcome() async throws {
    let printer = Self.printer(.agentProtocol)
    await #expect(throws: CancellationError.self) {
      try await printer.finalProtocolReplies(outcome: .completed) { _ in throw CancellationError() }
    }
    for outcome in [TurnOutcome.cancelled, .failed] {
      let replies = try await printer.finalProtocolReplies(outcome: outcome) { _ in throw CancellationError()
      }
      #expect(replies.isEmpty)
    }
  }

  @Test func protocolRepliesStayWithinTheSentTurn() {
    func item(_ index: Int, _ role: DisplayItemRole, _ turnId: String? = nil) -> DisplayItem {
      DisplayItem(
        id: String(index), threadId: "thread", turnId: turnId, role: role,
        type: role == .user ? "userMessage" : "agentMessage",
        payload: ["text": .string(String(index))], sequence: index, provenance: .snapshot)
    }
    let items = [
      item(1, .user, "previous"), item(2, .assistant),
      item(3, .user, "turn"), item(4, .assistant), item(5, .assistant, "turn"),
      item(6, .user), item(7, .assistant),
    ]
    #expect(Self.printer(.agentProtocol).protocolReplies(items) == ["4", "5"])
  }
}
