import Foundation
import WorkspacePlatform
import WorkspaceProtocol

/// Codex adapter over `codex app-server` (spec section 7). Owns one app-server process, keeps the
/// set of threads resumed in the current process generation, and tracks pending server requests so
/// every one of them gets an explicit answer.
public actor CodexAdapter: AgentAdapter, LoginCapable, UsageReporting, SessionDiscovering, SessionPreviewing {
  public nonisolated let kind = ConnectionKind.codex
  public nonisolated let connectionId: String
  /// Answer requests the app cannot present (permissions, elicitation, dynamic tools) with an explicit
  /// decline instead of leaving Codex waiting. Off only in tests that assert the raw request.
  public var autoDeclineUnsupported = true
  /// Stricter-than-configured policy for new threads. Nil in the app (D-012: the user's Codex
  /// configuration decides); the live approval test sets `on-request` + `workspace-write`.
  public var threadPolicy: CodexProtocol.ThreadPolicy?

  public func setThreadPolicy(_ policy: CodexProtocol.ThreadPolicy?) { threadPolicy = policy }

  /// How often a thread with an open task lists its terminals (the background tasks design, "Codex"):
  /// membership only, since Codex has no push for it. `B4APP_CODEX_TERMINAL_POLL` (seconds, read in
  /// production too) overrides it; the coordinator's fixture tests shorten it.
  var terminalPoll: Duration

  /// Shorten (or lengthen) the terminal poll, for tests.
  func setTerminalPoll(_ interval: Duration) { terminalPoll = interval }

  /// How long `dispose` waits for app-server to leave while a task is open, against 2 s without one.
  /// Under log-out's 9.5 s work budget (`LogoutTimeouts.standard`), so a sign-out does not cut it off.
  public static let shutdownGrace = Duration.seconds(8)
  /// `shutdownGrace`, or `B4APP_CODEX_SHUTDOWN_GRACE` (seconds, read in production too); the
  /// coordinator's fixture tests shorten it.
  let shutdownGrace: Duration
  /// True once `dispose` had to terminate app-server while a task was open: its tasks are lost, not
  /// stopped.
  public private(set) var forcedExitWithTasks = false

  private struct PendingRequest {
    var id: RpcId
    var method: CodexProtocol.ServerRequestMethod?
    var rawMethod: String
    var generation: Int
  }

  private let authentication: CodexAuthentication
  private let executablePath: String?
  private let environment: [String: String]
  private let clientVersion: String
  private var server: CodexAppServer?
  /// Set by `dispose()`, for good: no call starts an app server after it.
  private var disposed = false
  private var pumpTask: Task<Void, Never>?
  private let eventStream: AsyncStream<AdapterEvent>
  private let eventContinuation: AsyncStream<AdapterEvent>.Continuation
  private var loadedThreads: Set<String> = []
  /// The command items each running turn started, by native turn id; dropped when the turn completes.
  private var commandItems: [String: Set<String>] = [:]
  /// Each main thread's running commands, and the ones handed over as background tasks.
  private var terminals = CodexTerminalTracker()
  /// One terminal poll per main thread, by native thread id; the token tells a poll that ended from one
  /// that replaced it.
  private var polls: [String: (token: Int, task: Task<Void, Never>)] = [:]
  private var pollToken = 0
  private var loadedGeneration = 0
  private var pendingRequests: [String: PendingRequest] = [:]
  /// The async questions this process opened (their item ids): answered with a message, never here.
  private var asyncQuestions: Set<String> = []
  private var account: CodexAccount?
  /// Sub-agents, the sends not yet answered by a `turn/started`, and what each agent still has pending.
  private var agents = CodexAgentTracker()
  private let logger = CodexLog.logger("codex.adapter")

  public init(
    connectionId: String, executablePath: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment, clientVersion: String = "0.0.0",
    authentication: CodexAuthentication = .local
  ) {
    self.authentication = authentication
    self.connectionId = connectionId
    self.executablePath = executablePath
    self.environment = environment
    self.clientVersion = clientVersion
    terminalPoll = Self.seconds(environment["B4APP_CODEX_TERMINAL_POLL"]) ?? .seconds(10)
    shutdownGrace = Self.seconds(environment["B4APP_CODEX_SHUTDOWN_GRACE"]) ?? Self.shutdownGrace
    (eventStream, eventContinuation) = AsyncStream<AdapterEvent>.makeStream()
  }

  /// A duration in seconds from an environment value: finite, above zero and at most 600, or nil (keep
  /// the default). Zero or less would list without a pause, and "inf" or 1e30 would trap in `Duration`.
  static func seconds(_ value: String?) -> Duration? {
    guard let seconds = value.flatMap(Double.init), seconds.isFinite, seconds > 0, seconds <= 600 else {
      return nil
    }
    return .seconds(seconds)
  }

  /// How long a preview may take. `B4APP_CODEX_PREVIEW_TIMEOUT` (seconds) replaces it in fixture tests, whose
  /// fake Codex can take longer than the ordinary limit only to start on a busy Mac.
  public static func previewTimeout(in environment: [String: String]) -> Duration {
    seconds(environment["B4APP_CODEX_PREVIEW_TIMEOUT"]) ?? SessionPreviewBudget.timeout(for: .codex)
  }

  /// Convenience for a connection whose executable was already recorded.
  public init(
    connection: Connection, environment: [String: String], clientVersion: String,
    authentication: CodexAuthentication = .local
  ) {
    self.init(
      connectionId: connection.id, executablePath: connection.target.isEmpty ? nil : connection.target,
      environment: environment, clientVersion: clientVersion, authentication: authentication)
  }

  // MARK: - Lifecycle

  private func ensureStarted() async throws -> CodexAppServer {
    if disposed { throw Self.disposedError }
    if let server {
      try await server.ensureStarted()
      return server
    }
    guard let found = ExecutableLocator.find("codex", explicitPath: executablePath, environment: environment)
    else {
      throw WorkspaceError(.missingExecutable, "Codex CLI not found. \(CodexInspector.installGuidance)")
    }
    // `B4APP_CODEX_REQUEST_TIMEOUT` (seconds) shortens the RPC timeout; fixture tests of lost
    // acknowledgements use it so an unknown submission shows up in a second instead of thirty.
    let requestTimeout =
      environment["B4APP_CODEX_REQUEST_TIMEOUT"].flatMap(Double.init).map { Duration.seconds($0) }
      ?? .seconds(30)
    let server = CodexAppServer(
      options: CodexAppServer.Options(
        executablePath: found.path, environment: environment, clientVersion: clientVersion,
        requestTimeout: requestTimeout))
    self.server = server
    pumpTask = Task { [weak self] in
      for await inbound in server.inbound {
        guard let self else { return }
        await self.handle(inbound)
      }
      await self?.finishEvents()
    }
    try await server.ensureStarted()
    // A dispose while this one was starting owns the adapter now: the new process does not outlive it.
    if disposed {
      await server.close()
      throw Self.disposedError
    }
    return server
  }

  static let disposedError = WorkspaceError(
    .endpointUnavailable, "This Codex connection was shut down; its app server is not started again.")

  private func finishEvents() { eventContinuation.finish() }

  private func handle(_ inbound: CodexAppServer.Inbound) async {
    switch inbound {
    case .message(let message, let generation):
      if loadedGeneration != generation {
        loadedGeneration = generation
        loadedThreads = []
      }
      if case .request(let id, let method, _) = message {
        let known = CodexProtocol.ServerRequestMethod(rawValue: method)
        let key = CodexEventTranslator.requestIdString(id)
        pendingRequests[key] = PendingRequest(
          id: id, method: known, rawMethod: method, generation: generation)
        let events = agents.process(message, connectionId: connectionId, generation: generation)
        if events.isEmpty {
          // The tracker drops a request of a thread it does not draw (a foreign or closed agent, a
          // grandchild): nothing shows it to the owner, so it is answered here and Codex never waits.
          logger.info(
            "answering a request nobody can see: \(method, privacy: .public) \(key, privacy: .public)")
          await decline(key: key)
          return
        }
        for event in events { eventContinuation.yield(event) }
        if autoDeclineUnsupported, !(known?.answerable ?? false) {
          // The opened event's ids (its thread and turn, re-addressed to a parent for a sub-agent's
          // request), so the coordinator finds the row it made and the card does not stay pending.
          var ids = events.last { $0.kind == .runtimeRequestOpened }?.nativeIds ?? [:]
          if ids["requestId"] == nil { ids["requestId"] = key }
          await autoDecline(key: key, nativeIds: ids, generation: generation, method: method)
        }
        return
      }
      if case .notification("account/updated", let params) = message {
        account = nil
        if let mode = params["authMode"]?.stringValue, !authentication.acceptsNotification(mode) {
          eventContinuation.yield(
            .connectionChanged(
              connectionId: connectionId, status: .ready, authStatus: .error, transport: .connected,
              message: authentication.signInGuidance, adapterGeneration: generation))
          return
        }
      }
      if case .notification("account/rateLimits/updated", _) = message {
        Task { await self.followRateLimits(generation: generation) }
      }
      await discoverTerminals(message, generation: generation)
      if reportTaskFrame(message, generation: generation) { return }
      noteCommands(message)
      if case .notification("serverRequest/resolved", let params) = message {
        let requestId = params["requestId"]
        let key = requestId?.stringValue ?? requestId?.numberValue.map { String(Int($0)) } ?? ""
        pendingRequests[key] = nil
      }
      for event in agents.process(message, connectionId: connectionId, generation: generation) {
        if event.kind == .runtimeRequestOpened, AsyncQuestions.isAsync(event.payload),
          let id = event.nativeIds["requestId"]
        {
          asyncQuestions.insert(id)
        }
        eventContinuation.yield(event)
      }
      for agent in agents.closedByLastMessage {
        await resolveEndedAgent(agent, generation: generation)
      }
    case .exited(let generation, let status, let stderrTail):
      loadedThreads = []
      pendingRequests = [:]
      agents.reset()
      terminals.reset()
      cancelPolls()
      let tail = stderrTail.split(separator: "\n").suffix(3).joined(separator: " | ")
      eventContinuation.yield(
        AdapterEvent.connectionChanged(
          connectionId: connectionId, status: .offline,
          authStatus: account == nil ? .unknown : .authenticated, transport: .disconnected,
          message: "codex app-server exited (\(status)).\(tail.isEmpty ? "" : " stderr: \(tail)")",
          adapterGeneration: generation))
    }
  }

  /// Answers a pending request with its decline body (or a method-not-found error when it has none)
  /// and forgets it. False when it was not pending or the answer could not be written.
  @discardableResult
  private func decline(key: String) async -> Bool {
    guard let server, let pending = pendingRequests.removeValue(forKey: key) else { return false }
    do {
      if let known = pending.method, let body = CodexProtocol.declineResponse(method: known) {
        try await server.respond(id: pending.id, result: body)
      } else {
        try await server.respondError(
          id: pending.id, code: -32601,
          message: "\(pending.rawMethod) is not supported by Personal Agent Workspace.")
      }
      return true
    } catch {
      logger.warning(
        "decline of \(pending.rawMethod, privacy: .public) failed: \(String(describing: error), privacy: .public)"
      )
      return false
    }
  }

  private func autoDecline(key: String, nativeIds: [String: String], generation: Int, method: String) async {
    guard pendingRequests[key] != nil else { return }
    await decline(key: key)
    eventContinuation.yield(
      AdapterEvent(
        kind: .runtimeRequestResolved, connectionId: connectionId, nativeIds: nativeIds,
        adapterGeneration: generation,
        payload: ["source": "auto_decline", "autoDeclined": true, "method": .string(method)]))
  }

  /// An agent that ended with a request still open: Codex gets its decline and the owner's card clears.
  private func resolveEndedAgent(_ agent: String, generation: Int) async {
    guard let parent = agents.parentThreadId(ofAgent: agent) else { return }
    for key in agents.pendingRequests(ofAgent: agent) where pendingRequests[key] != nil {
      await decline(key: key)
      eventContinuation.yield(
        AdapterEvent(
          kind: .runtimeRequestResolved, connectionId: connectionId,
          nativeIds: ["threadId": parent, "requestId": key], adapterGeneration: generation,
          payload: ["source": "agent_ended"]))
    }
  }

  public func discoverSessions(expectedScope: String) async throws -> NativeSessionPage {
    try await withIsolatedServer(budget: SessionDiscoveryBudget.timeout, privateRead: false) {
      server, deadline in
      try await CodexSessionDiscovery(
        authentication: self.authentication, server: server, expectedScope: expectedScope, deadline: deadline
      ).read()
    }
  }

  public func previewSession(_ ref: NativeSessionRef) async throws -> ThreadPreview.Result {
    guard ref.importDirectory != nil, SessionPreviewBudget.validID(ref.nativeSessionId) else {
      throw SessionPreviewBudget.changed
    }
    return try await withIsolatedServer(budget: Self.previewTimeout(in: environment), privateRead: true) {
      server, deadline in
      try await CodexSessionPreview(authentication: self.authentication, server: server, deadline: deadline)
        .read(ref)
    }
  }

  private func withIsolatedServer<T: Sendable>(
    budget: Duration, privateRead: Bool,
    read: @Sendable (CodexAppServer, ContinuousClock.Instant) async throws -> T
  ) async throws -> T {
    try Task.checkCancellation()
    guard !disposed else { throw Self.disposedError }
    // A cached inspection can outlive a downgrade to a server that ignores useStateDbOnly.
    let deadline = ContinuousClock.now + budget
    let inspection = await CodexInspector.inspect(
      explicitPath: executablePath, environment: environment, versionTimeout: budget)
    try Task.checkCancellation()
    guard !disposed else { throw Self.disposedError }
    guard inspection.status == .ready, let path = inspection.executablePath else {
      throw WorkspaceError(
        inspection.error?.code ?? .incompatibleVersion, "Cannot verify session index support.")
    }
    let remaining = ContinuousClock.now.duration(to: deadline)
    guard remaining > .zero else {
      throw WorkspaceError(.endpointUnavailable, "Session discovery timed out.")
    }
    // An independent connection keeps discovery cancellation away from live turns.
    var options = CodexAppServer.Options(
      executablePath: path, environment: environment, clientVersion: clientVersion,
      handshakeTimeout: remaining)
    if privateRead { options.privateOutputLimit = 2 * 1024 * 1024 }
    let server = CodexAppServer(options: options)
    // Shorter than `shutdownGrace`, which is for open tasks; the same variable replaces it in fixture tests.
    let grace = Self.seconds(environment["B4APP_CODEX_SHUTDOWN_GRACE"]) ?? .seconds(2)
    return try await withTaskCancellationHandler {
      do {
        do { try await server.ensureStarted() } catch {
          throw WorkspaceError(.incompatibleVersion, "Could not start the session index reader.")
        }
        let page = try await read(server, deadline)
        await server.close(grace: grace)
        if privateRead { try await server.validatePrivateOutput() }
        try Task.checkCancellation()
        return page
      } catch {
        await server.close(grace: grace)
        if privateRead {
          try? await server.validatePrivateOutput()
          // Preserve authoritative refusals even if cleanup exceeds the read budget.
          if let failure = error as? WorkspaceError,
            [.identityChanged, .protocolInvalid, .authRequired, .nativeSessionMissing].contains(failure.code)
          {
            throw failure
          }
        }
        try Task.checkCancellation()
        throw error
      }
    } onCancel: {
      Task { await server.close(grace: grace) }
    }
  }

  // MARK: - Account

  /// `account/read` through the app server. Nil means signed out. Only type, email, and plan are kept.
  public func accountStatus() async throws -> CodexAccount? {
    let server = try await ensureStarted()
    let result = try await server.request("account/read", CodexProtocol.accountReadParams())
    account = try authentication.account(from: result)
    return account
  }

  /// The plan's 5-hour and weekly windows through `account/rateLimits/read`.
  public func readUsage() async throws -> UsageReading? {
    guard authentication == .local else { return nil }
    let server = try await ensureStarted()
    let result = try await server.request("account/rateLimits/read", .null)
    return CodexUsage.reading(from: result, observedAt: Timestamp.now())
  }

  /// Codex's push says only that something moved, and not all of it (the schema calls it sparse and
  /// says to merge or refetch): refetch, so a refusal or the plan is never dropped.
  private func followRateLimits(generation: Int) async {
    guard let reading = try? await readUsage(),
      let event = try? AdapterEvent.usageChanged(
        connectionId: connectionId, reading: reading, adapterGeneration: generation)
    else { return }
    eventContinuation.yield(event)
  }

  /// Start the official ChatGPT sign-in. The caller opens `authUrl` in the system browser; completion
  /// arrives as a `connection.changed` event.
  public func startLogin() async throws -> LoginStart {
    guard authentication == .local else {
      throw WorkspaceError(.authModeConflict, authentication.signInGuidance)
    }
    let server = try await ensureStarted()
    let result = try await server.request("account/login/start", CodexProtocol.loginStartParams())
    guard let url = result["authUrl"]?.stringValue, let loginId = result["loginId"]?.stringValue else {
      throw WorkspaceError(.protocolInvalid, "account/login/start returned no authUrl.")
    }
    return LoginStart(authUrl: url, loginId: loginId)
  }

  // MARK: - AgentAdapter

  public func inspectConnection() async throws -> ConnectionInspection {
    var inspection = await CodexInspector.inspect(explicitPath: executablePath, environment: environment)
    guard inspection.status == .ready else { return inspection }
    do {
      let account = try await accountStatus()
      inspection.authStatus = account == nil ? .required : .authenticated
      inspection.nativeScope = account?.nativeScope
      inspection.message =
        account.map { "Signed in as \($0.email ?? $0.type) (\($0.planType ?? "plan unknown"))." }
        ?? authentication.signInGuidance
      if authentication == .api, account != nil {
        inspection.message = "Signed in to Codex with API billing."
      }
      inspection.capabilities = Self.capabilities
      inspection.models = await listModels()
      inspection.commands = CodexProtocol.commands
    } catch {
      let failure = WorkspaceError.from(error)
      if failure.code == .authModeConflict {
        inspection.status = .error
        inspection.authStatus = .error
        inspection.error = failure
        inspection.message = failure.message
        return inspection
      }
      inspection.status = failure.code == .missingExecutable ? .error : .incompatible
      inspection.error = failure
      inspection.message = "codex app-server did not answer: \(failure.message)"
    }
    return inspection
  }

  /// `model/list`, first page. A Codex without it, or any error, leaves the list unread (nil); that
  /// is not a connection failure.
  private func listModels() async -> [RuntimeModel]? {
    guard let server = try? await ensureStarted(),
      let result = try? await server.request("model/list", CodexProtocol.modelListParams()),
      let entries = result["data"]?.arrayValue
    else { return nil }
    return entries.compactMap { entry in
      guard let id = entry["model"]?.stringValue else { return nil }
      return RuntimeModel(id: id, label: entry["displayName"]?.stringValue ?? id)
    }
  }

  static let capabilities: Capabilities = [
    .streaming: .supported, .nativeResume: .supported, .historyRetrieval: .supported,
    .explicitInterruption: .supported, .reconnect: .unverified, .permissionDecisions: .supported,
    .userQuestions: .supported, .modelSelection: .supported,
  ]

  public func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef {
    let server = try await ensureStarted()
    let account = try await requireAccount()
    let result = try await server.request(
      "thread/start",
      CodexProtocol.threadStartParams(cwd: input.workingDirectory, policy: threadPolicy, model: input.model))
    guard let threadId = result["thread"]?["id"]?.stringValue else {
      throw WorkspaceError(.protocolInvalid, "thread/start returned no thread id.")
    }
    loadedThreads.insert(threadId)
    return NativeSessionRef(nativeSessionId: threadId, nativeScope: account.nativeScope)
  }

  private func requireAccount() async throws -> CodexAccount {
    guard let fetched = try await accountStatus() else {
      throw WorkspaceError(.authRequired, authentication.signInGuidance)
    }
    return fetched
  }

  private func verifyAccount(_ ref: NativeSessionRef, server: CodexAppServer) async throws {
    let read = try await server.request("account/read", CodexProtocol.accountReadParams())
    try ref.checkImportScope(authentication.account(from: read)?.nativeScope)
  }

  /// `thread/resume` once per process generation for app-created threads.
  /// A missing native thread is `native_session_missing`.
  private func ensureLoaded(
    _ ref: NativeSessionRef, cwd: String?, server: CodexAppServer, requireIdle: Bool = false
  ) async throws -> JSONValue? {
    let imported = ref.importDirectory != nil
    try await verifyAccount(ref, server: server)
    if imported {
      if let cwd { try ref.checkImportDirectory(cwd) }
    } else if loadedThreads.contains(ref.nativeSessionId) {
      return nil
    }
    do {
      // A cwd override on resume would hide the very mismatch we need to detect.
      let result = try await server.request(
        "thread/resume",
        CodexProtocol.threadResumeParams(threadId: ref.nativeSessionId, cwd: imported ? nil : cwd))
      if imported {
        guard let thread = result["thread"], thread["id"]?.stringValue == ref.nativeSessionId else {
          throw WorkspaceError(.protocolInvalid, "Codex did not resume the requested thread.")
        }
        try ref.checkImportDirectory(thread["cwd"]?.stringValue)
        try ref.checkImportDirectory(result["cwd"]?.stringValue)
        if requireIdle, thread["status"]?["type"]?.stringValue != "idle" { throw Self.notIdle }
      }
      loadedThreads.insert(ref.nativeSessionId)
      // A resumed thread's terminals may have changed while it was not loaded: list them once now.
      // Its snapshot names only tasks this process handed over, so after a fresh app server it names
      // none. That is right only because no task row outlives its app server: the coordinator ends
      // every open row when the runtime exits (`runtimeExited`) or the coordinator starts
      // (`coordinatorRestarted`). If rows ever survived a restart, this snapshot would end them.
      startPoll(threadId: ref.nativeSessionId, listFirst: true)
      return result
    } catch {
      let failure = WorkspaceError.from(error)
      if let busy = Self.openElsewhere(failure) { throw busy }
      if failure.details?["rpcCode"]?.numberValue == -32600 {
        let id = ref.nativeSessionId
        let message = failure.message.lowercased()
        if message.hasPrefix("session \(id.lowercased()) is archived.") {
          var details = failure.details?.objectValue ?? [:]
          details["reason"] = "native_session_archived"
          details["nativeMessage"] = .string(failure.message)
          throw WorkspaceError(
            .protocolInvalid,
            "This Codex session is archived. Run `codex unarchive \(id)` in Terminal, then choose Check again. Your transcript and draft are preserved.",
            details: .object(details))
        }
        guard
          message.hasPrefix("no rollout found for thread id \(id.lowercased())")
            || message == "thread \(id.lowercased()) not found"
        else { throw failure }
        throw WorkspaceError(
          .nativeSessionMissing,
          "Codex could not resume thread \(ref.nativeSessionId): \(failure.message). The cached transcript stays; start a new thread to continue.",
          details: failure.details)
      }
      throw failure
    }
  }

  private static let notIdle = WorkspaceError(
    .protocolInvalid, "Codex has not reported this session idle. Wait until its work ends and try again.",
    details: ["reason": "native_session_busy"])

  /// A page boundary can fall between an agent's start and its end. Translate only after the
  /// terminal cursor, never a prefix that would remove later cached rows on a refresh.
  private func history(_ ref: NativeSessionRef, server: CodexAppServer) async throws -> [JSONValue] {
    let invalid = WorkspaceError(.protocolInvalid, "Codex returned incomplete session history.")
    var cursor: String?
    var cursors: Set<String> = []
    var ids: Set<String> = []
    var turns: [JSONValue] = []
    // A broken server might produce fresh cursors indefinitely. At most 100 pages of 200 turns.
    for _ in 0..<100 {
      let page = try await server.request(
        "thread/turns/list", CodexProtocol.turnsListParams(threadId: ref.nativeSessionId, cursor: cursor))
      guard let data = page["data"]?.arrayValue, data.count <= 200, let next = page["nextCursor"],
        !data.isEmpty || (cursor == nil && next.isNull)
      else { throw invalid }
      for turn in data {
        guard CodexProtocol.isFullTurn(turn), let id = turn["id"]?.stringValue, !id.isEmpty,
          ids.insert(id).inserted
        else { throw invalid }
        if ref.importDirectory != nil, turn["status"]?.stringValue == "inProgress" { throw Self.notIdle }
      }
      turns += data
      if next.isNull { return turns }
      guard let token = next.stringValue, !token.isEmpty, cursors.insert(token).inserted else {
        throw invalid
      }
      cursor = token
    }
    throw WorkspaceError(.protocolInvalid, "This Codex session exceeded the 100-page history limit.")
  }

  public func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot {
    let server = try await ensureStarted()
    loadedThreads.remove(ref.nativeSessionId)
    let resumed = try await ensureLoaded(ref, cwd: nil, server: server, requireIdle: true)
    let turns = try await history(ref, server: server)
    let items = CodexEventTranslator.snapshotItems(turnsListResult: ["data": .array(turns)])
    if ref.importDirectory != nil, items.isEmpty {
      throw WorkspaceError(.protocolInvalid, "This Codex session has no readable history.")
    }
    var activeTurn: ActiveTurnRef?
    if resumed?["thread"]?["status"]?["type"]?.stringValue == "active",
      let last = turns.last, last["status"]?.stringValue == "inProgress",
      let id = last["id"]?.stringValue
    {
      activeTurn = ActiveTurnRef(nativeTurnId: id)
    }
    return SessionSnapshot(
      ref: ref, title: resumed?["thread"]?["name"]?.stringValue, items: items, activeTurn: activeTurn,
      pendingRequests: [], truncated: false)
  }

  public func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt {
    let server = try await ensureStarted()
    _ = try await ensureLoaded(ref, cwd: input.workingDirectory, server: server, requireIdle: true)
    // A message that is one of the adapter's commands runs that command instead of a turn.
    let command = CodexProtocol.commandRequest(threadId: ref.nativeSessionId, text: input.text)
    let result: JSONValue
    // The turn this starts is the owner's: the tracker counts it so the `turn/started` that follows is
    // not taken for a turn the runtime began itself. A definite failure gives the count back; a timeout
    // keeps it, since the turn may still have started and its `turn/started` is then the owner's.
    agents.noteSend(threadId: ref.nativeSessionId)
    do {
      if let command {
        result = try await server.request(command.method, command.params)
      } else {
        result = try await server.request(
          "turn/start",
          CodexProtocol.turnStartParams(
            threadId: ref.nativeSessionId, text: input.text,
            cwd: ref.importDirectory ?? input.workingDirectory,
            model: input.model, permission: input.permission, writableRoots: input.additionalDirectories))
      }
    } catch {
      let failure = WorkspaceError.from(error)
      if failure.details?["reason"]?.stringValue == "timeout" {
        throw WorkspaceError(
          .submissionUnknown, "Codex did not acknowledge the turn; it may still have started.",
          details: failure.details)
      }
      agents.sendFailed(threadId: ref.nativeSessionId)
      throw Self.openElsewhere(failure) ?? failure
    }
    // `thread/compact/start` answers `{}`; its turn is named by the `turn/started` that follows.
    if command?.method == "thread/compact/start" {
      return SubmissionReceipt(nativeTurnId: nil, acknowledged: true)
    }
    guard let turnId = result["turn"]?["id"]?.stringValue else {
      throw WorkspaceError(
        .submissionUnknown, "\(command?.method ?? "turn/start") returned no turn id.", details: result)
    }
    return SubmissionReceipt(nativeTurnId: turnId, acknowledged: true)
  }

  public nonisolated var canSteer: Bool { true }

  /// A message sent during `turn`: `turn/steer` naming that turn and the app's item, which Codex takes into
  /// the running turn (no `turn/started`; its `userMessage` echo carries the item id as `clientId`). A steer
  /// is never a pending send. If the turn ended first, Codex answers "no active turn to steer" and the
  /// message starts a turn of its own, whose `turn/started` names the item (`userItemId`). If another
  /// turn runs than the one named, it is refused: never a `turn/start` beside a running turn. A command
  /// (`/review`, `/compact`) is refused before anything is sent.
  public func steer(_ ref: NativeSessionRef, turn: ActiveTurnRef, text: String, itemId: String) async throws {
    // A command is a request of its own, not words for the turn: it waits for the turn to end.
    if CodexProtocol.commandRequest(threadId: ref.nativeSessionId, text: text) != nil {
      throw WorkspaceError(
        .protocolInvalid, "A command runs once the turn ends. Send it again when this turn has finished.",
        details: ["reason": "command_during_turn"])
    }
    let server = try await ensureStarted()
    _ = try await ensureLoaded(ref, cwd: nil, server: server)
    do {
      _ = try await server.request(
        "turn/steer",
        CodexProtocol.turnSteerParams(
          threadId: ref.nativeSessionId, text: text, expectedTurnId: turn.nativeTurnId,
          clientUserMessageId: itemId))
      return
    } catch {
      let failure = WorkspaceError.from(error)
      if failure.details?["reason"]?.stringValue == "timeout" {
        throw WorkspaceError(
          .submissionUnknown, "Codex did not acknowledge the message; it may still have joined the turn.",
          details: failure.details)
      }
      if Self.saysRpc(failure, "no active turn to steer") {
        try await startSteered(ref, text: text, itemId: itemId, server: server)
        return
      }
      // Refusals: another turn runs than the one named, or the running turn takes no message (a
      // compaction answers "cannot steer a compact turn", codex-cli 0.166.0).
      let refusals = [
        (
          "expected active turn id",
          "Codex is running another turn on this thread, so the message was not sent."
        ),
        ("cannot steer a compact turn", "Codex is compacting this thread, so the message was not sent."),
      ]
      if let (_, words) = refusals.first(where: { Self.saysRpc(failure, $0.0) }) {
        var details = failure.details?.objectValue ?? [:]
        details["reason"] = "steer_refused"
        details["nativeMessage"] = .string(failure.message)
        throw WorkspaceError(.protocolInvalid, words, details: .object(details))
      }
      throw Self.openElsewhere(failure) ?? failure
    }
  }

  /// The message of a steer whose turn had ended, as a turn of its own: `turn/start` as `sendTurn` sends
  /// it, counted as a pending send naming the item. A timeout keeps the count, as `sendTurn`'s does.
  private func startSteered(
    _ ref: NativeSessionRef, text: String, itemId: String, server: CodexAppServer
  ) async throws {
    try await verifyAccount(ref, server: server)
    agents.noteSend(threadId: ref.nativeSessionId, itemId: itemId)
    do {
      _ = try await server.request(
        "turn/start", CodexProtocol.turnStartParams(threadId: ref.nativeSessionId, text: text, cwd: nil))
    } catch {
      let failure = WorkspaceError.from(error)
      if failure.details?["reason"]?.stringValue == "timeout" {
        throw WorkspaceError(
          .submissionUnknown, "Codex did not acknowledge the turn; it may still have started.",
          details: failure.details)
      }
      agents.sendFailed(threadId: ref.nativeSessionId, itemId: itemId)
      throw Self.openElsewhere(failure) ?? failure
    }
  }

  /// A `-32600` whose message begins with `words`. Codex's steer errors share the code, and its own
  /// clients tell them apart by the words; so does this (as `openElsewhere`, D-264).
  static func saysRpc(_ failure: WorkspaceError, _ words: String) -> Bool {
    failure.details?["rpcCode"]?.numberValue == -32600
      && failure.message.lowercased().hasPrefix(words.lowercased())
  }

  /// `thread/delete` (codex-cli 0.166.0). Method-not-found means this Codex has no delete; an error
  /// whose message says the thread is not found, or that Codex has no rollout of it (`no rollout found
  /// for thread id …`, its answer for a thread it keeps nothing of), means it is already gone. Any
  /// other error, an invalid params included, is thrown and the delete is tried again.
  public func deleteSession(_ ref: NativeSessionRef) async throws -> SessionDeletion {
    let server = try await ensureStarted()
    defer {
      loadedThreads.remove(ref.nativeSessionId)
      cancelPoll(threadId: ref.nativeSessionId)
    }
    if ref.importDirectory != nil {
      do {
        _ = try await ensureLoaded(ref, cwd: nil, server: server, requireIdle: true)
      } catch let error as WorkspaceError where error.code == .nativeSessionMissing {
        return .alreadyGone
      }
    } else {
      try await verifyAccount(ref, server: server)
    }
    do {
      _ = try await server.request("thread/delete", ["threadId": .string(ref.nativeSessionId)])
      return .deleted
    } catch {
      let failure = WorkspaceError.from(error)
      guard let code = failure.details?["rpcCode"]?.numberValue else { throw failure }
      if code == -32601 { return .unsupported }
      if Self.saysAlreadyGone(failure.message) { return .alreadyGone }
      throw failure
    }
  }

  /// Codex's words for a thread it has nothing of: "… not found", or "no rollout found for thread id …".
  /// Codex lets one process write a thread at a time (`~/.codex/thread-writer-locks`). When another
  /// holds it, Codex refuses with "thread <id> already has an active writer", under more than one
  /// RPC code, and its own clients match on the words; so does this. Nil for any other failure.
  static func openElsewhere(_ failure: WorkspaceError) -> WorkspaceError? {
    guard failure.details?["rpcCode"] != nil,
      failure.message.localizedCaseInsensitiveContains("already has an active writer")
    else { return nil }
    var details = failure.details?.objectValue ?? [:]
    details["reason"] = "native_session_busy"
    details["nativeMessage"] = .string(failure.message)
    return WorkspaceError(
      .protocolInvalid,
      "This Codex thread is open in another app, which holds it for writing. Close the thread there, or quit that app, then choose Check again. Nothing was sent.",
      details: .object(details))
  }

  static func saysAlreadyGone(_ message: String) -> Bool {
    message.localizedCaseInsensitiveContains("not found")
      || message.localizedCaseInsensitiveContains("no rollout found")
  }

  public func interrupt(_ ref: NativeSessionRef, turn: ActiveTurnRef) async throws -> StopReceipt {
    let server = try await ensureStarted()
    // Taken before the interrupt: Codex reports the turn completed right after answering it, and that
    // report drops the turn's commands here.
    let started = commandItems[turn.nativeTurnId] ?? []
    do {
      _ = try await server.request(
        "turn/interrupt",
        CodexProtocol.turnInterruptParams(threadId: ref.nativeSessionId, turnId: turn.nativeTurnId))
    } catch {
      throw WorkspaceError(
        .cancellationUnconfirmed, "Codex did not confirm the interrupt: \(WorkspaceError.from(error).message)"
      )
    }
    commandItems[turn.nativeTurnId] = nil
    await endCommands(started, threadId: ref.nativeSessionId, server: server)
    return StopReceipt(confirmed: true, outcome: nil)
  }

  /// Interrupts the current turn of every agent still open under this thread; their ends arrive as
  /// ordinary item events. An open agent with no turn to interrupt is closed `stopped` here. Nothing
  /// open sends nothing.
  public func stopOpenWork(_ ref: NativeSessionRef) async throws {
    let open = agents.openChildTurns(parentThreadId: ref.nativeSessionId)
    if !open.isEmpty {
      let server = try await ensureStarted()
      await interruptAgents(open, server: server)
    }
    let ended = agents.stopUnreachable(
      parentThreadId: ref.nativeSessionId, connectionId: connectionId, generation: loadedGeneration)
    for event in ended { eventContinuation.yield(event) }
    for agent in agents.closedByLastMessage { await resolveEndedAgent(agent, generation: loadedGeneration) }
  }

  private func interruptAgents(_ open: [(threadId: String, turnId: String)], server: CodexAppServer) async {
    for child in open {
      do {
        _ = try await server.request(
          "turn/interrupt", CodexProtocol.turnInterruptParams(threadId: child.threadId, turnId: child.turnId))
      } catch {
        logger.warning(
          "stopping agent \(child.threadId, privacy: .public) failed: \(String(describing: error), privacy: .public)"
        )
      }
    }
  }

  private func noteCommands(_ message: RpcMessage) {
    terminals.note(message) { agents.isAgentThread($0) }
    guard case .notification(let method, let params) = message else { return }
    switch method {
    case "item/started":
      guard params["item"]?["type"]?.stringValue == "commandExecution",
        let turnId = params["turnId"]?.stringValue, let itemId = params["item"]?["id"]?.stringValue
      else { return }
      commandItems[turnId, default: []].insert(itemId)
    case "turn/completed":
      if let turnId = params["turn"]?["id"]?.stringValue { commandItems[turnId] = nil }
    default:
      break
    }
  }

  /// A main thread's turn that completed (not interrupted) with commands still running: they are
  /// background terminals if the thread's list names them. Each one the list confirms is handed over and
  /// reported `started`, then the list is the snapshot (`reported: false` when it could not be read),
  /// all before the turn's own events. Responses do not travel on `server.inbound`, so the wait only holds
  /// later frames back. An interrupted turn's commands are ended by `interrupt` instead (D-267).
  private func discoverTerminals(_ message: RpcMessage, generation: Int) async {
    guard case .notification("turn/completed", let params) = message,
      let threadId = params["threadId"]?.stringValue, let turnId = params["turn"]?["id"]?.stringValue,
      params["turn"]?["status"]?.stringValue != "interrupted", !agents.isAgentThread(threadId)
    else { return }
    let unfinished = terminals.unfinished(turnId: turnId)
    guard !unfinished.isEmpty, let server else { return }
    let listed: [JSONValue]
    do {
      // The actor is free while this waits. A send meanwhile steers a turn Codex has completed and is
      // refused (`notSent`), which is harmless; an `interrupt` of this turn spares what is handed over
      // here (`endCommands`).
      let page = try await server.request(
        "thread/backgroundTerminals/list", ["threadId": .string(threadId)], timeout: .seconds(5))
      listed = page["data"]?.arrayValue ?? []
    } catch {
      logger.warning(
        "listing the terminals of \(threadId, privacy: .public) failed: \(String(describing: error), privacy: .public)"
      )
      eventContinuation.yield(
        .backgroundTaskSnapshot(
          connectionId: connectionId, nativeThreadId: threadId, adapterGeneration: generation, nativeIds: [],
          reported: false))
      return
    }
    var handedOver = false
    for entry in listed {
      guard let itemId = entry["itemId"]?.stringValue, let command = unfinished[itemId],
        let processId = entry["processId"]?.stringValue ?? command.processId
      else { continue }
      terminals.handOver(itemId: itemId, processId: processId)
      handedOver = true
      let report = CodexTerminalTracker.startedReport(
        itemId: itemId, processId: processId, turnId: turnId,
        command: entry["command"]?.stringValue ?? command.command,
        cwd: entry["cwd"]?.stringValue ?? command.cwd)
      eventContinuation.yield(
        .backgroundTaskReported(
          connectionId: connectionId, nativeThreadId: threadId, adapterGeneration: generation, report))
    }
    eventContinuation.yield(
      .backgroundTaskSnapshot(
        connectionId: connectionId, nativeThreadId: threadId, adapterGeneration: generation,
        nativeIds: tasksNamed(by: listed, threadId: threadId), reported: true))
    if handedOver { startPoll(threadId: threadId, listFirst: false) }
  }

  /// The thread's tasks among the items a list names, in its order. Any other item it names (a command
  /// of a running turn, a sub-agent's, one from before this process) is no task and is left out.
  private func tasksNamed(by listed: [JSONValue], threadId: String) -> [String] {
    let tasks = terminals.tasks(threadId: threadId)
    return listed.compactMap { $0["itemId"]?.stringValue }.filter { tasks[$0] != nil }
  }

  // MARK: - Membership

  /// Starts the thread's poll unless one runs. `listFirst` (after a `thread/resume`) lists before the
  /// first wait, and replaces a poll already running so the resume's list is never skipped.
  private func startPoll(threadId: String, listFirst: Bool) {
    guard !disposed, listFirst || polls[threadId] == nil else { return }
    polls.removeValue(forKey: threadId)?.task.cancel()
    pollToken += 1
    let token = pollToken
    polls[threadId] = (
      token,
      Task { [weak self] in
        await self?.pollTerminals(threadId: threadId, token: token, listFirst: listFirst)
      }
    )
  }

  /// Lists the thread's terminals every `terminalPoll` while it has a task, and reports each list as a
  /// snapshot. It ends when the thread has no task left, or when a list names none of them (each one
  /// vanished: the coordinator's grace ends its row, and its late `item/completed`, if one comes, still
  /// ends it here). A failed list is an unreported snapshot and the poll goes on. Cancelled at `.exited`,
  /// at `dispose` and when the thread is deleted; a cancelled poll yields nothing further.
  ///
  /// The poll clears its own entry (`token`) as it ends, in the same actor step as its last check, so a
  /// hand-over can never see an entry that is about to go and skip starting a poll. A task handed over
  /// while a list was in flight is not in that list, so a list that names none of the tasks ends the
  /// poll only when no task was handed over meanwhile.
  private func pollTerminals(threadId: String, token: Int, listFirst: Bool) async {
    defer { if polls[threadId]?.token == token { polls[threadId] = nil } }
    if listFirst {
      let before = Set(terminals.tasks(threadId: threadId).keys)
      if await listTerminals(threadId: threadId) == false, !handedOver(since: before, threadId: threadId) {
        return
      }
    }
    while !terminals.tasks(threadId: threadId).isEmpty {
      try? await Task.sleep(for: terminalPoll)
      guard !Task.isCancelled, !terminals.tasks(threadId: threadId).isEmpty else { return }
      let before = Set(terminals.tasks(threadId: threadId).keys)
      if await listTerminals(threadId: threadId) == false, !handedOver(since: before, threadId: threadId) {
        return
      }
    }
  }

  /// Whether the thread has a task that was not among `before`.
  private func handedOver(since before: Set<String>, threadId: String) -> Bool {
    !Set(terminals.tasks(threadId: threadId).keys).subtracting(before).isEmpty
  }

  /// One list of the thread's terminals, reported as a snapshot of its tasks. True when it named one of
  /// them, false when it named none, nil when it could not be read (an unreported snapshot) or the poll
  /// was cancelled (nothing reported).
  private func listTerminals(threadId: String) async -> Bool? {
    guard let server, !Task.isCancelled else { return nil }
    do {
      guard let listed = try await listAndReport(threadId: threadId, server: server) else { return nil }
      return !tasksNamed(by: listed, threadId: threadId).isEmpty
    } catch {
      logger.warning(
        "polling the terminals of \(threadId, privacy: .public) failed: \(String(describing: error), privacy: .public)"
      )
      return nil
    }
  }

  /// Lists the thread's terminals and reports the list as a snapshot of its tasks; the poll and Stop both
  /// come here. A list that could not be read is an unreported snapshot, and its error is thrown. Nil,
  /// with nothing reported, when the calling task was cancelled.
  private func listAndReport(threadId: String, server: CodexAppServer) async throws -> [JSONValue]? {
    let listed: [JSONValue]
    do {
      let page = try await server.request(
        "thread/backgroundTerminals/list", ["threadId": .string(threadId)], timeout: .seconds(5))
      listed = page["data"]?.arrayValue ?? []
    } catch {
      guard !Task.isCancelled else { return nil }
      eventContinuation.yield(
        .backgroundTaskSnapshot(
          connectionId: connectionId, nativeThreadId: threadId, adapterGeneration: loadedGeneration,
          nativeIds: [], reported: false))
      throw error
    }
    guard !Task.isCancelled else { return nil }
    let named = tasksNamed(by: listed, threadId: threadId)
    terminals.listed(threadId: threadId, itemIds: Set(named))
    eventContinuation.yield(
      .backgroundTaskSnapshot(
        connectionId: connectionId, nativeThreadId: threadId, adapterGeneration: loadedGeneration,
        nativeIds: named, reported: true))
    return listed
  }

  private func cancelPoll(threadId: String) {
    polls.removeValue(forKey: threadId)?.task.cancel()
  }

  private func cancelPolls() {
    for poll in polls.values { poll.task.cancel() }
    polls = [:]
  }

  /// A frame for a terminal handed over to the task table is the task's, not its old turn's: a late
  /// `item/completed` ends it (`ended`, and the tracker forgets it), and a late output delta is an
  /// `updated` report for the URL scan. Neither reaches the transcript. True when `message` was one.
  private func reportTaskFrame(_ message: RpcMessage, generation: Int) -> Bool {
    guard case .notification(let method, let params) = message, let threadId = params["threadId"]?.stringValue
    else { return false }
    let report: BackgroundTaskReport
    switch method {
    case "item/completed":
      guard let item = params["item"], item["type"]?.stringValue == "commandExecution",
        let itemId = item["id"]?.stringValue, terminals.isTask(itemId)
      else { return false }
      terminals.ended(itemId: itemId)
      report = CodexTerminalTracker.endedReport(itemId: itemId, item: item)
    case "item/commandExecution/outputDelta":
      guard let itemId = params["itemId"]?.stringValue, terminals.isTask(itemId) else { return false }
      guard let delta = params["delta"]?.stringValue, !delta.isEmpty else { return true }
      report = CodexTerminalTracker.outputReport(itemId: itemId, delta: delta)
    default:
      return false
    }
    eventContinuation.yield(
      .backgroundTaskReported(
        connectionId: connectionId, nativeThreadId: threadId, adapterGeneration: generation, report))
    return true
  }

  /// Codex 0.166 ends an interrupted turn but leaves its running commands alive as background
  /// terminals. End the ones this turn started; any an earlier turn left running are not touched. A
  /// Codex that refuses the requests (not offered, or not experimental) leaves the stop as it was.
  private func endCommands(_ started: Set<String>, threadId: String, server: CodexAppServer) async {
    guard !started.isEmpty else { return }
    guard
      let listed = try? await server.request(
        "thread/backgroundTerminals/list", ["threadId": .string(threadId)])
    else { return }
    for terminal in listed["data"]?.arrayValue ?? [] {
      // A command handed over as a task while the stop waited is the task's now: only its own Stop ends it.
      guard let itemId = terminal["itemId"]?.stringValue, started.contains(itemId), !terminals.isTask(itemId),
        let processId = terminal["processId"]?.stringValue
      else { continue }
      _ = try? await server.request(
        "thread/backgroundTerminals/terminate",
        ["threadId": .string(threadId), "processId": .string(processId)])
    }
  }

  /// Stops one terminal handed over as a task (the background tasks design, "Codex", Stop), with or
  /// without a turn running, since it does not go through one. The list comes first and is reported as a
  /// snapshot, as a poll's is; a terminal it no longer names is gone already, and the coordinator's grace
  /// ends its row. Otherwise `terminate` by the task's process id (`stopHandle`): its end arrives as the
  /// late `item/completed` (`reportTaskFrame`), and `terminated: false` (the process was gone) lists again
  /// and reports that at once. Anything Codex does not answer is `cancellationUnconfirmed`.
  public func stopBackgroundTask(_ ref: NativeSessionRef, nativeId: String, stopHandle: String?) async throws
  {
    let threadId = ref.nativeSessionId
    do {
      guard let stopHandle else {
        throw WorkspaceError(.protocolInvalid, "no process id is known for it")
      }
      let server = try await ensureStarted()
      _ = try await ensureLoaded(ref, cwd: nil, server: server)
      guard let listed = try await listAndReport(threadId: threadId, server: server) else {
        throw CancellationError()
      }
      guard listed.contains(where: { $0["itemId"]?.stringValue == nativeId }) else { return }
      let answer = try await server.request(
        "thread/backgroundTerminals/terminate",
        ["threadId": .string(threadId), "processId": .string(stopHandle)])
      if answer["terminated"]?.boolValue == false {
        _ = try? await listAndReport(threadId: threadId, server: server)
      }
    } catch {
      throw WorkspaceError(
        .cancellationUnconfirmed,
        "Codex did not confirm the stop of a background command: \(WorkspaceError.from(error).message)")
    }
  }

  public func respond(_ ref: RuntimeRequestRef, response: RuntimeResponse) async throws {
    if asyncQuestions.contains(ref.nativeRequestId) {
      throw WorkspaceError(
        .unsupportedCapability, "An async question is answered with a message, not a request response.")
    }
    guard let server else { throw WorkspaceError(.staleRuntimeRequest, "No Codex process is running.") }
    guard let pending = pendingRequests[ref.nativeRequestId], pending.generation == ref.adapterGeneration
    else {
      throw WorkspaceError(
        .staleRuntimeRequest,
        "Request \(ref.nativeRequestId) is no longer pending in the current Codex process.")
    }
    let body: JSONValue?
    switch (response, pending.method) {
    case (.decision(let decision), .some(let method)) where method.answerable && method != .userInput:
      body = CodexProtocol.approvalResponse(decision, legacy: method.isLegacy)
    case (.answers(let answers), .some(.userInput)):
      body = CodexProtocol.userInputResponse(answers)
    case (.decline, .some(let method)):
      body = CodexProtocol.declineResponse(method: method)
    case (.decline, .none):
      body = nil
    default:
      throw WorkspaceError(
        .protocolInvalid, "Response shape does not match request kind \(pending.rawMethod).")
    }
    if let body {
      try await server.respond(id: pending.id, result: body)
    } else {
      try await server.respondError(
        id: pending.id, code: -32601, message: "Declined by Personal Agent Workspace.")
    }
    pendingRequests[ref.nativeRequestId] = nil
  }

  public func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult {
    let server = try await ensureStarted()
    _ = try await ensureLoaded(ref, cwd: nil, server: server)
    let read = try await server.request(
      "thread/read", CodexProtocol.threadReadParams(threadId: ref.nativeSessionId))
    if read["thread"]?["status"]?["type"]?.stringValue == "active" {
      return ReconcileResult(snapshot: nil, activeTurnOutcome: .unknown)
    }
    let page = try await server.request(
      "thread/turns/list",
      ["threadId": .string(ref.nativeSessionId), "sortDirection": "desc", "limit": 1, "itemsView": "summary"])
    let last = page["data"]?.arrayValue?.first
    guard let turn, last?["id"]?.stringValue == turn.nativeTurnId else {
      return ReconcileResult(snapshot: nil, activeTurnOutcome: .unknown)
    }
    switch last?["status"]?.stringValue {
    case "completed": return ReconcileResult(snapshot: nil, activeTurnOutcome: .known(.completed))
    case "interrupted": return ReconcileResult(snapshot: nil, activeTurnOutcome: .known(.cancelled))
    case "failed": return ReconcileResult(snapshot: nil, activeTurnOutcome: .known(.failed))
    default: return ReconcileResult(snapshot: nil, activeTurnOutcome: .unknown)
    }
  }

  public nonisolated func events() -> AsyncStream<AdapterEvent> { eventStream }

  /// Final: the app server stops, and every later call refuses instead of starting another. While a
  /// task is open app-server gets `shutdownGrace` to end its terminals and leave (it ends them when its
  /// stdin closes and sends nothing for them); if it has to be terminated, `forcedExitWithTasks` says
  /// so, and what its terminals did is unknown. A terminal the thread's latest list no longer named
  /// is not waited for: its row ends by the coordinator's grace.
  public func dispose() async {
    disposed = true
    cancelPolls()
    let withTasks = terminals.hasTasks
    let leftByItself = await server?.close(grace: withTasks ? shutdownGrace : .seconds(2)) ?? true
    if withTasks && !leftByItself { forcedExitWithTasks = true }
    server = nil
  }
}
