import Foundation

/// The one rule for how much of a backlog a stretch of time shows (D-252's numbers, by the time that
/// passed): a beat shows a twelfth of what is waiting, or the least step when that is more. Time short
/// of a whole beat is kept for the next call, and a late call shows all the beats it missed.
struct RevealPace {
  /// D-252's tick as a length of time: 1/60 s in whole nanoseconds, even so that half of it is whole too.
  static let beat = Duration.nanoseconds(beatNanoseconds)
  private static let beatNanoseconds: Int64 = 16_666_666

  /// The time heard of and not yet shown for, in nanoseconds.
  private var owed: Int64 = 0

  /// The characters to show now: one step for each whole beat owed, until the backlog is empty. An
  /// `elapsed` below zero counts as none, so it never holds back time already owed.
  mutating func advance(by elapsed: Duration, backlog: Int, minimumStep: Int) -> Int {
    let (seconds, attoseconds) = max(elapsed, .zero).components
    owed += seconds * 1_000_000_000 + attoseconds / 1_000_000_000
    var left = backlog
    // Ends with the backlog, so hours asleep are not counted beat by beat.
    while left > 0, owed >= Self.beatNanoseconds {
      owed -= Self.beatNanoseconds
      left -= min(left, max(minimumStep, (left + 11) / 12))
    }
    return backlog - left
  }

  /// Forgets the time owed.
  mutating func clear() { owed = 0 }
}
