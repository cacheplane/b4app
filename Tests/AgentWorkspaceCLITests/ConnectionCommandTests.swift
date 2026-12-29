import ArgumentParser
import Testing

@testable import AgentWorkspaceCLI

struct ConnectionCommandTests {
  @Test func removalNeedsAnIDAndHistoryIsOptIn() throws {
    #expect(throws: (any Error).self) { try ConnectionCommand.parseAsRoot(["remove"]) }
    let command = try #require(
      try ConnectionCommand.parseAsRoot(["remove", "fixture-id"]) as? ConnectionCommand.Remove)
    #expect(command.id == "fixture-id")
    #expect(try !ConnectionCommand.List.parse([]).all)
    #expect(try ConnectionCommand.List.parse(["--all"]).all)
  }
}
