import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

/// The only writer of the `backgroundTasks` table, and the owner of its lifecycle rules (the background
/// tasks design, "Lifecycle and reconciliation"): upsert by (`threadId`, `nativeId`) with the first
/// terminal write winning, a grace period before a row missing from a reported snapshot is lost, the
/// runtime's end, coordinator start, and retention. Every row change is published as
/// `background_task.changed` to a thread that is still visible.
public actor BackgroundTaskService {
  public struct Timing: Sendable, Equatable {
    public var snapshotGrace: Duration = .seconds(5)
    public var stopFallback: Duration = .seconds(30)
    public var retention: TimeInterval = 86_400
    public var sweepEvery: Duration = .seconds(3600)
    public var tailEvery: Duration = .milliseconds(500)
    public init() {}
  }

  public typealias Stopper =
    @Sendable (_ task: BackgroundTask, _ thread: ConversationThread) async throws -> Void

  let database: WorkspaceDatabase
  let eventLog: EventLog
  nonisolated let timing: Timing
  private let logger = Log.logger("background-tasks")
  var stopper: Stopper?
  /// Checked before every write: after `shutdown()` nothing is written.
  var closed = false
  private var sweepLoop: Task<Void, Never>?
  /// The end reason a row ends with when its stop was requested, by row id; `userStop` when absent.
  var pendingStopReasons: [String: String] = [:]
  /// The grace timers of rows a reported snapshot did not list, by row id.
  private var graceTimers: [String: (token: Int, task: Task<Void, Never>)] = [:]
  /// Hands out the token every timer and tail carries.
  var generation = 0
  /// The stop fallback timers of rows with a stop requested, by row id.
  var stopTimers: [String: (token: Int, task: Task<Void, Never>)] = [:]
  /// One scanner per open row without a URL, by row id.
  var scanners: [String: TerminalURLScanner] = [:]
  /// One tail task per row whose output path is known, by row id.
  var tails: [String: (token: Int, task: Task<Void, Never>)] = [:]
  /// Where a row's output is written, by row id, as the adapter reported it.
  var outputPaths: [String: String] = [:]

  public init(database: WorkspaceDatabase, eventLog: EventLog, timing: Timing = Timing()) {
    self.database = database
    self.eventLog = eventLog
    self.timing = timing
  }

  public func setStopper(_ stopper: Stopper?) {
    guard !closed else { return }
    self.stopper = stopper
  }

  public func start() async {
    guard !closed else { return }
    await closeAllAtStart()
    await prune(now: Date())
    guard sweepLoop == nil, !closed else { return }
    let every = timing.sweepEvery
    sweepLoop = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: every)
        if Task.isCancelled { return }
        await self?.prune(now: Date())
      }
    }
  }

  public func shutdown() {
    closed = true
    sweepLoop?.cancel()
    sweepLoop = nil
    for timer in graceTimers.values { timer.task.cancel() }
    graceTimers = [:]
    for timer in stopTimers.values { timer.task.cancel() }
    stopTimers = [:]
    for tail in tails.values { tail.task.cancel() }
    tails = [:]
    scanners = [:]
    pendingStopReasons = [:]
    outputPaths = [:]
    stopper = nil
  }

  // MARK: Adapter events

  @discardableResult
  public func handle(
    _ event: AdapterEvent, thread: ConversationThread, turnId: String?, displayItemId: String?
  ) async -> BackgroundTask? {
    guard !closed else { return nil }
    switch event.kind {
    case .backgroundTaskReported:
      guard let report = event.backgroundTaskReport else { return nil }
      switch report.phase {
      case .started: return await started(report, thread: thread, turnId: turnId, itemId: displayItemId)
      case .updated: return await updated(report, thread: thread)
      case .ended: return await ended(report, thread: thread)
      }
    case .backgroundTaskSnapshot:
      await snapshot(event, thread: thread)
      return nil
    default:
      return nil
    }
  }

  private func started(
    _ report: BackgroundTaskReport, thread: ConversationThread, turnId: String?, itemId: String?
  ) async -> BackgroundTask? {
    do {
      let existing = try database.backgroundTask(threadId: thread.id, nativeId: report.nativeId)
      if let existing, !existing.isOpen { return existing }
      guard let connection = try database.connection(id: thread.connectionId) else { return nil }
      var details = report.details?.objectValue ?? [:]
      details["v"] = .number(1)
      let row = BackgroundTask(
        id: UUID().uuidString.lowercased(), threadId: thread.id, turnId: turnId, displayItemId: itemId,
        runtime: connection.kind.rawValue, kind: report.kind, nativeId: report.nativeId,
        stopHandle: report.stopHandle, title: report.title ?? "", details: .object(details))
      let stored = try database.upsertBackgroundTask(row)
      if let path = report.outputPath { outputPaths[stored.id] = path }
      if stored != existing { await publishChanged(stored, thread: thread) }
      await receiveOutput(of: stored, report: report, thread: thread)
      return (try? database.backgroundTask(id: stored.id)) ?? stored
    } catch {
      logFailure("start", error)
      return nil
    }
  }

  /// An update names the row's output path and fills the open row's `details` keys that are missing or
  /// null (the stored non-null keys win, as at a second start, so a detected `url` stays); it makes no
  /// row, and writes only when a key is filled.
  private func updated(
    _ report: BackgroundTaskReport, thread: ConversationThread
  ) async -> BackgroundTask? {
    guard
      var row = try? database.backgroundTask(threadId: thread.id, nativeId: report.nativeId)
    else { return nil }
    if row.isOpen, let incoming = report.details?.objectValue,
      let filled = try? database.updateOpenBackgroundTask(
        id: row.id, { $0.details = Self.filling($0.details, with: incoming) }),
      filled != row
    {
      row = filled
      await publishChanged(filled, thread: thread)
    }
    if row.isOpen, let path = report.outputPath { outputPaths[row.id] = path }
    await receiveOutput(of: row, report: report, thread: thread)
    return (try? database.backgroundTask(id: row.id)) ?? row
  }

  /// `stored` with each non-null key of `incoming` that `stored` lacks or holds as null.
  static func filling(_ stored: JSONValue, with incoming: [String: JSONValue]) -> JSONValue {
    var members = stored.objectValue ?? ["v": .number(1)]
    for (key, value) in incoming where value != .null && (members[key] ?? .null) == .null {
      members[key] = value
    }
    return .object(members)
  }

  private func ended(_ report: BackgroundTaskReport, thread: ConversationThread) async -> BackgroundTask? {
    guard let row = try? database.backgroundTask(threadId: thread.id, nativeId: report.nativeId)
    else { return nil }
    guard row.isOpen else { return row }
    var status = Self.terminalStatuses.contains(report.outcome ?? "") ? report.outcome! : "completed"
    var reason = report.endReason ?? "exited"
    if row.stopRequestedAt != nil {
      status = "stopped"
      reason = pendingStopReasons[row.id] ?? "userStop"
    }
    let exitCode = report.details?["exitCode"]?.numberValue.flatMap { Int(exactly: $0) }
    return await end(row, status: status, reason: reason, exitCode: exitCode, thread: thread)
  }

  private func snapshot(_ event: AdapterEvent, thread: ConversationThread) async {
    guard event.payload["reported"]?.boolValue == true else { return }
    let listed = Set(event.payload["nativeIds"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    guard let open = try? database.openBackgroundTasks(threadId: thread.id) else { return }
    for row in open {
      if listed.contains(row.nativeId) {
        cancelGrace(row.id)
      } else if graceTimers[row.id] == nil {
        armGrace(row.id)
      }
    }
  }

  private func armGrace(_ id: String) {
    let grace = timing.snapshotGrace
    generation += 1
    let token = generation
    graceTimers[id] = (
      token,
      Task { [weak self] in
        try? await Task.sleep(for: grace)
        if Task.isCancelled { return }
        await self?.graceExpired(id, token: token)
      }
    )
  }

  private func cancelGrace(_ id: String) {
    graceTimers.removeValue(forKey: id)?.task.cancel()
  }

  /// Tests: run the row's armed grace now, through the same token check as its timer. False when none
  /// is armed.
  @discardableResult
  func fireGrace(id: String) async -> Bool {
    guard let timer = graceTimers[id] else { return false }
    timer.task.cancel()
    await graceExpired(id, token: timer.token)
    return true
  }

  /// Act only when this timer is still the one armed for the row: a cancelled timer whose expiry was
  /// already queued must not end a row a later snapshot re-armed.
  private func graceExpired(_ id: String, token: Int) async {
    guard !closed, graceTimers[id]?.token == token else { return }
    graceTimers[id] = nil
    guard let row = try? database.backgroundTask(id: id), row.isOpen else { return }
    if row.stopRequestedAt != nil || row.state == .stopping {
      await end(row, status: "stopped", reason: pendingStopReasons[id] ?? "userStop")
    } else {
      await end(row, status: "lost", reason: "vanished")
    }
  }

  // MARK: Runtime and coordinator

  /// A runtime process ended: every open row of the thread ends with it. A row whose stop was requested
  /// ends `stopped` with the stop's reason (a delete closes the runtime it asked to stop the task in).
  public func runtimeEnded(threadId: String, deliberate: Bool) async {
    guard !closed, let open = try? database.openBackgroundTasks(threadId: threadId) else { return }
    for row in open {
      if row.stopRequestedAt != nil || row.state == .stopping {
        await end(row, status: "stopped", reason: pendingStopReasons[row.id] ?? "userStop")
      } else if deliberate {
        await end(row, status: "stopped", reason: "runtimeStopped")
      } else {
        await end(row, status: "lost", reason: "runtimeExited")
      }
    }
  }

  /// No runtime survives the coordinator, so every open row ends lost.
  public func closeAllAtStart() async {
    guard !closed, let open = try? database.openBackgroundTasks() else { return }
    for row in open { await end(row, status: "lost", reason: "coordinatorRestarted") }
  }

  /// Delete the rows that ended more than `retention` before `now`, and tell clients.
  public func prune(now: Date) async {
    guard !closed else { return }
    do {
      let cutoff = Timestamp.string(from: now.addingTimeInterval(-timing.retention))
      for row in try database.deleteBackgroundTasks(endedBefore: cutoff) {
        guard !closed else { return }
        forget(row.id)
        guard let thread = try database.thread(id: row.threadId) else { continue }
        await publish(
          .backgroundTaskRemoved(id: row.id, threadId: row.threadId, connectionId: thread.connectionId))
      }
    } catch {
      logFailure("prune", error)
    }
  }

  // MARK: Writing

  /// End an open row and tell clients. The row as it stands afterwards (the earlier terminal write when
  /// this one lost); nil when it is gone.
  @discardableResult
  private func end(
    _ row: BackgroundTask, status: String, reason: String, exitCode: Int? = nil,
    thread knownThread: ConversationThread? = nil
  ) async -> BackgroundTask? {
    guard !closed else { return nil }
    do {
      let ended = try database.endBackgroundTask(
        id: row.id, status: status, endReason: reason, endedAt: Timestamp.now(), exitCode: exitCode)
      forget(row.id)
      guard let ended else { return try database.backgroundTask(id: row.id) }
      await publishChanged(ended, thread: knownThread)
      return ended
    } catch {
      logFailure("end", error)
      return nil
    }
  }

  /// Drop everything held in memory for a row that ended or went.
  func forget(_ id: String) {
    cancelGrace(id)
    cancelStopTimer(id)
    cancelTail(id)
    scanners[id] = nil
    pendingStopReasons[id] = nil
    outputPaths[id] = nil
  }

  func publishChanged(_ row: BackgroundTask, thread knownThread: ConversationThread? = nil) async {
    guard let connectionId = connectionId(of: row.threadId, known: knownThread) else { return }
    do {
      await publish(try .backgroundTaskChanged(row, connectionId: connectionId))
    } catch {
      logFailure("publish", error)
    }
  }

  /// A deleted thread publishes nothing: `publishVisibleEnvelope` holds the thread's row lease.
  func publish(_ event: AdapterEvent) async {
    do {
      try await publishVisibleEnvelope(event, database: database, eventLog: eventLog)
    } catch {
      logFailure("publish", error)
    }
  }

  private func connectionId(of threadId: String, known: ConversationThread?) -> String? {
    if let known, known.id == threadId { return known.connectionId }
    return (try? database.thread(id: threadId))?.connectionId
  }

  func logFailure(_ what: String, _ error: any Error) {
    logger.error(
      "background task \(what, privacy: .public) failed: \(String(describing: error), privacy: .public)")
  }

  private static let terminalStatuses: Set<String> = ["completed", "failed", "stopped", "lost"]
}
