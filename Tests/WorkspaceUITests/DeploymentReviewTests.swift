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
