import CodexTestSupport
import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

/// Opt-in live check of sub-agents against the installed `codex app-server`: an agent that is not waited
/// for outlives the turn that spawned it and closes `completed` with its report, and `stopOpenWork` ends
/// one that is still running. Needs `codex login`. Enabled only with `B4APP_LIVE_CODEX=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX"] == "1"))
struct CodexOpenWorkLiveTests {
  private struct Rig {
    let adapter: CodexAdapter
    let events: EventCollector
    let ref: NativeSessionRef
    let cwd: String

    static func start() async throws -> Rig {
      let adapter = CodexAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
      let events = EventCollector(adapter.events())
      let inspection = try await adapter.inspectConnection()
      try #require(inspection.status == .ready, "Codex must be installed and compatible")
      try #require(inspection.authStatus == .authenticated, "Run `codex login` before the live test")
      let cwd = NSTemporaryDirectory() + "b4app-codex-agents-\(UUID().uuidString.prefix(8))"
      try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
      let ref = try await adapter.createSession(NewSessionInput(workingDirectory: cwd))
      return Rig(adapter: adapter, events: events, ref: ref, cwd: cwd)
    }

    /// Sends `text` and waits for its turn to finish; returns the turn's native id.
    func turn(_ text: String) async throws -> String {
      let receipt = try await adapter.sendTurn(
        ref, input: TurnInput(operationId: UUID().uuidString, text: text, workingDirectory: cwd))
      let turnId = try #require(receipt.nativeTurnId)
      let finished = try await events.waitFor(timeout: .seconds(240)) {
        $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId
      }
      #expect(finished.payload["outcome"]?.stringValue == "completed", "\(finished.payload)")
      return turnId
    }

    /// The sub-agents the turn opened, by item id.
    func agentsOpened(in turnId: String) async -> [String] {
      var ids: [String] = []
      for event in await events.events
      where event.kind == .toolStarted && event.nativeIds["turnId"] == turnId
        && event.payload["item"]?["agent"]?.boolValue == true
      {
        if let id = event.nativeIds["itemId"], !ids.contains(id) { ids.append(id) }
      }
      return ids
    }

    func log(_ label: String) async {
      for event in await events.events {
        let item = event.payload["item"]
        print(
          "live \(label):", event.kind.rawValue, event.nativeIds["turnId"] ?? "-",
          event.payload["origin"]?.stringValue ?? "", item?["agent"]?.boolValue == true ? "agent" : "",
          item?["status"]?.stringValue ?? "", event.payload["outcome"]?.stringValue ?? "")
      }
    }
  }

  private static func isClose(_ event: AdapterEvent, _ id: String) -> Bool {
    event.kind == .toolCompleted && event.nativeIds["itemId"] == id
      && event.payload["item"]?["status"]?.stringValue != "inProgress"
  }

  private static let launch = """
    Spawn exactly one sub-agent. Its whole task: run the shell command `sleep %d`, then reply with the \
    single word BLUE. After spawning it, reply with just the word: launched. Do not wait for the \
    sub-agent and do not check on it.
    """

  @Test func aSubAgentNotWaitedForOutlivesItsTurn() async throws {
    let rig = try await Rig.start()
    try await withCodexTestThread(rig.ref.nativeSessionId, tearDown: { await rig.adapter.dispose() }) {
      let first = try await rig.turn(String(format: Self.launch, 15))
      let agent = try #require(await rig.agentsOpened(in: first).first, "Codex spawned no sub-agent")
      await rig.log("outlive")
      // The turn finished while the agent still runs.
      #expect(!(await rig.events.events.contains { Self.isClose($0, agent) }))

      let close = try await rig.events.waitFor(timeout: .seconds(240)) { Self.isClose($0, agent) }
      #expect(close.payload["item"]?["status"]?.stringValue == "completed", "\(close.payload)")
      let output = close.payload["item"]?["output"]?.stringValue ?? ""
      #expect(!output.isEmpty, "the agent's report is on its close")
      let all = await rig.events.events
      let finishAt = try #require(
        all.firstIndex { $0.kind == .turnFinished && $0.nativeIds["turnId"] == first })
      let closeAt = try #require(all.firstIndex { Self.isClose($0, agent) })
      #expect(finishAt < closeAt, "the parent's turn finishes before the agent closes")
      // Whether Codex starts a parent turn at the child's end is recorded, not asserted.
      try await Task.sleep(for: .seconds(10))
      await rig.log("after")
    }
  }

  @Test func stopEndsARunningSubAgent() async throws {
    let rig = try await Rig.start()
    try await withCodexTestThread(rig.ref.nativeSessionId, tearDown: { await rig.adapter.dispose() }) {
      let first = try await rig.turn(String(format: Self.launch, 300))
      let agent = try #require(await rig.agentsOpened(in: first).first, "Codex spawned no sub-agent")
      #expect(!(await rig.events.events.contains { Self.isClose($0, agent) }))

      try await rig.adapter.stopOpenWork(rig.ref)
      let close = try await rig.events.waitFor(timeout: .seconds(60)) { Self.isClose($0, agent) }
      #expect(close.payload["item"]?["status"]?.stringValue == "stopped", "\(close.payload)")
      await rig.log("stop")
    }
  }
}
