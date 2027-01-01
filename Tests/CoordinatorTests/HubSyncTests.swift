import Foundation
import NIOTransport
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

@testable import Coordinator

private let fakeCodex =
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("CodexAdapterTests/Fixtures/fake-codex.py").path

private let enrolled = EnrollResponse(
  deviceId: "dev-mac", token: "tok-very-secret", org: OrgInfo(slug: "acme", name: "Acme"),
  user: UserInfo(username: "brian", displayName: "Brian"))
private let code = "BCDF2345"
private let unauthorized = HubError(
  kind: "request_error", code: "unauthorized", message: "Unauthorized.", status: 401)

private let ceilingNotice =
  "The hub is not accepting more history from this account. Work on this Mac is unaffected, and history not yet at the hub stays on this Mac."
private func storageCeiling(retryAfterMs: Int?) -> HubError {
  HubError(
    kind: "request_error", code: "storage_ceiling", message: "x", status: 403, retryAfterMs: retryAfterMs)
}

/// A ChangeRecord as the change log would hold it (the type has no public memberwise init).
private func record(
  _ seq: Int, _ table: String, _ op: String, rowId: String = "r1", column: String? = nil, value: JSONValue?
) throws -> ChangeRecord {
  var object: [String: JSONValue] = [
    "seq": .number(Double(seq)), "deviceId": "local", "wall": 1_700_000_000_000, "table": .string(table),
    "rowId": .string(rowId), "op": .string(op), "synced": false,
    "hlc": "0000000000a1-0000-local",
  ]
  if let column { object["column"] = .string(column) }
  if let value { object["value"] = value }
  return try JSONValue.object(object).decode(ChangeRecord.self)
}

/// A secret store whose reads can be held open, standing in for a Keychain prompt nobody has answered.
private actor GatedSecretStore: SecretStore {
  private var values: [SecretRef: String] = [:]
  private(set) var reads = 0
  private var holding = false
  private var held: [CheckedContinuation<Void, Never>] = []
  private var heldWaiters: [CheckedContinuation<Void, Never>] = []

  func put(_ ref: SecretRef, value: String) { values[ref] = value }
  func remove(_ ref: SecretRef) -> Bool { values.removeValue(forKey: ref) != nil }

  func read(_ ref: SecretRef) async -> String? {
    reads += 1
    if holding {
      await withCheckedContinuation { continuation in
        held.append(continuation)
        for waiter in heldWaiters { waiter.resume() }
        heldWaiters = []
      }
    }
    return values[ref]
  }

  /// Hold every later read open until `release()`.
  func hold() { holding = true }

  func release() {
    holding = false
    for continuation in held { continuation.resume() }
    held = []
  }

  /// Returns once a read is being held open.
  func heldRead() async {
    if !held.isEmpty { return }
    await withCheckedContinuation { heldWaiters.append($0) }
  }
}

/// Asks for the token before every authenticated call, as `HTTPHubAPI` does, and answers 401 without
/// one; the calls themselves go to the fake.
private struct TokenReadingAPI: HubAPI {
  let fake: FakeHubAPI
  let token: @Sendable () async throws -> String?

  private func authenticate() async throws {
    guard try await token() != nil else { throw unauthorized }
  }

  func enroll(_ request: EnrollRequest) async throws -> EnrollResponse { try await fake.enroll(request) }
  func me() async throws -> MeResponse {
    try await authenticate()
    return try await fake.me()
  }
  func push(_ changes: [SyncChange]) async throws -> PushResponse {
    try await authenticate()
    return try await fake.push(changes)
  }
  func pull(after: Int, limit: Int, wait: Int) async throws -> PullResponse {
    try await authenticate()
    return try await fake.pull(after: after, limit: limit, wait: wait)
  }
  func snapshot() async throws -> SnapshotResponse {
    try await authenticate()
    return try await fake.snapshot()
  }
  func devices() async throws -> [DeviceInfo] {
    try await authenticate()
    return try await fake.devices()
  }
  func mintPairingCode() async throws -> PairingCodeResponse {
    try await authenticate()
    return try await fake.mintPairingCode()
  }
  func revokeSelf() async throws {
    try await authenticate()
    try await fake.revokeSelf()
  }
}

/// A coordinator with a `FakeHubAPI`, signed out until `join()` signs it in through the account path
/// (`hub join` while signed out), the way a Mac joins since the per-account split (Task 9). What a test
/// writes before joining goes straight into the store's default database (`workspace()`), which is
/// where the threads made before sign-in live and which the first account adopts.
private struct HubHarness {
  let coordinator: RunningCoordinator
  let client: WorkspaceClient
  let secrets: MemorySecretStore
  let fake: FakeHubAPI
  let workDir: String
  let paths: PlatformPaths

  /// `signedIn` starts signed in to a local account that has joined no hub instead (`TestAccount`).
  static func start(signedIn: Bool = false) async throws -> HubHarness {
    let base = NSTemporaryDirectory() + "b4h-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: base + "/work", withIntermediateDirectories: true)
    let paths = try EphemeralPostgres.paths(runtimeDir: base + "/rt", dataDir: base + "/data")
    var env = ProcessInfo.processInfo.environment
    env["B4APP_NODE_PATH"] = "/nonexistent/node"
    let fake = FakeHubAPI()
    await fake.addEnrollmentCode(code, enrolled)
    let secrets = MemorySecretStore()
    let options = CoordinatorOptions(
      paths: paths, environment: env, secretStore: secrets, hubAPIFactory: { _, _ in fake },
      // Never a real socket: the relay link has its own tests (HubLinkRelayTests).
      hubLinkConnection: FakeHubLinkConnection())
    let outcome =
      signedIn
      ? try await Coordinator.startSignedIn(options: options) : try await Coordinator.start(options: options)
    guard case .running(let coordinator) = outcome else {
      throw WorkspaceError(.internalError, "expected running")
    }
    let client = try await UnixSocketTransport.client(path: paths.socketPath)
    return HubHarness(
      coordinator: coordinator, client: client, secrets: secrets, fake: fake, workDir: base + "/work",
      paths: paths)
  }

  /// The store's default database, opened on its own pool: before a join it is nobody's yet.
  func workspace() throws -> WorkspaceDatabase {
    try WorkspaceDatabase(endpoint: paths.postgres, binDir: paths.postgres.binDir!)
  }

  /// A connection and a thread written into `db` without the coordinator (signed out, it takes none).
  func seedThread(_ db: WorkspaceDatabase) throws {
    let id = UUID().uuidString.lowercased()
    _ = try db.insertConnection(
      Connection(id: "c-\(id)", kind: .codex, label: "Fake Codex", target: fakeCodex, commands: []))
    _ = try db.insertThread(
      ConversationThread(
        id: id, connectionId: "c-\(id)", nativeThreadId: "n-\(id)", nativeScope: "me", title: "T",
        context: workDir))
  }

  func close() async {
    await client.close()
    await coordinator.close()
  }

  func addThread() async throws {
    let connection = try await client.request(
      ConnectionAdd.self, ConnectionAdd.Params(kind: .codex, label: "Fake Codex", executablePath: fakeCodex),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
    ).connection
    _ = try await client.request(
      ThreadCreate.self, ThreadCreate.Params(connectionId: connection.id, workingDirectory: workDir),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
  }

  func join(url: String = "http://localhost:8080") async throws -> HubStatus.Result {
    try await client.request(
      HubJoin.self, HubJoin.Params(url: url, code: code, deviceName: "Test Mac"),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
  }

  func status() async throws -> HubStatus.Result {
    try await client.request(HubStatus.self, EmptyParams())
  }

  /// Returns once the joined account's sync is quiet: nothing left unsynced in `db`, the pull parked in
  /// its long poll, and the account's one-off `/v1/me` reads done (the count has stopped moving). A test
  /// then snapshots the store, or arms a failure that lands on that pull, with no push or profile read
  /// still in flight to change the store or take the failure first.
  func untilSyncQuiet(_ db: WorkspaceDatabase) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while try db.unsyncedChangeCount() > 0, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(try db.unsyncedChangeCount() == 0, "sync still has unsent changes")
    await fake.untilPulling(1)
    var reads = await fake.meCalls
    var settled = false
    while ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(150))
      let now = await fake.meCalls
      if now == reads {
        settled = true
        break
      }
      reads = now
    }
    try #require(settled, "account profile reads did not settle")
  }
}

@Suite struct SyncFilterTests {
  @Test func aBackgroundTaskChangeIsSentWholeToTheHub() throws {
    let value: JSONValue = [
      "id": "task1", "threadId": "t1", "kind": "terminal", "status": "running",
      "details": ["v": 1, "command": "npm run dev", "cwd": "/Users/me/app", "url": "http://localhost:3000"],
      "title": "dev server",
    ]
    let insert = try record(1, "backgroundTasks", "insert", rowId: "task1", value: value)
    let out = try #require(SyncFilter.outbound(insert))
    #expect(out.table == "backgroundTasks")
    #expect(out.value == insert.value)
  }

  @Test func filterBlanksConnectionSecretsAndPathsAndTruncatesBigItems() throws {
    let connection = try record(
      1, "connections", "insert", rowId: "c1",
      value: [
        "id": "c1", "label": "B4", "target": "/Users/me/bin/codex", "authReference": "ref-123",
        "localServerId": "s1",
      ])
    let out = try #require(SyncFilter.outbound(connection))
    #expect(out.deviceSeq == 1)
    #expect(out.wall == 1_700_000_000_000)
    #expect(out.table == "connections")
    #expect(out.rowId == "c1")
    #expect(out.value?["authReference"] == .null)
    #expect(out.value?["localServerId"] == .null)
    #expect(out.value?["target"] == .string(""))
    #expect(out.value?["label"] == .string("B4"))

    for column in ["target", "authReference", "localServerId"] {
      #expect(SyncFilter.outbound(try record(2, "connections", "update", column: column, value: "x")) == nil)
    }
    let label = try #require(
      SyncFilter.outbound(try record(3, "connections", "update", column: "label", value: "Renamed")))
    #expect(label.column == "label")
    #expect(label.value == .string("Renamed"))

    // A cleared column stays a JSON null on the wire; a delete carries no value.
    let cleared = try #require(
      SyncFilter.outbound(try record(4, "threads", "update", column: "archivedAt", value: nil)))
    #expect(cleared.value == .null)
    let deleted = try #require(SyncFilter.outbound(try record(5, "drafts", "delete", value: nil)))
    #expect(deleted.value == nil)

    let big: JSONValue = ["text": .string(String(repeating: "a", count: 2 * 1024 * 1024))]
    let bytes = try JSONCoding.encoder.encode(big).count
    let item = try #require(
      SyncFilter.outbound(
        try record(6, "displayItems", "insert", value: ["id": "d1", "type": "agentMessage", "payload": big])))
    #expect(item.value?["payload"] == ["truncated": true, "bytes": .number(Double(bytes))])
    #expect(item.value?["type"] == .string("agentMessage"))
    let bigUpdate = try #require(
      SyncFilter.outbound(try record(7, "displayItems", "update", column: "payload", value: big)))
    #expect(bigUpdate.value == ["truncated": true, "bytes": .number(Double(bytes))])
    let small: JSONValue = ["id": "d2", "payload": ["text": "hi"]]
    #expect(SyncFilter.outbound(try record(8, "displayItems", "insert", value: small))?.value == small)

    #expect(SyncFilter.outbound(try record(9, "localServers", "insert", value: ["id": "s1"])) == nil)
    #expect(SyncFilter.outbound(try record(10, "hubLink", "insert", value: ["id": 1])) == nil)
  }

  @Test func nativeScopesWithPathsOrURLsTravelAsStableOpaqueTokens() throws {
    let origin = "http://127.0.0.1:3001"
    let configPath = "/Users/me/.claude"
    let b4 = try #require(
      SyncFilter.outbound(
        try record(
          1, "connections", "insert", rowId: "c1", value: ["id": "c1", "nativeScope": .string(origin)])))
    let b4Scope = try #require(b4.value?["nativeScope"]?.stringValue)
    #expect(b4Scope.hasPrefix("scope:"))
    #expect(b4Scope.count == "scope:".count + 16)
    #expect(!b4Scope.contains("127.0.0.1") && !b4Scope.contains("3001"))
    let hex = b4Scope.dropFirst("scope:".count)
    #expect(hex.allSatisfy { $0.isHexDigit })

    // The same scope on a thread, and on an update, maps to the same token, so uniqueness holds.
    let thread = try #require(
      SyncFilter.outbound(
        try record(2, "threads", "insert", rowId: "t1", value: ["id": "t1", "nativeScope": .string(origin)])))
    #expect(thread.value?["nativeScope"] == .string(b4Scope))
    let update = try #require(
      SyncFilter.outbound(try record(3, "threads", "update", column: "nativeScope", value: .string(origin))))
    #expect(update.value == .string(b4Scope))

    let claude = try #require(
      SyncFilter.outbound(
        try record(
          4, "connections", "update", rowId: "c2", column: "nativeScope", value: .string(configPath))))
    let claudeScope = try #require(claude.value?.stringValue)
    #expect(claudeScope.hasPrefix("scope:"))
    #expect(!claudeScope.contains("Users"))
    #expect(claudeScope != b4Scope)

    let email = try #require(
      SyncFilter.outbound(
        try record(
          5, "connections", "insert", rowId: "c3", value: ["id": "c3", "nativeScope": "me@example.com"])))
    #expect(email.value?["nativeScope"] == .string("me@example.com"))
    let codex = try #require(
      SyncFilter.outbound(try record(6, "threads", "update", column: "nativeScope", value: "chatgpt")))
    #expect(codex.value == .string("chatgpt"))
  }

  @Test func oversizedRuntimeRequestPayloadsAreTruncated() throws {
    let big: JSONValue = ["text": .string(String(repeating: "a", count: 2 * 1024 * 1024))]
    let marker: JSONValue = [
      "truncated": true, "bytes": .number(Double(try JSONCoding.encoder.encode(big).count)),
    ]
    let insert = try #require(
      SyncFilter.outbound(
        try record(1, "runtimeRequests", "insert", value: ["id": "q1", "kind": "approval", "payload": big])))
    #expect(insert.value?["payload"] == marker)
    #expect(insert.value?["kind"] == .string("approval"))
    let update = try #require(
      SyncFilter.outbound(try record(2, "runtimeRequests", "update", column: "payload", value: big)))
    #expect(update.value == marker)
    let small: JSONValue = ["id": "q2", "payload": ["command": "ls"]]
    #expect(SyncFilter.outbound(try record(3, "runtimeRequests", "insert", value: small))?.value == small)
  }

  @Test func environmentsTravelAndEveryChangeCarriesItsClock() throws {
    for table in ["environments", "environmentFolders"] {
      let out = try #require(SyncFilter.outbound(try record(1, table, "insert", value: ["id": "r1"])))
      #expect(out.table == table)
      #expect(out.hlc == "0000000000a1-0000-local")
    }
    let update = try #require(
      SyncFilter.outbound(try record(2, "threads", "update", column: "title", value: "T")))
    #expect(update.hlc == "0000000000a1-0000-local")
    #expect(SyncFilter.outbound(try record(3, "hubLink", "update", column: "cursor", value: 1)) == nil)
  }

  @Test func connectionInsertsKeepOnlyTheKnownColumns() throws {
    #expect(SyncFilter.outbound(try record(1, "connections", "insert", value: "not an object")) == nil)
    #expect(SyncFilter.outbound(try record(2, "connections", "insert", value: nil)) == nil)

    var row: [String: JSONValue] = [:]
    for column in SyncFilter.connectionColumns { row[column] = .string("v-\(column)") }
    row["futureSecret"] = "do-not-upload"
    row["authMode"] = "header"
    row["authHeaderName"] = "X-Private"
    let out = try #require(SyncFilter.outbound(try record(3, "connections", "insert", value: .object(row))))
    guard case .object(let sent) = out.value else {
      Issue.record("expected an object")
      return
    }
    #expect(sent["futureSecret"] == nil)
    #expect(sent["authMode"] == nil)
    #expect(sent["authHeaderName"] == nil)
    for column in ["authMode", "authHeaderName"] {
      let update = try record(4, "connections", "update", column: column, value: "local")
      #expect(SyncFilter.outbound(update) == nil)
    }
    #expect(Set(sent.keys) == SyncFilter.connectionColumns)
    #expect(sent["environmentId"] == .string("v-environmentId"))
    #expect(sent["models"] == .string("v-models"))
    #expect(sent["commands"] == .string("v-commands"))
    #expect(sent["authReference"] == .null)
    #expect(sent["localServerId"] == .null)
    #expect(sent["target"] == .string(""))
    #expect(sent["label"] == .string("v-label"))
    #expect(sent["nativeScope"] == .string("v-nativeScope"))
  }
}

@Suite(.serialized) struct HubSyncTests {
  @Test func connectionEnvironmentIdIsUploaded() async throws {
    let h = try await HubHarness.start()
    defer { Task { await h.close() } }
    let seeded = try h.workspace()
    defer { try? seeded.close() }
    var db = seeded
    let environment = try db.insertEnvironment(WorkEnvironment(id: "p1"), folders: ["/tmp/b4-project"])
    let server = try db.insertLocalServer(
      LocalServer(
        id: "s1", name: "proj", projectPath: "/tmp/b4-project", nodePath: "/usr/bin/node",
        cliPath: "/tmp/b4-project/cli.js", launchMode: .development))
    _ = try db.insertConnection(
      Connection(
        id: "c-b4", kind: .b4, label: "Local B4", target: "http://127.0.0.1:9", routeKey: "/chat#agent",
        b4Mode: .managedLocal, localServerId: server.id, environmentId: environment.id))

    _ = try await h.join()
    db = h.coordinator.database
    let pushed = await h.fake.pushed.flatMap { $0 }
    let insert = try #require(pushed.first { $0.table == "connections" && $0.rowId == "c-b4" })
    #expect(insert.value?["environmentId"] == .string("p1"))
    // The machine-local columns are still blank.
    #expect(insert.value?["target"] == .string(""))
    #expect(insert.value?["localServerId"] == .null)

    // A later move travels as an update of the one column, a clear as a JSON null.
    try db.setConnectionEnvironment(id: "c-b4", environmentId: nil)
    let update = try #require(
      try db.changes(after: 0).last { $0.table == "connections" && $0.column == "environmentId" })
    let out = try #require(SyncFilter.outbound(update))
    #expect(out.column == "environmentId")
    #expect(out.value == .null)
  }

  @Test func draftSaveWakesSyncWithoutAnotherWorkspaceEvent() async throws {
    let h = try await HubHarness.start()
    defer { Task { await h.close() } }
    let seeded = try h.workspace()
    try h.seedThread(seeded)
    try seeded.close()
    _ = try await h.join()
    let db = h.coordinator.database
    let thread = try #require(try db.listThreads(.init()).first)
    try await h.untilSyncQuiet(db)
    // Let any nudge from the initial join finish. The periodic push is 30 seconds away.
    try await Task.sleep(for: .milliseconds(500))
    for text in ["isolated edit", ""] {
      let before = await h.fake.pushed.count
      _ = try await h.client.request(
        DraftSave.self, .init(threadId: thread.id, text: text),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
      let deadline = ContinuousClock.now + .seconds(5)
      while try db.unsyncedChangeCount() > 0, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }
      let changes = await h.fake.pushed.dropFirst(before).flatMap { $0 }
      try #require(changes.contains { $0.table == "drafts" && $0.rowId == thread.id })
      #expect(try db.unsyncedChangeCount() == 0)
    }
  }

  @Test func joinPushesTheBacklogAndMarksItSynced() async throws {
    let h = try await HubHarness.start()
    defer { Task { await h.close() } }
    // Threads from before the first sign-in: the joining account adopts them.
    let seeded = try h.workspace()
    try h.seedThread(seeded)
    #expect(!(try seeded.changes(after: 0).compactMap(SyncFilter.outbound)).isEmpty)
    #expect(try seeded.unsyncedChangeCount() > 0)
    try seeded.close()

    let joined = try await h.join()
    let db = h.coordinator.database
    // Everything the store held when the join pushed: the seeded rows and what the sign-in's environment
    // backfill added for them.
    let backlog = try db.changes(after: 0).compactMap(SyncFilter.outbound)
    #expect(joined.joined)
    #expect(joined.deviceId == "dev-mac")
    #expect(joined.deviceName == "Test Mac")
    #expect(joined.orgSlug == "acme")
    #expect(joined.username == "brian")
    #expect(joined.url == "http://localhost:8080")
    #expect(joined.unsyncedChanges == 0)
    #expect(joined.lastPushAt != nil)
    #expect(joined.lastError == nil)

    let pushed = await h.fake.pushed.flatMap { $0 }
    #expect(pushed.map(\.deviceSeq) == backlog.map(\.deviceSeq))
    #expect(pushed.allSatisfy { $0.table != "localServers" })
    #expect(pushed.first { $0.table == "connections" && $0.op == "insert" }?.value?["target"] == .string(""))
    #expect(try db.unsyncedChangeCount() == 0)
    let link = try #require(try db.hubLink())
    #expect(link.deviceId == "dev-mac")
    #expect(link.deviceName == "Test Mac")
    #expect(db.deviceId == "dev-mac")
    let ref = try #require(SecretRef(rawValue: link.tokenRef))
    #expect(try await h.secrets.read(ref) == "tok-very-secret")

    // The result carries neither the token, its reference, nor the enrollment code.
    let json = String(decoding: try JSONCoding.encoder.encode(joined), as: UTF8.self)
    for secret in ["tok-very-secret", link.tokenRef, code] { #expect(!json.contains(secret)) }

    // A 401 is recorded and leaves the rows unsynced; since the per-account split (Task 9) it also signs
    // the account out, so no write-driven push follows.
    let accounts = h.coordinator.accounts
    // Quiet first, so no push still in flight can sync the row below.
    try await h.untilSyncQuiet(db)
    // The push's 401 is armed before the row is written, so a push that is late, or the 30 s timer's,
    // can never sync the row first: with nothing unsynced a push sends nothing and leaves the 401 armed.
    // The row goes straight to the store (no event, so no write push), and the 401 then arrives on the
    // pull's long poll, which `setFailNextPull` wakes, unless such a push meets it sooner. Aimed at the
    // sync calls, not at whichever call comes next: a plain `setFailNext` could go to a late profile
    // read, which signs out without the link recording it.
    await h.fake.setFailNextPush(unauthorized)
    _ = try db.insertConnection(
      Connection(id: "c-after", kind: .claude, label: "After", target: "/bin/claude"))
    await h.fake.setFailNextPull(unauthorized)
    // Polled: HubSync records the 401 on the link, and the account manager signs out, with no event
    // or later hub call after it.
    let deadline = ContinuousClock.now + .seconds(10)
    while await accounts.status().state != .signedOut, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(await accounts.status().state == .signedOut)
    // The account's store, opened again: the 401 is on the link and the rows are still unsynced.
    let reopened = try WorkspaceDatabase(endpoint: db.endpoint, binDir: db.endpoint.binDir!)
    defer { try? reopened.close() }
    #expect(try reopened.hubLink()?.lastError?.contains("unauthorized") == true)
    #expect(try reopened.unsyncedChangeCount() > 0)
    #expect(try reopened.changes(after: 0).last?.deviceId == "dev-mac")
    let attempts = await h.fake.pushed.count
    // A write is now refused, signed out. Timed on purpose: past the 250 ms write debounce, no push may
    // follow; an absence has no event.
    await #expect(throws: WorkspaceError.self) { try await h.addThread() }
    try await Task.sleep(for: .milliseconds(600))
    #expect(await h.fake.pushed.count == attempts)
  }

  @Test func joinRefusesANonLoopbackHTTPURL() async throws {
    let h = try await HubHarness.start()
    defer { Task { await h.close() } }
    let error = await #expect(throws: WorkspaceError.self) {
      _ = try await h.join(url: "http://192.168.1.10:8080")
    }
    #expect(error?.code == .protocolInvalid)
    #expect(await h.fake.enrollCalls == 0)
    #expect(await h.coordinator.accounts.status().state == .signedOut)
  }

  @Test func leaveRevokesAndForgets() async throws {
    let h = try await HubHarness.start()
    defer { Task { await h.close() } }
    _ = try await h.join()
    try await h.addThread()
    let db = h.coordinator.database
    let link = try #require(try db.hubLink())
    let ref = try #require(SecretRef(rawValue: link.tokenRef))

    let left = try await h.client.request(
      HubLeave.self, EmptyParams(),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    #expect(left.joined == false)
    #expect(await h.fake.revoked)
    // Leaving signs out (Task 9 fix round 1): the hub commands answer signed_out.
    #expect(await h.coordinator.accounts.status().state == .signedOut)
    let refused = await #expect(throws: WorkspaceError.self) { _ = try await h.status() }
    #expect(refused?.code == .signedOut)
    #expect(try await h.secrets.read(ref) == nil)
    #expect(db.deviceId == "local")
    // The account's store, opened again: no link, and every change unsynced again.
    let reopened = try h.workspace()
    defer { try? reopened.close() }
    #expect(try reopened.hubLink() == nil)
    #expect(try reopened.unsyncedChangeCount() == reopened.changes(after: 0).count)
  }

  @Test func joinReportsTheDisplayName() async throws {
    let h = try await HubHarness.start()
    defer { Task { await h.close() } }
    let joined = try await h.join()
    #expect(joined.displayName == enrolled.user.displayName)
    #expect(try await h.status().displayName == enrolled.user.displayName)
  }

  @Test func leaveClearsTheDisplayName() async throws {
    let h = try await HubHarness.start()
    defer { Task { await h.close() } }
    _ = try await h.join()
    let left = try await h.client.request(
      HubLeave.self, EmptyParams(),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    #expect(left.displayName == nil)
    #expect(await h.coordinator.accounts.status().state == .signedOut)
  }

  @Test func restartFetchesTheDisplayName() async throws {
    // The name is held in memory only; a coordinator that starts on an existing link asks /v1/me.
    let db = try WorkspaceDatabase.temporary()
    let fake = FakeHubAPI()
    await fake.addEnrollmentCode(code, enrolled)
    let secrets = MemorySecretStore()
    let first = HubSync(database: db, secretStore: secrets, eventLog: EventLog(), makeAPI: { _, _ in fake })
    _ = try await first.join(url: "http://127.0.0.1:8080", code: code, deviceName: "Mac")
    await first.stop()

    let second = HubSync(database: db, secretStore: secrets, eventLog: EventLog(), makeAPI: { _, _ in fake })
    #expect(try await second.status().displayName == nil)
    await second.start()
    let deadline = ContinuousClock.now + .seconds(10)
    while try await second.status().displayName == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(try await second.status().displayName == enrolled.user.displayName)
    await second.stop()
    try db.close()
  }

  /// D-184: a join pushes every row as the joining device; a later start on the same store as another
  /// device (a sign-in that got a new one) re-announces the rows, so the hub and the phone see the
  /// current device as their owner.
  @Test func aNewDeviceReannouncesTheRowsItAlreadyPushed() async throws {
    let db = try WorkspaceDatabase.temporary()
    _ = try db.insertConnection(Connection(id: "c1", kind: .codex, label: "Codex", target: "/bin/codex"))
    _ = try db.insertThread(
      ConversationThread(
        id: "t1", connectionId: "c1", nativeThreadId: "n1", nativeScope: "s", title: "T", context: "/tmp"))
    let fake = FakeHubAPI()
    await fake.addEnrollmentCode(code, enrolled)
    let secrets = MemorySecretStore()
    let first = HubSync(database: db, secretStore: secrets, eventLog: EventLog(), makeAPI: { _, _ in fake })
    _ = try await first.join(url: "http://127.0.0.1:8080", code: code, deviceName: "Mac")
    await first.stop()
    // The join's push carried each row's own insert once; nothing was re-announced on top.
    let joinInserts = await fake.pushed.flatMap { $0 }.filter { $0.op == "insert" && $0.table == "threads" }
    #expect(joinInserts.count == 1)
    #expect(try db.unsyncedChangeCount() == 0)

    // The same store, signed in later as another device.
    var link = try #require(try db.hubLink())
    link.deviceId = "dev-mac-2"
    try db.saveHubLink(link)
    let pushedBefore = await fake.pushed.count
    let second = HubSync(database: db, secretStore: secrets, eventLog: EventLog(), makeAPI: { _, _ in fake })
    await second.start()
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
      let pushes = await fake.pushed.count
      if try db.unsyncedChangeCount() == 0, pushes > pushedBefore { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    let reannounced = await fake.pushed.dropFirst(pushedBefore).flatMap { $0 }
    #expect(Set(reannounced.filter { $0.op == "insert" }.map(\.table)) == ["connections", "threads"])
    #expect(reannounced.allSatisfy { $0.hlc?.hasPrefix("000000000000-0000-") == true })
    await second.stop()
    try db.close()
  }

  @Test func aFailedNameFetchIsRetriedAfterTheNextSuccessfulPush() async throws {
    // A coordinator started at login before the network is up: the first /v1/me fails.
    let db = try WorkspaceDatabase.temporary()
    _ = try db.insertConnection(Connection(id: "c1", kind: .codex, label: "Codex", target: "/bin/codex"))
    _ = try db.insertThread(
      ConversationThread(
        id: "t1", connectionId: "c1", nativeThreadId: "n1", nativeScope: "s", title: "T", context: "/tmp"))
    let fake = FakeHubAPI()
    await fake.addEnrollmentCode(code, enrolled)
    let secrets = MemorySecretStore()
    let first = HubSync(database: db, secretStore: secrets, eventLog: EventLog(), makeAPI: { _, _ in fake })
    _ = try await first.join(url: "http://127.0.0.1:8080", code: code, deviceName: "Mac")
    await first.stop()

    await fake.setFailMe(HubError(kind: "transport", code: "offline", message: "offline", status: 0))
    let second = HubSync(database: db, secretStore: secrets, eventLog: EventLog(), makeAPI: { _, _ in fake })
    let before = await fake.meCalls
    await second.start()
    var deadline = ContinuousClock.now + .seconds(10)
    while await fake.meCalls == before, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(try await second.status().displayName == nil)

    _ = try db.saveDraft(threadId: "t1", text: "after the network came up")
    _ = try await second.pushNow()
    deadline = ContinuousClock.now + .seconds(10)
    while try await second.status().displayName == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(try await second.status().displayName == enrolled.user.displayName)
    await second.stop()
    try db.close()
  }

  @Test func restoreIsRefusedWhileJoined() async throws {
    let h = try await HubHarness.start()
    defer { Task { await h.close() } }
    _ = try await h.join()
    let db = h.coordinator.database
    let archiveParent = try privateArchiveFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: archiveParent) }
    let backup = try await h.client.request(
      DatabaseBackup.self, DatabaseBackup.Params(path: archiveParent.path + "/archive.jsonl"),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    try await h.addThread()
    // The thread's push (debounced) must have landed before the snapshot, or it marks rows synced and
    // moves the link afterwards and the comparisons below would see the push, not the refused restore.
    try await h.untilSyncQuiet(db)
    let counts = try db.tableCounts()
    let changes = try db.changes(after: 0)
    let link = try db.hubLink()

    for replace in [true, false] {
      let error = await #expect(throws: WorkspaceError.self) {
        _ = try await h.client.request(
          DatabaseRestore.self, DatabaseRestore.Params(path: backup.path, replace: replace),
          options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
      }
      #expect(error?.code == .protocolInvalid)
      #expect(error?.message.contains("syncs with a hub") == true)
      #expect(error?.message.contains("hub leave") == false)
    }
    #expect(try db.tableCounts() == counts)
    #expect(try db.changes(after: 0) == changes)
    // The pull moves the cursor on its own; the rest of the link is untouched.
    var kept = try db.hubLink()
    kept?.cursor = link?.cursor ?? 0
    #expect(kept == link)
  }

  /// Restoring works for an account that has joined no hub. Since `hub leave` signs out (Task 9 fix
  /// round 1) only a local account is in that state.
  @Test func restoreReplacesTheStoreOfAnAccountThatJoinedNoHub() async throws {
    let h = try await HubHarness.start(signedIn: true)
    defer { Task { await h.close() } }
    let db = h.coordinator.database
    // An archive of the empty store: restoring an archive whose change log holds scalar jsonb values
    // fails independently of the hub (see the Task 7 fix report).
    let archiveParent = try privateArchiveFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: archiveParent) }
    let backup = try await h.client.request(
      DatabaseBackup.self, DatabaseBackup.Params(path: archiveParent.path + "/archive.jsonl"),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    try await h.addThread()
    let restored = try await h.client.request(
      DatabaseRestore.self, DatabaseRestore.Params(path: backup.path, replace: true),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    #expect(restored.rows == backup.rows)
    #expect(try db.listConnections(includeDisabled: true).isEmpty)
    #expect(try db.changes(after: 0).isEmpty)
  }

  @Test func pushBatchesByRowsAndBytes() async throws {
    let db = try WorkspaceDatabase.temporary()
    _ = try db.insertConnection(Connection(id: "c1", kind: .codex, label: "Codex", target: "/bin/codex"))
    _ = try db.insertThread(
      ConversationThread(
        id: "t1", connectionId: "c1", nativeThreadId: "n1", nativeScope: "s", title: "T", context: "/tmp"))
    // Nine items just under the 1 MiB truncation: about 9 MB, so the byte budget splits them.
    for index in 0..<9 {
      _ = try db.insertDisplayItem(
        DisplayItem(
          id: "big\(index)", threadId: "t1", turnId: nil, nativeItemId: nil, role: .assistant,
          type: "agentMessage", payload: ["text": .string(String(repeating: "x", count: 1_000_000))],
          sequence: index, provenance: .live))
    }
    for index in 0..<600 { _ = try db.saveDraft(threadId: "t1", text: "draft \(index)") }
    let total = try db.unsyncedChangeCount()

    let fake = FakeHubAPI()
    await fake.addEnrollmentCode(code, enrolled)
    let hub = HubSync(
      database: db, secretStore: MemorySecretStore(), eventLog: EventLog(), makeAPI: { _, _ in fake })
    let status = try await hub.join(url: "http://127.0.0.1:8080", code: code, deviceName: "Mac")
    #expect(status.unsyncedChanges == 0)

    let batches = await fake.pushed
    #expect(batches.allSatisfy { $0.count <= 500 })
    for batch in batches {
      let bytes = try JSONCoding.encoder.encode(batch).count
      #expect(bytes <= 8 * 1024 * 1024 || batch.count == 1)
    }
    #expect(batches.first?.count ?? 0 < 11)
    #expect(batches.flatMap { $0 }.count == total)
    #expect(Set(batches.flatMap { $0 }.map(\.deviceSeq)).count == total)
    try db.close()
  }

  @Test func aKeychainPromptIsReportedAndTheTokenIsReadOncePerRun() async throws {
    let db = try WorkspaceDatabase.temporary()
    _ = try db.insertConnection(Connection(id: "c1", kind: .codex, label: "Codex", target: "/bin/codex"))
    _ = try db.insertThread(
      ConversationThread(
        id: "t1", connectionId: "c1", nativeThreadId: "n1", nativeScope: "s", title: "T", context: "/tmp"))
    let fake = FakeHubAPI()
    await fake.addEnrollmentCode(code, enrolled)
    let secrets = GatedSecretStore()
    let makeAPI: HubSync.APIFactory = { _, token in TokenReadingAPI(fake: fake, token: token) }
    let joining = HubSync(database: db, secretStore: secrets, eventLog: EventLog(), makeAPI: makeAPI)
    _ = try await joining.join(url: "http://127.0.0.1:8080", code: code, deviceName: "Mac")
    #expect(await secrets.reads == 0, "a join keeps the token it stored")

    // After a restart the token has to be read; hold that read open, as an unanswered prompt does.
    await secrets.hold()
    let hub = HubSync(database: db, secretStore: secrets, eventLog: EventLog(), makeAPI: makeAPI)
    await hub.start()
    _ = try db.saveDraft(threadId: "t1", text: "typed while the prompt is up")
    let push = Task { try await hub.pushNow() }
    await secrets.heldRead()

    let waiting = try await hub.status()
    #expect(waiting.lastError?.contains("answer the Keychain prompt") == true)
    #expect(waiting.unsyncedChanges > 0)

    await secrets.release()
    _ = try await push.value
    let answered = try await hub.status()
    #expect(answered.unsyncedChanges == 0)
    #expect(answered.lastError == nil)

    _ = try db.saveDraft(threadId: "t1", text: "and after")
    _ = try await hub.pushNow()
    #expect(await secrets.reads == 1, "the push, the pull, and later pushes share one read")
    await hub.stop()
    try db.close()
  }

  // MARK: - The hub's storage ceiling

  /// A store with one thread `t1`, joined to a fake hub with nothing left to push. The sync is not
  /// started unless asked, so no timer, write nudge, or pull runs beside the test's own calls.
  private func joinedSync(
    started: Bool = false
  ) async throws -> (db: WorkspaceDatabase, fake: FakeHubAPI, hub: HubSync) {
    let db = try WorkspaceDatabase.temporary()
    _ = try db.insertConnection(Connection(id: "c1", kind: .codex, label: "Codex", target: "/bin/codex"))
    _ = try db.insertThread(
      ConversationThread(
        id: "t1", connectionId: "c1", nativeThreadId: "n1", nativeScope: "s", title: "T", context: "/tmp"))
    let fake = FakeHubAPI()
    await fake.addEnrollmentCode(code, enrolled)
    let hub = HubSync(
      database: db, secretStore: MemorySecretStore(), eventLog: EventLog(), makeAPI: { _, _ in fake })
    if started { await hub.start() }
    _ = try await hub.join(url: "http://127.0.0.1:8080", code: code, deviceName: "Mac")
    try #require(try db.unsyncedChangeCount() == 0)
    return (db, fake, hub)
  }

  /// The window says why the hub is turning the account away from this, not from the error's words. A
  /// suspension is read from the recorded error and ends when the relay link is up again, which can be
  /// before the next pull clears the error.
  @Test func theRefusalNamesASuspensionUntilTheLinkIsBackAndAHeldPush() {
    let suspended =
      "Pull: "
      + HubError(
        kind: "request_error", code: "account_suspended", message: "this account is suspended", status: 403
      ).description
    let refused = HubLinkStatus(state: .connecting, lastError: "refused (403)")
    let connected = HubLinkStatus(state: .connected)
    #expect(HubSync.refusal(lastError: suspended, relay: refused, pushesHeld: false) == .accountSuspended)
    #expect(HubSync.refusal(lastError: suspended, relay: nil, pushesHeld: true) == .accountSuspended)
    #expect(HubSync.refusal(lastError: suspended, relay: connected, pushesHeld: false) == nil)
    #expect(HubSync.refusal(lastError: suspended, relay: connected, pushesHeld: true) == .storageCeiling)
    #expect(HubSync.refusal(lastError: ceilingNotice, relay: connected, pushesHeld: true) == .storageCeiling)
    #expect(HubSync.refusal(lastError: "Pull: no route", relay: refused, pushesHeld: false) == nil)
    #expect(HubSync.refusal(lastError: nil, relay: connected, pushesHeld: false) == nil)
  }

  /// With and without the hub's hint: without one the hold is an hour.
  @Test(arguments: [3_600_000, nil] as [Int?])
  func storageCeilingKeepsTheQueueAndHoldsBackgroundPushes(retryAfterMs: Int?) async throws {
    let (db, fake, hub) = try await joinedSync()
    await fake.setPushError(storageCeiling(retryAfterMs: retryAfterMs))
    _ = try db.saveDraft(threadId: "t1", text: "past the ceiling")
    let queued = try db.unsyncedChanges(limit: 10)
    try #require(!queued.isEmpty)
    let before = await fake.pushCalls

    await hub.backgroundPush(reason: "write")
    #expect(await fake.pushCalls == before + 1)
    #expect(try db.unsyncedChanges(limit: 10) == queued)
    #expect(try await hub.status().lastError == ceilingNotice)
    #expect(try await hub.status().refusal == HubRefusal.storageCeiling.rawValue)

    await hub.backgroundPush(reason: "timer")
    await hub.backgroundPush(reason: "write")
    await hub.nudge()
    // Past the nudge's 250 ms.
    try await Task.sleep(for: .milliseconds(600))
    #expect(await fake.pushCalls == before + 1)
    #expect(try db.unsyncedChanges(limit: 10) == queued)
    #expect(try await hub.status().lastError == ceilingNotice)
    await hub.stop()
    try db.close()
  }

  @Test func aStorageCeilingHoldEndsAfterTheHintAndClearsOnSuccess() async throws {
    let (db, fake, hub) = try await joinedSync()
    await fake.setPushError(storageCeiling(retryAfterMs: 50))
    _ = try db.saveDraft(threadId: "t1", text: "past the ceiling")
    let before = await fake.pushCalls
    await hub.backgroundPush(reason: "write")
    #expect(try await hub.status().lastError == ceilingNotice)

    try await Task.sleep(for: .milliseconds(200))
    await fake.setPushError(nil)
    await hub.backgroundPush(reason: "timer")
    #expect(await fake.pushCalls == before + 2)
    #expect(try db.unsyncedChanges(limit: 10).isEmpty)
    #expect(try await hub.status().lastError == nil)
    await hub.stop()
    try db.close()
  }

  @Test func anExplicitPushStillTriesDuringAHoldAndItsSuccessEndsIt() async throws {
    let (db, fake, hub) = try await joinedSync()
    let refusal = storageCeiling(retryAfterMs: 3_600_000)
    await fake.setPushError(refusal)
    _ = try db.saveDraft(threadId: "t1", text: "past the ceiling")
    let before = await fake.pushCalls
    await hub.backgroundPush(reason: "write")
    await #expect(throws: refusal) { try await hub.pushNow() }
    #expect(await fake.pushCalls == before + 2)

    await fake.setPushError(nil)
    _ = try await hub.pushNow()
    #expect(try await hub.status().lastError == nil)
    // The hour is not waited out once the hub has accepted a push.
    _ = try db.saveDraft(threadId: "t1", text: "room again")
    await hub.backgroundPush(reason: "write")
    #expect(await fake.pushCalls == before + 4)
    #expect(try db.unsyncedChangeCount() == 0)
    await hub.stop()
    try db.close()
  }

  @Test func aBackgroundPushWaitingBehindTheRefusedOneIsHeldToo() async throws {
    let (db, fake, joining) = try await joinedSync()
    let link = try #require(try db.hubLink())
    await joining.stop()
    let secrets = GatedSecretStore()
    await secrets.put(try #require(SecretRef(rawValue: link.tokenRef)), value: enrolled.token)
    await secrets.hold()
    await fake.setPushError(storageCeiling(retryAfterMs: 3_600_000))
    _ = try db.saveDraft(threadId: "t1", text: "past the ceiling")
    let before = await fake.pushCalls

    let hub = HubSync(
      database: db, secretStore: secrets, eventLog: EventLog(),
      makeAPI: { _, token in TokenReadingAPI(fake: fake, token: token) })
    await hub.start()
    let pushes = (0..<3).map { _ in Task { await hub.backgroundPush(reason: "write") } }
    await secrets.heldRead()
    // Time for every push to be under way or waiting while the token read is held open.
    try await Task.sleep(for: .milliseconds(500))
    await secrets.release()
    for push in pushes { await push.value }
    #expect(await fake.pushCalls == before + 1)
    await hub.stop()
    try db.close()
  }

  /// The coordinator's own wake handler, not only `backgroundPush`: it pushes a backlog, but not while
  /// the ceiling holds pushes.
  @Test func aWakePushesTheBacklogExceptDuringAHold() async throws {
    let h = try await HubHarness.start()
    defer { Task { await h.close() } }
    _ = try await h.join()
    let db = h.coordinator.database
    try await h.untilSyncQuiet(db)
    // Each wake is further ahead than the last, which moved the watcher's own clock on.
    func wake(ahead: Duration) async {
      let gap = await h.coordinator.sleepWatcher.tick(continuous: .now + ahead, suspending: .now)
      #expect(gap != nil)
    }

    // Written straight to the store, so no event nudges a push.
    _ = try db.insertEnvironment(WorkEnvironment(id: "e1"), folders: ["/tmp/b4-wake-1"])
    await wake(ahead: .seconds(120))
    #expect(try db.unsyncedChangeCount() == 0)

    await h.fake.setPushError(storageCeiling(retryAfterMs: 3_600_000))
    _ = try db.insertEnvironment(WorkEnvironment(id: "e2"), folders: ["/tmp/b4-wake-2"])
    await h.coordinator.hub.backgroundPush(reason: "timer")
    #expect(try await h.status().lastError == ceilingNotice)
    let refused = await h.fake.pushCalls
    await wake(ahead: .seconds(240))
    #expect(await h.fake.pushCalls == refused)
    #expect(try db.unsyncedChangeCount() > 0)
    #expect(try await h.status().lastError == ceilingNotice)
  }

  @Test func pullsContinueDuringAHoldAndKeepItsNotice() async throws {
    let (db, fake, hub) = try await joinedSync(started: true)
    await fake.setDevices([
      DeviceInfo(id: "dev-mac", name: "Mac", platform: "macos"),
      DeviceInfo(id: "dev-phone", name: "Phone", platform: "ios"),
    ])
    await fake.setPushError(storageCeiling(retryAfterMs: 3_600_000))
    _ = try db.saveDraft(threadId: "t1", text: "past the ceiling")
    await hub.backgroundPush(reason: "write")
    #expect(try await hub.status().lastError == ceilingNotice)

    func rename(_ title: String, ahead: UInt64) async throws {
      let next = (await fake.stored.last?.hubSeq ?? 0) + 1
      await fake.append([
        StoredChange(
          hubSeq: next, deviceId: "dev-phone", deviceSeq: next, wall: Int(epochMillis()), table: "threads",
          rowId: "t1", op: "update", column: "title", value: .string(title),
          hlc: HLC(millis: epochMillis() + ahead, counter: 0, deviceId: "dev-phone").rawValue)
      ])
      let deadline = ContinuousClock.now + .seconds(30)
      while try db.listThreads(.init()).first?.title != title, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(try db.listThreads(.init()).first?.title == title)
    }
    try await rename("From the phone", ahead: 60_000)
    #expect(try await hub.status().lastError == ceilingNotice)

    // A pull that fails and recovers shows its own error in between, then the notice again: with the
    // pushes held, no push would put it back.
    await fake.untilPulling()
    await fake.setFailNextPull(HubError(kind: "transport", code: "transport", message: "offline", status: 0))
    try await rename("After an outage", ahead: 120_000)
    let deadline = ContinuousClock.now + .seconds(10)
    while try await hub.status().lastError != ceilingNotice, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(try await hub.status().lastError == ceilingNotice)
    #expect(try db.unsyncedChangeCount() > 0)
    await hub.stop()
    try db.close()
  }
}
