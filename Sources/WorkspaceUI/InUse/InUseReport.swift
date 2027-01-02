import Foundation

/// What the app counted and timed while it was used, per build. Kept on this device under `key`,
/// never synced and never sent.
///
/// The report is closed: numbers and the names of enums, and one exception, the binary's UUID. No
/// text, title, path, or id of a thread, turn, item, account or device, nor a hash of one, and no
/// clock time. Keep it so: a new field is a number or an enum.
nonisolated struct InUseReport: Codable, Equatable, Sendable {
  static let key = "inUse"
  /// A new counter does not raise this, since a stored report without it still reads. It rises only
  /// when a stored number changes meaning, and a report of any other schema is dropped.
  static let currentSchema = 1
  /// At most one of them a Debug build.
  static let maximumBuilds = 4
  /// Of opens, and of turns, for each build.
  static let maximumRecords = 100
  static let maximumMoments = 10

  var schema: Int
  var platform: Platform
  /// Least recently used first.
  var builds: [Build]
  /// The minutes the owner said felt slow, oldest first.
  var felt: [SlowMoment] = []

  init(platform: Platform = .current) {
    schema = Self.currentSchema
    self.platform = platform
    builds = []
  }

  /// The stored report, or an empty one when there is none, it cannot be read, or it is of another
  /// schema.
  static func load(from data: Data?) -> InUseReport {
    guard let data, let report = try? JSONDecoder().decode(InUseReport.self, from: data),
      report.schema == currentSchema
    else { return InUseReport() }
    return report
  }

  func encoded() -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try? encoder.encode(self)
  }

  /// `add(gathered:to:day:)` with these counts alone.
  mutating func add(_ faults: Faults, to id: BuildIdentity, day: Int) {
    add(gathered: Gathered(faults: faults), to: id, day: day)
  }

  /// Adds what was gathered to the build's, makes it the newest, and holds the caps: the oldest
  /// opens, turns and moments go, of the Debug builds only the newest stays, then the oldest builds
  /// go. `day` is kept only for a build seen for the first time.
  mutating func add(gathered: Gathered, to id: BuildIdentity, day: Int) {
    var used = build(id) ?? Build(id: id, firstDay: day, faults: Faults())
    used.faults.add(gathered.faults)
    for stall in gathered.stalls { used.add(stall) }
    used.opens = Array((used.opens + gathered.opens).suffix(Self.maximumRecords))
    used.turns = Array((used.turns + gathered.turns).suffix(Self.maximumRecords))
    felt = Array((felt + gathered.felt).suffix(Self.maximumMoments))
    builds.removeAll { $0.id == id }
    builds.append(used)
    let newestDebug = builds.last { $0.id.debug }?.id
    builds.removeAll { $0.id.debug && $0.id != newestDebug }
    builds.removeFirst(max(0, builds.count - Self.maximumBuilds))
  }

  func build(_ id: BuildIdentity) -> Build? {
    builds.first { $0.id == id }
  }

  /// The build used last that is not `id`.
  func build(before id: BuildIdentity) -> Build? {
    builds.last { $0.id != id }
  }

  /// A name this build does not know reads as `unknown`.
  nonisolated enum Platform: String, Codable, Equatable, Sendable {
    case mac, ios, unknown

    static var current: Platform {
      #if os(macOS)
        return .mac
      #elseif os(iOS)
        return .ios
      #else
        return .unknown
      #endif
    }

    init(from decoder: any Decoder) throws {
      let name = try decoder.singleValueContainer().decode(String.self)
      self = Platform(rawValue: name) ?? .unknown
    }
  }

  nonisolated struct Build: Codable, Equatable, Sendable {
    var id: BuildIdentity
    /// The day it first counted, as yyyymmdd.
    var firstDay: Int
    var faults: Faults
    /// One for each phase and size seen.
    var stalls: [StallSummary] = []
    /// Oldest first, as are the turns.
    var opens: [OpenRecord] = []
    var turns: [TurnRecord] = []

    /// Adds to the summary of the same phase and size, or as a new one.
    mutating func add(_ stall: StallSummary) {
      guard let index = stalls.firstIndex(where: { $0.phase == stall.phase && $0.size == stall.size })
      else {
        stalls.append(stall)
        return
      }
      stalls[index].wall.add(stall.wall)
      stalls[index].cpu.add(stall.cpu)
    }
  }

  /// What one build counted and has not yet stored. Never stored itself.
  nonisolated struct Gathered: Equatable, Sendable {
    var faults = Faults()
    var stalls: [StallSummary] = []
    var opens: [OpenRecord] = []
    var turns: [TurnRecord] = []
    var felt: [SlowMoment] = []

    var isEmpty: Bool { self == Gathered() }
  }

  /// The text still held back when a turn ended, which the screen then showed at once: how many
  /// turns ended so, and their characters, in all and at most.
  nonisolated struct EndBursts: Codable, Equatable, Sendable {
    var count = 0
    var sum = 0
    var largest = 0
  }

  /// How often a rule of order was broken. Each counter keeps the meaning written here through any
  /// change to the code that counts it; a change of meaning raises `currentSchema`.
  nonisolated struct Faults: Codable, Equatable, Sendable {
    /// Holes in the event sequence, each counted once: the cursor moves on past it.
    var gaps = 0
    /// The events those holes missed: per hole, the event's sequence minus the cursor's, minus 1.
    var eventsMissed = 0
    /// The first change of epoch at a cursor position.
    var epochChanges = 0
    /// One per signal the desync loop takes, before the repair starts; never per retry.
    var repairs = 0
    /// Messages completed unfinished, whose live text was cut.
    var liveTextCut = 0
    /// Reads of a thread during which an item or turn event was applied, between the request and its
    /// rows going into the open thread. No bound on `staleReadsRefused`, which also counts a read
    /// older than the last one taken with no event between.
    var readsOvertaken = 0
    /// Reads, not rows, refused as stale, whole or in part. One merged while its thread's detail is not
    /// on screen yet counts here and not in `reads`. Nil while nothing refuses them: a count nobody
    /// could have taken is never 0.
    var staleReadsRefused: Int?
    /// Snapshots during which any event was applied, between the request and its answer, whoever
    /// asked for them.
    var snapshotsOvertaken = 0
    var endBursts = EndBursts()

    // What the counts above are out of.
    var reads = 0
    var snapshots = 0
    /// Turns of the open thread that finished, the only thread whose text streams.
    var turns = 0

    /// Sums, but the larger `largest`. A `staleReadsRefused` of nil adds nothing, and stays nil only
    /// when both are.
    mutating func add(_ other: Faults) {
      gaps += other.gaps
      eventsMissed += other.eventsMissed
      epochChanges += other.epochChanges
      repairs += other.repairs
      liveTextCut += other.liveTextCut
      readsOvertaken += other.readsOvertaken
      if let refused = other.staleReadsRefused {
        staleReadsRefused = (staleReadsRefused ?? 0) + refused
      }
      snapshotsOvertaken += other.snapshotsOvertaken
      endBursts.count += other.endBursts.count
      endBursts.sum += other.endBursts.sum
      endBursts.largest = max(endBursts.largest, other.endBursts.largest)
      reads += other.reads
      snapshots += other.snapshots
      turns += other.turns
    }
  }
}

// Each field that is missing takes its default, so a report from before a counter was added still
// reads.

nonisolated extension InUseReport {
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? Self.currentSchema
    platform = try c.decodeIfPresent(Platform.self, forKey: .platform) ?? .current
    builds = try c.decodeIfPresent([Build].self, forKey: .builds) ?? []
    felt = try c.decodeIfPresent([SlowMoment].self, forKey: .felt) ?? []
  }
}

nonisolated extension InUseReport.Build {
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decodeIfPresent(BuildIdentity.self, forKey: .id) ?? .unknown
    firstDay = try c.decodeIfPresent(Int.self, forKey: .firstDay) ?? 0
    faults = try c.decodeIfPresent(InUseReport.Faults.self, forKey: .faults) ?? .init()
    stalls = try c.decodeIfPresent([StallSummary].self, forKey: .stalls) ?? []
    opens = try c.decodeIfPresent([OpenRecord].self, forKey: .opens) ?? []
    turns = try c.decodeIfPresent([TurnRecord].self, forKey: .turns) ?? []
  }
}

nonisolated extension InUseReport.EndBursts {
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
    sum = try c.decodeIfPresent(Int.self, forKey: .sum) ?? 0
    largest = try c.decodeIfPresent(Int.self, forKey: .largest) ?? 0
  }
}

nonisolated extension InUseReport.Faults {
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    gaps = try c.decodeIfPresent(Int.self, forKey: .gaps) ?? 0
    eventsMissed = try c.decodeIfPresent(Int.self, forKey: .eventsMissed) ?? 0
    epochChanges = try c.decodeIfPresent(Int.self, forKey: .epochChanges) ?? 0
    repairs = try c.decodeIfPresent(Int.self, forKey: .repairs) ?? 0
    liveTextCut = try c.decodeIfPresent(Int.self, forKey: .liveTextCut) ?? 0
    readsOvertaken = try c.decodeIfPresent(Int.self, forKey: .readsOvertaken) ?? 0
    staleReadsRefused = try c.decodeIfPresent(Int.self, forKey: .staleReadsRefused)
    snapshotsOvertaken = try c.decodeIfPresent(Int.self, forKey: .snapshotsOvertaken) ?? 0
    endBursts = try c.decodeIfPresent(InUseReport.EndBursts.self, forKey: .endBursts) ?? .init()
    reads = try c.decodeIfPresent(Int.self, forKey: .reads) ?? 0
    snapshots = try c.decodeIfPresent(Int.self, forKey: .snapshots) ?? 0
    turns = try c.decodeIfPresent(Int.self, forKey: .turns) ?? 0
  }
}
