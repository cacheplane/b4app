import SwiftUI
import Testing

@testable import WorkspaceUI

@Suite struct MarkGeometryTests {
  private let box = CGRect(x: 0, y: 0, width: 12, height: 12)
  private func close(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.02) -> Bool {
    abs(a - b) <= tolerance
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
}
