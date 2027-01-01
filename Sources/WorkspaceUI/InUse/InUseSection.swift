import SwiftUI

/// Diagnostics' numbers from use: this build's counts and the build's before it, as they stood when
/// the page opened. It needs no coordinator, and it does not follow a stream: the recorder is read
/// once as the section appears and once after Clear, never in `body`.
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
          "This build", shown.thisBuild, shown.report.build(shown.thisBuild)?.faults,
          coordinatorVersion: model.diagnostics?.coordinator.version)
        if let before = shown.report.build(before: shown.thisBuild) {
          // The coordinator running now says nothing of what that build talked to.
          build("The build before", before.id, before.faults, coordinatorVersion: nil)
        }
      }
      HStack(spacing: LLA.Space.s) {
        Button("Copy") {
          if let json = model.inUse.storedJSON() { Clipboard.copy(json) }
        }
        Button("Clear") {
          model.inUse.clear()
          read()
        }
      }
      .buttonStyle(.llaOutline)
      .disabled(shown?.report.builds.isEmpty ?? true)
      Text("Kept on this device. The app never sends it.")
        .llaSmallMuted().fixedSize(horizontal: false, vertical: true)
    }
    .onAppear { read() }
  }

  private func read() {
    shown = Shown(report: model.inUse.report(), thisBuild: model.inUse.identity(model.inUse.flavor))
  }

  private func build(
    _ name: String, _ id: BuildIdentity, _ faults: InUseReport.Faults?, coordinatorVersion: String?
  ) -> some View {
    VStack(alignment: .leading, spacing: LLA.Space.s) {
      Text(name).font(LLAFont.bodyStrong).foregroundStyle(LLA.Color.ink).accessibilityAddTraits(.isHeader)
      Text(Self.title(id)).llaSmallMuted().textSelection(.enabled)
      LLAFacts {
        ForEach(Self.facts(faults, coordinatorVersion: coordinatorVersion), id: \.label) { fact in
          LLAFact(fact.label) { Text(fact.value).llaSmall().textSelection(.enabled) }
        }
      }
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
