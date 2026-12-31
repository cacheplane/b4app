import Foundation
import SQLite3
import Synchronization
import WorkspaceProtocol
import WorkspaceSync

/// The hub this device has joined. `tokenRef` names the device token in the secret store; the token
/// itself is never stored here.
public struct MirrorLink: Codable, Sendable, Equatable {
  public var hubURL: String
  public var deviceId: String
  public var deviceName: String
  public var tokenRef: String
  public var orgSlug: String
  public var username: String
  public var lastSyncAt: String?
  public var lastError: String?
  // Signing in (sign-in plan, Task 14). Optional, so a link stored before them still decodes.
  /// The hub user's id, from the sign-in.
  public var userId: String?
  /// The user's display name and the org's name, as the profile button and the sign-in screen say them.
  public var displayName: String?
  public var orgName: String?
  /// Signed up, not named yet: the phone shows onboarding until `PUT /v1/me/profile`.
  public var needsOnboarding: Bool?
  /// The flavour of the build that wrote the link (`PhoneFlavor`'s raw value). Every link written since
  /// the flavoured storage sets it; nil marks one from before, which may be another flavour's.
  public var flavor: String?

  public init(
    hubURL: String, deviceId: String, deviceName: String, tokenRef: String, orgSlug: String, username: String,
    lastSyncAt: String? = nil, lastError: String? = nil, userId: String? = nil, displayName: String? = nil,
    orgName: String? = nil, needsOnboarding: Bool? = nil, flavor: String? = nil
  ) {
    self.hubURL = hubURL
    self.deviceId = deviceId
    self.deviceName = deviceName
    self.tokenRef = tokenRef
    self.orgSlug = orgSlug
    self.username = username
    self.lastSyncAt = lastSyncAt
    self.lastError = lastError
    self.userId = userId
    self.displayName = displayName
    self.orgName = orgName
    self.needsOnboarding = needsOnboarding
    self.flavor = flavor
  }
}

/// What one `apply` changed, for the transport to turn into events: threads (their own rows, and the
/// thread of every turn and runtime request written), environments (their rows and their folders'),
/// connections, the display items written (as they now read), whether the view settings row changed,
/// how many changes were not applied, and how many rows the batch wrote that this build cannot decode
/// (stored, but left out of reads). A change whose clocked columns all lost to newer clocks wrote
/// nothing: it touches nothing and is not counted as skipped.
public struct AppliedBatch: Sendable, Equatable {
  public var touchedThreadIds: Set<String>
  public var touchedItems: [DisplayItem]
  public var touchedConnectionIds: Set<String>
  public var touchedEnvironmentIds: Set<String>
  /// Connections whose `connectionUsage` row changed.
  public var touchedUsageIds: Set<String>
  /// The view settings row (`viewSettings`, id `view`) was written.
  public var touchedViewSettings: Bool
  /// Background tasks written (inserted or updated).
  public var touchedTaskIds: Set<String>
  /// Background tasks deleted, with the thread each belonged to.
  public var removedTasks: [RemovedTask]
  public var skipped: Int
  public var undecodableRows: Int

  public init(
    touchedThreadIds: Set<String> = [], touchedItems: [DisplayItem] = [],
    touchedConnectionIds: Set<String> = [], touchedEnvironmentIds: Set<String> = [],
    touchedUsageIds: Set<String> = [], touchedViewSettings: Bool = false,
    touchedTaskIds: Set<String> = [], removedTasks: [RemovedTask] = [], skipped: Int = 0,
    undecodableRows: Int = 0
  ) {
    self.touchedTaskIds = touchedTaskIds
    self.removedTasks = removedTasks
    self.touchedThreadIds = touchedThreadIds
    self.touchedItems = touchedItems
    self.touchedConnectionIds = touchedConnectionIds
    self.touchedEnvironmentIds = touchedEnvironmentIds
    self.touchedUsageIds = touchedUsageIds
    self.touchedViewSettings = touchedViewSettings
    self.skipped = skipped
    self.undecodableRows = undecodableRows
  }
}

/// A background task a batch deleted, and the thread it belonged to.
public struct RemovedTask: Sendable, Equatable {
  public var id: String
  public var threadId: String

  public init(id: String, threadId: String) {
    self.id = id
    self.threadId = threadId
  }
}

/// Why a mirror file could not be opened as this build's schema.
public enum MirrorStoreError: Error, Equatable, CustomStringConvertible {
  /// The file's schema is newer than this build knows, or migrating it failed. The file is left as
  /// it was. `outboxEmpty` is true when it holds no unsent edits (no outbox table, or an empty one),
  /// so `MirrorStore.rebuild(path:)` loses nothing; otherwise the host keeps the file and reports.
  case needsRebuild(outboxEmpty: Bool)

  public var description: String {
    switch self {
    case .needsRebuild(true):
      "The mirror database needs rebuilding: this build cannot read its schema."
    case .needsRebuild(false):
      "The mirror database needs rebuilding, but it holds edits not yet uploaded, so it was kept."
    }
  }
}

/// A mirror of the Mac's synced tables in the system SQLite, fed by the hub's change feed, plus the
/// phone's own edits. Replay follows `WorkspaceDatabase.replay` on the Mac (an insert upserts the
/// provided columns, an update sets one column, a delete deletes, and a change that violates a
/// constraint, such as a row whose parent is missing, is skipped and counted), except that the
/// `SyncColumns.clocked` columns merge last-writer-wins, as `WorkspaceDatabase.applyRemote` does:
/// each applies only when the change's clock is greater (bytewise) than the column's `columnClocks`
/// entry (a missing entry is older), and then the entry advances. An insert counts as one write per
/// clocked column at its clock. Every received clock, clamped first when more than five minutes ahead
/// of the wall clock, is folded into `clock`, so a later local edit sorts after it.
///
/// Rows read back through the protocol's `Codable` types. A row this build cannot decode (a value a
/// newer Mac wrote) is kept, left out of reads, and counted: per batch in
/// `AppliedBatch.undecodableRows`, and in total by `undecodableRowCount()`.
///
/// The mirror never stores a connection's `authReference`, `localServerId`, or `target`, whatever
/// arrives: the Mac blanks them before upload, and the mirror does not rely on that.
///
/// Every statement runs on one serial queue over one connection.
public final class MirrorStore: @unchecked Sendable {
  /// The SQLite file, or `:memory:`.
  public let path: String
  /// Stamps the phone's edits; its device id is the link's (`local` before joining).
  public let clock: HybridClock
  let db: OpaquePointer
  private let queue = DispatchQueue(label: "b4app.mirror.store")
  let wall: @Sendable () -> UInt64
  /// Column names and declared types per synced table, read from the schema at open.
  var columns: [String: [String: String]] = [:]
  /// The highest outbox `deviceSeq` that may already be at the hub: every row handed to a push this
  /// session, and every row that existed when the file was opened (an earlier process may have sent it
  /// before it stopped). A local write collapses only into queued rows above it, never into one the hub
  /// may hold, whose resend would be ignored as a repeat. Read and written only inside `locked`.
  var sentThrough = 0

  /// Opens (creating when missing) and migrates the file. Throws `MirrorStoreError.needsRebuild` when
  /// its schema is newer than this build's or a migration fails, leaving the file untouched.
  public convenience init(path: String) throws {
    try self.init(path: path, wall: epochMillis)
  }

  convenience init(path: String, wall: @escaping @Sendable () -> UInt64) throws {
    try self.init(path: path, wall: wall, readOnly: false)
  }

  /// Opens the file for reading only, for the widget extension: no creating, no pragmas that write, no
  /// migration, and `query_only` so a write fails even through a mistake here. The file must already be
  /// at this build's schema version, or this throws `MirrorStoreError.needsRebuild(outboxEmpty: true)`
  /// (a reader never rebuilds, and cannot see whether the outbox holds edits, so the app decides). A
  /// missing file throws `WorkspaceError(.endpointUnavailable, ...)`. Safe beside the app's read-write
  /// connection: the file is in WAL mode, so readers and the writer do not block each other.
  public static func openReadOnly(path: String) throws -> MirrorStore {
    guard FileManager.default.fileExists(atPath: path) else {
      throw WorkspaceError(.endpointUnavailable, "The mirror database does not exist yet.")
    }
    return try MirrorStore(path: path, wall: epochMillis, readOnly: true)
  }

  private init(path: String, wall: @escaping @Sendable () -> UInt64, readOnly: Bool) throws {
    var handle: OpaquePointer?
    let flags =
      readOnly
      ? SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
      : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    let status = sqlite3_open_v2(path, &handle, flags, nil)
    guard status == SQLITE_OK, let handle else {
      let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "status \(status)"
      if let handle { sqlite3_close_v2(handle) }
      throw WorkspaceError(.internalError, "Could not open the mirror database: \(message)")
    }
    sqlite3_extended_result_codes(handle, 1)
    do {
      if readOnly {
        try Self.prepareReadOnly(handle)
      } else {
        try Self.prepare(handle)
      }
    } catch let error as SQLiteError {
      sqlite3_close_v2(handle)
      throw WorkspaceError(.internalError, "Mirror store: \(error.message)")
    } catch {
      sqlite3_close_v2(handle)
      throw error
    }
    self.path = path
    self.db = handle
    self.wall = wall
    self.clock = HybridClock(deviceId: "local", wall: wall)
    try locked {
      for (table, _) in MirrorSchema.syncedTables {
        var declared: [String: String] = [:]
        for row in try query("PRAGMA table_info(\(Self.quote(table)))") {
          if case .text(let name) = row["name"], case .text(let type) = row["type"] { declared[name] = type }
        }
        columns[table] = declared
      }
      if let link = try storedLink() { clock.deviceId = link.deviceId }
      // Start after every clock already stored, so a local edit made now wins over what was seen.
      let latest = try query(
        #"SELECT max("hlc") AS "hlc" FROM (SELECT "hlc" FROM "columnClocks" UNION ALL SELECT "hlc" FROM "outbox")"#
      ).first?["hlc"]
      if case .text(let text)? = latest, let hlc = HLC(rawValue: text) { clock.observe(hlc) }
      if case .integer(let seq)? = try query(#"SELECT "lastDeviceSeq" FROM "syncState" WHERE "id" = 1"#)
        .first?["lastDeviceSeq"]
      {
        sentThrough = Int(seq)
      }
    }
  }

  /// A store that lives only as long as this object (tests, previews).
  public static func inMemory() throws -> MirrorStore { try MirrorStore(path: ":memory:") }

  deinit { sqlite3_close_v2(db) }

  // MARK: - Reads

  /// Each connection's usage as the Mac last wrote it.
  public func connectionUsage() throws -> [ConnectionUsage] {
    try locked {
      try all(
        ConnectionUsage.self, "connectionUsage", #"SELECT * FROM "connectionUsage" ORDER BY "connectionId""#)
    }
  }

  public func connections() throws -> [Connection] {
    try locked {
      try all(Connection.self, "connections", #"SELECT * FROM "connections" ORDER BY "createdAt""#)
    }
  }

  /// A plan that is not a sub-agent's. Its native id (`TaskList.nativeItemId`) and the `+` before `sequence` in the
  /// queries keep the search to the thread's few plans, by `displayItemsByNativeId`: a thread can have tens of
  /// thousands of items.
  private static let isPlan = """
    "nativeItemId" >= 'tasks:' AND "nativeItemId" < 'tasks;' AND "type" = 'taskList'
        AND json_extract("payload", '$.parentNativeItemId') IS NULL
    """

  /// Every thread column, the owner's device name from `devices`, and `activity`: the latest turn
  /// (greatest `createdAt`, ties by greatest `id`), the count of pending runtime requests and of those
  /// that ask for approval (`RuntimeRequestKind.isApproval`), and the newest of the thread's
  /// `createdAt` and its latest turn's and latest request's `updatedAt`, all compared bytewise, the
  /// same as the Mac's query, and `openWork`, the sum of the thread's turns' open work (a null counts
  /// as 0), `runningTasks` (tasks that are running or stopping) and `failedTasks` (failed, or lost as vanished
  /// or runtimeExited, ended after the thread's `tasksSeenAt` or the thread has none; a null `endedAt`
  /// never compares greater, as in the Mac's query), and `planRows`, the running turn's plan and the last one
  /// before it, as the Mac's query gives them. A thread whose transcript the hub holds and the phone does
  /// not (`threadWindow`) has messages too. Callers append a WHERE clause on `t`.
  static let threadWithActivity = """
    SELECT t.*, d."name" AS "ownerDeviceName", json_object(
      'hasMessagesWithoutTurn', json(CASE WHEN lt."id" IS NULL AND (EXISTS (
        SELECT 1 FROM "displayItems" WHERE "threadId" = t."id" AND "role" IN ('user', 'assistant'))
        OR EXISTS (SELECT 1 FROM "threadWindow" WHERE "threadId" = t."id" AND "hasTranscript" = 1))
        THEN 'true' ELSE 'false' END),
      'latestTurnId', lt."id",
      'latestTurnStatus', lt."status",
      'latestTurnOutcome', lt."outcome",
      'pendingRequests', (
        SELECT count(*) FROM "runtimeRequests" r WHERE "threadId" = t."id" AND "state" = 'pending'
          AND NOT \(queuedDismissal)),
      'pendingApprovals', (
        SELECT count(*) FROM "runtimeRequests" WHERE "threadId" = t."id" AND "state" = 'pending'
          AND "kind" IN ('command_approval', 'file_change_approval', 'tool_permission')),
      'openWork', (SELECT coalesce(sum("openWork"), 0) FROM "turns" WHERE "threadId" = t."id"),
      'runningTasks', (
        SELECT count(*) FROM "backgroundTasks" WHERE "threadId" = t."id"
          AND "status" IN ('running', 'stopping')),
      'failedTasks', (
        SELECT count(*) FROM "backgroundTasks" WHERE "threadId" = t."id"
          AND ("status" = 'failed' OR ("status" = 'lost' AND "endReason" IN ('vanished', 'runtimeExited')))
          AND (t."tasksSeenAt" IS NULL OR "endedAt" > t."tasksSeenAt")),
      'lastActivityAt', max(
        t."createdAt", coalesce(lt."updatedAt", ''),
        coalesce((SELECT max("updatedAt") FROM "runtimeRequests" WHERE "threadId" = t."id"), '')),
      'planRows', CASE WHEN pl."id" IS NOT NULL THEN json_object(
        'list', json(pl."payload"),
        'earlier', json((
          SELECT "payload" FROM "displayItems" WHERE "threadId" = t."id" AND \(isPlan)
            AND "turnId" IS NOT lt."id" ORDER BY +"sequence" DESC LIMIT 1))) END
    ) AS "activity"
    FROM "threads" t
    LEFT JOIN "turns" lt ON lt."id" = (
      SELECT "id" FROM "turns" WHERE "threadId" = t."id" ORDER BY "createdAt" DESC, "id" DESC LIMIT 1)
    LEFT JOIN "displayItems" pl ON lt."status" <> 'terminal' AND pl."id" = (
      SELECT "id" FROM "displayItems" WHERE "threadId" = t."id" AND \(isPlan)
        AND "turnId" = lt."id" ORDER BY +"sequence" DESC LIMIT 1)
    LEFT JOIN "devices" d ON d."id" = t."ownerDeviceId"
    """

  /// Threads ordered as the Mac lists them (pinned first, then most recently updated); `query` matches
  /// the title case-insensitively, with `%` and `_` taken literally.
  public func threads(
    includeArchived: Bool, connectionId: String?, query: String?, environmentId: String? = nil
  ) throws
    -> [ConversationThread]
  {
    // A deleted thread is never listed; `thread(id:)` still finds it.
    var clauses: [String] = [#"t."userDeletedAt" IS NULL"#]
    var binds: [Bind] = []
    if let connectionId {
      clauses.append(#"t."connectionId" = ?"#)
      binds.append(.text(connectionId))
    }
    if let environmentId {
      clauses.append(#"t."environmentId" = ?"#)
      binds.append(.text(environmentId))
    }
    if !includeArchived { clauses.append(#"t."archived" = 0"#) }
    if let query = query?.trimmingCharacters(in: .whitespaces), !query.isEmpty {
      let escaped = query.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
      clauses.append(#"t."title" LIKE ? ESCAPE '\'"#)
      binds.append(.text("%\(escaped)%"))
    }
    let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
    return try locked {
      try all(
        ConversationThread.self, "threads",
        Self.threadWithActivity + whereSQL + #" ORDER BY t."pinned" DESC, t."updatedAt" DESC"#, binds)
    }
  }

  public func thread(id: String) throws -> ConversationThread? {
    try locked { try threadLocked(id: id) }
  }

  func threadLocked(id: String) throws -> ConversationThread? {
    try one(ConversationThread.self, "threads", Self.threadWithActivity + #" WHERE t."id" = ?"#, [.text(id)])
  }

  /// Offscreen refreshes need only outstanding requests and, for an
  /// unconfirmed send, the turn with its operation ID. A neighbour also
  /// needs the tail and the turns owning those items (including old turns
  /// with recent activity). Never decode the rest of the history.
  func peekRows(
    threadId: String, limit: Int, operationId: String?
  ) throws
    -> (turns: [Turn], items: [DisplayItem], requests: [RuntimeRequest], history: ThreadHistoryState)
  {
    try locked {
      let requests = try all(
        RuntimeRequest.self, "runtimeRequests",
        #"SELECT * FROM "runtimeRequests" r WHERE "threadId" = ? AND "state" = 'pending' AND NOT "#
          + Self.queuedDismissal + #" ORDER BY "createdAt", "id""#, [.text(threadId)])
      var items: [DisplayItem] = []
      var turns: [Turn] = []
      if limit > 0 {
        items = try all(
          DisplayItem.self, "displayItems",
          #"SELECT * FROM "displayItems" WHERE "threadId" = ? ORDER BY "sequence" DESC, "id" DESC LIMIT ?"#,
          [.text(threadId), .integer(Int64(limit))])
        items.reverse()
        let ids = Set(items.compactMap(\.turnId))
        let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let owners = ids.isEmpty ? "" : " OR \"id\" IN (\(marks))"
        turns = try all(
          Turn.self, "turns",
          """
          SELECT * FROM "turns" WHERE "threadId" = ? AND ("id" IN (
            SELECT "id" FROM "turns" WHERE "threadId" = ? ORDER BY "createdAt" DESC, "id" DESC LIMIT ?
          )\(owners)) ORDER BY "createdAt", "id"
          """, [.text(threadId), .text(threadId), .integer(Int64(limit))] + ids.map(Bind.text))
      }
      if let operationId, !turns.contains(where: { $0.operationId == operationId }),
        let pending = try one(
          Turn.self, "turns", #"SELECT * FROM "turns" WHERE "threadId" = ? AND "operationId" = ? LIMIT 1"#,
          [.text(threadId), .text(operationId)])
      {
        turns.append(pending)
        turns.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
      }
      return (turns, items, requests, try historyStateLocked(threadId: threadId))
    }
  }

  /// Rows a relayed event brought that the mirror's own may not have yet.
  struct HeldRows {
    var turns: [Turn] = []
    /// Each item, and whether a relayed completion carried it.
    var items: [(item: DisplayItem, completed: Bool)] = []
  }

  /// What `thread.brief` says beside the requests: the latest turn (greatest `createdAt`, ties by
  /// greatest `id`), its items in sequence order, and the text of the last reply, which is the last
  /// assistant message that is not blank and is not a sub-agent's. Never decodes the rest of the history.
  /// `held` counts as in a thread read: a turn that is newer than its row, and an item with no row, or a
  /// completed one whose row's turn has not finished.
  func briefDetails(
    threadId: String, held: HeldRows = HeldRows()
  ) throws -> (turn: Turn?, items: [DisplayItem], reply: String?) {
    try locked {
      var turn = try one(
        Turn.self, "turns",
        #"SELECT * FROM "turns" WHERE "threadId" = ? ORDER BY "createdAt" DESC, "id" DESC LIMIT 1"#,
        [.text(threadId)])
      for other in held.turns {
        if let current = turn {
          let isNewer =
            other.id == current.id
            ? other.updatedAt > current.updatedAt
            : (other.createdAt, other.id) > (current.createdAt, current.id)
          guard isNewer else { continue }
        }
        turn = other
      }
      let final = try heldItemsFinality(threadId: threadId, ids: held.items.map(\.item.id))
      let counted = held.items.filter { held in
        final[held.item.id].map { held.completed && !$0 } ?? true
      }.map(\.item)
      let countedIds = Set(counted.map(\.id))
      var items: [DisplayItem] = []
      if let turn {
        items = try all(
          DisplayItem.self, "displayItems",
          #"SELECT * FROM "displayItems" WHERE "threadId" = ? AND "turnId" = ? ORDER BY "sequence""#,
          [.text(threadId), .text(turn.id)]
        ).filter { !countedIds.contains($0.id) }
        items += counted.filter { $0.turnId == turn.id }
        items.sort { ($0.sequence, $0.id) < ($1.sequence, $1.id) }
      }
      // Blank is only the characters PostgreSQL's `[:space:]` has, as in the Mac's query.
      let replaced = countedIds.filter { final[$0] != nil }
      let marks = Array(repeating: "?", count: replaced.count).joined(separator: ",")
      let stored = try query(
        """
        SELECT "sequence", "id", json_extract("payload", '$.text') AS "text" FROM "displayItems"
        WHERE "threadId" = ? AND "role" = 'assistant' AND "type" = 'agentMessage'
          AND json_extract("payload", '$.parentNativeItemId') IS NULL
          AND trim(json_extract("payload", '$.text'), char(9,10,11,12,13,32)) <> ''
          \(replaced.isEmpty ? "" : "AND \"id\" NOT IN (\(marks))")
        ORDER BY "sequence" DESC LIMIT 1
        """, [.text(threadId)] + replaced.map(Bind.text)
      ).first
      var reply: String?
      var last: (Int, String)?
      if case .text(let text)? = stored?["text"], case .integer(let sequence)? = stored?["sequence"],
        case .text(let id)? = stored?["id"]
      {
        (reply, last) = (text, (Int(sequence), id))
      }
      for item in counted {
        guard let text = Self.replyText(item) else { continue }
        if let last, (item.sequence, item.id) < last { continue }
        (reply, last) = (text, (item.sequence, item.id))
      }
      return (turn, items, reply)
    }
  }

  /// The item's text when it is a reply: the same test as `briefDetails` makes in SQL.
  private static func replyText(_ item: DisplayItem) -> String? {
    guard item.role == .assistant, item.type == "agentMessage",
      item.payload["parentNativeItemId"]?.stringValue == nil, let text = item.payload["text"]?.stringValue,
      text.unicodeScalars.contains(where: { $0 != " " && !(9...13).contains($0.value) })
    else { return nil }
    return text
  }

  /// Of `ids`, the stored items, and whether each is final: it belongs to no turn, or to one that has
  /// finished. Call inside `locked`.
  private func heldItemsFinality(threadId: String, ids: [String]) throws -> [String: Bool] {
    guard !ids.isEmpty else { return [:] }
    let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
    let rows = try query(
      """
      SELECT i."id", i."turnId" IS NULL OR t."status" = 'terminal' AS "final" FROM "displayItems" i
      LEFT JOIN "turns" t ON t."id" = i."turnId" WHERE i."threadId" = ? AND i."id" IN (\(marks))
      """, [.text(threadId)] + ids.map(Bind.text))
    var final: [String: Bool] = [:]
    for row in rows {
      if case .text(let id)? = row["id"] { final[id] = row["final"] == .integer(1) }
    }
    return final
  }

  /// Catch-up only compares the versions of rows still held by the relay.
  /// Avoid decoding a thread's turns and historical request payloads on each sync.
  enum HeldRow { case turn, request }

  func heldValues(_ kind: HeldRow, threadId: String, ids: Set<String>) throws -> [String: String] {
    guard !ids.isEmpty else { return [:] }
    let projection =
      switch kind {
      case .turn: #""updatedAt" AS value FROM "turns""#
      case .request: #""state" AS value FROM "runtimeRequests""#
      }
    let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
    return try locked {
      let rows = try query(
        """
        SELECT "id", \(projection) WHERE "threadId" = ? AND "id" IN (\(marks))
        """, [.text(threadId)] + ids.map(Bind.text))
      var values: [String: String] = [:]
      for row in rows {
        if case .text(let id) = row["id"], case .text(let value) = row["value"] { values[id] = value }
      }
      return values
    }
  }

  public func turns(threadId: String) throws -> [Turn] {
    try locked {
      try all(
        Turn.self, "turns", #"SELECT * FROM "turns" WHERE "threadId" = ? ORDER BY "createdAt""#,
        [.text(threadId)])
    }
  }

  public func items(threadId: String) throws -> [DisplayItem] {
    try locked { try itemsLocked(threadId: threadId) }
  }

  func itemsLocked(threadId: String) throws -> [DisplayItem] {
    try all(
      DisplayItem.self, "displayItems",
      #"SELECT * FROM "displayItems" WHERE "threadId" = ? ORDER BY "sequence""#, [.text(threadId)])
  }

  /// The stored item with this native id in the thread, and whether it is final: it belongs to no turn,
  /// or its turn has finished (a row written while its turn runs may be a message still streaming).
  public func item(threadId: String, nativeItemId: String) throws -> (item: DisplayItem, final: Bool)? {
    try locked {
      guard
        let item = try one(
          DisplayItem.self, "displayItems",
          #"SELECT * FROM "displayItems" WHERE "threadId" = ? AND "nativeItemId" = ? ORDER BY "sequence" LIMIT 1"#,
          [.text(threadId), .text(nativeItemId)])
      else { return nil }
      guard let turnId = item.turnId else { return (item, true) }
      let status = try query(#"SELECT "status" FROM "turns" WHERE "id" = ?"#, [.text(turnId)]).first?[
        "status"]
      return (item, status == .text(TurnStatus.terminal.rawValue))
    }
  }

  /// Every runtime request of the thread, in any state, oldest first, but for the questions whose
  /// dismissal this phone has queued (a swiped notification): those are gone here already, unless
  /// `includingDismissed` (the relay's catch-up, which must see every row it holds a copy of).
  public func requests(threadId: String, includingDismissed: Bool = false) throws -> [RuntimeRequest] {
    try locked {
      try all(
        RuntimeRequest.self, "runtimeRequests",
        #"SELECT * FROM "runtimeRequests" r WHERE "threadId" = ?"#
          + (includingDismissed ? "" : " AND NOT " + Self.queuedDismissal) + #" ORDER BY "createdAt""#,
        [.text(threadId)])
    }
  }

  public func draft(threadId: String) throws -> Draft? {
    try locked {
      try one(Draft.self, "drafts", #"SELECT * FROM "drafts" WHERE "threadId" = ?"#, [.text(threadId)])
    }
  }

  /// The account's view settings, read leniently: no row, a null, or a value this build does not know
  /// is the field's default. Writes nothing.
  public func viewSettings() throws -> ViewSettings {
    try locked { try viewSettingsLocked() }
  }

  func viewSettingsLocked() throws -> ViewSettings {
    try one(
      ViewSettings.self, "viewSettings", #"SELECT * FROM "viewSettings" WHERE "id" = ?"#,
      [.text(ViewSettings.rowId)]) ?? ViewSettings()
  }

  /// Every environment, oldest first (ties by id), each with its folders oldest first, as the Mac lists
  /// them; `displayName` resolves from them.
  public func environments() throws -> [WorkEnvironment] {
    try locked {
      let environments = try all(
        WorkEnvironment.self, "environments", #"SELECT * FROM "environments" ORDER BY "createdAt", "id""#)
      let folders = Dictionary(
        grouping: try all(
          EnvironmentFolder.self, "environmentFolders",
          #"SELECT * FROM "environmentFolders" ORDER BY "createdAt", "id""#),
        by: \.environmentId)
      return environments.map {
        var environment = $0
        environment.folders = folders[environment.id] ?? []
        return environment
      }
    }
  }

  func environmentLocked(id: String) throws -> WorkEnvironment? {
    guard
      var environment = try one(
        WorkEnvironment.self, "environments", #"SELECT * FROM "environments" WHERE "id" = ?"#, [.text(id)])
    else { return nil }
    environment.folders = try all(
      EnvironmentFolder.self, "environmentFolders",
      #"SELECT * FROM "environmentFolders" WHERE "environmentId" = ? ORDER BY "createdAt", "id""#, [.text(id)]
    )
    return environment
  }

  /// The user's devices as `saveDevices` last stored them, in the hub's order.
  public func devices() throws -> [DeviceInfo] {
    try locked { try all(DeviceInfo.self, "devices", #"SELECT * FROM "devices" ORDER BY rowid"#) }
  }

  /// Replaces the stored device list with `devices` (from `GET /v1/devices`).
  public func saveDevices(_ devices: [DeviceInfo]) throws {
    try locked {
      try transaction {
        try exec(#"DELETE FROM "devices""#)
        for device in devices {
          try run(
            #"INSERT INTO "devices" ("id", "name", "platform", "lastSeenAt", "revokedAt") VALUES (?, ?, ?, ?, ?)"#,
            [
              .text(device.id), .text(device.name), .text(device.platform),
              device.lastSeenAt.map(Bind.text) ?? .null,
              device.revokedAt.map(Bind.text) ?? .null,
            ])
        }
      }
    }
  }

  /// The clock of a clocked column's latest write here, nil when it has none.
  public func columnClock(table: String, rowId: String, column: String) throws -> String? {
    try locked { try columnClockLocked(table, rowId, column) }
  }

  /// The device whose insert last wrote the row (tests and diagnostics).
  func ownerDeviceId(table: String, rowId: String) throws -> String? {
    try locked {
      guard MirrorSchema.ownedTables.contains(table) else { return nil }
      let cell = try query(
        "SELECT \"ownerDeviceId\" AS \"o\" FROM \(Self.quote(table)) WHERE \"id\" = ?", [.text(rowId)]
      ).first?["o"]
      if case .text(let id)? = cell { return id }
      return nil
    }
  }

  /// Rows stored in a synced table, decodable or not (tests and diagnostics).
  func rowCount(_ table: String) throws -> Int {
    try locked {
      guard MirrorSchema.syncedTables.contains(where: { $0.table == table }) else { return 0 }
      if case .integer(let count) = try query("SELECT count(*) AS n FROM \(Self.quote(table))").first?["n"] {
        return Int(count)
      }
      return 0
    }
  }

  /// Stored rows of every synced table that this build cannot decode, so reads leave them out.
  /// Served from `undecodableRows`, which `apply` keeps current; the row tables are not read.
  public func undecodableRowCount() throws -> Int {
    try locked {
      if case .integer(let count) = try query(#"SELECT count(*) AS "n" FROM "undecodableRows""#).first?["n"] {
        return Int(count)
      }
      return 0
    }
  }

  // MARK: - Sync state

  /// The hub sequence the mirror has applied through (0 before the first pull).
  public var cursor: Int {
    let value = try? locked {
      try query(#"SELECT "cursor" FROM "syncState" WHERE "id" = 1"#).first?["cursor"]
    }
    if case .integer(let cursor)? = value { return Int(cursor) }
    return 0
  }

  /// True for a file upgraded from a schema before 13 that had pulled anything, until `applySnapshot`
  /// succeeds: the rows it never saw (background tasks) arrive only in a snapshot.
  public var snapshotOwed: Bool {
    let value = try? locked {
      try query(#"SELECT "snapshotOwed" FROM "syncState" WHERE "id" = 1"#).first?["snapshotOwed"]
    }
    if case .integer(let owed)? = value { return owed != 0 }
    return false
  }

  public func setCursor(_ cursor: Int) throws {
    try locked { try run(#"UPDATE "syncState" SET "cursor" = ? WHERE "id" = 1"#, [.integer(Int64(cursor))]) }
  }

  public func link() throws -> MirrorLink? {
    try locked { try storedLink() }
  }

  func storedLink() throws -> MirrorLink? {
    guard case .text(let text) = try query(#"SELECT "link" FROM "syncState" WHERE "id" = 1"#).first?["link"]
    else { return nil }
    return try JSONCoding.decoder.decode(MirrorLink.self, from: Data(text.utf8))
  }

  /// Stores the link; the phone's edits are stamped with its device id from now on.
  public func saveLink(_ link: MirrorLink) throws {
    let text = String(decoding: try JSONCoding.encoder.encode(link), as: UTF8.self)
    try locked {
      try run(#"UPDATE "syncState" SET "link" = ? WHERE "id" = 1"#, [.text(text)])
      clock.deviceId = link.deviceId
    }
  }

  public func clearLink() throws {
    try locked {
      try run(#"UPDATE "syncState" SET "link" = NULL WHERE "id" = 1"#)
      clock.deviceId = "local"
    }
  }

  /// Deletes every mirrored row and its column clocks and rewinds the cursor to 0 (the hub answered
  /// `resync_required`). The link and the outbox stay.
  public func clearRows() throws {
    try locked {
      try transaction {
        try deleteRows()
        try exec(#"UPDATE "syncState" SET "cursor" = 0 WHERE "id" = 1"#)
      }
    }
  }

  func deleteRows() throws {
    for (table, _) in MirrorSchema.syncedTables.reversed() {
      try exec("DELETE FROM \(Self.quote(table))")
    }
    try exec(#"DELETE FROM "undecodableRows""#)
    try exec(#"DELETE FROM "columnClocks""#)
    try exec(#"DELETE FROM "threadWindow""#)
  }

  // MARK: - Rows

  /// A row as JSON in the shape of the protocol type, built like `Rows.decode` on the Mac: booleans
  /// from 0/1, JSON columns inline, integers as numbers, text as strings. A row this build cannot
  /// decode (a value a newer Mac wrote) is left out rather than failing the whole read.
  func decode<T: Decodable>(_ type: T.Type, table: String, _ row: Row) -> T? {
    let booleans = MirrorSchema.booleanColumns[table] ?? []
    let jsons = (MirrorSchema.jsonColumns[table] ?? []).union(MirrorSchema.computedJSONColumns)
    var json = "{"
    for (index, name) in row.names.enumerated() {
      if index > 0 { json += "," }
      json += Self.jsonString(name) + ":"
      switch row.cells[index] {
      case .null: json += "null"
      case .integer(let value):
        json += booleans.contains(name) ? (value != 0 ? "true" : "false") : String(value)
      case .real(let value): json += String(value)
      case .text(let value):
        json += jsons.contains(name) ? value : Self.jsonString(value)
      }
    }
    json += "}"
    return try? JSONCoding.decoder.decode(T.self, from: Data(json.utf8))
  }

  private static func jsonString(_ text: String) -> String {
    (try? JSONCoding.encoder.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
  }

  /// A JSON value as the column stores it: JSON text for JSON columns, 0/1 for booleans, integers as
  /// integers, everything else as text.
  func bindable(_ value: JSONValue, table: String, column: String) -> Bind {
    if case .null = value { return .null }
    if MirrorSchema.jsonColumns[table]?.contains(column) == true { return .text(Self.jsonText(value)) }
    switch value {
    case .bool(let flag): return .integer(flag ? 1 : 0)
    case .number(let number):
      let integral = number == number.rounded() && abs(number) < 9.0e15
      if integral, columns[table]?[column] == "INTEGER" { return .integer(Int64(number)) }
      return .text(integral ? String(Int64(number)) : String(number))
    case .string(let text): return .text(text)
    default: return .text(Self.jsonText(value))
    }
  }

  static func jsonText(_ value: JSONValue) -> String {
    (try? JSONCoding.encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
  }

  /// Whether a row of `table` decodes as its protocol type.
  func decodes(table: String, _ row: Row) -> Bool {
    switch table {
    case "connections": return decode(Connection.self, table: table, row) != nil
    case "environments": return decode(WorkEnvironment.self, table: table, row) != nil
    case "environmentFolders": return decode(EnvironmentFolder.self, table: table, row) != nil
    case "threads": return decode(ConversationThread.self, table: table, row) != nil
    case "turns": return decode(Turn.self, table: table, row) != nil
    case "displayItems": return decode(DisplayItem.self, table: table, row) != nil
    case "runtimeRequests": return decode(RuntimeRequest.self, table: table, row) != nil
    case "backgroundTasks": return decode(BackgroundTask.self, table: table, row) != nil
    case "drafts": return decode(Draft.self, table: table, row) != nil
    case "connectionUsage": return decode(ConnectionUsage.self, table: table, row) != nil
    default: return true
    }
  }

  func all<T: Decodable>(
    _ type: T.Type, _ table: String, _ sql: String, _ binds: [Bind] = []
  ) throws
    -> [T]
  {
    try statement(sql, binds).compactMap { decode(type, table: table, $0) }
  }

  func one<T: Decodable>(_ type: T.Type, _ table: String, _ sql: String, _ binds: [Bind]) throws -> T? {
    try statement(sql, binds).first.flatMap { decode(type, table: table, $0) }
  }

  // MARK: - SQLite

  enum Bind {
    case null
    case integer(Int64)
    case text(String)
  }

  enum Cell: Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
  }

  struct Row {
    var names: [String]
    var cells: [Cell]
    subscript(name: String) -> Cell? { names.firstIndex(of: name).map { cells[$0] } }
  }

  struct SQLiteError: Error, CustomStringConvertible {
    var code: Int32
    var message: String
    var isConstraint: Bool { code & 0xff == SQLITE_CONSTRAINT }
    var description: String { "SQLite \(code): \(message)" }
  }

  /// A single candidate, shared with the transport. Replacing or invalidating
  /// it makes a late activation miss. Never wait on SQLite from the main actor.
  final class Preparation: Sendable {
    let threadId: String
    init(_ threadId: String) { self.threadId = threadId }
  }

  private let preparation = Mutex<Preparation?>(nil)

  func beginPreparation(for id: String) -> Preparation? {
    preparation.withLockIfAvailable { current in
      let next = Preparation(id)
      current = next
      return next
    }
  }

  func takePreparation(_ candidate: Preparation) -> Bool {
    preparation.withLockIfAvailable { current in
      guard current === candidate else { return false }
      current = nil
      return true
    } ?? false
  }

  /// This connection is the only writer. Invalidate on any write unless
  /// its owner can prove the prepared thread wasn't affected.
  func locked<T>(
    invalidates: (String, T) -> Bool = { _, _ in true }, _ body: () throws -> T
  ) throws -> T {
    try queue.sync {
      do {
        return try preparation.withLock { current in
          guard let candidate = current else { return try body() }
          let before = sqlite3_total_changes64(db)
          do {
            let result = try body()
            if before != sqlite3_total_changes64(db), invalidates(candidate.threadId, result) {
              current = nil
            }
            return result
          } catch {
            current = nil
            throw error
          }
        }
      } catch let error as SQLiteError {
        throw WorkspaceError(.internalError, "Mirror store: \(error.message)")
      }
    }
  }

  /// Runs `body` in one `BEGIN IMMEDIATE` transaction, rolled back when it throws. Call inside `locked`.
  func transaction<T>(_ body: () throws -> T) throws -> T {
    try exec("BEGIN IMMEDIATE")
    do {
      let result = try body()
      try exec("COMMIT")
      return result
    } catch {
      try? exec("ROLLBACK")
      throw error
    }
  }

  /// Every statement text run while set (tests).
  private var statementLog: [String]?

  func recordStatements() { queue.sync { statementLog = [] } }
  func recordedStatements() -> [String] { queue.sync { statementLog ?? [] } }

  func exec(_ sql: String) throws {
    statementLog?.append(sql)
    try Self.execute(db, sql)
  }

  /// Rows the last statement changed.
  var changedRows: Int { Int(sqlite3_changes(db)) }

  func run(_ sql: String, _ binds: [Bind] = []) throws { _ = try statement(sql, binds) }

  func query(_ sql: String, _ binds: [Bind] = []) throws -> [Row] { try statement(sql, binds) }

  private func statement(_ sql: String, _ binds: [Bind]) throws -> [Row] {
    statementLog?.append(sql)
    return try Self.rows(db, sql, binds)
  }

  static func execute(_ db: OpaquePointer, _ sql: String) throws {
    var message: UnsafeMutablePointer<CChar>?
    let status = sqlite3_exec(db, sql, nil, nil, &message)
    guard status == SQLITE_OK else {
      let text = message.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
      sqlite3_free(message)
      throw SQLiteError(code: sqlite3_extended_errcode(db), message: text)
    }
  }

  static func rows(_ db: OpaquePointer, _ sql: String, _ binds: [Bind]) throws -> [Row] {
    var prepared: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
      throw SQLiteError(code: sqlite3_extended_errcode(db), message: String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(prepared) }
    for (index, bind) in binds.enumerated() {
      let position = Int32(index + 1)
      switch bind {
      case .null: sqlite3_bind_null(prepared, position)
      case .integer(let value): sqlite3_bind_int64(prepared, position, value)
      case .text(let value): sqlite3_bind_text(prepared, position, value, -1, Self.transient)
      }
    }
    let count = sqlite3_column_count(prepared)
    let names = (0..<count).map { String(cString: sqlite3_column_name(prepared, $0)) }
    var rows: [Row] = []
    while true {
      let status = sqlite3_step(prepared)
      if status == SQLITE_DONE { break }
      guard status == SQLITE_ROW else {
        throw SQLiteError(code: sqlite3_extended_errcode(db), message: String(cString: sqlite3_errmsg(db)))
      }
      rows.append(Row(names: names, cells: (0..<count).map { Self.cell(prepared, $0) }))
    }
    return rows
  }

  private static func cell(_ statement: OpaquePointer, _ index: Int32) -> Cell {
    switch sqlite3_column_type(statement, index) {
    case SQLITE_INTEGER: return .integer(sqlite3_column_int64(statement, index))
    case SQLITE_FLOAT: return .real(sqlite3_column_double(statement, index))
    case SQLITE_NULL: return .null
    default:
      guard let bytes = sqlite3_column_text(statement, index) else { return .null }
      let length = Int(sqlite3_column_bytes(statement, index))
      return .text(String(decoding: UnsafeBufferPointer(start: bytes, count: length), as: UTF8.self))
    }
  }

  /// `SQLITE_TRANSIENT`: SQLite copies the bound text before `bind` returns.
  private static var transient: sqlite3_destructor_type {
    unsafeBitCast(-1, to: sqlite3_destructor_type.self)
  }

  static func quote(_ identifier: String) -> String {
    "\"" + identifier.replacingOccurrences(of: "\"", with: "\"\"") + "\""
  }
}
