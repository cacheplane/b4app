import CryptoKit
import Foundation
import Testing
import WorkspaceProtocol

@testable import Coordinator

struct DeploymentArchiveTests {
  @Test func copiesOnlyReviewedBytesAndModes() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Fixtures/deployments")
    let report = directory.appending(path: "qualification-v2.json")
    let pack = try LangSmithPack(json: Data(contentsOf: report))
    let stage = root.appending(path: "stage")
    for file in pack.files {
      let url = stage.appending(path: file.path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let bytes =
        file.path == "langgraph.json"
        ? try Data(contentsOf: directory.appending(path: "langgraph-v2.json")) : Data(file.path.utf8)
      try bytes.write(to: url)
    }
    let snapshot = try DeploymentPlan.capture(stage: stage, report: report)
    let file = stage.appending(path: "src/auth.ts")
    try Data("tamper".utf8).write(to: file)
    #expect(throws: DeploymentPlan.Invalid.stage) { try DeploymentPlan.capture(stage: stage, report: report) }

    let tar = root.appending(path: "checked.tgz")
    try DeploymentArchive.encode(snapshot).write(to: tar)
    let rebuilt = root.appending(path: "rebuilt")
    try FileManager.default.createDirectory(at: rebuilt, withIntermediateDirectories: true)
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/tar")
    process.arguments = ["-xzf", tar.path, "-C", rebuilt.path]
    process.environment = [:]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    let checked = try DeploymentPlan.review(stage: rebuilt, report: report)
    #expect(checked.stageSha256 == pack.stageSha256)
    #expect(throws: WorkspaceError.self) { try DeploymentPackage(snapshot: snapshot) }
  }
}
