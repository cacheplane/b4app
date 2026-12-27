import ArgumentParser
import Foundation
import Testing
import WorkspaceProtocol

@testable import AgentWorkspaceCLI

@Suite struct DeploymentCommandsTests {
  private let arguments = [
    "deployment", "inspect", "--stage", "private-stage", "--report", "private-report.json",
  ]

  private func inspect(_ extra: [String] = []) throws -> DeploymentCommand.Inspect {
    let command = try AgentWorkspace.parseAsRoot(arguments + extra)
    return try #require(command as? DeploymentCommand.Inspect)
  }

  private func pack(_ version: String = "v1") throws -> LangSmithPack {
    let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let url = tests.appending(path: "Fixtures/deployments/qualification-\(version).json")
    return try LangSmithPack(json: Data(contentsOf: url))
  }

  @Test func requiresBothLocalInputsAndHasNoSubmitCommand() {
    for args in [
      ["deployment", "inspect", "--stage", "stage"],
      ["deployment", "inspect", "--report", "report.json"],
      ["deployment", "submit"],
    ] {
      #expect(throws: (any Error).self) { _ = try AgentWorkspace.parseAsRoot(args) }
    }
  }

  @Test func describesTheOfflineCheckWithoutExposingPaths() throws {
    let pack = try pack()
    let text = try inspect().render(pack)
    for field in [
      "LangSmith", "unverified", "\(pack.files.count) files", "/hello#agent",
      pack.treeSha256, pack.recipeSha256, pack.stageSha256,
    ] {
      #expect(text.contains(field))
    }
    #expect(!text.contains("private-stage") && !text.contains("private-report"))
    #expect(!text.contains("auth.ts"))
  }

  @Test(arguments: ["v1", "v2"])
  func jsonOutputContainsOnlyTheSummaryInTheStandardEnvelope(version: String) throws {
    let pack = try pack(version)
    let stage = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: stage) }
    let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Fixtures/deployments")
    for file in pack.files {
      let url = stage.appending(path: file.path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      if file.path == "langgraph.json" {
        try FileManager.default.copyItem(at: fixtures.appending(path: "langgraph-\(version).json"), to: url)
      } else {
        try Data(file.path.utf8).write(to: url)
      }
    }
    let command = try DeploymentCommand.Inspect.parse([
      "--stage", stage.path, "--report", fixtures.appending(path: "qualification-\(version).json").path,
      "--json",
    ])
    let output = try command.output()
    let value = try JSONCoding.decoder.decode(JSONValue.self, from: Data(output.utf8))
    let expected: JSONValue = [
      "ok": true,
      "result": [
        "target": "langsmith", "verification": "unverified",
        "fileCount": .number(Double(pack.files.count)), "graphs": ["/hello#agent"],
        "treeSha256": .string(pack.treeSha256), "stageSha256": .string(pack.stageSha256),
        "recipeSha256": .string(pack.recipeSha256),
      ],
    ]
    #expect(value == expected)
    try Data("private-test-value".utf8).write(to: stage.appending(path: "package.json"))
    #expect(throws: WorkspaceError.self) { try command.output() }
  }

  @Test func missingPackageFailsLocallyWithoutEchoingInputPaths() throws {
    let command = try inspect(["--json"])
    do {
      _ = try command.output()
      Issue.record("An absent stage or report must fail inspection")
    } catch let error as WorkspaceError {
      #expect(Exit.code(for: error) == Exit.invalid)
      let message = Format.jsonError(error)
      #expect(!message.contains("private-stage") && !message.contains("private-report"))
    }
  }
}
