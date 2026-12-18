import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

/// Pulls other devices' edits from the hub into this Mac's store (M8b): long-poll after
/// `hubLink.cursor`, merge the page through `WorkspaceDatabase.applyRemote` (which advances the cursor
/// in the same transaction), and publish `thread.updated`, `environment.changed`, and
/// `viewSettings.changed` for what it touched so the app refreshes as it does for local writes. Owned
/// and started by `HubSync`.
///
/// - Nothing is applied until `GET /v1/devices` has answered once: its `macos` devices, revoked ones
///   included, are this Mac's own history (an old device id after `hub leave` and `hub join`), and
///   `applyRemote` skips them, except their `viewSettings` changes, whose source of truth is the hub.
///   Refresh the list once a minute and whenever an unfamiliar writer appears.
/// - `resync_required` (the cursor fell behind the hub's retention) fetches `GET /v1/snapshot` and
///   merges its phone-writable values (`remoteChanges(fromSnapshot:)`), continuing from its `next`.
///   Local rows stay; only newer clocks win.
/// - A 401 ends the loop and is reported through `onUnauthorized`; any other failure is reported
///   through `onError` and retried after a backoff that starts at two seconds and doubles to a minute.
///   `onError(nil)` follows the first success after a failure.
/// - `stop()` cancels a long-poll in flight and waits for the loop to end. A batch is one database
///   transaction, so stopping never leaves half a batch applied.
public actor HubPull {
  static let pageLimit = 1000
  static let waitSeconds = 25
  static let devicesRefresh: Duration = .seconds(60)

  private let database: WorkspaceDatabase
  private let api: any HubAPI
  private let eventLog: EventLog
  private let ownDeviceId: String
  private let initialBackoff: Duration
  private let maxBackoff: Duration
  private let onError: @Sendable (String?) async -> Void
  private let onUnauthorized: @Sendable (String) async -> Void
  private let logger = Log.logger("hub")

  private var loop: Task<Void, Never>?
  private var stopped = false
  private var admission: (@Sendable () async throws -> ProtocolSyncAdmission?)?
  /// `nil` until `devices()` first succeeds; nothing is applied before then.
  private var macDeviceIds: Set<String>?
  private var registeredDeviceIds: Set<String> = []
  private var devicesLoadedAt: ContinuousClock.Instant?
  /// The last failure, nil after a successful pull.
  public private(set) var lastError: String?

  public init(
    database: WorkspaceDatabase, api: any HubAPI, eventLog: EventLog, ownDeviceId: String,
    initialBackoff: Duration = .seconds(2), maxBackoff: Duration = .seconds(60),
    onError: @escaping @Sendable (String?) async -> Void = { _ in },
    onUnauthorized: @escaping @Sendable (String) async -> Void = { _ in }
  ) {
    self.database = database
    self.api = api
    self.eventLog = eventLog
    self.ownDeviceId = ownDeviceId
    self.initialBackoff = initialBackoff
    self.maxBackoff = maxBackoff
    self.onError = onError
    self.onUnauthorized = onUnauthorized
  }

  /// Pulls until `stop()`, a 401, or the link is gone. A second call while running, or a call after
  /// `stop()`, returns at once.
  public func run() async {
    guard loop == nil, !stopped else { return }
    let task = Task { await self.pullLoop() }
    loop = task
    await task.value
  }

  /// Start `run()` without waiting for it.
  func launch(admission: (@Sendable () async throws -> ProtocolSyncAdmission?)? = nil) {
    guard loop == nil, !stopped else { return }
    self.admission = admission
    loop = Task { await self.pullLoop() }
  }

  /// How long `stop()` waits for the loop to end after cancelling it.
  static let stopWait: Duration = .seconds(1)

  /// Ends the loop, cancelling a long-poll in flight, and waits until it has, or `stopWait` has passed:
  /// a request that ignores its cancellation is left to end on its own (the loop then stops, since
  /// `stopped` is set), so an account's close never hangs on the hub.
  public func stop() async {
    stopped = true
    guard let loop else { return }
    loop.cancel()
    if await !Bounded.run(within: Self.stopWait, { await loop.value }) {
      Log.logger("hub").warning("the pull did not stop in time; it ends with its request")
    }
  }

  private func pullLoop() async {
    var backoff = initialBackoff
    while !stopped, !Task.isCancelled {
      do {
        let admitted = try await admission?()
        guard !stopped, !Task.isCancelled, let link = try database.hubLink() else { break }
        let macs = try await knownMacs()
        do {
          try admitted?.requireCurrent()
          let page = try await api.pull(after: link.cursor, limit: Self.pageLimit, wait: Self.waitSeconds)
          guard !stopped, !Task.isCancelled else { break }
          let applied = try await apply(
            page.changes.map(Self.remoteChange), macs: macs, cursor: page.next, admission: admitted)
          await publish(applied)
        } catch let error as HubError where error.code == "resync_required" {
          try admitted?.requireCurrent()
          let snapshot = try await api.snapshot()
          guard !stopped, !Task.isCancelled else { break }
          let applied = try await apply(
            Self.remoteChanges(fromSnapshot: snapshot), macs: macs, cursor: snapshot.next,
            admission: admitted)
          logger.info("resynced from the hub's snapshot at \(snapshot.next, privacy: .public)")
          await publish(applied)
        }
        if lastError != nil {
          lastError = nil
          await onError(nil)
        }
        backoff = initialBackoff
      } catch let error as HubError where error.code == "unauthorized" {
        lastError = error.description
        logger.warning("pull refused: \(error.description, privacy: .public)")
        await onUnauthorized(error.description)
        break
      } catch {
        if stopped || Task.isCancelled || error is CancellationError { break }
        let message = (error as? HubError)?.description ?? WorkspaceError.from(error).message
        lastError = message
        logger.warning("pull failed: \(message, privacy: .public)")
        await onError(message)
        try? await Task.sleep(for: backoff)
        backoff = min(backoff * 2, maxBackoff)
      }
    }
  }

  private func apply(
    _ changes: [RemoteChange], macs: Set<String>, cursor: Int, admission: ProtocolSyncAdmission?
  ) async throws -> RemoteApplied {
    // Enrollment can happen during a long poll. Classify both the feed source and column
    // author before advancing the cursor. Other Macs may share view settings only.
    var unfamiliar = Set<String>()
    for change in changes
    where change.table != "viewSettings" && SyncColumns.phoneWritable[change.table] != nil {
      for id in [change.deviceId, HLC(rawValue: change.hlc)?.deviceId].compactMap({ $0 })
      where id != ownDeviceId && id != "local" && !registeredDeviceIds.contains(id) {
        unfamiliar.insert(id)
      }
    }
    var macs = macs
    if !unfamiliar.isEmpty {
      macs = try await knownMacs(forceRefresh: true)
      guard !stopped, !Task.isCancelled else { throw CancellationError() }
      try admission?.requireCurrent()
      // The authoritative list includes retired registrations. Never grant an unlisted
      // writer the ability to change a local thread.
      macs.formUnion(unfamiliar.subtracting(registeredDeviceIds))
    }
    if let admission {
      return try database.applyRemote(
        changes, ownDeviceId: ownDeviceId, macDeviceIds: macs, cursor: cursor,
        expectedProtocolSnapshot: admission.snapshot, expectedTokenRef: admission.origin.rawReference,
        requireOwner: admission.checkOwner)
    }
    return try database.applyRemote(changes, ownDeviceId: ownDeviceId, macDeviceIds: macs, cursor: cursor)
  }

  /// The user's `macos` devices, revoked ones included, from a list at most a minute old. Throws until
  /// the first list loads. Only a periodic refresh can fall back to cached classifications.
  private func knownMacs(forceRefresh: Bool = false) async throws -> Set<String> {
    if !forceRefresh, let macDeviceIds, let loaded = devicesLoadedAt,
      ContinuousClock.now - loaded < Self.devicesRefresh
    {
      return macDeviceIds
    }
    do {
      let devices = try await api.devices()
      let macs = Set(devices.filter { $0.platform == "macos" }.map(\.id))
      registeredDeviceIds = Set(devices.map(\.id))
      macDeviceIds = macs
      devicesLoadedAt = .now
      return macs
    } catch let error as HubError where error.code != "unauthorized" {
      guard !forceRefresh, let macDeviceIds else { throw error }
      logger.warning("could not refresh the hub's devices: \(error.description, privacy: .public)")
      devicesLoadedAt = .now
      return macDeviceIds
    }
  }

  private func publish(_ applied: RemoteApplied) async {
    for id in applied.touchedThreadIds.union(applied.touchedDraftThreadIds).sorted() {
      if let thread = try? database.thread(id: id), let event = try? AdapterEvent.threadUpdated(thread) {
        await eventLog.publish(event)
      }
    }
    for id in applied.touchedEnvironmentIds.sorted() {
      await eventLog.publish(.environmentChanged(environmentId: id))
    }
    if applied.touchedViewSettings, let settings = try? database.viewSettings(),
      let event = try? AdapterEvent.viewSettingsChanged(settings)
    {
      await eventLog.publish(event)
    }
  }

  static func remoteChange(_ stored: StoredChange) -> RemoteChange {
    RemoteChange(
      deviceId: stored.deviceId, hlc: stored.hlc, table: stored.table, rowId: stored.rowId, op: stored.op,
      column: stored.column, value: stored.value)
  }

  /// A snapshot's synthetic inserts as the changes that could have produced its phone-writable values.
  /// A row's `deviceId` is its owner (normally this Mac) and says nothing about who wrote a column, so
  /// each value is attributed to the device of its own column clock:
  ///
  /// - a `threads`, `environments`, or `viewSettings` row becomes one update per phone-writable column
  ///   that has a clock (a column without one was never edited since clocks began, and the Mac's value
  ///   stands); a view settings update creates the row when this Mac has none, and applies even when its
  ///   clock is another Mac's;
  /// - a `drafts` row travels whole, at its newest column clock and as that clock's device, so a draft
  ///   only the phone has is created and an existing one merges column by column;
  /// - every other table is dropped (`applyRemote` would skip it anyway).
  static func remoteChanges(fromSnapshot snapshot: SnapshotResponse) -> [RemoteChange] {
    var clocks: [String: [String: String]] = [:]
    for clock in snapshot.clocks {
      clocks[clock.table + "\u{0}" + clock.rowId, default: [:]][clock.column] = clock.hlc
    }
    func device(_ hlc: String, else fallback: String) -> String { HLC(rawValue: hlc)?.deviceId ?? fallback }

    var changes: [RemoteChange] = []
    for row in snapshot.changes where row.op == "insert" {
      guard let value = row.value?.objectValue, let writable = SyncColumns.phoneWritable[row.table] else {
        continue
      }
      let rowClocks = clocks[row.table + "\u{0}" + row.rowId] ?? [:]
      if row.table == "drafts" {
        let newest =
          rowClocks.values.max { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) } ?? row.hlc
        changes.append(
          RemoteChange(
            deviceId: device(newest, else: row.deviceId), hlc: newest, table: row.table, rowId: row.rowId,
            op: "insert", value: row.value))
        continue
      }
      // A key column (the view settings row's `id`) is the row id, not an edit.
      for column in writable.sorted() where column != "id" {
        guard let columnValue = value[column], let hlc = rowClocks[column] else { continue }
        changes.append(
          RemoteChange(
            deviceId: device(hlc, else: row.deviceId), hlc: hlc, table: row.table, rowId: row.rowId,
            op: "update", column: column, value: columnValue))
      }
    }
    return changes
  }
}
