import AppKit
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite(.serialized) @MainActor struct BackgroundTaskTileTests {
  private func size(of task: WorkspaceProtocol.BackgroundTask, width: CGFloat) -> CGSize {
    let tile = BackgroundTaskTile(task: task, stop: {})
    let host = NSHostingController(rootView: tile)
    return host.sizeThatFits(in: CGSize(width: width, height: 0))
  }

  @Test func tilesKeepTheirSquareAtBothWidths() {
    let long = String(repeating: "x", count: 4_000)
    let running = BackgroundTaskFixture.task("a", title: long, details: ["v": 1, "command": .string(long)])
    let ended = BackgroundTaskFixture.task(
      "a", status: "failed", endReason: "failed",
      details: ["v": 1, "command": "make", "exitCode": 1], endedAt: PhoneFixture.at(60))
    for (task, width) in [(running, CGFloat(128)), (ended, CGFloat(146))] {
      let measured = size(of: task, width: width)
      #expect(abs(measured.width - width) < 0.5)
      #expect(abs(measured.height - width) < 0.5)
    }
  }

}
