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
