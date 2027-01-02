import AppKit
import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite struct InUseSectionTests {
  private let labels = [
    "Event gaps", "Epoch changes", "Repairs", "Snapshots overtaken", "Reads overtaken",
    "Stale reads refused", "Live text cut", "Text left at a turn's end",
  ]

  @Test func nothingSampledIsNotMeasured() {
    for faults in [nil, InUseReport.Faults()] {
      let facts = InUseSection.facts(faults, coordinatorVersion: "0.1.5")
      #expect(facts.map(\.label) == labels)
      #expect(facts.allSatisfy { $0.value == "Not measured" })
    }
  }

  @Test func countsAreGivenWithTheirSamples() {
    var faults = InUseReport.Faults()
    faults.snapshots = 14
    faults.reads = 210
    faults.turns = 80
    #expect(
      InUseSection.facts(faults, coordinatorVersion: "0.1.5").map(\.value) == [
        "None in 14 snapshots", "None in 14 snapshots", "None in 14 snapshots", "None in 14 snapshots",
        "None in 210 reads", "Not measured", "None in 80 turns", "None in 80 turns",
      ])
    faults.gaps = 2
    faults.eventsMissed = 5
    faults.epochChanges = 1
    faults.repairs = 3
    faults.snapshotsOvertaken = 1
    faults.readsOvertaken = 4
    faults.staleReadsRefused = 1
    faults.liveTextCut = 2
    faults.endBursts = .init(count: 3, sum: 140, largest: 90)
    #expect(
      InUseSection.facts(faults, coordinatorVersion: "0.1.5").map(\.value) == [
        "2 in 14 snapshots, 5 events missed, coordinator 0.1.5", "1 in 14 snapshots", "3 in 14 snapshots",
        "1 in 14 snapshots", "4 in 210 reads", "1 in 210 reads", "2 in 80 turns",
        "3 in 80 turns, 140 characters, 90 at most",
      ])
  }

  @Test func oneIsSingular() {
    var faults = InUseReport.Faults()
    (faults.snapshots, faults.reads, faults.turns) = (1, 1, 1)
    (faults.gaps, faults.eventsMissed) = (1, 1)
    faults.endBursts = .init(count: 1, sum: 1, largest: 1)
    let values = InUseSection.facts(faults, coordinatorVersion: nil).map(\.value)
    #expect(values[0] == "1 in 1 snapshot, 1 event missed")
    #expect(values[4] == "None in 1 read")
    #expect(values[7] == "1 in 1 turn, 1 character, 1 at most")
  }

  @Test func aBuildIsNamedByItsBinary() throws {
    var id = BuildIdentity(
      major: 0, minor: 1, patch: 6, number: 1,
      binary: try #require(UUID(uuidString: "5E3C9C0E-6C0B-4B0E-9B0B-2F6F3F1D7A11")), flavor: .prod,
      debug: false)
    #expect(InUseSection.title(id) == "0.1.6 (1), prod, 5E3C9C0E")
    id.debug = true
    #expect(InUseSection.title(id) == "0.1.6 (1), prod, debug, 5E3C9C0E")
  }

  @Test func timesAndSamplesAreGivenPlainly() {
    #expect(
      [400, 9_900, 10_000, 340_000, 1_000_000, 2_340_000].map(InUseSection.time) == [
        "0.4 ms", "9.9 ms", "10 ms", "340 ms", "1.0 s", "2.3 s",
      ])
    // One that rounds up to the next unit is given in it.
    #expect([9_960, 999_600].map(InUseSection.time) == ["10 ms", "1.0 s"])
    let samples = (1...20).map { $0 * 10_000 }
    #expect(InUseSection.summary([]) == "Not measured")
    #expect(InUseSection.summary([40_000]) == "median 40 ms, worst 40 ms, 1 sample")
    // Under 20 samples a 95th percentile is only the worst by another name.
    #expect(InUseSection.summary(Array(samples.dropLast())) == "median 100 ms, worst 190 ms, 19 samples")
    #expect(
      InUseSection.summary(samples.reversed()) == "median 100 ms, 95th 190 ms, worst 200 ms, 20 samples")
  }

  @Test func stallsAreGivenByPhaseThenSize() {
    var streaming = StallSummary(phase: .streaming, size: .upTo200)
    for _ in 0..<10 { streaming.wall.add(5_000) }
    streaming.wall.add(116_700)
    streaming.cpu.add(26_700)
    var opening = StallSummary(phase: .opening, size: .more)
    opening.wall.add(2_000_000)
    opening.cpu.add(1_000)
    var quiet = StallSummary(phase: .other, size: .upTo12)
    quiet.wall.add(1_000)
    #expect(
      InUseSection.stallFacts([quiet, streaming, opening]) == [
        .init(
          label: "Opening, over 1000 items",
          value: "1 of 1 over 16.7 ms, 2.0 s beyond, CPU 0.0 ms beyond, worst over 1.0 s"),
        .init(
          label: "Streaming, up to 200 items",
          value: "1 of 11 over 16.7 ms, 100 ms beyond, CPU 10 ms beyond, worst up to 250 ms"),
        .init(label: "Otherwise, up to 12 items", value: "None of 1 over 16.7 ms"),
      ])
    #expect(InUseSection.stallFacts([]) == [.init(label: "Main thread", value: "Not measured")])
  }

  /// A later build's size band keeps its stalls on the page. A phase nobody can name says nothing.
  @Test func stallsOfAnUnknownSizeAreShown() {
    var unsized = StallSummary(phase: .other, size: .unknown)
    unsized.wall.add(20_000)
    var unnamed = StallSummary(phase: .unknown, size: .upTo12)
    unnamed.wall.add(20_000)
    #expect(
      InUseSection.stallFacts([unsized, unnamed]) == [
        .init(
          label: "Otherwise, size unknown",
          value: "1 of 1 over 16.7 ms, 3.3 ms beyond, CPU 0.0 ms beyond, worst up to 33 ms")
      ])
  }

  @Test func interruptedRecordsAreLeftOut() {
    let settled = OpenRecord(
      size: .upTo12, outcome: .settled, draftSaved: 10_000, read: 210_000, draftRead: 240_000,
      published: 240_000, settled: 290_000)
    var asleep = settled
    asleep.interrupted = true
    asleep.settled = 9_000_000_000
    let gone = OpenRecord(outcome: .superseded)
    let facts = InUseSection.openFacts([settled, asleep, gone])
    #expect(
      facts.map(\.label) == [
        "Opening a thread", "Saving the last draft", "Reading the thread", "Reading its draft", "Drawing it",
      ])
    #expect(facts.map(\.value) == [290, 10, 200, 30, 50].map { "median \($0) ms, worst \($0) ms, 1 sample" })
  }

  @Test func onlyNewTurnsAreSummed() {
    let turn = TurnRecord(
      kind: .codex, outcome: .completed, text: .delta, accepted: 50_000, firstEvent: 450_000,
      firstDelta: 500_000, firstShown: 516_000, ended: 900_000)
    var joined = turn
    joined.joined = true
    var early = turn
    early.firstEvent = 20_000  // before the answer to the send: no wait, never a negative one
    let facts = InUseSection.turnFacts([turn, joined, early])
    #expect(facts.map(\.label) == ["Send to accepted", "Accepted to first event", "First text to shown"])
    #expect(
      facts.map(\.value) == [
        "median 50 ms, worst 50 ms, 2 samples", "median 0.0 ms, worst 400 ms, 2 samples",
        "median 16 ms, worst 16 ms, 2 samples",
      ])
  }

  @Test func aMomentSaysWhereToLook() {
    let build = BuildIdentity.current(flavor: .prod)
    let slow = SlowMoment(
      build: build, day: 20_261_231,
      entries: [
        .init(kind: .stall, before: 9, phase: .streaming, wall: 40_000),
        .init(kind: .stall, before: 5, phase: .opening, wall: 320_000),
        .init(kind: .fault, before: 1, fault: .gap),
      ])
    let clean = SlowMoment(build: build, day: 20_270_102, entries: [])
    #expect(
      InUseSection.momentFacts([slow, clean]) == [
        .init(label: "2027-01-02", value: "No stall on the main thread"),
        .init(label: "2026-12-31", value: "2 stalls, worst 320 ms while opening, 1 fault"),
      ])
    #expect(InUseSection.momentFacts([]) == [])
    let repaired = SlowMoment(
      build: build, day: 20_270_102,
      entries: [.init(kind: .fault, before: 2, fault: .gap), .init(kind: .fault, before: 1, fault: .repair)])
    #expect(InUseSection.momentFacts([repaired]).map(\.value) == ["No stall on the main thread, 2 faults"])
    // Two moments of one day give two facts, under one label.
    #expect(InUseSection.momentFacts([clean, clean]).map(\.label) == ["2027-01-02", "2027-01-02"])
  }

  /// With nothing counted yet only "That felt slow" can be pressed. It needs no coordinator, and Import
  /// Session in the other window, which holds every command back, does not hold it.
  @Test @MainActor func theButtonKeepsTheMomentAndSaysSo() async throws {
    let model = WorkspaceModel(
      transportProvider: { throw CancellationError() }, preferences: InMemoryPreferences())
    model.importBrowser = ImportBrowser(workspace: model, accountID: "user")
    try #require(model.availability(of: .feltSlow, target: .workspace) != .available)
    var heard: [String] = []
    model.announce = { heard.append($0) }
    let screen = HostedScreen(InUseSection(model: model), size: CGSize(width: 600, height: 900))
    defer { screen.close() }
    func button(_ label: String) -> HostedScreen.Element? {
      screen.elements.first { $0.role == .button && $0.label == label }
    }
    try await screen.until("the buttons") { button("Clear") != nil }
    #expect(
      ["That felt slow", "Copy", "Clear"].map { button($0)?.enabled } == [true, false, false])
    _ = button("That felt slow")?.object.accessibilityPerformPress?()
    try await screen.until("there is something to copy") { button("Copy")?.enabled == true }
    #expect(button("Clear")?.enabled == true)
    #expect(model.inUse.report().felt.count == 1)
    #expect(heard == [InUseRecorder.keptWords])
  }

  /// The numbers matter most when the link is broken, so the section needs no coordinator. It reads
  /// once: the page does not follow a stream.
  @Test @MainActor func theSectionShowsWithoutACoordinatorAndReadsOnce() async throws {
    let preferences = CountingPreferences()
    let model = WorkspaceModel(transportProvider: { throw CancellationError() }, preferences: preferences)
    let window = SnapshotWindow(rootView: DiagnosticsView(model: model), untitled: true)
    defer { window.close() }
    try await waitUntil("the section read its numbers") { preferences.reads(of: "inUse") == 1 }
    try #require(model.diagnostics == nil)
    model.inUse.turnEnded()
    window.host.layoutSubtreeIfNeeded()
    await Task.yield()
    #expect(preferences.reads(of: "inUse") == 1)
  }
}
