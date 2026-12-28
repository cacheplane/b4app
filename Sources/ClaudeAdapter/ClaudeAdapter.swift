import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import os

/// Claude Code adapter over the CLI's stream-json protocol (spec section 8, decision D-002). One
/// `claude` process per native session (D-015); every control request gets exactly one answer.
public actor ClaudeAdapter: AgentAdapter, LoginCapable, CommandListing, SessionDiscovering, SessionPreviewing
{
  public nonisolated let kind = ConnectionKind.claude
  public nonisolated let connectionId: String
  public var autoDeclineUnsupported = true

  private struct PendingRequest {
    var sessionId: String
    var subtype: String
    var toolName: String?
    var toolUseId: String
    var input: JSONValue
    /// The allow rules "Allow for session" sends back; empty when the request suggested none.
    var sessionRules: [JSONValue] = []
    var generation: Int
  }

  private enum Ack: Sendable { case acknowledged, exited(String), timedOut }

  /// The model, permission mode, and extra directories a session's process runs with.
  private struct Settings: Equatable {
    var model: String?
    var permission: String?
    var directories: [String]
  }

  private let executablePath: String?
  private let environment: [String: String]
  private let clientVersion: String
  private let managedSettingsPath: String
  private var sessions: [String: ClaudeSession] = [:]
  /// Per live session, what its process was launched with, then each setting as Claude Code accepted a
  /// change to it (`settle`). A refused change is not recorded, so the next send asks again.
  private var applied: [String: Settings] = [:]
  /// Set by `dispose()`, for good: no `claude` process is started after it.
  private var disposed = false
  private var trackers: [String: ClaudeTurnTracker] = [:]
  private var pumps: [String: Task<Void, Never>] = [:]
  private var pendingRequests: [String: PendingRequest] = [:]
  /// Per session, the send waiting for its acknowledgement: its uuid and the waiting `sendTurn`.
  private var ackWaiters: [String: (uuid: String, continuation: CheckedContinuation<Ack, Never>)] = [:]
  /// Per session, the timer that releases a completed agent's held closes when no wake-up turn comes.
  /// One timer covers the whole held set, armed at the first close held: a close held later may wait
  /// less than the full window. `extended` once the wake-up's `init` has re-armed it at `holdCap`.
  private var holdReleases: [String: (token: UUID, task: Task<Void, Never>, extended: Bool)] = [:]
  /// How long a completed agent's close waits for the wake-up turn (the spec's "When the phone is told").
  static let holdLimit: Duration = .seconds(2)
  /// How long it waits, at most, once the wake-up's `init` has come: its first frame follows the API's
  /// time to first byte, which can pass `holdLimit`.
  static let holdCap: Duration = .seconds(30)
  /// Per session, the wait after Stop's interrupt for the notifications of the agents open at the Stop
  /// (`agents`); when it runs out, those still open are closed `stopped`.
  private var stopWaits: [String: (token: UUID, task: Task<Void, Never>, agents: [String])] = [:]
  /// How long Stop waits for the agents' notifications. Internal, so a test can shorten it.
  var stopWait: Duration = .seconds(10)

  /// Shorten (or lengthen) Stop's wait for the agents' notifications, for tests.
  func setStopWait(_ limit: Duration) { stopWait = limit }

  /// The session's background shells reported and not ended, for tests.
  func openShellTaskIds(sessionId id: String) -> [String] { trackers[id]?.openShellTaskIds ?? [] }
  private var generation = 0
  private var scope: String?
  private var projectsDirectory: String?
  private let eventStream: AsyncStream<AdapterEvent>
  private let eventContinuation: AsyncStream<AdapterEvent>.Continuation
  private let logger = Logger(subsystem: "com.cacheplane.b4app", category: "claude.adapter")

  public init(
    connectionId: String, executablePath: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment, clientVersion: String = "0.0.0",
    managedSettingsPath: String? = nil
  ) {
    self.managedSettingsPath = managedSettingsPath ?? ClaudeBypassPolicy.managedSettingsPath
    self.connectionId = connectionId
    self.executablePath = executablePath
    self.environment = environment
    self.clientVersion = clientVersion
    (eventStream, eventContinuation) = AsyncStream<AdapterEvent>.makeStream()
  }

  public init(connection: Connection, environment: [String: String], clientVersion: String) {
    self.init(
      connectionId: connection.id, executablePath: connection.target.isEmpty ? nil : connection.target,
      environment: environment, clientVersion: clientVersion)
  }

  // MARK: - Executable and account

  private func locate() throws -> String {
    if disposed { throw Self.disposedError }
    guard let found = ExecutableLocator.find("claude", explicitPath: executablePath, environment: environment)
    else {
      throw WorkspaceError(.missingExecutable, "Claude Code not found. \(ClaudeInspector.installGuidance)")
    }
    return found.path
  }

  /// Read `claude auth status --json` through the session executable and environment. Throws when
  /// the Mac is signed out or an inherited API key would switch billing mode.
  @discardableResult
  private func ensureAccount(checking ref: NativeSessionRef? = nil) async throws -> String {
    // An inspection sets the scope and not the projects folder; history needs both.
    if ref == nil, let scope, projectsDirectory != nil { return scope }
    let path = try locate()
    let read = await ClaudeAuth.readStatus(executable: path, environment: environment)
    guard let status = read.status else {
      throw WorkspaceError(
        .incompatibleVersion, "`claude auth status --json` did not return the expected shape.")
    }
    let assessment = ClaudeAuth.assess(status, environment: environment)
    if let error = assessment.error {
      throw WorkspaceError(error.code, assessment.message, details: error.details)
    }
    try ref?.checkImportScope(assessment.nativeScope)
    projectsDirectory = status.projectsDirectory
    scope = assessment.nativeScope ?? status.email ?? "claude"
    return scope!
  }

  public func previewSession(_ ref: NativeSessionRef) async throws -> ThreadPreview.Result {
    try await ClaudeSessionDiscovery.preview(executable: locate(), environment: environment, ref: ref)
  }

  public func discoverSessions(expectedScope: String) async throws -> NativeSessionPage {
    try await ClaudeSessionDiscovery.discover(
      executable: locate(), environment: environment, expectedScope: expectedScope)
  }

  public func inspectConnection() async throws -> ConnectionInspection {
    var inspection = await ClaudeInspector.inspect(explicitPath: executablePath, environment: environment)
    if inspection.status == .ready, inspection.authStatus == .authenticated {
      scope = inspection.nativeScope
      inspection.capabilities = Self.capabilities
      inspection.models = ClaudeInspector.models(for: inspection.version)
    } else {
      scope = nil
    }
    return inspection
  }

  /// Start Claude Code in an empty folder, read the commands its handshake reports, and close it.
  /// No message is sent, so no transcript is written and nothing is inferred; the session-start
  /// hooks the owner configured do run.
  public func readCommands() async throws -> [RuntimeCommand] {
    let path = try locate()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
      "b4app-claude-commands-\(UUID().uuidString.lowercased())", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = ClaudeSession(
      options: ClaudeSession.Options(
        executablePath: path, environment: environment, workingDirectory: folder.path,
        sessionId: UUID().uuidString.lowercased(), resume: false, clientVersion: clientVersion))
    do {
      try await session.start()
    } catch {
      await session.close()
      throw error
    }
    let commands = await session.commands
    await session.close()
    return commands
  }

  static let capabilities: Capabilities = [
    .streaming: .supported, .nativeResume: .supported, .historyRetrieval: .supported,
    .explicitInterruption: .supported, .reconnect: .unverified, .permissionDecisions: .supported,
    .userQuestions: .supported, .modelSelection: .supported,
  ]

  // MARK: - Sessions

  /// A permission id Claude Code knows, else nil: a value synced from another device reaches the
  /// adapter unvalidated, and an unknown one leaves Claude Code's own setting in place.
  static func permissionMode(_ id: String?) -> String? {
    guard let id, RuntimeOptions.permissions(for: .claude).contains(where: { $0.id == id }) else {
      return nil
    }
    return id
  }

  private func startSession(
    id: String, workingDirectory: String, resume: Bool, settings: Settings,
    importedTasks: ClaudeTaskFold? = nil
  ) async throws -> ClaudeSession {
    let path = try locate()
    generation += 1
    let session = ClaudeSession(
      options: ClaudeSession.Options(
        executablePath: path, environment: environment, workingDirectory: workingDirectory, sessionId: id,
        resume: resume, clientVersion: clientVersion, model: settings.model,
        permissionMode: settings.permission,
        allowBypass: ClaudeBypassPolicy.allowsBypass(
          workingDirectory: workingDirectory, environment: environment,
          managedSettingsPath: managedSettingsPath)))
    do {
      try await session.start()
      if !settings.directories.isEmpty {
        do {
          try await applyDirectories(
            settings.directories, replacing: [], workingDirectory: workingDirectory, on: session)
        } catch {
          await session.close()
          throw error
        }
      }
    } catch {
      let failure = WorkspaceError.from(error)
      let stderr = failure.details?["stderr"]?.stringValue ?? ""
      if resume, stderr.contains("No conversation found") {
        throw WorkspaceError(
          .nativeSessionMissing,
          "Claude Code has no transcript for session \(id). The cached transcript stays; start a new thread to continue.",
          details: failure.details)
      }
      throw failure
    }
    // The task list lives for the session and the tracker does not: a session started again reads the
    // list back from its transcript, so a later update finds the tasks an earlier process made. The
    // read and the fold run off this actor, so its other sessions are not held meanwhile (D-246).
    // Only a history read or a new session learns the projects folder from Claude Code, and a
    // coordinator started again sends a turn before either: then it is where Claude Code keeps it
    // by default (D-247).
    let transcripts = projectsDirectory ?? Self.projectsRoot(environment: environment)
    // A bound resume already folded its verified transcript. Never search for its id a second time.
    var seeded = importedTasks
    if resume, seeded == nil { seeded = await Self.seededTasks(sessionId: id, under: transcripts) }
    // A dispose while this session was starting owns the adapter now: the process does not outlive it.
    if disposed {
      await session.close()
      throw Self.disposedError
    }
    sessions[id] = session
    applied[id] = settings
    // What this session can run; the coordinator keeps the list on the connection.
    let commands = await session.commands
    if !commands.isEmpty {
      eventContinuation.yield(
        AdapterEvent(
          kind: .commandsChanged, connectionId: connectionId, adapterGeneration: generation,
          payload: ["commands": (try? JSONValue(encoding: commands)) ?? []]))
    }
    var tracker = ClaudeTurnTracker(connectionId: connectionId, sessionId: id, generation: generation)
    if let seeded { tracker.seedTasks(seeded) }
    trackers[id] = tracker
    pumps[id] = Task { [weak self] in
      for await inbound in session.inbound {
        guard let self else { return }
        await self.handle(inbound, sessionId: id)
      }
    }
    return session
  }

  private func handle(_ inbound: ClaudeSession.Inbound, sessionId id: String) async {
    guard var tracker = trackers[id] else { return }
    switch inbound {
    case .frame(let frame):
      let events = tracker.translate(frame)
      trackers[id] = tracker
      // The send's turn has begun (or ended) by the tracker's reckoning; an `init` alone is not that.
      if let waiter = ackWaiters[id], Self.acknowledges(tracker, uuid: waiter.uuid) {
        ackWaiters.removeValue(forKey: id)?.continuation.resume(returning: .acknowledged)
      }
      emit(events, sessionId: id)
      scheduleHoldRelease(sessionId: id)
      if case .controlRequest(let request) = frame {
        let (_, answerable) = ClaudeTurnTracker.requestKind(
          subtype: request.subtype, toolName: request.toolName)
        pendingRequests[request.requestId] = PendingRequest(
          sessionId: id, subtype: request.subtype, toolName: request.toolName,
          toolUseId: request.toolUseId ?? "", input: request.input,
          sessionRules: ClaudeTurnTracker.sessionRules(request: request.request),
          generation: tracker.generation)
        if autoDeclineUnsupported, !answerable {
          await autoDecline(requestId: request.requestId, sessionId: id, generation: tracker.generation)
        }
      }
      if case .controlCancel(let requestId) = frame { pendingRequests[requestId] = nil }
    case .exited(let status, let tail):
      let events = tracker.processExited(status: String(describing: status))
      // The session's requests expire with it (the coordinator's exit handling): none is resolved here.
      for event in events { eventContinuation.yield(event) }
      ackWaiters.removeValue(forKey: id)?.continuation.resume(returning: .exited(tail))
      holdReleases.removeValue(forKey: id)?.task.cancel()
      stopWaits.removeValue(forKey: id)?.task.cancel()
      pendingRequests = pendingRequests.filter { $0.value.sessionId != id }
      sessions[id] = nil
      applied[id] = nil
      trackers[id] = nil
      pumps[id] = nil
    }
  }

  /// Whether the send `uuid` waits no longer: its turn has begun, or it is no longer the pending send (its
  /// replayed frame came, or its turn finished first).
  private static func acknowledges(_ tracker: ClaudeTurnTracker, uuid: String) -> Bool {
    tracker.pendingSendUuid != uuid || tracker.sendAcknowledged
  }

  /// Publish a session's events. An agent's end resolves the requests its steps left open: the agent will
  /// never use their answers (the spec's "An agent's life").
  private func emit(_ events: [AdapterEvent], sessionId id: String) {
    for event in events {
      eventContinuation.yield(event)
      guard event.kind == .toolCompleted, let item = event.payload["item"], item["agent"]?.boolValue == true,
        let status = item["status"]?.stringValue, status != "inProgress",
        let agent = event.nativeIds["itemId"]
      else { continue }
      resolveRequests(ofAgent: agent, sessionId: id)
    }
  }

  private func resolveRequests(ofAgent agent: String, sessionId id: String) {
    guard let tracker = trackers[id] else { return }
    let ended = pendingRequests.filter { _, pending in
      pending.sessionId == id && !pending.toolUseId.isEmpty
        && tracker.toolUse(pending.toolUseId, runsUnder: agent)
    }
    for (requestId, pending) in ended.sorted(by: { $0.key < $1.key }) {
      pendingRequests[requestId] = nil
      eventContinuation.yield(
        AdapterEvent(
          kind: .runtimeRequestResolved, connectionId: connectionId,
          nativeIds: ["threadId": id, "requestId": requestId], adapterGeneration: pending.generation,
          payload: ["source": "agent_ended", "method": .string(pending.subtype)]))
    }
  }

  /// Start the hold's timer when the tracker holds a completed agent's close, and drop it once nothing is
  /// held (the wake-up turn released it). Once the wake-up's `init` has come (`holdExtended`), the 2 s
  /// timer is replaced by one of `holdCap`: the closes then wait for the turn's first frame or result.
  private func scheduleHoldRelease(sessionId id: String) {
    guard let tracker = trackers[id], tracker.hasHeldCloses else {
      holdReleases.removeValue(forKey: id)?.task.cancel()
      return
    }
    let extended = tracker.holdExtended
    if let running = holdReleases[id] {
      guard extended, !running.extended else { return }
      running.task.cancel()
    }
    let token = UUID()
    let generation = tracker.generation
    let limit = extended ? Self.holdCap : Self.holdLimit
    let task = Task { [weak self] in
      guard (try? await Task.sleep(for: limit)) != nil else { return }
      await self?.releaseHeldCloses(sessionId: id, generation: generation, token: token)
    }
    holdReleases[id] = (token, task, extended)
  }

  /// The hold's time is up: the held closes go out, unless the session's process is gone or another.
  private func releaseHeldCloses(sessionId id: String, generation: Int, token: UUID) {
    guard holdReleases[id]?.token == token else { return }
    holdReleases[id] = nil
    guard var tracker = trackers[id], tracker.generation == generation else { return }
    let events = tracker.releaseHeldCloses()
    trackers[id] = tracker
    emit(events, sessionId: id)
  }

  /// Stop the session's process and start it again on the same conversation (`--resume`) with new
  /// launch flags. A deliberate stop between turns: its exit is not reported as the runtime exiting.
  private func restart(
    id: String, workingDirectory: String, settings: Settings, importedTasks: ClaudeTaskFold?
  ) async throws -> ClaudeSession {
    let old = sessions.removeValue(forKey: id)
    let pump = pumps.removeValue(forKey: id)
    // The process's agents and shells die with it, and no exit is reported for a restart: their rows
    // close here, the shells' as stopped by b4app (`runtimeStopped`).
    if var tracker = trackers[id] {
      let closes =
        tracker.closeOpenAgents(status: "stopped") + tracker.endShellTasks(endReason: "runtimeStopped")
      trackers[id] = tracker
      emit(closes, sessionId: id)
    }
    holdReleases.removeValue(forKey: id)?.task.cancel()
    stopWaits.removeValue(forKey: id)?.task.cancel()
    trackers[id] = nil
    applied[id] = nil
    pendingRequests = pendingRequests.filter { $0.value.sessionId != id }
    await old?.close()
    // The old process's last frames and its exit are handled (and dropped) before the new one registers.
    await pump?.value
    return try await startSession(
      id: id, workingDirectory: workingDirectory, resume: true, settings: settings,
      importedTasks: importedTasks)
  }

  /// A path as both sides of the folder confirmation spell it: standardised, symlinks resolved.
  private static func normalised(_ path: String) -> String {
    URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
  }

  /// Whether `path` is `root` or inside it.
  private static func isInside(_ path: String, _ root: String) -> Bool {
    root == "/" || path == root || path.hasPrefix(root + "/")
  }

  /// Send the whole folder list (`apply_flag_settings`) and confirm it with `list_permission_rules`. A
  /// restart would not help (nothing passes `--add-dir`), so a failure is never a restart cause, and it
  /// names no path: the error crosses the relay, and Claude Code's own text goes to the log only. A wanted
  /// folder is present when it, or an ancestor of it, is listed, or it is the session's working folder or
  /// inside it. Folders of `previous` that stay listed are logged, never thrown.
  private func applyDirectories(
    _ wanted: [String], replacing previous: [String], workingDirectory: String, on session: ClaudeSession
  ) async throws {
    try await refusal("apply_flag_settings") { try await session.applyDirectories(wanted) }
    var listedPaths: [String] = []
    try await refusal("list_permission_rules") { listedPaths = try await session.workspaceDirectories() }
    let listed = listedPaths.map(Self.normalised)
    let cwd = Self.normalised(workingDirectory)
    let missing = wanted.map(Self.normalised).filter { folder in
      !Self.isInside(folder, cwd) && !listed.contains { Self.isInside(folder, $0) }
    }
    let kept = Set(previous.map(Self.normalised)).subtracting(wanted.map(Self.normalised)).filter {
      listed.contains($0)
    }
    if !kept.isEmpty {
      logger.warning("\(kept.count, privacy: .public) removed folder(s) are still listed by Claude Code")
    }
    guard missing.isEmpty else {
      throw WorkspaceError(
        .unsupportedCapability, "Claude Code did not take this thread's folders.",
        details: ["control": "apply_flag_settings", "missing": .number(Double(missing.count))])
    }
  }

  /// Run a folder control request. A refusal (`control_response` error) becomes fixed text with the control
  /// and Claude Code's error code only (the error crosses the relay); its own text goes to the log. A
  /// timeout or an exit keeps its own error.
  private func refusal(_ control: String, _ request: () async throws -> Void) async throws {
    do {
      try await request()
    } catch {
      let failure = WorkspaceError.from(error)
      guard Self.isRefusal(failure) else { throw failure }
      logger.warning("\(control, privacy: .public) refused: \(failure.message, privacy: .private)")
      var details: [String: JSONValue] = ["control": .string(control)]
      if let code = failure.details?["errorCode"] { details["errorCode"] = code }
      // No code: an older Claude Code that does not know the request.
      let text =
        failure.details?["errorCode"] == nil
        ? "Claude Code refused this thread's folders. Update Claude Code to 2.1.282 or later."
        : "Claude Code refused this thread's folders."
      throw WorkspaceError(.unsupportedCapability, text, details: .object(details))
    }
  }

  /// For a live session, the mode Claude Code last reported and the mode the adapter holds as applied;
  /// nil when no process is live. Internal: the live checks read it (D-313).
  func permissionModes(sessionId id: String) async -> (reported: String?, applied: String?)? {
    guard let live = sessions[id], await live.isRunning, let current = applied[id] else { return nil }
    return (await live.reportedPermissionMode, current.permission)
  }

  /// Bring the live process to `wanted`: model, folders, permission, in that order, each only when it
  /// differs from what was applied, each recorded as it succeeds. Returns a restart cause when Claude
  /// Code refused one of them and a launch with `wanted` as flags would apply it; nil when the process
  /// now runs as wanted or no process is live. Throws what a restart would not fix. `workingDirectory`
  /// is the send's, for the folder confirmation (a folder inside it counts as listed).
  private func settle(id: String, wanted: Settings, workingDirectory: String) async throws -> String? {
    guard let live = sessions[id], await live.isRunning, var current = applied[id] else { return nil }
    // Claude Code changes its own mode (an approved ExitPlanMode leaves plan): what was applied follows
    // what it reports, so a send still in the old mode asks for it again (D-313). A permission left to
    // Claude Code's settings (nil) has nothing to drift from.
    if current.permission != nil, let reported = await live.reportedPermissionMode,
      reported != current.permission
    {
      logger.info(
        "Claude Code moved itself from \(current.permission ?? "", privacy: .public) to \(reported, privacy: .public)"
      )
      applied[id]?.permission = reported
      current.permission = reported
    }
    if wanted.model != current.model {
      if let cause = try await ask("set_model", { try await live.setModel(wanted.model) }) { return cause }
      applied[id]?.model = wanted.model
    }
    if Set(wanted.directories) != Set(current.directories) {
      // A folder refusal is never a restart cause: nothing passes `--add-dir`.
      try await applyDirectories(
        wanted.directories, replacing: current.directories, workingDirectory: workingDirectory, on: live)
      applied[id]?.directories = wanted.directories
    }
    if wanted.permission != current.permission {
      if let mode = wanted.permission {
        var echoed: String?
        if let cause = try await ask(
          "set_permission_mode", { echoed = try await live.setPermissionMode(mode) })
        {
          return cause
        }
        applied[id]?.permission = echoed ?? mode
      } else {
        // Cleared: back to the mode the settings name, else Claude Code's own "default".
        var fallback = "default"
        if let cause = try await ask(
          "get_settings",
          {
            let answer = try await live.getSettings()
            fallback = answer["effective"]?["permissions"]?["defaultMode"]?.stringValue ?? "default"
          })
        {
          return cause
        }
        if let cause = try await ask("set_permission_mode", { try await live.setPermissionMode(fallback) }) {
          return cause
        }
        applied[id]?.permission = nil
      }
    }
    return nil
  }

  /// Run one of `settle`'s control requests. Nil when Claude Code took it; a restart cause when it refused
  /// it and a launch would apply it. Any other refusal is thrown `unsupportedCapability` with the control
  /// and Claude Code's error code; a timeout or an exit (`endpointUnavailable`) is rethrown unchanged.
  private func ask(_ control: String, _ request: () async throws -> Void) async throws -> String? {
    do {
      try await request()
      return nil
    } catch {
      let failure = WorkspaceError.from(error)
      guard Self.isRefusal(failure) else { throw failure }
      if let cause = Self.restartCause(control: control, refusal: failure) {
        logger.info("\(control, privacy: .public) refused (\(cause, privacy: .public)): a restart applies it")
        return cause
      }
      let code = failure.details?["errorCode"]?.stringValue
      var details: [String: JSONValue] = ["control": .string(control)]
      if let code { details["errorCode"] = .string(code) }
      if code == "bypass_disabled" || code == "bypass_restricted" {
        details["reason"] = "bypass_unavailable"
        throw WorkspaceError(
          .unsupportedCapability, "Claude Code's settings do not allow Bypass permissions here.",
          details: .object(details))
      }
      // Claude Code's own text crosses the relay only for the controls whose text is about the request
      // itself; `get_settings` reads the settings files, so its text goes to the private log only.
      if control == "get_settings" {
        logger.warning("get_settings refused: \(failure.message, privacy: .private)")
        throw WorkspaceError(
          .unsupportedCapability, "Claude Code refused to report its settings.", details: .object(details))
      }
      throw WorkspaceError(
        .unsupportedCapability, "Claude Code refused \(control): \(failure.message)",
        details: .object(details))
    }
  }

  /// Whether `failure` is Claude Code's `control_response` error (`ClaudeSession.dispatch`), not a
  /// timeout or an exit.
  private static func isRefusal(_ failure: WorkspaceError) -> Bool {
    failure.code == .internalError && failure.details?["refused"] == true
  }

  /// Why only a fresh launch can apply what a refused request asked for; nil when a launch would be
  /// refused too. `bypass_not_launched` for that code; "<control>_refused" for a refusal of `set_model`,
  /// `set_permission_mode` or `get_settings` that carries no `error_code` (the shape of a subtype a
  /// Claude Code does not know); nil for every other code and every other control.
  static func restartCause(control: String, refusal: WorkspaceError) -> String? {
    switch refusal.details?["errorCode"]?.stringValue {
    case "bypass_not_launched": "bypass_not_launched"
    case nil where ["set_model", "set_permission_mode", "get_settings"].contains(control):
      "\(control)_refused"
    default: nil
    }
  }

  private func autoDecline(requestId: String, sessionId: String, generation: Int) async {
    guard let pending = pendingRequests.removeValue(forKey: requestId), let session = sessions[sessionId]
    else {
      return
    }
    do {
      if pending.subtype == "elicitation" {
        try await session.send(try ClaudeStream.elicitationDecline(requestId: requestId))
      } else {
        try await session.send(
          try ClaudeStream.controlErrorResponse(
            requestId: requestId, message: "\(pending.subtype) is not supported by Personal Agent Workspace.")
        )
      }
    } catch {
      logger.warning(
        "auto-decline of \(pending.subtype, privacy: .public) failed: \(String(describing: error), privacy: .public)"
      )
    }
    eventContinuation.yield(
      AdapterEvent(
        kind: .runtimeRequestResolved, connectionId: connectionId,
        nativeIds: ["threadId": sessionId, "requestId": requestId], adapterGeneration: generation,
        payload: ["source": "auto_decline", "autoDeclined": true, "method": .string(pending.subtype)]))
  }

  // MARK: - AgentAdapter

  public func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef {
    let scope = try await ensureAccount()
    let directory = input.workingDirectory ?? NSHomeDirectory()
    let id = UUID().uuidString.lowercased()
    let settings = Settings(
      model: input.model, permission: Self.permissionMode(input.permission),
      directories: input.additionalDirectories)
    _ = try await startSession(id: id, workingDirectory: directory, resume: false, settings: settings)
    return NativeSessionRef(nativeSessionId: id, nativeScope: scope)
  }

  public func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt {
    let id = ref.nativeSessionId
    let directory = input.workingDirectory ?? ref.importDirectory ?? NSHomeDirectory()
    try ref.checkImportDirectory(directory)
    let imported = ref.importDirectory == nil ? nil : try await importedSource(ref)
    let wanted = Self.settings(input)
    let session: ClaudeSession
    if let live = sessions[id], await live.isRunning, applied[id] != nil {
      if let cause = try await settle(id: id, wanted: wanted, workingDirectory: directory) {
        // Reached without consent only when the process changed since `admitSend`.
        guard input.allowRestart else { throw restartRequired(id, cause: cause) }
        session = try await restart(
          id: id, workingDirectory: directory, settings: wanted, importedTasks: imported?.tasks)
      } else {
        session = live
      }
    } else {
      session = try await startSession(
        id: id, workingDirectory: directory, resume: true, settings: wanted, importedTasks: imported?.tasks)
    }
    let turnUuid = UUID().uuidString.lowercased()
    trackers[id]?.beginTurn(uuid: turnUuid)
    let generation = trackers[id]?.generation
    try await session.send(try ClaudeStream.userMessage(text: input.text, uuid: turnUuid))
    let ack: Ack = await withCheckedContinuation { continuation in
      // Frames handled while the send was written may already have settled it.
      guard let tracker = trackers[id], tracker.generation == generation else {
        continuation.resume(returning: .exited(""))
        return
      }
      if Self.acknowledges(tracker, uuid: turnUuid) {
        continuation.resume(returning: .acknowledged)
        return
      }
      // A send still waiting on this session is overwritten: it is told it timed out, never left hanging.
      ackWaiters.removeValue(forKey: id)?.continuation.resume(returning: .timedOut)
      ackWaiters[id] = (turnUuid, continuation)
      Task {
        try? await Task.sleep(for: .seconds(30))
        self.timeOutAck(sessionId: id, uuid: turnUuid)
      }
    }
    switch ack {
    case .acknowledged:
      return SubmissionReceipt(nativeTurnId: turnUuid, acknowledged: true)
    case .exited(let tail):
      throw WorkspaceError(
        .endpointUnavailable,
        "claude exited before accepting the turn.\(tail.isEmpty ? "" : " \(tail.suffix(300))")",
        details: ["turnUuid": .string(turnUuid)])
    case .timedOut:
      throw WorkspaceError(
        .submissionUnknown,
        "Claude Code did not acknowledge the turn within 30 s; it may still have started.",
        details: ["turnUuid": .string(turnUuid)])
    }
  }

  public nonisolated var canSteer: Bool { true }

  /// A message sent during a turn: written to the live process under the item's id as its uuid, as a
  /// send is, with no restart and no wait. Claude Code decides what becomes of it, and the tracker reads
  /// that from its replay (`noteSteer`): an item of the running turn, or a sent turn of its own. The
  /// pending send and its acknowledgement are left alone.
  public func steer(_ ref: NativeSessionRef, turn: ActiveTurnRef, text: String, itemId: String) async throws {
    if ref.importDirectory != nil { _ = try await checkedProjects(ref) }
    let id = ref.nativeSessionId
    guard let session = sessions[id], await session.isRunning, trackers[id] != nil else {
      throw WorkspaceError(.endpointUnavailable, "No Claude process is running for this thread.")
    }
    // Noted before the write: the replay can be handled while the write is awaited.
    trackers[id]?.noteSteer(uuid: itemId)
    do {
      try await session.send(try ClaudeStream.userMessage(text: text, uuid: itemId))
    } catch {
      trackers[id]?.forgetSteer(uuid: itemId)
      throw error
    }
  }

  private func timeOutAck(sessionId id: String, uuid: String) {
    guard ackWaiters[id]?.uuid == uuid else { return }
    ackWaiters.removeValue(forKey: id)?.continuation.resume(returning: .timedOut)
  }

  /// The settings a send asks for.
  private static func settings(_ input: TurnInput) -> Settings {
    Settings(
      model: input.model, permission: permissionMode(input.permission),
      directories: input.additionalDirectories)
  }

  /// The refusal of a send that only a restart can serve, and what that restart would end: the open
  /// agents and background commands (`reason` `restart_required`, the restart's cause, the counts). The
  /// owner's consent (`allowRestart`) takes the restart.
  private func restartRequired(_ id: String, cause: String) -> WorkspaceError {
    let (agents, commands) = trackers[id]?.openWorkCounts ?? (0, 0)
    return WorkspaceError(
      .protocolInvalid, Self.restartMessage(agents: agents, commands: commands),
      details: [
        "reason": "restart_required", "restartCause": .string(cause),
        "openWork": .number(Double(agents + commands)), "agents": .number(Double(agents)),
        "commands": .number(Double(commands)),
      ])
  }

  /// What a restart's refusal says: that Claude Code has to restart, and what the restart ends.
  static func restartMessage(agents: Int, commands: Int) -> String {
    let lead = "Claude Code has to restart to apply this thread's settings."
    let what: String
    switch (agents, commands) {
    case (0, 0):
      return "\(lead) The conversation carries on; anything allowed for the session is asked again."
    case (1, 0): what = "agent"
    case (_, 0): what = "\(agents) agents"
    case (0, 1): what = "background command"
    case (0, _): what = "\(commands) background commands"
    default: what = "\(agents + commands) background tasks"
    }
    return "\(lead) That ends the \(what) still running."
  }

  /// A send that needs a restart is refused without the owner's consent; with it, the send is admitted
  /// and `sendTurn` restarts (nothing restarts here: the turn row does not exist yet).
  public func admitSend(_ ref: NativeSessionRef, input: TurnInput) async throws {
    let id = ref.nativeSessionId
    let wanted = Self.settings(input)
    let directory = input.workingDirectory ?? NSHomeDirectory()
    if let cause = try await settle(id: id, wanted: wanted, workingDirectory: directory), !input.allowRestart
    {
      throw restartRequired(id, cause: cause)
    }
  }

  /// The same `interrupt` control request as Stop: Claude Code kills its background agents, and their rows
  /// close through their notifications. The interrupt spares background shells, as the owner's rule wants
  /// (the turn's Stop spares tasks; each has its own Stop, `stopBackgroundTask`), so only open agents call
  /// for it. Nothing open (or no process): nothing is sent. The interrupt is
  /// marked on the tracker only while a turn runs, so a later turn is never taken for a stopped one. A
  /// notification can be lost (or its `task_started` never seen): `stopWait` after the interrupt, every
  /// agent that was open at the Stop and still is is closed `stopped`, so the open work cannot outlive
  /// the stop; an agent launched after the Stop is not touched.
  public func stopOpenWork(_ ref: NativeSessionRef) async throws {
    let id = ref.nativeSessionId
    guard let session = sessions[id], await session.isRunning, let tracker = trackers[id],
      !tracker.openAgentIds.isEmpty
    else { return }
    // The agents open at the Stop, taken before the interrupt goes out: while it is awaited the actor
    // handles the process's frames, and an agent launched meanwhile is not the Stop's to close.
    let agents = tracker.openAgentIds
    let generation = tracker.generation
    if tracker.activeTurnUuid != nil { trackers[id]?.markInterruptRequested() }
    // `cancel_queued` cancels a steered message Claude Code has not taken.
    trackers[id]?.forgetSteers()
    do {
      _ = try await session.control("interrupt", ["cancel_queued": true], timeout: .seconds(15))
    } catch {
      throw WorkspaceError(
        .cancellationUnconfirmed,
        "Claude Code did not confirm the stop of its agents: \(WorkspaceError.from(error).message)")
    }
    scheduleStopWait(sessionId: id, agents: agents, generation: generation)
  }

  /// Stop one background task with `stop_task`. Its success reply says only that Claude Code took the
  /// request: nothing is ended here, and the task's row ends on its `task_notification`.
  public func stopBackgroundTask(_ ref: NativeSessionRef, nativeId: String, stopHandle: String?) async throws
  {
    guard let session = sessions[ref.nativeSessionId], await session.isRunning else {
      throw WorkspaceError(.cancellationUnconfirmed, "No Claude process is running for this thread.")
    }
    do {
      _ = try await session.control("stop_task", ["task_id": .string(nativeId)], timeout: .seconds(15))
    } catch {
      throw WorkspaceError(
        .cancellationUnconfirmed,
        "Claude Code did not confirm the stop of a background command: \(WorkspaceError.from(error).message)")
    }
  }

  /// Arm Stop's wait for `agents` (those open at the Stop), keyed like the hold's timer: a restart or an
  /// exit cancels it, and a later process (another generation) is never touched.
  private func scheduleStopWait(sessionId id: String, agents: [String], generation: Int) {
    guard let tracker = trackers[id], tracker.generation == generation,
      tracker.openAgentIds.contains(where: agents.contains)
    else { return }
    stopWaits.removeValue(forKey: id)?.task.cancel()
    let token = UUID()
    let limit = stopWait
    let task = Task { [weak self] in
      guard (try? await Task.sleep(for: limit)) != nil else { return }
      await self?.closeStoppedAgents(sessionId: id, generation: generation, token: token)
    }
    stopWaits[id] = (token, task, agents)
  }

  /// Stop's wait is up: each agent open at the Stop whose notification did not come closes `stopped`
  /// (held completed closes stay held); a notification that comes afterwards finds no open agent and
  /// emits nothing. None of them still open: nothing is emitted.
  private func closeStoppedAgents(sessionId id: String, generation: Int, token: UUID) {
    guard let wait = stopWaits[id], wait.token == token else { return }
    stopWaits[id] = nil
    guard var tracker = trackers[id], tracker.generation == generation else { return }
    let events = tracker.closeAgents(wait.agents, status: "stopped")
    trackers[id] = tracker
    emit(events, sessionId: id)
  }

  public func interrupt(_ ref: NativeSessionRef, turn: ActiveTurnRef) async throws -> StopReceipt {
    guard let session = sessions[ref.nativeSessionId] else {
      throw WorkspaceError(.cancellationUnconfirmed, "No Claude process is running for this thread.")
    }
    trackers[ref.nativeSessionId]?.markInterruptRequested()
    // `cancel_queued` cancels a steered message Claude Code has not taken.
    trackers[ref.nativeSessionId]?.forgetSteers()
    do {
      _ = try await session.control("interrupt", ["cancel_queued": true], timeout: .seconds(15))
    } catch {
      throw WorkspaceError(
        .cancellationUnconfirmed,
        "Claude Code did not confirm the interrupt: \(WorkspaceError.from(error).message)")
    }
    return StopReceipt(confirmed: true, outcome: nil)
  }

  /// Whether this answer refuses a tool's permission ("Deny" or a decline of `can_use_tool`).
  static func refusesTool(subtype: String, response: RuntimeResponse) -> Bool {
    guard subtype == "can_use_tool" else { return false }
    switch response {
    case .decline, .decision(.deny): return true
    default: return false
    }
  }

  public func respond(_ ref: RuntimeRequestRef, response: RuntimeResponse) async throws {
    guard let pending = pendingRequests[ref.nativeRequestId], pending.generation == ref.adapterGeneration,
      let session = sessions[pending.sessionId]
    else {
      throw WorkspaceError(
        .staleRuntimeRequest,
        "Request \(ref.nativeRequestId) is no longer pending in the current Claude process.")
    }
    let line: Data
    switch (pending.subtype, pending.toolName, response) {
    case ("can_use_tool", "AskUserQuestion", .answers(let answers)):
      let questions = pending.input["questions"]?.arrayValue ?? []
      var native: [String: JSONValue] = [:]
      for (key, values) in answers {
        guard key.hasPrefix("q"), let index = Int(key.dropFirst()), questions.indices.contains(index),
          let text = questions[index]["question"]?.stringValue
        else { continue }
        native[text] = .string(values.joined(separator: ", "))
      }
      line = try ClaudeStream.permissionResponse(
        requestId: ref.nativeRequestId, toolUseId: pending.toolUseId,
        decision: ClaudeStream.askUserQuestionAnswer(questions: .array(questions), answers: native))
    case ("can_use_tool", "AskUserQuestion", .decline(let reason)),
      ("can_use_tool", _, .decline(let reason)):
      line = try ClaudeStream.permissionResponse(
        requestId: ref.nativeRequestId, toolUseId: pending.toolUseId,
        decision: .deny(message: reason, interrupt: false))
    case ("can_use_tool", let tool, .decision(let decision)) where tool != "AskUserQuestion":
      switch decision {
      case .allowAlways:
        // The wider allow is the rule Claude Code suggested, kept for the session (D-250). A request
        // that suggested none has no wider allow, and one sent anyway is refused, not sent as a plain
        // allow (D-248).
        guard !pending.sessionRules.isEmpty else {
          throw WorkspaceError(
            .unsupportedCapability, "Claude Code allows this tool use once; it has no wider allow here.")
        }
        line = try ClaudeStream.permissionResponse(
          requestId: ref.nativeRequestId, toolUseId: pending.toolUseId,
          decision: .allow(updatedInput: pending.input, updatedPermissions: pending.sessionRules))
      case .allowOnce:
        line = try ClaudeStream.permissionResponse(
          requestId: ref.nativeRequestId, toolUseId: pending.toolUseId,
          decision: .allow(updatedInput: pending.input))
      case .deny:
        line = try ClaudeStream.permissionResponse(
          requestId: ref.nativeRequestId, toolUseId: pending.toolUseId,
          decision: .deny(message: Self.refusal(of: tool), interrupt: false))
      }
    case ("elicitation", _, .decline):
      line = try ClaudeStream.elicitationDecline(requestId: ref.nativeRequestId)
    case (_, _, .decline):
      line = try ClaudeStream.controlErrorResponse(
        requestId: ref.nativeRequestId, message: "Declined by Personal Agent Workspace.")
    default:
      throw WorkspaceError(
        .protocolInvalid,
        "Response shape does not match request \(pending.subtype) (\(pending.toolName ?? "-")).")
    }
    // A refused tool permission comes back as an error result; mark it first, since the result may
    // arrive while the send is still suspended.
    let refused = Self.refusesTool(subtype: pending.subtype, response: response) && !pending.toolUseId.isEmpty
    if refused { trackers[pending.sessionId]?.markDeclined(toolUseId: pending.toolUseId) }
    do {
      try await session.send(line)
    } catch {
      if refused { trackers[pending.sessionId]?.unmarkDeclined(toolUseId: pending.toolUseId) }
      throw error
    }
    pendingRequests[ref.nativeRequestId] = nil
  }

  /// What Claude is told when the owner says no. A plan is not refused but unfinished: it reads these words, stays in
  /// plan mode and asks what to change.
  static func refusal(of tool: String?) -> String {
    tool == "ExitPlanMode"
      ? "The user wants to keep planning. Stay in plan mode, do not start the work, and ask what to change."
      : "User declined"
  }

  /// A turn with no live process cannot still be running under this coordinator (D-016).
  public func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult {
    if ref.importDirectory != nil { _ = try await checkedProjects(ref) }
    if let session = sessions[ref.nativeSessionId], await session.isRunning {
      return ReconcileResult(snapshot: nil, activeTurnOutcome: .unknown)
    }
    return ReconcileResult(snapshot: nil, activeTurnOutcome: turn == nil ? nil : .known(.failed))
  }

  /// History from the transcript Claude Code writes under `projectsDirectory` (D-017).
  public func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot {
    if ref.importDirectory != nil {
      let source = try await importedSource(ref)
      return SessionSnapshot(
        ref: ref, title: nil, items: source.items, activeTurn: nil, pendingRequests: [], truncated: false)
    }
    try await ensureAccount()
    guard let root = projectsDirectory,
      let file = Self.transcript(sessionId: ref.nativeSessionId, under: root)
    else {
      throw WorkspaceError(
        .nativeSessionMissing, "No Claude Code transcript found for session \(ref.nativeSessionId).")
    }
    var tasks = ClaudeTaskFold()
    let items = try Self.history(
      file: URL(fileURLWithPath: file), session: ref, strict: false, tasks: &tasks)
    return SessionSnapshot(
      ref: ref, title: nil, items: items, activeTurn: nil, pendingRequests: [], truncated: false)
  }

  /// The task list a session's transcript holds, read and folded off the adapter's actor; nil when
  /// there is no transcript to read.
  nonisolated static func seededTasks(sessionId: String, under root: String) async -> ClaudeTaskFold? {
    await Task.detached(priority: .userInitiated) { () -> ClaudeTaskFold? in
      guard let file = transcript(sessionId: sessionId, under: root),
        let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: file))
      else { return nil }
      defer { try? handle.close() }
      return try? ClaudeTurnTracker.tasks(reading: handle)
    }.value
  }

  private struct ImportedSource {
    let file: URL
    let items: [SnapshotItem]
    let tasks: ClaudeTaskFold
  }

  /// A targeted import rechecks all registrations, regardless of the discovery page's limits.
  private func checkExternalWriter(_ id: String, projects: URL) async throws {
    let ownPID = await sessions[id]?.processIdentifier
    let directory = projects.deletingLastPathComponent().appendingPathComponent("sessions")
    guard let type = try Self.entryType(directory) else { return }
    guard type == .typeDirectory else { throw Self.unsafeSource }
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    for file in files where file.pathExtension == "json" {
      guard let pid = ClaudeWriterRegistration.livePID(file.lastPathComponent, excluding: ownPID),
        try Self.entryType(file) == .typeRegular, let data = try? Data(contentsOf: file),
        ClaudeWriterRegistration.session(in: data, pid: pid) == id
      else { continue }
      throw WorkspaceError(
        .protocolInvalid, "This Claude Code session is open in another process. Close it and try again.",
        details: ["reason": "native_session_busy"])
    }
  }

  private func checkedProjects(_ ref: NativeSessionRef) async throws -> URL {
    let id = ref.nativeSessionId
    guard id.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil else {
      throw WorkspaceError(.protocolInvalid, "Unsafe Claude Code session id.")
    }
    try await ensureAccount(checking: ref)
    guard let root = projectsDirectory, root.hasPrefix("/") else {
      throw WorkspaceError(.endpointUnavailable, "Claude Code did not identify its projects folder.")
    }
    do {
      let projects = URL(fileURLWithPath: root)
      try await checkExternalWriter(id, projects: projects)
      return projects
    } catch let error as WorkspaceError {
      throw error
    } catch {
      throw WorkspaceError(.endpointUnavailable, "Could not check for another Claude Code session writer.")
    }
  }

  private func importedSource(_ ref: NativeSessionRef) async throws -> ImportedSource {
    let id = ref.nativeSessionId
    let projects = try await checkedProjects(ref)
    do {
      let file = try Self.uniqueTranscript(id: id, root: projects)
      var tasks = ClaudeTaskFold()
      let items = try Self.history(file: file, session: ref, strict: true, tasks: &tasks)
      guard !items.isEmpty else {
        throw WorkspaceError(.protocolInvalid, "This Claude Code session has no readable history.")
      }
      return ImportedSource(file: file, items: items, tasks: tasks)
    } catch let error as WorkspaceError {
      throw error
    } catch {
      throw WorkspaceError(.endpointUnavailable, "Could not read the full Claude Code history.")
    }
  }

  /// Check each component before descending. fileExists follows links and conflates a permissions
  /// failure with a missing file, neither of which is evidence that a session is gone.
  private static func entryType(_ url: URL) throws -> FileAttributeType? {
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      guard let type = attributes[.type] as? FileAttributeType, type != .typeSymbolicLink else {
        throw unsafeSource
      }
      return type
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
      return nil
    }
  }

  private static let unsafeSource = WorkspaceError(
    .protocolInvalid, "The Claude Code transcript is ambiguous or is not a regular file in its project.")

  private static func uniqueTranscript(id: String, root: URL) throws -> URL {
    guard try entryType(root) == .typeDirectory else {
      throw WorkspaceError(.endpointUnavailable, "Could not read Claude Code's projects folder.")
    }
    var match: URL?
    for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
      guard try entryType(folder) == .typeDirectory else { continue }
      let file = folder.appendingPathComponent("\(id).jsonl")
      guard let type = try entryType(file) else { continue }
      guard type == .typeRegular, match == nil else { throw unsafeSource }
      match = file
    }
    guard let match else {
      throw WorkspaceError(.nativeSessionMissing, "No Claude Code transcript found for this session.")
    }
    return match
  }

  private static func history(
    file: URL, session: NativeSessionRef, strict: Bool, tasks: inout ClaudeTaskFold
  ) throws -> [SnapshotItem] {
    let top = try ClaudeTurnTracker.snapshotItems(
      file: file, parent: nil, session: session, strict: strict, tasks: &tasks)
    let steps = try agentSteps(beside: file, sessionId: session.nativeSessionId, strict: strict)
    return ClaudeTurnTracker.attaching(steps, to: top)
  }

  /// A file with no meta (older Claude Code) or no toolUseId names no call and is left out.
  /// A malformed or missing transcript with a known call cannot safely replace cached steps.
  private static func agentSteps(
    beside transcript: URL, sessionId: String, strict: Bool
  ) throws -> [String: [SnapshotItem]] {
    let session = transcript.deletingLastPathComponent().appendingPathComponent(sessionId)
    let folder = session.appendingPathComponent("subagents")
    let fm = FileManager.default
    if strict {
      for directory in [session, folder] {
        guard let type = try entryType(directory) else { return [:] }
        guard type == .typeDirectory else { throw unsafeSource }
      }
    }
    let names =
      strict
      ? try fm.contentsOfDirectory(atPath: folder.path)
      : (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
    var steps: [String: [SnapshotItem]] = [:]
    for metaName in names.filter({ $0.hasSuffix(".meta.json") }).sorted() {
      let base = String(metaName.dropLast(".meta.json".count))
      let meta = folder.appendingPathComponent(metaName)
      let file = folder.appendingPathComponent("\(base).jsonl")
      if strict, try entryType(meta) != .typeRegular { throw unsafeSource }
      guard let data = fm.contents(atPath: meta.path),
        let value = try? JSONCoding.decoder.decode(JSONValue.self, from: data), value.objectValue != nil
      else {
        if strict { throw unsafeSource }
        continue
      }
      guard let call = value["toolUseId"]?.stringValue else { continue }
      if strict, try entryType(file) != .typeRegular { throw unsafeSource }
      // Keep the first file per call, but validate every linked file on a strict import.
      if !strict, steps[call] != nil { continue }
      do {
        var ownTasks = ClaudeTaskFold()
        let items = try ClaudeTurnTracker.snapshotItems(
          file: file, parent: call, session: nil, strict: strict, tasks: &ownTasks)
        if steps[call] == nil { steps[call] = items }
      } catch let error as WorkspaceError {
        throw error
      } catch {
        if strict { throw unsafeSource }
      }
    }
    return steps
  }

  static func transcript(sessionId: String, under root: String) -> String? {
    let fm = FileManager.default
    guard let projects = try? fm.contentsOfDirectory(atPath: root) else { return nil }
    for project in projects {
      let candidate = (root as NSString).appendingPathComponent("\(project)/\(sessionId).jsonl")
      if fm.fileExists(atPath: candidate) { return candidate }
    }
    return nil
  }

  /// Claude Code has no delete command; like the Claude desktop app (`find … -exec rm`), remove the
  /// session's transcript (`<sessionId>.jsonl`) and its subagent folder (`<sessionId>/`) from every
  /// project folder that holds one. Nothing else is touched: not the project folders, not other
  /// sessions. Already gone only when the projects root lists and no folder holds the transcript.
  public func deleteSession(_ ref: NativeSessionRef) async throws -> SessionDeletion {
    let id = ref.nativeSessionId
    guard id.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil else {
      throw WorkspaceError(.protocolInvalid, "Refusing to delete a Claude Code session with an unsafe id.")
    }
    if ref.importDirectory != nil {
      do {
        if let session = sessions[id] {
          _ = try await importedSource(ref)
          await session.close()
        }
        // Recheck after closing, before touching either path. No suspension between the two.
        let source = try await importedSource(ref)
        let directory = source.file.deletingPathExtension()
        if try Self.entryType(directory) == .typeDirectory {
          try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.removeItem(at: source.file)
        return .deleted
      } catch let error as WorkspaceError where error.code == .nativeSessionMissing {
        return .alreadyGone
      }
    }
    if let session = sessions[id] { await session.close() }
    if projectsDirectory == nil { _ = try? await ensureAccount() }
    let root = projectsDirectory ?? Self.projectsRoot(environment: environment)
    let fm = FileManager.default
    let projects: [String]
    do {
      projects = try fm.contentsOfDirectory(atPath: root)
    } catch {
      throw WorkspaceError(
        .endpointUnavailable,
        "Could not read Claude Code's projects folder \(root): \(error.localizedDescription)")
    }
    let standardRoot = URL(fileURLWithPath: root).standardizedFileURL.path
    var removed = false
    for project in projects {
      let folder = (root as NSString).appendingPathComponent(project)
      let file = (folder as NSString).appendingPathComponent("\(id).jsonl")
      guard fm.fileExists(atPath: file) else { continue }
      guard URL(fileURLWithPath: folder).deletingLastPathComponent().standardizedFileURL.path == standardRoot
      else {
        throw WorkspaceError(.protocolInvalid, "Refusing to delete a Claude Code transcript outside \(root).")
      }
      try fm.removeItem(atPath: file)
      let subagents = (folder as NSString).appendingPathComponent(id)
      var isDirectory: ObjCBool = false
      if fm.fileExists(atPath: subagents, isDirectory: &isDirectory), isDirectory.boolValue {
        try fm.removeItem(atPath: subagents)
      }
      removed = true
    }
    return removed ? .deleted : .alreadyGone
  }

  /// Where Claude Code keeps transcripts when its auth status has not said: `$CLAUDE_CONFIG_DIR/projects`,
  /// else `~/.claude/projects`.
  static func projectsRoot(environment: [String: String]) -> String {
    if let config = environment["CLAUDE_CONFIG_DIR"], !config.isEmpty {
      return (config as NSString).appendingPathComponent("projects")
    }
    let home = environment["HOME"] ?? NSHomeDirectory()
    return (home as NSString).appendingPathComponent(".claude/projects")
  }

  public nonisolated func events() -> AsyncStream<AdapterEvent> { eventStream }

  static let disposedError = WorkspaceError(
    .endpointUnavailable, "This Claude connection was shut down; no Claude Code process is started again.")

  /// Final: every session's process stops, and every later call refuses instead of starting one.
  public func dispose() async {
    disposed = true
    for session in sessions.values { await session.close() }
  }

  // MARK: - LoginCapable

  /// Runs `claude auth login --claudeai` and returns the URL it prints. The CLI opens the browser
  /// itself; when it exits the adapter re-reads auth status and publishes `connection.changed`.
  public func startLogin() async throws -> LoginStart {
    let path = try locate()
    let child = try StreamingProcess.start(
      executable: path, arguments: ["auth", "login", "--claudeai"],
      environment: ClaudeStream.childEnvironment(from: environment, clientVersion: clientVersion))
    let url: String? = await withTaskGroup(of: String?.self) { group in
      group.addTask {
        var buffer = ""
        for await chunk in child.stdout {
          buffer += String(decoding: chunk, as: UTF8.self)
          if let range = buffer.range(of: "https://") {
            let rest = buffer[range.lowerBound...]
            let end = rest.firstIndex(where: { $0.isWhitespace }) ?? rest.endIndex
            return String(rest[..<end])
          }
        }
        return nil
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(15))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
    Task { [weak self] in
      _ = await child.waitForExit()
      await self?.loginFinished()
    }
    guard let url else {
      if child.isRunning { child.terminate() }
      throw WorkspaceError(
        .endpointUnavailable,
        "Claude Code did not print a sign-in URL. Run `claude auth login` in a terminal, then re-check the connection.",
        details: ["stderr": .string(child.recentStderr())])
    }
    return LoginStart(authUrl: url, loginId: "claude-login-\(child.processIdentifier)")
  }

  private func loginFinished() async {
    scope = nil
    let status: AuthStatus
    let message: String
    if (try? await ensureAccount()) != nil {
      status = .authenticated
      message = "Signed in to Claude Code as \(scope ?? "unknown")."
    } else {
      status = .required
      message = "Claude Code sign-in did not complete."
    }
    eventContinuation.yield(
      AdapterEvent.connectionChanged(
        connectionId: connectionId, status: .ready, authStatus: status, transport: .disconnected,
        message: message,
        adapterGeneration: generation))
  }
}
