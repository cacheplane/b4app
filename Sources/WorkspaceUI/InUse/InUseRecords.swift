import Foundation
import WorkspaceProtocol

// What `InUseReport` holds beside its counts: how long the main thread was kept from waiting, where
// the time of a thread's opening and of a turn went, and what the last minute held when the owner
// said it felt slow. Numbers and the names of enums only, as the report's own comment says. A
// duration is in whole microseconds, and a stage that was not seen is nil, never 0.

/// The enum that the decoder's string names. A name this build does not know reads as `unknown`.
private nonisolated func named<Name: RawRepresentable>(
  from decoder: any Decoder, orElse unknown: Name
) throws -> Name where Name.RawValue == String {
  Name(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? unknown
}

// MARK: - Stalls

/// What the app was doing when the main thread was held.
nonisolated enum StallPhase: String, Codable, CaseIterable, Equatable, Sendable {
  case opening, streaming, settling, other, unknown

  /// How long after the open thread's turn ended its work still counts as settling.
  static let settlingTime: Duration = .milliseconds(1_500)

  /// The first that holds: a thread is being opened, the open thread's turn runs, a turn of it ended
  /// a moment ago. `sinceTurnEnded` is nil when none has ended.
  static func of(isOpening: Bool, isStreaming: Bool, sinceTurnEnded: Duration?) -> StallPhase {
    if isOpening { return .opening }
    if isStreaming { return .streaming }
    if let sinceTurnEnded, sinceTurnEnded < settlingTime { return .settling }
    return .other
  }

  init(from decoder: any Decoder) throws { self = try named(from: decoder, orElse: .unknown) }
}

/// How many items a thread has, never the number itself.
nonisolated enum SizeBand: String, Codable, CaseIterable, Equatable, Sendable {
  case upTo12, upTo50, upTo200, upTo1000, more, unknown

  static func of(_ items: Int) -> SizeBand {
    switch items {
    case ...12: .upTo12
    case ...50: .upTo50
    case ...200: .upTo200
    case ...1_000: .upTo1000
    default: .more
    }
  }

  init(from decoder: any Decoder) throws { self = try named(from: decoder, orElse: .unknown) }
}

/// Spans of time counted by how long they were.
nonisolated struct Spread: Codable, Equatable, Sendable {
  /// Where each bucket ends, in microseconds. A span falls in the first whose end it does not pass.
  static let ends = [8_000, 16_700, 33_000, 50_000, 100_000, 250_000, 500_000, 1_000_000]
  /// A frame at 60 a second.
  static let frame = 16_700

  /// One for each of `ends`, then one for the spans above the last.
  var counts: [Int]
  /// Every span, summed.
  var total: Int
  /// The part of each span that is over `frame`, summed.
  var beyond: Int

  init() {
    counts = Array(repeating: 0, count: Self.ends.count + 1)
    total = 0
    beyond = 0
  }

  mutating func add(_ microseconds: Int) {
    counts[Self.ends.firstIndex(where: { microseconds <= $0 }) ?? Self.ends.count] += 1
    total += microseconds
    beyond += max(0, microseconds - Self.frame)
  }

  mutating func add(_ other: Spread) {
    counts = zip(counts, other.counts).map { $0 + $1 }
    total += other.total
    beyond += other.beyond
  }
}

/// The main thread's spans in one phase, with a thread of one size open.
nonisolated struct StallSummary: Codable, Equatable, Sendable {
  var phase: StallPhase
  var size: SizeBand
  /// From one wait of the main loop to the next.
  var wall = Spread()
  /// What the main thread itself ran of each span.
  var cpu = Spread()
}

/// One summary for each phase and size.
nonisolated extension [StallSummary] {
  mutating func add(_ stall: StallSummary) {
    let index = place(phase: stall.phase, size: stall.size)
    self[index].wall.add(stall.wall)
    self[index].cpu.add(stall.cpu)
  }

  /// One span, in microseconds.
  mutating func addSpan(wall: Int, cpu: Int, phase: StallPhase, size: SizeBand) {
    let index = place(phase: phase, size: size)
    self[index].wall.add(wall)
    self[index].cpu.add(cpu)
  }

  private mutating func place(phase: StallPhase, size: SizeBand) -> Int {
    if let index = firstIndex(where: { $0.phase == phase && $0.size == size }) { return index }
    append(StallSummary(phase: phase, size: size))
    return count - 1
  }
}

// MARK: - Spans

/// One press that opened a thread. Each stage's time is since the press.
nonisolated struct OpenRecord: Codable, Equatable, Sendable {
  nonisolated enum Outcome: String, Codable, Equatable, Sendable {
    case settled, superseded, failed, unknown

    init(from decoder: any Decoder) throws { self = try named(from: decoder, orElse: .unknown) }
  }

  /// In the order they come. Not stored.
  nonisolated enum Stage: CaseIterable, Equatable, Sendable {
    case draftSaved, read, draftRead, published, settled
  }

  var size: SizeBand?
  /// It was ready as a tab.
  var prepared = false
  /// Its detail had not been shown since launch.
  var first = false
  /// Nil while it runs.
  var outcome: Outcome?
  /// The Mac slept or the app was put away meanwhile, so its times say nothing.
  var interrupted = false
  var draftSaved: Int?
  var read: Int?
  var draftRead: Int?
  var published: Int?
  var settled: Int?

  /// How long `stage` took: since the last earlier stage that was seen, or the press. Nil for a stage
  /// that was not seen.
  func wait(_ stage: Stage) -> Int? {
    guard let end = sincePress(stage) else { return nil }
    let earlier = Stage.allCases.prefix(while: { $0 != stage }).compactMap { sincePress($0) }
    return end - (earlier.last ?? 0)
  }

  private func sincePress(_ stage: Stage) -> Int? {
    switch stage {
    case .draftSaved: draftSaved
    case .read: read
    case .draftRead: draftRead
    case .published: published
    case .settled: settled
    }
  }
}

/// One message sent and the turn it made or joined. Each time is since the press.
nonisolated struct TurnRecord: Codable, Equatable, Sendable {
  nonisolated enum Kind: String, Codable, Equatable, Sendable {
    case codex, claude, b4, agentProtocol, unknown

    init(_ kind: ConnectionKind) {
      switch kind {
      case .codex: self = .codex
      case .claude: self = .claude
      case .b4: self = .b4
      case .agentProtocol: self = .agentProtocol
      }
    }

    init(from decoder: any Decoder) throws { self = try named(from: decoder, orElse: .unknown) }
  }

  nonisolated enum Outcome: String, Codable, Equatable, Sendable {
    case completed, cancelled, failed, unknown

    init(_ outcome: TurnOutcome) {
      switch outcome {
      case .completed: self = .completed
      case .cancelled: self = .cancelled
      case .failed: self = .failed
      }
    }

    init(from decoder: any Decoder) throws { self = try named(from: decoder, orElse: .unknown) }
  }

  /// How its reply's text comes: as it is written, by reading the thread again (B4's), or not seen to.
  nonisolated enum Text: String, Codable, Equatable, Sendable {
    case delta, reread, none, unknown

    init(from decoder: any Decoder) throws { self = try named(from: decoder, orElse: .unknown) }
  }

  var kind: Kind
  /// Nil while it runs.
  var outcome: Outcome?
  var text = Text.none
  /// The reveal was paced when its first text came; false when that was not seen.
  var paced = false
  /// The message joined a turn that was running, so the turn's times are not its own and only `accepted` is
  /// set: beside the times of the message that made the turn, they would say how long after it this one was
  /// sent.
  var joined = false
  /// The Mac slept, the app was put away or the connection was lost meanwhile, so its times say
  /// nothing.
  var interrupted = false
  var accepted: Int?
  var firstEvent: Int?
  /// Nil when its text began before its thread was on screen. The phone hears the text of the thread on
  /// screen alone: there, in a turn that was left and come back to, it is the first since.
  var firstDelta: Int?
  /// Nil too when the turn ended before its first paced tick: its end showed the text, and is `ended`.
  var firstShown: Int?
  var lastDelta: Int?
  var ended: Int?
}

// MARK: - "That felt slow"

/// The minute before the owner said that the app felt slow.
nonisolated struct SlowMoment: Codable, Equatable, Sendable {
  static let maximumEntries = 200

  /// The counters of `InUseReport.Faults` that are faults, one name for each.
  nonisolated enum Fault: String, Codable, Equatable, Sendable {
    case gap, epochChange, repair, snapshotOvertaken, readOvertaken, staleRead, liveTextCut, unknown

    init(from decoder: any Decoder) throws { self = try named(from: decoder, orElse: .unknown) }
  }

  /// One thing that happened in it. Only the fields of its kind are set.
  nonisolated struct Entry: Codable, Equatable, Sendable {
    nonisolated enum Kind: String, Codable, Equatable, Sendable {
      case stall, phase, fault, open, turn, unknown

      init(from decoder: any Decoder) throws { self = try named(from: decoder, orElse: .unknown) }
    }

    var kind: Kind
    /// Microseconds before the command, in whole seconds, so that no typing rhythm is kept.
    var before: Int
    var phase: StallPhase?
    var size: SizeBand?
    var wall: Int?
    var cpu: Int?
    var fault: Fault?
    var open: OpenRecord?
    var turn: TurnRecord?
  }

  var build: BuildIdentity
  /// As yyyymmdd.
  var day: Int
  /// Oldest first.
  var entries: [Entry]
}

// MARK: - Reading

// Each field that is missing takes its default, as in `InUseReport`.

nonisolated extension Spread {
  /// Empty when it has not one count for each bucket, since nothing says which spans those were.
  init(from decoder: any Decoder) throws {
    self.init()
    let c = try decoder.container(keyedBy: CodingKeys.self)
    guard let stored = try c.decodeIfPresent([Int].self, forKey: .counts), stored.count == counts.count
    else { return }
    counts = stored
    total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
    beyond = try c.decodeIfPresent(Int.self, forKey: .beyond) ?? 0
  }
}

nonisolated extension StallSummary {
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    phase = try c.decodeIfPresent(StallPhase.self, forKey: .phase) ?? .unknown
    size = try c.decodeIfPresent(SizeBand.self, forKey: .size) ?? .unknown
    wall = try c.decodeIfPresent(Spread.self, forKey: .wall) ?? Spread()
    cpu = try c.decodeIfPresent(Spread.self, forKey: .cpu) ?? Spread()
  }
}

nonisolated extension OpenRecord {
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    size = try c.decodeIfPresent(SizeBand.self, forKey: .size)
    prepared = try c.decodeIfPresent(Bool.self, forKey: .prepared) ?? false
    first = try c.decodeIfPresent(Bool.self, forKey: .first) ?? false
    outcome = try c.decodeIfPresent(Outcome.self, forKey: .outcome)
    interrupted = try c.decodeIfPresent(Bool.self, forKey: .interrupted) ?? false
    draftSaved = try c.decodeIfPresent(Int.self, forKey: .draftSaved)
    read = try c.decodeIfPresent(Int.self, forKey: .read)
    draftRead = try c.decodeIfPresent(Int.self, forKey: .draftRead)
    published = try c.decodeIfPresent(Int.self, forKey: .published)
    settled = try c.decodeIfPresent(Int.self, forKey: .settled)
  }
}

nonisolated extension TurnRecord {
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .unknown
    outcome = try c.decodeIfPresent(Outcome.self, forKey: .outcome)
    text = try c.decodeIfPresent(Text.self, forKey: .text) ?? Text.none
    paced = try c.decodeIfPresent(Bool.self, forKey: .paced) ?? false
    joined = try c.decodeIfPresent(Bool.self, forKey: .joined) ?? false
    interrupted = try c.decodeIfPresent(Bool.self, forKey: .interrupted) ?? false
    accepted = try c.decodeIfPresent(Int.self, forKey: .accepted)
    firstEvent = try c.decodeIfPresent(Int.self, forKey: .firstEvent)
    firstDelta = try c.decodeIfPresent(Int.self, forKey: .firstDelta)
    firstShown = try c.decodeIfPresent(Int.self, forKey: .firstShown)
    lastDelta = try c.decodeIfPresent(Int.self, forKey: .lastDelta)
    ended = try c.decodeIfPresent(Int.self, forKey: .ended)
  }
}

nonisolated extension SlowMoment {
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    build = try c.decodeIfPresent(BuildIdentity.self, forKey: .build) ?? .unknown
    day = try c.decodeIfPresent(Int.self, forKey: .day) ?? 0
    entries = try c.decodeIfPresent([Entry].self, forKey: .entries) ?? []
  }
}

nonisolated extension SlowMoment.Entry {
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .unknown
    before = try c.decodeIfPresent(Int.self, forKey: .before) ?? 0
    phase = try c.decodeIfPresent(StallPhase.self, forKey: .phase)
    size = try c.decodeIfPresent(SizeBand.self, forKey: .size)
    wall = try c.decodeIfPresent(Int.self, forKey: .wall)
    cpu = try c.decodeIfPresent(Int.self, forKey: .cpu)
    fault = try c.decodeIfPresent(SlowMoment.Fault.self, forKey: .fault)
    open = try c.decodeIfPresent(OpenRecord.self, forKey: .open)
    turn = try c.decodeIfPresent(TurnRecord.self, forKey: .turn)
  }
}
