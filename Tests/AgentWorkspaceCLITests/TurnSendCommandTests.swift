import ArgumentParser
import Foundation
import Testing
import WorkspaceProtocol

@testable import AgentWorkspaceCLI

@Suite struct TurnSendCommandTests {
  @Test func allowRestartIsSentOnlyWhenGiven() throws {
    let plain = try TurnCommand.Send.parse(["t1", "hello", "there"])
    #expect(plain.sendParams == TurnSend.Params(threadId: "t1", text: "hello there"))
    let consented = try TurnCommand.Send.parse(["t1", "hello", "--allow-restart"])
    #expect(consented.sendParams == TurnSend.Params(threadId: "t1", text: "hello", allowRestart: true))
  }
}
