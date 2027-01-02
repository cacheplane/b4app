import Foundation

/// What the main thread's spans are filed under: what the app is doing, and how large the open thread is.
nonisolated struct StallContext: Equatable {
  var phase: StallPhase
  var size: SizeBand
}

/// What happened in the last minute, in memory only, until the owner says that it felt slow.
nonisolated struct LastMinute {
  static let length: Duration = .seconds(60)

  /// Oldest first.
  private var entries: [(at: Duration, entry: SlowMoment.Entry)] = []
  /// The last phase noted, which outlives its entry.
  private(set) var phase: StallPhase?

  /// Takes `entry` at this time and lets go what is over a minute old. Its `before` is filled in by
  /// `moment`.
  mutating func note(_ entry: SlowMoment.Entry, at time: Duration) {
    if entry.kind == .phase { phase = entry.phase }
    entries.removeFirst(
      entries.firstIndex { time - $0.at <= Self.length } ?? entries.count)
    entries.append((time, entry))
  }

  /// The minute before this time, then what runs now. Each time is in whole seconds: where a key press takes
  /// longer than a frame, the stalls' exact times would be the owner's typing rhythm, which is never kept
  /// (D-437). The entries' order says what came first.
  func moment(
    at time: Duration, build: BuildIdentity, day: Int, running: [SlowMoment.Entry]
  ) -> SlowMoment {
    let past = entries.filter { time - $0.at <= Self.length }.map { at, entry in
      var entry = entry
      entry.before = Int((time - at).components.seconds) * 1_000_000
      return entry
    }
    return SlowMoment(build: build, day: day, entries: Self.capped(past + running))
  }

  /// The shortest stalls go first, then the oldest of what is left.
  private static func capped(_ entries: [SlowMoment.Entry]) -> [SlowMoment.Entry] {
    let excess = entries.count - SlowMoment.maximumEntries
    guard excess > 0 else { return entries }
    let stalls = entries.indices.filter { entries[$0].kind == .stall }
    let shortest = stalls.sorted { (entries[$0].wall ?? 0, $0) < (entries[$1].wall ?? 0, $1) }
    let dropped = Set(shortest.prefix(excess))
    let kept = entries.indices.filter { !dropped.contains($0) }.map { entries[$0] }
    return Array(kept.suffix(SlowMoment.maximumEntries))
  }
}
