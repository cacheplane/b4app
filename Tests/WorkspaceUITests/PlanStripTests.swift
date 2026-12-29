import Foundation
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// A running plan as a strip 40 pt wide.
@Suite struct PlanStripTests {
  @Test func eightAreSegmentsAndNineABar() {
    let eight = PlanStripLayout.pieces(.init(done: 3, total: 8), width: 40)
    #expect(eight.map(\.kind) == [.done, .done, .done, .now, .next, .next, .next, .next])
    #expect(eight.allSatisfy { $0.width == 3.25 } && eight.map(\.x).prefix(2) == [0, 5.25])
    let bar = PlanStripLayout.pieces(.init(done: 15, total: 30), width: 40)
    #expect(bar.map(\.kind) == [.done, .now, .next])
    #expect(bar.first?.width == 20 && bar.dropFirst().first?.width == 3)
    // Near the end the done part gives way, so the step under way is still 3 pt.
    let last = PlanStripLayout.pieces(.init(done: 29, total: 30), width: 40)
    #expect(last.map(\.kind) == [.done, .now])
    #expect(last.map(\.width) == [37, 3])
    #expect(PlanStripLayout.pieces(.init(done: 0, total: 30), width: 40).map(\.kind) == [.now, .next])
  }

  @Test func itAlwaysFillsItsWidth() {
    for total in 2...60 {
      for done in 0..<total {
        let pieces = PlanStripLayout.pieces(.init(done: done, total: total), width: 40)
        let gap: CGFloat = total > 8 ? 0 : 2
        #expect(pieces.first?.x == 0, "\(done) of \(total)")
        #expect(abs((pieces.last.map { $0.x + $0.width } ?? 0) - 40) < 0.001, "\(done) of \(total)")
        #expect(pieces.count { $0.kind == .now } == 1 && pieces.allSatisfy { $0.width >= 0.001 })
        for (a, b) in zip(pieces, pieces.dropFirst()) {
          #expect(abs(a.x + a.width + gap - b.x) < 0.001, "\(done) of \(total)")
        }
      }
    }
  }
}
