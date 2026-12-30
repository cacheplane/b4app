import CodexAdapter
import Foundation
import WorkspaceProtocol
import WorkspaceStorage

extension SessionService {
  /// This reader has no event subscription, session cache or sync side effects.
  func threadPreview(_ params: ThreadPreview.Params) async throws -> ThreadPreview.Result {
    let id = params.connectionId
    let native = params.nativeSessionId
    let directory = params.workingDirectory
    guard SessionPreviewBudget.validID(native), directory.hasPrefix("/"), directory.utf8.count <= 4096,
      directory.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw SessionPreviewBudget.changed }
    let initial = try previewConnection(params)
    // The owner has gone on to this session. Closing the older one's socket did not end its read, so it is
    // stopped here, and the sheet asks again in a moment.
    if let older = preview?.worker { Task { await older.stop() } }
    guard preview == nil, scans[id] == nil, scans.count < 2 else {
      throw WorkspaceError(
        .endpointUnavailable, "Another read is still finishing.", details: ["reason": "preview_busy"])
    }
    let adapter = try context.adapterFactory(
      initial, context.environment, context.clientVersion, context.secretStore)
    guard let reader = adapter as? any SessionPreviewing else {
      await adapter.dispose()
      return .unavailable
    }
    let ref = NativeSessionRef(
      nativeSessionId: native, nativeScope: params.expectedNativeScope, importDirectory: directory)
    let budget =
      initial.kind == .codex
      ? CodexAdapter.previewTimeout(in: context.environment) : SessionPreviewBudget.timeout(for: initial.kind)
    let worker = SessionScan<ThreadPreview.Result>(adapter: adapter, budget: budget) {
      try await Self.checkPreviewFolder(directory)
      let pair = try await reader.previewSession(ref)
      try await Self.checkPreviewFolder(directory)
      return pair
    }
    preview = (id, worker)
    defer { preview = nil }
    let result: ThreadPreview.Result
    do {
      result = try await worker.read()
    } catch {
      if closing { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
      try Task.checkCancellation()
      _ = try previewConnection(params)
      let failure = error as? WorkspaceError
      if failure?.details?["reason"]?.stringValue == "native_session_busy" { throw SessionPreviewBudget.busy }
      switch failure?.code {
      case .identityChanged, .authRequired, .authModeConflict, .protocolInvalid, .nativeSessionMissing:
        throw SessionPreviewBudget.changed
      default: return .unavailable
      }
    }
    try Task.checkCancellation()
    let current = try previewConnection(params)
    guard initial.kind == current.kind, initial.target == current.target else {
      throw SessionPreviewBudget.changed
    }
    guard let bytes = try? JSONCoding.encoder.encode(result),
      bytes.count <= SessionPreviewBudget.maximumBytes,
      let checked = try? JSONCoding.decoder.decode(ThreadPreview.Result.self, from: bytes)
    else { return .unavailable }
    return checked
  }

  private func previewConnection(_ params: ThreadPreview.Params) throws -> Connection {
    let connection = try importConnection(id: params.connectionId)
    guard connection.status != .incompatible,
      connection.profileRevision == params.expectedProfileRevision,
      try importScope(connection) == params.expectedNativeScope,
      try db.thread(connectionId: params.connectionId, nativeThreadId: params.nativeSessionId) == nil
    else {
      throw SessionPreviewBudget.changed
    }
    return connection
  }

  @concurrent private static func checkPreviewFolder(_ directory: String) async throws {
    try Task.checkCancellation()
    guard isDirectory(directory), canonicalDirectory(directory).utf8.elementsEqual(directory.utf8) else {
      throw SessionPreviewBudget.changed
    }
  }
}
