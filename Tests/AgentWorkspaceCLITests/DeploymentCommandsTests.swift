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

  @Test func packingNeedsTrustAndANewDestinationOutsideTheProject() throws {
    let base = ["deploy", "pack", "--project", "./example"]
    for args in [
      ["--output", "./out"], ["--trust-project"],
      ["--trust-project", "--output", "./example"], ["--trust-project", "--output", "./example/out"],
      ["--trust-project", "--output", "new\nline"], ["--trust-project", "--output", ""],
    ] {
      #expect(throws: (any Error).self) { _ = try AgentWorkspace.parseAsRoot(base + args) }
    }
    let parsed = try AgentWorkspace.parseAsRoot(
      base + ["--output", "./example-staged", "--trust-project", "--json"])
    let command = try #require(parsed as? DeploymentCommand.Pack)
    let cwd = FileManager.default.currentDirectoryPath
    #expect(command.global.json)
    #expect(command.params.project == cwd + "/example")
    #expect(command.params.output == cwd + "/example-staged")
  }

  @Test func packedOutputOffersPlansOnlyForEligiblePackages() throws {
    let review = try receipt(.planned)
    for profile: DeploymentProfile? in [.releaseNotes, nil] {
      let packed = DeploymentPacked(
        stage: "/output folder/stage", report: "/output folder/report.json",
        inspection: review.inspection, files: review.files, profile: profile)
      let text = try DeploymentOutput.packed(packed, json: false)
      for field in [packed.stage, packed.report, packed.inspection.stageSha256, "unverified"] + packed.files {
        #expect(text.contains(field))
      }
      #expect(text.contains("deploy plan") == (profile != nil))
      #expect(!text.contains("--confirm-stage"))
      let json = try DeploymentOutput.packed(packed, json: true)
      let result = try JSONCoding.decoder.decode(JSONValue.self, from: Data(json.utf8))["result"]
      #expect(result?["canPlan"]?.boolValue == (profile != nil))
      #expect(result?["profile"]?.stringValue == profile?.rawValue)
      #expect(result?["stage"]?.stringValue == packed.stage)
      #expect(result?["report"]?.stringValue == packed.report)
      #expect(result?["inspection"]?["verification"] == "unverified")
    }
  }

  @Test func aMixedPackageReportsWhichGraphsRunAndKeepsTheAssistantMapping() throws {
    let probeID = UUID()
    let customID = UUID()
    let inspection = DeploymentInspection(
      graphs: ["/hello#agent", "/support/triage#agent"], fileCount: 2,
      treeSha256: "source", recipeSha256: "recipe", stageSha256: "stage")
    let files = ["package.json", "package-lock.json"]
    func graphs(_ probe: UUID?, _ custom: UUID?) -> [DeploymentGraph] {
      [
        .init(route: "/hello#agent", graphID: "hello", probe: .hello, assistantID: probe),
        .init(route: "/support/triage#agent", graphID: "support_striage", probe: nil, assistantID: custom),
      ]
    }
    let package = DeploymentPacked(
      stage: "/build/stage", report: "/build/report.json", inspection: inspection,
      files: files, profile: .project, graphs: graphs(nil, nil))
    let local = try DeploymentOutput.packed(package, json: false)
    #expect(local.contains("deploy plan"))
    #expect(local.contains("Run Hello"))
    #expect(local.contains("support_striage") && local.contains("no invocation"))
    let packedJSON = try DeploymentOutput.packed(package, json: true)
    let packedResult = try JSONCoding.decoder.decode(JSONValue.self, from: Data(packedJSON.utf8))["result"]
    #expect(packedResult?["canPlan"] == true)
    #expect(packedResult?["reviewedGraphs"] == nil)
    #expect(packedResult?["graphs"]?.arrayValue?.last?["graphID"] == "support_striage")

    for phase: DeploymentPhase in [.planned, .unconfirmed, .ready] {
      let approval = phase == .planned
      let complete = phase == .ready
      let review = DeploymentReceipt(
        id: UUID(), workspaceID: UUID(), name: "demo-1234", phase: phase, inspection: inspection,
        files: files, configured: true, updatedAt: Date(), message: "Fixture",
        deploymentID: approval ? nil : UUID(), revisionID: approval ? nil : UUID(),
        graphs: graphs(approval ? nil : probeID, complete ? customID : nil))
      let text = try DeploymentOutput.receipt(review, json: false)
      #expect(text.contains("/support/triage#agent") && text.contains("support_striage"))
      #expect(text.contains("no invocation"))
      #expect(text.contains("--confirm-stage") == approval)
      #expect(text.contains(probeID.uuidString) == !approval)
      #expect(text.contains(customID.uuidString) == complete)
      #expect(text.contains(review.probeDescription))
      #expect(text.contains("Hello invocation verified") == !approval)
      #expect(text.contains("no successful check recorded") == (phase == .unconfirmed))
      let json = try DeploymentOutput.receipt(review, json: true)
      let result = try JSONCoding.decoder.decode(JSONValue.self, from: Data(json.utf8))["result"]
      #expect(result?["profile"] == "project" && result?["phase"]?.stringValue == phase.rawValue)
      #expect(result?["reviewedGraphs"] == nil)
      let entries = try #require(result?["graphs"]?.arrayValue)
      try #require(entries.count == 2)
      #expect(entries[0]["probe"] == "hello")
      #expect(entries[1]["probe"] == .null && entries[1]["route"] == "/support/triage#agent")
      #expect(entries[0]["assistantID"]?.stringValue == (approval ? nil : probeID.uuidString))
      #expect(entries[1]["assistantID"]?.stringValue == (complete ? customID.uuidString : nil))
      if complete {
        #expect(result?["canCleanup"] == true && result?["canReconcile"] == true)
        #expect(text.contains("deploy cleanup") && text.contains("deploy reconcile"))
        let listed = try DeploymentOutput.history(.init(receipts: [review]), json: true)
        let history = try JSONCoding.decoder.decode(JSONValue.self, from: Data(listed.utf8))
        #expect(history["result"]?["receipts"]?.arrayValue?.first?["graphs"]?.arrayValue == entries)
      }
    }
  }

  @Test func aCustomAgentNamedHelloGetsNoSampleInvocation() throws {
    let custom = DeploymentPacked(
      stage: "/build/stage", report: "/build/report.json",
      inspection: .init(
        graphs: ["/hello#agent"], fileCount: 1, treeSha256: "a", recipeSha256: "b", stageSha256: "c"),
      files: ["package.json"], profile: .project,
      graphs: [.init(route: "/hello#agent", graphID: "hello", probe: nil)])
    let local = try DeploymentOutput.packed(custom, json: false)
    #expect(local.contains("no invocation"))
    #expect(!local.contains("Run Hello"))
  }

  @Test func releaseNotesReceiptsDescribeTheRightVerification() throws {
    let receipt = DeploymentReceipt(
      id: UUID(), workspaceID: UUID(), name: "notes-1234", phase: .planned,
      inspection: .init(
        graphs: ["/release-notes#agent"], fileCount: 1,
        treeSha256: "source", recipeSha256: "recipe", stageSha256: "stage"),
      files: ["package.json"], configured: true, updatedAt: Date(), message: "Fixture")
    let text = try DeploymentOutput.receipt(receipt, json: false)
    #expect(text.contains(DeploymentProfile.releaseNotes.probeDescription))
    #expect(!text.contains("greets Ada"))
    let json = try DeploymentOutput.receipt(receipt, json: true)
    let result = try JSONCoding.decoder.decode(JSONValue.self, from: Data(json.utf8))["result"]
    #expect(result?["profile"] == "release-notes")
  }

  @Test func requiresBothLocalInputsAndAReviewForSubmit() {
    for args in [
      ["deployment", "inspect", "--stage", "stage"],
      ["deployment", "inspect", "--report", "report.json"],
      ["deployment", "submit"],
    ] {
      #expect(throws: (any Error).self) { _ = try AgentWorkspace.parseAsRoot(args) }
    }
  }

  @Test(arguments: ["deploy", "deployment"])
  func bothSpellingsOfferInspectionAndAccountHistory(command: String) throws {
    let check = try AgentWorkspace.parseAsRoot([command] + arguments.dropFirst())
    #expect(check is DeploymentCommand.Inspect)
    let list = try AgentWorkspace.parseAsRoot([command, "list", "--json"])
    #expect((list as? DeploymentCommand.List)?.global.json == true)
  }

  @Test func workspaceCommandsNeverAcceptKeysAndDisconnectRequiresConfirmation() throws {
    let workspace = UUID()
    let target = ["--workspace", workspace.uuidString]
    for subcommand in ["connect", "workspaces", "verify", "disconnect"] {
      let base =
        ["deploy", subcommand] + (subcommand == "workspaces" ? [] : target)
        + (subcommand == "disconnect" ? ["--confirm"] : [])
      _ = try AgentWorkspace.parseAsRoot(base + ["--json"])
      for flag in ["--api-key", "--model-key", "--token"] {
        #expect(throws: (any Error).self) {
          _ = try AgentWorkspace.parseAsRoot(base + [flag, "fixture-private-value"])
        }
      }
    }
    #expect(try DeploymentCommand.Connect.parse([]).workspace == nil)
    #expect(try DeploymentCommand.Connect.parse(target).workspace == workspace)
    #expect(throws: (any Error).self) { _ = try DeploymentCommand.Disconnect.parse(target) }
    #expect(throws: (any Error).self) { _ = try DeploymentCommand.Verify.parse([]) }
    let command = try DeploymentCommand.Workspaces.parse(["--json"])
    let json = try command.render(.init(receipts: [receipt(.planned)], workspaceIDs: [workspace]))
    let result = try JSONCoding.decoder.decode(JSONValue.self, from: Data(json.utf8))["result"]
    #expect(result == ["workspaceIDs": [.string(workspace.uuidString)]])
  }

  @Test func plansUseAbsoluteClientPathsAndConfigurationRejectsCredentialFlags() throws {
    let workspace = UUID()
    let options = ["--workspace", workspace.uuidString]
    let configure = try DeploymentCommand.Configure.parse(options + ["--json"])
    #expect(configure.workspace == workspace)
    for flag in ["--api-key", "--model-key", "--token"] {
      #expect(throws: (any Error).self) {
        _ = try DeploymentCommand.Configure.parse(options + [flag, "private-test-value"])
      }
    }
    let command = try DeploymentCommand.Plan.parse(
      options + ["--name", "example", "--stage", "./stage", "--report", "pack.json"])
    let root = FileManager.default.currentDirectoryPath
    #expect(command.params.stage == root + "/stage")
    #expect(command.params.report == root + "/pack.json")
    #expect(command.params.workspaceID == workspace && command.params.name == "example")
  }

  @Test func submissionIsBoundToTheReviewedDigestAndCleanupNeedsSeparateConsent() throws {
    let id = UUID()
    let digest = try pack("v2").stageSha256
    for args in [
      ["submit", id.uuidString], ["submit", id.uuidString, "--confirm-stage", "yes"],
      ["cleanup", id.uuidString], ["status", "latest"], ["reconcile", "latest"],
    ] {
      #expect(throws: (any Error).self) { _ = try AgentWorkspace.parseAsRoot(["deploy"] + args) }
    }
    let submit = try DeploymentCommand.Submit.parse([id.uuidString, "--confirm-stage", digest, "--json"])
    #expect(submit.params.id == id && submit.params.stageSha256 == digest)
    #expect(try DeploymentCommand.Cleanup.parse([id.uuidString, "--confirm"]).id == id)
    #expect(try DeploymentCommand.Status.parse([id.uuidString, "--json"]).id == id)
    #expect(try DeploymentCommand.Reconcile.parse([id.uuidString, "--json"]).id == id)
  }

  @Test func planOutputIncludesTheReviewAndOnlyOffersSubmitWithBindings() throws {
    let pending = try receipt(.planned)
    let output = try DeploymentOutput.receipt(pending, json: false)
    for field in [
      "approval", pending.workspaceID.uuidString, pending.name, pending.cost, pending.inspection.stageSha256,
      "--confirm-stage", "/hello#agent",
    ] + pending.files + pending.bindings {
      #expect(output.contains(field))
    }
    let missing = try receipt(.planned, configured: false)
    let blocked = try DeploymentOutput.receipt(missing, json: false)
    #expect(blocked.contains("configure --workspace \(missing.workspaceID)"))
    #expect(!blocked.contains("--confirm-stage"))
  }

  @Test(arguments: [
    DeploymentPhase.submitting, .uploading, .deploying, .verifying, .verified, .unconfirmed, .failed,
    .removing, .removed,
  ])
  func receiptPreservesTheExactOutcomeInBothFormats(phase: DeploymentPhase) throws {
    let result = try receipt(phase)
    let text = try DeploymentOutput.receipt(result, json: false)
    #expect(text.contains(result.id.uuidString) && text.contains(phase.rawValue))
    #expect(!text.contains("--confirm-stage"))
    if phase == .unconfirmed { #expect(text.contains("reconcile \(result.id)")) }
    let json = try DeploymentOutput.receipt(result, json: true)
    let value = try JSONCoding.decoder.decode(JSONValue.self, from: Data(json.utf8))
    #expect(value["ok"] == true)
    #expect(value["result"]?["phase"]?.stringValue == phase.rawValue)
    #expect(value["result"]?["id"]?.stringValue == result.id.uuidString)
    #expect(value["result"]?["cost"]?.stringValue == result.cost)
    #expect(value["result"]?["consoleURL"]?.stringValue == result.consoleURL?.absoluteString)
  }

  @Test func historyCanRecoverTheOriginalUUIDAndItsAvailableActions() throws {
    let pending = try receipt(.planned)
    let uncertain = try receipt(.unconfirmed)
    let history = DeploymentListing(receipts: [pending, uncertain])
    let text = try DeploymentOutput.history(history, json: false)
    #expect(text.contains(pending.id.uuidString) && text.contains(uncertain.id.uuidString))
    let json = try DeploymentOutput.history(history, json: true)
    let envelope = try JSONCoding.decoder.decode(JSONValue.self, from: Data(json.utf8))
    let rows = try #require(envelope["result"]?["receipts"]?.arrayValue)
    try #require(rows.count == 2)
    #expect(rows[0]["canSubmit"] == true && rows[0]["canReconcile"] == false)
    #expect(rows[1]["canSubmit"] == false && rows[1]["canReconcile"] == true)
    #expect(rows[1]["canCleanup"] == true)
  }

  private func receipt(_ phase: DeploymentPhase, configured: Bool = true) throws -> DeploymentReceipt {
    let pack = try pack("v2")
    return DeploymentReceipt(
      id: UUID(), workspaceID: UUID(), name: "hello-1234", phase: phase,
      inspection: DeploymentInspection(
        graphs: pack.graphs.keys.sorted(), fileCount: pack.files.count, treeSha256: pack.treeSha256,
        recipeSha256: pack.recipeSha256, stageSha256: pack.stageSha256),
      files: pack.files.map(\.path), configured: configured, updatedAt: Date(), message: "Fixture",
      deploymentID: phase == .planned ? nil : UUID(), revisionID: phase == .verified ? UUID() : nil,
      assistantID: phase == .verified ? UUID() : nil)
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
