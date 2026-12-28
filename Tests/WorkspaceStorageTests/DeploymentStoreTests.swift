import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceStorage

@Suite(.serialized) struct DeploymentStoreTests {
  private func plan(workspace: UUID = UUID(), name: String = "notes") -> DeploymentRecord {
    let inspection = DeploymentInspection(
      graphs: ["/release-notes#agent"], fileCount: 1, treeSha256: String(repeating: "1", count: 64),
      recipeSha256: String(repeating: "2", count: 64), stageSha256: String(repeating: "3", count: 64))
    return DeploymentRecord(
      receipt: DeploymentReceipt(
        id: UUID(), workspaceID: workspace, name: name, phase: .planned, inspection: inspection,
        files: ["package.json"], configured: true, updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
        message: "Private deployment review."),
      version: 0, path: .init(stage: "/private/stage", report: "/private/pack.json"),
      credentialVersion: UUID(), marker: UUID(), threadID: UUID())
  }

  private func advanced(_ previous: DeploymentRecord, to phase: DeploymentPhase) -> DeploymentRecord {
    var value = previous
    value.version += 1
    value.receipt.phase = phase
    value.receipt.updatedAt = previous.receipt.updatedAt.addingTimeInterval(1)
    return value
  }

  @Test func legacyReceiptsKeepTheirOriginalRunAndFreezeRecoveredEvidence() throws {
    let old = plan()
    var started = advanced(old, to: .verifying)
    started.verificationStarted = true
    let bytes = try JSONCoding.encoder.encode(started)
    let restored = try JSONCoding.decoder.decode(DeploymentRecord.self, from: bytes)
    let route = "/release-notes#agent"
    #expect(restored.receipt.profile == .releaseNotes)
    #expect(restored.hasStarted(route))
    #expect(restored.witness(for: route)?.threadID == old.threadID)
    #expect(!restored.hasStarted("/hello#agent") && restored.witness(for: "/hello#agent") == nil)
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    try #require(try db.saveDeployment(old, replacing: nil))
    try #require(try db.saveDeployment(restored, replacing: 0))
    var changed = advanced(restored, to: .verified)
    changed.receipt.graphs = [.init(route: route, graphID: "different", probe: nil)]
    #expect(try !db.saveDeployment(changed, replacing: 1))
    var rollback = advanced(restored, to: .unconfirmed)
    rollback.verificationStarted = false
    #expect(try !db.saveDeployment(rollback, replacing: 1))
  }

  @Test func duplicateAndChangedPayloadCannotReplaceAReview() throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let review = plan()
    let attempt = advanced(review, to: .submitting)
    #expect(try !db.saveDeployment(attempt, replacing: nil))
    #expect(try !db.saveDeployment(attempt, replacing: 0))
    #expect(try db.saveDeployment(review, replacing: nil))
    #expect(try !db.saveDeployment(review, replacing: nil))
    let changedPath = DeploymentRecord(
      receipt: attempt.receipt, version: 1, path: .init(stage: "/other", report: review.path.report),
      credentialVersion: review.credentialVersion, marker: review.marker, threadID: review.threadID)
    let changedCredentials = DeploymentRecord(
      receipt: attempt.receipt, version: 1, path: review.path, credentialVersion: UUID(),
      marker: review.marker, threadID: review.threadID)
    #expect(try !db.saveDeployment(changedPath, replacing: 0))
    #expect(try !db.saveDeployment(changedCredentials, replacing: 0))
    let skipped = advanced(attempt, to: .uploading)
    #expect(try !db.saveDeployment(skipped, replacing: 0))
    #expect(try db.deployment(id: review.receipt.id) == review)
    #expect(try db.saveDeployment(attempt, replacing: 0))
    #expect(try !db.saveDeployment(advanced(review, to: .failed), replacing: 0))
    #expect(try db.deployment(id: review.receipt.id) == attempt)
  }

  @Test func simultaneousSubmissionsClaimOneDestinationUntilReleased() async throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let first = plan()
    let second = plan(workspace: first.receipt.workspaceID, name: "Notes")
    let elsewhere = plan()
    for review in [first, second, elsewhere] {
      try #require(try db.saveDeployment(review, replacing: nil))
    }
    let one = advanced(first, to: .submitting)
    let two = advanced(second, to: .submitting)
    async let saveOne = db.saveDeployment(one, replacing: 0)
    async let saveTwo = db.saveDeployment(two, replacing: 0)
    let (a, b) = try await (saveOne, saveTwo)
    try #require(a != b)
    let (winner, contender) = a ? (one, two) : (two, one)
    #expect(try db.deployment(id: contender.receipt.id)?.version == 0)
    #expect(try db.saveDeployment(advanced(elsewhere, to: .submitting), replacing: 0))
    let unknown = advanced(winner, to: .unconfirmed)
    #expect(try db.saveDeployment(unknown, replacing: 1))
    #expect(try !db.saveDeployment(contender, replacing: 0))
    #expect(try db.saveDeployment(advanced(unknown, to: .failed), replacing: 2))
    #expect(try db.saveDeployment(contender, replacing: 0))
  }

  @Test func restartRetainsAttemptsAndCredentialsOnlyInTheirOwnAccount() throws {
    let db = try WorkspaceDatabase.temporary()
    let review = plan()
    let workspace = review.receipt.workspaceID
    try db.setDeploymentCredentials(workspaceID: workspace, version: UUID())
    try db.setDeploymentCredentials(workspaceID: workspace, version: review.credentialVersion)
    var attempt = advanced(review, to: .removing)
    attempt.checkedVacant = true
    attempt.verificationStarted = true
    attempt.cleanupStarted = true
    attempt.receipt.deploymentID = UUID()
    attempt.receipt.revisionID = UUID()
    attempt.receipt.assistantID = UUID()
    let other = plan()
    #expect(try db.saveDeployment(review, replacing: nil))
    #expect(try db.saveDeployment(attempt, replacing: 0))
    #expect(try db.saveDeployment(other, replacing: nil))
    try db.close()

    let newAccount = try WorkspaceDatabase.temporary()
    defer { try? newAccount.close() }
    #expect(try newAccount.deploymentCredentials(workspaceID: workspace) == nil)
    #expect(try newAccount.deployment(id: review.receipt.id) == nil)
    #expect(try newAccount.deployments().isEmpty)
    #expect(try newAccount.saveDeployment(review, replacing: nil))

    let reopened = try WorkspaceDatabase(endpoint: db.endpoint, binDir: db.endpoint.binDir!)
    defer { try? reopened.close() }
    #expect(try reopened.deploymentCredentials(workspaceID: workspace) == review.credentialVersion)
    #expect(try reopened.deployments() == [attempt, other])
    #expect(try !reopened.saveDeployment(review, replacing: nil))
    #expect(try reopened.changes(after: 0).isEmpty)
  }

  @Test func migrationFromEighteenLeavesARestorableSnapshot() throws {
    let endpoint = try AgentProtocolResourceFixture.endpoint()
    let raw = try PostgresConnection(
      lib: LibPQ.load(binDir: endpoint.binDir!),
      connectionString:
        "host=\(endpoint.socketDir) port=\(endpoint.port) user=\(NSUserName()) dbname=\(endpoint.database)")
    try Migrator.ensureLedger(raw, table: Migrator.table)
    for file in try Migrator.files().prefix(18) {
      try raw.execute(file.sql)
      try raw.execute(
        #"INSERT INTO "schemaMigrations" ("name","appliedAt") VALUES ($1,'fixture')"#, [file.name])
    }
    try raw.execute(#"INSERT INTO "devices" ("id","name","createdAt") VALUES ('mac','Mac','then')"#)
    let root = try AgentProtocolResourceFixture.physicalTemporaryDirectory() + UUID().uuidString
    defer { try? FileManager.default.removeItem(atPath: root) }
    let upgraded = try WorkspaceDatabase(endpoint: endpoint, binDir: endpoint.binDir!, backupDirectory: root)
    defer { try? upgraded.close() }
    #expect(try upgraded.deployments().isEmpty)
    #expect(try upgraded.rowCount(table: "devices") == 1)
    let backups = try FileManager.default.contentsOfDirectory(atPath: root).filter { $0.hasSuffix(".jsonl") }
    try #require(backups.count == 1)
    let target = try WorkspaceDatabase.temporary()
    defer { try? target.close() }
    try target.restore(from: root + "/" + backups[0])
    #expect(try target.rowCount(table: "devices") == 1)
    #expect(try target.deployments().isEmpty)
  }

  @Test func restorePreservesOnlyTheLocalReceiptAndItsCredentialVersion() throws {
    let source = try WorkspaceDatabase.temporary()
    defer { try? source.close() }
    let review = plan()
    let workspace = review.receipt.workspaceID
    try source.setDeploymentCredentials(workspaceID: workspace, version: review.credentialVersion)
    #expect(try source.saveDeployment(review, replacing: nil))
    #expect(try source.saveDeployment(advanced(review, to: .submitting), replacing: 0))
    _ = try source.insertConnection(
      Connection(id: "fixture", kind: .codex, label: "Test", target: "/bin/test"))
    let path = try AgentProtocolResourceFixture.physicalTemporaryDirectory() + "\(UUID()).jsonl"
    defer { try? FileManager.default.removeItem(atPath: path) }
    try source.export(to: path)
    let text = try String(contentsOfFile: path, encoding: .utf8).lowercased()
    for value in [
      review.credentialVersion.uuidString, review.receipt.id.uuidString, workspace.uuidString,
      try #require(review.marker).uuidString, review.threadID.uuidString, review.path.stage,
      review.path.report,
    ] {
      #expect(!text.contains(value.lowercased()))
    }
    let target = try WorkspaceDatabase.temporary()
    defer { try? target.close() }
    try target.restore(from: path)
    #expect(try target.deployments().isEmpty)
    #expect(try target.deploymentCredentials(workspaceID: workspace) == nil)

    let destination = try WorkspaceDatabase.temporary()
    defer { try? destination.close() }
    // Two accounts can review the same destination. A restore must not transfer a review,
    // orphan a live server, or roll back the credential binding of an ongoing operation.
    let local = plan(workspace: workspace, name: review.receipt.name)
    try destination.setDeploymentCredentials(workspaceID: workspace, version: local.credentialVersion)
    try #require(try destination.saveDeployment(local, replacing: nil))
    var attempt = advanced(local, to: .deploying)
    attempt.receipt.deploymentID = UUID()
    attempt.receipt.revisionID = UUID()
    try #require(try destination.saveDeployment(attempt, replacing: local.version))
    _ = try destination.write { c in
      try c.execute("ALTER TABLE connections ADD CONSTRAINT reject_fixture CHECK (id <> 'fixture')")
    }
    #expect(throws: WorkspaceError.self) { try destination.restore(from: path, replace: true) }
    #expect(try destination.deployments() == [attempt])
    #expect(try destination.deploymentCredentials(workspaceID: workspace) == local.credentialVersion)
    _ = try destination.write { c in
      try c.execute("ALTER TABLE connections DROP CONSTRAINT reject_fixture")
    }
    try destination.restore(from: path)
    #expect(try destination.deployments() == [attempt])
    #expect(try destination.deploymentCredentials(workspaceID: workspace) == local.credentialVersion)
    #expect(throws: WorkspaceError.self) { try destination.restore(from: path) }
    try destination.restore(from: path, replace: true)
    #expect(try destination.deployments() == [attempt])
    #expect(try destination.deploymentCredentials(workspaceID: workspace) == local.credentialVersion)
    let recovered = advanced(attempt, to: .verifying)
    #expect(try destination.saveDeployment(recovered, replacing: attempt.version))
    #expect(try destination.deployment(id: local.receipt.id) == recovered)
    #expect(try destination.connection(id: "fixture") != nil)
  }
}
