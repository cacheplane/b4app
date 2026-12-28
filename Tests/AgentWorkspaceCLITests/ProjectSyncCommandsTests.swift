import ArgumentParser
import Foundation
import Testing
import WorkspaceProtocol

@testable import AgentWorkspaceCLI

struct ProjectSyncCommandsTests {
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
}
