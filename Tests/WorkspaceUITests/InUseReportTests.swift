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
    "reads", "snapshots", "turns",
  ]

  @Test func everyStringIsAnEnumOrTheBinary() throws {
    let build = id(1)
    var report = InUseReport(platform: .mac)
    var faults = InUseReport.Faults()
    faults.staleReadsRefused = 1
    report.add(faults, to: build, day: 20_261_231)
    let strings: Set<String> = ["mac", "prod", build.binary.uuidString]
    #expect(try strays(in: try #require(report.encoded()), keys: keys, strings: strings) == [])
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
