import Foundation
import Synchronization
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

/// Admission to one account scope's work: a local command (`Router`), a relayed one (`RelayExecutor`),
/// and the wake handler each `enter()` before touching the scope and `leave()` after. Once `close()` has
/// run, `enter()` refuses with `signed_out`, and `drain(timeout:)` waits for what is already inside.
public final class ScopeGate: Sendable {
  private struct State {
    var closing = false
    var inside = 0
  }

  private let state = Mutex(State())

  public init() {}

  /// Whether the scope has begun closing.
  public var isClosing: Bool { state.withLock { $0.closing } }

  /// How many callers are inside.
  var inside: Int { state.withLock { $0.inside } }

  public func enter() throws {
    let admitted = state.withLock { state -> Bool in
      guard !state.closing else { return false }
      state.inside += 1
      return true
    }
    guard admitted else { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
  }

  public func leave() {
    state.withLock { $0.inside -= 1 }
  }

  /// Serialize the final exclusive rename with sign-out. Only the rename belongs inside the gate.
  func publishIfOpen(_ publish: () throws -> Void) throws {
    try state.withLock { state in
      guard !state.closing, !Task.isCancelled else {
        throw WorkspaceError(.signedOut, AccountManager.signedOutMessage)
      }
      try publish()
    }
  }

  /// Refuse every later `enter()`.
  func close() {
    state.withLock { $0.closing = true }
  }

  /// Admit work again after `close()`: a log-out that found work running and was told not to stop it.
  func reopen() {
    state.withLock { $0.closing = false }
  }

  /// Wait until nobody is inside, or `timeout` has passed. Returns whether everyone left.
  func drain(timeout: Duration) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while inside > 0 {
      guard ContinuousClock.now < deadline else { return false }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return true
  }
}

/// Everything that belongs to one signed-in account (sign-in plan, Task 9): its database, the session
/// service, the managed local servers, the environments, and `HubSync` (which owns the relay link, the
/// keep-awake assertion, and pairing). The relay link's executor is built from this scope's sessions,
/// environments, and database, so a command from the hub never reaches another account's threads.
///
/// The coordinator shares the rest between accounts: the lock, the cluster, the event log,
/// diagnostics, the socket server, the sleep watcher, runtime detection, and executable lookup.
/// `AccountManager` is the only code that opens or closes a scope.
public final class AccountScope: Sendable {
  /// What a scope needs from the coordinator, the same for every account.
  public struct Context: Sendable {
    public var paths: PlatformPaths
    public var environment: [String: String]
    public var secretStore: any SecretStore
    public var eventLog: EventLog
    public var diagnostics: DiagnosticsService
    public var adapterFactory: SessionService.AdapterFactory?
    public var hubAPIFactory: HubSync.APIFactory?
    public var hubLinkConnection: (any HubLinkConnection)?
    public var powerAssertions: (any PowerAssertions)?
    /// The waits between tries of a connection check that found its runtime unreachable.
    public var checkRetryDelays: [Duration]
    /// How often deleted threads' runtime copies are retried; zero runs no background sweep (tests).
    public var threadDeleteSweep: Duration
    /// The background task service's periods; tests shorten them.
    public var backgroundTaskTiming: BackgroundTaskService.Timing
    /// The app's flavour: whether the joined hub is the one its pairing links' site implies.
    public var flavor: Flavor = .current

    public init(
      paths: PlatformPaths, environment: [String: String], secretStore: any SecretStore, eventLog: EventLog,
      diagnostics: DiagnosticsService, adapterFactory: SessionService.AdapterFactory? = nil,
      hubAPIFactory: HubSync.APIFactory? = nil, hubLinkConnection: (any HubLinkConnection)? = nil,
      powerAssertions: (any PowerAssertions)? = nil,
      checkRetryDelays: [Duration] = [.seconds(1), .seconds(3)], threadDeleteSweep: Duration = .zero,
      backgroundTaskTiming: BackgroundTaskService.Timing = .init()
    ) {
      self.paths = paths
      self.environment = environment
      self.secretStore = secretStore
      self.eventLog = eventLog
      self.diagnostics = diagnostics
      self.adapterFactory = adapterFactory
      self.hubAPIFactory = hubAPIFactory
      self.hubLinkConnection = hubLinkConnection
      self.powerAssertions = powerAssertions
      self.checkRetryDelays = checkRetryDelays
      self.threadDeleteSweep = threadDeleteSweep
      self.backgroundTaskTiming = backgroundTaskTiming
    }

    /// The hub client for `url`, as `HubSync` builds it.
    func makeAPI(_ url: URL, _ token: @escaping @Sendable () async throws -> String?) -> any HubAPI {
      hubAPIFactory?(url, token)
        ?? HTTPHubAPI(baseURL: url, token: token, hostedOrigin: flavor == .hosted ? flavor.hubURL : nil)
    }
  }

  /// How long `close()` waits for commands already running on the scope before stopping it anyway.
  public static let drainTimeout: Duration = .seconds(10)

  private let row: Mutex<AccountRow>
  /// This scope, as opposed to an earlier or later scope of the same account: a late 401 or `/v1/me`
  /// answer is matched against it.
  public let instance: UUID
  private let gate: ScopeGate
  public let database: WorkspaceDatabase
  public let sessions: SessionService
  /// The account's background tasks; the only writer of their rows.
  public let backgroundTasks: BackgroundTaskService
  public let servers: LocalServerService
  let deployments: DeploymentService
  let projectSync: ProjectWatcher
  public let environments: EnvironmentService
  public let hub: HubSync
  public let relay: RelayExecutor
  private let closed = Mutex(false)

  /// The registry row this scope was opened for; the account manager refreshes its names.
  public var account: AccountRow { row.withLock { $0 } }

  func update(account: AccountRow) { row.withLock { $0 = account } }

  /// Whether `close()` has begun.
  public var isClosing: Bool { gate.isClosing }

  /// Admit one piece of work to the scope; throws `signed_out` once it is closing. Pair with `leave()`.
  public func enter() throws { try gate.enter() }
  public func leave() { gate.leave() }

  private init(
    row: AccountRow, instance: UUID, gate: ScopeGate, database: WorkspaceDatabase,
    sessions: SessionService, backgroundTasks: BackgroundTaskService, servers: LocalServerService,
    environments: EnvironmentService, hub: HubSync, relay: RelayExecutor, deployments: DeploymentService,
    projectSync: ProjectWatcher
  ) {
    self.row = Mutex(row)
    self.instance = instance
    self.gate = gate
    self.database = database
    self.sessions = sessions
    self.backgroundTasks = backgroundTasks
    self.servers = servers
    self.deployments = deployments
    self.projectSync = projectSync
    self.environments = environments
    self.hub = hub
    self.relay = relay
  }

  /// Open `row`'s database (migrating it) and start everything on it. `onUnauthorized` is called,
  /// unawaited, when the hub refuses the account's token (a push, the pull, or the relay link).
  public static func open(
    row: AccountRow, cluster: StoreCluster, context: Context, instance: UUID = UUID(),
    onUnauthorized: @escaping @Sendable () async -> Void = {}
  ) async throws -> AccountScope {
    let database = try openDatabase(
      row: row, cluster: cluster, paths: context.paths, createIfMissing: true)
    let scope = await open(
      row: row, database: database, context: context, instance: instance, onUnauthorized: onUnauthorized)
    await scope.hub.start()
    try? await scope.projectSync.restore()
    return scope
  }

  /// Open and migrate the account's database without starting anything on it, so a database that
  /// cannot be opened or migrated is found before anything else changes. `createIfMissing` is false
  /// for a registered account, whose database must already exist.
  static func openDatabase(
    row: AccountRow, cluster: StoreCluster, paths: PlatformPaths, createIfMissing: Bool
  ) throws -> WorkspaceDatabase {
    try WorkspaceDatabase(
      endpoint: cluster.endpoint(database: row.database), binDir: cluster.binDir,
      createIfMissing: createIfMissing,
      backupDirectory: backupDirectory(paths: paths, database: row.database))
  }

  /// Pure owner-path construction shared by account and legacy-adoption opens in this module.
  /// The storage admission code creates protected directories only when a backup is required.
  static func backupDirectory(paths: PlatformPaths, database: String) throws -> String {
    guard !database.isEmpty,
      let component = database.addingPercentEncoding(
        withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_-")))
    else { throw WorkspaceError(.protocolInvalid, "A database name is required for its backup path.") }
    return URL(fileURLWithPath: paths.dataDir).appendingPathComponent("backups")
      .appendingPathComponent(component).path
  }

  /// Start the account's services on its opened database: the environment backfill, sessions, the managed
  /// servers this store remembers. The manager starts `HubSync` after publishing the scope.
  /// Nothing here can fail; a failed backfill is logged and tried again at the next open.
  static func open(
    row: AccountRow, database: WorkspaceDatabase, context: Context, instance: UUID,
    currentAccount: (@Sendable (Bool) -> AccountRow?)? = nil,
    onUnauthorized: @escaping @Sendable () async -> Void
  ) async -> AccountScope {
    let logger = Log.logger("accounts")
    let gate = ScopeGate()
    let eventLog = context.eventLog
    let serverContext = LocalServerService.Context(
      database: database, eventLog: eventLog, environment: context.environment, paths: context.paths)
    let servers = LocalServerService(context: serverContext)
    let environments = EnvironmentService(
      database: database, eventLog: eventLog, threadFoldersDir: context.paths.threadFoldersDir)
    // Give every existing thread without an environment the environment of its folder. A failure here must not
    // keep the account from opening: the next open tries again.
    do {
      let assigned = try await environments.backfill()
      if assigned > 0 { logger.info("environment backfill assigned \(assigned, privacy: .public) threads") }
      let served = try await environments.backfillConnections()
      if served > 0 { logger.info("environment backfill assigned \(served, privacy: .public) connections") }
    } catch {
      logger.error("environment backfill failed: \(String(describing: error), privacy: .public)")
    }
    let backgroundTasks = BackgroundTaskService(
      database: database, eventLog: eventLog, timing: context.backgroundTaskTiming)
    var sessionContext = SessionService.Context(
      database: database, eventLog: eventLog, diagnostics: context.diagnostics,
      environment: context.environment, clientVersion: CoordinatorVersion.current,
      secretStore: context.secretStore, environments: environments,
      adapterFactory: context.adapterFactory
        ?? SessionService.runtimeFactory(flavor: context.flavor, hubURL: row.hubURL),
      servers: servers, checkRetryDelays: context.checkRetryDelays,
      threadDeleteSweep: context.threadDeleteSweep, backgroundTasks: backgroundTasks)
    if let currentAccount { sessionContext.currentProtocolAccount = { currentAccount(false) } }
    sessionContext.configureProtocolExecution(flavor: context.flavor, accountHubURL: row.hubURL)
    let sessions = SessionService(context: sessionContext)
    // Before the sessions start, so no runtime can report a task that start-up would then end.
    await backgroundTasks.setStopper { [sessions] task, thread in
      try await sessions.stopBackgroundTask(task, thread: thread)
    }
    await backgroundTasks.start()
    await sessions.start()
    await servers.startAll()
    let relay = RelayExecutor(
      sessions: sessions, environments: environments, backgroundTasks: backgroundTasks,
      database: database, diagnostics: context.diagnostics, gate: gate)
    let linkConnection = context.hubLinkConnection ?? URLSessionHubLinkConnection()
    let makeLink: HubSync.LinkFactory = { url, token in
      HubLink(
        url: url, token: token, executor: relay, eventLog: eventLog, connection: linkConnection,
        pathMonitor: NWPathMonitorSignal(), onUnauthorized: onUnauthorized)
    }
    let hub = HubSync(
      database: database, secretStore: context.secretStore, eventLog: eventLog,
      makeAPI: context.hubAPIFactory, makeLink: makeLink,
      powerAssertions: context.powerAssertions ?? IOKitPowerAssertions(), flavor: context.flavor,
      currentAccount: currentAccount, onUnauthorized: onUnauthorized)
    let deployments = DeploymentService(
      database: database, secrets: context.secretStore, gate: gate, account: row.id,
      environment: context.environment)
    do { try await deployments.recoverInterrupted() } catch {
      logger.error("Unable to mark interrupted deployments for reconciliation.")
    }
    let projectSync = ProjectWatcher(
      journal: ProjectJournal(directory: context.paths.dataDir, account: row),
      gate: gate, hubURL: row.hubURL,
      client: { [accountID = row.id, userID = row.hubUserId, deviceID = row.deviceId, hubURL = row.hubURL] in
        try await hub.projectClient(accountID: accountID, userID: userID, deviceID: deviceID, hubURL: hubURL)
      })
    return AccountScope(
      row: row, instance: instance, gate: gate, database: database, sessions: sessions,
      backgroundTasks: backgroundTasks, servers: servers, environments: environments, hub: hub, relay: relay,
      deployments: deployments, projectSync: projectSync)
  }

  /// Close the scope, in this order: refuse new work (before anything suspends, so no command, relayed
  /// command, or wake handler can start a runtime or a server from here on), the hub (link, pull,
  /// pushes, pairing, and the keep-awake assertion; nothing sends another request), wait up to
  /// `drainTimeout` for the commands already running, the sessions' runtimes (no adapter can be made
  /// after this), the managed local servers (stopped through `LocalServerService`'s identity check when
  /// `stoppingServers`, and refusing to start; a coordinator that is only restarting leaves them running
  /// to adopt again), then the database pool. Nothing here waits on the network. Closing twice does
  /// nothing.
  ///
  /// Logging out (`AccountManager.logout`) runs its own steps first, with new work already refused
  /// (`refuseNewWork()`): interrupt the running turns and stop the servers, push once, and end the hub
  /// session; then it calls this with a `drainTimeout` of zero, its own first step having waited.
  /// `serverBudget` bounds the server stops, which run side by side.
  public func close(
    stoppingServers: Bool = true, drainTimeout: Duration = AccountScope.drainTimeout,
    serverBudget: Duration = .seconds(10)
  ) async {
    let first = closed.withLock { closed -> Bool in
      defer { closed = true }
      return !closed
    }
    guard first else { return }
    gate.close()
    await projectSync.shutdown()
    await deployments.shutdown()
    await hub.close()
    if await !gate.drain(timeout: drainTimeout) {
      Log.logger("accounts").warning(
        "\(self.gate.inside, privacy: .public) commands were still running as account \(self.account.id, privacy: .public) closed"
      )
    }
    // After the sessions, whose shutdown ends the rows of the runtimes it stops.
    await sessions.shutdown()
    await backgroundTasks.shutdown()
    if stoppingServers { await servers.stopAll(within: serverBudget) }
    await servers.shutdown()
    try? database.close()
  }

  /// Refuse new work from here on (`enter()` answers `signed_out`), without closing anything yet: the
  /// first thing a log-out does, so nothing starts while it decides and stops what is running.
  func refuseNewWork() { gate.close() }

  /// Undo `refuseNewWork()` (a refused log-out). Nothing once `close()` has begun.
  func admitWorkAgain() {
    guard !closed.withLock({ $0 }) else { return }
    gate.reopen()
  }

  /// Wait up to `timeout` for the work already admitted to leave. Returns whether it all did.
  func drain(timeout: Duration) async -> Bool { await gate.drain(timeout: timeout) }
}
