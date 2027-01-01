import Foundation
import Synchronization
import WorkspaceClient
import WorkspaceProtocol
import WorkspaceSync

/// An in-process `WorkspaceTransport` that answers the read commands from a `MirrorStore`, so the
/// shared `WorkspaceModel` runs over the mirror exactly as it runs over the coordinator's socket.
///
/// Single use: it delivers one `HelloEnvelope` (a fresh epoch, sequence 0) and serves one
/// `WorkspaceClient`; a reconnect makes a new transport over the same store. `publish(_:)` turns an
/// applied batch into events in this transport's epoch, numbered one after another.
///
/// The phone's own edits (M8b: `thread.update`, `thread.markRead`, `draft.save`, `environment.rename`;
/// and `viewSettings.set`) go to the store, which applies them at once and queues them for the hub;
/// each announces itself with an event like the Mac's coordinator does, then `onLocalWrite` is called so the host can wake the
/// uploader. Everything else the phone cannot do answers `unsupported_capability` "… is done on the Mac."
///
/// With a `MirrorRelay` (M8c), `turn.send`, `turn.interrupt`, `request.respond`, `thread.start`,
/// `turn.lookup`, `backgroundTask.stop`, and the environment edits (`environment.create`,
/// `environment.update`, `environment.delete`) go to the Mac through the hub: `turn.send` and
/// `thread.start` use the envelope's `operationId` as the relay id (the Mac's idempotency key), the
/// others a fresh one. An environment the Mac returns is given the owner
/// the mirror knows for it, so an edit never makes a known environment look ownerless; a new environment has
/// none until its row syncs, which is also when the hub can route to it. The transport
/// watches the thread read last, and only that one. Relayed events are re-emitted in this transport's
/// epoch and change only the on-screen model, never the mirror:
/// - a `message.delta` for an item the mirror holds as final, or that a relayed completion already
///   ended, is dropped;
/// - a gap (`stream_gap`, or the link dropping) ends the live text of the thread's open messages with a
///   `message.completed` carrying the item as last known, and their later deltas are dropped until the
///   item completes (the phone waits for sync);
/// - what the relayed events said about the open thread (items, turns, pending requests) is kept in
///   memory and merged into `thread.read` until the synced rows catch up, so a re-read never loses an
///   item still streaming;
/// - the rows of a `backgroundTask.stop` reply are announced and held for the open thread until a synced
///   row is as new (by `updatedAt`), so a stop shows at once;
/// - a synced row of a message still streaming is announced as `message.started`, so its live text
///   keeps going until the relayed completion arrives;
/// - a catch-up (`payload.catchUp`, the Mac's whole text so far after a relink or a rewatch) resumes the
///   item: only what the model does not show yet is passed on. When the shown text is not where the
///   catch-up starts (after a gap, or a mismatch), the item's live text is cleared as a gap clears it,
///   the item is no longer muted, and the whole catch-up is passed on.
///
/// `thread.history` reads a page of a thread's history from its Mac, chunk by chunk, and answers with the
/// whole (`MirrorRelay.historyPage`). `thread.read` never asks the Mac: it says where the history is.
///
/// A started thread whose row has not reached the mirror is answered by a placeholder held in memory:
/// the thread from the Mac's reply, with what its relayed events said. Until the first read, its events
/// are held (up to 256), and its streamed text is handed over with the next delta. The synced row
/// replaces it; with no row after 2 minutes it is dropped and the read answers `not_found` (which the
/// model, knowing it started that thread, shows as "Not confirmed").
///
/// Presence and the phone's own link reach the model as `host.presence` events (see
/// `AdapterEvent.hostPresence`): one carrying the whole set of Macs on every presence frame (a Mac
/// missing from it is dropped), and one with no host whenever the link's phase changes.
public final class MirrorTransport: LocalThreadTransport {
  public let incoming: AsyncStream<Data>
  private let continuation: AsyncStream<Data>.Continuation
  private let store: MirrorStore
  private let version: String
  private let onLocalWrite: (@Sendable () -> Void)?
  private let unavailable: String?
  private let relay: MirrorRelay?
  private let now: @Sendable () -> ContinuousClock.Instant
  private let wallNow: @Sendable () -> Date
  /// The thread to watch, in the order threads are read; one task sends them to the relay.
  private let watchTargets: AsyncStream<String>.Continuation?
  private let tasks = Mutex<[Task<Void, Never>]>([])
  private let epoch = UUID().uuidString
  private let startedAt = Timestamp.now()
  /// Sequence, the last thread read, and closure. Responses and events are yielded while it is held,
  /// so the stream's order is the sequence order and a snapshot's sequence matches what preceded it.
  private let state = Mutex(State())

  private struct State {
    var sequence = 0
    var lastReadThreadId: String?
    var closed = false
    /// Set by a command that changed the store, read once the command has been answered.
    var wrote = false
    /// What relayed events said about the open thread and about started threads, by thread id.
    var overlays: [String: Overlay] = [:]
    /// Started threads whose row is not in the mirror yet, by thread id.
    var placeholders: [String: Placeholder] = [:]
    /// The phone's hub link as last announced.
    var link: HubLinkStatus.State = .offline
    /// Each Mac's presence as last announced, by device id; emptied while the link is not connected.
    var hosts: [String: HostPresence] = [:]
  }

  /// Relayed state of one thread, kept in memory until the synced rows catch up.
  struct Overlay {
    var connectionId = ""
    /// Items by id, and whether a relayed completion carried them.
    var items: [String: (item: DisplayItem, completed: Bool)] = [:]
    var turns: [String: Turn] = [:]
    /// Pending requests a relayed `runtime_request.opened` announced.
    var requests: [String: RuntimeRequest] = [:]
    /// Requests a relayed event resolved or expired.
    var resolved: Set<String> = []
    /// Native item ids whose deltas reached the model since their item last completed.
    var open: Set<String> = []
    /// Native item ids whose live text a gap ended; their deltas are dropped until they complete.
    var muted: Set<String> = []
    /// Native item ids a relayed `message.completed` or `tool.completed` ended.
    var completed: Set<String> = []
    /// Text streamed before the thread was first read, handed over with the item's next delta.
    var owed: [String: String] = [:]
    /// The live text the model holds for each native item id: what this transport's deltas added since
    /// the model last cleared it (a completion, or the turn finishing). A catch-up resumes from it.
    var shown: [String: String] = [:]
    /// Rows of the Mac's reply to `backgroundTask.stop`, by task id, until a synced row is as new.
    var tasks: [String: BackgroundTask] = [:]
  }

  struct Placeholder {
    /// The thread from the Mac's reply; nil until `thread.start` is accepted.
    var thread: ConversationThread?
    var expires: ContinuousClock.Instant
    /// Whether the thread has been read; until then its events are held.
    var read = false
    var held = 0
  }

  /// How long a started thread's placeholder waits for its row.
  static let placeholderLifetime = Duration.seconds(120)
  /// The most events held for a started thread before its first read.
  static let placeholderEvents = 256

  /// The phone's commands the relay carries to the Mac.
  static let relayed: [WorkspaceProtocol.Method: RelayMethod] = [
    .turnSend: .turnSend, .turnInterrupt: .turnInterrupt, .requestRespond: .requestRespond,
    .threadStart: .threadStart, .turnLookup: .turnLookup, .environmentCreate: .environmentCreate,
    .environmentUpdate: .environmentUpdate, .environmentDelete: .environmentDelete,
    .backgroundTaskStop: .backgroundTaskStop, .threadHistory: .threadHistory,
  ]

  /// The methods the mirror answers; every other one is refused.
  static let served: Set<WorkspaceProtocol.Method> = [
    .systemPing, .eventsSnapshot, .eventsReplay, .connectionList, .threadList, .threadRead, .threadBrief,
    .draftRead, .serverList, .workspaceActiveWork, .diagnosticsRead, .environmentList, .environmentRename,
    .threadUpdate, .threadMarkRead, .draftSave, .usageRead, .threadDelete, .viewSettingsGet, .viewSettingsSet,
  ]

  /// Why the phone does not do `method`: "… is done on the Mac."
  static func refusal(for method: WorkspaceProtocol.Method) -> String {
    switch method {
    case .environmentCreate, .environmentUpdate, .environmentDelete:
      return "Until this iPhone is paired with your Mac's hub, editing environments is done on the Mac."
    case .turnSend, .turnInterrupt, .requestRespond, .threadStart, .turnLookup, .backgroundTaskStop:
      return "Until this iPhone is paired with your Mac's hub, chatting is done on the Mac."
    case .threadPreview, .threadDiscover, .threadImport:
      return "Finding and importing sessions is done on the Mac."
    case .threadCreate:
      return "Starting a thread outside an environment is done on the Mac."
    case .turnAbandon, .threadReconcile, .workspaceReconcile, .workspaceStopLocalWork:
      return "Recovering and stopping local work is done on the Mac."
    case .connectionCatalog, .connectionAdd, .connectionRemove, .connectionInspect, .connectionLogin,
      .credentialAdd:
      return "Setting up connections is done on the Mac."
    case .serverAdd, .serverStart, .serverStatus, .serverLogs, .serverRestart, .serverStop, .serverInspect,
      .serverRemove:
      return "Running local servers is done on the Mac."
    case .projectLibraryList, .projectLibraryCreate, .projectInspect, .projectUsage,
      .projectSyncDisablePreviews,
      .projectSyncStart, .projectSyncStop, .projectSyncStatus, .projectSyncHistory, .projectSyncRestore,
      .projectSyncBackups, .projectSyncWriter, .projectSyncHandoff:
      return "Manage project sync on the Mac."
    case .deploymentConnect, .deploymentVerify, .deploymentDisconnect,
      .deploymentPack, .deploymentInspect, .deploymentPrepare, .deploymentConfigure, .deploymentSubmit,
      .deploymentStatus,
      .deploymentList, .deploymentReconcile, .deploymentCleanup:
      return "Review and manage deployments on the Mac."
    case .databaseStatus, .databaseBackup, .databaseRestore, .databaseImportSQLite:
      return "Managing the workspace database is done on the Mac."
    case .hubJoin, .hubStatus, .hubLeave, .hubPair, .hubPairStatus, .settingsRead, .settingsUpdate:
      return "Managing the hub and the Mac's settings is done on the Mac."
    default:
      return "This is done on the Mac."
    }
  }

  /// `onLocalWrite` is called (outside the transport's lock, so it must only hand off) after each
  /// command that wrote to the store; the host uses it to wake the uploader.
  ///
  /// `unavailable` is for a host whose real mirror cannot be used (it holds unsent edits in a schema
  /// this build cannot read): the transport answers reads from `store`, refuses every write with the
  /// reason, and lists the reason in Diagnostics.
  ///
  /// `relay` carries the phone's commands and live events (M8c); without one, those commands are
  /// refused. `now` is the monotonic clock of the placeholder's lifetime.
  public init(
    store: MirrorStore, version: String, onLocalWrite: (@Sendable () -> Void)? = nil,
    unavailable: String? = nil, relay: MirrorRelay? = nil,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
    wallNow: @escaping @Sendable () -> Date = { Date() }
  ) {
    (incoming, continuation) = AsyncStream.makeStream(of: Data.self)
    self.store = store
    self.version = version
    self.onLocalWrite = onLocalWrite
    self.unavailable = unavailable
    self.relay = relay
    self.now = now
    self.wallNow = wallNow
    let targets: AsyncStream<String>?
    if relay != nil {
      let (stream, targetContinuation) = AsyncStream.makeStream(of: String.self)
      targets = stream
      watchTargets = targetContinuation
    } else {
      targets = nil
      watchTargets = nil
    }
    let hello = HelloEnvelope(epoch: epoch, sequence: 0, coordinator: identity)
    if let line = try? NDJSON.encodeLine(hello) { continuation.yield(line) }
    guard let relay, let targets else { return }
    let watcher = Task {
      for await threadId in targets { await relay.watchOnly(threadId) }
    }
    // Subscribed here, not in the task: an update the relay has after `init` returns is never missed.
    let updates = relay.updates()
    let listener = Task { [weak self] in
      for await update in updates {
        guard let self else { return }
        self.receive(update)
      }
    }
    tasks.withLock { $0 = [watcher, listener] }
  }

  public func send(_ line: Data) async throws {
    // Diagnostics read the store (link, cursor, the undecodable count) without holding the lock, so
    // they never hold up other commands or `publish`; only the sequence is read under it.
    if let command = try? parseCommand(line), command.method == .diagnosticsRead {
      let sequence = try state.withLock { state in
        guard !state.closed else { throw Self.closedError }
        return state.sequence
      }
      let response: ResponseEnvelope
      do {
        response = .success(
          command.envelope.requestId, result: try JSONValue(encoding: try diagnostics(sequence: sequence)))
      } catch {
        response = .failure(command.envelope.requestId, error: WorkspaceError.from(error))
      }
      try state.withLock { state in
        guard !state.closed else { throw Self.closedError }
        continuation.yield(try NDJSON.encodeLine(response))
      }
      return
    }
    if let relay, let command = try? parseCommand(line), let method = Self.relayed[command.method] {
      if method == .threadHistory {
        try await relayHistory(command, relay: relay)
      } else {
        try await relayCommand(command, method: method, relay: relay)
      }
      return
    }
    let wrote = try state.withLock { state in
      guard !state.closed else { throw Self.closedError }
      state.wrote = false
      let response = respond(to: line, state: &state)
      continuation.yield(try NDJSON.encodeLine(response))
      return state.wrote
    }
    if wrote { onLocalWrite?() }
  }

  private static var closedError: WorkspaceError {
    WorkspaceError(.endpointUnavailable, "The mirror transport is closed.")
  }

  /// Only ordinary off-screen threads can be prepared without a relay overlay.
  /// Keep the foreground stream running throughout the read and animation.
  @concurrent public func prepareThread(id: String) async throws -> PreparedThread? {
    let position = state.withLock { streamPosition($0) }
    guard let candidate = store.beginPreparation(for: id),
      let thread = try store.thread(id: id), thread.userDeletedAt == nil
    else { return nil }
    var read = try read(thread, overlay: Overlay())
    read.position = position
    try Task.checkCancellation()
    let draft = try store.draft(threadId: id)
    let ready = read
    return PreparedThread(threadId: id) { [weak self] in
      guard let self else { return nil }
      let activated = self.state.withLockIfAvailable { state in
        guard !state.closed, state.overlays[id] == nil, state.placeholders[id] == nil,
          self.store.takePreparation(candidate)
        else { return false }
        self.focus(id, state: &state)
        return true
      }
      return activated == true ? (ready, draft) : nil
    }
  }

  /// A peek never changes the watch. Copy any started thread's overlay
  /// under the lock, then release it before querying the mirror.
  @concurrent public func peekThread(id: String, scope: ThreadPeek) async throws -> ThreadRead.Result {
    try Task.checkCancellation()
    let (started, overlay, position) = try state.withLock { state in
      guard !state.closed else { throw Self.closedError }
      return (startedThread(id, state: state), state.overlays[id], streamPosition(state))
    }
    guard let thread = try store.thread(id: id) ?? started, thread.userDeletedAt == nil else {
      throw WorkspaceError(.notFound, "Thread does not exist.")
    }
    var read = try read(thread, overlay: overlay, peek: scope)
    read.position = position
    return read
  }

  private func streamPosition(_ state: State) -> EventPosition {
    EventPosition(epoch: epoch, sequence: state.sequence)
  }

  /// The thread started here as `id`, while its placeholder still waits for the row.
  private func startedThread(_ id: String, state: State) -> ConversationThread? {
    state.placeholders[id].flatMap { $0.expires > now() ? $0.thread : nil }
  }

  /// The threads whose relayed state is held in memory (for tests).
  var overlaidThreadIds: Set<String> { state.withLock { Set($0.overlays.keys) } }

  public func close() async {
    state.withLock { state in
      state.closed = true
      continuation.finish()
    }
    watchTargets?.finish()
    for task in tasks.withLock({ $0 }) { task.cancel() }
  }

  /// Emits `connection.changed` per touched connection (its status and sign-in, and the whole row, so
  /// a new owner, label, or model list reaches the model as it does from the coordinator),
  /// `environment.changed` per touched environment, `thread.updated` per touched thread (with the row),
  /// `background_task.changed` per touched task still held and `background_task.removed` per removed one,
  /// `viewSettings.changed` (with the stored settings) when the view settings row was written, and
  /// `message.completed` carrying the `displayItem` for each touched item of the thread last read. Does
  /// nothing once closed.
  public func publish(_ batch: AppliedBatch) {
    var events: [AdapterEvent] = []
    let connections = (try? store.connections()) ?? []
    for connection in connections where batch.touchedConnectionIds.contains(connection.id) {
      // The phone holds no runtime connection of its own, so the transport field says so.
      let changed = AdapterEvent.connectionChanged(
        connectionId: connection.id, status: connection.status, authStatus: connection.authStatus,
        transport: .disconnected)
      events.append((try? changed.carrying(connection)) ?? changed)
    }
    for id in batch.touchedEnvironmentIds.sorted() { events.append(.environmentChanged(environmentId: id)) }
    // The whole usage rides on the event, so an open Connections page updates without a read.
    if !batch.touchedUsageIds.isEmpty, let usage = try? store.connectionUsage() {
      for entry in usage where batch.touchedUsageIds.contains(entry.connectionId) {
        if let value = try? JSONValue(encoding: entry) {
          events.append(
            AdapterEvent(kind: .usageChanged, connectionId: entry.connectionId, payload: ["usage": value]))
        }
      }
    }
    for id in batch.touchedThreadIds.sorted() {
      if let thread = try? store.thread(id: id), let event = try? AdapterEvent.threadUpdated(thread) {
        events.append(event)
      }
    }
    if batch.touchedViewSettings, let settings = try? store.viewSettings(),
      let event = try? AdapterEvent.viewSettingsChanged(settings)
    {
      events.append(event)
    }
    var synced: [(task: BackgroundTask, owner: String)] = []
    for id in batch.touchedTaskIds.sorted() {
      guard let task = try? store.backgroundTask(id: id), let thread = try? store.thread(id: task.threadId)
      else { continue }
      synced.append((task, thread.connectionId))
    }
    var removed: [AdapterEvent] = []
    for task in batch.removedTasks {
      let owner = (try? store.thread(id: task.threadId))?.connectionId ?? ""
      removed.append(.backgroundTaskRemoved(id: task.id, threadId: task.threadId, connectionId: owner))
    }
    var owners: [String: String] = [:]
    for item in batch.touchedItems where owners[item.threadId] == nil {
      owners[item.threadId] = (try? store.thread(id: item.threadId))?.connectionId ?? ""
    }
    state.withLock { state in
      guard !state.closed else { return }
      // The row replaces a started thread's placeholder. A thread the phone has not opened keeps
      // nothing in memory: reading it later reads the mirror, and the hub's watch cannot grow it.
      for id in batch.touchedThreadIds where state.placeholders[id] != nil {
        guard (try? store.thread(id: id)) != nil else { continue }
        state.placeholders[id] = nil
        if id != state.lastReadThreadId { state.overlays[id] = nil }
      }
      var open: [AdapterEvent] = []
      for item in batch.touchedItems where item.threadId == state.lastReadThreadId {
        let final =
          item.nativeItemId.flatMap { try? store.item(threadId: item.threadId, nativeItemId: $0) }?.final
          ?? (item.turnId == nil)
        var shown = item
        // A row uploaded before the relayed completion must not take the finished text back.
        if !final, let relayed = state.overlays[item.threadId]?.items[item.id], relayed.completed {
          shown = relayed.item
        }
        guard let payload = try? JSONValue(encoding: shown) else { continue }
        var kind = EventKind.messageCompleted
        if let native = item.nativeItemId, state.overlays[item.threadId]?.open.contains(native) == true {
          // Still streaming: announcing it complete would end its live text early.
          if final {
            state.overlays[item.threadId]?.open.remove(native)
          } else {
            kind = .messageStarted
          }
        }
        open.append(
          AdapterEvent(
            kind: kind, connectionId: owners[item.threadId] ?? "", threadId: item.threadId,
            turnId: item.turnId,
            nativeIds: item.nativeItemId.map { ["itemId": $0] } ?? [:], payload: ["displayItem": payload]))
      }
      catchUp(batch, state: &state)
      // A stop's reply held for the open thread outlives a synced row older than it, and the event says
      // what `thread.read` says.
      var tasks: [AdapterEvent] = []
      for (task, owner) in synced {
        var shown = task
        if let held = state.overlays[task.threadId]?.tasks[task.id] {
          if held.updatedAt > task.updatedAt {
            shown = held
          } else {
            state.overlays[task.threadId]?.tasks[task.id] = nil
          }
        }
        if let event = try? AdapterEvent.backgroundTaskChanged(shown, connectionId: owner) {
          tasks.append(event)
        }
      }
      for task in batch.removedTasks { state.overlays[task.threadId]?.tasks[task.id] = nil }
      emit(events + tasks + removed + open, state: &state)
    }
  }

  /// Forgets what relayed events said once the synced rows say as much: an item the mirror holds as
  /// final (or one a relayed completion never improved on), a turn the mirror holds as new, and a
  /// request the mirror holds.
  private func catchUp(_ batch: AppliedBatch, state: inout State) {
    let threads = Set(batch.touchedItems.map(\.threadId)).union(batch.touchedThreadIds)
    for threadId in threads {
      guard var overlay = state.overlays[threadId] else { continue }
      for item in batch.touchedItems where item.threadId == threadId {
        guard let relayed = overlay.items[item.id] else { continue }
        let final = item.nativeItemId.flatMap { try? store.item(threadId: threadId, nativeItemId: $0) }?.final
        if !relayed.completed || final == true || item.nativeItemId == nil { overlay.items[item.id] = nil }
      }
      if let versions = try? store.heldValues(.turn, threadId: threadId, ids: Set(overlay.turns.keys)) {
        for (id, updatedAt) in versions {
          if let relayed = overlay.turns[id], relayed.updatedAt <= updatedAt { overlay.turns[id] = nil }
        }
      }
      if let states = try? store.heldValues(
        .request, threadId: threadId, ids: overlay.resolved.union(overlay.requests.keys))
      {
        for (id, state) in states {
          overlay.requests[id] = nil
          if state != "pending" { overlay.resolved.remove(id) }
        }
      }
      state.overlays[threadId] = overlay
    }
  }

  // MARK: - Commands

  private var identity: CoordinatorIdentity {
    CoordinatorIdentity(version: version, pid: ProcessInfo.processInfo.processIdentifier)
  }

  private func respond(to line: Data, state: inout State) -> ResponseEnvelope {
    let requestId =
      (try? JSONCoding.decoder.decode(JSONValue.self, from: line))?["requestId"]?.stringValue ?? "unknown"
    do {
      // A write the phone cannot make is refused before `parseCommand` would ask it for an operationId.
      if let envelope = try? JSONCoding.decoder.decode(CommandEnvelope.self, from: line),
        envelope.protocolVersion == protocolVersion, envelope.kind == "command",
        let method = WorkspaceProtocol.Method(rawValue: envelope.method), !Self.served.contains(method),
        relay == nil || Self.relayed[method] == nil
      {
        throw Self.refused(method)
      }
      let command = try parseCommand(line)
      return .success(command.envelope.requestId, result: try handle(command, state: &state))
    } catch {
      return .failure(requestId, error: WorkspaceError.from(error))
    }
  }

  private func handle(_ command: ParsedCommand, state: inout State) throws -> JSONValue {
    switch command.method {
    case .systemPing:
      return try JSONValue(
        encoding: SystemPing.Result(
          epoch: epoch, sequence: state.sequence, coordinator: identity, startedAt: startedAt))
    case .eventsSnapshot:
      return try JSONValue(
        encoding: EventsSnapshot.Result(
          epoch: epoch, sequence: state.sequence, connections: try store.connections(),
          threads: try store.threads(includeArchived: true, connectionId: nil, query: nil), activeTurns: [],
          presence: relay == nil
            ? nil
            : PresenceSnapshot(
              link: state.link, hosts: state.hosts.values.sorted { $0.deviceId < $1.deviceId })))
    case .eventsReplay:
      // Events are never buffered: within this epoch there is nothing the client missed (each
      // client gets every event this transport emits); any other epoch needs a snapshot.
      let params = try command.params(for: EventsReplay.self)
      guard params.epoch == epoch else {
        throw WorkspaceError(
          .snapshotRequired, "Event position is no longer replayable; fetch a snapshot.",
          details: ["epoch": .string(epoch), "sequence": .number(Double(state.sequence))])
      }
      return try JSONValue(encoding: EventsReplay.Result(events: []))
    case .usageRead:
      return try JSONValue(encoding: UsageRead.Result(usage: try store.connectionUsage()))
    case .connectionList:
      let params = try command.params(for: ConnectionList.self)
      let all = try store.connections()
      return try JSONValue(
        encoding: ConnectionList.Result(
          connections: params.includeDisabled == true ? all : all.filter(\.enabled)))
    case .threadList:
      let params = try command.params(for: ThreadList.self)
      return try JSONValue(
        encoding: ThreadList.Result(
          threads: try store.threads(
            includeArchived: params.includeArchived ?? false, connectionId: params.connectionId,
            query: params.query)))
    case .threadRead:
      let params = try command.params(for: ThreadRead.self)
      expirePlaceholders(state: &state)
      let thread: ConversationThread
      if let stored = try store.thread(id: params.threadId), stored.userDeletedAt == nil {
        thread = stored
        state.placeholders[stored.id] = nil
      } else if let placeholder = state.placeholders[params.threadId], let started = placeholder.thread {
        thread = started
        if !params.peek { state.placeholders[started.id]?.read = true }
      } else {
        throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.")
      }
      // A peek (a neighbour tab, a background refetch) leaves the watch and the overlays where they are.
      if !params.peek { focus(thread.id, state: &state) }
      var read = try read(thread, overlay: state.overlays[thread.id])
      read.position = streamPosition(state)
      return try JSONValue(encoding: read)
    case .threadBrief:
      let params = try command.params(for: ThreadBrief.self)
      guard
        let thread = try store.thread(id: params.threadId) ?? startedThread(params.threadId, state: state),
        thread.userDeletedAt == nil
      else { throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.") }
      return try JSONValue(
        encoding: try brief(thread, overlay: state.overlays[thread.id], details: params.details == true))
    case .draftRead:
      let params = try command.params(for: DraftRead.self)
      return try JSONValue(encoding: DraftRead.Result(draft: try store.draft(threadId: params.threadId)))
    case .serverList:
      return try JSONValue(encoding: ServerList.Result(servers: []))
    case .workspaceActiveWork:
      return try JSONValue(encoding: WorkspaceActiveWork.Result(turns: [], servers: []))
    case .environmentList:
      return try JSONValue(encoding: EnvironmentList.Result(environments: try store.environments()))
    case .environmentRename:
      try refuseWhileUnavailable()
      let params = try command.params(for: EnvironmentRename.self)
      guard let environment = try store.renameEnvironment(id: params.environmentId, name: params.name) else {
        throw WorkspaceError(.notFound, "Environment \(params.environmentId) does not exist.")
      }
      state.wrote = true
      emit([.environmentChanged(environmentId: environment.id)], state: &state)
      return try JSONValue(encoding: EnvironmentRename.Result(environment: environment))
    case .threadDelete:
      try refuseWhileUnavailable()
      let params = try command.params(for: ThreadDelete.self)
      guard let before = try store.thread(id: params.threadId),
        let thread = try store.deleteThread(id: params.threadId, at: Timestamp.now())
      else { throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.") }
      if before.userDeletedAt == nil {
        state.wrote = true
        state.placeholders[thread.id] = nil
        emit([try AdapterEvent.threadUpdated(thread)], state: &state)
      }
      return try JSONValue(encoding: ThreadDelete.Result(thread: thread))
    case .threadUpdate:
      try refuseWhileUnavailable()
      let params = try command.params(for: ThreadUpdate.self)
      guard try store.thread(id: params.threadId)?.userDeletedAt == nil else {
        throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.")
      }
      guard
        let thread = try store.updateThread(
          id: params.threadId, title: params.title, pinned: params.pinned, archived: params.archived,
          model: params.model, permission: params.permission, tasksSeenAt: params.tasksSeenAt)
      else { throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.") }
      state.wrote = true
      emit([try AdapterEvent.threadUpdated(thread)], state: &state)
      return try JSONValue(encoding: ThreadUpdate.Result(thread: thread))
    case .threadMarkRead:
      try refuseWhileUnavailable()
      let params = try command.params(for: ThreadMarkRead.self)
      guard let before = try store.thread(id: params.threadId),
        let after = try store.markRead(threadId: params.threadId, turnId: params.turnId)
      else { throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.") }
      state.wrote = true
      // Viewers hear about a change only, as they do from the Mac.
      if before.readTurnId != after.readTurnId {
        emit([try AdapterEvent.threadUpdated(after)], state: &state)
      }
      return try JSONValue(encoding: ThreadMarkRead.Result(thread: after))
    case .draftSave:
      try refuseWhileUnavailable()
      let params = try command.params(for: DraftSave.self)
      let draft = try store.saveDraft(threadId: params.threadId, text: params.text)
      state.wrote = true
      return try JSONValue(encoding: DraftSave.Result(draft: draft))
    case .viewSettingsGet:
      return try JSONValue(encoding: try store.viewSettings())
    case .viewSettingsSet:
      try refuseWhileUnavailable()
      let params = try command.params(for: ViewSettingsSet.self)
      let before = try store.viewSettings()
      let settings = try store.setViewSettings(
        arrangement: params.arrangement, showArchived: params.showArchived)
      state.wrote = true
      // Viewers hear about a change only, as they do from the Mac.
      if settings != before { emit([try AdapterEvent.viewSettingsChanged(settings)], state: &state) }
      return try JSONValue(encoding: settings)
    default:
      // `diagnostics.read` is answered in `send`, outside the lock.
      throw Self.refused(command.method)
    }
  }

  /// The thread as the mirror holds it, with what relayed events said that the rows do not say yet.
  private func read(
    _ thread: ConversationThread, overlay: Overlay?, peek: ThreadPeek? = nil
  ) throws
    -> ThreadRead.Result
  {
    var turns: [Turn]
    var items: [DisplayItem]
    var requests: [RuntimeRequest]
    let history: ThreadHistoryState
    if let peek {
      (turns, items, requests, history) = try store.peekRows(
        threadId: thread.id, limit: peek.itemLimit, operationId: peek.pendingOperationId)
    } else {
      turns = try store.turns(threadId: thread.id)
      (items, history) = try store.transcript(threadId: thread.id)
      requests = try store.requests(threadId: thread.id)
    }
    // A day of ended tasks, as the Mac's `thread.read` answers.
    let endedSince = Timestamp.string(from: wallNow().addingTimeInterval(-24 * 60 * 60))
    var tasks =
      peek?.itemLimit == 0 ? [] : try store.backgroundTasks(threadId: thread.id, endedSince: endedSince)
    guard let overlay else {
      var result = ThreadRead.Result(
        thread: thread, turns: turns, items: items, requests: requests.filter { $0.state == .pending })
      result.backgroundTasks = tasks
      result.history = history
      return result
    }
    let finished = Set(turns.filter { $0.status == .terminal }.map(\.id))
    let summary = peek?.itemLimit == 0
    for turn in overlay.turns.values {
      if summary && (peek?.pendingOperationId == nil || turn.operationId != peek?.pendingOperationId) {
        continue
      }
      if let index = turns.firstIndex(where: { $0.id == turn.id }) {
        if turns[index].updatedAt < turn.updatedAt { turns[index] = turn }
      } else {
        turns.append(turn)
      }
    }
    for (item, completed) in overlay.items.values where !summary {
      if let index = items.firstIndex(where: { $0.id == item.id }) {
        let final = items[index].turnId.map(finished.contains) ?? true
        if completed, !final { items[index] = item }
      } else {
        items.append(item)
      }
    }
    // A resolved row may have landed since the overlay was copied. A peek
    // reads pending requests only, so check those IDs before reviving any.
    let stored =
      peek == nil
      ? [:]
      : try store.heldValues(
        .request, threadId: thread.id, ids: Set(overlay.requests.keys))
    for request in overlay.requests.values
    where stored[request.id] == nil && !requests.contains(where: { $0.id == request.id }) {
      // A swiped question is gone here, whether or not its row has arrived.
      if (try? store.isQueuedDismissal(request)) == true { continue }
      requests.append(request)
    }
    turns.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    items.sort { ($0.sequence, $0.id) < ($1.sequence, $1.id) }
    requests.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    for task in overlay.tasks.values where !summary {
      if let index = tasks.firstIndex(where: { $0.id == task.id }) {
        if tasks[index].updatedAt < task.updatedAt { tasks[index] = task }
      } else if task.endedAt.map({ $0 >= endedSince }) ?? true {
        // A held reply keeps to the same day of ended tasks as the rows.
        tasks.append(task)
      }
    }
    tasks.sort { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    var result = ThreadRead.Result(
      thread: thread, turns: turns, items: items,
      requests: requests.filter { $0.state == .pending && !overlay.resolved.contains($0.id) })
    result.backgroundTasks = tasks
    result.history = history
    return result
  }

  /// `thread.brief` as the coordinator answers it, from the mirror's rows and what relayed events said
  /// that they do not say yet. Changes nothing.
  private func brief(
    _ thread: ConversationThread, overlay: Overlay?, details: Bool
  ) throws -> ThreadBrief.Result {
    var brief = ThreadBrief.Result(
      threadId: thread.id, requests: try read(thread, overlay: overlay, peek: ThreadPeek()).requests)
    guard details else { return brief }
    let held = overlay.map {
      MirrorStore.HeldRows(turns: Array($0.turns.values), items: Array($0.items.values))
    }
    let (turn, items, reply) = try store.briefDetails(
      threadId: thread.id, held: held ?? MirrorStore.HeldRows())
    brief.turn = turn
    brief.steps = turn.map(BriefRules.isWorking) == true ? BriefRules.stepsInProgress(items) : []
    brief.excerpt = reply.flatMap(PreviewText.replyExcerpt)
    return brief
  }

  /// Makes `threadId` the open thread: the one whose items are published and the one watched. The
  /// previous thread's relayed state is forgotten, unless it is a started thread still waiting for
  /// its row.
  private func focus(_ threadId: String, state: inout State) {
    guard state.lastReadThreadId != threadId else { return }
    if let previous = state.lastReadThreadId, state.placeholders[previous] == nil {
      state.overlays[previous] = nil
    }
    state.lastReadThreadId = threadId
    if state.overlays[threadId] == nil { state.overlays[threadId] = Overlay() }
    watchTargets?.yield(threadId)
  }

  private func expirePlaceholders(state: inout State) {
    let now = now()
    for (id, placeholder) in state.placeholders where placeholder.expires <= now {
      state.placeholders[id] = nil
      if (try? store.thread(id: id)) == nil { state.overlays[id] = nil }
    }
  }

  // MARK: - The relay

  /// Sends one of the phone's commands to the Mac and answers with the Mac's reply, outside the lock.
  private func relayCommand(_ command: ParsedCommand, method: RelayMethod, relay: MirrorRelay) async throws {
    let requestId = command.envelope.requestId
    try state.withLock { if $0.closed { throw Self.closedError } }
    let operationId = command.envelope.operationId.flatMap { $0.isEmpty ? nil : $0 }
    let id =
      (method == .turnSend || method == .threadStart ? operationId : nil) ?? UUID().uuidString.lowercased()
    var started: ThreadStart.Params?
    if method == .threadStart {
      do {
        started = try command.params(for: ThreadStart.self)
      } catch {
        try answer(.failure(requestId, error: WorkspaceError.from(error)))
        return
      }
    }
    if let started {
      state.withLock { state in
        guard (try? store.thread(id: started.threadId)) == nil else { return }
        if state.placeholders[started.threadId] == nil {
          state.placeholders[started.threadId] = Placeholder(
            expires: now().advanced(by: Self.placeholderLifetime))
        }
        if state.overlays[started.threadId] == nil { state.overlays[started.threadId] = Overlay() }
      }
    }
    var result = await relay.command(id: id, method: method, params: command.params)
    if method == .environmentCreate || method == .environmentUpdate, case .success(let value) = result,
      var edited = try? value.decode(EnvironmentCreate.Result.self)
    {
      edited.environment.ownerDeviceId =
        (try? store.environments())?.first { $0.id == edited.environment.id }?
        .ownerDeviceId
      if let patched = try? JSONValue(encoding: edited) { result = .success(patched) }
    }
    if let started, settle(started.threadId, result) {
      // Before the refusal is answered, so it goes out ahead of any watch the caller asks for next.
      await relay.releaseAutoWatch(started.threadId)
    }
    switch result {
    case .success(let value) where method == .backgroundTaskStop:
      try answerStop(requestId, value)
    case .success(let value): try answer(.success(requestId, result: value))
    case .failure(let error): try answer(.failure(requestId, error: error))
    }
  }

  /// Answers `thread.history` with a page read from the Mac. Nothing of it is kept here.
  private func relayHistory(_ command: ParsedCommand, relay: MirrorRelay) async throws {
    let requestId = command.envelope.requestId
    try state.withLock { if $0.closed { throw Self.closedError } }
    let response: ResponseEnvelope
    do {
      let params = try command.params(for: ThreadHistory.self)
      let page = try await relay.historyPage(threadId: params.threadId, before: params.before)
      response = .success(requestId, result: try JSONValue(encoding: page))
    } catch {
      response = .failure(requestId, error: WorkspaceError.from(error))
    }
    try answer(response)
  }

  /// Answers `backgroundTask.stop` with the Mac's reply. Under one hold of the lock, so the events go out
  /// ahead of the answer: each returned row newer than the mirror's is held in its thread's overlay (the
  /// open thread has one) and announced with `background_task.changed`. The answer is the reply unchanged.
  private func answerStop(_ requestId: String, _ value: JSONValue) throws {
    // An undecodable reply goes to the caller as it is, with nothing held or announced, on purpose.
    let returned = (try? value.decode(BackgroundTaskStop.Result.self))?.tasks ?? []
    try state.withLock { state in
      guard !state.closed else { throw Self.closedError }
      var events: [AdapterEvent] = []
      var owners: [String: String] = [:]
      for task in returned {
        // Read under the lock, as `publish` and `thread.read` read: a row sync already applied (and
        // announced) at or after the reply's is never undone by it.
        if let stored = try? store.backgroundTask(id: task.id), stored.updatedAt >= task.updatedAt {
          continue
        }
        if owners[task.threadId] == nil {
          owners[task.threadId] = (try? store.thread(id: task.threadId))?.connectionId ?? ""
        }
        state.overlays[task.threadId]?.tasks[task.id] = task
        if let event = try? AdapterEvent.backgroundTaskChanged(
          task, connectionId: owners[task.threadId] ?? "")
        {
          events.append(event)
        }
      }
      emit(events, state: &state)
      continuation.yield(try NDJSON.encodeLine(ResponseEnvelope.success(requestId, result: value)))
    }
  }

  private func answer(_ response: ResponseEnvelope) throws {
    try state.withLock { state in
      guard !state.closed else { throw Self.closedError }
      continuation.yield(try NDJSON.encodeLine(response))
    }
  }

  /// After `thread.start`'s reply: an accepted start gives the placeholder its thread and turn; a
  /// refusal (no turn was made) removes it and returns true, so the caller gives back the hub's
  /// auto-watch of the thread. A start that is not confirmed, or whose turn exists but failed, keeps
  /// waiting for its row.
  private func settle(_ threadId: String, _ result: MirrorRelay.Reply) -> Bool {
    state.withLock { state in
      switch result {
      case .success(let value):
        guard state.placeholders[threadId] != nil, let started = try? value.decode(ThreadStart.Result.self)
        else { return false }
        state.placeholders[threadId]?.thread = started.thread
        state.placeholders[threadId]?.expires = now().advanced(by: Self.placeholderLifetime)
        state.overlays[threadId, default: Overlay()].turns[started.turn.id] = started.turn
        state.overlays[threadId]?.connectionId = started.thread.connectionId
        return false
      case .failure(let error):
        if error.code == MirrorRelay.notConfirmedCode || error.details?["turnId"] != nil { return false }
        if state.placeholders[threadId] != nil {
          state.placeholders[threadId] = nil
          if state.lastReadThreadId != threadId { state.overlays[threadId] = nil }
        }
        return true
      }
    }
  }

  /// One update from the relay, in order.
  private func receive(_ update: MirrorRelay.Update) {
    state.withLock { state in
      guard !state.closed else { return }
      switch update {
      case .link(let link):
        let phase: HubLinkStatus.State
        switch link {
        case .connected: phase = .connected
        case .connecting: phase = .connecting
        case .stopped: phase = .offline
        }
        guard phase != state.link else { return }
        let dropped = state.link == .connected
        state.link = phase
        if phase != .connected { state.hosts = [:] }
        if let event = try? AdapterEvent.hostPresence(nil, link: phase) { emit([event], state: &state) }
        // The relay reports the watched thread's gap; a started thread the hub watched on its own
        // (not read yet) lost its events too.
        if dropped {
          for id in state.placeholders.keys.sorted() where id != state.lastReadThreadId {
            gap(id, state: &state)
          }
        }
      case .presence(let hosts):
        let presences = hosts.map {
          HostPresence(deviceId: $0.deviceId, name: $0.name, online: $0.online, lastSeenAt: $0.lastSeenAt)
        }
        // Each frame is the whole set: a Mac missing from it (revoked) is dropped.
        if state.link == .connected {
          state.hosts = Dictionary(presences.map { ($0.deviceId, $0) }, uniquingKeysWith: { _, new in new })
        }
        if let event = try? AdapterEvent.hostPresence(hosts: presences, link: state.link) {
          emit([event], state: &state)
        }
      case .event(let event):
        relayed(event, state: &state)
      case .gap(let threadId):
        gap(threadId, state: &state)
      }
    }
  }

  /// Re-emits one relayed event, keeping what it says about the open or a started thread.
  private func relayed(_ event: AdapterEvent, state: inout State) {
    expirePlaceholders(state: &state)
    guard let threadId = event.threadId, var overlay = state.overlays[threadId] else {
      emit([event], state: &state)
      return
    }
    // Before a started thread's first read, its events are held, not shown.
    let holding = state.placeholders[threadId].map { !$0.read } ?? false
    if holding {
      guard (state.placeholders[threadId]?.held ?? 0) < Self.placeholderEvents else {
        if let native = event.nativeIds["itemId"], event.kind == .messageDelta {
          overlay.owed[native] = nil
          overlay.muted.insert(native)
          state.overlays[threadId] = overlay
        }
        return
      }
      state.placeholders[threadId]?.held += 1
    }
    overlay.connectionId = event.connectionId
    var out = event
    switch event.kind {
    case .messageDelta:
      guard let native = event.nativeIds["itemId"], let text = event.payload["delta"]?.stringValue else {
        break
      }
      let isCatchUp = event.payload["catchUp"]?.boolValue == true
      // A catch-up carries the whole text, so a gap's mute no longer applies.
      if isCatchUp, !overlay.completed.contains(native) { overlay.muted.remove(native) }
      if overlay.completed.contains(native) || overlay.muted.contains(native)
        || (try? store.item(threadId: threadId, nativeItemId: native))?.final == true
      {
        state.overlays[threadId] = overlay
        return
      }
      if isCatchUp {
        if holding {
          // Nothing reached the model yet: the catch-up is all that is owed.
          overlay.owed[native] = text
          state.overlays[threadId] = overlay
          return
        }
        overlay.owed[native] = nil
        overlay.open.insert(native)
        let shown = overlay.shown[native] ?? ""
        var rest = text
        if text.unicodeScalars.starts(with: shown.unicodeScalars) {
          rest = String(String.UnicodeScalarView(text.unicodeScalars.dropFirst(shown.unicodeScalars.count)))
          state.overlays[threadId] = overlay
          if rest.isEmpty { return }
        } else {
          state.overlays[threadId] = overlay
          emit(cleared(native, threadId: threadId, state: state).map { [$0] } ?? [], state: &state)
        }
        out.payload = Self.merged(event.payload, ["delta": .string(rest), "catchUp": nil])
        emit([out], state: &state)
        return
      }
      if holding {
        overlay.owed[native, default: ""] += text
      } else {
        if let owed = overlay.owed.removeValue(forKey: native) {
          out.payload = Self.merged(event.payload, ["delta": .string(owed + text)])
        }
        overlay.open.insert(native)
      }
    case .messageStarted, .toolStarted, .messageCompleted, .toolCompleted:
      guard let item = try? event.payload["displayItem"]?.decode(DisplayItem.self) else { break }
      let completed = event.kind == .messageCompleted || event.kind == .toolCompleted
      // A late start never undoes a completion, here or in the model, to which a later event is the newer.
      if !completed, overlay.items[item.id]?.completed == true || hasEnded(item) {
        state.overlays[threadId] = overlay
        return
      } else {
        overlay.items[item.id] = (item, completed)
      }
      if completed, let native = item.nativeItemId {
        overlay.completed.insert(native)
        overlay.open.remove(native)
        overlay.muted.remove(native)
        overlay.owed[native] = nil
      }
    case .turnAcknowledged, .turnStateChanged, .turnFinished:
      if let turn = try? event.payload["turn"]?.decode(Turn.self) { overlay.turns[turn.id] = turn }
      // The model drops every live text of the thread when a turn finishes.
      if event.kind == .turnFinished { overlay.open = [] }
    case .runtimeRequestOpened:
      if let request = try? event.payload["runtimeRequest"]?.decode(RuntimeRequest.self),
        request.state == .pending
      {
        overlay.requests[request.id] = request
        overlay.resolved.remove(request.id)
      }
    case .runtimeRequestResolved, .runtimeRequestExpired:
      if let request = try? event.payload["runtimeRequest"]?.decode(RuntimeRequest.self) {
        overlay.requests[request.id] = nil
        overlay.resolved.insert(request.id)
      }
    default:
      break
    }
    state.overlays[threadId] = overlay
    if !holding { emit([out], state: &state) }
  }

  /// Whether sync has brought the end of an item that the relay, running behind, says began. A tool can go on
  /// after its turn, as an agent does, so a tool has ended only once its own row says so.
  private func hasEnded(_ item: DisplayItem) -> Bool {
    guard let native = item.nativeItemId,
      let stored = try? store.item(threadId: item.threadId, nativeItemId: native), stored.final
    else { return false }
    return item.role != .tool || stored.item.payload["endedAt"] != nil
  }

  /// Events for `threadId` may have been lost: each open message's live text ends with its item as last
  /// known, and its later deltas wait for its completion, a catch-up, or sync.
  private func gap(_ threadId: String, state: inout State) {
    guard var overlay = state.overlays[threadId] else { return }
    var events: [AdapterEvent] = []
    for native in overlay.open.sorted() {
      overlay.muted.insert(native)
      if let event = cleared(native, threadId: threadId, state: state) { events.append(event) }
    }
    for native in overlay.owed.keys { overlay.muted.insert(native) }
    overlay.owed = [:]
    overlay.open = []
    state.overlays[threadId] = overlay
    emit(events, state: &state)
  }

  /// The `message.completed` that ends an item's live text in the model, carrying the item as last
  /// known and marked `unfinished`, because the item may go on; nil when the item is not known.
  private func cleared(_ native: String, threadId: String, state: State) -> AdapterEvent? {
    let overlay = state.overlays[threadId]
    let known =
      overlay?.items.values.first { $0.item.nativeItemId == native }?.item
      ?? (try? store.item(threadId: threadId, nativeItemId: native))?.item
    guard let known, let payload = try? JSONValue(encoding: known) else { return nil }
    return AdapterEvent(
      kind: .messageCompleted, connectionId: overlay?.connectionId ?? "", threadId: threadId,
      turnId: known.turnId, nativeIds: ["itemId": native],
      payload: ["displayItem": payload, "unfinished": true])
  }

  /// `payload` with `fields` set; a nil value removes the key.
  private static func merged(_ payload: JSONValue, _ fields: [String: JSONValue?]) -> JSONValue {
    var object: [String: JSONValue] = [:]
    if case .object(let existing) = payload { object = existing }
    for (key, value) in fields { object[key] = value }
    return .object(object)
  }

  /// Keeps `shown` as the model's live text: a delta adds to it, and what clears the model's (an item's
  /// completion, the turn finishing) clears it.
  private static func track(_ event: AdapterEvent, overlay: inout Overlay) {
    switch event.kind {
    case .messageDelta:
      if let native = event.nativeIds["itemId"], let text = event.payload["delta"]?.stringValue {
        overlay.shown[native, default: ""] += text
      }
    case .messageCompleted, .toolCompleted:
      if let native = (try? event.payload["displayItem"]?.decode(DisplayItem.self))?.nativeItemId {
        overlay.shown[native] = nil
      }
    case .turnFinished:
      overlay.shown = [:]
    default:
      break
    }
  }

  private func refuseWhileUnavailable() throws {
    if let unavailable { throw WorkspaceError(.endpointUnavailable, unavailable) }
  }

  private static func refused(_ method: WorkspaceProtocol.Method) -> WorkspaceError {
    WorkspaceError(
      .unsupportedCapability, refusal(for: method), details: ["method": .string(method.rawValue)])
  }

  /// Numbers and sends events while the lock is held, so they precede the command's response.
  private func emit(_ events: [AdapterEvent], state: inout State) {
    for event in events {
      if let threadId = event.threadId, state.overlays[threadId] != nil {
        Self.track(event, overlay: &state.overlays[threadId]!)
      }
      state.sequence += 1
      let envelope = EventEnvelope(epoch: epoch, sequence: state.sequence, event: event)
      if let line = try? NDJSON.encodeLine(envelope) { continuation.yield(line) }
    }
  }

  private func diagnostics(sequence: Int) throws -> DiagnosticsReport {
    let link = try store.link()
    let directory = (store.path as NSString).deletingLastPathComponent
    let coordinator = CoordinatorInfo(
      version: version, pid: ProcessInfo.processInfo.processIdentifier, startedAt: startedAt, epoch: epoch,
      sequence: sequence, runtimeDir: directory, dataDir: directory, socketPath: "mirror",
      databasePath: store.path, host: link?.deviceName ?? "iPhone")
    let undecodable = try store.undecodableRowCount()
    let sync = link.map {
      SyncDiagnostic(
        hubURL: $0.hubURL, deviceName: $0.deviceName, cursor: store.cursor, lastSyncAt: $0.lastSyncAt,
        lastError: $0.lastError, undecodableRows: undecodable, pendingUploads: store.outboxCount,
        refusedUploads: (try? store.refusedUploads) ?? 0)
    }
    var errors = link?.lastError.map { [RecentError(scope: "sync", code: "sync_failed", message: $0)] } ?? []
    if let unavailable {
      errors.insert(RecentError(scope: "mirror", code: "mirror_unreadable", message: unavailable), at: 0)
    }
    return DiagnosticsReport(
      coordinator: coordinator, host: Self.host, runtimes: [], recentErrors: errors, sync: sync)
  }

  private static var host: HostInfo {
    #if os(iOS)
      let platform = "iOS"
    #else
      let platform = "macOS"
    #endif
    #if arch(arm64)
      let arch = "arm64"
    #else
      let arch = "x86_64"
    #endif
    return HostInfo(
      platform: platform, arch: arch, release: ProcessInfo.processInfo.operatingSystemVersionString)
  }
}
