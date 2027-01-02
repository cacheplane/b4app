import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// Counts what goes wrong while the app is used, times the opening of each thread and the turn of each
/// message sent, and keeps it all, per build, in this device's preferences (`InUseReport`, whose `Faults`
/// says what each counter means). Nothing here is sent.
///
/// What is not yet written is held in memory and written at most once in `writeInterval`, or at once
/// by `flush`, which the apps call as they quit or go to the background. Not observable: no view
/// redraws for a count.
@MainActor public final class InUseRecorder {
  static let writeInterval: Duration = .seconds(30)

  /// Whose build the counts belong to; `.unknown` until the app sets it. It is read only when the
  /// counts are read or written, so the app may set it after `init`.
  public var flavor: FlavorTag = .unknown
  /// Which build a flavour's counts belong to. Every build a test makes is this one binary, and a Debug
  /// one, of which a report keeps one only, so a test of two builds gives its own.
  var identity: (FlavorTag) -> BuildIdentity = { BuildIdentity.current(flavor: $0) }
  var preferences: any LocalPreferences
  /// False records nothing.
  var isOn = true

  /// What the writes wait on and the spans are timed by. Set it only while no span runs.
  var clock: any Clock<Duration> {
    didSet { elapsed = Self.reader(clock) }
  }
  /// The time on `clock` since it was set.
  private(set) var elapsed: () -> Duration
  /// False while nobody can see the app. What runs then, or begins then, is marked interrupted: the
  /// hours an app was away are no wait of the owner's.
  public var isSeen = true {
    didSet { if !isSeen { interrupt() } }
  }

  // The spans' state; `InUseRecorder+Spans.swift` is its only user. The thread ids are never stored.
  /// The one open that runs, until it settles or ends otherwise.
  var runningOpen: RunningOpen?
  /// How many opens were pressed: the last mark's number.
  var opensPressed = 0
  /// The threads whose detail was published since launch.
  var threadsShown: Set<String> = []
  /// The messages sent whose turns have not ended, oldest first.
  var runningTurns: [RunningTurn] = []

  private var unsaved = InUseReport.Gathered()
  /// The one write that waits, nil while nothing is unsaved.
  private var write: Task<Void, Never>?
  /// The client whose own counts are followed, and how much of them has been added.
  private var followed: (client: WorkspaceClient, added: ClientFaults)?
  /// The events applied since launch, and the item and turn events of each thread. Only compared with
  /// themselves, never stored.
  private var eventsHeard = 0
  private var rowEventsHeard: [String: Int] = [:]

  init(preferences: any LocalPreferences, clock: any Clock<Duration> = ContinuousClock()) {
    self.preferences = preferences
    self.clock = clock
    elapsed = InUseRecorder.reader(clock)
  }

  private static func reader<C: Clock<Duration>>(_ clock: C) -> () -> Duration {
    let start = clock.now
    return { start.duration(to: clock.now) }
  }

  // MARK: - Counting

  /// Takes what the last client still had to give, then follows this one. The client is held until the
  /// next, since its counts are read from it. Another client may never bring the running turns' ends.
  func watch(_ client: WorkspaceClient) {
    collect()
    guard followed?.client !== client else { return }
    followed = (client, ClientFaults())
    interruptTurns()
  }

  /// Adds what the followed client counted since last time.
  func collect() {
    guard let (client, added) = followed else { return }
    let now = client.faults
    guard now != added else { return }
    followed = (client, now)
    count {
      $0.gaps += now.gaps - added.gaps
      $0.eventsMissed += now.eventsMissed - added.eventsMissed
      $0.epochChanges += now.epochChanges - added.epochChanges
    }
  }

  /// Every event the model applies.
  func heard(_ event: AdapterEvent) {
    eventsHeard += 1
    turnEventHeard(event)
    switch event.kind {
    case .messageStarted, .messageCompleted, .toolStarted, .toolCompleted, .turnAcknowledged,
      .turnStateChanged, .turnFinished:
      if let threadId = event.threadId { rowEventsHeard[threadId, default: 0] += 1 }
    default: break
    }
  }

  /// The desync loop took a signal. What the client counted for it is added too. An event may be lost and
  /// the rest wait for the snapshot, so a running turn's times are not the wire's; an open's are its own
  /// read's.
  func repairTaken() {
    collect()
    interruptTurns()
    count { $0.repairs += 1 }
  }

  /// What to give `snapshotAnswered` once the snapshot asked for now has its answer.
  func snapshotAsked() -> Int { eventsHeard }

  func snapshotAnswered(asked: Int) {
    let overtaken = eventsHeard != asked
    count {
      $0.snapshots += 1
      if overtaken { $0.snapshotsOvertaken += 1 }
    }
  }

  /// Where a thread's item and turn events stood when a read of it was asked for.
  struct ReadMark {
    var threadId: String
    var heard: Int
  }

  func readAsked(threadId: String) -> ReadMark {
    ReadMark(threadId: threadId, heard: rowEventsHeard[threadId, default: 0])
  }

  /// The rows of the read asked for at `mark` are going into the open thread.
  func readLanded(_ mark: ReadMark) {
    let overtaken = rowEventsHeard[mark.threadId, default: 0] != mark.heard
    count {
      $0.reads += 1
      if overtaken { $0.readsOvertaken += 1 }
    }
  }

  /// One read of the open thread was merged, or refused as stale. Until the first call the count of
  /// refused reads is nil, not 0.
  func readMerged(refused: Bool) {
    count { $0.staleReadsRefused = ($0.staleReadsRefused ?? 0) + (refused ? 1 : 0) }
  }

  func liveTextCut() { count { $0.liveTextCut += 1 } }

  func turnEnded() { count { $0.turns += 1 } }

  /// A turn ended with this many characters still to show. None is no burst: the turn is in `turns`.
  func endBurst(characters: Int) {
    guard characters > 0 else { return }
    count {
      $0.endBursts.count += 1
      $0.endBursts.sum += characters
      $0.endBursts.largest = max($0.endBursts.largest, characters)
    }
  }

  private func count(_ change: (inout InUseReport.Faults) -> Void) {
    gather { change(&$0.faults) }
  }

  /// Adds to what is unsaved, and sees that a write of it waits.
  func gather(_ change: (inout InUseReport.Gathered) -> Void) {
    guard isOn else { return }
    change(&unsaved)
    guard write == nil else { return }
    write = Task { [weak self, clock] in
      do { try await clock.sleep(for: InUseRecorder.writeInterval) } catch { return }
      // Cancelled by a `flush` or `clear` after the sleep had ended: what is unsaved now has a write
      // of its own.
      guard !Task.isCancelled else { return }
      self?.flush()
    }
  }

  // MARK: - Reading and writing

  /// Collects, then writes at once if anything is unsaved.
  public func flush() {
    collect()
    guard !unsaved.isEmpty, let data = report().encoded() else { return }
    forgetUnsaved()
    preferences.set(data, forKey: InUseReport.key)
  }

  /// What is stored and what is not yet, as `flush` would write it.
  func report() -> InUseReport {
    collect()
    var report = InUseReport.load(from: preferences.data(forKey: InUseReport.key))
    if !unsaved.isEmpty {
      report.add(gathered: unsaved, to: identity(flavor), day: BuildIdentity.day(Date()))
    }
    return report
  }

  /// This build's counts, stored and not yet.
  var faults: InUseReport.Faults {
    report().build(identity(flavor))?.faults ?? InUseReport.Faults()
  }

  /// Exactly what is stored, after a `flush`; nil when nothing is.
  func storedJSON() -> String? {
    flush()
    return preferences.data(forKey: InUseReport.key).map { String(decoding: $0, as: UTF8.self) }
  }

  /// Forgets everything counted until now, what the followed client counted included.
  func clear() {
    collect()
    forgetUnsaved()
    preferences.set(nil, forKey: InUseReport.key)
  }

  private func forgetUnsaved() {
    unsaved = InUseReport.Gathered()
    write?.cancel()
    write = nil
  }
}
