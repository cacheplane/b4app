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

  @Test func aTileIsSquareAtItsWidth() {
    let task = BackgroundTaskFixture.task("a")
    for width: CGFloat in [146, 128] {
      let measured = size(of: task, width: width)
      #expect(abs(measured.width - width) < 0.5)
      #expect(abs(measured.height - width) < 0.5)
    }
  }

  @Test func aLongCommandDoesNotWidenTheTile() {
    let long = String(repeating: "x", count: 4000)
    let task = BackgroundTaskFixture.task(
      "a", title: long, details: ["v": 1, "command": .string(long)])
    #expect(size(of: task, width: 128).width <= 128.5)
  }

  @Test func anEndedTileIsTheSameSize() {
    let task = BackgroundTaskFixture.task(
      "a", status: "failed", endReason: "failed",
      details: ["v": 1, "command": "make", "exitCode": 1], endedAt: PhoneFixture.at(60))
    let measured = size(of: task, width: 146)
    #expect(abs(measured.width - 146) < 0.5)
    #expect(abs(measured.height - 146) < 0.5)
  }

  @Test func theTokensAreTheSpecs() {
    #expect(LLA.Radius.tile == 20)
    #expect(LLA.Metrics.tileMin == 128)
    #expect(LLA.Metrics.tileGap == 8)
    #expect(LLA.Metrics.tilePadding == 12)
    #expect(LLA.Metrics.tileStop == 24)
  }

  @Test func theMarkOrbitsOnlyWhileRunning() {
    #expect(ThreadMark.Motion.orbits(state: .working, reduceMotion: true) == false)
    #expect(ThreadMark.Motion.orbits(state: .working, reduceMotion: false))
  }

  @Test func aStoppedTaskIsNotMarkedFinished() {
    func tile(_ status: String) -> BackgroundTaskTileModel {
      BackgroundTaskTileModel(
        task: BackgroundTaskFixture.task("a", status: status, endedAt: PhoneFixture.at(60)))
    }
    #expect(tile("stopped").mark == .stopped)
    #expect(tile("completed").mark == .finished)
    #expect(tile("stopped").outcome == "Stopped")
    #expect(!tile("stopped").outcomeIsDanger)
  }
}
