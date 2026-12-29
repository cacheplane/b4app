import ArgumentParser
import Testing
import WorkspaceProtocol

@testable import AgentWorkspaceCLI

@Suite struct RequestRespondCommandTests {
  @Test func repeatedAnswersRemainOneQuestionResponse() throws {
    let command = try RequestCommand.Respond.parse(["r", "--answer", "q=a", "--answer", "q=b"])
    #expect(
      try command.responseParams() == RequestRespond.Params(requestId: "r", answers: ["q": ["a", "b"]]))
  }

  @Test func declineIsOneResponse() throws {
    let command = try RequestCommand.Respond.parse(["r", "--decline", "--json"])
    #expect(try command.responseParams() == RequestRespond.Params(requestId: "r", decline: true))
    for other in [["--accept"], ["--accept-session"], ["--answer", "q=value"]] {
      #expect(throws: (any Error).self) {
        try RequestCommand.Respond.parse(["r", "--decline"] + other)
      }
    }
  }
}
