#if os(macOS)
  import Foundation
  import Testing
  import WorkspaceProtocol
  @testable import WorkspaceUI

  @MainActor @Suite struct ProjectSyncViewTests {
    private let folder = URL(filePath: "/work/agent")
    private let id = UUID()

    private func connected(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
      let model = WorkspaceModel(transportProvider: { transport }, accountSource: .coordinator)
      model.connect()
      let link = await model.settledLink()
      try #require(link == .ready)
      return model
    }

    private func receipt(_ phase: ProjectSyncPhase, preview: Bool = false) -> ProjectSyncReceipt {
      .init(
        id: id, project: folder.path, preview: preview, phase: phase, generation: 3,
        treeSha256: nil, previewState: preview ? "failed" : nil, message: "Fixture")
    }

    @Test func previewChoiceIsScopedToTheSelectedFolder() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      await session.start()
      #expect(transport.recorded(.projectSyncStart).isEmpty)
      session.choose(URL(filePath: "/work/another"))
      session.preview = true
      session.choose(folder)
      #expect(!session.preview)
      let first = receipt(.watching)
      transport.script(.projectSyncStart, [.result(try JSONValue(encoding: first))])
      await session.start()
      let command = try #require(transport.recorded(.projectSyncStart).first)
      #expect(command.params["project"]?.stringValue == folder.path)
      #expect(command.params["preview"] == false && command.operationId != nil)
      #expect(session.folder == nil && session.projects == [first])
      #expect(ProjectSyncSummary.state(first).contains("Backup only"))
      await model.disconnect()
    }

    @Test func savedSourceAndFailedPreviewAreDistinctAndPauseUsesTheExactID() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      session.choose(folder)
      session.preview = true
      let first = receipt(.watching, preview: true)
      transport.script(.projectSyncStart, [.result(try JSONValue(encoding: first))])
      await session.start()
      #expect(transport.recorded(.projectSyncStart).first?.params["preview"] == true)
      let saved = receipt(.saved, preview: true)
      let history = ProjectSyncListing(projects: [saved])
      transport.script(.projectSyncStatus, [.result(try JSONValue(encoding: history))])
      await session.refresh()
      #expect(transport.recorded(.projectSyncStatus).first?.operationId == nil)
      #expect(session.projects == [saved])
      let summary = ProjectSyncSummary.state(saved)
      #expect(summary.contains("Saved") && summary.contains("Generation 3") && summary.contains("failed"))
      let waiting = receipt(.stopping, preview: true)
      transport.script(.projectSyncStop, [.result(try JSONValue(encoding: waiting))])
      await session.stop(saved)
      await session.stop(waiting)
      let calls = transport.recorded(.projectSyncStop)
      #expect(calls.count == 1 && calls.first?.operationId != nil)
      #expect(calls.first?.params["id"]?.stringValue.flatMap(UUID.init(uuidString:)) == id)
      #expect(session.projects == [waiting])
      #expect(ProjectSyncSummary.state(waiting).contains("Waiting for Hub"))
      await model.disconnect()
    }

    @Test func failuresHideDetailsAndDoNotAcceptAnUnexpectedPreviewGrant() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      session.choose(folder)
      transport.script(
        .projectSyncStart,
        [
          .failure(WorkspaceError(.authRequired, "sensitive context")),
          .result(try JSONValue(encoding: receipt(.watching, preview: true))),
        ])
      await session.start()
      #expect(session.failure?.contains("sensitive") == false)
      #expect(session.projects.isEmpty && model.lastError == nil)
      await session.start()
      #expect(session.failure != nil && session.projects.isEmpty)
      await model.disconnect()
    }

    @Test func accountSwitchDropsThePreviousFolderAndAnyLateRead() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      let listing = ProjectSyncListing(projects: [receipt(.saved)])
      let value = try JSONValue(encoding: listing)
      transport.script(.projectSyncStatus, [.result(value), .hold])
      await session.refresh()
      #expect(session.projects.count == 1)
      let task = Task { await session.refresh() }
      try await waitUntil("project sync read") { transport.heldCount(.projectSyncStatus) == 1 }
      model.forgetWorkspace()
      transport.release(.projectSyncStatus, with: .result(value))
      await task.value
      session.choose(folder)
      #expect(session.projects.isEmpty && session.folder == nil && !session.canStart)
      await model.disconnect()
    }

    @Test func aClosedSheetDiscardsAnInFlightReceiptAndWillNotResubmit() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      session.choose(folder)
      transport.script(.projectSyncStart, [.hold])
      let task = Task { await session.start() }
      try await waitUntil("sync approval") { transport.heldCount(.projectSyncStart) == 1 }
      await session.start()
      session.close()
      transport.release(.projectSyncStart, with: .result(try JSONValue(encoding: receipt(.watching))))
      await task.value
      #expect(session.projects.isEmpty && session.folder == nil && !session.canStart)
      #expect(transport.recorded(.projectSyncStart).count == 1)
      await model.disconnect()
    }
  }
#endif
