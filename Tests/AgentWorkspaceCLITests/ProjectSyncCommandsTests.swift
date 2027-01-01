import ArgumentParser
import Foundation
import Testing
import WorkspaceProtocol

@testable import AgentWorkspaceCLI

struct ProjectSyncCommandsTests {
  @Test func reviewRequiresTheExactOfferAndSeparatePreviewPermission() throws {
    let id = UUID()
    let grant = UUID()
    let tree = String(repeating: "a", count: 64)
    let base = ["project-sync", "start", "--project", "/tmp/sample", "--reviewed-tree", tree]
    let offer = [
      "--grant-id", grant.uuidString, "--consent-project-id", id.uuidString, "--max-submissions", "2",
    ]
    let start = try #require(
      AgentWorkspace.parseAsRoot(base + offer + ["--preview"]) as? ProjectSyncCommand.Start)
    #expect(start.grantID == grant && start.reviewedTree == tree && start.maxSubmissions == 2)
    #expect(throws: (any Error).self) { try AgentWorkspace.parseAsRoot(base + offer) }
    #expect(throws: (any Error).self) {
      try AgentWorkspace.parseAsRoot(base + ["--preview", "--grant-id", grant.uuidString])
    }
    #expect(throws: (any Error).self) {
      try AgentWorkspace.parseAsRoot(base + offer.dropLast() + ["3", "--preview"])
    }
    let inspect = try #require(
      AgentWorkspace.parseAsRoot([
        "project-sync", "inspect", "--project", "/tmp/a", "--saved-id", id.uuidString,
      ]) as? ProjectSyncCommand.Inspect)
    #expect(inspect.savedID == id)
    #expect(try AgentWorkspace.parseAsRoot(["project-sync", "library"]) is ProjectSyncCommand.Library)
    #expect(try AgentWorkspace.parseAsRoot(["project-sync", "usage"]) is ProjectSyncCommand.Usage)
    #expect(
      try AgentWorkspace.parseAsRoot(["project-sync", "disable-previews", id.uuidString])
        is ProjectSyncCommand.DisablePreviews)
  }
  @Test func transferPinsTheReviewedHeadAndRequiresAFolderOnlyForClaim() throws {
    let id = UUID()
    let base = ["project-sync", "handoff", id.uuidString]
    let args = ["--generation", "6", "--tree", String(repeating: "a", count: 64), "--json"]
    let claim = base + ["claim"] + args
    let folder = ["--project", "/work/agent"]
    let parsed = try #require(AgentWorkspace.parseAsRoot(claim + folder) as? ProjectSyncCommand.Handoff)
    #expect(parsed.params.id == id && parsed.params.generation == 6 && parsed.global.json)
    #expect(parsed.params.project == "/work/agent" && parsed.params.action == .claim)
    #expect(throws: (any Error).self) { try AgentWorkspace.parseAsRoot(claim) }
    #expect(throws: (any Error).self) { try AgentWorkspace.parseAsRoot(base + ["release"] + args + folder) }
    #expect(throws: (any Error).self) { try AgentWorkspace.parseAsRoot(base + ["take"] + args) }
  }
  @Test func automaticPreviewsAreOptionalAndCommandsHaveNoCredentialParameters() throws {
    let args = ["project-sync", "start", "--project", "my-project"]
    let backup = try #require(AgentWorkspace.parseAsRoot(args) as? ProjectSyncCommand.Start)
    #expect(!backup.preview)
    let preview = try #require(
      AgentWorkspace.parseAsRoot(args + ["--preview", "--json"]) as? ProjectSyncCommand.Start)
    #expect(preview.preview && preview.global.json)
    #expect(throws: (any Error).self) { try AgentWorkspace.parseAsRoot(args + ["--token", "unused"]) }
    #expect(throws: (any Error).self) {
      try AgentWorkspace.parseAsRoot(["project-sync", "start", "--project", " "])
    }
    #expect(throws: (any Error).self) { try AgentWorkspace.parseAsRoot(["project-sync", "stop", "missing"]) }
    let id = UUID()
    let stop = try #require(
      AgentWorkspace.parseAsRoot(["project-sync", "stop", id.uuidString]) as? ProjectSyncCommand.Stop)
    #expect(stop.id == id)
    #expect(try AgentWorkspace.parseAsRoot(["project-sync", "status"]) is ProjectSyncCommand.Status)
  }

  @Test func usagePrintsOnlyTheLimitsTheAccountHas() throws {
    let usage = try #require(
      AgentWorkspace.parseAsRoot(["project-sync", "usage"]) as? ProjectSyncCommand.Usage)
    let previews = "Previews  2 queued · 1 active · 0 awaiting removal"
    for (projects, bytes, lines) in [
      (32, 8192, ["Projects  12/32", "Storage   4096/8192 bytes"]),
      (nil, 8192, ["Projects  12", "Storage   4096/8192 bytes"]),
      (32, nil, ["Projects  12/32", "Storage   4096 bytes"]),
      (0, 0, ["Projects  12/0", "Storage   4096/0 bytes"]),
      (nil, nil, ["Projects  12", "Storage   4096 bytes"]),
    ] as [(Int?, Int?, [String])] {
      let output = usage.render(
        .init(
          projectCount: 12, projectLimit: projects, storedBytes: 4096, storageLimitBytes: bytes,
          queuedJobs: 2, inFlightJobs: 1, cleanupPending: 0))
      #expect(output == (lines + [previews]).joined(separator: "\n"))
    }
  }

  @Test func usageJSONLeavesOutTheLimitsTheAccountDoesNotHave() throws {
    func keys(_ projects: Int?, _ bytes: Int?) throws -> Set<String> {
      let output = try Format.jsonOk(
        ProjectUsageSummary(
          projectCount: 12, projectLimit: projects, storedBytes: 4096, storageLimitBytes: bytes,
          queuedJobs: 2, inFlightJobs: 1, cleanupPending: 0))
      let envelope = try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any]
      return Set(try #require(envelope?["result"] as? [String: Any]).keys)
    }
    let figures: Set = ["projectCount", "storedBytes", "queuedJobs", "inFlightJobs", "cleanupPending"]
    #expect(try keys(nil, nil) == figures)
    #expect(try keys(32, 8192) == figures.union(["projectLimit", "storageLimitBytes"]))
  }

  @Test func separatesSavedSourceFromPreviewFailures() {
    let result = ProjectSyncCommand.summary(
      .init(
        id: UUID(), project: "/project", preview: true,
        phase: .saved, generation: 3, treeSha256: "source", previewState: "failed",
        message: "Check the preview."))
    #expect(result.contains("saved"))
    #expect(result.contains("source"))
    #expect(result.contains("failed"))
  }

  @Test func backupListPagesByProjectUUIDAndDoesNotNeedAnOriginalMac() throws {
    let id = UUID()
    let args = ["project-sync", "backups"]
    let first = try #require(AgentWorkspace.parseAsRoot(args) as? ProjectSyncCommand.Backups)
    #expect(first.after == nil)
    let next = try #require(
      AgentWorkspace.parseAsRoot(args + ["--after", id.uuidString, "--json"]) as? ProjectSyncCommand.Backups)
    #expect(next.after == id && next.global.json)
    #expect(throws: (any Error).self) { try AgentWorkspace.parseAsRoot(args + ["--after", "123"]) }
    let revision = ProjectRevisionSummary(
      generation: 8, treeSha256: String(repeating: "a", count: 64), createdAt: "2026-12-01T00:00:00Z",
      fileCount: 12, byteCount: 1234, previewState: "failed")
    let text = first.render(.init(backups: [.init(id: id, latest: revision)], nextAfter: id))
    #expect(text.contains("saved") && text.contains("failed") && text.contains(revision.createdAt))
    #expect(text.contains("--after \(id.uuidString.lowercased())"))
  }

  @Test func historyUsesTheOriginalProjectUUIDAndAnExclusiveGenerationCursor() throws {
    let id = UUID()
    let args = ["project-sync", "history", id.uuidString]
    let first = try #require(AgentWorkspace.parseAsRoot(args) as? ProjectSyncCommand.History)
    #expect(first.id == id && first.before == nil)
    let next = try #require(
      AgentWorkspace.parseAsRoot(args + ["--before", "8", "--json"]) as? ProjectSyncCommand.History)
    #expect(next.id == id && next.before == 8 && next.global.json)
    #expect(throws: (any Error).self) { try AgentWorkspace.parseAsRoot(args + ["--before", "0"]) }
    #expect(throws: (any Error).self) { try AgentWorkspace.parseAsRoot(["project-sync", "history", "bad"]) }
    let revision = ProjectRevisionSummary(
      generation: 8, treeSha256: String(repeating: "a", count: 64), createdAt: "2026-12-01T00:00:00Z",
      fileCount: 12, byteCount: 1234, previewState: "failed")
    let page = ProjectHistoryPage(revisions: [revision], nextBefore: 8)
    let text = first.render(page)
    #expect(text.contains("saved") && text.contains("failed") && text.contains(revision.treeSha256))
    #expect(text.contains("--before 8"))
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(Format.jsonOk(page).utf8))
    #expect(try json["result"]?.decode(ProjectHistoryPage.self) == page)
  }

  @Test func restoreRequiresAPinnedSnapshotAndNewDestination() throws {
    let id = UUID()
    let digest = String(repeating: "4c", count: 32)
    let base = ["project-sync", "restore", id.uuidString]
    let args = base + ["--generation", "7", "--tree", digest, "--destination", "My copy"]
    let cmd = try #require(AgentWorkspace.parseAsRoot(args + ["--json"]) as? ProjectSyncCommand.Restore)
    #expect(cmd.global.json && cmd.params.id == id)
    #expect(cmd.params.generation == 7 && cmd.params.treeSha256 == digest)
    #expect(cmd.params.destination.hasPrefix("/") && cmd.params.destination.hasSuffix("/My copy"))
    for invalid in [
      base, args + ["--preview"], Array(args.dropLast(2)),
      base + ["--generation", "0", "--tree", digest, "--destination", "/copy"],
      base + ["--generation", "7", "--tree", "4c", "--destination", "/copy"],
      base + ["--generation", "7", "--tree", digest.uppercased(), "--destination", "/copy"],
      base + ["--generation", "7", "--tree", digest, "--destination", " "],
      base + ["--generation", "7", "--tree", digest, "--destination", "a\nb"],
    ] {
      #expect(throws: (any Error).self) { try AgentWorkspace.parseAsRoot(invalid) }
    }
  }
}
