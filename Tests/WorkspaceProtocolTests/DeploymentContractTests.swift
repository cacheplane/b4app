import Foundation
import Testing
import WorkspaceProtocol

struct DeploymentContractTests {
  private func fixture(_ version: String = "v1") throws -> Data {
    let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: tests.appending(path: "Fixtures/deployments/qualification-\(version).json"))
  }

  @Test func connectionActionsOnlyCarryWorkspaceIDs() throws {
    let id = UUID()
    let empty: JSONValue = [:]
    #expect(try empty.decode(DeploymentConnect.Params.self).workspaceID == nil)
    #expect(throws: WorkspaceError.self) { try empty.decode(DeploymentVerify.Params.self) }
    for key in ["apiKey", "modelKey", "token"] {
      let input: JSONValue = ["workspaceID": .string(id.uuidString), key: "fixture-private-value"]
      #expect(throws: WorkspaceError.self) { try input.decode(DeploymentConnect.Params.self) }
      #expect(throws: WorkspaceError.self) { try input.decode(DeploymentVerify.Params.self) }
      #expect(throws: WorkspaceError.self) { try input.decode(DeploymentDisconnect.Params.self) }
    }
    let checked = try JSONValue(encoding: DeploymentConfigured(workspaceID: id))
    #expect(checked == ["workspaceID": .string(id.uuidString)])
    #expect(try checked.decode(DeploymentVerify.Params.self).workspaceID == id)
  }

  @Test func inspectionIsTypedAndNeedsNoOperationID() throws {
    let line =
      #"{"protocolVersion":1,"kind":"command","requestId":"r","method":"deployment.inspect","params":{"stage":"/package","report":"/report.json"}}"#
    let command = try parseCommand(Data(line.utf8))
    #expect(command.method == .deploymentInspect)
    #expect(!command.method.isMutation)
    #expect(
      try command.params(for: DeploymentInspect.self) == .init(stage: "/package", report: "/report.json"))
  }

  @Test(arguments: ["v1", "v2"])
  func readsTheFrameworkReport(version: String) throws {
    let pack = try LangSmithPack(json: fixture(version))
    #expect(pack.graphs["/hello#agent"] == "./.b4/build/hello.ts:graph")
    #expect(pack.files.contains { $0.path == "langgraph.json" })
    #expect(pack.treeSha256 != pack.stageSha256)
  }

  @Test(arguments: ["v1", "v2"])
  func rejectsInvalidReportsWithoutReflectingTheirContents(version: String) throws {
    let report = try #require(
      JSONCoding.decoder.decode(JSONValue.self, from: fixture(version)).objectValue)
    let files = try #require(report["files"]?.arrayValue)
    var secret = try #require(files.first?.objectValue)
    secret["token"] = "private-test-value"
    let mutations: [[String: JSONValue]] = [
      ["schema": "future"], ["schema": "b4-langsmith-pack-v3"], ["target": "node"], ["nodeVersion": "22"],
      ["verification": "verified"], ["auth": false], ["recipeSha256": "abc"],
      ["stageSha256": .string(String(repeating: "A", count: 64))],
      ["apiKey": "private-test-value"], ["files": .array([.object(secret)] + files.dropFirst())],
      ["files": .array(files.reversed())], ["files": .array(files + files)],
      ["files": []], ["graphs": .object([:])],
      ["graphs": ["hello": "./.b4/build/hello.ts:graph"]],
      ["graphs": ["/hello#agent": "./.b4/build/missing.ts:graph"]],
      ["graphs": ["/hello#agent": "./.b4/build/auth.ts:graph"]],
      ["graphs": ["/other#agent": "./.b4/build/hello.ts:graph"]],
      ["graphs": ["/../hello#agent": "./.b4/build/hello.ts:graph"]],
      ["graphs": ["/[slug]#agent": "./.b4/build/hello.ts:graph"]],
    ]
    for mutation in mutations {
      let value = JSONValue.object(report.merging(mutation) { _, new in new })
      let data = try JSONCoding.encoder.encode(value)
      #expect(throws: LangSmithPack.Invalid.report) { try LangSmithPack(json: data) }
    }
    #expect(throws: LangSmithPack.Invalid.report) {
      try LangSmithPack(json: Data("private-test-value".utf8))
    }
  }

  @Test func rejectsDuplicateMembersInReportsRoutesAndFiles() throws {
    let data = try fixture()
    let report = try LangSmithPack(json: data)
    let text = String(decoding: data, as: UTF8.self)
    let hash = try #require(report.files.first?.sha256)
    for (member, duplicate) in [
      (#""verification": "unverified""#, #""verification": "verified""#),
      (#""/hello#agent": "./.b4/build/hello.ts:graph""#, #""/hello#agent": "private-test-value""#),
      ("\"sha256\": \"\(hash)\"", "\"sha256\": \"\(report.stageSha256)\""),
    ] {
      let ambiguous = text.replacingOccurrences(of: member, with: "\(member), \(duplicate)")
      #expect(ambiguous != text)
      #expect(throws: LangSmithPack.Invalid.report) {
        try LangSmithPack(json: Data(ambiguous.utf8))
      }
    }
  }

  @Test func rejectsUntrustedFileMetadata() throws {
    let report = try #require(
      JSONCoding.decoder.decode(JSONValue.self, from: fixture()).objectValue)
    let files = try #require(report["files"]?.arrayValue)
    let index = try #require(files.firstIndex { $0["path"] == "b4.config.ts" })
    let first = try #require(files[index].objectValue)
    let mutations: [[String: JSONValue]] = [
      ["path": "../escape"], ["path": "/absolute"], ["path": "src/.env.local"],
      ["path": "src/.npmrc"],
      ["path": "src"], ["path": "Src/index.ts"], ["path": "src/AUTH.ts"], ["path": "src//x"],
      ["path": "aux.TS"], ["path": "src/route."], ["path": "src/unicodé"], ["path": "src/ a"],
      ["size": 16_777_217],
      ["size": -1], ["size": 0.5], ["executable": "no"], ["sha256": "bad"],
    ]
    for mutation in mutations {
      let replacement = JSONValue.object(first.merging(mutation) { _, new in new })
      var value = report
      var inventory = files
      inventory[index] = replacement
      inventory.sort { ($0["path"]?.stringValue ?? "") < ($1["path"]?.stringValue ?? "") }
      value["files"] = .array(inventory)
      let data = try JSONCoding.encoder.encode(value)
      #expect(throws: LangSmithPack.Invalid.report) { try LangSmithPack(json: data) }
    }
  }
}
