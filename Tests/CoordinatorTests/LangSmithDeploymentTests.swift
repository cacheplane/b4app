import CryptoKit
import Foundation
import Testing
import WorkspaceProtocol

@testable import Coordinator

struct LangSmithDeploymentTests {
  typealias Deployment = LangSmithDeployment

  private let revision = Deployment.Revision(deploymentId: UUID(), revisionId: UUID())
  private let assistant = UUID()
  private let marker = UUID()
  private let start = Date(timeIntervalSince1970: 1_800_000_000)

  private func fixture(_ name: String) throws -> Data {
    let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: tests.appending(path: "Fixtures/deployments/\(name).json"))
  }

  private func prepared(_ version: String = "v1") throws -> Deployment {
    try Deployment(
      pack: LangSmithPack(json: fixture("qualification-\(version)")),
      accountInstance: UUID(), workspaceId: UUID(), operationId: UUID(), marker: marker)
  }

  private var smoke: Deployment.Smoke {
    Deployment.Smoke(
      discovered: [assistant], invoked: assistant, marker: marker, authenticated: true,
      toolObserved: true, replyVerified: true, denied: Set(Deployment.AccessProbe.allCases))
  }

  @Test func matchesBothFrameworkDigests() throws {
    let report = try LangSmithPack(json: fixture("qualification-v1"))
    #expect(Deployment.digest(report.files) == report.stageSha256)
    let vector = try JSONCoding.decoder.decode(JSONValue.self, from: fixture("tree-v1"))
    let entries = try #require(vector["files"]?.arrayValue)
    let files = try entries.map { entry in
      let tuple = try #require(entry.arrayValue)
      let path = try #require(tuple.first?.stringValue)
      let content = try #require(tuple[1].stringValue)
      let hash = SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
      return LangSmithPack.File(
        path: path, sha256: hash, size: content.utf8.count, executable: tuple[2] == 1)
    }
    #expect(Deployment.digest(files.reversed()) == vector["treeSha256"]?.stringValue)
  }

  @Test func refusesAnInventoryThatDoesNotMatchItsDigest() throws {
    let value = try JSONCoding.decoder.decode(JSONValue.self, from: fixture("qualification-v1"))
    var report = try #require(value.objectValue)
    report["stageSha256"] = report["treeSha256"]
    let pack = try LangSmithPack(json: JSONCoding.encoder.encode(JSONValue.object(report)))
    #expect(throws: LangSmithPack.Invalid.report) {
      try Deployment(
        pack: pack, accountInstance: UUID(), workspaceId: UUID(), operationId: UUID(),
        marker: marker)
    }
  }

  @Test(arguments: ["v1", "v2"])
  func lostReplyCanOnlyResumeByLookup(version: String) throws {
    var deployment = try prepared(version)
    let attempt = deployment.attempt
    let began = deployment.begin()
    #expect(began && deployment.status == .submitting)
    #expect(deployment.nextRead == .lookup)
    deployment.observe(.interrupted, for: attempt, at: start)
    #expect(deployment.status == .unconfirmed)
    #expect(deployment.nextRead == .lookup)
    let resubmitted = deployment.begin()
    #expect(!resubmitted)
    deployment.observe(.correlated(revision), for: attempt, at: start + 1)
    #expect(deployment.nextRead == .inspect(revision))
    #expect(deployment.status == .deploying)
    deployment.observe(.serving(revision), for: attempt, at: start + 2)
    #expect(deployment.nextRead == .verify(revision))
    #expect(deployment.status == .verifying)
    deployment.observe(.correlated(revision), for: attempt, at: start + 3)
    var wrongRoute = deployment
    wrongRoute.observe(.smoke(revision, ["hello": smoke]), for: attempt, at: start + 4)
    #expect(wrongRoute.status == .failed)
    deployment.observe(.smoke(revision, ["/hello#agent": smoke]), for: attempt, at: start + 4)
    #expect(deployment.status == .verified)
    #expect(deployment.assistants == ["/hello#agent": assistant])
    #expect(deployment.observedAt == start + 4)
    #expect(deployment.nextRead == nil)
    deployment.observe(.interrupted, for: attempt, at: start + 5)
    #expect(deployment.status == .verified)
  }

  @Test func ignoresStaleOrUnrelatedCallbacks() throws {
    var deployment = try prepared()
    let attempt = deployment.attempt
    _ = deployment.begin()
    deployment.observe(.interrupted, for: attempt, at: start)
    deployment.observe(.correlated(revision), for: attempt, at: start - 1)
    for field in [\Deployment.Attempt.operationId, \.accountInstance, \.workspaceId] {
      var other = attempt
      other[keyPath: field] = UUID()
      deployment.observe(.correlated(revision), for: other, at: start + 1)
    }
    var otherStage = attempt
    otherStage.stageSha256 = String(repeating: "a", count: 64)
    deployment.observe(.correlated(revision), for: otherStage, at: start + 2)
    #expect(deployment.status == .unconfirmed)
    #expect(deployment.revision == nil)
    #expect(deployment.observedAt == start)
  }

  @Test func latestOrWrongRevisionCannotEstablishOrReplaceTheReceipt() throws {
    var deployment = try prepared()
    let attempt = deployment.attempt
    _ = deployment.begin()
    deployment.observe(.serving(revision), for: attempt, at: start)
    #expect(deployment.status == .unconfirmed)
    #expect(deployment.revision == nil)
    deployment.observe(.correlated(revision), for: attempt, at: start + 1)
    let other = Deployment.Revision(deploymentId: revision.deploymentId, revisionId: UUID())
    deployment.observe(.serving(other), for: attempt, at: start + 2)
    #expect(deployment.status == .unconfirmed)
    deployment.observe(.correlated(other), for: attempt, at: start + 3)
    #expect(deployment.status == .unconfirmed)
    #expect(deployment.revision == revision)
    deployment.observe(.correlated(revision), for: attempt, at: start + 4)
    deployment.observe(.serving(revision), for: attempt, at: start + 5)
    deployment.observe(.smoke(other, ["/hello#agent": smoke]), for: attempt, at: start + 6)
    #expect(deployment.status == .unconfirmed)
    #expect(deployment.assistants.isEmpty)
  }

  @Test func rejectsIncompleteOrMismatchedEvidence() throws {
    var verifying = try prepared()
    let attempt = verifying.attempt
    _ = verifying.begin()
    verifying.observe(.correlated(revision), for: attempt, at: start)
    verifying.observe(.serving(revision), for: attempt, at: start + 1)
    var cases: [[String: Deployment.Smoke]] = [[:], ["/other#agent": smoke]]
    let mutations: [(inout Deployment.Smoke) -> Void] = [
      { $0.discovered = [] }, { $0.discovered.append(UUID()) },
      { $0.invoked = UUID() }, { $0.marker = UUID() }, { $0.authenticated = false },
      { $0.toolObserved = false }, { $0.replyVerified = false },
    ]
    for mutate in mutations {
      var evidence = smoke
      mutate(&evidence)
      cases.append(["/hello#agent": evidence])
    }
    for probe in Deployment.AccessProbe.allCases {
      var evidence = smoke
      evidence.denied.remove(probe)
      cases.append(["/hello#agent": evidence])
    }
    for evidence in cases {
      var deployment = verifying
      deployment.observe(.smoke(revision, evidence), for: attempt, at: start + 2)
      #expect(deployment.status == .failed)
      #expect(deployment.assistants.isEmpty)
      #expect(deployment.revision == revision)
    }
  }

  @Test func providerFailureCannotBeOverwrittenByLateSuccess() throws {
    var deployment = try prepared()
    let attempt = deployment.attempt
    _ = deployment.begin()
    deployment.observe(.rejected, for: attempt, at: start)
    deployment.observe(.correlated(revision), for: attempt, at: start + 1)
    #expect(deployment.status == .failed)
    #expect(deployment.observedAt == start)
    #expect(deployment.nextRead == nil)
  }

  @Test func distinctGraphsRequireDistinctAssistants() throws {
    let bytes = try fixture("qualification-v1")
    let pack = try LangSmithPack(json: bytes)
    var report = try #require(JSONCoding.decoder.decode(JSONValue.self, from: bytes).objectValue)
    var entries = try #require(report["files"]?.arrayValue)
    let path = ".b4/build/index.ts"
    let hash = String(repeating: "a", count: 64)
    let file = LangSmithPack.File(path: path, sha256: hash, size: 5, executable: false)
    entries.append(["path": .string(path), "sha256": .string(hash), "size": 5, "executable": false])
    entries.sort { ($0["path"]?.stringValue ?? "") < ($1["path"]?.stringValue ?? "") }
    report["files"] = .array(entries)
    report["stageSha256"] = .string(Deployment.digest(pack.files + [file]))
    report["graphs"] = [
      "/hello#agent": "./.b4/build/hello.ts:graph", "/#agent": "./.b4/build/index.ts:graph",
    ]
    let multi = try LangSmithPack(json: JSONCoding.encoder.encode(JSONValue.object(report)))
    var deployment = try Deployment(
      pack: multi, accountInstance: UUID(), workspaceId: UUID(), operationId: UUID(), marker: marker)
    let attempt = deployment.attempt
    _ = deployment.begin()
    deployment.observe(.correlated(revision), for: attempt, at: start)
    deployment.observe(.serving(revision), for: attempt, at: start + 1)
    var duplicate = deployment
    duplicate.observe(
      .smoke(revision, ["/hello#agent": smoke, "/#agent": smoke]), for: attempt, at: start + 2)
    #expect(duplicate.status == .failed)
    var root = smoke
    root.invoked = UUID()
    root.discovered = [root.invoked]
    deployment.observe(
      .smoke(revision, ["/hello#agent": smoke, "/#agent": root]), for: attempt, at: start + 2)
    #expect(deployment.status == .verified)
  }
}
