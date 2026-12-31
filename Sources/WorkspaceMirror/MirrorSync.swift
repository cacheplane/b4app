import Foundation
import WorkspaceProtocol
import WorkspaceSync
import os

/// Keeps a `MirrorStore` and the hub in step. Each turn of the loop pushes the phone's queued edits
/// (`MirrorStore.nextUpload`, at most 500 rows and 8 MiB a request), then long-polls the change feed after the cursor,
/// applies the page, advances the cursor to the page's `next`, and reports the batch.
///
/// - A push removes the outbox through `acceptedThrough` only; the hub's `rejected` changes are covered
///   by it, so they go too and are counted (`MirrorStore.refusedUploads`) for Diagnostics.
/// - Once per `run()`, before any push, an empty push asks the hub for the highest `deviceSeq` it has
///   recorded for this device; the store's counter is raised to it if lower, so a counter lost to a
///   restored backup never reissues a number.
/// - `nudge()` (a local write, or the relay reconnected) wakes the loop: it cancels a long-poll or
///   retry backoff and goes round again. A nudge while a push is in flight is not lost; the loop
///   pushes again before it waits. After a failure, the recovery pull does not long-poll, so even an
///   unchanged hub proves the mirror is caught up at once.
/// - `resync_required` (the cursor fell behind the hub's retention) fetches the hub's snapshot and
///   replaces the mirror with it, keeping unsent edits. A mirror that was just rebuilt starts the same
///   way (`startFromSnapshot`) rather than pulling the whole feed from 0.
/// - A page's `window` says whose transcripts the hub stopped or began serving (`MirrorStore.applyWindow`).
///   Those owed are fetched one a turn, after the page is applied and before the next pull is asked for,
///   never beside one, and no pull waits for news while any is owed. A transcript is the thread as it was when it was read and carries no feed position, so this order
///   is what keeps the newest row: the next pull brings again whatever changed after the cursor.
/// - `suspend()` (the app is going to the background) parks the loop between turns, where it holds no
///   store work, and keeps it there, with no pulls, pushes, or store access, until `resume()`. iOS kills
///   a suspended app that holds a lock on a file in a shared (App Group) container, so the app waits for
///   `suspend()` before it lets itself be suspended.
/// - The device list is refreshed at most once a minute.
/// - A 401 (the hub no longer takes the token) ends the loop and calls `onUnauthorized` once.
/// - Any other failure is recorded on the link as `lastError` and retried after a backoff that starts at
///   two seconds and doubles to a minute. The device token stays inside `api`. Each outcome is also
///   handed to `onStatus` (when given), so the app can say that what it shows is stale.
public actor MirrorSync {
  private let store: MirrorStore
  private let api: any HubAPI
  private let onBatch: @Sendable (AppliedBatch) async -> Void
  private let onStatus: (@Sendable (MirrorSyncStatus) async -> Void)?
  private let onUnauthorized: (@Sendable () async -> Void)?
  private let onDevices: (@Sendable () async -> Void)?
  private let initialBackoff: Duration
  private let maxBackoff: Duration
  private var loop: Task<Void, Never>?
  private var pulling: Task<PullResponse, any Error>?
  private var fetching: Task<TranscriptPage, any Error>?
  /// The owed threads whose fetch failed since the last failure was reported, and the first error. They are
  /// passed over until every other owed thread was tried.
  private var failedFetches: (threadIds: Set<String>, first: any Error)?
  private var stopped = false
  private var nudged = false
  /// Set by `suspend()`, cleared by `resume()`: the loop parks at the top of its next turn.
  private var suspended = false
  /// The parked loop's wake-up, set while it is parked.
  private var parked: CheckedContinuation<Void, Never>?
  /// `suspend()` calls waiting for the loop to park.
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []
  /// The backoff after a failure, cancelled by `suspend()` so it need not be waited out.
  private var backingOff: Task<Void, Never>?
  /// Set when the loop has returned, so a later `suspend()` does not wait for a park that cannot come.
  private var ended = false
  /// A pull cycle must begin after a refresh was registered before it can satisfy that refresh.
  private(set) var refreshGeneration = 0
  private var moreToPull = false
  private struct RefreshWaiter {
    var generation: Int
    var continuation: CheckedContinuation<Bool, Never>
    var timeout: Task<Void, Never>
  }
  private var refreshWaiters: [UUID: RefreshWaiter] = [:]

  /// Nudge the running loop and wait for a fresh pull to reach the end of the feed, after publishing
  /// all of its pages. A snapshot or an older pull alone cannot satisfy it. Pending refreshes disable
  /// long polling, including on an empty feed. The account must resume a parked loop separately.
  /// False on timeout, cancellation or a stopped loop; none of those leaves a waiter behind.
  public func refresh(waitingAtMost limit: Duration) async -> Bool {
    guard !stopped, !ended, !Task.isCancelled, limit > .zero else { return false }
    let id = UUID()
    refreshGeneration += 1
    let generation = refreshGeneration
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let timeout = Task {
          guard (try? await Task.sleep(for: limit)) != nil else { return }
          finishRefresh(id, caughtUp: false)
        }
        refreshWaiters[id] = RefreshWaiter(
          generation: generation, continuation: continuation, timeout: timeout)
        nudge()
      }
    } onCancel: {
      Task { await self.finishRefresh(id, caughtUp: false) }
    }
  }

  private func finishRefresh(_ id: UUID, caughtUp: Bool) {
    guard let waiter = refreshWaiters.removeValue(forKey: id) else { return }
    waiter.timeout.cancel()
    waiter.continuation.resume(returning: caughtUp)
  }

  private func finishRefreshes(through generation: Int, caughtUp: Bool) {
    let ids = refreshWaiters.filter { $0.value.generation <= generation }.map(\.key)
    for id in ids { finishRefresh(id, caughtUp: caughtUp) }
  }
  private var needsSnapshot: Bool
  private var sequenceChecked = false
  private var resyncsInARow = 0
  private var devicesFetchedAt: ContinuousClock.Instant?
  /// The last failure, nil after a successful pull.
  public private(set) var lastError: String?
  /// When a pull last succeeded (`Timestamp`), starting from the stored link's value.
  public private(set) var lastSyncAt: String?

  private static let logger = Logger(subsystem: "com.cacheplane.b4app", category: "mirror")
  static let pageLimit = 1000
  static let pushLimit = 500
  /// The most encoded change JSON one push carries (the Mac's `HubSync.batchBytes`), well under the
  /// hub's 32 MiB body limit, whose 413 would otherwise refuse the same backlog on every retry.
  static let pushBytes = 8 * 1024 * 1024
  static let waitSeconds = 25
  static let devicesInterval: Duration = .seconds(60)

  public init(
    store: MirrorStore, api: any HubAPI, onBatch: @escaping @Sendable (AppliedBatch) async -> Void,
    onStatus: (@Sendable (MirrorSyncStatus) async -> Void)? = nil,
    initialBackoff: Duration = .seconds(2), maxBackoff: Duration = .seconds(60),
    startFromSnapshot: Bool = false, onUnauthorized: (@Sendable () async -> Void)? = nil,
    onDevices: (@Sendable () async -> Void)? = nil, startSuspended: Bool = false
  ) {
    self.store = store
    self.api = api
    self.onBatch = onBatch
    self.onStatus = onStatus
    self.onUnauthorized = onUnauthorized
    self.onDevices = onDevices
    self.lastSyncAt = try? store.link()?.lastSyncAt
    self.initialBackoff = initialBackoff
    self.maxBackoff = maxBackoff
    self.needsSnapshot = startFromSnapshot
    // Made while the app is in the background: parked at its first turn, before any store work.
    self.suspended = startSuspended
  }

  /// Syncs until `stop()`. A second call while running, or a call after `stop()`, returns at once.
  public func run() async {
    guard loop == nil, !stopped else { return }
    let task = Task { await self.syncLoop() }
    loop = task
    await task.value
  }

  /// Ends the loop, cancelling a long-poll in flight (and waking a parked loop so it can end).
  public func stop() {
    stopped = true
    finishRefreshes(through: refreshGeneration, caughtUp: false)
    loop?.cancel()
    pulling?.cancel()
    fetching?.cancel()
    backingOff?.cancel()
    wake()
  }

  /// Parks the loop between turns and returns once it is parked, holding no store work: a long-poll in
  /// flight is cancelled (so is a transcript's fetch, which stays owed), a backoff is cut short, and a push
  /// or apply in progress finishes first. Until `resume()` the loop makes no request and touches no store.
  /// Returns at once when the loop is already parked, is not running (it parks at its first turn), or has
  /// stopped; a `resume()` or `stop()` while it waits also lets it return.
  public func suspend() async {
    suspended = true
    pulling?.cancel()
    fetching?.cancel()
    backingOff?.cancel()
    guard loop != nil, !stopped, !ended, parked == nil else { return }
    await withCheckedContinuation { idleWaiters.append($0) }
  }

  /// Lets a suspended loop go round again at once. Harmless while it runs.
  public func resume() {
    suspended = false
    wake()
  }

  /// Releases the parked loop and every `suspend()` still waiting.
  private func wake() {
    parked?.resume()
    parked = nil
    let waiters = idleWaiters
    idleWaiters = []
    for waiter in waiters { waiter.resume() }
  }

  /// Between turns: tells the waiting `suspend()` calls the loop is idle, then waits for `resume()`.
  private func park() async {
    let waiters = idleWaiters
    idleWaiters = []
    for waiter in waiters { waiter.resume() }
    await withCheckedContinuation { parked = $0 }
  }

  /// Ends the turn early when a suspension was asked for; called before each step that reaches the hub.
  private func checkpoint() throws {
    if suspended { throw Suspending() }
  }

  private struct Suspending: Error {}

  /// A local write or restored connection: retry now rather than after the long-poll or backoff ends.
  /// A suspended loop stays parked until `resume()`.
  public func nudge() {
    nudged = true
    pulling?.cancel()
    backingOff?.cancel()
  }

  private func syncLoop() async {
    var backoff = initialBackoff
    var unauthorized = false
    while !stopped, !Task.isCancelled {
      if suspended {
        await park()
        continue
      }
      let refreshThrough = refreshGeneration
      // Cleared before the outbox is read, so a write made after the read sets it again.
      nudged = false
      do {
        try checkpoint()
        try await checkSequence()
        try await pushOutbox()
        try checkpoint()
        if needsSnapshot { try await fetchSnapshot() }
        try checkpoint()
        await refreshDevices()
        try checkpoint()
        let page = try await pull()
        moreToPull = page.more
        var batch = try store.apply(page.changes)
        try store.applyWindow(page.window)
        batch.follow(page.window)
        try store.setCursor(page.next)
        await record(error: nil)
        resyncsInARow = 0
        if batch.undecodableRows > 0 {
          Self.logger.warning(
            "mirror batch through \(page.next, privacy: .public) holds \(batch.undecodableRows, privacy: .public) rows this build cannot read"
          )
        }
        if !page.changes.isEmpty || !page.window.isEmpty { await onBatch(batch) }
        if !page.more { finishRefreshes(through: refreshThrough, caughtUp: true) }
        try await fetchTranscript()
        // Only now, so a fetch that keeps failing between good pulls still backs off.
        if failedFetches == nil { backoff = initialBackoff }
      } catch is Suspending {
        continue
      } catch let error as HubError where error.status == 401 {
        // The hub no longer takes this token (the session ended, the device was removed, or the
        // account was deleted): retrying cannot help, so the loop ends and the phone signs out.
        Self.logger.notice(
          "the hub refused this device's token (\(error.code, privacy: .public)); mirror sync stops")
        stopped = true
        unauthorized = true
      } catch let error as HubError where error.code == "resync_required" {
        // A hub that asks again straight after a snapshot is failing; do not spin on it.
        resyncsInARow += 1
        if resyncsInARow > 1 { await failed(error, backoff: &backoff) }
        needsSnapshot = true
      } catch {
        if stopped || Task.isCancelled { break }
        // A nudge or a suspension cancelled the long-poll: not a failure, go round.
        if error is CancellationError, nudged || suspended { continue }
        if error is CancellationError { break }
        await failed(error, backoff: &backoff)
      }
    }
    ended = true
    finishRefreshes(through: refreshGeneration, caughtUp: false)
    wake()
    // Told once, as the loop ends. The handler must not wait for this loop (it is still running).
    if unauthorized { await onUnauthorized?() }
  }

  /// Fetches one of the transcripts owed, if any. A thread the hub stopped serving since is owed nothing
  /// more, nor is one it does not have, which keeps no state. A thread that fails otherwise stays owed and
  /// does not hold up the others, which the next turns fetch first; once all were tried, the first such
  /// error is thrown. Stopping, suspending and a refused token end the turn at once.
  private func fetchTranscript() async throws {
    let owed = try store.owedTranscripts()
    let untried = owed.first { failedFetches?.threadIds.contains($0) != true }
    if let threadId = untried ?? owed.first {
      do {
        try await fetchTranscript(threadId, owed: owed.count)
      } catch let error as HubError where error.code == "transcript_withheld" {
        try store.applyWindow([WindowEntry(threadId: threadId, served: false, hasTranscript: true)])
        await onBatch(AppliedBatch(touchedThreadIds: [threadId]))
      } catch let error as HubError where error.code == "not_found" {
        try store.finishTranscript(threadId: threadId)
        await onBatch(AppliedBatch(touchedThreadIds: [threadId]))
      } catch let error as HubError where error.status == 401 {
        throw error
      } catch {
        if error is Suspending || error is CancellationError || stopped { throw error }
        failedFetches = (
          (failedFetches?.threadIds ?? []).union([threadId]), failedFetches?.first ?? error
        )
      }
    }
    guard let failed = failedFetches else { return }
    let left = try store.owedTranscripts()
    guard left.allSatisfy(failed.threadIds.contains) else { return }
    failedFetches = nil
    if !left.isEmpty { throw failed.first }
  }

  /// Replaces the thread's transcript with the hub's, page by page, then reports the thread once: an open
  /// one is read again whole, which costs less than an event for each item. `owed` is how many threads are
  /// owed one, for the log.
  private func fetchTranscript(_ threadId: String, owed: Int) async throws {
    try store.beginTranscript(threadId: threadId)
    var fetched = AppliedBatch(touchedThreadIds: [threadId])
    var position: (sequence: Int, id: String)?
    while true {
      try checkpoint()
      let page = try await transcript(threadId, after: position)
      // Withdrawn while the page was on its way.
      guard let batch = try store.applyTranscript(page.changes, threadId: threadId) else { return }
      if batch.skipped > 0 || batch.undecodableRows > 0 {
        Self.logger.warning(
          "a transcript page, with \(owed, privacy: .public) threads owed one, holds \(batch.skipped, privacy: .public) rows not applied and \(batch.undecodableRows, privacy: .public) this build cannot read"
        )
      }
      fetched.skipped += batch.skipped
      fetched.undecodableRows += batch.undecodableRows
      guard page.more else { break }
      guard let last = page.changes.last else {
        throw WorkspaceError(.internalError, "The hub sent an empty page of a transcript that goes on.")
      }
      // The hub counts an item with no sequence as at 0.
      let sequence = last.value?["sequence"]?.numberValue.flatMap { Int(exactly: $0) }
      position = (sequence ?? 0, last.rowId)
    }
    try store.finishTranscript(threadId: threadId)
    await onBatch(fetched)
  }

  /// One page, in a task that `suspend()` can cancel. The debt is stored, so a cut fetch only ends the turn.
  private func transcript(
    _ threadId: String, after position: (sequence: Int, id: String)?
  ) async throws -> TranscriptPage {
    guard !stopped else { throw CancellationError() }
    let api = api
    let task = Task { try await api.transcript(threadId: threadId, after: position) }
    fetching = task
    defer { fetching = nil }
    do {
      return try await task.value
    } catch is CancellationError where !stopped {
      throw Suspending()
    }
  }

  /// The pull for this turn. A nudge, recovery from a failure or a transcript still owed (from before the
  /// app last stopped) checks now, without waiting for news.
  private func pull() async throws -> PullResponse {
    // Stopped while pushing: no long-poll starts that nothing would cancel.
    guard !stopped else { throw CancellationError() }
    let cursor = store.cursor
    let owed = try !store.owedTranscripts().isEmpty
    let wait =
      nudged || lastError != nil || moreToPull || owed || !refreshWaiters.isEmpty ? 0 : Self.waitSeconds
    let api = api
    let task = Task { try await api.pull(after: cursor, limit: Self.pageLimit, wait: wait) }
    pulling = task
    defer { pulling = nil }
    return try await task.value
  }

  /// Once per `run()`: an empty push answers with the highest `deviceSeq` the hub has for this device.
  private func checkSequence() async throws {
    guard !sequenceChecked else { return }
    let response = try await api.push([])
    try store.raiseLastDeviceSeq(to: response.acceptedThrough)
    sequenceChecked = true
  }

  /// Uploads the outbox, oldest first, in requests of at most 500 rows and 8 MiB, until it is empty.
  private func pushOutbox() async throws {
    while true {
      try checkpoint()
      let batch = try store.nextUpload(rows: Self.pushLimit, bytes: Self.pushBytes)
      guard let first = batch.first else { return }
      let response = try await api.push(batch)
      // Nothing was taken (a hub that answers with a number below the batch): retrying at once would
      // spin, so it is a failure like any other and waits out the backoff.
      guard response.acceptedThrough >= first.deviceSeq else {
        throw WorkspaceError(
          .internalError,
          "The hub accepted nothing of the edits from \(first.deviceSeq) (it answered \(response.acceptedThrough))."
        )
      }
      let covered = response.rejected.filter { $0.deviceSeq <= response.acceptedThrough }.count
      try store.completeUpload(through: response.acceptedThrough, refused: covered)
      if covered > 0 {
        Self.logger.warning("the hub refused \(covered, privacy: .public) edits")
      }
    }
  }

  private func fetchSnapshot() async throws {
    let snapshot = try await api.snapshot()
    let batch = try store.applySnapshot(snapshot)
    needsSnapshot = false
    // Confirm the snapshot cursor immediately so an idle hub can report a successful first sync.
    moreToPull = true
    await onBatch(batch)
  }

  /// At most once a minute, and never a reason to stop syncing. Read before the turn's long-poll, so
  /// the first turn after a sign-in says at once whether the account has a Mac (`onDevices`).
  private func refreshDevices() async {
    let now = ContinuousClock.now
    if let last = devicesFetchedAt, now - last < Self.devicesInterval { return }
    devicesFetchedAt = now
    guard let devices = try? await api.devices(), (try? store.saveDevices(devices)) != nil else { return }
    await onDevices?()
  }

  private func failed(_ error: any Error, backoff: inout Duration) async {
    await record(error: (error as? HubError)?.description ?? WorkspaceError.from(error).message)
    let delay = backoff
    let wait = Task { _ = try? await Task.sleep(for: delay) }
    backingOff = wait
    // A nudge or suspension while `record` ran must also cut this not-yet-created backoff short.
    if nudged || suspended || stopped { wait.cancel() }
    await wait.value
    backingOff = nil
    backoff = min(backoff * 2, maxBackoff)
  }

  /// Notes the outcome of a pull here, on the link (when there is one), and through `onStatus`.
  private func record(error: String?) async {
    lastError = error
    if error == nil { lastSyncAt = Timestamp.now() }
    if var link = try? store.link() {
      if error == nil { link.lastSyncAt = lastSyncAt }
      link.lastError = error
      try? store.saveLink(link)
    }
    await onStatus?(MirrorSyncStatus(lastError: lastError, lastSyncAt: lastSyncAt))
  }
}

/// The outcome of the most recent pull: `lastError` is nil once a pull has succeeded, and
/// `lastSyncAt` (a `Timestamp`) is when one last did, nil if none ever has.
public struct MirrorSyncStatus: Sendable, Equatable {
  public var lastError: String?
  public var lastSyncAt: String?

  public init(lastError: String? = nil, lastSyncAt: String? = nil) {
    self.lastError = lastError
    self.lastSyncAt = lastSyncAt
  }
}
