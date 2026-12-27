#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  @MainActor @Suite struct DeploymentReviewTests {
    private let folder = URL(filePath: "/private/stage")
    private let report = URL(filePath: "/private/report.json")
    private let summary = DeploymentInspection(
      graphs: ["/hello#agent", "/release-notes#agent"], fileCount: 11,
      treeSha256: "410bc287cc194b50f160898f8f541b311ab4e6d0aa7a402ba6845888ca9db946",
      recipeSha256: "3c48031b187179c18159f5d18a542b3d60eebac2bfd59db6e5a02cb9b83a945c",
      stageSha256: "9279f97e473cd34fecb0d44728f92f1c8bae62e7b471a6bcfd3da2fcc5fc35a5")

    private func connected(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
      let model = WorkspaceModel(transportProvider: { transport }, accountSource: .coordinator)
      model.connect()
      let link = await model.settledLink()
      try #require(link == .ready)
      return model
    }

    private let workspace = UUID()
    private let id = UUID()
    private let deployment = UUID()

    private func receipt(_ phase: DeploymentPhase, configured: Bool = true) -> DeploymentReceipt {
      DeploymentReceipt(
        id: id, workspaceID: workspace, name: "hello-1234", phase: phase,
        inspection: summary, files: ["package.json", "src/hello.ts"], configured: configured,
        updatedAt: Date(), message: "Fixture", deploymentID: phase == .planned ? nil : deployment,
        revisionID: phase == .verified ? UUID() : nil, assistantID: phase == .verified ? UUID() : nil)
    }

    private func setup(_ model: WorkspaceModel) -> DeploymentSession {
      let session = DeploymentSession(model: model)
      session.stage = folder
      session.report = report
      session.workspace = workspace.uuidString
      session.prefix = "hello"
      return session
    }

    @Test func planningCannotSubmitAndMissingBindingsRequireANewReview() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = setup(model)
      session.prefix = "invalid!"
      await session.plan()
      #expect(transport.recorded(.deploymentPrepare).isEmpty)
      session.prefix = "hello"
      transport.script(
        .deploymentPrepare, [.result(try JSONValue(encoding: receipt(.planned, configured: false)))])
      await session.plan()
      let call = try #require(transport.recorded(.deploymentPrepare).first)
      #expect(call.operationId != nil)
      #expect(call.params["stage"] == "/private/stage" && call.params["report"] == "/private/report.json")
      #expect(call.params["workspaceID"]?.stringValue == workspace.uuidString)
      #expect(session.selected?.canSubmit == false)
      await session.submit()
      #expect(transport.recorded(.deploymentSubmit).isEmpty)
      await model.disconnect()
    }

    @Test func aLostReplyPreservesTheReviewAndRequiresStatusBeforeAnotherAction() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = setup(model)
      transport.script(.deploymentPrepare, [.result(try JSONValue(encoding: receipt(.planned)))])
      await session.plan()
      transport.script(.deploymentSubmit, [.hold])
      let first = Task { await session.submit() }
      try await waitUntil("waiting for owner confirmation") { transport.heldCount(.deploymentSubmit) == 1 }
      await session.submit()
      let call = try #require(transport.recorded(.deploymentSubmit).first)
      #expect(call.operationId != nil && call.params["id"]?.stringValue == id.uuidString)
      #expect(call.params["stageSha256"]?.stringValue == summary.stageSha256)
      transport.release(
        .deploymentSubmit, with: .failure(WorkspaceError(.endpointUnavailable, "/private/key")))
      await first.value
      #expect(session.needsRefresh && session.selected?.id == id)
      #expect(session.failure?.contains("private") == false && model.lastError == nil)
      await session.submit()
      #expect(transport.recorded(.deploymentSubmit).count == 1)

      transport.script(.deploymentStatus, [.result(try JSONValue(encoding: receipt(.unconfirmed)))])
      await session.refresh()
      let status = try #require(transport.recorded(.deploymentStatus).first)
      #expect(status.operationId == nil && status.params["id"]?.stringValue == id.uuidString)
      #expect(!session.needsRefresh && session.selected?.phase == .unconfirmed)
      transport.script(.deploymentReconcile, [.result(try JSONValue(encoding: receipt(.verified)))])
      await session.reconcile()
      #expect(session.selected?.phase == .verified)
      #expect(transport.recorded(.deploymentReconcile).first?.operationId != nil)
      #expect(transport.recorded(.deploymentSubmit).count == 1)
      await model.disconnect()
    }

    @Test func aCanceledPromptAllowsFreshConsentButAChangedStageNeedsANewPlan() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = setup(model)
      transport.script(.deploymentPrepare, [.result(try JSONValue(encoding: receipt(.planned)))])
      await session.plan()
      transport.script(
        .deploymentSubmit,
        [
          .failure(.init(.authRequired, "private prompt contents")),
          .failure(.init(.identityChanged, "private path")),
        ])
      await session.submit()
      #expect(session.selected?.phase == .planned && session.canSubmit)
      #expect(session.failure?.contains("private") == false)
      await session.submit()
      #expect(!session.canSubmit)
      #expect(session.failure?.contains("private") == false)
      let calls = transport.recorded(.deploymentSubmit)
      try #require(calls.count == 2)
      #expect(calls[0].operationId != calls[1].operationId)
      transport.script(.deploymentStatus, [.result(try JSONValue(encoding: receipt(.planned)))])
      await session.refresh()
      await session.submit()
      #expect(transport.recorded(.deploymentSubmit).count == 2)
      await model.disconnect()
    }

    @Test func closingTheSheetDropsLateAcceptanceWithoutAttemptingCleanup() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = setup(model)
      transport.script(.deploymentPrepare, [.result(try JSONValue(encoding: receipt(.planned)))])
      await session.plan()
      transport.script(.deploymentSubmit, [.hold])
      let submit = Task { await session.submit() }
      try await waitUntil("pending submission") { transport.heldCount(.deploymentSubmit) == 1 }
      session.close()
      transport.release(.deploymentSubmit, with: .result(try JSONValue(encoding: receipt(.submitting))))
      await submit.value
      #expect(session.selected == nil && session.history.isEmpty)
      #expect(transport.recorded(.deploymentCleanup).isEmpty)
      #expect(transport.recorded(.deploymentSubmit).count == 1)
      await model.disconnect()
    }

    @Test func historyAndCleanupUseOnlyTheChosenReceipt() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = DeploymentSession(model: model)
      let history = DeploymentListing(receipts: [receipt(.failed)])
      transport.script(.deploymentList, [.result(try JSONValue(encoding: history))])
      await session.list()
      #expect(transport.recorded(.deploymentList).first?.operationId == nil)
      #expect(session.history.map(\.id) == [id])
      session.open(id)
      transport.script(.deploymentCleanup, [.result(try JSONValue(encoding: receipt(.removed)))])
      await session.cleanup()
      let call = try #require(transport.recorded(.deploymentCleanup).first)
      #expect(call.operationId != nil && call.params["id"]?.stringValue == id.uuidString)
      #expect(session.selected?.phase == .removed && session.history.first?.phase == .removed)
      await session.cleanup()
      #expect(transport.recorded(.deploymentCleanup).count == 1)
      await model.disconnect()
    }

    @Test func accountChangeDropsHistoryAndLateResultsAndRejectsStaleActions() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = setup(model)
      transport.script(.deploymentPrepare, [.result(try JSONValue(encoding: receipt(.planned)))])
      await session.plan()
      transport.script(.deploymentStatus, [.hold])
      let read = Task { await session.refresh() }
      try await waitUntil("waiting for receipt") { transport.heldCount(.deploymentStatus) == 1 }
      model.forgetWorkspace()
      transport.release(.deploymentStatus, with: .result(try JSONValue(encoding: receipt(.verified))))
      await read.value
      await session.submit()
      #expect(session.history.isEmpty && session.selected == nil && session.failure == nil)
      #expect(session.workspace.isEmpty && session.stage == nil)
      #expect(transport.recorded(.deploymentSubmit).isEmpty)
      await model.disconnect()
    }

    @Test func comparesOnlyThePickedPairWithoutAnAttachedProject() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let review = DeploymentReview()
      #expect(model.servers.isEmpty)
      #expect(!review.ready)
      review.select(.folder, folder)
      await review.inspect(using: model)
      #expect(transport.recorded(.deploymentInspect).isEmpty)
      review.select(.report, report)
      #expect(review.ready)
      transport.script(.deploymentInspect, [.result(try JSONValue(encoding: summary))])
      await review.inspect(using: model)
      let call = try #require(transport.recorded(.deploymentInspect).first)
      #expect(call.operationId == nil)
      #expect(call.params == ["stage": "/private/stage", "report": "/private/report.json"])
      #expect(review.result == summary)
      #expect(review.result?.verification == "unverified")
      #expect(review.failure == nil)
      review.select(.report, report)
      #expect(review.result == nil)
      review.reset()
      #expect(!review.ready)
      #expect(!review.has(.folder) && !review.has(.report))
      await model.disconnect()
    }

    @Test func aFailedReviewHidesPrivateErrorsAndAllowsARetry() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let review = DeploymentReview()
      review.select(.folder, folder)
      review.select(.report, report)
      let response = try JSONValue(encoding: summary)
      transport.script(
        .deploymentInspect,
        [
          .result(response), .failure(WorkspaceError(.protocolInvalid, "/private/secret")), .result(response),
        ])
      await review.inspect(using: model)
      #expect(review.result == summary)
      await review.inspect(using: model)
      #expect(review.result == nil)
      let message = try #require(review.failure)
      #expect(!message.contains("secret") && !message.contains("/private"))
      #expect(model.lastError == nil)
      #expect(review.ready)
      await review.inspect(using: model)
      #expect(review.failure == nil && review.result == summary)
      await model.disconnect()
    }

    @Test func dismissingDropsALateResult() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let review = DeploymentReview()
      review.select(.folder, folder)
      review.select(.report, report)
      transport.script(.deploymentInspect, [.hold])
      let read = Task { await review.inspect(using: model) }
      try await waitUntil("pending inspection") { transport.heldCount(.deploymentInspect) == 1 }
      review.reset()
      transport.release(.deploymentInspect, with: .result(try JSONValue(encoding: summary)))
      await read.value
      #expect(review.result == nil && review.failure == nil && !review.ready)
      await model.disconnect()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] != nil))
    func renderDeploymentReview() throws {
      let path = try #require(ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"])
      let directory = URL(filePath: path)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      for (scheme, suffix) in [(ColorScheme.light, "light"), (.dark, "dark")] {
        let view = DeploymentReviewSummary(summary: summary)
          .padding(LLA.Space.xl).frame(width: 560).background(LLA.Color.bg)
          .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width == 1120 && image.height > 200)
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: directory.appending(path: "deployment-review-\(suffix).png"))
      }
    }

    @Test func aLateReplyCannotFollowANewSelectionOrAnAccountSwitch() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let review = DeploymentReview()
      review.select(.folder, folder)
      review.select(.report, report)
      transport.script(.deploymentInspect, [.hold, .hold])
      let first = Task { await review.inspect(using: model) }
      try await waitUntil("first inspection") { transport.heldCount(.deploymentInspect) == 1 }
      #expect(!review.ready)
      review.select(.folder, URL(filePath: "/another"))
      let second = Task { await review.inspect(using: model) }
      try await waitUntil("second inspection") { transport.heldCount(.deploymentInspect) == 2 }
      let response = try JSONValue(encoding: summary)
      transport.release(.deploymentInspect, with: .result(response))
      await first.value
      #expect(review.result == nil && review.working)
      model.forgetWorkspace()
      transport.release(.deploymentInspect, with: .result(response))
      await second.value
      #expect(review.result == nil && !review.working && !review.ready)
      #expect(review.failure == nil)
      await model.disconnect()
    }
  }
#endif
