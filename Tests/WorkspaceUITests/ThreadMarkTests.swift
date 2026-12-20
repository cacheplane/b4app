import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite @MainActor struct ThreadMarkTests {
  @Test func onlyApprovePulsesAndOnlyUntilAcknowledged() {
    #expect(ThreadMark.Motion.pulses(state: .approve, acknowledged: false, reduceMotion: false))
    #expect(!ThreadMark.Motion.pulses(state: .approve, acknowledged: true, reduceMotion: false))
    for state in ThreadState.allCases where state != .approve {
      #expect(!ThreadMark.Motion.pulses(state: state, acknowledged: false, reduceMotion: false), "\(state)")
    }
  }

  @Test func nothingMovesUnderReduceMotion() {
    for state in ThreadState.allCases {
      for acknowledged in [false, true] {
        #expect(!ThreadMark.Motion.pulses(state: state, acknowledged: acknowledged, reduceMotion: true))
      }
      #expect(!ThreadMark.Motion.orbits(state: state, reduceMotion: true), "\(state)")
    }
  }

  @Test func onlyWorkingOrbits() {
    for state in ThreadState.allCases {
      #expect(ThreadMark.Motion.orbits(state: state, reduceMotion: false) == (state == .working), "\(state)")
    }
  }

  @Test func everyStateHasItsOwnSpokenLabel() {
    let labels = ThreadState.allCases.map(\.spokenLabel)
    #expect(labels == ["Needs your approval", "Needs your reply", "Failed", "Finished", "Working", "Quiet"])
    #expect(Set(labels).count == ThreadState.allCases.count)
    #expect(labels.allSatisfy { !$0.isEmpty })
  }

  @Test func openingAThreadAcknowledgesIt() async throws {
    let (model, thread) = try await Self.approvingModel()
    #expect(!model.isAcknowledged(thread))
    await model.openThread(id: thread.id)
    #expect(model.isAcknowledged(try #require(model.threads.first { $0.id == thread.id })))
  }

  @Test func newActivityClearsTheAcknowledgement() async throws {
    let (model, thread) = try await Self.approvingModel()
    await model.openThread(id: thread.id)
    var later = try #require(model.threads.first { $0.id == thread.id })
    #expect(model.isAcknowledged(later))
    later.activity?.lastActivityAt = ListFixture.stamp(59)
    #expect(!model.isAcknowledged(later))
  }

  /// The list fixture with one more thread, waiting on an approval, whose read the transport serves.
  private static func approvingModel() async throws -> (WorkspaceModel, ConversationThread) {
    let approving = ListFixture.approving
    let transport = ScriptedTransport()
    let model = try await ListFixture.model(transport, extra: [approving])
    transport.setRead(ThreadRead.Result(thread: approving, turns: [], items: [], requests: []))
    #expect(model.state(of: approving) == .approve)
    return (model, approving)
  }

  /// A point of the 10.5 pt disc's coordinates, where the platform draws it in the 12 pt box.
  private func onDisc(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    let s = MarkMetrics.current.discScale
    return CGPoint(x: 6 + (x - 6) * s, y: 6 + (y - 6) * s)
  }

  @Test func theFigureInADiscIsAHole() {
    let approve = ThreadMark(state: .approve, acknowledged: true, animated: false)
    #expect(MarkPixels.alpha(of: approve, at: onDisc(4.75, 6)) < 0.1)  // inside the left bar
    #expect(MarkPixels.alpha(of: approve, at: onDisc(6, 6)) > 0.9)  // the disc between the bars
    #expect(MarkPixels.alpha(of: approve, at: onDisc(6, 2)) > 0.9)  // the disc above them
    #expect(MarkPixels.alpha(of: approve, at: CGPoint(x: 0.5, y: 0.5)) < 0.1)
    let failed = ThreadMark(state: .failed, animated: false)
    #expect(MarkPixels.alpha(of: failed, at: onDisc(6, 5)) < 0.1)  // the stem of the "!"
    let reply = ThreadMark(state: .reply, animated: false)
    #expect(MarkPixels.alpha(of: reply, at: onDisc(6, 8.8)) < 0.1)  // the dot of the "?"
  }

  @Test func finishedIsARingNotADisc() {
    let finished = ThreadMark(state: .finished, animated: false)
    #expect(MarkPixels.alpha(of: finished, at: onDisc(6, 1.3)) > 0.5)  // on the ring, at the top
    #expect(MarkPixels.alpha(of: finished, at: onDisc(6, 3)) < 0.1)  // inside it, above the check
  }

  @Test func everyDiscMarkHasOneDiameter() {
    let radius = MarkMetrics.current.disc / 2
    for state in [ThreadState.approve, .reply, .failed, .finished, .working] {
      let mark = ThreadMark(state: state, acknowledged: true, animated: false)
      #expect(MarkPixels.alpha(of: mark, at: CGPoint(x: 6 - radius + 0.3, y: 6)) > 0.15, "\(state)")
      #expect(MarkPixels.alpha(of: mark, at: CGPoint(x: 6 - radius - 0.5, y: 6)) < 0.1, "\(state)")
    }
  }

  @Test func aStillWorkingMarkRestsItsArcFromTwelve() {
    // With `animated: false` the lime quarter runs from twelve o'clock to three; the rest is the 22% track.
    let metrics = MarkMetrics.current
    let r = metrics.disc / 2 - metrics.workingLine / 2
    let d = r * 0.7071
    let mark = ThreadMark(state: .working, animated: false)
    #expect(MarkPixels.alpha(of: mark, at: CGPoint(x: 6 + d, y: 6 - d)) > 0.9)  // half past one: the arc
    #expect(MarkPixels.alpha(of: mark, at: CGPoint(x: 6 - d, y: 6 + d)) < 0.4)  // half past seven: the track
  }

  @Test func aStillApprovalMarkIsOnlyItsDisc() {
    // Unacknowledged but still: the resting pulse ring is not drawn on top of the disc's edge.
    let still = ThreadMark(state: .approve, acknowledged: false, animated: false)
    let opened = ThreadMark(state: .approve, acknowledged: true, animated: false)
    let edge = CGPoint(x: 6, y: 6 - MarkMetrics.current.disc / 2 - 0.3)
    #expect(MarkPixels.alpha(of: still, at: edge) == MarkPixels.alpha(of: opened, at: edge))
  }

  @Test func theTinyFiguresStayOpen() {
    // The tiny box draws the 10.5 pt geometry scaled by 8/12.
    let u: CGFloat = 8.0 / 12.0
    let approve = ThreadMark(state: .approve, acknowledged: true, animated: false, tiny: true)
    #expect(MarkPixels.alpha(of: approve, at: CGPoint(x: 4.75 * u, y: 6 * u)) < 0.3)
    #expect(MarkPixels.alpha(of: approve, at: CGPoint(x: 6 * u, y: 6 * u)) > 0.7)
  }

  @Test func aLargerBoxScalesTheWholeMark() {
    let mark = ThreadMark(state: .failed, animated: false, box: 16)
    let s = MarkMetrics.current.discScale * 16 / 12
    #expect(MarkPixels.alpha(of: mark, at: CGPoint(x: 8, y: 8 - 4 * s)) > 0.9)  // the disc, above the "!"
  }
}
