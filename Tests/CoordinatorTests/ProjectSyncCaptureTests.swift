import Foundation
import Testing
import WorkspaceProtocol
import WorkspaceSync

@testable import Coordinator

/// Publish an ordinary source project, without a node_modules, a project CLI or project execution.
struct SourceFixture {
  let root: URL
  let project: URL
  let sample: URL
  var agent: URL { project.appending(path: "src/app/hello/index.ts") }

  init() throws {
    sample = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Fixtures/deployments/hello-v2")
    root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    project = root.appending(path: "project")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: sample.appending(path: "stage"), to: project)
    try FileManager.default.removeItem(at: project.appending(path: "langgraph.json"))
  }

  func close() { try? FileManager.default.removeItem(at: root) }
}

struct ProjectSyncCaptureTests {
  @Test func digestMatchesFrameworkAndIgnoresRuntimeWrites() async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let root = try ProjectSourceRoot(path: f.project.path)
    let original = try await root.capture()
    let report = try LangSmithPack(json: Data(contentsOf: f.sample.appending(path: "report.json")))
    #expect(original.tree == report.treeSha256)
    for path in [".env", ".git/config", "workspace/output.md", "node_modules/bad.js", "other/private.md"] {
      let file = f.project.appending(path: path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("not permitted".utf8).write(to: file)
    }
    #expect(try await root.capture().tree == original.tree)
    try Data("new prompt".utf8).write(to: f.agent, options: .atomic)
    let edited = try await root.capture()
    #expect(edited.tree != original.tree)
    #expect(Set(edited.contents.keys).subtracting(original.contents.keys).count == 1)
  }

  @Test(arguments: ["link", "hard-link", "credential", "large", "empty", "replaced", "mode", "reserved"])
  func unsafeInputNeverBecomesASnapshot(_ fault: String) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let root = try ProjectSourceRoot(path: f.project.path)
    let file = f.project.appending(path: "src/app/test.ts")
    switch fault {
    case "link": try FileManager.default.createSymbolicLink(at: file, withDestinationURL: f.agent)
    case "hard-link": try FileManager.default.linkItem(at: f.agent, to: file)
    case "credential": try Data("const password = 'private-literal'".utf8).write(to: file)
    case "large": try Data(repeating: 97, count: 2_097_153).write(to: file)
    case "empty": try FileManager.default.removeItem(at: f.project.appending(path: "src"))
    case "replaced":
      try FileManager.default.moveItem(at: f.project, to: f.root.appending(path: "elsewhere"))
      try FileManager.default.copyItem(at: f.sample.appending(path: "stage"), to: f.project)
    case "mode": try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.agent.path)
    default: try Data().write(to: f.project.appending(path: "src/app/.env"))
    }
    await #expect(throws: (any Error).self) { _ = try await root.capture() }
  }
}
