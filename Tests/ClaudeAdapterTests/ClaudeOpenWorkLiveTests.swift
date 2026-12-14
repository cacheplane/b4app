import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// Opt-in live check of background agents against the installed `claude` CLI (D-272): an agent outlives
/// the turn that launched it, its end wakes Claude Code into a runtime turn that is acknowledged before
/// the agent closes, and Stop ends an agent that is still running. Needs `claude auth login`. Enabled only
/// with `B4APP_LIVE_CLAUDE=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1"))
struct ClaudeOpenWorkLiveTests {
  private struct Rig {
    let adapter: ClaudeAdapter
    let events: EventCollector
    let ref: NativeSessionRef
    let cwd: String

    static func start() async throws -> Rig {
      let adapter = ClaudeAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
      let events = EventCollector(adapter.events())
      let inspection = try await adapter.inspectConnection()
      try #require(inspection.authStatus == .authenticated, "Run `claude auth login` before the live test")
      let cwd = NSTemporaryDirectory() + "b4app-claude-agents-\(UUID().uuidString.prefix(8))"
      try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
      let ref = try await adapter.createSession(
        NewSessionInput(workingDirectory: cwd, model: "sonnet", permission: "bypassPermissions"))
      return Rig(adapter: adapter, events: events, ref: ref, cwd: cwd)
    }

    /// Sends `text` and waits for its turn to finish; returns the turn's native id.
    func turn(_ text: String) async throws -> String {
      let receipt = try await adapter.sendTurn(
        ref,
        input: TurnInput(
          operationId: UUID().uuidString, text: text, workingDirectory: cwd, model: "sonnet",
          permission: "bypassPermissions"))
      let turnId = try #require(receipt.nativeTurnId)
      let finished = try await events.waitFor(timeout: .seconds(240)) {
        $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId
      }
      #expect(finished.payload["outcome"]?.stringValue == "completed", "\(finished.payload)")
      return turnId
    }

    /// The background agents the turn opened, by item id.
    func agentsOpened(in turnId: String) async -> [String] {
      var ids: [String] = []
      for event in await events.events
      where event.nativeIds["turnId"] == turnId && event.payload["item"]?["agent"]?.boolValue == true {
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
    Use the Agent tool exactly once, with run_in_background set to true. The agent's whole task: run the \
    shell command `sleep %d`, then reply with the single word BLUE. After launching it, reply with just \
    the word: launched. Do not wait for the agent and do not check on it.
    """

  @Test func aBackgroundAgentOutlivesItsTurnAndWakesClaudeCode() async throws {
    let rig = try await Rig.start()
    let first = try await rig.turn(String(format: Self.launch, 15))
    let agent = try #require(await rig.agentsOpened(in: first).first, "Claude Code launched no agent")
    // The turn finished while the agent still runs.
    #expect(!(await rig.events.events.contains { Self.isClose($0, agent) }))

    let close = try await rig.events.waitFor(timeout: .seconds(240)) { Self.isClose($0, agent) }
    #expect(close.payload["item"]?["status"]?.stringValue == "completed")
    let all = await rig.events.events
    let ack = try #require(
      all.firstIndex { $0.kind == .turnAcknowledged && $0.payload["origin"]?.stringValue == "runtime" },
      "no runtime turn")
    let closeAt = try #require(all.firstIndex { Self.isClose($0, agent) })
    #expect(ack < closeAt, "the wake-up's acknowledgement comes before the agent's close")
    let wakeUp = try #require(all[ack].nativeIds["turnId"])
    let finished = try await rig.events.waitFor(timeout: .seconds(240)) {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == wakeUp
    }
    #expect(finished.payload["origin"]?.stringValue == "task-notification", "\(finished.payload)")
    await rig.log("wake")
    await rig.adapter.dispose()
  }

  /// A shell command run in the background, by Bash with `run_in_background` (D-292). `%@` is a token
  /// that makes the sleep findable by `pgrep`.
  private static let shellLaunch = """
    Run exactly this shell command with the Bash tool, with run_in_background set to true: \
    `sleep %d # %@`. Do not wait for it and do not check on it. Reply with just the word: started.
    """

  /// The background shell the turn opened, by item id.
  private func shellOpened(in turnId: String, _ rig: Rig) async -> String? {
    await rig.events.events.first {
      $0.nativeIds["turnId"] == turnId && $0.payload["item"]?["background"]?.boolValue == true
    }?.nativeIds["itemId"]
  }

  /// Whether a process whose arguments contain `token` is running.
  private static func running(_ token: String) -> Bool {
    let pgrep = Process()
    pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    pgrep.arguments = ["-f", token]
    pgrep.standardOutput = FileHandle.nullDevice
    try? pgrep.run()
    pgrep.waitUntilExit()
    return pgrep.terminationStatus == 0
  }

  @Test func aBackgroundShellOutlivesItsTurnAndWakesClaudeCode() async throws {
    let rig = try await Rig.start()
    let token = "b4app-live-\(UUID().uuidString.prefix(8))"
    let first = try await rig.turn(String(format: Self.shellLaunch, 20, token))
    let shell = try #require(await shellOpened(in: first, rig), "Claude Code ran no background shell")
    #expect(!(await rig.events.events.contains { Self.isClose($0, shell) }))
    let close = try await rig.events.waitFor(timeout: .seconds(240)) { Self.isClose($0, shell) }
    #expect(close.payload["item"]?["status"]?.stringValue == "completed", "\(close.payload)")
    #expect(close.nativeIds["turnId"] == first)
    let all = await rig.events.events
    let ack = try #require(
      all.firstIndex { $0.kind == .turnAcknowledged && $0.payload["origin"]?.stringValue == "runtime" },
      "no runtime turn")
    let closeAt = try #require(all.firstIndex { Self.isClose($0, shell) })
    #expect(ack < closeAt, "the wake-up's acknowledgement comes before the shell's close")
    await rig.log("shell wake")
    await rig.adapter.dispose()
  }

  /// Claude Code's `interrupt` spares a background shell, so the adapter's Stop sends `stop_task`: the
  /// shell's process ends and its row closes `stopped` from Claude Code's own notification, before the
  /// adapter's wait would close it.
  @Test func stopEndsARunningBackgroundShell() async throws {
    let rig = try await Rig.start()
    await rig.adapter.setStopWait(.seconds(120))
    let token = "b4app-live-\(UUID().uuidString.prefix(8))"
    let first = try await rig.turn(String(format: Self.shellLaunch, 300, token))
    let shell = try #require(await shellOpened(in: first, rig), "Claude Code ran no background shell")
    #expect(Self.running(token), "the shell's sleep is running")
    // An interrupt alone (the turn Stop) leaves it running.
    _ = try await rig.adapter.interrupt(rig.ref, turn: ActiveTurnRef(nativeTurnId: first))
    try await Task.sleep(for: .seconds(5))
    #expect(Self.running(token), "interrupt ended the background shell")
    #expect(!(await rig.events.events.contains { Self.isClose($0, shell) }))

    try await rig.adapter.stopOpenWork(rig.ref)
    let close = try await rig.events.waitFor(timeout: .seconds(60)) { Self.isClose($0, shell) }
    #expect(close.payload["item"]?["status"]?.stringValue == "stopped", "\(close.payload)")
    try await Task.sleep(for: .seconds(2))
    #expect(!Self.running(token), "the shell's sleep still runs")
    await rig.log("shell stop")
    await rig.adapter.dispose()
  }

  @Test func stopEndsARunningBackgroundAgent() async throws {
    let rig = try await Rig.start()
    let first = try await rig.turn(String(format: Self.launch, 300))
    let agent = try #require(await rig.agentsOpened(in: first).first, "Claude Code launched no agent")
    #expect(!(await rig.events.events.contains { Self.isClose($0, agent) }))

    try await rig.adapter.stopOpenWork(rig.ref)
    let close = try await rig.events.waitFor(timeout: .seconds(60)) { Self.isClose($0, agent) }
    #expect(close.payload["item"]?["status"]?.stringValue == "stopped", "\(close.payload)")
    // Any turn Claude Code starts for the stopped agent finishes: none is left running.
    try await Task.sleep(for: .seconds(15))
    let all = await rig.events.events
    let acknowledged = Set(all.filter { $0.kind == .turnAcknowledged }.compactMap { $0.nativeIds["turnId"] })
    let finished = Set(all.filter { $0.kind == .turnFinished }.compactMap { $0.nativeIds["turnId"] })
    #expect(acknowledged.isSubset(of: finished), "unfinished: \(acknowledged.subtracting(finished))")
    await rig.log("stop")
    await rig.adapter.dispose()
  }
}
