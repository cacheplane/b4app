import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite struct MarkGeometryTests {
  private let box = CGRect(x: 0, y: 0, width: 12, height: 12)
  private func close(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.02) -> Bool {
    abs(a - b) <= tolerance
  }

  @Test func aRowsMarkTakesItsDrawing() {
    typealias Mark = DenseTranscript.StepRow.Mark
    let expected: [(Mark, StepMarkDrawing)] = [
      (.done, .check), (.running, .working), (.waiting, .pause), (.failed, .bang),
      (.declined, .slashedCircle), (.unfinished, .bar), (.none, .none),
    ]
    for (mark, drawing) in expected { #expect(StepMarkDrawing(mark) == drawing, "\(mark)") }
  }

  @Test func aPlanStepsMarkTakesItsDrawing() {
    let expected: [(TaskStepMark, StepMarkDrawing)] = [
      (.done, .check), (.running, .working), (.pending, .pendingRing), (.unfinished, .bar),
      (.unknown, .unknownRing),
    ]
    for (mark, drawing) in expected { #expect(StepMarkDrawing(mark) == drawing, "\(mark)") }
  }

  @Test func theStepDrawingsAreTheSpecs() throws {
    let line: CGFloat = 1.1
    let check = try #require(StepMarkDrawing.check.path(in: box, line: line))
    for point in [CGPoint(x: 2.9, y: 6.3), CGPoint(x: 5, y: 8.4), CGPoint(x: 9.1, y: 3.8)] {
      #expect(check.contains(point))
    }
    let pause = try #require(StepMarkDrawing.pause.path(in: box, line: line)).boundingRect
    #expect(
      close(pause.width, 2 * (line + 0.15) + 1.7) && close(pause.height, 5.2)
        && close(pause.midX, 6) && close(pause.midY, 6))
    let bar = try #require(StepMarkDrawing.bar.path(in: box, line: line)).boundingRect
    #expect(close(bar.width, 7) && close(bar.height, line) && close(bar.midY, 6))
    let bang = try #require(StepMarkDrawing.bang.path(in: box, line: line))
    #expect(
      bang.contains(CGPoint(x: 6, y: 4)) && bang.contains(CGPoint(x: 6, y: 9.4))
        && !bang.contains(CGPoint(x: 6, y: 8)))
    let slashed = try #require(StepMarkDrawing.slashedCircle.path(in: box, line: line))
    #expect(
      slashed.contains(CGPoint(x: 6, y: 2)) && slashed.contains(CGPoint(x: 6, y: 6))
        && !slashed.contains(CGPoint(x: 4.5, y: 4.5)))
    let pending = try #require(StepMarkDrawing.pendingRing.path(in: box, line: line)).boundingRect
    #expect(close(pending.width, 8))
    #expect(StepMarkDrawing.working.path(in: box, line: line) == nil)
    #expect(StepMarkDrawing.none.path(in: box, line: line) == nil)
  }

  @Test func theNumbersAreTheSpecs() {
    #expect(
      MarkMetrics.mac
        == MarkMetrics(
          disc: 9, ringLine: 1.0, figureLine: 0.95, workingLine: 1.25, stepLine: 1.1, glyphLine: 1.0
        ))
    #expect(
      MarkMetrics.phone
        == MarkMetrics(
          disc: 10.5, ringLine: 1.2, figureLine: 1.1, workingLine: 1.4, stepLine: 1.3,
          glyphLine: 1.15))
    #expect(close(MarkMetrics.mac.discScale, 9 / 10.5))
    #expect(MarkMetrics.phone.discScale == 1)
  }

  @Test func thePauseBarsAreTwoRoundedBarsCentred() {
    let bounds = MarkFigure.pause.path(in: box, line: 1.1).boundingRect
    #expect(close(bounds.minX, 4.15) && close(bounds.maxX, 7.85))
    #expect(close(bounds.minY, 4.0) && close(bounds.maxY, 8.0))
    // The 1.3 gap between the bars is empty.
    #expect(!MarkFigure.pause.path(in: box, line: 1.1).contains(CGPoint(x: 6, y: 6)))
  }

  @Test func theBangIsAStemAndADot() {
    let path = MarkFigure.bang.path(in: box, line: 1.1)
    #expect(path.contains(CGPoint(x: 6, y: 5)))  // the stem
    #expect(!path.contains(CGPoint(x: 6, y: 7.6)))  // the gap
    #expect(path.contains(CGPoint(x: 6, y: 8.6)))  // the dot
    #expect(close(path.boundingRect.midX, 6))
  }

  @Test func theQuestionMarkIsAHookAndADot() {
    let path = MarkFigure.question.path(in: box, line: 1.1)
    #expect(path.contains(CGPoint(x: 6.05, y: 3.35)))  // the top of the hook
    #expect(path.contains(CGPoint(x: 6, y: 8.8)))  // the dot
    #expect(!path.contains(CGPoint(x: 6, y: 8.0)))  // the gap
  }

  @Test func theCheckRunsThroughItsThreePoints() {
    let path = MarkFigure.check.path(in: box, line: 1.2)
    for point in [CGPoint(x: 3.85, y: 6.15), CGPoint(x: 5.35, y: 7.65), CGPoint(x: 8.2, y: 4.5)] {
      #expect(path.contains(point))
    }
  }

  @Test func everyFigureScalesWithItsBox() {
    let big = CGRect(x: 0, y: 0, width: 36, height: 36)
    for figure in MarkFigure.allCases {
      let small = figure.path(in: box, line: 1.1).boundingRect
      let large = figure.path(in: big, line: 1.1).boundingRect
      #expect(close(large.width, small.width * 3, 0.1), "\(figure)")
    }
  }

  @Test func aConnectionTakesTheFamilysDrawings() {
    #expect(LLAStatus.ok.threadState == .finished)
    #expect(LLAStatus.attention.threadState == .failed)
    #expect(LLAStatus.busy.threadState == .working)
    #expect(LLAStatus.idle.threadState == nil)
  }

  @Test func theTurnBadgeShowsTheWorkingMarkOnlyWhileAnAgentWorks() {
    for status in [TurnStatus.submitting, .running, .stopping] {
      #expect(TurnStatusBadge.showsWorkingMark(status: status, offline: false), "\(status)")
      #expect(!TurnStatusBadge.showsWorkingMark(status: status, offline: true), "\(status)")
    }
    #expect(!TurnStatusBadge.showsWorkingMark(status: .waitingForUser, offline: false))
  }
}
