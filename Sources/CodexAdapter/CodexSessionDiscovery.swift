import Foundation
import WorkspaceProtocol

/// Read only the provider's index. A list must never resume, repair or read a thread.
struct CodexSessionDiscovery {
  let authentication: CodexAuthentication
  let server: CodexAppServer
  let expectedScope: String
  let deadline: ContinuousClock.Instant

  private static func samePath(_ lhs: String?, _ rhs: String?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): true
    case (.some(let l), .some(let r)): l.utf8.elementsEqual(r.utf8)
    default: false
    }
  }

  private func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
    try Task.checkCancellation()
    let remaining = ContinuousClock.now.duration(to: deadline)
    guard remaining > .zero else {
      throw WorkspaceError(.endpointUnavailable, "Session discovery timed out.")
    }
    do {
      return try await server.request(method, params, timeout: remaining)
    } catch let error as WorkspaceError
      where [-32601.0, -32602.0].contains(error.details?["rpcCode"]?.numberValue ?? 0)
    {
      throw WorkspaceError(.unsupportedCapability, "Update Codex to list indexed sessions.")
    } catch {
      // JSON-RPC error data can include paths and transcript text.
      throw WorkspaceError(.endpointUnavailable, "Could not read the Codex session index.")
    }
  }

  private func checkScope() async throws {
    let result = try await request("account/read", CodexProtocol.accountReadParams())
    guard let actual = try authentication.account(from: result)?.nativeScope, !actual.isEmpty,
      !expectedScope.isEmpty
    else {
      throw WorkspaceError(.authRequired, "Sign in before listing sessions.")
    }
    guard actual == expectedScope else {
      throw WorkspaceError(.identityChanged, "The account changed. Check the connection again.")
    }
  }

  func read() async throws -> NativeSessionPage {
    try await checkScope()
    var page = NativeSessionPage()
    var cursor: String?
    var cursors = Set<String>()
    var positions = [String: Int]()
    let invalid = WorkspaceError(.protocolInvalid, "The session index returned an invalid page.")
    for _ in 0..<4 {
      let reply = try await request("thread/list", CodexProtocol.threadListParams(cursor: cursor))
      guard let rows = reply["data"]?.arrayValue, rows.count <= 50 else { throw invalid }
      cursor = nil
      if let next = reply["nextCursor"], !next.isNull {
        guard let value = next.stringValue, !value.isEmpty, value.utf8.count <= 4096,
          cursors.insert(value).inserted
        else { throw invalid }
        cursor = value
      }
      for row in rows {
        if row["ephemeral"] == true || row["parentThreadId"].map({ !$0.isNull }) == true { continue }
        if let source = row["source"], !CodexProtocol.discoverySources.contains(source) { continue }
        guard row["source"] != nil, row["ephemeral"] == false,
          let id = row["id"]?.stringValue, id.utf8.count <= 256, id.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil,
          let status = row["status"]?["type"]?.stringValue, ["active", "idle", "notLoaded"].contains(status),
          let time = row["updatedAt"]?.numberValue, (0...253402300799).contains(time), time.rounded() == time
        else { page.skipped += 1; continue }
        if let position = positions[id] {
          if status == "active" { page.items[position].busy = true }
          if !Self.samePath(page.items[position].workingDirectory, row["cwd"]?.stringValue) {
            page.items[position].ambiguous = true
            page.items[position].workingDirectory = nil
          }
          continue
        }
        // A later row in this bounded page can still disqualify a retained session.
        guard page.items.count < SessionDiscoveryBudget.maxItems else { page.limited = true; continue }
        positions[id] = page.items.count
        page.items.append(
          NativeSessionSummary(
            nativeSessionId: id, workingDirectory: row["cwd"]?.stringValue,
            name: row["name"]?.stringValue,
            updatedAt: Timestamp.string(from: Date(timeIntervalSince1970: time)), busy: status == "active"))
      }
      if cursor == nil || page.items.count == SessionDiscoveryBudget.maxItems { break }
    }
    try await checkScope()
    try Task.checkCancellation()
    page.limited = page.limited || cursor != nil
    page.items.sort { lhs, rhs in
      if lhs.updatedAt == rhs.updatedAt { return lhs.nativeSessionId < rhs.nativeSessionId }
      return (lhs.updatedAt ?? "") > (rhs.updatedAt ?? "")
    }
    return page
  }
}
