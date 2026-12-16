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

  /// A shell command run in the background, by Bash with `run_in_background`: a background task (the
  /// background tasks design, "Claude Code"). `%@` is a token that makes the sleep findable by `pgrep`.
  private static let shellLaunch = """
    Run exactly this shell command with the Bash tool, with run_in_background set to true: \
    `sleep %d # %@`. Do not wait for it and do not check on it. Reply with just the word: started.
    """

  /// The task the turn's background shell was reported as (its `started` report).
  private func shellStarted(in turnId: String, _ rig: Rig) async -> BackgroundTaskReport? {
    await rig.events.events.compactMap(\.backgroundTaskReport).first {
      $0.phase == .started && $0.nativeTurnId == turnId
    }
  }

  private static func isEnd(_ event: AdapterEvent, _ task: String) -> Bool {
    event.backgroundTaskReport?.nativeId == task && event.backgroundTaskReport?.phase == .ended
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

  /// The shell is reported in its turn, its step closes before the turn finishes, it outlives the turn and
  /// ends `completed`, and its end wakes Claude Code into a runtime turn.
  @Test func aBackgroundShellIsReportedOutlivesItsTurnAndEndsCompleted() async throws {
    let rig = try await Rig.start()
    let token = "b4app-live-\(UUID().uuidString.prefix(8))"
    let first = try await rig.turn(String(format: Self.shellLaunch, 20, token))
    let started = try #require(await shellStarted(in: first, rig), "Claude Code reported no background shell")
    let task = started.nativeId
    let step = try #require(started.nativeItemId, "the report names no step")
    let before = await rig.events.events
    let stepClose = try #require(
      before.firstIndex { Self.isClose($0, step) }, "the shell's step never closed")
    let finished = try #require(
      before.firstIndex { $0.kind == .turnFinished && $0.nativeIds["turnId"] == first })
    #expect(stepClose < finished, "the step closes before the turn finishes")
    #expect(!before.contains { Self.isEnd($0, task) }, "the shell ended inside its turn")

    let end = try await rig.events.waitFor(timeout: .seconds(240)) { Self.isEnd($0, task) }
    #expect(end.backgroundTaskReport?.outcome == "completed", "\(end.payload)")
    try await rig.events.waitFor(timeout: .seconds(240)) {
      $0.kind == .turnAcknowledged && $0.payload["origin"]?.stringValue == "runtime"
    }
    let all = await rig.events.events
    let endAt = try #require(all.firstIndex { Self.isEnd($0, task) })
    let ack = try #require(
      all.firstIndex { $0.kind == .turnAcknowledged && $0.payload["origin"]?.stringValue == "runtime" })
    #expect(endAt < ack, "the runtime turn follows the shell's end")
    await rig.log("shell wake")
    await rig.adapter.dispose()
  }

  /// The turn's `interrupt` spares a background shell; `stopBackgroundTask` (`stop_task`) ends it: an
  /// `ended` report `stopped` arrives from Claude Code's notification and the process is gone.
  @Test func stopBackgroundTaskEndsARunningShell() async throws {
    let rig = try await Rig.start()
    let token = "b4app-live-\(UUID().uuidString.prefix(8))"
    let first = try await rig.turn(String(format: Self.shellLaunch, 300, token))
    let task = try #require(await shellStarted(in: first, rig), "Claude Code reported no background shell")
      .nativeId
    #expect(Self.running(token), "the shell's sleep is running")
    // An interrupt alone (the turn's Stop) leaves it running.
    _ = try await rig.adapter.interrupt(rig.ref, turn: ActiveTurnRef(nativeTurnId: first))
    try await Task.sleep(for: .seconds(5))
    #expect(Self.running(token), "interrupt ended the background shell")
    #expect(!(await rig.events.events.contains { Self.isEnd($0, task) }))

    try await rig.adapter.stopBackgroundTask(rig.ref, nativeId: task, stopHandle: nil)
    let end = try await rig.events.waitFor(timeout: .seconds(60)) { Self.isEnd($0, task) }
    #expect(end.backgroundTaskReport?.outcome == "stopped", "\(end.payload)")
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
