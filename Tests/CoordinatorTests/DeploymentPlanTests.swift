import CryptoKit
import Darwin
import Foundation
import Testing
import WorkspaceProtocol

@testable import Coordinator

struct DeploymentPlanTests {
  private struct Fixture {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: UUID().uuidString)
    var stage: URL { root.appending(path: "stage") }
    var report: URL { root.appending(path: "report.json") }
    var route: URL { stage.appending(path: "src/app/hello/index.ts") }

    // Only the host config is real. Every other file contains its own path,
    // deliberately invalid as project code. A review never executes it.
    func prepare() throws {
      let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      let data = try Data(contentsOf: tests.appending(path: "Fixtures/deployments/qualification-v1.json"))
      for file in try LangSmithPack(json: data).files {
        let url = stage.appending(path: file.path)
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if file.path == "langgraph.json" {
          try FileManager.default.copyItem(
            at: tests.appending(path: "Fixtures/deployments/langgraph-v1.json"), to: url)
        } else {
          try Data(file.path.utf8).write(to: url)
        }
      }
      try data.write(to: report)
    }

    /// Recompute the report after changing the stage so the inventory still
    /// matches every byte. Only comparing the decoded config catches the change.
    func replaceConfig(_ bytes: Data, aliasRoute: Bool = false) throws {
      let original = try Data(contentsOf: report)
      let value = try JSONCoding.decoder.decode(JSONValue.self, from: original)
      var fields = try #require(value.objectValue)
      var entries = try #require(fields["files"]?.arrayValue)
      let index = try #require(entries.firstIndex { $0["path"] == "langgraph.json" })
      let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
      entries[index] = [
        "path": "langgraph.json", "sha256": .string(digest), "size": .number(Double(bytes.count)),
        "executable": false,
      ]
      try bytes.write(to: stage.appending(path: "langgraph.json"))
      if aliasRoute {
        let old = ".b4/build/hello.ts"
        let new = ".b4/build/hello-world.ts"
        try FileManager.default.moveItem(at: stage.appending(path: old), to: stage.appending(path: new))
        let graphIndex = try #require(entries.firstIndex { $0["path"]?.stringValue == old })
        var entry = try #require(entries[graphIndex].objectValue)
        entry["path"] = .string(new)
        entries[graphIndex] = .object(entry)
        fields["graphs"] = ["/hello/world#agent": "./.b4/build/hello-world.ts:graph"]
      }
      fields["files"] = .array(entries)
      let files = try LangSmithPack(json: JSONCoding.encoder.encode(JSONValue.object(fields))).files
      fields["stageSha256"] = .string(LangSmithDeployment.digest(files))
      try JSONCoding.encoder.encode(JSONValue.object(fields)).write(to: report)
    }

    func review() throws -> LangSmithPack {
      try DeploymentPlan.review(stage: stage, report: report)
    }
  }

  @Test func readsStageAndRejectsChangedBytesOrModeOnReview() throws {
    let fixture = Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.prepare()
    let pack = try fixture.review()
    #expect(pack.graphs["/hello#agent"] == "./.b4/build/hello.ts:graph")
    #expect(pack.files.count == 9)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.route.path)
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.route.path)
    let original = try Data(contentsOf: fixture.route)
    try Data(repeating: 0, count: original.count).write(to: fixture.route)
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
    try Data().write(to: fixture.route)
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
  }

  @Test func rejectsExtraHiddenFilesDirectoriesAndMissingEntries() throws {
    let fixture = Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.prepare()
    let extra = fixture.stage.appending(path: ".env")
    try Data().write(to: extra)
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
    try FileManager.default.removeItem(at: extra)
    try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: false)
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
    try FileManager.default.removeItem(at: extra)
    try FileManager.default.removeItem(at: fixture.route)
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
  }

  @Test func rejectsLinkedFilesAndDirectoriesEvenWithIdenticalContents() throws {
    let fixture = Fixture()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: fixture.root) }
    try fixture.prepare()
    let outside = fixture.root.appending(path: "linked")
    for url in [fixture.route, fixture.route.deletingLastPathComponent(), fixture.stage] {
      try fm.moveItem(at: url, to: outside)
      try fm.createSymbolicLink(at: url, withDestinationURL: outside)
      #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
      try fm.removeItem(at: url)
      try fm.moveItem(at: outside, to: url)
    }
    try fm.linkItem(at: fixture.route, to: outside)
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
    try fm.removeItem(at: outside)
    try fm.removeItem(at: fixture.route)
    try #require(mkfifo(fixture.route.path, 0o600) == 0)
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
  }

  @Test func rejectsAReportClaimingADifferentRouteWithTheSameSlug() throws {
    let fixture = Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.prepare()
    let data = try Data(contentsOf: fixture.stage.appending(path: "langgraph.json"))
    let value = try JSONCoding.decoder.decode(JSONValue.self, from: data)
    var config = try #require(value.objectValue)
    config["graphs"] = ["/hello-world#agent": "./.b4/build/hello-world.ts:graph"]
    try fixture.replaceConfig(JSONCoding.encoder.encode(JSONValue.object(config)), aliasRoute: true)
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
  }

  @Test func rejectsMalformedOrExpandedHostConfigurationEvenWhenDigestMatches() throws {
    let fixture = Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.prepare()
    let data = try Data(contentsOf: fixture.stage.appending(path: "langgraph.json"))
    let value = try JSONCoding.decoder.decode(JSONValue.self, from: data)
    let original = try #require(value.objectValue)
    let changes: [(String, JSONValue?)] = [
      ("graphs", ["/hello#agent": "./other.ts:graph"]),
      ("dependencies", [".", "other"]), ("node_version", "22"), ("env", ".env"),
      ("auth", nil), ("auth", ["path": "./.b4/build/auth.ts:auth", "disable_studio_auth": false]),
      ("auth", ["path": "./other.ts:auth", "disable_studio_auth": true]),
      ("auth", ["path": "./.b4/build/auth.ts:auth", "disable_studio_auth": true, "extra": true]),
    ]
    for (key, replacement) in changes {
      var config = original
      config[key] = replacement
      try fixture.replaceConfig(JSONCoding.encoder.encode(JSONValue.object(config)))
      #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
    }
    try fixture.replaceConfig(Data("not JSON".utf8))
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
    let duplicate = String(decoding: data, as: UTF8.self)
      .replacingOccurrences(
        of: #""node_version": "24""#, with: #""node_version": "24", "node_version": "22""#)
    try fixture.replaceConfig(Data(duplicate.utf8))
    #expect(throws: DeploymentPlan.Invalid.stage) { try fixture.review() }
  }

  @Test func allowsAnEmptySourceFile() throws {
    let fixture = Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.prepare()
    let data = try Data(contentsOf: fixture.report)
    let value = try JSONCoding.decoder.decode(JSONValue.self, from: data)
    var report = try #require(value.objectValue)
    var entries = try #require(report["files"]?.arrayValue)
    let path = "src/empty.ts"
    let digest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    entries.insert(["path": .string(path), "sha256": .string(digest), "size": 0, "executable": false], at: 8)
    report["files"] = .array(entries)
    let files = try LangSmithPack(json: JSONCoding.encoder.encode(JSONValue.object(report))).files
    let source = files.filter { !$0.path.hasPrefix(".b4/") && $0.path != "langgraph.json" }
    report["treeSha256"] = .string(LangSmithDeployment.digest(source))
    report["stageSha256"] = .string(LangSmithDeployment.digest(files))
    try JSONCoding.encoder.encode(JSONValue.object(report)).write(to: fixture.report)
    try Data().write(to: fixture.stage.appending(path: path))
    #expect(try fixture.review().files.count == 10)
  }

  @Test func admitsSchemasOnlyForReportedRoutes() throws {
    let fixture = Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.prepare()
    let original = try Data(contentsOf: fixture.report)
    let pack = try LangSmithPack(json: original)
    let value = try JSONCoding.decoder.decode(JSONValue.self, from: original)
    let template = try #require(pack.files.first)
    for slug in ["hello", "other"] {
      let path = ".b4/routes/\(slug)/tools.json"
      let file = LangSmithPack.File(
        path: path, sha256: template.sha256, size: template.size, executable: false)
      var report = try #require(value.objectValue)
      var entries = try #require(value["files"]?.arrayValue)
      var entry = try #require(entries.first?.objectValue)
      entry["path"] = .string(path)
      entries.insert(.object(entry), at: 2)
      report["files"] = .array(entries)
      report["stageSha256"] = .string(LangSmithDeployment.digest(pack.files + [file]))
      try JSONCoding.encoder.encode(JSONValue.object(report)).write(to: fixture.report)
      let url = fixture.stage.appending(path: path)
      let directory = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data(template.path.utf8).write(to: url)
      if slug == "hello" {
        #expect(try fixture.review().files.count == 10)
      } else {
        #expect(throws: DeploymentPlan.Invalid.report) { try fixture.review() }
      }
      try FileManager.default.removeItem(at: directory)
    }
  }

  @Test func rejectsLinkedOrForgedReportsAndReportsInsideTheStage() throws {
    let fixture = Fixture()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: fixture.root) }
    try fixture.prepare()
    let inside = fixture.stage.appending(path: "report.json")
    try fm.copyItem(at: fixture.report, to: inside)
    #expect(throws: DeploymentPlan.Invalid.self) {
      try DeploymentPlan.review(stage: fixture.stage, report: inside)
    }
    try fm.removeItem(at: inside)
    let linked = fixture.root.appending(path: "linked")
    try fm.createSymbolicLink(at: linked, withDestinationURL: fixture.report)
    #expect(throws: DeploymentPlan.Invalid.report) {
      try DeploymentPlan.review(stage: fixture.stage, report: linked)
    }
    let data = try Data(contentsOf: fixture.report)
    let value = try JSONCoding.decoder.decode(JSONValue.self, from: data)
    for key in ["treeSha256", "stageSha256"] {
      var forged = try #require(value.objectValue)
      forged[key] = value["recipeSha256"]
      try JSONCoding.encoder.encode(JSONValue.object(forged)).write(to: fixture.report)
      #expect(throws: DeploymentPlan.Invalid.report) { try fixture.review() }
    }
    try Data("confidential".utf8).write(to: fixture.report)
    #expect(throws: DeploymentPlan.Invalid.report) { try fixture.review() }
  }
}
