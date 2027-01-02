import B4Adapter
import Foundation
import WorkspaceProtocol

@testable import Coordinator
@testable import WorkspaceStorage

/// Opt in with a private, loopback B4 server. Provider credentials stay in that server.
enum ProtocolRuntimeCheck {
  enum Failure: Error {
    case configuration, discovery, start, acknowledgement, settlement, transcript, replay, tool, stop, reopen,
      permission, partial
  }

  static func exercise(_ scope: AccountScope) async throws {
    let env = ProcessInfo.processInfo.environment
    guard let mode = env["B4APP_COORDINATOR_CHECK"], ["fixture", "live"].contains(mode),
      let url = env["B4APP_COORDINATOR_URL"], let parts = URLComponents(string: url),
      parts.scheme == "http", parts.host == "127.0.0.1", let port = parts.port, (1...65535).contains(port),
      url == "http://127.0.0.1:\(port)"
    else { throw Failure.configuration }
    var context = await scope.sessions.context
    context.configureProtocolExecution(
      flavor: .local, accountHubURL: nil, bundleID: "com.cacheplane.b4app.local.coordinator",
      bundleFlavor: "local")
    guard context.protocolTransport != nil else { throw Failure.configuration }
    let sessions = SessionService(context: context)
    let reopened = SessionService(context: context)
    do {
      try await verify(
        sessions, reopened: reopened, database: scope.database, url: url, fixture: mode == "fixture")
    } catch {
      await sessions.shutdown()
      await reopened.shutdown()
      throw error
    }
    await reopened.shutdown()
  }

  private static func verify(
    _ sessions: SessionService, reopened: SessionService, database: WorkspaceDatabase,
    url: String, fixture: Bool
  ) async throws {
    let catalog = ConnectionCatalog.Params(url: url, peerProfile: .b4, authMode: .none)
    let agent = "/chat#agent"
    let thread = UUID().uuidString.lowercased()
    let operation = UUID().uuidString.lowercased()
    let prompt = fixture ? "smoke-ui-stream" : "Reply with exactly the word pong and nothing else."
    let expected = fixture ? "Streaming fixture reply arrives in several pieces." : "pong"
    var stage = Failure.discovery
    do {
      let profile = try await sessions.addProtocolConnection(catalog.add(agentId: agent, label: nil))
      stage = .start
      let started = try await sessions.threadStart(
        .init(threadId: thread, connectionId: profile.connection.id, text: prompt),
        operationId: operation, fromAnotherDevice: false)
      guard started.thread.nativeThreadId == thread, started.turn.submission == .acknowledged,
        let root = started.turn.nativeTurnId
      else { throw Failure.acknowledgement }
      // No manual refresh here. The passive subscription must deliver settlement on its own.
      if fixture {
        stage = .partial
        try await waitForPartialReply(database, thread: thread, operation: operation, expected: expected)
      }
      stage = .settlement
      try await waitForTurn(database, operation: operation, outcome: .completed)
      stage = .transcript
      try await verifyReply(database, thread: thread, prompt: prompt, expected: expected)
      await sessions.shutdown()

      stage = .reopen
      _ = try await reopened.threadReconcile(.init(threadId: thread))
      stage = .replay
      let duplicate = try await reopened.turnSend(
        .init(threadId: thread, text: prompt), operationId: operation)
      guard duplicate.turn.id == started.turn.id, duplicate.turn.nativeTurnId == root,
        duplicate.turn.outcome == .completed, try database.turns(threadId: thread).count == 1
      else { throw Failure.replay }
      try await verifyReply(database, thread: thread, prompt: prompt, expected: expected)

      stage = .stop
      // A final model step can legitimately finish after Stop. Hold a real tool instead so the
      // graph must drain before the next model step. The runner owns both temporary files.
      let long =
        fixture
        ? "smoke-stop"
        : "Call fixture_lookup exactly once with query hold-for-stop, then report the answer."
      let next = UUID().uuidString.lowercased()
      let active = try await reopened.turnSend(.init(threadId: thread, text: long), operationId: next)
      guard let run = active.turn.nativeTurnId, run != root, active.turn.status == .running else {
        throw Failure.acknowledgement
      }
      try await stopDuringTool(reopened, thread: thread, turn: active.turn.id)
      try await waitForTurn(database, operation: next, outcome: .cancelled)
      _ = try await reopened.threadReconcile(.init(threadId: thread))
      guard try database.turn(operationId: operation)?.outcome == .completed,
        try database.turn(operationId: next)?.outcome == .cancelled,
        try database.turns(threadId: thread).count == 2
      else { throw Failure.reopen }
      if fixture {
        stage = .permission
        try await verifyPermission(reopened, database, profile.connection.id, decision: .allowOnce)
        try await verifyPermission(reopened, database, profile.connection.id, decision: .deny)
      }
    } catch let failure as Failure {
      throw failure
    } catch {
      // Never surface a transport error containing a URL, a provider reply or a credential.
      throw stage
    }
  }

  private static func verifyPermission(
    _ sessions: SessionService, _ database: WorkspaceDatabase, _ connectionID: String,
    decision: RuntimeDecision
  ) async throws {
    let thread = UUID().uuidString.lowercased()
    let operation = UUID().uuidString.lowercased()
    let prompt = decision == .allowOnce ? "smoke-allow" : "smoke-denied"
    _ = try await sessions.threadStart(
      .init(threadId: thread, connectionId: connectionID, text: prompt),
      operationId: operation, fromAnotherDevice: false)
    let deadline = ContinuousClock.now + .seconds(45)
    while try database.pendingRuntimeRequests(threadId: thread).isEmpty {
      guard ContinuousClock.now < deadline else { throw Failure.permission }
      try await Task.sleep(for: .milliseconds(50))
    }
    let pending = try database.pendingRuntimeRequests(threadId: thread)
    guard pending.count == 1, let request = pending.first else { throw Failure.permission }
    // Reopen the observer while a settled Run still needs a permission decision.
    // The explicit read and the observer must agree without answering or resubmitting.
    _ = try await sessions.threadReconcile(.init(threadId: thread))
    guard try database.pendingRuntimeRequests(threadId: thread).map(\.id) == [request.id],
      try database.turn(operationId: operation)?.status == .waitingForUser
    else { throw Failure.permission }
    _ = try await sessions.requestRespond(.init(requestId: request.id, decision: decision))
    try await waitForTurn(database, operation: operation, outcome: .completed)
    guard try database.pendingRuntimeRequests(threadId: thread).isEmpty else { throw Failure.permission }
    // The proxy withheld an accepted continuation. Even a settled transcript
    // cannot substitute for a matching receipt in the private operation ledger.
    while try database.read({ connection in
      try connection.execute(
        """
        SELECT 1 FROM "protocolOperations" WHERE "threadId"=$1 AND kind='input.respond'
          AND status='accepted' AND receipt IS NOT NULL AND "acceptedRunId" IS NOT NULL
        """, [thread]
      ).rows.count != 1
    }) {
      guard ContinuousClock.now < deadline else { throw Failure.permission }
      try await Task.sleep(for: .milliseconds(50))
    }
    // The transcript is mirrored. Neither the tool's arguments nor its result belong in this row.
    let tools = try database.displayItems(threadId: thread).filter { $0.role == .tool }
    let status: JSONValue = decision == .allowOnce ? "completed" : "declined"
    guard tools.count == 1, tools.first?.type == "toolCall",
      tools.first?.payload == ["name": "fixture_guarded", "status": status]
    else { throw Failure.tool }
    // Tool proposals can have an empty assistant message before the final text.
    try await verifyReply(
      database, thread: thread, prompt: prompt,
      expected: decision == .allowOnce ? "The tool ran once." : "The guarded tool was refused.",
      toolProposal: true)
  }

  private static func stopDuringTool(_ sessions: SessionService, thread: String, turn: String) async throws {
    guard let path = ProcessInfo.processInfo.environment["B4APP_COORDINATOR_TOOL_LOG"],
      path.hasSuffix("/tool-calls.jsonl")
    else { throw Failure.configuration }
    let deadline = ContinuousClock.now + .seconds(45)
    while !FileManager.default.fileExists(atPath: path) {
      guard ContinuousClock.now < deadline else { throw Failure.tool }
      try await Task.sleep(for: .milliseconds(50))
    }
    defer { try? Data().write(to: URL(fileURLWithPath: path + ".release"), options: .withoutOverwriting) }
    let stopping = try await sessions.turnInterrupt(
      .init(threadId: thread), operationId: UUID().uuidString.lowercased())
    guard stopping.turn.id == turn, stopping.turn.status == .stopping, stopping.turn.outcome == nil else {
      throw Failure.stop
    }
  }

  private static func waitForPartialReply(
    _ database: WorkspaceDatabase, thread: String, operation: String, expected: String
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(45)
    while ContinuousClock.now < deadline {
      let items = try database.displayItems(threadId: thread)
      let live = items.last { $0.role == .assistant && $0.isLiveReply }
      if let text = live?.payload["text"]?.stringValue,
        !text.isEmpty, text != expected, expected.hasPrefix(text)
      {
        return
      }
      if try database.turn(operationId: operation)?.status == .terminal { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw Failure.partial
  }

  private static func waitForTurn(
    _ database: WorkspaceDatabase, operation: String, outcome: TurnOutcome
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(45)
    while ContinuousClock.now < deadline {
      guard let turn = try database.turn(operationId: operation) else { throw Failure.acknowledgement }
      if turn.status == .terminal {
        guard turn.outcome == outcome else { throw Failure.settlement }
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw outcome == .cancelled ? Failure.stop : Failure.settlement
  }

  /// A run that is over before its submission returns ends the turn by its receipt, before the observer has
  /// read the last image, so this looks again for a while. It is kept shorter than the observer's own
  /// 30-second reread, which makes it unlikely, not impossible, that the reread stands in for a missed end.
  private static func verifyReply(
    _ database: WorkspaceDatabase, thread: String, prompt: String, expected: String,
    toolProposal: Bool = false
  ) async throws {
    func settled() throws -> Bool {
      let messages = try database.displayItems(threadId: thread)
      func texts(_ role: DisplayItemRole) -> [String] {
        messages.filter { $0.role == role }.compactMap {
          $0.payload["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
      }
      let reply = texts(.assistant)
      return texts(.user) == [prompt]
        && (reply == [expected] || (toolProposal && reply == ["", expected]))
        // A reply that has settled no longer says it is growing.
        && !messages.contains { $0.role == .assistant && $0.isLiveReply }
    }
    let deadline = ContinuousClock.now + .seconds(10)
    while try !settled() {
      guard ContinuousClock.now < deadline else { throw Failure.transcript }
      try await Task.sleep(for: .milliseconds(50))
    }
  }
}
