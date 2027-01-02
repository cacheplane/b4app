import ClaudeAdapter
import CodexAdapter
import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

/// Owns adapters per connection, the turn lifecycle, the display projection, and runtime requests.
/// It is the only writer of turns, display items, and runtime requests (spec sections 6 and 10).
public actor SessionService {
  public typealias AdapterFactory =
    @Sendable (Connection, [String: String], String, any SecretStore) throws -> any AgentAdapter

  public struct Context: Sendable {
    public var database: WorkspaceDatabase
    public var eventLog: EventLog
    public var diagnostics: DiagnosticsService
    public var environment: [String: String]
    public var clientVersion: String
    public var secretStore: any SecretStore
    public var adapterFactory: AdapterFactory
    /// Managed B4 servers (M4); a managed route connection is usable only while its server is ready.
    public var servers: LocalServerService?
    /// Decides which environment a new thread joins. The router must be given the same instance: its
    /// environment edits and this service's thread inserts serialise on that one actor.
    public var environments: EnvironmentService
    /// The waits between tries of a check that found its runtime unreachable (settings connections).
    public var checkRetryDelays: [Duration]
    /// How often deleted threads' runtime copies are retried (deleting threads); zero runs no sweep loop.
    public var threadDeleteSweep: Duration
    /// The account's background tasks; the projection hands it the adapters' task events.
    public var backgroundTasks: BackgroundTaskService?
    // The coordinator checks its own bundle and the scope's hub independently of the app.
    var protocolTransport: ProtocolConversation.Transport?
    /// How long a running protocol turn stays quiet before the thread is read for an end nobody announced.
    var protocolQuietInterval: Duration = .seconds(4)
    private(set) var allowsProtocolRelay = false
    var currentProtocolAccount: (@Sendable () -> AccountRow?)?

    mutating func configureProtocolExecution(
      flavor: Flavor, accountHubURL: String?, bundleID: String? = Bundle.main.bundleIdentifier,
      bundleFlavor: String? = Bundle.main.infoDictionary?["B4AppFlavor"] as? String
    ) {
      guard
        flavor.allowsMacProtocolExecution(
          accountHubURL: accountHubURL, bundleID: bundleID, bundleFlavor: bundleFlavor)
      else {
        allowsProtocolRelay = false
        protocolTransport = nil
        return
      }
      allowsProtocolRelay = flavor == .beta || flavor == .prod
      protocolTransport = { $0 }
    }

    public init(
      database: WorkspaceDatabase, eventLog: EventLog, diagnostics: DiagnosticsService,
      environment: [String: String], clientVersion: String, secretStore: any SecretStore,
      environments: EnvironmentService, adapterFactory: AdapterFactory? = nil,
      servers: LocalServerService? = nil,
      checkRetryDelays: [Duration] = [.seconds(1), .seconds(3)], threadDeleteSweep: Duration = .zero,
      backgroundTasks: BackgroundTaskService? = nil
    ) {
      self.database = database
      self.eventLog = eventLog
      self.diagnostics = diagnostics
      self.environment = environment
      self.clientVersion = clientVersion
      self.secretStore = secretStore
      self.adapterFactory = adapterFactory ?? SessionService.defaultAdapterFactory
      self.servers = servers
      self.environments = environments
      self.checkRetryDelays = checkRetryDelays
      self.threadDeleteSweep = threadDeleteSweep
      self.backgroundTasks = backgroundTasks
    }
  }

  /// Harness adapters; historical B4 and the staged protocol runtime cannot execute here.
  public static let defaultAdapterFactory: AdapterFactory = { connection, environment, version, secrets in
    switch connection.kind {
    case .codex:
      let mode = try CodexAuthentication.resolve(environment: environment)
      return CodexAdapter(
        connection: connection, environment: environment, clientVersion: version, authentication: mode)
    case .claude:
      return ClaudeAdapter(connection: connection, environment: environment, clientVersion: version)
    case .b4: throw SessionService.legacyProtocolReadOnlyError
    case .agentProtocol: throw SessionService.protocolUnavailableError
    }
  }

  static let legacyProtocolReadOnlyError = WorkspaceError(
    .unsupportedCapability,
    "This B4 connection is historical and read-only. Use an upgraded Agent Protocol connection for new conversations.",
    details: ["reason": "agent_protocol_cutover"])
  static let protocolUnavailableError = WorkspaceError(
    .unsupportedCapability, "Agent Protocol execution is not available in this build.")

  let context: Context
  var adapters: [String: any AgentAdapter] = [:]
  var protocolConversations: [Data: (owner: ProtocolConversation, task: Task<Void, Never>)] = [:]
  var protocolObserverCancellations: [Data: @Sendable () -> Void] = [:]
  var protocolObservers: [Data: UUID] = [:]
  var protocolAnswersInFlight: Set<Data> = []
  var protocolOperationsInFlight: Set<UUID> = []
  // Only newly issued, uncommitted endpoint references may be bound to a new destination.
  var protocolCredentials: [SecretRef: Data] = [:]
  var protocolCredentialsInUse: Set<SecretRef> = []
  var pendingCredentialRemovals: Set<SecretRef> = []
  var temporaryCredentials: Set<SecretRef> = []
  var stagedProtocolProfiles: [Data: StagedProtocolProfile] = [:]
  var pumps: [String: Task<Void, Never>] = [:]
  /// A create or send may be waiting on the adapter before any work is visible in storage.
  var connectionUses: [String: Int] = [:]

  private func endUse(_ id: String) {
    if connectionUses[id] == 1 { connectionUses[id] = nil } else { connectionUses[id, default: 0] -= 1 }
  }

  /// Connections with a background check in progress (`inspectInBackground`).
  var runningChecks: Set<String> = []
  /// Set by `shutdown`; no adapter is made after it.
  var closing = false
  /// The first `shutdown`'s work, which every later call waits for.
  private var shutdownWork: Task<Void, Never>?
  /// Runtime requests whose answer is with the adapter right now. `requestRespond` suspends on the
  /// adapter before it marks the request resolved, so without this a second answer (one from the Mac,
  /// one relayed from the phone) could reach the runtime too.
  private var answering: Set<String> = []
  /// The text each open message has streamed so far, by thread id and native item id. A runtime that is
  /// stopped mid-reply (Codex) never completes the item, so without this the reply is stored empty.
  private var streamed: [String: [String: String]] = [:]
  /// Output running tools have printed and not yet written to their item, by thread id and native item
  /// id (`tool.output_delta`). A write is due `outputFlushDelay` after the first unwritten delta.
  private var liveOutput: [String: [String: String]] = [:]
  private var outputFlushDue: Set<String> = []  // "<thread id> <native item id>"
  static let outputFlushDelay: Duration = .milliseconds(250)
  /// The step of its plan each running turn is at, by turn id: what the turn's next item is filed under.
  private var planSteps: [String: PlanStep] = [:]
  /// How far each running turn's plan was when the thread list was last told, by the app's turn id.
  private var planProgress: [String: PlanProgress] = [:]
  /// The most of a running tool's output its item keeps (the end of it); its completion stores the whole.
  static let liveOutputLimit = 64_000
  /// Deleted threads whose runtime copy is being deleted right now, so two sweeps never both try one.
  var deletingThreads: Set<String> = []
  let logger = Log.logger("sessions")
  var db: WorkspaceDatabase { context.database }

  public init(context: Context) {
    self.context = context
  }

  /// Coordinator start: process-bound harness requests expire and non-terminal harness turns become
  /// reconciling. Historical B4 facts stay unchanged, except that no reply is live until an observer says so
  /// again; protocol recovery owns its own revalidation.
  public func start() {
    // Before anything that can open an observer, whose first image puts the flag back if the run goes on.
    do {
      _ = try db.clearLiveReplies()
    } catch {
      logger.error("startup live reply clear failed: \(String(describing: error), privacy: .public)")
    }
    if let servers = context.servers {
      pumps["managed-servers"] = Task { [weak self] in
        for await event in servers.events() {
          guard let self else { return }
          await self.environment(event)
        }
      }
    }
    var leftBehind: [String: [String]] = [:]
    do {
      let processConnections = try db.listConnections(includeDisabled: true).filter {
        $0.kind == .codex || $0.kind == .claude
      }
      let processConnectionIds = Set(processConnections.map(\.id))
      for connection in processConnections {
        _ = try db.expireRuntimeRequests(connectionId: connection.id)
      }
      for turn in try db.unresolvedTurns() {
        guard let thread = try db.thread(id: turn.threadId),
          processConnectionIds.contains(thread.connectionId)
        else { continue }
        try markUnlinkedSteersNotSent(turn)
        guard turn.status != .reconciling else { continue }
        _ = try db.updateTurn(id: turn.id) {
          $0.status = .reconciling
          if $0.submission == .acknowledged || $0.nativeTurnId != nil { $0.submission = .unknown }
        }
      }
    } catch {
      logger.error("startup reconciliation failed: \(String(describing: error), privacy: .public)")
    }
    // The agents that ran in a process that did not survive can never end. They are taken here, before
    // any session can start, and closed as stopped beside `start()`; an agent opened later is not theirs.
    // Every thread with a turn that counts open work is taken, even with no agent in progress (a count
    // left behind by a recount that never ran), so the close's recount brings that count back to zero.
    do {
      let turnsByThread = Dictionary(grouping: try db.turnsWithOpenWork(), by: \.threadId)
      for (threadId, turns) in turnsByThread {
        guard let thread = try db.thread(id: threadId),
          let connection = try db.connection(id: thread.connectionId),
          connection.kind == .codex || connection.kind == .claude
        else { continue }
        leftBehind[threadId] = try openAgentItems(threadId: threadId, turns: turns)
      }
    } catch {
      logger.error("startup open work read failed: \(String(describing: error), privacy: .public)")
    }
    startOpenWorkClose(leftBehind)
    startThreadDeleteSweep()
    readMissingCommands()
    checkOpenSignIns()
  }

  /// A message steered into `turn` (a user item carrying its send's `operationId`, which a turn's own first
  /// message never does) that the runtime never echoed, left by a coordinator that stopped before the
  /// steer's answer: whether it reached the runtime is unknown, so it reads "Not sent." as a refused
  /// steer does, and a retry of it is refused. A late echo or acknowledgement still clears it (D-277). An
  /// item that is its turn's own message (the turn the runtime's acknowledgement made for it) was taken.
  /// Start-up only, before any session runs, so no steer of this process can be in flight.
  private func markUnlinkedSteersNotSent(_ turn: Turn) throws {
    for item in try db.displayItems(threadId: turn.threadId)
    where item.turnId == turn.id && item.role == .user && item.nativeItemId == nil
      && item.payload["notSent"] == nil
    {
      // A turn made for the item by the runtime's acknowledgement carries its operationId: taken.
      guard let operationId = item.payload["operationId"]?.stringValue, operationId != turn.operationId
      else { continue }
      _ = try db.updateDisplayItem(id: item.id) {
        var payload = $0.payload.objectValue ?? [:]
        payload["notSent"] = true
        $0.payload = .object(payload)
      }
    }
  }

  /// Dispose every adapter. `closing` is set before the first suspension, so no adapter (and no
  /// runtime) can be made once a shutdown has begun.
  ///
  /// The adapters are disposed side by side (each runtime may take a moment to exit). The first call's
  /// work is kept as `shutdownWork`, and every call, overlapping or later, waits for it, so none returns
  /// before the stopped runtimes' rows are ended (`AccountScope.close` shuts the background-task
  /// service down next). A cancelled caller cancels the work, which then stops waiting for runtimes to
  /// leave by themselves and terminates them.
  public func shutdown() async {
    let work: Task<Void, Never>
    if let shutdownWork {
      work = shutdownWork
    } else {
      closing = true
      work = Task { await self.shutDownOnce() }
      shutdownWork = work
    }
    await withTaskCancellationHandler {
      await work.value
    } onCancel: {
      work.cancel()
    }
  }

  /// The one shutdown's work (`shutdown`).
  private func shutDownOnce() async {
    for conversation in protocolConversations.values {
      conversation.owner.close()
      conversation.task.cancel()
    }
    protocolConversations.removeAll()
    adopted.removeAll()
    adoptionOrder.removeAll()
    let pendingPreview = preview?.worker
    preview = nil
    let pendingScans = Array(scans.values)
    scans.removeAll()
    stagedProtocolProfiles.removeAll()
    protocolObservers.removeAll()
    for cancel in protocolObserverCancellations.values { cancel() }
    protocolObserverCancellations.removeAll()
    for (id, pump) in pumps { pump.cancel(); pumps[id] = nil }
    // Captured before the adapters are cleared, so a runtime that had to be killed is told from one that
    // left by itself.
    let runtimes = adapters
    let disposing = Array(adapters.values) + Array(importReaders.values)
    importReaders.removeAll()
    adapters = [:]
    // Release unfinished picker credentials in their original scope before its database closes.
    // Consult the stored rows too, in case a save committed but its reply was lost.
    for ref in temporaryCredentials {
      _ = try? await credentialRemove(.init(reference: ref.rawValue))
    }
    await withTaskGroup(of: Void.self) { group in
      if let pendingPreview { group.addTask { await pendingPreview.stop() } }
      for scan in pendingScans { group.addTask { await scan.stop() } }
      for adapter in disposing { group.addTask { await adapter.dispose() } }
    }
    // The runtimes are gone now, and with them every task they ran.
    var forced: Set<String> = []
    for (connectionId, adapter) in runtimes {
      if let codex = adapter as? CodexAdapter, await codex.forcedExitWithTasks { forced.insert(connectionId) }
    }
    // Read after disposal, not before: a start report already in flight when the pumps were cancelled
    // can still add a thread's first task while the runtimes leave.
    await endTasksOfStoppedRuntimes(threadsWithOpenTasks(), forcedConnections: forced)
  }

  // MARK: - Adapters

  func adapter(for connection: Connection) throws -> any AgentAdapter {
    if closing { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
    // Check before a cached or injected factory can create/reuse any upstream adapter.
    if connection.isProtocolReadOnly { throw Self.legacyProtocolReadOnlyError }
    if connection.kind == .agentProtocol { throw Self.protocolUnavailableError }
    guard connection.enabled else {
      throw WorkspaceError(.endpointUnavailable, "This connection was removed.")
    }
    if let existing = adapters[connection.id] { return existing }
    let adapter = try context.adapterFactory(
      connection, context.environment, context.clientVersion, context.secretStore)
    adapters[connection.id] = adapter
    let connectionId = connection.id
    pumps[connectionId] = Task { [weak self] in
      for await event in adapter.events() {
        // An in-flight next() can still return a buffered event after cancellation.
        // A disconnect from dispose() must not mark tasks lost before shutdown classifies the exit.
        guard let self, !Task.isCancelled else { return }
        await self.environment(event)
      }
    }
    return adapter
  }

  func connectionAndAdapter(id: String) throws -> (Connection, any AgentAdapter) {
    guard let connection = try db.connection(id: id) else {
      throw WorkspaceError(.notFound, "Connection \(id) does not exist.")
    }
    return (connection, try adapter(for: connection))
  }

  private func threadContext(id: String) throws -> (ConversationThread, Connection, any AgentAdapter) {
    guard let thread = try db.thread(id: id), thread.userDeletedAt == nil else {
      throw WorkspaceError(.notFound, "Thread \(id) does not exist.")
    }
    let (connection, adapter) = try connectionAndAdapter(id: thread.connectionId)
    return (thread, connection, adapter)
  }

  // MARK: - Connections

  public func connectionAdd(_ params: ConnectionAdd.Params) async throws -> ConnectionAdd.Result {
    let executableName: String
    let defaultLabel: String
    switch params.kind {
    case .codex:
      executableName = "codex"
      defaultLabel = "Codex"
    case .claude:
      executableName = "claude"
      defaultLabel = "Claude Code"
    case .b4:
      throw Self.legacyProtocolReadOnlyError
    case .agentProtocol:
      return try await addProtocolConnection(params)
    }
    let located = ExecutableLocator.find(
      executableName, explicitPath: params.executablePath, environment: context.environment)
    let target = params.executablePath ?? located?.path ?? ""
    if let existing = try db.connections(kind: params.kind).first(where: { $0.enabled && $0.target == target }
    ) {
      return try await connectionInspect(ConnectionInspect.Params(connectionId: existing.id))
    }
    let connection = try db.insertConnection(
      Connection(
        id: UUID().uuidString.lowercased(), kind: params.kind, label: params.label ?? defaultLabel,
        target: target, status: .connecting))
    return try await connectionInspect(ConnectionInspect.Params(connectionId: connection.id))
  }

  /// A managed route connection is reachable only while its server is ready; nothing is auto-started.
  private func managedServerOutage(_ connection: Connection) async -> WorkspaceError? {
    guard connection.b4Mode == .managedLocal, let servers = context.servers else { return nil }
    // Its project was removed (D-231): there is no server to start, and the old port may be anyone's.
    guard let serverId = connection.localServerId else {
      return WorkspaceError(
        .endpointUnavailable,
        "This thread's B4 project was removed from this Mac. Add the project again to start a new thread.",
        details: ["reason": "server_removed"])
    }
    if await servers.isReady(id: serverId) { return nil }
    let name = (try? await servers.resolve(serverId))?.name ?? serverId
    return WorkspaceError(
      .endpointUnavailable, "Server \(name) is stopped. Run `agent-workspace server start \(name)`.",
      details: ["serverId": .string(serverId), "reason": "server_stopped"])
  }

  /// Store an endpoint secret and hand back its reference. The value is never logged or echoed.
  public func credentialAdd(_ params: CredentialAdd.Params) async throws -> CredentialAdd.Result {
    let label = params.label.trimmingCharacters(in: .whitespaces)
    guard !label.isEmpty else { throw WorkspaceError(.protocolInvalid, "A credential needs a label.") }
    guard !params.value.isEmpty else {
      throw WorkspaceError(.protocolInvalid, "The credential value is empty.")
    }
    let ref = SecretRef.make()
    try await context.secretStore.put(ref, value: params.value)
    if params.temporary == true {
      guard !closing, !Task.isCancelled else {
        _ = try? await context.secretStore.remove(ref)
        throw Self.settingsRefusal
      }
      temporaryCredentials.insert(ref)
    }
    protocolCredentials[ref] = Data()
    return CredentialAdd.Result(reference: ref.rawValue, label: label)
  }

  public func connectionInspect(_ params: ConnectionInspect.Params) async throws -> ConnectionAdd.Result {
    connectionUses[params.connectionId, default: 0] += 1
    defer { endUse(params.connectionId) }
    let (connection, adapter) = try connectionAndAdapter(id: params.connectionId)
    if params.background == true { return inspectInBackground(connection) }
    var inspection: ConnectionInspection
    // The sign-in as it was stored when the runtime was asked.
    var askedAt = connection.authStatus
    if let outage = await managedServerOutage(connection) {
      inspection = ConnectionInspection(
        status: .offline, authStatus: .notRequired, message: outage.message, error: outage)
    } else {
      (inspection, askedAt) = try await inspectRetrying(connection, adapter: adapter)
    }
    let commands = await commandsToStore(connection, inspection: inspection, adapter: adapter)
    let updated =
      try db.updateConnection(id: connection.id) { [inspection, askedAt] in
        $0.status = inspection.status
        // One that changed since is newer than the answer, unless the runtime's exit left it unknown.
        if $0.authStatus == askedAt || $0.authStatus == .unknown { $0.authStatus = inspection.authStatus }
        $0.capabilities = inspection.capabilities
        $0.models = inspection.models
        if let commands { $0.commands = commands }
        if let path = inspection.executablePath, $0.target.isEmpty { $0.target = path }
        // The identity the runtime presents now; nil (signed out, unreachable) keeps the last known one.
        if let scope = inspection.nativeScope, !scope.isEmpty { $0.nativeScope = scope }
      } ?? connection
    inspection.authStatus = updated.authStatus
    await publishVisibleEvent(
      try AdapterEvent.connectionChanged(
        connectionId: connection.id, status: inspection.status, authStatus: inspection.authStatus,
        transport: .disconnected, message: inspection.message
      ).carrying(updated))
    if inspection.status == .ready, inspection.authStatus == .authenticated {
      await refreshUsage(connectionId: connection.id, adapter: adapter)
    }
    return ConnectionAdd.Result(connection: updated, inspection: inspection)
  }

  public func connectionLogin(_ params: ConnectionLogin.Params) async throws -> ConnectionLogin.Result {
    connectionUses[params.connectionId, default: 0] += 1
    defer { endUse(params.connectionId) }
    let (_, adapter) = try connectionAndAdapter(id: params.connectionId)
    guard let capable = adapter as? any LoginCapable else {
      throw WorkspaceError.unsupported("login", plannedFor: "M3")
    }
    let login = try await capable.startLogin()
    _ = try db.updateConnection(id: params.connectionId) { $0.authStatus = .authenticating }
    return ConnectionLogin.Result(authUrl: login.authUrl, loginId: login.loginId)
  }

  // MARK: - Threads

  public func threadCreate(
    _ params: ThreadCreate.Params, operationId: String? = nil
  ) async throws -> ThreadCreate.Result {
    try await threadCreate(params, model: nil, permission: nil, operationId: operationId)
  }

  /// `threadCreate` with the thread's runtime choices, already validated (`threadStart`): they are stored
  /// on the new thread and the runtime's session starts with them. A Codex or Claude create with no
  /// `workingDirectory` works in a folder the app makes for the thread (`appFolder(forThread:)`), made
  /// after every check that can refuse; it has no environment.
  func threadCreate(
    _ params: ThreadCreate.Params, model: String?, permission: String?, operationId: String? = nil
  ) async throws -> ThreadCreate.Result {
    connectionUses[params.connectionId, default: 0] += 1
    defer { endUse(params.connectionId) }
    if context.protocolTransport != nil, let connection = try db.connection(id: params.connectionId),
      connection.kind == .agentProtocol
    {
      guard model == nil, permission == nil, params.workingDirectory == nil else {
        throw Self.protocolUnavailableError
      }
      let id = params.threadId ?? operationId?.lowercased() ?? UUID().uuidString.lowercased()
      let thread = try await createProtocolConversation(connection, id: id, title: params.title)
      return ThreadCreate.Result(thread: thread)
    }
    let (connection, adapter) = try connectionAndAdapter(id: params.connectionId)
    if let outage = await managedServerOutage(connection) { throw outage }
    let threadId = params.threadId ?? UUID().uuidString.lowercased()
    let input: NewSessionInput
    let threadContext: String?
    let defaultTitle: String
    // The folder this call made for the thread, taken back (only while still empty) if the create fails.
    var madeFolder: String?
    let directory: String
    if let requested = params.workingDirectory, !requested.isEmpty {
      var isDirectory: ObjCBool = false
      directory = (requested as NSString).expandingTildeInPath
      guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
        isDirectory.boolValue
      else {
        throw WorkspaceError(
          .protocolInvalid, "Working directory \(requested) does not exist.",
          details: ["workingDirectory": .string(requested)])
      }
    } else {
      let made = try makeAppFolder(forThread: threadId)
      directory = made.path
      if made.created { madeFolder = made.path }
    }
    // The environment that owns its folder may already list other folders for the runtime to reach.
    let canonical = Self.canonicalDirectory(directory)
    let others = try db.environment(folderPath: canonical)?.folders.map(\.path).filter { $0 != canonical }
    input = NewSessionInput(
      workingDirectory: directory, model: model, permission: permission,
      additionalDirectories: Self.existingDirectories(others ?? []))
    threadContext = directory
    defaultTitle = (directory as NSString).lastPathComponent
    let thread: ConversationThread
    let ref: NativeSessionRef
    do {
      ref = try await adapter.createSession(input)
      if !ref.nativeScope.isEmpty, connection.nativeScope != ref.nativeScope {
        _ = try db.updateConnection(id: connection.id) { $0.nativeScope = ref.nativeScope }
      }
      let title = params.title?.trimmingCharacters(in: .whitespaces)
      let newThread = ConversationThread(
        id: threadId, connectionId: connection.id, nativeThreadId: ref.nativeSessionId,
        nativeScope: ref.nativeScope, title: (title?.isEmpty == false ? title : nil) ?? defaultTitle,
        context: threadContext, model: model, permission: permission)
      // The thread joins the environment of its folder (created on first use) in one step with its insert, so
      // no environment edit can land in between; `context` stays as given. An app folder joins none.
      thread = try await context.environments.insertThread(newThread, connection: connection)
    } catch {
      if let madeFolder { discardAppFolder(madeFolder) }
      throw error
    }
    await publishVisibleEvent(
      AdapterEvent(
        kind: .sessionCreated, connectionId: connection.id, threadId: thread.id,
        nativeIds: ["threadId": ref.nativeSessionId], payload: ["scope": .string(ref.nativeScope)]))
    await publishVisibleEvent(try AdapterEvent.threadUpdated(thread))
    return ThreadCreate.Result(thread: thread)
  }

  private struct ImportKey: Hashable {
    let connectionId: String
    let session: String
  }

  private struct PendingImport {
    let operationId: String?
    let params: ThreadImport.Params
    let task: Task<ConversationThread, Error>
  }
  private var imports: [ImportKey: PendingImport] = [:]
  private var adopted: [String: (params: ThreadImport.Params, id: String)] = [:]
  private var adoptionOrder: [String] = []
  var scans: [String: SessionScan<NativeSessionPage>] = [:]
  var preview: (id: String, worker: SessionScan<ThreadPreview.Result>)?
  private var importReaders: [ImportKey: any AgentAdapter] = [:]

  /// Serialize concurrent imports of the same native session across the runtime read. Only the
  /// first request can choose the folder and title. A second client learns the committed owner's id.
  public func threadImport(
    _ params: ThreadImport.Params, operationId: String? = nil, accountId: String? = nil
  ) async throws -> ThreadImport.Result {
    connectionUses[params.connectionId, default: 0] += 1
    defer { endUse(params.connectionId) }
    let session = params.nativeSessionId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard session.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil else {
      throw WorkspaceError(.protocolInvalid, "Supply a valid native session id.")
    }
    let key = ImportKey(connectionId: params.connectionId, session: session)
    _ = try reviewedConnection(params, accountId: accountId)
    let mismatch = WorkspaceError(.protocolInvalid, "This operation was used for a different import.")
    if let operationId {
      if let replay = adopted[operationId] {
        guard replay.params == params else { throw mismatch }
        return try currentImport(key, id: replay.id)
      }
      if let pending = imports.values.first(where: { $0.operationId == operationId }),
        pending.params != params
      {
        throw mismatch
      }
    }
    if let pending = imports[key] {
      let owner = try await pending.task.value
      _ = try reviewedConnection(params, accountId: accountId)
      let result = try currentImport(key, id: owner.id)
      if let operationId, operationId == pending.operationId { return result }
      throw WorkspaceDatabase.alreadyImported(result.thread)
    }
    let task = Task { try await importSession(params, session: session, accountId: accountId) }
    imports[key] = PendingImport(operationId: operationId, params: params, task: task)
    defer { imports.removeValue(forKey: key) }
    let thread = try await task.value
    // The commit already succeeded even if a profile edit during publication invalidates the reply.
    if let operationId, !closing {
      adopted[operationId] = (params, thread.id)
      adoptionOrder.append(operationId)
      if adoptionOrder.count > 500 { adopted.removeValue(forKey: adoptionOrder.removeFirst()) }
    }
    _ = try reviewedConnection(params, accountId: accountId)
    return ThreadImport.Result(thread: thread)
  }

  private func currentImport(_ key: ImportKey, id: String) throws -> ThreadImport.Result {
    guard let owner = try db.thread(connectionId: key.connectionId, nativeThreadId: key.session),
      owner.id == id
    else {
      throw WorkspaceError(.notFound, "The imported thread is no longer available.")
    }
    guard owner.userDeletedAt == nil else { throw WorkspaceDatabase.alreadyImported(owner) }
    return .init(thread: owner)
  }

  private func reviewedConnection(_ params: ThreadImport.Params, accountId: String?) throws -> Connection {
    let connection = try importConnection(id: params.connectionId)
    switch (params.expectedAccountId, params.expectedProfileRevision, params.expectedNativeScope) {
    case (nil, nil, nil): break
    case (let user?, let revision?, let scope?):
      guard user == accountId, !user.isEmpty, revision == connection.profileRevision,
        connection.enabled, !scope.isEmpty, scope == connection.nativeScope
      else {
        throw WorkspaceError(
          .identityChanged, "The reviewed account or connection changed. Review the session again.")
      }
    default:
      throw WorkspaceError(.protocolInvalid, "Supply all three reviewed import fields together.")
    }
    return connection
  }

  func importConnection(id: String) throws -> Connection {
    guard !closing else { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
    guard let connection = try db.connection(id: id) else {
      throw WorkspaceError(.notFound, "The connection does not exist.")
    }
    guard !connection.isProtocolReadOnly, connection.kind == .codex || connection.kind == .claude else {
      throw WorkspaceError(.unsupportedCapability, "This connection cannot import sessions.")
    }
    return connection
  }

  func importScope(_ connection: Connection) throws -> String {
    guard connection.enabled, let scope = connection.nativeScope,
      !scope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw WorkspaceError(.authRequired, "Check the connection and sign in before importing.")
    }
    return scope
  }

  private func importSession(
    _ params: ThreadImport.Params, session: String, accountId: String?
  ) async throws -> ConversationThread {
    let connection = try reviewedConnection(params, accountId: accountId)
    if let existing = try db.thread(connectionId: connection.id, nativeThreadId: session) {
      throw WorkspaceDatabase.alreadyImported(existing)
    }
    let scope = try importScope(connection)
    let directory = (params.workingDirectory as NSString).expandingTildeInPath
    guard directory.hasPrefix("/"), !directory.utf8.contains(0), Self.isDirectory(directory) else {
      throw WorkspaceError(
        .protocolInvalid, "Supply an existing absolute working directory.",
        details: ["workingDirectory": .string(params.workingDirectory)])
    }
    let canonical = Self.canonicalDirectory(directory)
    // A reviewed path was canonical at discovery. Never follow a replacement
    // symlink into an unreviewed environment. Legacy CLI callers may supply aliases.
    if params.expectedAccountId != nil, !params.workingDirectory.utf8.elementsEqual(canonical.utf8) {
      throw WorkspaceError(
        .protocolInvalid, "The reviewed folder changed. Refresh and review the session again.",
        details: ["reason": "native_project_mismatch"])
    }
    let ref = NativeSessionRef(nativeSessionId: session, nativeScope: scope, importDirectory: canonical)
    // Resume can acquire a native writer lock. An isolated adapter releases it on every
    // outcome and keeps pre-adoption notifications out of the connection's event stream.
    let key = ImportKey(connectionId: connection.id, session: session)
    let reader = try context.adapterFactory(
      connection, context.environment, context.clientVersion, context.secretStore)
    importReaders[key] = reader
    defer { importReaders.removeValue(forKey: key) }
    let snapshot: SessionSnapshot
    do {
      snapshot = try await reader.loadSession(ref)
      try Self.validateHistory(snapshot, for: ref)
    } catch {
      await reader.dispose()
      throw error
    }
    await reader.dispose()
    guard !closing else { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
    let title =
      [params.title, snapshot.title].compactMap {
        $0?.trimmingCharacters(in: .whitespacesAndNewlines)
      }.first { !$0.isEmpty } ?? (directory as NSString).lastPathComponent
    let thread = try await context.environments.importThread(
      ConversationThread(
        id: UUID().uuidString.lowercased(), connectionId: connection.id, nativeThreadId: session,
        nativeScope: scope, title: title, context: directory),
      connection: connection, directory: canonical, items: snapshot.items)
    await publishVisibleEvent(try AdapterEvent.threadUpdated(thread))
    return thread
  }

  /// Merge treats absent snapshot items as removed. An incomplete read must never reach it.
  private static func validateHistory(_ snapshot: SessionSnapshot, for ref: NativeSessionRef) throws {
    guard snapshot.ref.nativeSessionId == ref.nativeSessionId, snapshot.ref.nativeScope == ref.nativeScope
    else {
      throw WorkspaceError(.identityChanged, "The runtime returned a different session or account.")
    }
    guard !snapshot.truncated else {
      throw WorkspaceError(
        .protocolInvalid, "The runtime supplied incomplete history. Retry the history read.",
        details: ["reason": "incomplete_history"])
    }
    guard ref.importDirectory != nil else { return }
    guard snapshot.activeTurn == nil, snapshot.pendingRequests.isEmpty else {
      throw WorkspaceError(
        .protocolInvalid, "Finish the active turn or approval in the original session first.",
        details: ["reason": "native_session_busy"])
    }
    guard !snapshot.items.isEmpty else {
      throw WorkspaceError(
        .protocolInvalid, "The session has no readable history.",
        details: ["reason": "empty_history"])
    }
  }

  func sessionRef(for thread: ConversationThread) throws -> NativeSessionRef {
    let directory = try db.importDirectory(threadId: thread.id)
    if let directory, thread.context.map(Self.canonicalDirectory) != directory {
      throw WorkspaceError(.protocolInvalid, "The imported thread's folder has changed.")
    }
    return NativeSessionRef(
      nativeSessionId: thread.nativeThreadId, nativeScope: thread.nativeScope,
      importDirectory: directory)
  }

  // MARK: - App folders

  /// The canonical path of the folder the app makes for a thread started with no folder: made (mode 0700,
  /// under `PlatformPaths.threadFoldersDir`) and recorded on the first call, the same path on every later
  /// call, and made again at that path if it was removed since.
  func appFolder(forThread threadId: String) throws -> String {
    try makeAppFolder(forThread: threadId).path
  }

  /// `appFolder(forThread:)`, saying whether this call made the folder and its record, so that only the
  /// call that made them takes them back (`discardAppFolder`).
  private func makeAppFolder(forThread threadId: String) throws -> (path: String, created: Bool) {
    if let recorded = try db.appFolder(threadId: threadId) {
      if !Self.isDirectory(recorded.path) { try PrivateFiles.ensurePrivateDirectory(recorded.path) }
      return (recorded.path, false)
    }
    let root = context.environments.threadFoldersDir
    try PrivateFiles.ensurePrivateDirectory(root)
    let date = Date().formatted(Self.folderDate)
    var path = (root as NSString).appendingPathComponent("\(date)-\(threadId.prefix(8))")
    if FileManager.default.fileExists(atPath: path) {
      path = (root as NSString).appendingPathComponent("\(date)-\(threadId)")
    }
    // Never adopt a folder that is already there: someone else's files could be in it.
    do {
      try FileManager.default.createDirectory(
        atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    } catch {
      throw WorkspaceError(
        .internalError, "Could not make a folder for the thread at \(path).",
        details: ["folder": .string(path)])
    }
    let canonical = Self.canonicalDirectory(path)
    do {
      try db.insertAppFolder(AppFolder(path: canonical, threadId: threadId, createdAt: Timestamp.now()))
    } catch {
      Self.removeIfEmpty(path)
      throw error
    }
    return (canonical, true)
  }

  /// Take back a folder this service made moments ago for a create that then failed, only while it is still
  /// empty, and then its record. A folder something wrote into stays, and so does its record, so it is still
  /// known as one the app made.
  private func discardAppFolder(_ path: String) {
    guard Self.removeIfEmpty(path) else { return }
    do { try db.deleteAppFolder(path: path) } catch {
      logger.error("could not forget an app folder: \(String(describing: error), privacy: .public)")
    }
  }

  /// A folder's date: the UTC day it was made, `yyyy-MM-dd`.
  private static let folderDate = Date.ISO8601FormatStyle(timeZone: TimeZone(identifier: "UTC")!).year()
    .month().day()

  /// Remove a folder only while it is empty, saying whether it is gone: `rmdir(2)` refuses a folder with
  /// anything in it, so nothing here deletes a file, however late it was written.
  @discardableResult
  private static func removeIfEmpty(_ path: String) -> Bool {
    rmdir(path) == 0 || errno == ENOENT
  }

  static func isDirectory(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
  }

  /// Mark a thread read up to `turnId`, or unread again with nil. The storage guard ignores a turn that
  /// is not a terminal turn of this thread or is older than the marker; viewers hear about a change only.
  public func threadMarkRead(_ params: ThreadMarkRead.Params) async throws -> ThreadMarkRead.Result {
    guard let before = try db.thread(id: params.threadId),
      let after = try db.markRead(threadId: params.threadId, turnId: params.turnId)
    else { throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.") }
    if before.readTurnId != after.readTurnId {
      await publishVisibleEvent(try AdapterEvent.threadUpdated(after))
    }
    return ThreadMarkRead.Result(thread: after)
  }

  /// A plain read is cheap and offline-safe: it reconciles an unresolved turn and, when the cache
  /// is empty after import or a local turn, loads native history once.
  public func threadRead(_ params: ThreadRead.Params) async throws -> ThreadRead.Result {
    guard var thread = try db.thread(id: params.threadId), thread.userDeletedAt == nil else {
      throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.")
    }
    let connection = try db.connection(id: thread.connectionId)
    if connection?.enabled == false || connection?.isProtocolReadOnly == true {
      return try readResult(thread)
    }
    if connection?.kind == .agentProtocol {
      if context.protocolTransport != nil, !params.peek, protocolConversations[Data(thread.id.utf8)] == nil {
        try? await reconcileProtocolConversation(thread)
      }
      return try readResult(thread)
    }
    if let reconciling = try db.activeTurn(threadId: thread.id), reconciling.status == .reconciling {
      await reconcile(reconciling, thread: thread)
    }
    if try !db.hasDisplayItems(threadId: thread.id),
      try db.importDirectory(threadId: thread.id) != nil || !db.turns(threadId: thread.id).isEmpty
    {
      thread = (try? await loadHistory(thread)) ?? thread
    }
    return try readResult(thread)
  }

  /// A thread's pending requests, oldest first, and with `details` its latest turn, that turn's steps
  /// while it works and the last reply's excerpt. A plain read: it reconciles nothing, loads no history
  /// and marks nothing read.
  public func threadBrief(_ params: ThreadBrief.Params) throws -> ThreadBrief.Result {
    guard let thread = try db.thread(id: params.threadId), thread.userDeletedAt == nil else {
      throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.")
    }
    var brief = ThreadBrief.Result(
      threadId: thread.id, requests: try db.pendingRuntimeRequests(threadId: thread.id))
    guard params.details == true else { return brief }
    let turn = try db.latestTurn(threadId: thread.id)
    brief.turn = turn
    brief.steps = []
    if let turn, BriefRules.isWorking(turn) {
      brief.steps = BriefRules.stepsInProgress(try db.displayItems(turnId: turn.id))
    }
    brief.excerpt = try db.latestReplyText(threadId: thread.id).flatMap(PreviewText.replyExcerpt)
    return brief
  }

  /// Deliberate reconciliation (spec 10.1.4, 10.3): identity check, unresolved turn, native history
  /// merged without duplicates (D-031), continuity recorded. Nothing is re-sent.
  public func threadReconcile(_ params: ThreadReconcile.Params) async throws -> ThreadRead.Result {
    guard var thread = try db.thread(id: params.threadId), thread.userDeletedAt == nil else {
      throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.")
    }
    guard let connection = try db.connection(id: thread.connectionId) else {
      throw WorkspaceError(.notFound, "Connection \(thread.connectionId) does not exist.")
    }
    if !connection.enabled || connection.isProtocolReadOnly { return try readResult(thread) }
    if connection.kind == .agentProtocol, context.protocolTransport != nil {
      try await reconcileProtocolConversation(thread)
      return try readResult(try db.thread(id: thread.id) ?? thread)
    }
    if Self.identityChanged(thread: thread, connection: connection) {
      thread = await setContinuity(thread, .identityChanged)
      return try readResult(thread)
    }
    if let active = try db.activeTurn(threadId: thread.id), active.status != .submitting {
      await reconcile(active, thread: thread)
    }
    thread = try await loadHistory(thread, surfaceRecovery: true)
    return try readResult(thread)
  }

  /// How long an ended task stays: the task service's retention, so a read lists what a prune keeps.
  private var taskRetention: TimeInterval {
    (context.backgroundTasks?.timing ?? BackgroundTaskService.Timing()).retention
  }

  private func readResult(_ thread: ConversationThread) throws -> ThreadRead.Result {
    // Before the rows are read: a row is written before its event is published.
    let position = context.eventLog.position
    return ThreadRead.Result(
      thread: try db.thread(id: thread.id) ?? thread, turns: try db.turns(threadId: thread.id),
      items: try db.displayItems(threadId: thread.id),
      requests: try db.pendingRuntimeRequests(threadId: thread.id),
      backgroundTasks: try db.backgroundTasks(
        threadId: thread.id, endedSince: Timestamp.string(from: Date().addingTimeInterval(-taskRetention))),
      position: position)
  }

  /// A thread created under one native identity never continues under another (spec 5.1).
  static func identityChanged(thread: ConversationThread, connection: Connection) -> Bool {
    thread.identityChanged(on: connection)
  }

  /// Record a continuity change and tell viewers; a no-op when nothing changed.
  @discardableResult
  private func setContinuity(
    _ thread: ConversationThread, _ state: ThreadContinuity
  ) async -> ConversationThread {
    guard let current = try? db.thread(id: thread.id) else { return thread }
    guard current.continuity != state,
      let updated = try? db.updateThread(id: thread.id, { $0.continuity = state })
    else { return current }
    if let event = try? AdapterEvent.threadUpdated(updated) { await publishVisibleEvent(event) }
    return updated
  }

  /// Load native history through `loadSession` and merge it into the cache. A missing native
  /// session marks an imported thread missing even before its first local turn. A fresh thread has nothing to
  /// resume yet. Transport failures leave the cache and the continuity as they were.
  private func loadHistory(
    _ thread: ConversationThread, surfaceRecovery: Bool = false
  ) async throws
    -> ConversationThread
  {
    guard let (_, connection, adapter) = try? threadContext(id: thread.id) else { return thread }
    if await managedServerOutage(connection) != nil { return thread }
    if Self.identityChanged(thread: thread, connection: connection) {
      return await setContinuity(thread, .identityChanged)
    }
    let ref = try sessionRef(for: thread)
    do {
      let snapshot = try await adapter.loadSession(ref)
      try Self.validateHistory(snapshot, for: ref)
      let merge = try db.mergeSnapshotItems(
        threadId: thread.id, items: snapshot.items,
        preservingImportedRows: ref.importDirectory != nil)
      if merge.inserted + merge.updated + merge.removed > 0 {
        await publishVisibleEvent(
          AdapterEvent(
            kind: .reconciliationSnapshot, connectionId: connection.id, threadId: thread.id,
            nativeIds: ["threadId": thread.nativeThreadId],
            payload: [
              "inserted": .number(Double(merge.inserted)), "updated": .number(Double(merge.updated)),
              "removed": .number(Double(merge.removed)), "truncated": .bool(snapshot.truncated),
            ]))
      }
      return await setContinuity(thread, .available)
    } catch {
      let failure = WorkspaceError.from(error)
      if failure.code == .protocolInvalid,
        failure.details?["reason"]?.stringValue == "native_session_archived"
      {
        // Older adapters marked every resume rejection as missing. The runtime has now confirmed
        // that this session exists, and an explicit check must show its real recovery instruction.
        let restored = await setContinuity(thread, .available)
        if surfaceRecovery { throw failure }
        return restored
      }
      if failure.code == .identityChanged { return await setContinuity(thread, .identityChanged) }
      if failure.code == .nativeSessionMissing,
        ref.importDirectory != nil || !((try? db.turns(threadId: thread.id)) ?? []).isEmpty
      {
        return await setContinuity(thread, .missing)
      }
      if surfaceRecovery { throw failure }
      logger.info(
        "history load for \(thread.id, privacy: .public) skipped: \(failure.code.rawValue, privacy: .public)")
      return thread
    }
  }

  /// Ask the runtime what became of a turn whose outcome is unknown. Never assumes success.
  private func reconcile(_ turn: Turn, thread: ConversationThread) async {
    if context.protocolTransport != nil,
      (try? db.connection(id: thread.connectionId))?.kind == .agentProtocol
    {
      try? await reconcileProtocolConversation(thread)
      return
    }
    guard let (_, connection, adapter) = try? threadContext(id: thread.id) else { return }
    // A stopped managed server cannot answer; the turn stays reconciling until it is back.
    if await managedServerOutage(connection) != nil { return }
    if Self.identityChanged(thread: thread, connection: connection) {
      await setContinuity(thread, .identityChanged)
      return
    }
    let result: ReconcileResult
    do {
      let ref = try sessionRef(for: thread)
      result = try await adapter.reconcile(ref, turn: turn.nativeTurnId.map(ActiveTurnRef.init))
    } catch {
      let code = WorkspaceError.from(error).code
      if code == .nativeSessionMissing { await setContinuity(thread, .missing) }
      if code == .identityChanged { await setContinuity(thread, .identityChanged) }
      return
    }
    if case .parked? = result.activeTurnOutcome {
      // The runtime is waiting on a durable prompt the adapter re-opened; the turn is answerable again.
      if let updated = try? db.updateTurn(id: turn.id, { $0.status = .waitingForUser }) {
        await publishTurn(.turnStateChanged, updated, thread: thread, payload: ["source": "reconcile"])
      }
      return
    }
    guard case .known(let outcome)? = result.activeTurnOutcome else { return }
    if let updated = try? db.updateTurn(
      id: turn.id,
      {
        $0.status = .terminal
        $0.outcome = outcome
      })
    {
      await publishTurn(
        .turnFinished, updated, thread: thread,
        payload: ["outcome": .string(outcome.rawValue), "source": "reconcile"])
    }
  }

  public func threadUpdate(_ params: ThreadUpdate.Params) async throws -> ThreadCreate.Result {
    guard let existing = try db.thread(id: params.threadId), existing.userDeletedAt == nil else {
      throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.")
    }
    if params.model != nil || params.permission != nil {
      guard let kind = try db.connection(id: existing.connectionId)?.kind else {
        throw WorkspaceError(.notFound, "Connection \(existing.connectionId) does not exist.")
      }
      try Self.validateRuntimeChoice(model: params.model, permission: params.permission, kind: kind)
    }
    // Stored timestamps compare bytewise (here, in the activity query and at the hub), so a seen time
    // is stored only in the shape `Timestamp.now()` writes: milliseconds and `Z`.
    let seen = try params.tasksSeenAt.map { raw in
      guard let stored = Timestamp.normalized(raw) else {
        throw WorkspaceError(
          .protocolInvalid, "tasksSeenAt is not an ISO 8601 time.", details: ["reason": "invalid_timestamp"])
      }
      return stored
    }
    guard
      let thread = try db.updateThread(
        id: params.threadId,
        {
          if let title = params.title { $0.title = title }
          if let pinned = params.pinned { $0.pinned = pinned }
          if let archived = params.archived { $0.archived = archived }
          if let model = params.model { $0.model = model }
          if let permission = params.permission { $0.permission = permission }
          // When the owner last looked never moves back; an earlier value that does not parse is replaced.
          if let seen, $0.tasksSeenAt.flatMap(Timestamp.normalized).map({ $0 < seen }) ?? true {
            $0.tasksSeenAt = seen
          }
        })
    else { throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.") }
    await publishVisibleEvent(try AdapterEvent.threadUpdated(thread))
    return ThreadCreate.Result(thread: thread)
  }

  /// A model or permission chosen for a thread of `kind`: none on B4 (`not_supported_for_b4`), and a
  /// permission must be one of the runtime's (`unknown_permission`). Any model id is taken; the runtime
  /// judges it.
  static func validateRuntimeChoice(model: String?, permission: String?, kind: ConnectionKind) throws {
    guard model != nil || permission != nil else { return }
    if kind == .b4 {
      throw WorkspaceError(
        .protocolInvalid, "A B4 thread has no model or permission to set.",
        details: ["reason": "not_supported_for_b4"])
    }
    if let permission, !RuntimeOptions.permissions(for: kind).contains(where: { $0.id == permission }) {
      throw WorkspaceError(
        .protocolInvalid, "\(permission) is not a permission option of this thread's runtime.",
        details: ["reason": "unknown_permission", "permission": .string(permission)])
    }
  }

  // MARK: - thread.start

  /// Create the thread (or reuse the one this id already names) and send its first turn, so a retry
  /// lands on the same thread and the same turn. The relay calls it `fromAnotherDevice`, the Mac's own
  /// app not.
  ///
  /// Refuses with `protocol_invalid` anything the Mac would not start itself: a text it cannot store
  /// (`invalid_text`), a thread id that is not a lowercase UUID (`invalid_thread_id`), an unknown
  /// environment, an unknown connection, a Codex or Claude start with an environment and no folder or
  /// one outside the environment's folders, a Codex or Claude start from another device with a folder and
  /// no environment, a B4 start with a folder, a remote B4 connection from another device, a local B4
  /// connection from another device with no environment or one that does not serve the given environment,
  /// a connection not ready for a conversation, a model or permission the runtime does not take
  /// (`validateRuntimeChoice`), or a thread id already used with another connection or folder. What
  /// `turnSend` refuses before inserting a turn (`assertCanStart`) is refused before the thread is made.
  /// A Codex or Claude thread with a folder and no environment given joins its folder's environment (made
  /// when none owns it) as it is inserted (D-048); one with neither, from any device, works in a folder the
  /// app makes for it (`appFolder(forThread:)`) and has no environment.
  public func threadStart(
    _ params: ThreadStart.Params, operationId: String, fromAnotherDevice: Bool
  ) async throws -> ThreadStart.Result {
    connectionUses[params.connectionId, default: 0] += 1
    defer { endUse(params.connectionId) }
    try Self.requireStorableText(params.text)
    // The caller mints the id; the thread row keeps it, so only the form this Mac mints is taken.
    guard Self.isLowercaseUUID(params.threadId) else {
      throw Self.refusal("The new thread's id is not valid.", reason: "invalid_thread_id")
    }
    if context.protocolTransport != nil, let connection = try db.connection(id: params.connectionId),
      connection.kind == .agentProtocol
    {
      guard !fromAnotherDevice || context.allowsProtocolRelay else { throw Self.protocolUnavailableError }
      return try await startProtocolConversation(params, connection: connection, operationId: operationId)
    }
    // A retry of a start that already made its turn gets that answer, whatever changed since (the
    // connection may have gone offline): refusing it now would tell the caller the send never happened.
    if let turn = try db.turn(operationId: operationId) {
      guard turn.threadId == params.threadId, let thread = try db.thread(id: turn.threadId) else {
        throw Self.refusal(
          "This command already started a turn on another thread.", reason: "operation_reused")
      }
      return ThreadStart.Result(thread: thread, turn: turn)
    }
    guard !params.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw WorkspaceError(.protocolInvalid, "Turn text must not be empty.")
    }
    let environment: WorkEnvironment?
    if let environmentId = params.environmentId {
      guard let found = try db.environment(id: environmentId) else {
        throw Self.refusal("This environment is not on this Mac.", reason: "environment_missing")
      }
      environment = found
    } else {
      environment = nil
    }
    let environmentMissing = Self.refusal(
      "A new thread from another device needs an environment.", reason: "environment_missing")
    guard let connection = try db.connection(id: params.connectionId) else {
      throw Self.refusal("This connection is not on this Mac.", reason: "connection_missing")
    }
    // Refuse unavailable runtimes before D203 folder/environment routing can admit a start.
    if connection.isProtocolReadOnly { throw Self.legacyProtocolReadOnlyError }
    if connection.kind == .agentProtocol { throw Self.protocolUnavailableError }
    let environmentFolders = Set(environment?.folders.map(\.path) ?? [])
    let requested = params.folder.flatMap { $0.isEmpty ? nil : $0 }
    let folder: String?
    switch connection.kind {
    case .codex, .claude:
      guard let requested else {
        // No folder and no environment: `threadCreate` makes the thread a folder of its own.
        if environment == nil {
          folder = nil
          break
        }
        throw Self.refusal(
          "A \(connection.kind.rawValue) thread needs one of the environment's folders.",
          reason: "folder_missing"
        )
      }
      if environment == nil, fromAnotherDevice { throw environmentMissing }
      let canonical = Self.canonicalDirectory(requested)
      guard environment == nil || environmentFolders.contains(canonical) else {
        throw Self.refusal(
          "That folder is not one of this environment's folders.", reason: "folder_outside_environment")
      }
      folder = canonical
    case .b4: throw Self.legacyProtocolReadOnlyError
    case .agentProtocol:
      throw Self.protocolUnavailableError
    }
    guard connection.enabled, connection.status == .ready else {
      throw Self.refusal(
        "Connection \(connection.label) is not ready for a conversation.", reason: "connection_not_ready")
    }
    try Self.validateRuntimeChoice(model: params.model, permission: params.permission, kind: connection.kind)
    // What `turnSend` would refuse before inserting the turn is refused before the thread is made, so a
    // refused start (and each retry) leaves no empty thread behind.
    try await assertCanStart(connection: connection.id)
    let thread: ConversationThread
    if let existing = try db.thread(id: params.threadId) {
      let sameFolder = folder == nil || existing.context.map(Self.canonicalDirectory) == folder
      guard existing.connectionId == connection.id, sameFolder else {
        throw Self.refusal(
          "Thread \(params.threadId) already exists with another connection or folder.",
          reason: "thread_mismatch")
      }
      thread = existing
    } else {
      thread = try await threadCreate(
        ThreadCreate.Params(
          connectionId: connection.id, workingDirectory: folder,
          title: ThreadTitle.fromFirstMessage(params.text), threadId: params.threadId),
        model: params.model, permission: params.permission
      ).thread
    }
    let turn = try await turnSend(
      TurnSend.Params(threadId: thread.id, text: params.text), operationId: operationId
    ).turn
    return ThreadStart.Result(thread: try db.thread(id: thread.id) ?? thread, turn: turn)
  }

  static func isLowercaseUUID(_ text: String) -> Bool {
    text.count == 36 && UUID(uuidString: text) != nil && text == text.lowercased()
  }

  /// A NUL cannot be stored, and the store refuses it only after the turn row exists, which would leave
  /// that turn `submitting` (see the Task 8 report); a text with one is refused before anything.
  static func requireStorableText(_ text: String) throws {
    guard !text.unicodeScalars.contains("\0") else {
      throw WorkspaceError(
        .protocolInvalid, "The message contains a character that cannot be sent.",
        details: ["reason": "invalid_text"])
    }
  }

  private static func refusal(
    _ message: String, reason: String, details: [String: JSONValue] = [:]
  ) -> WorkspaceError {
    WorkspaceError(
      .protocolInvalid, message, details: .object(details.merging(["reason": .string(reason)]) { $1 }))
  }

  // MARK: - Turns

  public func turnSend(
    _ params: TurnSend.Params, operationId: String, fromAnotherDevice: Bool = false
  ) async throws -> TurnSend.Result {
    if fromAnotherDevice, !context.allowsProtocolRelay, try protocolConversationThread(params.threadId) != nil
    {
      throw Self.protocolUnavailableError
    }
    // Any message from the owner answers the thread's open async questions (the owner's rule: only
    // the owner ends one, by Send, Dismiss, or any message). Only those open before the send: one Codex
    // asks while the message is on its way has not been seen. A replay of an earlier send ends none, and
    // nor does a send that throws.
    if try priorSend(threadId: params.threadId, operationId: operationId) != nil {
      return try await send(params, operationId: operationId)
    }
    let open = ((try? db.pendingRuntimeRequests(threadId: params.threadId)) ?? [])
      .filter { AsyncQuestions.isAsync($0.payload) }.map(\.id)
    let result = try await send(params, operationId: operationId)
    for id in open {
      // Answered or dismissed meanwhile: that answer stands, and the message was still sent.
      guard let request = try? db.runtimeRequest(id: id), request.state == .pending else { continue }
      _ = try? await resolveAsyncQuestion(request, source: "message")
    }
    return result
  }

  private func send(_ params: TurnSend.Params, operationId: String) async throws -> TurnSend.Result {
    let text = params.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw WorkspaceError(.protocolInvalid, "Turn text must not be empty.") }
    if let thread = try protocolConversationThread(params.threadId) {
      connectionUses[thread.connectionId, default: 0] += 1
      defer { endUse(thread.connectionId) }
      return try await sendProtocolMessage(thread, text: text, operationId: operationId)
    }
    if let existing = try priorSend(threadId: params.threadId, operationId: operationId) { return existing }
    let (thread, connection, adapter) = try threadContext(id: params.threadId)
    connectionUses[connection.id, default: 0] += 1
    defer { endUse(connection.id) }
    // A Codex or Claude thread's folder deleted or unmounted since: its runtime has nowhere to work. The
    // cached transcript still reads; the remedy is a new thread.
    if connection.kind != .b4, let path = thread.context, !path.isEmpty,
      !Self.isDirectory((path as NSString).expandingTildeInPath)
    {
      throw Self.refusal(
        "This thread's folder is gone (\(path)). Start a new thread to continue.", reason: "folder_gone",
        details: ["folder": .string(path)])
    }
    if let outage = await managedServerOutage(connection) { throw outage }
    try await assertContinuable(thread, connection: connection)
    let ref = try sessionRef(for: thread)
    // A send during a running turn joins it, when the runtime can take it there.
    if adapter.canSteer, let active = try db.activeTurn(threadId: thread.id),
      active.status == .running || active.status == .waitingForUser, let nativeTurnId = active.nativeTurnId
    {
      return try await steer(
        text, operationId: operationId, into: active, nativeTurnId: nativeTurnId, thread: thread,
        adapter: adapter, ref: ref)
    }
    try assertNoActiveTurn(thread)
    let input = TurnInput(
      operationId: operationId, text: text, workingDirectory: thread.context, model: thread.model,
      permission: thread.permission, additionalDirectories: try additionalDirectories(for: thread),
      allowRestart: params.allowRestart ?? false)
    // The adapter may refuse before anything is written: a refusal leaves no turn and no message.
    try await namingRunningTasks(threadId: thread.id) { try await adapter.admitSend(ref, input: input) }
    // The adapter was awaited: another send of this thread, or a retry of this one, may have made its
    // turn meanwhile. Nothing suspends between these checks and the insert below.
    if let existing = try priorSend(threadId: thread.id, operationId: operationId) { return existing }
    try assertNoActiveTurn(thread)
    var turn = try db.insertTurn(
      Turn(id: UUID().uuidString.lowercased(), threadId: thread.id, operationId: operationId))
    // What it is sent with is kept with it: the thread's choices can change while the turn runs, and apply
    // from the next one. A B4 agent has neither.
    let message: [String: JSONValue] = ["text": .string(text)]
    let userItem = try db.upsertDisplayItem(
      threadId: thread.id, turnId: turn.id, nativeItemId: nil, role: .user, type: "userMessage",
      payload: connection.kind == .codex || connection.kind == .claude
        ? SentWith(model: input.model, permission: input.permission).recorded(in: message) : .object(message),
      provenance: .live)
    // Cleared, not deleted: the empty text syncs as an ordinary last-writer-wins update.
    try? db.clearDraft(threadId: thread.id)
    await publishVisibleEvent(
      AdapterEvent(
        kind: .messageCompleted, connectionId: connection.id, threadId: thread.id, turnId: turn.id,
        payload: ["displayItem": try JSONValue(encoding: userItem), "role": "user"]))
    await publishTurn(.turnStateChanged, turn, thread: thread)
    do {
      // The process may have changed since `admitSend`: that refusal names the tasks too (it then lands
      // in the failed turn's `cause`).
      let receipt = try await namingRunningTasks(threadId: thread.id) {
        try await adapter.sendTurn(ref, input: input)
      }
      turn =
        try db.updateTurn(id: turn.id) {
          if $0.nativeTurnId == nil { $0.nativeTurnId = receipt.nativeTurnId }
          if $0.status == .submitting {
            $0.status = .running
            $0.submission = receipt.acknowledged ? .acknowledged : .unknown
          }
        } ?? turn
      await publishTurn(.turnStateChanged, turn, thread: thread)
      return TurnSend.Result(turn: turn)
    } catch {
      var failure = WorkspaceError.from(error)
      failure.message = LogRedactor.redact(failure.message)
      let unknown = failure.code == .submissionUnknown
      if failure.code == .nativeSessionMissing { await setContinuity(thread, .missing) }
      if failure.code == .identityChanged { await setContinuity(thread, .identityChanged) }
      // The runtime's own notifications may already have acknowledged or finished the turn while the
      // request's response was lost (a late ack). State the events established wins over the error.
      if let current = try db.turn(id: turn.id), current.status != .submitting {
        return TurnSend.Result(turn: current)
      }
      turn =
        try db.updateTurn(id: turn.id) {
          guard $0.status == .submitting else { return }
          if unknown {
            $0.status = .reconciling
            $0.submission = .unknown
          } else {
            $0.status = .terminal
            $0.outcome = .failed
          }
        } ?? turn
      var payload: [String: JSONValue] = [
        "outcome": unknown ? .null : "failed", "errorCode": .string(failure.code.rawValue),
        "error": ["message": .string(failure.message)],
      ]
      // Only the caller sees the command error. Keep the typed refusal with the cached
      // message for other devices and later reads, never the diagnostic or a shell command.
      if connection.kind == .codex, failure.code == .protocolInvalid,
        failure.details?["reason"]?.stringValue == "native_session_archived",
        turn.outcome == .failed, turn.submission == .prepared
      {
        payload["sendFailure"] = "native_session_archived"
        // The turn is already terminal. A cache failure must not swallow its finish event
        // or replace the original refusal on the sending device.
        let updated = try? db.updateDisplayItem(id: userItem.id) {
          var fields = $0.payload.objectValue ?? [:]
          fields["sendFailure"] = "native_session_archived"
          $0.payload = .object(fields)
        }
        if let updated { await publishUserItem(updated, thread: thread) }
      }
      if turn.outcome == .failed {
        await keepFailure(TurnFailure(failure.code), turn: turn, thread: thread)
      }
      await publishTurn(
        unknown ? .turnStateChanged : .turnFinished, turn, thread: thread, payload: .object(payload))
      await noteTurnFailure(code: failure.code, message: failure.message, connection: connection)
      throw WorkspaceError(
        failure.code, failure.message,
        details: ["turnId": .string(turn.id), "cause": failure.details ?? .null])
    }
  }

  /// Runs `body`; a `restart_required` refusal it throws also names the thread's running background
  /// tasks (`details.backgroundTasks`, their titles in start order), since a restart ends them. Any other
  /// error passes unchanged. A title is a command line and may hold a path (the background tasks spec).
  private func namingRunningTasks<T>(threadId: String, _ body: () async throws -> T) async throws -> T {
    do {
      return try await body()
    } catch let error as WorkspaceError {
      guard Self.isRestartRefusal(error) else { throw error }
      let titles = ((try? db.openBackgroundTasks(threadId: threadId)) ?? []).map(\.title)
      throw Self.refusal(error, naming: titles)
    }
  }

  static func isRestartRefusal(_ error: WorkspaceError) -> Bool {
    error.details?["reason"]?.stringValue == "restart_required"
  }

  /// The refusal with `backgroundTasks` added beside its other details; a refusal that is not a restart's
  /// is returned as it is.
  static func refusal(_ error: WorkspaceError, naming titles: [String]) -> WorkspaceError {
    guard isRestartRefusal(error) else { return error }
    var named = error
    var details = error.details?.objectValue ?? [:]
    details["backgroundTasks"] = .array(titles.map { .string($0) })
    named.details = .object(details)
    return named
  }

  /// What an earlier send with this operationId made: its turn, or the user item it steered into a turn
  /// (with that item's turn now, which the runtime may have moved it to).
  private func priorSend(threadId: String, operationId: String) throws -> TurnSend.Result? {
    if let item = try db.userItem(threadId: threadId, operationId: operationId), let turnId = item.turnId,
      let turn = try db.turn(id: turnId)
    {
      // A steer the runtime refused stays refused: a retry must not read as taken.
      if item.payload["notSent"]?.boolValue == true { throw Self.steerNotSent(itemId: item.id) }
      return TurnSend.Result(turn: turn, itemId: item.id)
    }
    return try db.turn(operationId: operationId).map { TurnSend.Result(turn: $0) }
  }

  /// A retry of a steer the runtime refused. Like the first refusal it names the item and no turn.
  private static func steerNotSent(itemId: String) -> WorkspaceError {
    WorkspaceError(
      .protocolInvalid, "This message was not sent.",
      details: ["reason": "not_sent", "itemId": .string(itemId)])
  }

  /// The payload with `notSent` removed: the runtime took the message after all.
  private static func sent(_ payload: JSONValue) -> JSONValue {
    guard var fields = payload.objectValue, fields["notSent"] != nil else { return payload }
    fields["notSent"] = nil
    return .object(fields)
  }

  /// Store a send during `active` as a user item of that turn and hand it to the adapter. No turn row is
  /// made here: if the runtime takes it as a turn of its own, the event stream makes that row (an
  /// acknowledgement naming the item). A refusal keeps the item, marked not sent, and is rethrown so
  /// the sender keeps its draft (D-190).
  private func steer(
    _ text: String, operationId: String, into active: Turn, nativeTurnId: String, thread: ConversationThread,
    adapter: any AgentAdapter, ref: NativeSessionRef
  ) async throws -> TurnSend.Result {
    // Nothing suspends between this check and the insert below.
    if let existing = try priorSend(threadId: thread.id, operationId: operationId) { return existing }
    let stored = try db.upsertDisplayItem(
      threadId: thread.id, turnId: active.id, nativeItemId: nil, role: .user, type: "userMessage",
      payload: ["text": .string(text), "operationId": .string(operationId)], provenance: .live)
    try? db.clearDraft(threadId: thread.id)
    await publishUserItem(stored, thread: thread)
    do {
      try await adapter.steer(
        ref, turn: ActiveTurnRef(nativeTurnId: nativeTurnId), text: text, itemId: stored.id)
    } catch {
      var failure = WorkspaceError.from(error)
      failure.message = LogRedactor.redact(failure.message)
      if failure.code == .nativeSessionMissing { await setContinuity(thread, .missing) }
      if failure.code == .identityChanged { await setContinuity(thread, .identityChanged) }
      // The runtime's own events may already have taken the message while the request's answer was lost
      // (its echo linked the item, or a turn of its own moved it). State the events established wins
      // over the error, as for an ordinary send.
      if let current = try db.displayItem(id: stored.id),
        current.nativeItemId != nil || (current.turnId != nil && current.turnId != active.id)
      {
        let turn = try current.turnId.flatMap { try db.turn(id: $0) } ?? active
        return TurnSend.Result(turn: turn, itemId: current.id)
      }
      if let unsent = try db.updateDisplayItem(
        id: stored.id,
        {
          var payload = $0.payload.objectValue ?? [:]
          payload["notSent"] = true
          $0.payload = .object(payload)
        })
      {
        await publishUserItem(unsent, thread: thread)
      }
      // No `turnId`: the turn named would be the running one, not a turn this send made.
      throw WorkspaceError(
        failure.code, failure.message,
        details: ["itemId": .string(stored.id), "cause": failure.details ?? .null])
    }
    // The echo may already have moved the item to a turn of its own.
    let item = try db.displayItem(id: stored.id) ?? stored
    let turn = try item.turnId.flatMap { try db.turn(id: $0) } ?? active
    return TurnSend.Result(turn: turn, itemId: item.id)
  }

  private func publishUserItem(_ item: DisplayItem, thread: ConversationThread) async {
    do {
      await publishVisibleEvent(
        AdapterEvent(
          kind: .messageCompleted, connectionId: thread.connectionId, threadId: thread.id,
          turnId: item.turnId,
          payload: ["displayItem": try JSONValue(encoding: item), "role": "user"]))
    } catch {
      logger.error("user item publication failed: \(String(describing: error), privacy: .public)")
    }
  }

  private func assertNoActiveTurn(_ thread: ConversationThread) throws {
    if let active = try db.activeTurn(threadId: thread.id) {
      throw WorkspaceError(
        .protocolInvalid,
        "A turn is still \(active.status.rawValue) on this thread. Wait for it to finish or stop it first.",
        details: [
          "reason": "turn_active", "turnId": .string(active.id), "status": .string(active.status.rawValue),
        ])
    }
  }

  /// A completed turn shows the runtime's sign-in works: a connection a failure marked `required` is
  /// `authenticated` again (D-269). Published before the turn's own end, so a viewer never sees the
  /// turn done while its connection still asks for a sign-in.
  private func noteTurnCompleted(connection: Connection) async {
    guard connection.authStatus == .required,
      let updated = try? db.updateConnection(id: connection.id, { $0.authStatus = .authenticated })
    else { return }
    await publishVisibleEvent(
      AdapterEvent.connectionChanged(
        connectionId: updated.id, status: updated.status, authStatus: .authenticated, transport: .connected,
        message: "Signed in: a turn completed."))
  }

  /// Spec 12 and A15: a failed turn that reveals an auth, allowance, or compatibility problem updates
  /// the connection's state and the diagnostics so the user gets a specific next action. Nothing is
  /// retried and no billing mode changes.
  private func noteTurnFailure(code: ErrorCode, message: String, connection: Connection) async {
    let scope = "\(connection.kind.rawValue):\(connection.label)"
    switch code {
    case .authRequired:
      if let updated = try? db.updateConnection(id: connection.id, { $0.authStatus = .required }) {
        await publishVisibleEvent(
          AdapterEvent.connectionChanged(
            connectionId: updated.id, status: updated.status, authStatus: .required, transport: .connected,
            message: "Sign-in expired or was revoked: \(message)"))
      }
      await context.diagnostics.recordError(scope: scope, code: code.rawValue, message: message)
    case .incompatibleVersion:
      if let updated = try? db.updateConnection(id: connection.id, { $0.status = .incompatible }) {
        await publishVisibleEvent(
          AdapterEvent.connectionChanged(
            connectionId: updated.id, status: .incompatible, authStatus: updated.authStatus,
            transport: .connected, message: message))
      }
      await context.diagnostics.recordError(scope: scope, code: code.rawValue, message: message)
    case .allowanceExceeded, .authModeConflict, .nativeSessionMissing, .identityChanged, .endpointUnavailable,
      .submissionUnknown:
      await context.diagnostics.recordError(scope: scope, code: code.rawValue, message: message)
    default:
      break
    }
  }

  /// Refuse a turn on a thread whose native session cannot be continued (spec 3.3, 5.1). The cached
  /// transcript stays; the remedy is a new thread.
  private func assertContinuable(_ thread: ConversationThread, connection: Connection) async throws {
    if Self.identityChanged(thread: thread, connection: connection) {
      await setContinuity(thread, .identityChanged)
      throw WorkspaceError(
        .identityChanged,
        "This thread belongs to \(thread.nativeScope); the connection is now \(connection.nativeScope ?? "another identity"). Start a new thread to continue with the current account or server.",
        details: [
          "threadScope": .string(thread.nativeScope),
          "connectionScope": .string(connection.nativeScope ?? ""),
        ])
    }
    switch thread.continuity {
    case .available: return
    case .identityChanged:
      // A cached connection can still describe the former account. Verify a bound session
      // against the runtime before clearing the warning or creating a local turn.
      if try db.importDirectory(threadId: thread.id) != nil {
        let checked = try await loadHistory(thread, surfaceRecovery: true)
        guard checked.continuity != .missing else {
          throw WorkspaceError(.nativeSessionMissing, "The original session is missing.")
        }
        guard checked.continuity == .available else {
          throw WorkspaceError(.identityChanged, "Check the original account before continuing.")
        }
      } else {
        await setContinuity(thread, .available)
      }
    case .missing:
      throw WorkspaceError(
        .nativeSessionMissing,
        "The runtime no longer has this thread's native session. The cached transcript stays; start a new thread to continue.",
        details: ["reason": "missing", "threadId": .string(thread.id)])
    }
  }

  /// The refusals `turnSend` makes before inserting a turn that can be judged before the thread exists:
  /// the connection's adapter and a managed server that is not ready. A remote `thread.start` asks first,
  /// so a start that would be refused makes no thread. A thread's own active turn is `turnSend`'s to
  /// refuse.
  public func assertCanStart(connection connectionId: String) async throws {
    let (connection, _) = try connectionAndAdapter(id: connectionId)
    if let outage = await managedServerOutage(connection) { throw outage }
  }

  /// The environment's other folders, for the runtime to reach beside the thread's own: the canonical paths
  /// of its environment's folders, oldest first, without the thread's working directory or any folder no
  /// longer on disk. Empty for a thread with no environment or no directory (B4).
  func additionalDirectories(for thread: ConversationThread) throws -> [String] {
    guard let environmentId = thread.environmentId, let context = thread.context, !context.isEmpty,
      try db.connection(id: thread.connectionId)?.kind != .b4,
      let environment = try db.environment(id: environmentId)
    else { return [] }
    let own = Self.canonicalDirectory(context)
    return Self.existingDirectories(environment.folders.map(\.path).filter { $0 != own })
  }

  /// The paths that are directories on disk now: an environment folder deleted or unmounted since it was
  /// added is not handed to a runtime.
  static func existingDirectories(_ paths: [String]) -> [String] {
    paths.filter { path in
      var isDirectory: ObjCBool = false
      return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
  }

  /// Symlinks resolved, `..` collapsed, no trailing slash: the identity of a working directory.
  static func canonicalDirectory(_ path: String) -> String {
    let expanded = (path as NSString).expandingTildeInPath
    var resolved = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath().path
    while resolved.count > 1, resolved.hasSuffix("/") { resolved.removeLast() }
    return resolved
  }

  /// Deliberate recovery (spec 10.1.4): the user gives up on a turn whose outcome the runtime never
  /// established. The turn ends `failed`, a system note says why, and nothing is sent anywhere.
  public func turnAbandon(_ params: TurnAbandon.Params) async throws -> TurnSend.Result {
    guard let thread = try db.thread(id: params.threadId) else {
      throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.")
    }
    if try db.connection(id: thread.connectionId)?.isProtocolReadOnly == true {
      throw Self.legacyProtocolReadOnlyError
    }
    guard let active = try db.activeTurn(threadId: thread.id) else {
      throw WorkspaceError(.notFound, "No turn is active on this thread.")
    }
    guard active.status == .reconciling else {
      throw WorkspaceError(
        .protocolInvalid,
        "Turn \(active.id) is \(active.status.rawValue), not reconciling. Stop it instead; only an unknown outcome can be abandoned.",
        details: [
          "reason": "turn_active", "turnId": .string(active.id), "status": .string(active.status.rawValue),
        ])
    }
    for request in try db.pendingRuntimeRequests(threadId: thread.id, includeAsync: false) {
      _ = try db.transitionRuntimeRequest(id: request.id, to: .expired)
    }
    // The runtime never ended the turn; whatever streamed is of unknown standing and is not stored.
    streamed[thread.id] = nil
    liveOutput[thread.id] = nil
    let note = try db.upsertDisplayItem(
      threadId: thread.id, turnId: active.id, nativeItemId: nil, role: .system, type: "turnAbandoned",
      payload: [
        "text":
          "The runtime never reported how this turn ended, and you chose to abandon it. The agent may or may not have acted on the request; nothing was re-sent.",
        "submission": .string(active.submission.rawValue),
      ], provenance: .live)
    await publishVisibleEvent(
      AdapterEvent(
        kind: .messageCompleted, connectionId: thread.connectionId, threadId: thread.id, turnId: active.id,
        payload: ["displayItem": try JSONValue(encoding: note), "role": "system"]))
    let turn =
      try db.updateTurn(id: active.id) {
        $0.status = .terminal
        $0.outcome = .failed
      } ?? active
    await publishTurn(
      .turnFinished, turn, thread: thread, payload: ["outcome": "failed", "source": "abandoned"])
    if let touched = try db.updateThread(id: thread.id, { _ in }) {
      await publishVisibleEvent(try AdapterEvent.threadUpdated(touched))
    }
    return TurnSend.Result(turn: turn)
  }

  public func turnInterrupt(
    _ params: TurnInterrupt.Params, operationId: String? = nil, fromAnotherDevice: Bool = false
  ) async throws -> TurnSend.Result {
    if let thread = try protocolConversationThread(params.threadId) {
      // A delayed relay must never stop the turn after the one displayed on the phone.
      guard !fromAnotherDevice || (context.allowsProtocolRelay && params.expectedTurnId != nil)
      else { throw Self.protocolUnavailableError }
      return try await stopProtocolTurn(
        thread, expectedTurnId: params.expectedTurnId, operationId: operationId)
    }
    let (thread, _, adapter) = try threadContext(id: params.threadId)
    let active = try db.activeTurn(threadId: thread.id)
    let openWork = try db.turnsWithOpenWork(threadId: thread.id)
    guard active != nil || !openWork.isEmpty else {
      throw WorkspaceError(.notFound, "No turn is active on this thread.")
    }
    let ref = NativeSessionRef(nativeSessionId: thread.nativeThreadId, nativeScope: thread.nativeScope)
    var result: Turn?
    var failure: (any Error)?
    if let active {
      guard let nativeTurnId = active.nativeTurnId else {
        throw WorkspaceError(
          .cancellationUnconfirmed,
          "The turn has not been acknowledged by the runtime yet; try again in a moment.")
      }
      var receipt: StopReceipt?
      do {
        receipt = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: nativeTurnId))
      } catch {
        // With nothing open the interrupt's error is the whole answer, as before.
        guard try !db.turnsWithOpenWork(threadId: thread.id).isEmpty else { throw error }
        failure = error
      }
      if let receipt {
        let turn =
          try db.updateTurn(id: active.id) {
            if $0.status != .terminal {
              $0.status = .stopping
              if let outcome = receipt.outcome {
                $0.status = .terminal
                $0.outcome = outcome
              }
            }
          } ?? active
        await publishTurn(turn.status == .terminal ? .turnFinished : .turnStateChanged, turn, thread: thread)
        result = turn
      }
    }
    // The agents close when the adapter's events say so, not here. Whether any are open is read again
    // after the interrupt, which may have taken a while. A failed interrupt still asks them to stop, and
    // the first error is thrown only now, after the active turn's update (if any) is stored and published.
    let openNow = try db.turnsWithOpenWork(threadId: thread.id)
    if !openNow.isEmpty {
      do {
        try await adapter.stopOpenWork(ref)
      } catch {
        if failure == nil { failure = error }
      }
    }
    if let failure { throw failure }
    guard let result = result ?? openNow.last ?? openWork.last else {
      throw WorkspaceError(.notFound, "No turn is active on this thread.")
    }
    return TurnSend.Result(turn: result)
  }

  // MARK: - Lifecycle (spec 10.3)

  private func summary(_ turn: Turn) throws -> ActiveTurnSummary? {
    guard let thread = try db.thread(id: turn.threadId),
      let connection = try db.connection(id: thread.connectionId)
    else { return nil }
    let local = connection.kind != .b4 || connection.b4Mode == .managedLocal
    return ActiveTurnSummary(
      threadId: thread.id, threadTitle: thread.title, turnId: turn.id, status: turn.status,
      connectionId: connection.id, connectionLabel: connection.label, kind: connection.kind,
      b4Mode: connection.b4Mode, local: local)
  }

  /// Every non-terminal turn and every owned server that is up, for the Quit dialog (D-032).
  public func activeWork() async throws -> WorkspaceActiveWork.Result {
    let turns = try db.unresolvedTurns().compactMap(summary)
    var servers: [LocalServer] = []
    if let service = context.servers {
      servers = try await service.list().servers.filter { $0.health == .ready || $0.health == .starting }
    }
    return WorkspaceActiveWork.Result(turns: turns, servers: servers)
  }

  /// "Stop owned local work and quit": interrupt local turns, wait briefly for the runtime's word,
  /// force-stop owned servers. Attached and remote runs are detached, never cancelled.
  public func stopLocalWork() async throws -> WorkspaceStopLocalWork.Result {
    var result = WorkspaceStopLocalWork.Result()
    for entry in try db.unresolvedTurns().compactMap(summary) {
      guard entry.local else {
        result.detached.append(entry)
        continue
      }
      if entry.status == .running || entry.status == .waitingForUser || entry.status == .stopping {
        _ = try? await turnInterrupt(TurnInterrupt.Params(threadId: entry.threadId))
      }
      let deadline = ContinuousClock.now + .seconds(5)
      var settled = false
      while ContinuousClock.now < deadline {
        if (try? db.turn(id: entry.turnId))?.status == .terminal {
          settled = true
          break
        }
        try? await Task.sleep(for: .milliseconds(50))
      }
      var final = entry
      final.status = (try? db.turn(id: entry.turnId))?.status ?? entry.status
      if settled { result.stopped.append(final) } else { result.unconfirmed.append(final) }
    }
    if let service = context.servers {
      for server in try await service.list().servers
      where server.health == .ready || server.health == .starting {
        do {
          _ = try await service.stop(id: server.id, force: true)
          result.serversStopped.append(server.name)
        } catch {
          result.serverErrors.append("\(server.name): \(WorkspaceError.from(error).message)")
        }
      }
    }
    return result
  }

  /// Log-out's first step (sign-in plan, Task 10): interrupt every running turn of a local runtime
  /// (Codex, Claude, a managed B4 server) side by side, and wait until `deadline` for those runtimes to
  /// confirm. Remote and attached B4 runs are left running on their server: the log-out detaches from
  /// them, as a quit does, and never cancels them implicitly. Returns the interrupted turns whose end was
  /// not confirmed in time; they reconcile at the account's next sign-in.
  func interruptLocalTurns(until deadline: ContinuousClock.Instant) async -> [ActiveTurnSummary] {
    let entries = ((try? db.unresolvedTurns()) ?? []).compactMap { try? summary($0) }.filter {
      $0.local && ($0.status == .running || $0.status == .waitingForUser || $0.status == .stopping)
    }
    await withTaskGroup(of: Void.self) { group in
      for entry in entries {
        group.addTask { _ = try? await self.turnInterrupt(TurnInterrupt.Params(threadId: entry.threadId)) }
      }
    }
    var open = entries
    while !open.isEmpty, ContinuousClock.now < deadline {
      open = open.filter { (try? db.turn(id: $0.turnId))?.status != .terminal }
      if open.isEmpty { break }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return open
  }

  /// A wake, or an explicit request: reconcile every unresolved turn and re-check connections
  /// that are offline or marked `required` (a sign-in made outside the app shows here, D-269). Turns
  /// still `submitting` are mid-dispatch and left to their own path.
  public func reconcileAll(reason: String) async -> WorkspaceReconcile.Result {
    var reconciled = 0
    var unknown = 0
    var rechecked = 0
    for turn in (try? db.unresolvedTurns()) ?? [] where turn.status != .submitting {
      guard let thread = try? db.thread(id: turn.threadId) else { continue }
      await reconcile(turn, thread: thread)
      let after = (try? db.turn(id: turn.id))?.status ?? turn.status
      if after != turn.status { reconciled += 1 } else if after == .reconciling { unknown += 1 }
    }
    for connection in (try? db.listConnections()) ?? []
    where connection.status == .offline || (connection.enabled && connection.authStatus == .required) {
      if (try? await connectionInspect(ConnectionInspect.Params(connectionId: connection.id))) != nil {
        rechecked += 1
      }
    }
    logger.info(
      "reconcile (\(reason, privacy: .public)): \(reconciled) changed, \(unknown) unknown, \(rechecked) connections rechecked"
    )
    return WorkspaceReconcile.Result(
      reconciled: reconciled, stillUnknown: unknown, connectionsRechecked: rechecked)
  }

  // MARK: - Runtime requests

  public func requestRespond(
    _ params: RequestRespond.Params, fromAnotherDevice: Bool = false
  ) async throws -> RequestRespond.Result {
    guard let request = try db.runtimeRequest(id: params.requestId) else {
      throw WorkspaceError(.notFound, "Runtime request \(params.requestId) does not exist.")
    }
    guard request.state == .pending else {
      throw WorkspaceError(
        .staleRuntimeRequest, "Runtime request \(request.id) is already \(request.state.rawValue).")
    }
    // Agent Protocol revalidates the agent policy and each proposal's choices before claiming
    // the batch. Other adapters advertise a wider decision through request.allowScope (D-248).
    if let thread = try protocolConversationThread(request.threadId) {
      guard !fromAnotherDevice || context.allowsProtocolRelay else { throw Self.protocolUnavailableError }
      return try await respondToProtocolPrompt(thread, params: params)
    }
    if params.decision == .allowAlways, AllowScope(requestPayload: request.payload) == nil {
      throw WorkspaceError(
        .unsupportedCapability,
        "This request can be allowed once or denied; its runtime offers nothing wider for it.")
    }
    // First answer wins at the runtime: checked and claimed with no suspension point in between.
    guard answering.insert(request.id).inserted else {
      throw WorkspaceError(.staleRuntimeRequest, "Runtime request \(request.id) is already being answered.")
    }
    defer { answering.remove(request.id) }
    if AsyncQuestions.isAsync(request.payload) { return try await answerAsyncQuestion(request, params) }
    let (thread, connection, adapter) = try threadContext(id: request.threadId)
    let response: RuntimeResponse
    if params.decline == true {
      response = .decline(reason: "Declined by the user.")
    } else if let decision = params.decision {
      response = .decision(decision)
    } else if let answers = params.answers {
      response = .answers(answers)
    } else {
      response = .decline(reason: "Declined by the user.")
    }
    try await adapter.respond(
      RuntimeRequestRef(
        nativeRequestId: request.nativeRequestId, kind: request.kind,
        adapterGeneration: request.adapterGeneration),
      response: response)
    guard try db.transitionRuntimeRequest(id: request.id, to: .resolved) else {
      throw WorkspaceError(.staleRuntimeRequest, "Runtime request \(request.id) was answered concurrently.")
    }
    let resolved = try db.runtimeRequest(id: request.id) ?? request
    await publishVisibleEvent(
      AdapterEvent(
        kind: .runtimeRequestResolved, connectionId: connection.id, threadId: thread.id,
        turnId: request.turnId,
        nativeIds: ["requestId": request.nativeRequestId], adapterGeneration: request.adapterGeneration,
        payload: ["source": "user", "runtimeRequest": try JSONValue(encoding: resolved)]))
    // The answer ends the wait: a runtime may say nothing until the tool it allowed has finished.
    if let turnId = request.turnId, try db.turn(id: turnId)?.status == .waitingForUser,
      try db.pendingRuntimeRequests(threadId: thread.id, includeAsync: false).isEmpty,
      let running = try db.updateTurn(
        id: turnId, { if $0.status == .waitingForUser { $0.status = .running } }),
      running.status == .running
    {
      await publishTurn(.turnStateChanged, running, thread: thread, payload: ["source": "answer"])
    }
    return RequestRespond.Result(request: resolved)
  }

  /// A Codex async question (the Codex async questions design): Codex is not waiting on it, so the
  /// answer goes as a message, a steer while a turn runs and a new turn otherwise, and Dismiss sends
  /// nothing. The request ends only once the send returns; a send that throws leaves it pending.
  private func answerAsyncQuestion(
    _ request: RuntimeRequest, _ params: RequestRespond.Params
  ) async throws -> RequestRespond.Result {
    if params.decline == true {
      return RequestRespond.Result(request: try await resolveAsyncQuestion(request, source: "dismissed"))
    }
    guard params.decision == nil, let answers = params.answers,
      let text = AsyncQuestions.answerText(AsyncQuestions.questions(request.payload), answers: answers)
    else {
      throw WorkspaceError(
        .protocolInvalid, "An async question is answered with at least one answer, or dismissed.",
        details: ["reason": "no_answer"])
    }
    _ = try await send(
      TurnSend.Params(threadId: request.threadId, text: text), operationId: UUID().uuidString.lowercased())
    return RequestRespond.Result(request: try await resolveAsyncQuestion(request, source: "user"))
  }

  @discardableResult
  private func resolveAsyncQuestion(_ request: RuntimeRequest, source: String) async throws -> RuntimeRequest
  {
    guard try db.transitionRuntimeRequest(id: request.id, to: .resolved) else {
      throw WorkspaceError(.staleRuntimeRequest, "Runtime request \(request.id) was answered concurrently.")
    }
    let resolved = try db.runtimeRequest(id: request.id) ?? request
    let connectionId = try db.thread(id: request.threadId)?.connectionId ?? ""
    await publishVisibleEvent(
      AdapterEvent(
        kind: .runtimeRequestResolved, connectionId: connectionId, threadId: request.threadId,
        turnId: request.turnId, nativeIds: ["requestId": request.nativeRequestId],
        adapterGeneration: request.adapterGeneration,
        payload: ["source": .string(source), "runtimeRequest": try JSONValue(encoding: resolved)]))
    return resolved
  }

  // MARK: - Projection of adapter events

  private func publishTurn(
    _ kind: EventKind, _ turn: Turn, thread: ConversationThread, payload: JSONValue = [:]
  ) async {
    var body = payload.objectValue ?? [:]
    body["turn"] = (try? JSONValue(encoding: turn)) ?? .null
    body["status"] = .string(turn.status.rawValue)
    if let outcome = turn.outcome { body["outcome"] = .string(outcome.rawValue) }
    await publishVisibleEvent(
      AdapterEvent(
        kind: kind, connectionId: thread.connectionId, threadId: thread.id, turnId: turn.id,
        nativeIds: turn.nativeTurnId.map { ["turnId": $0, "threadId": thread.nativeThreadId] } ?? [:],
        payload: .object(body)))
  }

  /// A captured thread may predate another device's deletion. Decide visibility at publication,
  /// holding the row lease through EventLog.publish so deletion cannot commit between them.
  func publishVisibleEvent(_ event: AdapterEvent) async {
    do {
      try await publishVisibleEnvelope(event, database: db, eventLog: context.eventLog)
    } catch {
      logger.error("event publication failed: \(String(describing: error), privacy: .public)")
      await context.diagnostics.recordError(
        scope: "event_publication", code: "internal", message: String(describing: error))
    }
  }

  /// The native turn ids of runtime turns that were refused a row (an unfinished turn existed), per
  /// thread, so the turn-state events that follow them join no turn. A thread's set is dropped lazily,
  /// in `resolveTurn`, when an event that names no known turn arrives while the thread has no active turn.
  private var refusedRuntimeTurns: [String: Set<String>] = [:]

  /// The turn an adapter event belongs to: the one with its native id, else (when the event names no
  /// turn, is an item, is not a turn-state event, or the active turn has no native id yet and the id
  /// was not refused a row) the active turn. A stray turn-state event ends no turn.
  private func resolveTurn(for raw: AdapterEvent, thread: ConversationThread) throws -> Turn? {
    let nativeTurnId = raw.nativeIds["turnId"]
    if let nativeTurnId, let known = try db.turn(threadId: thread.id, nativeTurnId: nativeTurnId) {
      return known
    }
    let active = try db.activeTurn(threadId: thread.id)
    if active == nil { refusedRuntimeTurns[thread.id] = nil }
    guard let nativeTurnId else { return active }
    switch raw.kind {
    case .turnAcknowledged, .turnStateChanged, .turnFinished:
      if active?.nativeTurnId == nil, refusedRuntimeTurns[thread.id]?.contains(nativeTurnId) != true {
        return active
      }
      logger.info(
        "\(raw.kind.rawValue, privacy: .public) names unknown turn \(nativeTurnId, privacy: .public)")
      return nil
    default:
      return active
    }
  }

  // Internal so storage-backed boundary tests can inject an event without starting a runtime.
  func environment(_ incoming: AdapterEvent) async {
    // D-035: the coordinator is the redaction boundary. Adapters forward what runtimes say (stderr
    // tails, error messages); nothing of that leaves here unmasked.
    let raw: AdapterEvent = {
      var copy = incoming
      copy.payload = LogRedactor.redactMessages(in: incoming.payload)
      return copy
    }()
    var event = raw
    var thread: ConversationThread?
    var turn: Turn?
    var recount: String?  // the turn whose open work an agent item just changed
    var restep: [DisplayItem] = []  // calls a change to the plan moved to the step it began
    // Whether the event wrote a plan.
    var planned = false
    do {
      // Only harness adapters can project runtime events. A queued event cannot change retained
      // history or project runtime work for a protocol connection that has no admitted adapter.
      if let connection = try db.connection(id: raw.connectionId),
        connection.isProtocolReadOnly || connection.kind == .agentProtocol
      {
        return
      }
      if let nativeThreadId = raw.nativeIds["threadId"] {
        thread = try db.threadForEvent(connectionId: raw.connectionId, nativeThreadId: nativeThreadId)
      }
      if let thread { turn = try resolveTurn(for: raw, thread: thread) }
      event.threadId = thread?.id
      event.turnId = turn?.id
      switch raw.kind {
      case .connectionChanged:
        try await environmentConnectionChanged(raw)
      case .turnAcknowledged:
        // A turn the runtime started itself gets a row of its own, never the owner's unfinished turn.
        if raw.payload["origin"]?.stringValue == "runtime", let thread,
          let nativeTurnId = raw.nativeIds["turnId"],
          try db.turn(threadId: thread.id, nativeTurnId: nativeTurnId) == nil
        {
          if try db.activeTurn(threadId: thread.id) == nil {
            let made = try db.insertTurn(
              Turn(
                id: UUID().uuidString.lowercased(), threadId: thread.id,
                operationId: "runtime:\(thread.id):\(nativeTurnId)", nativeTurnId: nativeTurnId,
                status: .running,
                submission: .acknowledged, origin: "runtime"))
            turn = made
            event.turnId = made.id
            event.payload = merge(raw.payload, ["turn": try JSONValue(encoding: made)])
            break
          }
          refusedRuntimeTurns[thread.id, default: []].insert(nativeTurnId)
          event.turnId = nil  // the owner's turn is the active one, but this acknowledgement is not its
          logger.error(
            "runtime turn \(nativeTurnId, privacy: .public) acknowledged while a turn is unfinished; no row made"
          )
          break
        }
        // A message sent during a turn that the runtime ran as a turn of its own (the turn had ended when
        // it arrived): the acknowledgement names the item, which gets a sent turn and moves to it.
        if raw.payload["origin"]?.stringValue == nil, let itemId = raw.payload["userItemId"]?.stringValue,
          let thread,
          let nativeTurnId = raw.nativeIds["turnId"],
          try db.turn(threadId: thread.id, nativeTurnId: nativeTurnId) == nil
        {
          // Never the "active turn without a native id" fallback: that turn is not this message's.
          guard let item = try db.displayItem(id: itemId), item.threadId == thread.id, item.role == .user
          else {
            refusedRuntimeTurns[thread.id, default: []].insert(nativeTurnId)
            event.turnId = nil
            logger.error(
              "sent turn \(nativeTurnId, privacy: .public) names no user item of its thread; no row made")
            break
          }
          if try db.activeTurn(threadId: thread.id) == nil {
            let made = try db.insertTurn(
              Turn(
                id: UUID().uuidString.lowercased(), threadId: thread.id,
                operationId: item.payload["operationId"]?.stringValue ?? "steer:\(thread.id):\(item.id)",
                nativeTurnId: nativeTurnId, status: .running, submission: .acknowledged))
            if let moved = try db.updateDisplayItem(
              id: item.id,
              {
                $0.turnId = made.id
                $0.payload = Self.sent($0.payload)
              })
            {
              await publishUserItem(moved, thread: thread)
            }
            turn = made
            event.turnId = made.id
            event.payload = merge(raw.payload, ["turn": try JSONValue(encoding: made)])
            break
          }
          refusedRuntimeTurns[thread.id, default: []].insert(nativeTurnId)
          event.turnId = nil
          logger.error(
            "sent turn \(nativeTurnId, privacy: .public) acknowledged while a turn is unfinished; no row made"
          )
          // The runtime took the message even so.
          if item.payload["notSent"] != nil,
            let taken = try db.updateDisplayItem(id: item.id, { $0.payload = Self.sent($0.payload) })
          {
            await publishUserItem(taken, thread: thread)
          }
          break
        }
        // A late acknowledgement of a turn that ended changes nothing, and `updateTurn` would still move
        // `updatedAt`, which is when the turn ended (the line's duration reads it).
        if let turn, let thread, turn.status != .terminal {
          let updated = try db.updateTurn(id: turn.id) {
            if $0.nativeTurnId == nil { $0.nativeTurnId = raw.nativeIds["turnId"] }
            if $0.status == .submitting {
              $0.status = .running
              $0.submission = .acknowledged
            }
          }
          if let updated { event.payload = merge(raw.payload, ["turn": try JSONValue(encoding: updated)]) }
          _ = thread
        }
      case .messageStarted, .messageCompleted, .toolStarted, .toolCompleted:
        guard let thread else { break }
        var raw = raw
        if raw.kind == .messageCompleted, let native = raw.nativeIds["itemId"],
          let text = streamed[thread.id]?.removeValue(forKey: native)
        {
          raw.payload = Self.withStreamedText(raw.payload, text)
        }
        // The completion carries the whole output; what the item printed live is done with.
        if raw.kind == .toolCompleted, let native = raw.nativeIds["itemId"] {
          liveOutput[thread.id]?.removeValue(forKey: native)
        }
        if let item = try environmentItem(raw, thread: thread, turn: turn) {
          event.payload = merge(raw.payload, ["displayItem": try JSONValue(encoding: item)])
          if let list = TaskList(payload: item.payload) {
            planned = true
            restep = try followPlan(
              list, turn: turn, sentTogether: raw.payload[PlanStep.sentTogetherKey], thread: thread)
          }
          // A completion replaces the payload, so one that leaves out `agent` still recounts a turn
          // whose count is above zero.
          if raw.kind == .toolStarted || raw.kind == .toolCompleted, let turnId = item.turnId {
            let counted = try db.turn(id: turnId)?.openWork ?? 0
            if DisplayItem.isBackgroundWork(item.payload) || counted > 0 { recount = turnId }
          }
        } else {
          return
        }
      case .messageDelta:
        guard let thread else { return }
        if let native = raw.nativeIds["itemId"], let delta = raw.payload["delta"]?.stringValue {
          streamed[thread.id, default: [:]][native, default: ""] += delta
        }
      case .toolOutputDelta:
        // Clients see the output as the item's `tool.started`, written at most every flush delay.
        guard let thread, let native = raw.nativeIds["itemId"], let delta = raw.payload["delta"]?.stringValue
        else { return }
        var text = liveOutput[thread.id]?[native] ?? ""
        text += delta
        if text.count > Self.liveOutputLimit { text = String(text.suffix(Self.liveOutputLimit)) }
        liveOutput[thread.id, default: [:]][native] = text
        let key = "\(thread.id) \(native)"
        if outputFlushDue.insert(key).inserted {
          Task { [weak self] in
            try? await Task.sleep(for: Self.outputFlushDelay)
            await self?.flushLiveOutput(threadId: thread.id, nativeItemId: native)
          }
        }
        return
      case .turnFinished:
        guard let thread, let turn else { break }
        try await completeStreamedItems(thread: thread)
        liveOutput[thread.id] = nil
        planSteps[turn.id] = nil
        planProgress[turn.id] = nil
        let outcome = raw.payload["outcome"]?.stringValue.flatMap(TurnOutcome.init(rawValue:))
        let updated = try db.updateTurn(id: turn.id) {
          if $0.nativeTurnId == nil { $0.nativeTurnId = raw.nativeIds["turnId"] }
          $0.status = .terminal
          $0.outcome = outcome
          // The runtime ended it, so the runtime took it, even if its send call has not returned yet.
          if $0.submission == .prepared { $0.submission = .acknowledged }
          if $0.origin != nil, let origin = raw.payload["origin"]?.stringValue { $0.origin = origin }
        }
        if let updated { event.payload = merge(raw.payload, ["turn": try JSONValue(encoding: updated)]) }
        if outcome == .failed {
          let code = raw.payload["errorCode"]?.stringValue.flatMap(ErrorCode.init(rawValue:))
          let cause =
            raw.payload[TurnFailure.payloadKey]?.stringValue.flatMap(TurnFailure.init(rawValue:))
            ?? code.flatMap(TurnFailure.init)
          await keepFailure(cause, turn: turn, thread: thread)
        }
        if let touched = try db.updateThread(id: thread.id, { _ in }), touched.userDeletedAt == nil {
          await publishVisibleEvent(try AdapterEvent.threadUpdated(touched))
        }
        if outcome == .failed,
          let code = raw.payload["errorCode"]?.stringValue.flatMap(ErrorCode.init(rawValue:)),
          let connection = try db.connection(id: thread.connectionId)
        {
          await noteTurnFailure(
            code: code, message: raw.payload["error"]?["message"]?.stringValue ?? code.rawValue,
            connection: connection)
        } else if outcome == .completed, let connection = try db.connection(id: thread.connectionId) {
          await noteTurnCompleted(connection: connection)
        }
        // Last, and never fatal: a failed count must not skip the failure handling above.
        try? recordTokens(raw, turn: turn, connectionId: thread.connectionId)
      case .turnStateChanged:
        guard let turn, turn.status != .terminal else { break }
        let status = raw.payload["status"]?.stringValue
        if status == TurnStatus.waitingForUser.rawValue || status == TurnStatus.running.rawValue,
          turn.status == .running || turn.status == .waitingForUser
        {
          let updated = try db.updateTurn(id: turn.id) {
            $0.status = TurnStatus(rawValue: status!) ?? $0.status
          }
          if let updated { event.payload = merge(raw.payload, ["turn": try JSONValue(encoding: updated)]) }
        }
      case .runtimeRequestOpened:
        guard let thread, let nativeRequestId = raw.nativeIds["requestId"] else { break }
        let kind = raw.payload["kind"]?.stringValue.flatMap(RuntimeRequestKind.init(rawValue:)) ?? .unknown
        let request = try db.insertRuntimeRequest(
          RuntimeRequest(
            id: UUID().uuidString.lowercased(), nativeRequestId: nativeRequestId, threadId: thread.id,
            turnId: turn?.id, adapterGeneration: raw.adapterGeneration, kind: kind, payload: raw.payload))
        // Codex does not wait on an async question: its turn keeps running (or ends) as it was.
        if let turn, turn.status == .running || turn.status == .reconciling,
          !AsyncQuestions.isAsync(raw.payload)
        {
          _ = try db.updateTurn(id: turn.id) { $0.status = .waitingForUser }
        }
        event.payload = merge(raw.payload, ["runtimeRequest": try JSONValue(encoding: request)])
      case .runtimeRequestResolved:
        guard let thread, let nativeRequestId = raw.nativeIds["requestId"],
          let request = try db.runtimeRequest(
            threadId: thread.id, nativeRequestId: nativeRequestId, adapterGeneration: raw.adapterGeneration)
        else { break }
        _ = try db.transitionRuntimeRequest(id: request.id, to: .resolved)
        if let turn, turn.status == .waitingForUser,
          try db.pendingRuntimeRequests(threadId: thread.id, includeAsync: false).isEmpty
        {
          _ = try db.updateTurn(id: turn.id) { $0.status = .running }
        }
        if let resolved = try db.runtimeRequest(id: request.id) {
          event.payload = merge(raw.payload, ["runtimeRequest": try JSONValue(encoding: resolved)])
        }
      case .usageChanged:
        try storeUsage(raw)
      case .commandsChanged:
        // The list belongs to the connection; clients learn of it from `connection.changed`.
        try await storeCommands(raw)
        return
      case .backgroundTaskReported, .backgroundTaskSnapshot:
        // Adapter-only kinds: the service tells clients with `background_task.changed`.
        if let thread { await projectBackgroundTaskLoggingFailure(raw, thread: thread) }
        return
      case .adapterError:
        await context.diagnostics.recordError(
          scope: raw.payload["scope"]?.stringValue ?? "adapter",
          code: raw.payload["errorCode"]?.stringValue ?? "internal",
          message: raw.payload["message"]?.stringValue ?? "adapter error")
      default:
        break
      }
    } catch {
      logger.error(
        "projection of \(raw.kind.rawValue, privacy: .public) failed: \(String(describing: error), privacy: .public)"
      )
      await context.diagnostics.recordError(
        scope: "projection", code: "internal", message: String(describing: error))
    }
    // A deleted thread's rows still follow its runtime, but nothing about it reaches a client.
    if thread?.userDeletedAt == nil { await publishVisibleEvent(event) }
    // After the plan's own event, so a client sees the step before the calls moved to it.
    if let thread, thread.userDeletedAt == nil {
      for item in restep { await publishStep(item, thread: thread) }
      if planned, let turn { await publishPlanProgress(turnId: turn.id, threadId: thread.id) }
    }
    // After the item's own event, so a client sees the agent before the turn's count of it.
    if let thread, let recount {
      do {
        try await recountOpenWork(turnId: recount, thread: thread)
      } catch {
        logger.error("open work recount failed: \(String(describing: error), privacy: .public)")
        await context.diagnostics.recordError(
          scope: "projection", code: "internal", message: String(describing: error))
      }
    }
  }

  private func publishStep(_ item: DisplayItem, thread: ConversationThread) async {
    do {
      var ids = ["threadId": thread.nativeThreadId]
      ids["itemId"] = item.nativeItemId
      await publishVisibleEvent(
        AdapterEvent(
          kind: item.payload["endedAt"] == nil ? .toolStarted : .toolCompleted,
          connectionId: thread.connectionId, threadId: thread.id, turnId: item.turnId, nativeIds: ids,
          payload: [
            "item": item.payload, "role": .string(item.role.rawValue), "type": .string(item.type),
            "displayItem": try JSONValue(encoding: item),
          ]))
    } catch {
      logger.error("step publication failed: \(String(describing: error), privacy: .public)")
    }
  }

  private func projectBackgroundTaskLoggingFailure(_ raw: AdapterEvent, thread: ConversationThread) async {
    do {
      try await projectBackgroundTask(raw, thread: thread)
    } catch {
      logger.error(
        "projection of \(raw.kind.rawValue, privacy: .public) failed: \(String(describing: error), privacy: .public)"
      )
      await context.diagnostics.recordError(
        scope: "projection", code: "internal", message: String(describing: error))
    }
  }

  /// Writes what a running tool has printed since the last write into its item's `aggregatedOutput` and
  /// announces the item as `tool.started`. An item that has ended, or whose output was cleared (its
  /// completion, its turn's end, a reconcile), is left as it is.
  func flushLiveOutput(threadId: String, nativeItemId: String) async {
    outputFlushDue.remove("\(threadId) \(nativeItemId)")
    guard let text = liveOutput[threadId]?[nativeItemId] else { return }
    do {
      guard let thread = try db.thread(id: threadId),
        let stored = try db.displayItem(threadId: threadId, nativeItemId: nativeItemId),
        stored.payload["endedAt"] == nil, var fields = stored.payload.objectValue
      else { return }
      fields["aggregatedOutput"] = .string(text)
      let payload = JSONValue.object(fields)
      guard let updated = try db.updateDisplayItem(id: stored.id, { $0.payload = payload }) else { return }
      guard thread.userDeletedAt == nil else { return }
      await publishVisibleEvent(
        AdapterEvent(
          kind: .toolStarted, connectionId: thread.connectionId, threadId: thread.id, turnId: updated.turnId,
          nativeIds: ["threadId": thread.nativeThreadId, "itemId": nativeItemId],
          payload: [
            "item": payload, "role": .string(updated.role.rawValue), "type": .string(updated.type),
            "displayItem": try JSONValue(encoding: updated),
          ]))
    } catch {
      logger.error("live output write failed: \(String(describing: error), privacy: .public)")
    }
  }

  /// Tells the thread list when a running turn's plan has moved, and not each time it is written again.
  private func publishPlanProgress(turnId: String, threadId: String) async {
    do {
      guard let thread = try db.thread(id: threadId), thread.activity?.latestTurnId == turnId,
        thread.activity?.planProgress != planProgress[turnId]
      else { return }
      planProgress[turnId] = thread.activity?.planProgress
      await publishVisibleEvent(try AdapterEvent.threadUpdated(thread))
    } catch {
      logger.error("plan progress failed: \(String(describing: error), privacy: .public)")
    }
  }

  /// A turn's open work is how many of its agent items are still in progress, counted from the stored
  /// items every time so it never drifts. Written, and published, only when the number changes.
  func recountOpenWork(turnId: String, thread: ConversationThread) async throws {
    let open = try db.openAgentCount(threadId: thread.id, turnId: turnId)
    guard let current = try db.turn(id: turnId), current.openWork != open else { return }
    guard let updated = try db.updateTurn(id: turnId, { $0.openWork = open }) else { return }
    await publishTurn(.turnStateChanged, updated, thread: thread)
  }

  /// The ids of this thread's agent items still in progress on a turn that counts open work (`turns`).
  private func openAgentItems(threadId: String, turns: [Turn]) throws -> [String] {
    guard !turns.isEmpty else { return [] }
    return try db.openAgentItemIds(threadId: threadId)[threadId] ?? []
  }

  /// The session that ran a thread's agents is gone, so none of them will ever end: each agent in
  /// `items` (by default every one in progress now) that is still in progress when its turn comes
  /// becomes `stopped`, with its end stamped, and is announced as completed; then the counts are taken
  /// again. A row is read again just before it is written, with no suspension between, so an agent that
  /// ended meanwhile, or was closed already, is left as it is.
  func closeOpenWork(threadId: String, reason: String, items: [String]? = nil) async throws {
    guard let thread = try db.thread(id: threadId),
      let connection = try db.connection(id: thread.connectionId),
      connection.kind == .codex || connection.kind == .claude
    else { return }
    let ids = try items ?? openAgentItems(threadId: threadId, turns: db.turnsWithOpenWork(threadId: threadId))
    for id in ids {
      guard let current = try db.displayItem(id: id), current.threadId == threadId,
        DisplayItem.isBackgroundWork(current.payload),
        current.payload["status"]?.stringValue == "inProgress",
        let stored = try db.updateDisplayItem(
          id: id,
          {
            var payload = $0.payload.objectValue ?? [:]
            payload["status"] = "stopped"
            payload["endedAt"] = .string(Timestamp.now())
            $0.payload = .object(payload)
          })
      else { continue }
      let turn = try stored.turnId.flatMap { try db.turn(id: $0) }
      var ids = ["threadId": thread.nativeThreadId]
      if let native = stored.nativeItemId { ids["itemId"] = native }
      if let nativeTurn = turn?.nativeTurnId { ids["turnId"] = nativeTurn }
      await publishVisibleEvent(
        AdapterEvent(
          kind: .toolCompleted, connectionId: thread.connectionId, threadId: thread.id,
          turnId: stored.turnId, nativeIds: ids,
          payload: [
            "displayItem": try JSONValue(encoding: stored), "role": .string(stored.role.rawValue),
            "reason": .string(reason),
          ]))
    }
    for turn in try db.turnsWithOpenWork(threadId: threadId) {
      try await recountOpenWork(turnId: turn.id, thread: thread)
    }
  }

  /// One thread's close failing must not stop the others: it is logged and recorded.
  private func closeOpenWorkLoggingFailure(threadId: String, reason: String, items: [String]? = nil) async {
    do {
      try await closeOpenWork(threadId: threadId, reason: reason, items: items)
    } catch {
      await recordOpenWorkFailure(error)
    }
  }

  private func recordOpenWorkFailure(_ error: any Error) async {
    logger.error("open work close failed: \(String(describing: error), privacy: .public)")
    await context.diagnostics.recordError(
      scope: "projection", code: "internal", message: String(describing: error))
  }

  private func startOpenWorkClose(_ leftBehind: [String: [String]]) {
    guard !leftBehind.isEmpty else { return }
    pumps["open-work-close"] = Task { [weak self] in
      for (threadId, items) in leftBehind {
        guard !Task.isCancelled else { return }
        await self?.closeOpenWorkLoggingFailure(
          threadId: threadId, reason: "coordinator_started", items: items)
      }
    }
  }

  /// A completion that carries no text keeps what the item streamed (a runtime may complete a stopped
  /// reply empty); one with text is the runtime's final word and is kept as it is.
  private static func withStreamedText(_ payload: JSONValue, _ text: String) -> JSONValue {
    guard !text.isEmpty, var item = payload["item"]?.objectValue,
      (item["text"]?.stringValue ?? "").isEmpty
    else { return payload }
    item["text"] = .string(text)
    var body = payload.objectValue ?? [:]
    body["item"] = .object(item)
    return .object(body)
  }

  /// The turn ended with messages the runtime never completed (a stopped reply): store the text each
  /// streamed and announce the item as completed, before the turn's end, so a client that clears its
  /// live text when the turn finishes still shows the reply.
  private func completeStreamedItems(thread: ConversationThread) async throws {
    guard let open = streamed.removeValue(forKey: thread.id), open.contains(where: { !$0.value.isEmpty })
    else { return }
    for item in try db.displayItems(threadId: thread.id) {
      guard let native = item.nativeItemId, let text = open[native], !text.isEmpty,
        (item.payload["text"]?.stringValue ?? "").isEmpty
      else { continue }
      guard
        let stored = try db.updateDisplayItem(
          id: item.id,
          {
            var payload = $0.payload.objectValue ?? [:]
            payload["text"] = .string(text)
            $0.payload = .object(payload)
          })
      else { continue }
      await publishVisibleEvent(
        AdapterEvent(
          kind: .messageCompleted, connectionId: thread.connectionId, threadId: thread.id,
          turnId: stored.turnId,
          nativeIds: ["threadId": thread.nativeThreadId, "itemId": native],
          payload: ["displayItem": try JSONValue(encoding: stored), "role": .string(stored.role.rawValue)]))
    }
  }

  /// Store a started or completed item. Live user messages echoed by the runtime attach their native
  /// id to the item the composer already stored instead of duplicating it. Returns nil to drop.
  private func environmentItem(
    _ raw: AdapterEvent, thread: ConversationThread, turn: Turn?
  ) throws -> DisplayItem? {
    guard let item = raw.payload["item"], let type = raw.payload["type"]?.stringValue else { return nil }
    let role = raw.payload["role"]?.stringValue.flatMap(DisplayItemRole.init(rawValue:)) ?? .tool
    let nativeItemId = raw.nativeIds["itemId"]
    if role == .user {
      guard raw.kind == .messageCompleted else { return nil }
      // The echo of a message sent during a turn names the stored item: link it, and follow the runtime
      // if it ran the message in another turn. Before the fallback below, which would take the turn's
      // first unlinked message instead.
      if let clientId = item["clientId"]?.stringValue {
        guard let local = try db.displayItem(id: clientId), local.threadId == thread.id, local.role == .user
        else {
          logger.error("user echo names no user item of its thread; dropped")
          return nil
        }
        let moves = turn.map { $0.id != local.turnId } ?? false
        // An echo is the runtime taking the message, even after a send that timed out.
        let wasUnsent = local.payload["notSent"] != nil
        let linked = try db.updateDisplayItem(id: local.id) {
          $0.nativeItemId = nativeItemId
          if moves, let turn { $0.turnId = turn.id }
          $0.payload = Self.sent($0.payload)
        }
        return moves || wasUnsent ? linked : nil
      }
      if let turn, let local = try db.unlinkedUserItem(threadId: thread.id, turnId: turn.id) {
        _ = try db.updateDisplayItem(id: local.id) { $0.nativeItemId = nativeItemId }
        return nil
      }
      if let nativeItemId,
        try db.displayItems(threadId: thread.id).contains(where: { $0.nativeItemId == nativeItemId })
      {
        return nil
      }
    }
    // A tool step's end is stamped here, whatever its final status: the row's duration is this less
    // the item's `createdAt`, which the upsert keeps from the started write.
    var payload = item
    if raw.kind == .toolCompleted, var fields = item.objectValue {
      fields["endedAt"] = .string(Timestamp.now())
      payload = .object(fields)
    }
    // A runtime's later write replaces the payload, so what the coordinator put there is put back: the
    // task a step launched, and the step of the plan the item belongs to.
    if role == .tool || role == .assistant, var fields = payload.objectValue {
      let before = try nativeItemId.flatMap { try db.displayItem(threadId: thread.id, nativeItemId: $0) }
      if role == .tool, fields["backgroundTaskId"] == nil, let taskId = before?.payload["backgroundTaskId"] {
        fields["backgroundTaskId"] = taskId
      }
      fields[PlanStep.payloadKey] = try planStep(for: item, before: before, turn: turn, thread: thread)?.json
      payload = .object(fields)
    }
    return try db.upsertDisplayItem(
      threadId: thread.id, turnId: turn?.id, nativeItemId: nativeItemId, role: role, type: type,
      payload: payload,
      provenance: .live)
  }

  /// The step a new item is filed under, or the one it already has. A sub-agent's work follows the call that
  /// started it, whatever step the turn has reached meanwhile. The plan's own row belongs to no step.
  private func planStep(
    for item: JSONValue, before: DisplayItem?, turn: Turn?, thread: ConversationThread
  ) throws -> PlanStep? {
    if item["type"]?.stringValue == TaskList.itemType { return nil }
    if let parent = item["parentNativeItemId"]?.stringValue {
      return try db.displayItem(threadId: thread.id, nativeItemId: parent)?.planStep
    }
    if let before { return before.planStep }
    return turn.flatMap { planSteps[$0.id] }
  }

  /// The turn's plan changed: its next items go under the step it now gives, or under none when it was
  /// cleared or replaced by one with nothing begun. Returns the calls sent in the same message as the change
  /// that were filed under the step before it, moved to where the next items go.
  private func followPlan(
    _ list: TaskList, turn: Turn?, sentTogether: JSONValue?, thread: ConversationThread
  ) throws -> [DisplayItem] {
    guard let turn else { return [] }
    let step = list.currentStep(after: planSteps[turn.id])
    planSteps[turn.id] = step
    return try (sentTogether?.arrayValue ?? []).compactMap(\.stringValue).compactMap { native in
      guard let item = try db.displayItem(threadId: thread.id, nativeItemId: native), item.turnId == turn.id,
        item.role == .tool, item.planStep != step
      else { return nil }
      return try db.updateDisplayItem(id: item.id) {
        var fields = $0.payload.objectValue ?? [:]
        fields[PlanStep.payloadKey] = step?.json
        $0.payload = .object(fields)
      }
    }
  }

  /// Keeps why a turn failed with the owner's message that made it, before its end is announced. A turn the
  /// runtime started has no such message. Never fatal: the turn's end matters more than its cause.
  private func keepFailure(_ cause: TurnFailure?, turn: Turn, thread: ConversationThread) async {
    guard let cause else { return }
    do {
      guard let message = try db.sentItem(of: turn),
        let kept = try db.updateDisplayItem(
          id: message.id,
          {
            var fields = $0.payload.objectValue ?? [:]
            fields[TurnFailure.payloadKey] = .string(cause.rawValue)
            $0.payload = .object(fields)
          })
      else { return }
      if thread.userDeletedAt == nil { await publishUserItem(kept, thread: thread) }
    } catch {
      logger.error("a failed turn's cause was not kept: \(String(describing: error), privacy: .public)")
    }
  }

  private func environmentConnectionChanged(_ raw: AdapterEvent) async throws {
    let disconnected = raw.payload["transport"]?.stringValue == TransportStatus.disconnected.rawValue
    // A per-thread runtime (Claude: one process per session) reports exits with the native thread id.
    // Only that thread is affected; the connection itself stays as it was.
    if disconnected, let nativeThreadId = raw.nativeIds["threadId"] {
      guard let thread = try db.threadForEvent(connectionId: raw.connectionId, nativeThreadId: nativeThreadId)
      else {
        return
      }
      for request in try db.pendingRuntimeRequests(threadId: thread.id, includeAsync: false) {
        _ = try db.transitionRuntimeRequest(id: request.id, to: .expired)
        await publishVisibleEvent(
          AdapterEvent(
            kind: .runtimeRequestExpired, connectionId: raw.connectionId, threadId: thread.id,
            turnId: request.turnId, nativeIds: ["requestId": request.nativeRequestId],
            adapterGeneration: request.adapterGeneration,
            payload: ["runtimeRequest": try JSONValue(encoding: request), "reason": "runtime_exited"]))
      }
      if let turn = try db.activeTurn(threadId: thread.id),
        let updated = try db.updateTurn(
          id: turn.id,
          {
            $0.status = .reconciling
            $0.submission = .unknown
          })
      {
        await publishTurn(.turnStateChanged, updated, thread: thread, payload: ["reason": "runtime_exited"])
      }
      await closeOpenWorkLoggingFailure(threadId: thread.id, reason: "runtime_exited")
      await context.backgroundTasks?.runtimeEnded(threadId: thread.id, deliberate: false)
      return
    }
    let status = raw.payload["status"]?.stringValue.flatMap(ConnectionStatus.init(rawValue:))
    let auth = raw.payload["authStatus"]?.stringValue.flatMap(AuthStatus.init(rawValue:))
    _ = try db.updateConnection(id: raw.connectionId) {
      if let status { $0.status = status }
      if let auth { $0.authStatus = auth }
    }
    guard disconnected else { return }
    // The runtime process is gone: its pending requests can never be answered and running turns are
    // of unknown outcome until reconciled. Never assume success or cancellation.
    for request in try db.pendingRuntimeRequests(connectionId: raw.connectionId, includeAsync: false) {
      _ = try db.transitionRuntimeRequest(id: request.id, to: .expired)
      await publishVisibleEvent(
        AdapterEvent(
          kind: .runtimeRequestExpired, connectionId: raw.connectionId, threadId: request.threadId,
          turnId: request.turnId, nativeIds: ["requestId": request.nativeRequestId],
          adapterGeneration: request.adapterGeneration,
          payload: ["runtimeRequest": try JSONValue(encoding: request), "reason": "runtime_exited"]))
    }
    for turn in try db.unresolvedTurns(connectionId: raw.connectionId) {
      guard
        let updated = try db.updateTurn(
          id: turn.id,
          {
            $0.status = .reconciling
            $0.submission = .unknown
          }), let thread = try db.thread(id: turn.threadId)
      else { continue }
      await publishTurn(.turnStateChanged, updated, thread: thread, payload: ["reason": "runtime_exited"])
    }
    do {
      for threadId in Set(try db.turnsWithOpenWork().map(\.threadId))
      where try db.thread(id: threadId)?.connectionId == raw.connectionId {
        await closeOpenWorkLoggingFailure(threadId: threadId, reason: "runtime_exited")
      }
    } catch {
      await recordOpenWorkFailure(error)
    }
    if let service = context.backgroundTasks {
      do {
        for threadId in Set(try db.openBackgroundTasks().map(\.threadId))
        where try db.thread(id: threadId)?.connectionId == raw.connectionId {
          await service.runtimeEnded(threadId: threadId, deliberate: false)
        }
      } catch {
        await recordOpenWorkFailure(error)
      }
    }
  }

  private func merge(_ base: JSONValue, _ extra: [String: JSONValue]) -> JSONValue {
    .object((base.objectValue ?? [:]).merging(extra) { _, new in new })
  }
}

/// The synchronous callback runs in the event-log actor turn while storage holds the row lease.
func publishVisibleEnvelope(
  _ event: AdapterEvent, database: WorkspaceDatabase, eventLog: isolated EventLog
) throws {
  if let threadId = event.threadId {
    try database.withVisibleThread(id: threadId) { eventLog.publish(event) }
  } else {
    eventLog.publish(event)
  }
}
