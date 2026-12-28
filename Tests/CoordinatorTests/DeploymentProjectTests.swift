import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

struct DeploymentProjectTests {
  private struct Fixture: Sendable {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: "Pack \(UUID().uuidString)")
    var source: URL { root.appending(path: "Project") }
    var output: URL { root.appending(path: "Output") }
    var params: DeploymentPack.Params { .init(project: source.path, output: output.path) }
    var fixture: URL {
      URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/deployments/hello-v2")
    }

    init() throws {
      try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    }

    func clean() { try? FileManager.default.removeItem(at: root) }

    func copy(_ destination: URL) throws -> Data {
      try FileManager.default.copyItem(at: fixture.appending(path: "stage"), to: destination)
      return try Data(contentsOf: fixture.appending(path: "report.json"))
    }
  }

  @Test func publishesACompletePairThatCanBeReviewedWithoutCredentials() async throws {
    let f = try Fixture()
    defer { f.clean() }
    let request = try DeploymentProject(f.params)
    let packed = try await request.publish(
      build: { project, stage in
        #expect(project.path == DeploymentPack.localPath(f.source.path))
        #expect(!FileManager.default.fileExists(atPath: f.output.path))
        return try f.copy(stage)
      }, authorize: {})
    #expect(packed.profile == .hello)
    #expect(packed.graphs == [DeploymentGraph(route: "/hello#agent", graphID: "hello", probe: .hello)])
    #expect(packed.files.count == 12)
    #expect(packed.stage == DeploymentPack.localPath(f.output.appending(path: "stage").path))
    #expect(packed.report == DeploymentPack.localPath(f.output.appending(path: "report.json").path))
    let reviewed = try await DeploymentPlan.inspect(
      .init(
        stage: f.output.appending(path: "stage").path, report: f.output.appending(path: "report.json").path))
    #expect(reviewed == packed.inspection)
    #expect(throws: WorkspaceError.self) { try DeploymentProject(f.params) }
  }

  @Test func aMultiAgentReviewExposesTheSameProbeEligibilityAsTheArchive() async throws {
    let f = try Fixture()
    defer { f.clean() }
    let result = try await DeploymentProject(f.params).publish(
      build: { _, stage in try DeploymentArchiveTests.project(at: stage, customOnly: false) }, authorize: {})
    #expect(result.profile == .project)
    let reviewed = try await DeploymentPackage.load(.init(stage: result.stage, report: result.report))
    #expect(result.graphs == reviewed.graphs)
    #expect(result.graphs.map(\.route) == result.inspection.graphs)
    #expect(result.graphs.compactMap(\.probe) == [.hello, .releaseNotes])
  }

  @Test func aPackageWithAnUnsupportedPolicyStillExportsAndInspects() async throws {
    let f = try Fixture()
    defer { f.clean() }
    let fixture = DeploymentPlanTests.Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.prepare("v2")
    let result = try await DeploymentProject(f.params).publish(
      build: { _, stage in
        try FileManager.default.copyItem(at: fixture.stage, to: stage)
        return try Data(contentsOf: fixture.report)
      }, authorize: {})
    #expect(result.profile == nil && result.graphs.isEmpty)
    #expect(!result.files.isEmpty)
    #expect(result.inspection.verification == "unverified")
    await #expect(throws: WorkspaceError.self) {
      try await DeploymentPackage.load(.init(stage: result.stage, report: result.report))
    }
  }

  @Test func blocksLinkedAndNestedTargetsAndSwappedProjects() async throws {
    let f = try Fixture()
    defer { f.clean() }
    let link = f.root.appending(path: "alias")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.source)
    for folder in [f.source, link] {
      #expect(throws: WorkspaceError.self) {
        try DeploymentProject(.init(project: f.source.path, output: folder.appending(path: "out").path))
      }
    }
    #expect(throws: WorkspaceError.self) {
      try DeploymentProject(.init(project: link.path, output: f.output.path))
    }
    let selection = try DeploymentProject(f.params)
    try FileManager.default.moveItem(at: f.source, to: f.root.appending(path: "old"))
    try FileManager.default.createDirectory(at: f.source, withIntermediateDirectories: false)
    let error = await #expect(throws: WorkspaceError.self) {
      try await selection.publish(
        build: { _, _ in
          Issue.record("Ran the substituted project"); return Data()
        }, authorize: {})
    }
    #expect(error?.code == .identityChanged)
  }

  private enum Fault: CaseIterable, Sendable { case extra, tamper, collision, closed }

  @Test(arguments: Fault.allCases)
  private func invalidOutputNeverOverwritesOrLeavesAPartialPackage(_ fault: Fault) async throws {
    let f = try Fixture()
    defer { f.clean() }
    let gate = ScopeGate()
    await #expect(throws: (any Error).self) {
      try await DeploymentProject(f.params).publish(
        build: { _, stage in
          let report = try f.copy(stage)
          switch fault {
          case .extra: try Data().write(to: stage.deletingLastPathComponent().appending(path: ".env"))
          case .tamper: try Data().write(to: stage.appending(path: "package.json"))
          case .collision: try Data("mine".utf8).write(to: f.output)
          case .closed: gate.close()
          }
          return report
        },
        authorize: {
          if gate.isClosing { throw WorkspaceError(.signedOut, "Closed.") }
        })
    }
    if fault == .collision { #expect(try Data(contentsOf: f.output) == Data("mine".utf8)) }
    let files = try FileManager.default.contentsOfDirectory(atPath: f.root.path)
    #expect(files.sorted() == (fault == .collision ? ["Output", "Project"] : ["Project"]))
  }

  @Test func shutdownDuringAPackDiscardsTheFinishedStage() async throws {
    let f = try Fixture()
    defer { f.clean() }
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let ready = AsyncStream<Void>.makeStream()
    let resume = AsyncStream<Void>.makeStream()
    let service = DeploymentService(
      database: db, secrets: MemorySecretStore(), gate: ScopeGate(), account: "fixture",
      approve: { _ in true },
      buildProject: { _, stage in
        let report = try f.copy(stage)
        ready.continuation.yield()
        for await _ in resume.stream { break }
        return report
      })
    let work = Task {
      defer { ready.continuation.finish() }
      return try await service.pack(f.params)
    }
    for await _ in ready.stream { break }
    await service.shutdown()
    resume.continuation.finish()
    let error = await #expect(throws: WorkspaceError.self) { try await work.value }
    #expect(error?.code == .signedOut)
    #expect(!FileManager.default.fileExists(atPath: f.output.path))
  }

  @Test func canceledApprovalNeverStartsTheCLI() async throws {
    let f = try Fixture()
    defer { f.clean() }
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let service = DeploymentService(
      database: db, secrets: MemorySecretStore(), gate: ScopeGate(), account: "test",
      approve: { reason in
        #expect(reason.contains(f.source.path) && reason.contains(f.output.path))
        return false
      }, environment: ["B4APP_NODE_PATH": "/nonexistent"])
    let error = await #expect(throws: WorkspaceError.self) { try await service.pack(f.params) }
    #expect(error?.code == .authRequired)
    #expect(try db.deployments().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: f.output.path))
  }
}

/// Explicit, credential-free acceptance run against the selected project's
/// real, installed CLI. No provider credentials or network client are needed.
struct DeploymentPackAcceptanceTests {
  private static let env = ProcessInfo.processInfo.environment
  private static let enabled =
    env["B4APP_TRUSTED_PACK"] == "local-only"
    && env["CI"] == nil && env["GITHUB_ACTIONS"] == nil

  @Test(.enabled(if: Self.enabled))
  func packageAndReadBack() async throws {
    let project = try #require(Self.env["B4APP_PACK_PROJECT"])
    let output = try #require(Self.env["B4APP_PACK_OUTPUT"])
    let digest = try #require(Self.env["B4APP_PACK_DIGEST"])
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let service = DeploymentService(
      database: db, secrets: MemorySecretStore(), gate: ScopeGate(), account: "local-acceptance",
      approve: { $0.contains(project) && $0.contains(output) }, environment: Self.env)
    let result = try await service.pack(.init(project: project, output: output))
    #expect(result.inspection.stageSha256 == digest)
    #expect(result.inspection.verification == "unverified")
    let inspection = try await DeploymentPlan.inspect(.init(stage: result.stage, report: result.report))
    #expect(result.inspection == inspection)
    #expect(result.profile?.rawValue == Self.env["B4APP_PACK_PROFILE"])
    if result.profile != nil {
      let plan = try await service.plan(
        .init(stage: result.stage, report: result.report, workspaceID: UUID(), name: "local"), id: UUID())
      #expect(plan.profile == result.profile && plan.inspection == inspection && !plan.canSubmit)
    }
    await service.shutdown()
  }
}
