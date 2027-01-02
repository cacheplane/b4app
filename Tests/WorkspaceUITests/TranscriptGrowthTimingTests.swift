import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The transcript's projection and the Mac's card grow linearly with a thread's turns and with the length
/// of its texts. Each test runs one rule at size n and at 16n, five rounds interleaved, and compares the
/// fastest of each: linear work gives a ratio of about 16 and quadratic work about 256. Time is the calling
/// thread's CPU time, as in `ParserTimingTests`. No absolute bound is asserted.
///
/// A text ratio is well under 16, because most of the work does not depend on the texts' length: its limit
/// catches only strongly super-linear growth.
///
/// Run only when `B4APP_TIMING` is set, alone in a process (CI's Test step does). A rule that takes under a
/// millisecond at n runs several times inside the clock (`repeats`). `B4APP_TIMING_DIR=<dir>`
/// also writes each test's numbers to `<dir>/transcript-growth-<test>.json`, where `shortMs` and `longMs` are
/// totals over the rule's repeats.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_TIMING"] != nil))
struct TranscriptGrowthTimingTests {
  enum Rule: String, CaseIterable { case line, card, workCard }
  static let itemLimit = 64.0
  /// Catches only strongly super-linear growth: the ratios were near 2 at first. That a closed row builds no
  /// evidence text is held by the count of `.evidence` (`DenseTranscriptTests.onlyAnOpenedAgentBuildsEvidence`),
  /// not by this limit.
  static let textLimit = 64.0

  @Test(arguments: Rule.allCases) func itemsGrow(_ rule: Rule) throws {
    let repeats = rule == .workCard ? 4 : 1
    try expectLinear("items-\(rule)", n: 30, limit: Self.itemLimit, repeats: repeats) { turns in
      Input(TranscriptWorkload(seed: 11, turns: turns, toolsPerTurn: 3, textLength: 200, mix: .tools), rule)
    }
  }

  @Test(arguments: Rule.allCases) func textGrows(_ rule: Rule) throws {
    let repeats = rule == .workCard ? 10 : 4
    try expectLinear("text-\(rule)", n: 2_000, limit: Self.textLimit, repeats: repeats) { length in
      Input(TranscriptWorkload(seed: 11, turns: 10, toolsPerTurn: 3, textLength: length, mix: .tools), rule)
    }
  }
}

// MARK: - Measuring

/// A thread and the rule that reads it. The last ended turn's line, or the card's one line, is open; every
/// step row in it is closed.
private struct Input {
  enum Output {
    case entries([DenseTranscript.Entry])
    case card(WorkCard?)
  }

  let detail: ThreadDetail
  let opened: Set<String>
  let rule: TranscriptGrowthTimingTests.Rule
  let turns: Int

  init(_ workload: TranscriptWorkload, _ rule: TranscriptGrowthTimingTests.Rule) {
    detail = ThreadDetail(workload.detail)
    opened = rule == .workCard ? [WorkCard.soleId] : workload.opened
    self.rule = rule
    turns = workload.detail.turns.count
  }

  func run() -> Output {
    switch rule {
    case .line: .entries(DenseTranscript.entries(items: detail.items, turns: detail.turns, open: opened))
    case .card:
      .entries(DenseTranscript.entries(items: detail.items, turns: detail.turns, open: opened, form: .card))
    case .workCard: .card(WorkCard.of(detail, open: opened))
    }
  }

  /// The rule did its work: the whole thread is laid out, or the card holds its last turn.
  func expectWhole(_ output: Output, sourceLocation: SourceLocation) throws {
    switch output {
    case .entries(let entries):
      // A message, a line and a reply for each turn, and the open line's three steps. The card's form
      // leaves the last turn's line to the card.
      #expect(entries.count == 3 * turns + (rule == .line ? 3 : 2), sourceLocation: sourceLocation)
      #expect(entries.last?.id == "a\(turns)", sourceLocation: sourceLocation)
    case .card(let card):
      let card = try #require(card, sourceLocation: sourceLocation)
      #expect(card.turnId == "t\(turns)", sourceLocation: sourceLocation)
      // The row, its two finished steps and the one running.
      #expect(card.rows.count == 4, sourceLocation: sourceLocation)
    }
  }
}

/// The calling thread's CPU time in nanoseconds.
private func threadTime() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

/// Runs the rule on `input(n)` and on `input(16 * n)`, `repeats` times inside the clock, five rounds
/// interleaved, and expects the fastest long run to take less than `limit` times the fastest short one.
/// The inputs are built before the clock starts, and the long run's result must be the whole thread's.
private func expectLinear(
  _ name: String, n: Int, limit: Double, repeats: Int = 1, sourceLocation: SourceLocation = #_sourceLocation,
  _ input: (Int) -> Input
) throws {
  let (small, large) = (input(n), input(16 * n))
  var short = UInt64.max
  var long = UInt64.max
  var last: Input.Output?
  for _ in 0..<5 {
    for isLong in [false, true] {
      let input = isLong ? large : small
      var result: Input.Output?
      let start = threadTime()
      for _ in 0..<repeats { result = input.run() }
      let elapsed = threadTime() - start
      if isLong {
        long = min(long, elapsed)
        last = result
      } else {
        short = min(short, elapsed)
      }
    }
  }
  let ratio = Double(long) / Double(max(short, 1))
  #expect(
    Double(long) < Double(short) * limit,
    "\(name): 16n took \(ratio)x n (n \(short) ns, 16n \(long) ns)", sourceLocation: sourceLocation)
  try large.expectWhole(try #require(last, sourceLocation: sourceLocation), sourceLocation: sourceLocation)
  if let directory = ProcessInfo.processInfo.environment["B4APP_TIMING_DIR"] {
    let numbers: [String: Double] = [
      "n": Double(n), "shortMs": Double(short) / 1e6, "longMs": Double(long) / 1e6, "ratio": ratio,
    ]
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: numbers, options: [.sortedKeys, .prettyPrinted])
      .write(to: URL(fileURLWithPath: "\(directory)/transcript-growth-\(name).json"))
  }
}
