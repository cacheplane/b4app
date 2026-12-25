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
      let outcome = try await EventPrinter(threadId: "thread", turnId: "turn", json: true)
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
