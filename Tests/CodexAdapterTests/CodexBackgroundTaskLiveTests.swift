import CodexTestSupport
import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol

@testable import CodexAdapter

/// Opt-in live checks 7 to 9 of the background tasks design (how `codex app-server` 0.166 lists, keeps
/// and ends background terminals), read from the raw wire through `CodexAppServer` because the adapter
/// drops what these checks need. Each test prints its observation as lines beginning `live check N:`.
/// The model is passed explicitly (`gpt-6.2-sol`) on `thread/start` and `turn/start`.
///
/// A zsh `-c` script whose last command is simple execs it, so `sleep 300 # <token>` runs as a plain
/// `sleep 300` and loses its comment. The token is therefore also the sleep's fraction of a second
/// (`sleep 300.<token> # <token>`), so the `sleep` process itself carries it and every process found
/// or killed here is one whose command line holds this run's token. Run it with the environment
/// scrubbed (`env -i HOME PATH USER ...`). Enabled only with `B4APP_LIVE_CODEX=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX"] == "1"))
struct CodexBackgroundTaskLiveTests {
  static let model = "gpt-6.2-sol"

  /// One inbound message as it arrived.
  struct Seen: Sendable {
    let at: Date
    let method: String
    let params: JSONValue
    let isRequest: Bool
    var threadId: String? { params["threadId"]?.stringValue }
    var item: JSONValue? { params["item"] }
  }

  actor Recorder {
    private(set) var seen: [Seen] = []
    private(set) var exit: (at: Date, status: WorkspacePlatform.ExitStatus, stderr: String)?
    func add(_ seen: Seen) { self.seen.append(seen) }
    func exited(_ status: WorkspacePlatform.ExitStatus, _ stderr: String) { exit = (Date(), status, stderr) }
  }

  /// A terminal's id pair as `thread/backgroundTerminals/list` gives it.
  struct Terminal: Sendable {
    let itemId: String
    let processId: String
    let osPid: Int?
    let command: String
  }

  struct Rig {
    let server: CodexAppServer
    let recorder: Recorder
    let cwd: String
    let token: String

    static func start(_ label: String) async throws -> Rig {
      let environment = ProcessInfo.processInfo.environment
      let found = try #require(
        ExecutableLocator.find("codex", explicitPath: nil, environment: environment), "codex not found")
      let cwd = NSTemporaryDirectory() + "b4app-codex-tasks-\(UUID().uuidString.prefix(8))"
      try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
      let server = CodexAppServer(
        options: CodexAppServer.Options(
          executablePath: found.path, environment: environment, clientVersion: "live-test",
          requestTimeout: .seconds(60)))
      try await server.ensureStarted()
      let recorder = Recorder()
      let token = String(Int.random(in: 10_000_001...99_999_999))
      print("live \(label): token \(token) cwd \(cwd)")
      let inbound = await server.inbound
      Task {
        for await event in inbound {
          switch event {
          case .message(.notification(let method, let params), _):
            await recorder.add(Seen(at: Date(), method: method, params: params, isRequest: false))
          case .message(.request(let id, let method, let params), _):
            await recorder.add(Seen(at: Date(), method: method, params: params, isRequest: true))
            print("live \(label): unexpected server request \(method)")
            try? await server.respondError(id: id, code: -32601, message: "Declined by the live check.")
          case .message:
            break
          case .exited(_, let status, let stderr):
            await recorder.exited(status, stderr)
          }
        }
      }
      return Rig(server: server, recorder: recorder, cwd: cwd, token: token)
    }

    var all: [Seen] { get async { await recorder.seen } }

    /// `sleep <seconds>.<token> # <token>`: the token is on the `sleep` process's own command line.
    func sleep(_ seconds: Int) -> String { "sleep \(seconds).\(token) # \(token)" }

    func startThread() async throws -> String {
      let result = try await server.request(
        "thread/start",
        CodexProtocol.threadStartParams(
          cwd: cwd,
          policy: CodexProtocol.ThreadPolicy(approvalPolicy: "never", sandbox: "danger-full-access"),
          model: CodexBackgroundTaskLiveTests.model))
      return try #require(result["thread"]?["id"]?.stringValue, "thread/start gave no id: \(result)")
    }

    /// Starts a turn and waits for its `turn/completed`; returns the turn's id.
    func turn(_ threadId: String, _ text: String, timeout: Duration = .seconds(300)) async throws -> String {
      let result = try await server.request(
        "turn/start",
        CodexProtocol.turnStartParams(
          threadId: threadId, text: text, cwd: cwd, model: CodexBackgroundTaskLiveTests.model))
      let turnId = try #require(result["turn"]?["id"]?.stringValue, "turn/start gave no id: \(result)")
      let done = try await waitFor(timeout: timeout) { seen in
        seen.last { $0.method == "turn/completed" && $0.params["turn"]?["id"]?.stringValue == turnId }
      }
      print("live turn \(turnId): \(done.params["turn"]?["status"]?.stringValue ?? "-")")
      return turnId
    }

    /// Polls until `find` gives a value for the messages so far; throws on timeout.
    func waitFor<T>(timeout: Duration, _ find: ([Seen]) -> T?) async throws -> T {
      let deadline = ContinuousClock.now.advanced(by: timeout)
      while ContinuousClock.now < deadline {
        if let found = find(await all) { return found }
        try await Task.sleep(for: .milliseconds(250))
      }
      throw WorkspaceError(.endpointUnavailable, "timed out waiting after \(timeout)")
    }

    /// The first `commandExecution` item started with this run's token, and the thread it came on.
    func tokenItem(timeout: Duration = .seconds(240)) async throws -> (itemId: String, threadId: String) {
      try await waitFor(timeout: timeout) { seen in
        seen.first {
          $0.method == "item/started" && $0.item?["type"]?.stringValue == "commandExecution"
            && $0.item?["command"]?.stringValue?.contains(token) == true
        }.flatMap { seen in
          guard let id = seen.item?["id"]?.stringValue, let thread = seen.threadId else { return nil }
          return (id, thread)
        }
      }
    }

    func completed(_ itemId: String) async -> Seen? {
      await all.first { $0.method == "item/completed" && $0.item?["id"]?.stringValue == itemId }
    }

    /// `thread/backgroundTerminals/list`; an error is returned as its message.
    func list(_ threadId: String) async -> Result<[Terminal], WorkspaceError> {
      do {
        let result = try await server.request(
          "thread/backgroundTerminals/list", ["threadId": .string(threadId)])
        let terminals = (result["data"]?.arrayValue ?? []).compactMap { entry -> Terminal? in
          guard let itemId = entry["itemId"]?.stringValue, let processId = entry["processId"]?.stringValue
          else { return nil }
          return Terminal(
            itemId: itemId, processId: processId, osPid: entry["osPid"]?.numberValue.map { Int($0) },
            command: entry["command"]?.stringValue ?? "")
        }
        return .success(terminals)
      } catch {
        return .failure(WorkspaceError.from(error))
      }
    }

    func describe(_ listed: Result<[Terminal], WorkspaceError>) -> String {
      switch listed {
      case .success(let terminals):
        return "["
          + terminals.map { "\($0.itemId) pid=\($0.osPid ?? -1) \($0.command)" }.joined(separator: "; ")
          + "]"
      case .failure(let error):
        return "error \(error.details?["rpcCode"]?.numberValue.map { Int($0) } ?? 0): \(error.message)"
      }
    }

    func names(_ listed: Result<[Terminal], WorkspaceError>, _ itemId: String) -> Bool {
      guard case .success(let terminals) = listed else { return false }
      return terminals.contains { $0.itemId == itemId || $0.command.contains(token) }
    }

    func terminate(_ threadId: String, processId: String) async throws -> JSONValue {
      try await server.request(
        "thread/backgroundTerminals/terminate",
        ["threadId": .string(threadId), "processId": .string(processId)])
    }

    func clean(_ threadId: String) async throws -> JSONValue {
      try await server.request("thread/backgroundTerminals/clean", ["threadId": .string(threadId)])
    }

    func loaded() async -> [String] {
      let result = try? await server.request("thread/loaded/list", [:])
      return (result?["data"]?.arrayValue ?? []).compactMap(\.stringValue)
    }

    /// Whether a process whose command line holds the token is running.
    func running() -> Bool { !Self.pids(matching: token, token: token).isEmpty }

    /// `pgrep -f pattern`, kept only where `ps` shows the token on the command line.
    static func pids(matching pattern: String, token: String) -> [Int32] {
      let found = Self.run("/usr/bin/pgrep", ["-f", pattern])
      return found.split(whereSeparator: \.isNewline).compactMap { Int32($0) }.filter {
        Self.run("/bin/ps", ["-o", "command=", "-p", String($0)]).contains(token)
      }
    }

    static func run(_ path: String, _ arguments: [String]) -> String {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: path)
      process.arguments = arguments
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = FileHandle.nullDevice
      guard (try? process.run()) != nil else { return "" }
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return String(decoding: data, as: UTF8.self)
    }

    /// SIGTERM, then SIGKILL, to every process carrying the token; checked before each signal.
    func killTokenProcesses() async {
      for signal in [SIGTERM, SIGKILL] {
        let pids = Self.pids(matching: token, token: token)
        if pids.isEmpty { return }
        for pid in pids { Foundation.kill(pid, signal) }
        try? await Task.sleep(for: .seconds(1))
      }
    }

    /// Writes the messages as JSONL under the temporary directory and prints the path.
    func dump(_ name: String) async {
      let lines = await all.map { seen -> String in
        let line: JSONValue = [
          "at": .number(seen.at.timeIntervalSince1970), "method": .string(seen.method), "params": seen.params,
        ]
        return (try? JSONCoding.encoder.encode(line)).map { String(decoding: $0, as: UTF8.self) } ?? ""
      }
      let path = NSTemporaryDirectory() + "\(name)-\(token).jsonl"
      try? (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
      print("live dump:", path)
    }

    func finish(_ name: String) async {
      await dump(name)
      await killTokenProcesses()
      await server.close()
      await killTokenProcesses()
      #expect(!running(), "a process with token \(token) outlived the check")
    }
  }

  /// Starts a rig, runs `body`, and always cleans up after it.
  private func withRig(_ label: String, _ body: (Rig, String) async throws -> Void) async throws {
    let rig = try await Rig.start(label)
    let thread: String
    do {
      thread = try await rig.startThread()
    } catch {
      await rig.finish(label)
      throw error
    }
    try await withCodexTestThread(thread, tearDown: { await rig.finish(label) }) {
      try await body(rig, thread)
    }
  }

  private static func launch(_ command: String) -> String {
    """
    Start the shell command `\(command)` and do not wait for it to finish: use a short yield so it \
    keeps running as a background terminal session. Do not append `&` and do not use nohup, setsid or \
    disown. Then reply with just the word: started. Do not check on the command.
    """
  }

  // MARK: - Check 7

  @Test func check7WhereASubAgentsTerminalIsListed() async throws {
    try await withRig("check7") { rig, parent in
      let command = rig.sleep(300)
      _ = try await rig.turn(
        parent,
        """
        Spawn exactly one sub-agent. Its whole task: start the shell command `\(command)` without waiting \
        for it to finish (use a short yield so it keeps running as a background terminal session; do not \
        append `&` and do not use nohup, setsid or disown), then reply with the single word STARTED \
        without waiting for the command. After spawning it, reply with just the word: launched. Do not \
        wait for the sub-agent and do not check on it.
        """)
      let child = try await rig.waitFor(timeout: .seconds(120)) { seen in
        seen.first {
          $0.item?["type"]?.stringValue == "subAgentActivity" && $0.item?["kind"]?.stringValue == "started"
        }?.item?["agentThreadId"]?.stringValue
      }
      let item = try await rig.tokenItem()
      print("live check 7: parent \(parent) child \(child) item \(item.itemId) on thread \(item.threadId)")
      // The child returns without waiting: its turn completes while the command runs.
      let childDone = try await rig.waitFor(timeout: .seconds(240)) { seen in
        seen.first { $0.method == "turn/completed" && $0.threadId == child }
      }
      let childTurn = childDone.params["turn"]?["id"]?.stringValue
      let parentBefore = await rig.list(parent)
      let childBefore = await rig.list(child)
      print("live check 7: before completed activity, parent lists \(rig.describe(parentBefore))")
      print("live check 7: before completed activity, child lists \(rig.describe(childBefore))")
      let underParent = rig.names(parentBefore, item.itemId)
      let underChild = rig.names(childBefore, item.itemId)
      #expect(underParent != underChild, "exactly one thread lists the terminal")

      let activity = try await rig.waitFor(timeout: .seconds(120)) { seen in
        seen.first {
          $0.item?["type"]?.stringValue == "subAgentActivity" && $0.item?["kind"]?.stringValue == "completed"
            && $0.method == "item/completed"
        }
      }
      print(
        "live check 7: completed activity on", activity.threadId ?? "-", "turn",
        activity.params["turnId"]?.stringValue ?? "-")
      #expect(activity.threadId == parent, "the completed activity is on the parent's thread")
      try await Task.sleep(for: .seconds(5))
      let parentAfter = await rig.list(parent)
      let childAfter = await rig.list(child)
      print("live check 7: after completed activity, parent lists \(rig.describe(parentAfter))")
      print("live check 7: after completed activity, child lists \(rig.describe(childAfter))")
      let itemDone = await rig.completed(item.itemId)
      print(
        "live check 7: item completed \(itemDone == nil ? "no" : "yes"), process running \(rig.running())")
      // The item's own turn, read from its `item/started`.
      let owner = await rig.all.first {
        $0.method == "item/started" && $0.item?["id"]?.stringValue == item.itemId
      }
      print(
        "live check 7: childTerminalThread =",
        underChild ? "child" : underParent ? "parent" : "neither",
        "itemTurn", owner?.params["turnId"]?.stringValue ?? "-",
        "survivesCompletedActivity", rig.names(underChild ? childAfter : parentAfter, item.itemId))
      #expect(!underParent, "a sub-agent's terminal is listed under the parent: Task B2 must filter by item")
      #expect(item.threadId == child, "the command came on the child's thread")
      #expect(
        owner?.params["turnId"]?.stringValue == childTurn, "the command is on the child's own turn")
      #expect(rig.names(childAfter, item.itemId), "survivesCompletedActivity: the child still lists it")
      #expect(!rig.names(parentAfter, item.itemId), "the parent does not list it after the activity")
      #expect(itemDone == nil, "the command did not end")
      #expect(rig.running(), "the process still runs")
    }
  }

  // MARK: - Check 8

  @Test func check8WhetherAnIdleThreadWithATerminalIsUnloaded() async throws {
    let first = try await idle(poll: false)
    #expect(first.running, "the terminal still runs after 150 s idle")
    #expect(first.listed, "list still names the terminal after 150 s idle")
    #expect(!first.closed, "no thread/closed arrived")
    if !first.running || !first.listed || first.closed {
      let second = try await idle(poll: true)
      print("live check 8: with a 10 s list poll:", second)
    }
  }

  private struct IdleResult: CustomStringConvertible {
    var running: Bool
    var listed: Bool
    var closed: Bool
    var loaded: Bool
    var description: String { "running=\(running) listed=\(listed) closed=\(closed) loaded=\(loaded)" }
  }

  private func idle(poll: Bool) async throws -> IdleResult {
    var outcome = IdleResult(running: false, listed: false, closed: false, loaded: false)
    try await withRig(poll ? "check8-poll" : "check8") { rig, thread in
      _ = try await rig.turn(thread, Self.launch(rig.sleep(900)))
      let item = try await rig.tokenItem()
      #expect(await rig.completed(item.itemId) == nil, "the command still runs at turn/completed")
      let idleFrom = Date()
      let deadline = ContinuousClock.now.advanced(by: .seconds(150))
      while ContinuousClock.now < deadline {
        try await Task.sleep(for: .seconds(10))
        if poll { print("live check 8 poll:", rig.describe(await rig.list(thread))) }
      }
      let after = await rig.all.filter { $0.at >= idleFrom }
      let closed = after.contains { $0.method == "thread/closed" && $0.threadId == thread }
      print("live check 8 (poll \(poll)): messages during idle:", after.map(\.method))
      let loaded = await rig.loaded().contains(thread)
      let listed = await rig.list(thread)
      outcome = IdleResult(
        running: rig.running(), listed: rig.names(listed, item.itemId), closed: closed, loaded: loaded)
      print("live check 8 (poll \(poll)): idleUnload", outcome, "list", rig.describe(listed))
    }
    return outcome
  }

  // MARK: - Check 9

  enum Ending: String, CaseIterable {
    case terminate, model, clean, stdinClose, signal
  }

  @Test func check9WhichEndingsGiveMinusOne() async throws {
    var rows: [String] = []
    for ending in Ending.allCases {
      try await withRig("check9-\(ending.rawValue)") { rig, thread in
        rows.append(try await end(rig, thread: thread, by: ending))
      }
    }
    print("live check 9: minusOneCauses")
    for row in rows { print("live check 9:", row) }
  }

  private func end(_ rig: Rig, thread: String, by ending: Ending) async throws -> String {
    _ = try await rig.turn(thread, Self.launch(rig.sleep(600)))
    let item = try await rig.tokenItem()
    #expect(await rig.completed(item.itemId) == nil, "the command still runs at turn/completed")
    let listed = await rig.list(thread)
    print("live check 9 \(ending): list \(rig.describe(listed))")
    guard case .success(let terminals) = listed,
      let terminal = terminals.first(where: { $0.itemId == item.itemId })
    else {
      Issue.record("the terminal is not listed before the \(ending) ending")
      return "\(ending.rawValue): not listed"
    }
    let endedAt = Date()
    var note = ""
    switch ending {
    case .terminate:
      note = "answer \(try await rig.terminate(thread, processId: terminal.processId))"
    case .model:
      _ = try await rig.turn(
        thread,
        """
        Stop the background command `\(rig.sleep(600))` that you started in the previous turn, by ending \
        the terminal session you started it in. Then reply with just the word: stopped.
        """)
      let actions = await rig.all.filter { $0.at >= endedAt }.compactMap { seen -> String? in
        if seen.method == "item/commandExecution/terminalInteraction" {
          return "stdin \(seen.params["stdin"] ?? .null) to \(seen.params["processId"]?.stringValue ?? "-")"
        }
        guard seen.method == "item/started", seen.item?["type"]?.stringValue != "agentMessage",
          seen.item?["type"]?.stringValue != "reasoning", seen.item?["type"]?.stringValue != "userMessage"
        else { return nil }
        return "\(seen.item?["type"]?.stringValue ?? "-") \(seen.item?["command"]?.stringValue ?? "")"
      }
      note = "model did: \(actions)"
    case .clean:
      note = "answer \(try await rig.clean(thread))"
    case .stdinClose:
      await rig.server.close()
      // The exit marker is yielded after `close()` returns.
      for _ in 0..<20 where await rig.recorder.exit == nil { try await Task.sleep(for: .milliseconds(250)) }
      let exitAt = await rig.recorder.exit
      note =
        "app-server exit \(exitAt.map { String(describing: $0.status) } ?? "not seen") after "
        + String(format: "%.1f s", exitAt.map { $0.at.timeIntervalSince(endedAt) } ?? -1)
    case .signal:
      let pids = Rig.pids(matching: "^sleep 600\\.\(rig.token)", token: rig.token)
      try #require(pids.count == 1, "pgrep found \(pids) for the sleep")
      note = "kill -TERM \(pids[0]) (osPid \(terminal.osPid ?? -1))"
      Foundation.kill(pids[0], SIGTERM)
    }
    let done = try? await rig.waitFor(timeout: .seconds(45)) { seen in
      seen.first { $0.method == "item/completed" && $0.item?["id"]?.stringValue == item.itemId }
    }
    let status = done?.item?["status"]?.stringValue ?? "-"
    let exitCode = done?.item?["exitCode"]?.numberValue.map { String(Int($0)) } ?? "-"
    let delay = done.map { String(format: "%.1f s", $0.at.timeIntervalSince(endedAt)) } ?? "-"
    // The late item/completed can come before the process has exited (a `clean` run saw it), so the
    // process is given up to 5 s to go.
    let runningAtCompletion = rig.running()
    var gone = !runningAtCompletion
    let goneBy = ContinuousClock.now.advanced(by: .seconds(5))
    while !gone && ContinuousClock.now < goneBy {
      try await Task.sleep(for: .milliseconds(250))
      gone = !rig.running()
    }
    let row =
      "\(ending.rawValue): reachedWire=\(done != nil) status=\(status) exitCode=\(exitCode) after \(delay);"
      + " processRunning=\(runningAtCompletion), gone within 5 s=\(gone); \(note)"
    print("live check 9:", row)
    // What the record says (docs/verification/2026-12-15-codex-background-terminal-live-checks.md).
    // Over four runs `terminate` read -1 three times and 137 once, and the model's Ctrl-C read 130
    // twice and 1 twice; each set below is what was seen. An outside SIGTERM read 143 in those four
    // runs and 1 once in the Phase B gate (D-309's exit-1 known limit). On 0.178.0 (D-317, three runs)
    // `terminate` read 1 and 137, `clean` 143 and 1, the model's Ctrl-C 1 and 130, and an outside
    // SIGTERM 1 and 143; -1 was not seen.
    let expected: Set<String>? =
      switch ending {
      case .terminate: ["-1", "1", "137"]
      case .model: ["1", "130"]
      case .clean: ["-1", "1", "143"]
      case .signal: ["1", "143"]
      case .stdinClose: nil
      }
    if let expected {
      #expect(done != nil, "\(ending.rawValue): the late item/completed reached the wire")
      #expect(status == "failed", "\(ending.rawValue): status")
      #expect(expected.contains(exitCode), "\(ending.rawValue): exitCode \(exitCode) not in \(expected)")
    } else {
      #expect(done == nil, "a clean app-server exit sends no item/completed")
      if case .exited(0)? = await rig.recorder.exit?.status {
      } else {
        Issue.record(
          "app-server did not exit 0 on stdin close: \(String(describing: await rig.recorder.exit?.status))")
      }
    }
    #expect(gone, "\(ending.rawValue): the process is gone within 5 s")
    return row
  }
}
