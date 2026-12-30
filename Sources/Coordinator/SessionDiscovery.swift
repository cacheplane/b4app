import Foundation
import WorkspaceProtocol
import WorkspaceStorage

/// One owner for the worker and its cleanup, even if cancellation and shutdown overlap.
actor SessionScan<Value: Sendable> {
  private let adapter: any AgentAdapter
  private let task: Task<Value, Error>
  private let budget: Duration
  private var cleanup: Task<Void, Never>?

  init(adapter: any AgentAdapter, budget: Duration, operation: @escaping @Sendable () async throws -> Value) {
    self.adapter = adapter
    self.budget = budget
    task = Task { try await operation() }
  }

  // A filesystem lookup can block on a mounted volume. Keep it off the session actor
  // and inside the scan's cancellation budget, before the final profile and ownership checks.
  @concurrent
  static func resolveFolders(_ source: NativeSessionPage) async throws -> NativeSessionPage {
    var page = source
    for index in page.items.indices.prefix(SessionDiscoveryBudget.maxItems) {
      try Task.checkCancellation()
      var cwd: String?
      if let path = page.items[index].workingDirectory, path.hasPrefix("/"), path.utf8.count <= 4096,
        path.rangeOfCharacter(from: .controlCharacters) == nil, SessionService.isDirectory(path)
      {
        let resolved = SessionService.canonicalDirectory(path)
        if resolved.utf8.count <= 4096, resolved.rangeOfCharacter(from: .controlCharacters) == nil {
          cwd = resolved
        }
      }
      page.items[index].workingDirectory = cwd
    }
    try Task.checkCancellation()
    return page
  }

  func stop() async {
    if let cleanup { return await cleanup.value }
    task.cancel()
    let cleanup = Task {
      await adapter.dispose()
      _ = await task.result
    }
    self.cleanup = cleanup
    await cleanup.value
  }

  func read() async throws -> Value {
    let timer = Task {
      try await Task.sleep(for: budget)
      await stop()
    }
    defer { timer.cancel() }
    let outcome = await withTaskCancellationHandler {
      await task.result
    } onCancel: {
      Task { await self.stop() }
    }
    let interrupted = task.isCancelled
    await stop()
    try Task.checkCancellation()
    if interrupted, case .failure(let error) = outcome, let failure = error as? WorkspaceError,
      [.identityChanged, .protocolInvalid, .authRequired, .nativeSessionMissing].contains(failure.code)
    {
      throw failure
    }
    guard !interrupted else {
      throw WorkspaceError(.endpointUnavailable, "Session discovery was interrupted.")
    }
    return try outcome.get()
  }
}

extension SessionService {
  /// Use one disposable reader per scan, with no event pump or interaction with live sessions.
  public func threadDiscover(_ params: ThreadDiscover.Params) async throws -> ThreadDiscover.Result {
    let connection = try importConnection(id: params.connectionId)
    guard connection.status != .incompatible else {
      throw WorkspaceError(
        .incompatibleVersion, "Update the runtime and check the connection before listing sessions.")
    }
    let scope = try importScope(connection)
    let id = connection.id
    // The sheet leaves a session before it lists its connection again, so nobody waits for this preview.
    if let preview, preview.id == id { Task { await preview.worker.stop() } }
    guard scans[id] == nil, preview?.id != id, scans.count + (preview == nil ? 0 : 1) < 2 else {
      throw WorkspaceError(
        .endpointUnavailable, "Session discovery is already running. Try again shortly.",
        details: ["reason": "discovery_busy"])
    }
    let adapter = try context.adapterFactory(
      connection, context.environment, context.clientVersion, context.secretStore)
    guard let reader = adapter as? any SessionDiscovering else {
      await adapter.dispose()
      throw WorkspaceError(.unsupportedCapability, "This connection cannot list local sessions.")
    }
    let scan = SessionScan<NativeSessionPage>(adapter: adapter, budget: SessionDiscoveryBudget.timeout) {
      let page = try await reader.discoverSessions(expectedScope: scope)
      return try await SessionScan<NativeSessionPage>.resolveFolders(page)
    }
    scans[id] = scan
    defer { scans.removeValue(forKey: id) }
    let page: NativeSessionPage
    do { page = try await scan.read() } catch {
      if closing { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
      let code = (error as? WorkspaceError)?.code ?? .endpointUnavailable
      let message =
        switch code {
        case .unsupportedCapability, .incompatibleVersion: "Update the runtime to list local sessions."
        case .identityChanged, .authRequired, .authModeConflict:
          "Verify the signed-in account and check the connection."
        default: "Could not list local sessions. Check the connection and try again."
        }
      throw WorkspaceError(code, message)
    }
    try Task.checkCancellation()
    guard !closing else { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
    guard let current = try db.connection(id: id), current.enabled, current.status != .incompatible,
      current.target == connection.target,
      current.kind == connection.kind, current.profileRevision == connection.profileRevision,
      current.nativeScope == scope
    else {
      throw WorkspaceError(
        .identityChanged, "The connection changed during discovery. Check it and try again.")
    }
    return try discoveryResult(page, connection: connection)
  }

  private func discoveryResult(
    _ page: NativeSessionPage, connection: Connection
  ) throws -> ThreadDiscover.Result {
    var skipped = page.skipped
    var limited = page.limited || page.items.count > SessionDiscoveryBudget.maxItems
    let summaries = page.items.prefix(SessionDiscoveryBudget.maxItems).filter {
      $0.nativeSessionId.utf8.count <= 256 && $0.nativeSessionId.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil
    }
    skipped += min(SessionDiscoveryBudget.maxItems, page.items.count) - summaries.count
    let owners = try db.sessionOwners(connectionId: connection.id, ids: summaries.map(\.nativeSessionId))
    var items: [SessionCandidate] = []
    // Leave room for the response envelope. Never truncate a path into a different folder.
    var available = 256 * 1024 - 1024
    for row in summaries {
      let id = row.nativeSessionId
      let cwd = row.workingDirectory
      let state: SessionCandidate.State
      var ownerID: String?
      if let owner = owners[id] {
        if owner.deleted {
          state = .deletedOwner
        } else {
          state = owner.archived ? .archivedOwner : .owned; ownerID = owner.id
        }
      } else if row.ambiguous {
        state = .ambiguous
      } else if row.busy {
        state = .busy
      } else if cwd == nil {
        state = .missingFolder
      } else {
        state = .candidate
      }
      let name = row.name.flatMap { value in
        value.utf8.count <= 256 && value.rangeOfCharacter(from: .controlCharacters) == nil
          ? PreviewText.safeTitle(value) : nil
      }
      let item = SessionCandidate(
        nativeSessionId: id, workingDirectory: cwd, name: name,
        updatedAt: row.updatedAt, state: state, ownerThreadId: ownerID)
      available -= try JSONCoding.encoder.encode(item).count + 1
      guard available >= 0 else { limited = true; break }
      items.append(item)
    }
    return .init(
      connectionId: connection.id, profileRevision: connection.profileRevision, items: items,
      limited: limited, skipped: skipped)
  }
}
