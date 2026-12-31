import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

/// Validates envelopes, routes allowlisted methods, and deduplicates repeated local mutations by
/// operationId. This is local idempotency only; it says nothing about upstream delivery.
///
/// Every method that reads or writes the store runs on the signed-in account's scope, resolved per
/// command (`needsAccount`); with nobody signed in it answers `signed_out` before its params are read.
/// `system.*`, `diagnostics.read`, `events.replay` (the shared event log, which carries
/// `account.changed`), and the relay-only `turn.lookup` and `thread.history` need no account; `hub.join`
/// signs in when nobody is.
/// `account.*` is routed to the account manager without an account; the commands that act on the
/// signed-in one answer `signed_out` themselves, and `account.logout` and `account.delete` (like
/// `hub.leave`) run outside the scope's gate, since closing the scope waits for what is inside it.
public actor Router {
  private struct OperationKey: Hashable {
    let id: String
    let epoch: UUID
  }

  public struct Context: Sendable {
    public var eventLog: EventLog
    public var diagnostics: DiagnosticsService
    public var accounts: AccountManager
    public var startedAt: String
    public var paths: PlatformPaths
  }

  private let context: Context
  private var completedOperations: [OperationKey: ResponseEnvelope] = [:]
  private var pendingOperations: [OperationKey: [CheckedContinuation<ResponseEnvelope, Never>]] = [:]
  private var operationOrder: [OperationKey] = []
  private let operationCacheLimit = 500
  private let logger = Log.logger("router")

  public init(context: Context) {
    self.context = context
  }

  public func dispatch(line: Data) async -> ResponseEnvelope {
    let command: ParsedCommand
    do {
      command = try parseCommand(line)
    } catch {
      let failure = WorkspaceError.from(error)
      let requestId =
        (try? JSONCoding.decoder.decode(JSONValue.self, from: line))?["requestId"]?.stringValue ?? "unknown"
      logger.warning(
        "rejected command \(failure.code.rawValue, privacy: .public) for request \(requestId, privacy: .public)"
      )
      return .failure(requestId, error: failure)
    }
    let requestId = command.envelope.requestId
    // Import replay belongs to the account gate and must re-read the current owner.
    // A read of another profile must never see a previously cached discovery result.
    // A local package or restore destination can change between requests, even with the same
    // operation ID. Always check the current account before reading project history.
    let cacheable =
      command.method != .hubPair && command.method != .threadPreview && command.method != .threadDiscover
      && command.method != .threadImport && command.method != .accountDevices
      && command.method != .accountRevokeDevice && !command.method.rawValue.hasPrefix("deployment.")
      && command.method != .projectSyncBackups && command.method != .projectSyncHistory
      && command.method != .projectSyncRestore && command.method != .projectSyncWriter
      && command.method != .projectSyncHandoff
    let operationState = context.accounts.operationState
    let operationKey =
      cacheable
      ? command.envelope.operationId.map { OperationKey(id: $0, epoch: operationState.epoch) }
      : nil
    if let operationKey {
      if var previous = completedOperations[operationKey] {
        previous.requestId = requestId
        return previous
      }
      if pendingOperations[operationKey] != nil {
        var previous = await withCheckedContinuation { continuation in
          pendingOperations[operationKey, default: []].append(continuation)
        }
        previous.requestId = requestId
        return previous
      }
      pendingOperations[operationKey] = []
    }
    var response: ResponseEnvelope
    do {
      response = .success(requestId, result: try await handle(command))
    } catch {
      let failure = WorkspaceError.from(error)
      if failure.code == .internalError {
        logger.error(
          "command \(command.method.rawValue, privacy: .public) failed: \(failure.message, privacy: .public)")
        await context.diagnostics.recordError(
          scope: command.method.rawValue, code: failure.code.rawValue, message: failure.message)
      }
      response = .failure(requestId, error: failure)
    }
    // A pairing code is a credential: it is answered once, to the caller who asked, and never kept. A
    // `signed_out` answer is not kept either: the same operation succeeds once someone signs in.
    if let operationKey {
      let currentState = context.accounts.operationState
      let scopeChanged = currentState.epoch != operationKey.epoch
      if response.error?.code != .signedOut,
        !scopeChanged
          || (response.ok && operationState.serial < UInt64.max
            && currentState.serial == operationState.serial + 1
            && Self.transitionMatches(command.method, response: response, state: currentState))
      {
        let cacheKey =
          scopeChanged ? OperationKey(id: operationKey.id, epoch: currentState.epoch) : operationKey
        completedOperations[cacheKey] = response
        operationOrder.append(cacheKey)
        if operationOrder.count > operationCacheLimit {
          let evicted = operationOrder.removeFirst()
          completedOperations[evicted] = nil
        }
      }
      let waiting = pendingOperations.removeValue(forKey: operationKey) ?? []
      for continuation in waiting { continuation.resume(returning: response) }
    }
    return response
  }

  /// Keep a transition's retry answer only when its result names the scope that is still current.
  private static func transitionMatches(
    _ method: WorkspaceProtocol.Method, response: ResponseEnvelope, state: AccountManager.OperationState
  ) -> Bool {
    guard let result = response.result else { return false }
    switch method {
    case .accountPasskeyFinish, .accountAppleFinish, .accountLogout, .accountDelete:
      guard let status = try? result.decode(AccountStatus.Result.self) else { return false }
      if status.state == .signedOut { return state.accountId == nil }
      return state.accountId != nil && status.account?.id == state.accountId
    case .hubJoin, .hubLeave:
      guard let status = try? result.decode(HubStatus.Result.self) else { return false }
      if !status.joined { return state.accountId == nil }
      return state.deviceId != nil && status.deviceId == state.deviceId
    default:
      return false
    }
  }

  /// Whether `method` reads or writes an account's store, and so needs someone signed in. Exhaustive on
  /// purpose: a new method has to be put in one group or the other.
  static func needsAccount(_ method: WorkspaceProtocol.Method) -> Bool {
    switch method {
    case .systemPing, .diagnosticsRead, .eventsReplay, .hubJoin, .turnLookup, .threadHistory, .accountStatus,
      .accountPasskeyBegin, .accountPasskeyFinish, .accountAppleStart, .accountAppleFinish,
      .accountCompleteProfile, .accountLogout, .accountIdentities, .accountDevices, .accountRevokeDevice,
      .accountAddPasskeyBegin,
      .accountAddPasskeyFinish, .accountRemoveIdentity, .accountDelete, .accountDismissNotice,
      .accountAppleLinkStart, .accountAppleLinkFinish, .accountStepUpBegin, .accountStepUpAppleStart:
      return false
    case .connectionList, .connectionCatalog, .threadList, .draftRead, .draftSave, .eventsSnapshot,
      .connectionAdd,
      .connectionInspect, .connectionLogin, .threadCreate, .threadPreview, .threadDiscover, .threadImport,
      .threadRead, .threadBrief,
      .threadUpdate,
      .threadReconcile,
      .turnSend, .turnInterrupt, .turnAbandon, .requestRespond, .credentialAdd, .serverAdd, .serverList,
      .serverStart, .serverStatus, .serverLogs, .serverRestart, .serverStop, .serverInspect, .serverRemove,
      .workspaceActiveWork, .workspaceStopLocalWork, .workspaceReconcile, .databaseStatus, .databaseBackup,
      .databaseRestore, .databaseImportSQLite, .hubStatus, .hubLeave, .hubPair, .hubPairStatus,
      .settingsRead, .settingsUpdate, .environmentList, .environmentCreate, .environmentUpdate,
      .environmentRename, .environmentDelete, .threadMarkRead, .usageRead, .connectionUpdate,
      .connectionRemove,
      .credentialRemove, .threadDelete, .threadStart, .viewSettingsGet, .viewSettingsSet,
      .projectLibraryList, .projectLibraryCreate, .projectInspect, .projectUsage, .projectSyncDisablePreviews,
      .projectSyncStart, .projectSyncStatus, .projectSyncStop, .projectSyncBackups, .projectSyncHistory,
      .projectSyncRestore, .projectSyncWriter, .projectSyncHandoff,
      .deploymentConnect, .deploymentVerify, .deploymentDisconnect,
      .backgroundTaskStop, .deploymentInspect, .deploymentPack, .deploymentConfigure, .deploymentPrepare,
      .deploymentSubmit,
      .deploymentList, .deploymentStatus, .deploymentReconcile, .deploymentCleanup:
      return true
    }
  }

  private func handle(_ command: ParsedCommand) async throws -> JSONValue {
    if Self.needsAccount(command.method) {
      // `hub leave` signs out, which closes the scope and waits for the commands inside it: it runs
      // through the account manager, outside the scope's gate.
      if command.method == .hubLeave { return try JSONValue(encoding: try await context.accounts.leave()) }
      let scope = try context.accounts.scope()
      // Admitted, or `signed_out` once the scope has begun closing; the close waits for what is inside.
      try scope.enter()
      defer { scope.leave() }
      return try await handle(command, in: scope)
    }
    let events = context.eventLog
    switch command.method {
    case .systemPing:
      return try JSONValue(
        encoding: SystemPing.Result(
          epoch: events.epoch, sequence: await events.sequence,
          coordinator: CoordinatorIdentity(
            version: CoordinatorVersion.current, pid: ProcessInfo.processInfo.processIdentifier),
          startedAt: context.startedAt))
    case .diagnosticsRead:
      return try JSONValue(encoding: try await context.diagnostics.read())
    case .eventsReplay:
      let params = try command.params(for: EventsReplay.self)
      guard let replayed = await events.replay(epoch: params.epoch, afterSequence: params.afterSequence)
      else {
        throw WorkspaceError(
          .snapshotRequired, "Event position is no longer replayable; fetch a snapshot.",
          details: ["epoch": .string(events.epoch), "sequence": .number(Double(await events.sequence))])
      }
      return try JSONValue(encoding: EventsReplay.Result(events: replayed))
    case .turnLookup, .threadHistory:
      throw WorkspaceError(.unsupportedCapability, "Only relayed from the hub.")
    case .hubJoin:
      let params = try command.params(for: HubJoin.self)
      return try JSONValue(
        encoding: try await context.accounts.join(
          url: params.url, code: params.code, deviceName: params.deviceName ?? HubSync.defaultDeviceName()))
    case .accountStatus:
      return try JSONValue(encoding: await context.accounts.status())
    case .accountPasskeyBegin:
      return try JSONValue(encoding: try await context.accounts.passkeyBegin())
    case .accountPasskeyFinish:
      return try JSONValue(
        encoding: try await context.accounts.passkeyFinish(try command.params(for: AccountPasskeyFinish.self))
      )
    case .accountAppleStart:
      return try JSONValue(encoding: try await context.accounts.appleStart())
    case .accountAppleFinish:
      return try JSONValue(
        encoding: try await context.accounts.appleFinish(try command.params(for: AccountAppleFinish.self)))
    case .accountCompleteProfile:
      return try JSONValue(
        encoding: try await context.accounts.completeProfile(
          try command.params(for: AccountCompleteProfile.self)))
    case .accountLogout:
      let params = try command.params(for: AccountLogout.self)
      return try JSONValue(encoding: try await context.accounts.logout(stopWork: params.stopWork))
    case .accountDevices:
      return try JSONValue(encoding: try await context.accounts.accountDevices())
    case .accountRevokeDevice:
      try await context.accounts.revokeDevice(try command.params(for: AccountRevokeDevice.self))
      return try JSONValue(encoding: EmptyParams())
    case .accountIdentities:
      return try JSONValue(encoding: try await context.accounts.identities())
    case .accountAddPasskeyBegin:
      return try JSONValue(
        encoding: try await context.accounts.addPasskeyBegin(
          try command.params(for: AccountAddPasskeyBegin.self)))
    case .accountAddPasskeyFinish:
      return try JSONValue(
        encoding: try await context.accounts.addPasskeyFinish(
          try command.params(for: AccountAddPasskeyFinish.self)))
    case .accountRemoveIdentity:
      return try JSONValue(
        encoding: try await context.accounts.removeIdentity(
          try command.params(for: AccountRemoveIdentity.self)))
    case .accountDelete:
      return try JSONValue(
        encoding: try await context.accounts.deleteAccount(try command.params(for: AccountDelete.self)))
    case .accountDismissNotice:
      return try JSONValue(encoding: try await context.accounts.dismissNotice())
    case .accountAppleLinkStart:
      return try JSONValue(
        encoding: try await context.accounts.appleLinkStart(
          try command.params(for: AccountAppleLinkStart.self)))
    case .accountStepUpBegin:
      return try JSONValue(encoding: try await context.accounts.stepUpBegin())
    case .accountStepUpAppleStart:
      return try JSONValue(encoding: try await context.accounts.stepUpAppleStart())
    case .accountAppleLinkFinish:
      return try JSONValue(
        encoding: try await context.accounts.appleLinkFinish(
          try command.params(for: AccountAppleLinkFinish.self)))
    default:
      throw WorkspaceError(.internalError, "\(command.method.rawValue) needs an account.")
    }
  }

  /// A method that reads or writes the store, on the signed-in account's scope.
  private func handle(_ command: ParsedCommand, in scope: AccountScope) async throws -> JSONValue {
    let db = scope.database
    let events = context.eventLog
    let sessions = scope.sessions
    let servers = scope.servers
    switch command.method {
    case .systemPing, .diagnosticsRead, .eventsReplay, .hubJoin, .turnLookup, .threadHistory, .accountStatus,
      .accountPasskeyBegin, .accountPasskeyFinish, .accountAppleStart, .accountAppleFinish,
      .accountCompleteProfile, .accountLogout, .accountIdentities, .accountDevices, .accountRevokeDevice,
      .accountAddPasskeyBegin,
      .accountAddPasskeyFinish, .accountRemoveIdentity, .accountDelete, .accountDismissNotice,
      .accountAppleLinkStart, .accountAppleLinkFinish, .accountStepUpBegin, .accountStepUpAppleStart:
      throw WorkspaceError(.internalError, "\(command.method.rawValue) needs no account.")
    case .connectionList:
      let params = try command.params(for: ConnectionList.self)
      return try JSONValue(
        encoding: ConnectionList.Result(
          connections: try db.listConnections(includeDisabled: params.includeDisabled ?? false)))
    case .threadList:
      let params = try command.params(for: ThreadList.self)
      let filter = ThreadFilter(
        connectionId: params.connectionId, includeArchived: params.includeArchived ?? false,
        query: params.query)
      return try JSONValue(encoding: ThreadList.Result(threads: try db.listThreads(filter)))
    case .draftRead:
      let params = try command.params(for: DraftRead.self)
      return try JSONValue(encoding: DraftRead.Result(draft: try db.draft(threadId: params.threadId)))
    case .draftSave:
      let params = try command.params(for: DraftSave.self)
      guard try db.thread(id: params.threadId) != nil else {
        throw WorkspaceError(.notFound, "Thread \(params.threadId) does not exist.")
      }
      let draft = try db.saveDraft(threadId: params.threadId, text: params.text)
      // Draft writes have no local workspace event to wake the hub's event listener.
      await scope.hub.nudge()
      return try JSONValue(encoding: DraftSave.Result(draft: draft))
    case .viewSettingsGet:
      return try JSONValue(encoding: try db.viewSettings())
    case .viewSettingsSet:
      let params = try command.params(for: ViewSettingsSet.self)
      let before = try db.viewSettings()
      let settings = try db.setViewSettings(
        arrangement: params.arrangement, showArchived: params.showArchived)
      if settings != before { await events.publish(try .viewSettingsChanged(settings)) }
      return try JSONValue(encoding: settings)
    case .eventsSnapshot:
      return try JSONValue(
        encoding: EventsSnapshot.Result(
          epoch: events.epoch, sequence: await events.sequence,
          connections: try db.listConnections(includeDisabled: true),
          threads: try db.listThreads(ThreadFilter(includeArchived: true)),
          activeTurns: try db.unresolvedTurns()))
    case .connectionCatalog:
      return try JSONValue(
        encoding: try await sessions.connectionCatalog(try command.params(for: ConnectionCatalog.self)))
    case .connectionAdd:
      return try JSONValue(
        encoding: try await sessions.connectionAdd(try command.params(for: ConnectionAdd.self)))
    case .connectionInspect:
      return try JSONValue(
        encoding: try await sessions.connectionInspect(try command.params(for: ConnectionInspect.self)))
    case .connectionLogin:
      return try JSONValue(
        encoding: try await sessions.connectionLogin(try command.params(for: ConnectionLogin.self)))
    case .threadCreate:
      // A caller-chosen thread id is for `thread.start` only.
      var params = try command.params(for: ThreadCreate.self)
      params.threadId = nil
      return try JSONValue(
        encoding: try await sessions.threadCreate(params, operationId: command.envelope.operationId))
    case .threadPreview:
      let params = try command.params(for: ThreadPreview.self)
      guard command.envelope.operationId == nil else {
        throw WorkspaceError(.protocolInvalid, "A preview is a read.")
      }
      guard params.expectedAccountId == scope.account.id else { throw SessionPreviewBudget.changed }
      let pair = try await sessions.threadPreview(params)
      guard !scope.isClosing else { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
      return try JSONValue(encoding: pair)
    case .threadDiscover:
      let page = try await sessions.threadDiscover(try command.params(for: ThreadDiscover.self))
      guard !scope.isClosing else { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
      return try JSONValue(encoding: page)
    case .threadImport:
      let params = try command.params(for: ThreadImport.self)
      if let account = params.expectedAccountId, account != scope.account.id {
        throw WorkspaceError(.identityChanged, "The workspace account changed. Review the session again.")
      }
      let result = try await sessions.threadImport(
        params, operationId: command.envelope.operationId,
        accountId: scope.account.id)
      guard !scope.isClosing else { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
      return try JSONValue(encoding: result)
    case .threadRead:
      return try JSONValue(encoding: try await sessions.threadRead(try command.params(for: ThreadRead.self)))
    case .threadBrief:
      return try JSONValue(
        encoding: try await sessions.threadBrief(try command.params(for: ThreadBrief.self)))
    case .threadUpdate:
      return try JSONValue(
        encoding: try await sessions.threadUpdate(try command.params(for: ThreadUpdate.self)))
    case .threadMarkRead:
      return try JSONValue(
        encoding: try await sessions.threadMarkRead(try command.params(for: ThreadMarkRead.self)))
    case .environmentList:
      return try JSONValue(encoding: try await scope.environments.list())
    case .environmentCreate:
      return try JSONValue(
        encoding: try await scope.environments.create(try command.params(for: EnvironmentCreate.self)))
    case .environmentUpdate:
      return try JSONValue(
        encoding: try await scope.environments.update(try command.params(for: EnvironmentUpdate.self)))
    case .environmentRename:
      return try JSONValue(
        encoding: try await scope.environments.rename(try command.params(for: EnvironmentRename.self)))
    case .environmentDelete:
      return try JSONValue(
        encoding: try await scope.environments.delete(try command.params(for: EnvironmentDelete.self)))
    case .threadReconcile:
      return try JSONValue(
        encoding: try await sessions.threadReconcile(try command.params(for: ThreadReconcile.self)))
    case .turnSend:
      return try JSONValue(
        encoding: try await sessions.turnSend(
          try command.params(for: TurnSend.self), operationId: command.envelope.operationId ?? ""))
    case .threadStart:
      // The Mac's own app may start without an environment: the folder's environment is used, or made, and
      // with no folder either the thread works in a folder the app makes.
      return try JSONValue(
        encoding: try await sessions.threadStart(
          try command.params(for: ThreadStart.self), operationId: command.envelope.operationId ?? "",
          fromAnotherDevice: false))
    case .turnInterrupt:
      return try JSONValue(
        encoding: try await sessions.turnInterrupt(
          try command.params(for: TurnInterrupt.self), operationId: command.envelope.operationId))
    case .backgroundTaskStop:
      return try JSONValue(
        encoding: try await scope.backgroundTasks.stop(try command.params(for: BackgroundTaskStop.self)))
    case .turnAbandon:
      return try JSONValue(
        encoding: try await sessions.turnAbandon(try command.params(for: TurnAbandon.self)))
    case .credentialAdd:
      return try JSONValue(
        encoding: try await sessions.credentialAdd(try command.params(for: CredentialAdd.self)))
    case .requestRespond:
      return try JSONValue(
        encoding: try await sessions.requestRespond(try command.params(for: RequestRespond.self)))
    case .serverAdd:
      return try JSONValue(encoding: try await servers.add(try command.params(for: ServerAdd.self)))
    case .serverList:
      return try JSONValue(encoding: try await servers.list())
    case .serverStart:
      return try JSONValue(
        encoding: try await servers.start(id: try command.params(for: ServerStart.self).serverId))
    case .serverStatus:
      return try JSONValue(
        encoding: try await servers.status(id: try command.params(for: ServerStatus.self).serverId))
    case .serverInspect:
      return try JSONValue(
        encoding: try await servers.inspect(id: try command.params(for: ServerInspect.self).serverId))
    case .projectLibraryList:
      _ = try command.params(for: ProjectLibraryList.self)
      return try JSONValue(encoding: try await scope.projectSync.library(create: false))
    case .projectLibraryCreate:
      _ = try command.params(for: ProjectLibraryCreate.self)
      return try JSONValue(encoding: try await scope.projectSync.library(create: true))
    case .projectSyncDisablePreviews:
      return try JSONValue(
        encoding: try await scope.projectSync.disablePreviews(
          command.params(for: ProjectSyncDisablePreviews.self).id))
    case .projectInspect:
      return try JSONValue(
        encoding: try await scope.projectSync.inspect(command.params(for: ProjectInspect.self)))
    case .projectUsage:
      _ = try command.params(for: ProjectUsage.self)
      return try JSONValue(encoding: try await scope.projectSync.usage())
    case .projectSyncStart:
      return try JSONValue(
        encoding: try await scope.projectSync.start(command.params(for: ProjectSyncStart.self)))
    case .projectSyncStop:
      return try JSONValue(
        encoding: try await scope.projectSync.stop(command.params(for: ProjectSyncStop.self).id))
    case .projectSyncBackups:
      return try JSONValue(
        encoding: try await scope.projectSync.backups(command.params(for: ProjectSyncBackups.self)))
    case .projectSyncHistory:
      return try JSONValue(
        encoding: try await scope.projectSync.history(command.params(for: ProjectSyncHistory.self)))
    case .projectSyncWriter:
      return try JSONValue(
        encoding: try await scope.projectSync.writer(command.params(for: ProjectSyncWriter.self).id))
    case .projectSyncHandoff:
      return try JSONValue(
        encoding: try await scope.projectSync.handoff(command.params(for: ProjectSyncHandoff.self)))
    case .projectSyncRestore:
      return try JSONValue(
        encoding: try await scope.projectSync.restoreRevision(command.params(for: ProjectSyncRestore.self)))
    case .projectSyncStatus:
      _ = try command.params(for: ProjectSyncStatus.self)
      return try JSONValue(encoding: try await scope.projectSync.status())
    case .deploymentPack:
      return try JSONValue(
        encoding: try await scope.deployments.pack(command.params(for: DeploymentPack.self)))
    case .deploymentConnect:
      return try JSONValue(
        encoding: try await scope.deployments.connect(command.params(for: DeploymentConnect.self)))
    case .deploymentVerify:
      return try JSONValue(
        encoding: try await scope.deployments.verify(command.params(for: DeploymentVerify.self)))
    case .deploymentDisconnect:
      return try JSONValue(
        encoding: try await scope.deployments.disconnect(command.params(for: DeploymentDisconnect.self)))
    case .deploymentConfigure:
      return try JSONValue(
        encoding: try await scope.deployments.configure(command.params(for: DeploymentConfigure.self)))
    case .deploymentPrepare:
      guard let id = command.envelope.operationId.flatMap(UUID.init(uuidString:)) else {
        throw WorkspaceError(.protocolInvalid, "Planning requires a UUID operation ID.")
      }
      return try JSONValue(
        encoding: try await scope.deployments.plan(command.params(for: DeploymentPrepare.self), id: id))
    case .deploymentSubmit:
      return try JSONValue(
        encoding: try await scope.deployments.submit(command.params(for: DeploymentSubmit.self)))
    case .deploymentStatus:
      return try JSONValue(
        encoding: try await scope.deployments.status(id: command.params(for: DeploymentStatus.self).id))
    case .deploymentList:
      _ = try command.params(for: DeploymentList.self)
      return try JSONValue(encoding: try await scope.deployments.list())
    case .deploymentReconcile:
      return try JSONValue(
        encoding: try await scope.deployments.reconcile(id: command.params(for: DeploymentReconcile.self).id))
    case .deploymentCleanup:
      return try JSONValue(
        encoding: try await scope.deployments.cleanup(id: command.params(for: DeploymentCleanup.self).id))
    case .deploymentInspect:
      let params = try command.params(for: DeploymentInspect.self)
      return try JSONValue(encoding: try await DeploymentPlan.inspect(params))
    case .serverLogs:
      return try JSONValue(encoding: try await servers.logs(try command.params(for: ServerLogs.self)))
    case .serverStop:
      let params = try command.params(for: ServerStop.self)
      return try JSONValue(
        encoding: try await servers.stop(id: params.serverId, force: params.force ?? false))
    case .serverRemove:
      let params = try command.params(for: ServerRemove.self)
      return try JSONValue(
        encoding: try await servers.remove(id: params.serverId, force: params.force ?? false))
    case .serverRestart:
      let params = try command.params(for: ServerRestart.self)
      return try JSONValue(
        encoding: try await servers.restart(id: params.serverId, force: params.force ?? false))
    case .workspaceActiveWork:
      return try JSONValue(encoding: try await sessions.activeWork())
    case .workspaceStopLocalWork:
      return try JSONValue(encoding: try await sessions.stopLocalWork())
    case .workspaceReconcile:
      let params = try command.params(for: WorkspaceReconcile.self)
      return try JSONValue(encoding: await sessions.reconcileAll(reason: params.reason ?? "request"))
    case .databaseStatus:
      return try JSONValue(encoding: try storeStatus(scope.database))
    case .databaseBackup:
      let params = try command.params(for: DatabaseBackup.self)
      let path = params.path ?? defaultBackupPath()
      let summary = try db.export(to: path)
      return try JSONValue(encoding: DatabaseBackup.Result(path: summary.path, rows: summary.rows))
    case .databaseRestore:
      let params = try command.params(for: DatabaseRestore.self)
      // A restore rewrites the change log and its sequence; reused deviceSeqs would count as already
      // accepted at the hub and never be mirrored.
      guard try db.hubLink() == nil else {
        throw WorkspaceError(
          .protocolInvalid,
          "This account syncs with a hub, so its store cannot be restored from a backup: the hub would "
            + "ignore the restored changes. Restore into an account that has not joined a hub.")
      }
      let summary = try db.restore(from: params.path, replace: params.replace)
      return try JSONValue(encoding: DatabaseBackup.Result(path: summary.path, rows: summary.rows))
    case .databaseImportSQLite:
      let params = try command.params(for: DatabaseImportSQLite.self)
      let summary = try SQLiteImporter.importFile(at: params.path, into: db)
      return try JSONValue(encoding: DatabaseImportSQLite.Result(rows: summary.rows))
    case .hubStatus:
      var status = try await scope.hub.status()
      status.notice = await context.accounts.notice(for: scope)
      return try JSONValue(encoding: status)
    case .hubLeave:
      throw WorkspaceError(.internalError, "hub.leave runs through the account manager.")
    case .usageRead:
      return try JSONValue(encoding: try await sessions.usageRead())
    case .threadDelete:
      return try JSONValue(
        encoding: try await sessions.threadDelete(try command.params(for: ThreadDelete.self)))
    case .credentialRemove:
      return try JSONValue(
        encoding: try await sessions.credentialRemove(try command.params(for: CredentialRemove.self)))
    case .connectionRemove:
      return try JSONValue(
        encoding: try await sessions.connectionRemove(try command.params(for: ConnectionRemove.self)))
    case .connectionUpdate:
      return try JSONValue(
        encoding: try await sessions.connectionUpdate(try command.params(for: ConnectionUpdate.self)))
    case .hubPair:
      return try JSONValue(encoding: try await scope.hub.pair())
    case .hubPairStatus:
      return try JSONValue(encoding: await scope.hub.pairStatus())
    case .settingsRead:
      return try JSONValue(encoding: try await scope.hub.settings())
    case .settingsUpdate:
      return try JSONValue(
        encoding: try await scope.hub.updateSettings(try command.params(for: SettingsUpdate.self)))
    }
  }

  // MARK: - Store commands (M7)

  private var backupsDir: String { (context.paths.dataDir as NSString).appendingPathComponent("backups") }

  private func defaultBackupPath() -> String {
    let stamp = Timestamp.now().replacingOccurrences(of: ":", with: "-")
    return (backupsDir as NSString).appendingPathComponent("workspace-\(stamp).jsonl")
  }

  private func storeStatus(_ database: WorkspaceDatabase) throws -> DatabaseStatus.Result {
    let endpoint = database.endpoint
    return DatabaseStatus.Result(
      endpoint: "postgresql:///\(endpoint.database)?host=\(endpoint.socketDir)&port=\(endpoint.port)",
      dataDir: context.paths.postgres.dataDir, migrations: try database.appliedMigrations(),
      rows: try database.tableCounts(), unsyncedChanges: try database.unsyncedChangeCount(),
      backupsDir: backupsDir)
  }
}
