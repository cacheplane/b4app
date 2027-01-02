import Foundation
import Testing

@testable import WorkspaceUI

@Suite struct StallRuleTests {
  private func at(_ wall: Int, _ cpu: Int) -> StallRule.Reading {
    .init(wall: .milliseconds(wall), cpu: .milliseconds(cpu))
  }

  @Test func aSpanIsFromWakingToWaiting() {
    var rule = StallRule()
    #expect(rule.note(.waiting, at: at(5, 1)) == nil)  // nothing was seen to wake
    #expect(rule.note(.woke, at: at(100, 10)) == nil)
    #expect(
      rule.note(.waiting, at: at(140, 15)) == StallRule.Span(wall: .milliseconds(40), cpu: .milliseconds(5)))
    #expect(rule.note(.waiting, at: at(900, 15)) == nil)
  }

  /// A nested loop waits inside the outer one's turn: each stretch between waits is a span.
  @Test func aNestedLoopsWaitEndsTheSpan() {
    var rule = StallRule()
    let spans = [
      rule.note(.woke, at: at(0, 0)), rule.note(.waiting, at: at(5, 5)),
      rule.note(.woke, at: at(500, 5)), rule.note(.waiting, at: at(507, 6)),
    ].compactMap { $0?.wall }
    #expect(spans == [.milliseconds(5), .milliseconds(7)])
  }

  /// A loop that left without waiting (AppKit takes a key or a click that way) has not ended its span.
  @Test func aSecondWakeDoesNotRestartTheSpan() {
    var rule = StallRule()
    _ = rule.note(.woke, at: at(0, 0))
    _ = rule.note(.woke, at: at(50, 40))
    #expect(
      rule.note(.waiting, at: at(60, 45)) == StallRule.Span(wall: .milliseconds(60), cpu: .milliseconds(45)))
  }

  @Test func aDroppedSpanSaysNothingAndTheNextOneCounts() {
    var rule = StallRule()
    _ = rule.note(.woke, at: at(0, 0))
    rule.drop()
    #expect(rule.note(.waiting, at: at(9_000, 1)) == nil)
    _ = rule.note(.woke, at: at(9_100, 1))
    #expect(rule.note(.waiting, at: at(9_103, 2))?.wall == .milliseconds(3))
  }
}
