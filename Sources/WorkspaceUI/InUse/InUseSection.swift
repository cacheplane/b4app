import Foundation
import SwiftUI

/// Diagnostics' numbers from use: this build's counts and times and the build's before it, as they stood
/// when the page opened, and the minutes the owner said felt slow. It needs no coordinator, and it does
/// not follow a stream: the recorder is read once as the section appears and once after each of its
/// buttons that changes the report, never in `body`.
struct InUseSection: View {
  let model: WorkspaceModel
  @State private var shown: Shown?

  /// What the recorder said, and which build this is.
  private struct Shown {
    var report: InUseReport
    var thisBuild: BuildIdentity
  }

  var body: some View {
    VStack(alignment: .leading, spacing: LLA.Space.xl) {
      LLASectionHead("On this device")
      if let shown {
        build(
          "This build", shown.thisBuild, shown.report.build(shown.thisBuild),
          coordinatorVersion: model.diagnostics?.coordinator.version)
        if let before = shown.report.build(before: shown.thisBuild) {
          // The coordinator running now says nothing of what that build talked to.
          build("The build before", before.id, before, coordinatorVersion: nil)
        }
      }
      if let felt = shown?.report.felt, !felt.isEmpty {
        VStack(alignment: .leading, spacing: LLA.Space.s) {
          heading("Slow moments")
          LLAFacts { rows(Self.momentFacts(felt)) }
        }
      }
      // Three in a row are wider than a phone at the larger text sizes.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: LLA.Space.s) { buttons }
        VStack(alignment: .leading, spacing: LLA.Space.s) { buttons }
      }
      .buttonStyle(.llaOutline)
      Text("Kept on this device. The app never sends it. Stalls are the main thread\u{2019}s only.")
        .llaSmallMuted().fixedSize(horizontal: false, vertical: true)
    }
    .onAppear { read() }
  }

  /// "That felt slow" is never disabled: on a fresh install there is no build yet.
  @ViewBuilder private var buttons: some View {
    let isEmpty = shown?.report.builds.isEmpty ?? true
    // Not by the command, which the Mac refuses, as it does every command, while Import Session is open
    // in the other window.
    Button("That felt slow") {
      model.inUse.keepMoment()
      model.announce(InUseRecorder.keptWords)
      read()
    }
    Button("Copy") {
      if let json = model.inUse.storedJSON() { Clipboard.copy(json) }
    }
    .disabled(isEmpty)
    Button("Clear") {
      model.inUse.clear()
      read()
    }
    .disabled(isEmpty)
  }

  private func read() {
    shown = Shown(report: model.inUse.report(), thisBuild: model.inUse.identity(model.inUse.flavor))
  }

  private func build(
    _ name: String, _ id: BuildIdentity, _ build: InUseReport.Build?, coordinatorVersion: String?
  ) -> some View {
    VStack(alignment: .leading, spacing: LLA.Space.s) {
      heading(name)
      Text(Self.title(id)).llaSmallMuted().textSelection(.enabled)
      LLAFacts {
        rows(
          Self.facts(build?.faults, coordinatorVersion: coordinatorVersion)
            + Self.stallFacts(build?.stalls ?? []) + Self.openFacts(build?.opens ?? [])
            + Self.turnFacts(build?.turns ?? []))
      }
    }
  }

  private func heading(_ name: String) -> some View {
    Text(name).font(LLAFont.bodyStrong).foregroundStyle(LLA.Color.ink).accessibilityAddTraits(.isHeader)
  }

  /// By position: two moments of one day have one label.
  private func rows(_ facts: [Fact]) -> some View {
    ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
      LLAFact(fact.label) { Text(fact.value).llaSmall().textSelection(.enabled) }
    }
  }

  // MARK: - Words

  struct Fact: Equatable {
    var label: String
    var value: String
  }

  /// Each counter with what it is out of. One that nothing could have counted reads "Not measured",
  /// never as none.
  static func facts(_ faults: InUseReport.Faults?, coordinatorVersion: String?) -> [Fact] {
    let faults = faults ?? InUseReport.Faults()
    func outOf(_ count: Int?, _ samples: Int, _ sample: String) -> String {
      guard let count, count > 0 || samples > 0 else { return "Not measured" }
      return "\(count == 0 ? "None" : "\(count)") in \(counted(samples, sample))"
    }

    var gaps = outOf(faults.gaps, faults.snapshots, "snapshot")
    if faults.gaps > 0 {
      gaps += ", \(counted(faults.eventsMissed, "event")) missed"
      if let coordinatorVersion { gaps += ", coordinator \(coordinatorVersion)" }
    }
    let bursts = faults.endBursts
    var leftAtEnd = outOf(bursts.count, faults.turns, "turn")
    if bursts.count > 0 {
      leftAtEnd += ", \(counted(bursts.sum, "character")), \(bursts.largest) at most"
    }
    return [
      Fact(label: "Event gaps", value: gaps),
      Fact(label: "Epoch changes", value: outOf(faults.epochChanges, faults.snapshots, "snapshot")),
      Fact(label: "Repairs", value: outOf(faults.repairs, faults.snapshots, "snapshot")),
      Fact(
        label: "Snapshots overtaken", value: outOf(faults.snapshotsOvertaken, faults.snapshots, "snapshot")),
      Fact(label: "Reads overtaken", value: outOf(faults.readsOvertaken, faults.reads, "read")),
      Fact(label: "Stale reads refused", value: outOf(faults.staleReadsRefused, faults.reads, "read")),
      Fact(label: "Live text cut", value: outOf(faults.liveTextCut, faults.turns, "turn")),
      Fact(label: "Text left at a turn's end", value: leftAtEnd),
    ]
  }

  /// How often the main thread was held for longer than a frame, by what the app was doing and then by
  /// the open thread's size. The worst is the end of its bucket, since the report keeps no single span.
  static func stallFacts(_ stalls: [StallSummary]) -> [Fact] {
    var facts: [Fact] = []
    for phase in StallPhase.allCases {
      for size in SizeBand.allCases {
        guard let phaseName = name(phase),
          let stall = stalls.first(where: { $0.phase == phase && $0.size == size }),
          let held = spans(of: stall)
        else { continue }
        facts.append(Fact(label: "\(phaseName), \(name(size))", value: held))
      }
    }
    return facts.isEmpty ? [Fact(label: "Main thread", value: "Not measured")] : facts
  }

  /// Nil when it holds no span.
  private static func spans(of stall: StallSummary) -> String? {
    let counts = stall.wall.counts
    let all = counts.reduce(0, +)
    guard all > 0 else { return nil }
    let firstOver = Spread.ends.count(where: { $0 <= Spread.frame })
    let over = counts[firstOver...].reduce(0, +)
    guard over > 0, let worst = counts.lastIndex(where: { $0 > 0 }) else {
      return "None of \(all) over 16.7 ms"
    }
    let end =
      worst < Spread.ends.count
      ? "up to \(time(Spread.ends[worst]))" : "over \(time(Spread.ends[Spread.ends.count - 1]))"
    return "\(over) of \(all) over 16.7 ms, \(time(stall.wall.beyond)) beyond, "
      + "CPU \(time(stall.cpu.beyond)) beyond, worst \(end)"
  }

  private static func name(_ phase: StallPhase) -> String? {
    switch phase {
    case .opening: "Opening"
    case .streaming: "Streaming"
    case .settling: "Settling"
    case .other: "Otherwise"
    case .unknown: nil
    }
  }

  private static func name(_ size: SizeBand) -> String {
    switch size {
    case .upTo12: "up to 12 items"
    case .upTo50: "up to 50 items"
    case .upTo200: "up to 200 items"
    case .upTo1000: "up to 1000 items"
    case .more: "over 1000 items"
    case .unknown: "size unknown"
    }
  }

  /// The opens that settled while the app was seen, in all and by stage.
  static func openFacts(_ opens: [OpenRecord]) -> [Fact] {
    let settled = opens.filter { $0.outcome == .settled && !$0.interrupted }
    func wait(_ stage: OpenRecord.Stage) -> String { summary(settled.compactMap { $0.wait(stage) }) }
    return [
      Fact(label: "Opening a thread", value: summary(settled.compactMap(\.settled))),
      Fact(label: "Saving the last draft", value: wait(.draftSaved)),
      Fact(label: "Reading the thread", value: wait(.read)),
      Fact(label: "Reading its draft", value: wait(.draftRead)),
      Fact(label: "Drawing it", value: wait(.settled)),
    ]
  }

  /// The turns that a message of the owner's started while the app was seen. A stage that came before
  /// the one it is measured from was no wait.
  static func turnFacts(_ turns: [TurnRecord]) -> [Fact] {
    let new = turns.filter { !$0.joined && !$0.interrupted }
    func wait(from start: (TurnRecord) -> Int?, to end: (TurnRecord) -> Int?) -> String {
      summary(
        new.compactMap { turn in
          guard let from = start(turn), let to = end(turn) else { return nil }
          return max(0, to - from)
        })
    }
    return [
      Fact(label: "Send to accepted", value: summary(new.compactMap(\.accepted))),
      Fact(label: "Accepted to first event", value: wait(from: \.accepted, to: \.firstEvent)),
      Fact(label: "First text to shown", value: wait(from: \.firstDelta, to: \.firstShown)),
    ]
  }

  /// Newest first: the day, its stalls with the longest of them, and its faults. What was running then is
  /// only in what Copy gives.
  static func momentFacts(_ moments: [SlowMoment]) -> [Fact] {
    moments.reversed().map { moment in
      let stalls = moment.entries.filter { $0.kind == .stall }
      let faults = moment.entries.count(where: { $0.kind == .fault })
      var value = "No stall on the main thread"
      if let worst = stalls.max(by: { ($0.wall ?? 0) < ($1.wall ?? 0) }) {
        value = "\(counted(stalls.count, "stall")), worst \(time(worst.wall ?? 0))"
        switch worst.phase {
        case .opening: value += " while opening"
        case .streaming: value += " while streaming"
        case .settling: value += " while settling"
        case .other, .unknown, nil: break
        }
      }
      if faults > 0 { value += ", \(counted(faults, "fault"))" }
      return Fact(label: day(moment.day), value: value)
    }
  }

  /// "2026-12-31" from 20261231.
  private static func day(_ number: Int) -> String {
    String(format: "%04d-%02d-%02d", number / 10_000, number / 100 % 100, number % 100)
  }

  /// The median, the 95th percentile from 20 samples on (under that it is only the worst by another
  /// name) and the worst, each one of the samples: the nearest rank.
  static func summary(_ samples: [Int]) -> String {
    guard !samples.isEmpty else { return "Not measured" }
    let sorted = samples.sorted()
    func percentile(_ percent: Int) -> String {
      time(sorted[(sorted.count * percent + 99) / 100 - 1])
    }
    var parts = ["median \(percentile(50))"]
    if sorted.count >= 20 { parts.append("95th \(percentile(95))") }
    parts += ["worst \(percentile(100))", counted(sorted.count, "sample")]
    return parts.joined(separator: ", ")
  }

  /// "0.4 ms", "340 ms", "2.3 s": a tenth under 10 ms and from a second on.
  static func time(_ microseconds: Int) -> String {
    func tenths(_ count: Int) -> String { "\(count / 10).\(count % 10)" }
    let tenthsOfMilliseconds = (microseconds + 50) / 100
    if tenthsOfMilliseconds < 100 { return "\(tenths(tenthsOfMilliseconds)) ms" }
    let milliseconds = (microseconds + 500) / 1_000
    if milliseconds < 1_000 { return "\(milliseconds) ms" }
    return "\(tenths((microseconds + 50_000) / 100_000)) s"
  }

  /// "0.1.6 (1), prod, 5E3C9C0E": the version and number, the flavour, "debug" for a Debug build, and
  /// the start of the binary's UUID, which tells two builds of one number apart.
  static func title(_ id: BuildIdentity) -> String {
    var parts = ["\(id.major).\(id.minor).\(id.patch) (\(id.number))", id.flavor.rawValue]
    if id.debug { parts.append("debug") }
    parts.append(String(id.binary.uuidString.prefix(8)))
    return parts.joined(separator: ", ")
  }

  /// "1 snapshot", "14 snapshots".
  private static func counted(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
  }
}
