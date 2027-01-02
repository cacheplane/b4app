import Foundation
import Testing

@testable import WorkspaceUI

@Suite struct InUseReportTests {
  private func id(_ number: Int, debug: Bool = false) -> BuildIdentity {
    BuildIdentity(
      major: 0, minor: 1, patch: 6, number: number, binary: UUID(), flavor: .prod, debug: debug)
  }

  /// Every key and every string in `data` that is not on the lists.
  private func strays(in data: Data, keys: Set<String>, strings: Set<String>) throws -> [String] {
    func walk(_ value: Any) -> [String] {
      switch value {
      case let object as [String: Any]:
        object.flatMap { (keys.contains($0.key) ? [] : [$0.key]) + walk($0.value) }
      case let array as [Any]: array.flatMap(walk)
      case let string as String: strings.contains(string) ? [] : [string]
      default: []
      }
    }
    return walk(try JSONSerialization.jsonObject(with: data))
  }

  private let keys: Set<String> = [
    "schema", "platform", "builds", "id", "firstDay", "faults", "major", "minor", "patch", "number",
    "binary", "flavor", "debug", "gaps", "eventsMissed", "epochChanges", "repairs", "liveTextCut",
    "readsOvertaken", "staleReadsRefused", "snapshotsOvertaken", "endBursts", "count", "sum", "largest",
    "reads", "snapshots", "turns", "stalls", "phase", "size", "wall", "cpu", "counts", "total", "beyond",
    "opens", "prepared", "first", "outcome", "interrupted", "draftSaved", "read", "draftRead",
    "published", "settled", "kind", "text", "paced", "joined", "accepted", "firstEvent", "firstDelta",
    "firstShown", "lastDelta", "ended", "felt", "build", "day", "entries", "before", "fault", "open",
    "turn",
  ]

  /// The raw values of the records' enums.
  private let names: Set<String> = [
    "opening", "streaming", "settling", "other", "unknown", "upTo12", "upTo50", "upTo200", "upTo1000",
    "more", "settled", "superseded", "failed", "codex", "claude", "b4", "agentProtocol", "completed",
    "cancelled", "delta", "reread", "none", "gap", "epochChange", "repair", "snapshotOvertaken",
    "readOvertaken", "staleRead", "liveTextCut", "stall", "phase", "fault", "open", "turn",
  ]

  /// A report at every cap, with every count and time as long as any will be. A moment holds the mix of
  /// entries a busy minute has: its turns are at most twenty that run and those that ended in it.
  private func full() -> InUseReport {
    let long = 999_999_999
    var spread = Spread()
    spread.counts = Array(repeating: long, count: Spread.ends.count + 1)
    spread.total = 9_999_999_999_999
    spread.beyond = 9_999_999_999_999
    let bands = SizeBand.allCases.filter { $0 != .unknown }
    let stalls = StallPhase.allCases.filter { $0 != .unknown }.flatMap { phase in
      bands.map { StallSummary(phase: phase, size: $0, wall: spread, cpu: spread) }
    }
    let open = OpenRecord(
      size: .upTo1000, prepared: true, first: true, outcome: .superseded, interrupted: true,
      draftSaved: long, read: long, draftRead: long, published: long, settled: long)
    let turn = TurnRecord(
      kind: .agentProtocol, outcome: .completed, text: .reread, paced: true, joined: true,
      interrupted: true, accepted: long, firstEvent: long, firstDelta: long, firstShown: long,
      lastDelta: long, ended: long)
    let faults = InUseReport.Faults(
      gaps: long, eventsMissed: long, epochChanges: long, repairs: long, liveTextCut: long,
      readsOvertaken: long, staleReadsRefused: long, snapshotsOvertaken: long,
      endBursts: .init(count: long, sum: long, largest: long), reads: long, snapshots: long, turns: long)
    var report = InUseReport(platform: .mac)
    for number in 1...InUseReport.maximumBuilds {
      report.builds.append(
        InUseReport.Build(
          id: id(number, debug: number == 1), firstDay: 20_261_231, faults: faults, stalls: stalls,
          opens: Array(repeating: open, count: InUseReport.maximumRecords),
          turns: Array(repeating: turn, count: InUseReport.maximumRecords)))
    }
    let entries = (0..<SlowMoment.maximumEntries).map { index -> SlowMoment.Entry in
      switch index % 20 {
      case 0: .init(kind: .open, before: long, open: open)
      case 10: .init(kind: .turn, before: long, turn: turn)
      case 1: .init(kind: .fault, before: long, fault: .snapshotOvertaken)
      default:
        .init(kind: .stall, before: long, phase: .streaming, size: .upTo1000, wall: long, cpu: long)
      }
    }
    for _ in 0..<InUseReport.maximumMoments {
      report.felt.append(SlowMoment(build: id(9), day: 20_261_231, entries: entries))
    }
    return report
  }

  @Test func everyStringIsAnEnumOrTheBinary() throws {
    let build = id(1)
    var report = InUseReport(platform: .mac)
    var faults = InUseReport.Faults()
    faults.staleReadsRefused = 1
    report.add(faults, to: build, day: 20_261_231)
    let strings: Set<String> = ["mac", "prod", build.binary.uuidString]
    #expect(try strays(in: try #require(report.encoded()), keys: keys, strings: strings) == [])
    let whole = full()
    let binaries = whole.builds.map(\.id.binary.uuidString) + whole.felt.map(\.build.binary.uuidString)
    let known = names.union(binaries).union(["mac", "prod"])
    #expect(try strays(in: try #require(whole.encoded()), keys: keys, strings: known) == [])
    // The control: a type with a free string is caught.
    struct Leaky: Encodable {
      var gaps = 1
      var title = "my thread"
    }
    let leaked = try strays(in: JSONEncoder().encode(Leaky()), keys: keys, strings: strings)
    #expect(leaked.sorted() == ["my thread", "title"])
  }

  @Test func theCapsHold() {
    var report = InUseReport(platform: .mac)
    var last = id(0)
    for number in 1...10_000 {
      last = id(number, debug: number.isMultiple(of: 2))
      report.add(.init(), to: last, day: 20_261_231)
    }
    #expect(report.builds.count == 4)
    #expect(report.builds.filter(\.id.debug).count == 1)
    #expect(report.builds.last?.id == last)
    #expect(report.builds.map(\.id.number) == [9_995, 9_997, 9_999, 10_000])
  }

  @Test func aBuildUsedAgainIsTheNewestAndKeepsItsFirstDay() {
    var report = InUseReport(platform: .ios)
    let (a, b) = (id(1), id(2))
    var one = InUseReport.Faults()
    one.gaps = 1
    report.add(one, to: a, day: 20_261_230)
    report.add(one, to: b, day: 20_261_231)
    report.add(one, to: a, day: 20_270_101)
    #expect(report.builds.map(\.id) == [b, a])
    #expect(report.build(a)?.firstDay == 20_261_230 && report.build(a)?.faults.gaps == 2)
    #expect(report.build(before: a)?.id == b)
  }

  @Test func faultsAdd() {
    var total = InUseReport.Faults()
    var more = InUseReport.Faults()
    more.eventsMissed = 3
    more.endBursts = .init(count: 1, sum: 22, largest: 22)
    total.add(more)
    #expect(total.staleReadsRefused == nil)
    more.staleReadsRefused = 0
    more.endBursts = .init(count: 1, sum: 5, largest: 5)
    total.add(more)
    #expect(total.eventsMissed == 6 && total.staleReadsRefused == 0)
    #expect(total.endBursts == .init(count: 2, sum: 27, largest: 22))
  }

  @Test(arguments: [nil, "", "not json", #"{"schema":2,"platform":"mac","builds":[]}"#] as [String?])
  func unreadableDataIsAnEmptyReport(_ text: String?) {
    #expect(InUseReport.load(from: text.map { Data($0.utf8) }) == InUseReport())
  }

  /// A later pull request adds counters without losing the baseline, and a later flavour is no error.
  @Test func missingCountersAreZeroAndUnknownNamesAreUnknown() {
    let text = """
      {"schema":1,"platform":"watch","builds":[{"firstDay":20261231,"faults":{"gaps":2},"id":
      {"major":0,"minor":1,"patch":6,"number":1,"flavor":"staging","debug":false,
      "binary":"5E3C9C0E-6C0B-4B0E-9B0B-2F6F3F1D7A11"}}]}
      """
    let report = InUseReport.load(from: Data(text.utf8))
    #expect(report.platform == .unknown)
    #expect(report.builds.first?.id.flavor == .unknown)
    #expect(report.builds.first?.faults.gaps == 2)
    #expect(report.builds.first?.faults.reads == 0)
    #expect(report.builds.first?.faults.staleReadsRefused == nil)
  }

  @Test func aSpanFallsInTheBucketItEndsIn() {
    var spread = Spread()
    for microseconds in [0, 8_000, 8_001, 16_700, 16_701, 1_000_000, 1_000_001] { spread.add(microseconds) }
    #expect(spread.counts == [2, 2, 1, 0, 0, 0, 0, 1, 1])
    #expect(spread.total == 2_049_403)
    #expect(spread.beyond == 1 + 983_300 + 983_301)
  }

  @Test func sizesAreBands() {
    let bands: [SizeBand] = [
      .upTo12, .upTo12, .upTo50, .upTo50, .upTo200, .upTo200, .upTo1000, .upTo1000, .more,
    ]
    #expect([0, 12, 13, 50, 51, 200, 201, 1_000, 1_001].map { SizeBand.of($0) } == bands)
  }

  @Test func theFirstPhaseThatHoldsWins() {
    func phase(_ opening: Bool, _ streaming: Bool, _ ended: Duration?) -> StallPhase {
      .of(isOpening: opening, isStreaming: streaming, sinceTurnEnded: ended)
    }
    #expect(phase(true, true, .zero) == .opening)
    #expect(phase(false, true, .zero) == .streaming)
    #expect(phase(false, false, .milliseconds(1_499)) == .settling)
    #expect(phase(false, false, .milliseconds(1_500)) == .other)
    #expect(phase(false, false, nil) == .other)
  }

  @Test func aWaitIsSinceTheLastStageSeen() {
    let record = OpenRecord(size: .upTo12, read: 200_000, published: 230_000, settled: 235_000)
    let waits = OpenRecord.Stage.allCases.map { record.wait($0) }
    #expect(waits == [nil, 200_000, nil, 30_000, 5_000])
  }

  @Test func theRecordCapsHold() {
    var report = InUseReport(platform: .mac)
    let build = id(1)
    for number in 1...10_000 {
      var gathered = InUseReport.Gathered()
      gathered.opens = [OpenRecord(size: .upTo12, settled: number)]
      gathered.turns = [TurnRecord(kind: .codex, ended: number)]
      gathered.felt = [SlowMoment(build: build, day: number, entries: [])]
      gathered.stalls = [StallSummary(phase: .other, size: .upTo12)]
      gathered.stalls[0].wall.add(1)
      report.add(gathered: gathered, to: build, day: 20_261_231)
    }
    let newest: [Int?] = (9_901...10_000).map { $0 }
    #expect(report.builds[0].opens.map(\.settled) == newest)
    #expect(report.builds[0].turns.map(\.ended) == newest)
    #expect(report.felt.map(\.day) == Array(9_991...10_000))
    // One summary for each phase and band, however often it is added.
    #expect(report.builds[0].stalls.count == 1)
    #expect(report.builds[0].stalls[0].wall.counts[0] == 10_000)
  }

  @Test func summariesOfOnePhaseAndSizeMerge() {
    func summary(_ size: SizeBand, wall: Int, cpu: Int) -> StallSummary {
      var summary = StallSummary(phase: .streaming, size: size)
      summary.wall.add(wall)
      summary.cpu.add(cpu)
      return summary
    }
    var stalls: [StallSummary] = []
    stalls.add(summary(.upTo200, wall: 20_000, cpu: 5_000))
    stalls.add(summary(.upTo200, wall: 300_000, cpu: 18_000))
    stalls.add(summary(.more, wall: 9_000, cpu: 1_000))
    #expect(stalls.map(\.size) == [.upTo200, .more])
    #expect(stalls[0].wall.counts == [0, 0, 1, 0, 0, 0, 1, 0, 0])
    #expect(stalls[0].wall.total == 320_000 && stalls[0].wall.beyond == 286_600)
    #expect(stalls[0].cpu.counts == [1, 0, 1, 0, 0, 0, 0, 0, 0])
    #expect(stalls[0].cpu.total == 23_000 && stalls[0].cpu.beyond == 1_300)
    #expect(stalls[1] == summary(.more, wall: 9_000, cpu: 1_000))
  }

  /// Whatever is gathered is written: none of it is taken for nothing.
  @Test func onlyNothingGatheredIsEmpty() {
    var faults = InUseReport.Faults()
    faults.staleReadsRefused = 0  // measured, and none
    let gathered: [InUseReport.Gathered] = [
      .init(faults: faults), .init(stalls: [StallSummary(phase: .other, size: .upTo12)]),
      .init(opens: [OpenRecord()]), .init(turns: [TurnRecord(kind: .codex)]),
      .init(felt: [SlowMoment(build: id(1), day: 20_261_231, entries: [])]),
    ]
    #expect(InUseReport.Gathered().isEmpty)
    #expect(gathered.map(\.isEmpty) == [false, false, false, false, false])
  }

  /// Step 3's report, written before there was a meter.
  @Test func aReportFromBeforeTheMeterKeepsItsCounts() {
    let text = """
      {"schema":1,"platform":"mac","builds":[{"firstDay":20261231,"faults":{"gaps":2},"id":
      {"major":0,"minor":1,"patch":6,"number":1,"flavor":"prod","debug":false,
      "binary":"5E3C9C0E-6C0B-4B0E-9B0B-2F6F3F1D7A11"}}]}
      """
    let report = InUseReport.load(from: Data(text.utf8))
    #expect(report.builds.first?.faults.gaps == 2)
    #expect(report.builds.first?.opens.isEmpty == true && report.felt.isEmpty)
  }

  /// A later build may name a new phase or count by other buckets.
  @Test func recordsOfALaterBuildStillRead() throws {
    let text = """
      {"schema":1,"builds":[{"stalls":[{"phase":"scrolling","size":"upTo12",
      "wall":{"counts":[1,2],"total":3,"beyond":4}}],"opens":[{}],"turns":[{"text":"spoken"}]}],
      "felt":[{"entries":[{"kind":"sound"}]}]}
      """
    let report = InUseReport.load(from: Data(text.utf8))
    let build = try #require(report.builds.first)
    #expect(build.stalls == [StallSummary(phase: .unknown, size: .upTo12)])
    #expect(build.opens == [OpenRecord()])
    #expect(build.turns == [TurnRecord(kind: .unknown, text: .unknown)])
    #expect(
      report.felt == [SlowMoment(build: .unknown, day: 0, entries: [.init(kind: .unknown, before: 0)])])
  }

  @Test func aFullReportReadsBackWhole() {
    let whole = full()
    #expect(InUseReport.load(from: whole.encoded()) == whole)
  }

  /// Preferences are read whole at launch: a full report stays well under a megabyte.
  @Test func aFullReportIsSmall() throws {
    let data = try #require(full().encoded())
    print("A full report is \(data.count) bytes")  // for the gate record
    #expect(data.count < 1_000_000, "\(data.count) bytes")
  }

  @Test func aBuildThatLacksEveryFieldStillReads() {
    let report = InUseReport.load(from: Data(#"{"schema":1,"builds":[{}]}"#.utf8))
    #expect(report.platform == .current)
    #expect(report.builds == [InUseReport.Build(id: .unknown, firstDay: 0, faults: InUseReport.Faults())])
  }

  @Test func theBinaryIsReadFromItsLoadCommands() throws {
    let uuid = try #require(UUID(uuidString: "5E3C9C0E-6C0B-4B0E-9B0B-2F6F3F1D7A11"))
    // mach_header_64, one 16-byte command to step over, then LC_UUID (0x1b, 24 bytes).
    var words: [UInt32] = [0xfeed_facf, 0x0100_000c, 0, 2, 2, 40, 0, 0, 0x2a, 16, 0, 0, 0x1b, 24]
    words += (0..<4).map { index in
      withUnsafeBytes(of: uuid.uuid) { $0.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self) }
    }
    words.withUnsafeBytes { bytes in
      #expect(BuildIdentity.binaryUUID(header: bytes.baseAddress!) == uuid)
    }
    words[4] = 1  // ncmds: only the first command
    words.withUnsafeBytes { bytes in
      #expect(BuildIdentity.binaryUUID(header: bytes.baseAddress!) == nil)
    }
  }

  @Test func thisBinaryHasAnIdentity() {
    let here = BuildIdentity.current(flavor: .beta)
    #expect(here == BuildIdentity.current(flavor: .beta))
    #expect(here.binary.uuidString != "00000000-0000-0000-0000-000000000000")
    #expect(here.flavor == .beta)
  }

  @Test func theDayIsANumber() throws {
    let date = Date(timeIntervalSince1970: 1_798_675_200)  // 2026-12-31T00:00:00Z
    #expect(BuildIdentity.day(date, in: try #require(TimeZone(identifier: "UTC"))) == 20_261_231)
  }
}
