import ArgumentParser
import Foundation
import Testing
import WorkspaceProtocol

@testable import AgentWorkspaceCLI

@Suite struct ThreadImportCommandTests {
  private let claude = Connection(id: "c-claude", kind: .claude, label: "Claude", target: "/usr/bin/claude")

  @Test func theSessionAndFolderAreSentAndTheFolderDefaultsToTheCurrentOne() throws {
    let given = try ThreadCommand.Import.parse([
      "--session", "abc-123", "--cwd", "/tmp/app", "--title", "Old",
    ])
    .importParams(for: claude)
    #expect(
      given
        == ThreadImport.Params(
          connectionId: "c-claude", nativeSessionId: "abc-123", workingDirectory: "/tmp/app", title: "Old"))
    #expect(
      try ThreadCommand.Import.parse(["--session", "abc-123"]).importParams(for: claude).workingDirectory
        == FileManager.default.currentDirectoryPath)
  }

  @Test func theSessionIsRequired() {
    #expect(throws: (any Error).self) { _ = try ThreadCommand.Import.parse([]) }
  }
}
