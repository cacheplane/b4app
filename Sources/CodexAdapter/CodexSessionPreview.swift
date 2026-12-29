import Foundation
import WorkspaceProtocol

/// A fresh app-server can read an unloaded thread. Never use ensureLoaded here.
struct CodexSessionPreview {
  let authentication: CodexAuthentication
  let server: CodexAppServer
  let deadline: ContinuousClock.Instant

  private func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
    try Task.checkCancellation()
    let remaining = ContinuousClock.now.duration(to: deadline)
    guard remaining > .zero else { throw CancellationError() }
    do { return try await server.request(method, params, timeout: remaining) } catch {
      throw WorkspaceError(.endpointUnavailable, "Cannot read this session.")
    }
  }

  private func verifyAccount(_ ref: NativeSessionRef) async throws {
    let account = try await request("account/read", CodexProtocol.accountReadParams())
    guard let scope = try authentication.account(from: account)?.nativeScope, !scope.isEmpty,
      scope == ref.nativeScope
    else { throw SessionPreviewBudget.changed }
  }

  private func checkThread(_ ref: NativeSessionRef) async throws {
    let read = try await request("thread/read", CodexProtocol.threadReadParams(threadId: ref.nativeSessionId))
    guard let t = read["thread"], t["id"]?.stringValue == ref.nativeSessionId,
      t["ephemeral"] == false, t["parentThreadId"].map({ $0.isNull }) != false,
      let source = t["source"], CodexProtocol.discoverySources.contains(source)
    else { throw SessionPreviewBudget.changed }
    try ref.checkImportDirectory(t["cwd"]?.stringValue)
    switch t["status"]?["type"]?.stringValue {
    case "notLoaded", "idle": break
    case "active": throw SessionPreviewBudget.busy
    default: throw SessionPreviewBudget.changed
    }
  }
  func read(_ ref: NativeSessionRef) async throws -> ThreadPreview.Result {
    try await verifyAccount(ref)
    try await checkThread(ref)
    let page = try await request(
      "thread/turns/list",
      ["threadId": .string(ref.nativeSessionId), "itemsView": "full", "sortDirection": "desc", "limit": 8])
    if page["data"]?.arrayValue?.contains(where: { $0["status"]?.stringValue == "inProgress" }) == true {
      throw SessionPreviewBudget.busy
    }
    let pair = Self.extract(page)
    try await checkThread(ref)
    try await verifyAccount(ref)
    try Task.checkCancellation()
    return pair
  }

  static func extract(_ page: JSONValue) -> ThreadPreview.Result {
    guard let turns = page["data"]?.arrayValue, turns.count <= 8,
      turns.allSatisfy(CodexProtocol.isFullTurn),
      zip(turns, turns.dropFirst()).allSatisfy({ pair in
        guard let newer = pair.0["startedAt"]?.numberValue, let older = pair.1["startedAt"]?.numberValue
        else { return false }
        return newer >= older
      }),
      Set(turns.compactMap { $0["id"]?.stringValue }).count == turns.count,
      let turn = turns.first, turn["status"]?.stringValue == "completed",
      let items = turn["items"]?.arrayValue
    else { return .unavailable }
    var seen = Set<String>()
    var user: String?
    var answer: String?
    for item in items {
      guard let id = item["id"]?.stringValue, seen.insert(id).inserted else { return .unavailable }
      switch item["type"]?.stringValue {
      case "userMessage":
        guard let blocks = item["content"]?.arrayValue,
          blocks.allSatisfy({ $0["type"]?.stringValue == "text" })
        else { return .unavailable }
        user = blocks.compactMap { $0["text"]?.stringValue }.joined(separator: " ")
        answer = nil
      case "agentMessage" where item["phase"]?.stringValue == "final_answer":
        answer = item["text"]?.stringValue
      default: break
      }
    }
    guard let user else { return .unavailable }
    return PreviewText.pair(user, answer)
  }
}
