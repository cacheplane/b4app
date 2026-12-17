import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol

@testable import ClaudeAdapter

/// Opt-in live checks of how Claude Code reports background tasks over stream-json (claude 2.1.282),
/// read from the raw frames through `ClaudeSession` because the adapter drops fields these checks need.
/// Each test prints its observation as one line beginning `live check N:`. Run it with Claude Code's
/// environment scrubbed (`env -i HOME PATH USER ...`). Enabled only with `B4APP_LIVE_CLAUDE=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1"))
struct ClaudeBackgroundTaskLiveTests {
  /// One frame as it arrived, re-encoded as the JSON object it was.
  struct Seen: Sendable {
    let at: Date
    let value: JSONValue
    var type: String? { value["type"]?.stringValue }
    var subtype: String? { value["subtype"]?.stringValue }
  }

  actor Recorder {
    private(set) var seen: [Seen] = []
    private(set) var exitTail: String?
    func add(_ value: JSONValue) { seen.append(Seen(at: Date(), value: value)) }
    func exited(_ tail: String) { exitTail = tail }
  }

  struct Rig {
    let session: ClaudeSession
    let recorder = Recorder()
    let cwd: String

    static func start() async throws -> Rig {
      let environment = ProcessInfo.processInfo.environment
      // Inside a Claude Code session the CLI runs against the harness, not the owner's login, and
      // check 2's interrupt never reported the background agent stopped (2026-12-17). Removing
      // the variables one by one with `env -u` still left `CLAUDECODE` set in the test process;
      // `env -i` works.
      try #require(
        environment["CLAUDECODE"] == nil && environment["ANTHROPIC_BASE_URL"] == nil,
        "Run outside Claude Code (env -i HOME PATH USER TMPDIR ...): CLAUDECODE or ANTHROPIC_BASE_URL is set")
      let found = try #require(
        ExecutableLocator.find("claude", explicitPath: nil, environment: environment), "claude not found")
      let cwd = NSTemporaryDirectory() + "b4app-claude-tasks-\(UUID().uuidString.prefix(8))"
      try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
      let session = ClaudeSession(
        options: ClaudeSession.Options(
          executablePath: found.path, environment: environment, workingDirectory: cwd,
          sessionId: UUID().uuidString.lowercased(), resume: false, clientVersion: "live-test",
          model: "sonnet", permissionMode: "bypassPermissions", allowBypass: true))
      try await session.start()
      let rig = Rig(session: session, cwd: cwd)
      let recorder = rig.recorder
      let inbound = await session.inbound
      Task {
        for await item in inbound {
          switch item {
          case .frame(let frame):
            if let value = Self.raw(frame) { await recorder.add(value) }
          case .exited(_, let tail):
            await recorder.exited(tail)
          }
        }
      }
      return rig
    }

    static func raw(_ frame: ClaudeStream.Frame) -> JSONValue? {
      switch frame {
      case .systemInit(let value):
        return .object([
          "type": "system", "subtype": "init", "cwd": .string(value.cwd ?? ""),
          "session_id": .string(value.sessionId), "model": .string(value.model ?? ""),
          "permissionMode": .string(value.permissionMode ?? ""),
          "claude_code_version": .string(value.claudeCodeVersion ?? ""),
          "tools": .array(value.tools.map { .string($0) }),
        ])
      case .system(_, let body), .assistant(let body), .user(let body), .streamEvent(let body),
        .unknown(_, let body):
        return body
      case .result(let value):
        var object: [String: JSONValue] = [
          "type": "result", "subtype": .string(value.subtype), "is_error": .bool(value.isError),
          "session_id": .string(value.sessionId ?? ""),
        ]
        if let result = value.result { object["result"] = .string(result) }
        if let reason = value.stopReason { object["stop_reason"] = .string(reason) }
        if let reason = value.terminalReason { object["terminal_reason"] = .string(reason) }
        if let kind = value.originKind { object["origin"] = .object(["kind": .string(kind)]) }
        return .object(object)
      case .rateLimit, .controlRequest, .controlResponse, .controlCancel, .keepAlive:
        return nil
      }
    }

    var all: [Seen] { get async { await recorder.seen } }

    func send(_ text: String) async throws {
      try await session.send(ClaudeStream.userMessage(text: text, uuid: UUID().uuidString.lowercased()))
    }

    /// Sends `text` and waits for the next `result` frame.
    func turn(_ text: String, timeout: Duration = .seconds(240)) async throws {
      let before = await all.filter { $0.type == "result" }.count
      try await send(text)
      try await waitFor(timeout: timeout) { seen in seen.filter { $0.type == "result" }.count > before }
    }

    /// Polls until `check` holds for the frames so far; throws on timeout.
    func waitFor(timeout: Duration, _ check: ([Seen]) -> Bool) async throws {
      let deadline = ContinuousClock.now.advanced(by: timeout)
      while ContinuousClock.now < deadline {
        if check(await all) { return }
        try await Task.sleep(for: .milliseconds(250))
      }
      throw WorkspaceError(.endpointUnavailable, "timed out waiting after \(timeout)")
    }

    func frames(_ subtype: String) async -> [JSONValue] {
      await all.filter { $0.type == "system" && $0.subtype == subtype }.map(\.value)
    }

    /// Writes the frames as JSONL under the temporary directory and prints the path.
    func dump(to name: String) async throws {
      let lines = try await all.map {
        String(decoding: try JSONCoding.encoder.encode($0.value), as: UTF8.self)
      }
      let path = NSTemporaryDirectory() + name
      try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
      print("live dump:", path)
    }

    func finish(_ token: String) async {
      Self.kill(token)
      await session.close()
    }

    static func kill(_ token: String) {
      let pkill = Process()
      pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
      pkill.arguments = ["-f", token]
      try? pkill.run()
      pkill.waitUntilExit()
    }
  }

  /// Whether a process whose arguments contain `token` is running.
  static func running(_ token: String) -> Bool {
    let pgrep = Process()
    pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    pgrep.arguments = ["-f", token]
    pgrep.standardOutput = FileHandle.nullDevice
    try? pgrep.run()
    pgrep.waitUntilExit()
    return pgrep.terminationStatus == 0
  }

  static func token() -> String { "b4app-live-\(UUID().uuidString.prefix(8))" }

  /// The `tool_result` blocks of the `user` frames, with the frame they came in.
  static func toolResults(_ seen: [Seen]) -> [(frame: JSONValue, block: JSONValue)] {
    seen.filter { $0.type == "user" }.flatMap { item -> [(JSONValue, JSONValue)] in
      let blocks = item.value["message"]?["content"]?.arrayValue ?? []
      return blocks.filter { $0["type"]?.stringValue == "tool_result" }.map { (item.value, $0) }
    }.map { (frame: $0.0, block: $0.1) }
  }

  /// `tool_use` blocks in the `assistant` frames, by id.
  static func toolUses(_ seen: [Seen]) -> [String: String] {
    var names: [String: String] = [:]
    for item in seen where item.type == "assistant" {
      for block in item.value["message"]?["content"]?.arrayValue ?? []
      where block["type"]?.stringValue == "tool_use" {
        if let id = block["id"]?.stringValue, let name = block["name"]?.stringValue { names[id] = name }
      }
    }
    return names
  }

  static func text(of block: JSONValue) -> String {
    if let string = block["content"]?.stringValue { return string }
    return (block["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
  }

  static func path(in string: String) -> String? {
    string.range(of: #"/[^\s"']+\.output"#, options: .regularExpression).map { String(string[$0]) }
  }

  static func launch(_ command: String) -> String {
    """
    Run exactly this shell command with the Bash tool, with run_in_background set to true: \
    `\(command)`. Do not wait for it and do not check on it. Reply with just the word: started.
    """
  }

  // MARK: - Check 1

  @Test func check1TheLaunchResultNamesAReadableOutputFile() async throws {
    let rig = try await Rig.start()
    let token = Self.token()
    defer { Rig.kill(token) }
    try await rig.turn(Self.launch("for i in 1 2 3; do echo tick-$i; sleep 5; done # \(token)"))
    let seen = await rig.all
    let result = try #require(
      Self.toolResults(seen).first { Self.text(of: $0.block).contains("background") }, "no launch result")
    let inResultText = Self.path(in: Self.text(of: result.block))
    let useResult = result.frame["tool_use_result"]
    let inToolUseResult = useResult.flatMap { value -> String? in
      guard let data = try? JSONCoding.encoder.encode(value) else { return nil }
      return Self.path(in: String(decoding: data, as: UTF8.self))
    }
    let field =
      inToolUseResult != nil && inResultText != nil
      ? "both"
      : inToolUseResult != nil ? "tool_use_result" : inResultText != nil ? "tool_result text" : "none"
    print(
      "live check 1: outputPathField=\(field) toolResultText=\(inResultText ?? "-") toolUseResult=\(inToolUseResult ?? "-")"
    )
    if let useResult, let keys = useResult.objectValue?.keys.sorted() {
      print("live check 1: tool_use_result keys \(keys)")
    }
    let path = try #require(inToolUseResult ?? inResultText, "the launch result names no path")
    #expect(Self.running(token), "the task is not running")
    try await Task.sleep(for: .seconds(2))
    let content = try String(contentsOfFile: path, encoding: .utf8)
    print("live check 1: file while running holds \(content.debugDescription)")
    #expect(content.contains("tick-1"))
    await rig.finish(token)
  }

  // MARK: - Check 2

  @Test func check2InterruptEndsAgentsAndSparesShells() async throws {
    let rig = try await Rig.start()
    let token = Self.token()
    defer { Rig.kill(token) }
    try await rig.turn(
      """
      Do both of these in one step, in parallel: (1) use the Agent tool once with run_in_background \
      true, whose whole task is to run the shell command `sleep 120` and then reply BLUE; (2) run \
      `sleep 300 # \(token)` with the Bash tool with run_in_background true. Do not wait for either and do \
      not check on them. Reply with just the word: started.
      """)
    try await rig.waitFor(timeout: .seconds(60)) { seen in
      let started = seen.filter { $0.subtype == "task_started" }
      return started.contains { $0.value["task_type"]?.stringValue == "local_agent" }
        && started.contains { $0.value["task_type"]?.stringValue == "local_bash" }
    }
    let started = await rig.frames("task_started")
    let agentTask = try #require(
      started.first { $0["task_type"]?.stringValue == "local_agent" }?["task_id"]?.stringValue)
    let shellTask = try #require(
      started.first { $0["task_type"]?.stringValue == "local_bash" }?["task_id"]?.stringValue)
    #expect(Self.running(token))
    let answer = try await rig.session.control("interrupt", ["cancel_queued": true])
    print("live check 2: interrupt answered \(answer)")
    try await rig.waitFor(timeout: .seconds(30)) { seen in
      seen.contains {
        $0.subtype == "task_notification" && $0.value["task_id"]?.stringValue == agentTask
          && $0.value["status"]?.stringValue == "stopped"
      }
    }
    try await Task.sleep(for: .seconds(10))
    let shellAlive = Self.running(token)
    let shellNotified = await rig.frames("task_notification").contains {
      $0["task_id"]?.stringValue == shellTask
    }
    print("live check 2: agent stopped=true shellRunning=\(shellAlive) shellNotified=\(shellNotified)")
    #expect(shellAlive, "the interrupt ended the shell")
    #expect(!shellNotified)
    await rig.finish(token)
  }

  // MARK: - Check 3

  @Test func check3AMonitorWatchIsALocalBashTask() async throws {
    let rig = try await Rig.start()
    let token = Self.token()
    defer { Rig.kill(token) }
    let file = rig.cwd + "/\(token).log"
    FileManager.default.createFile(atPath: file, contents: Data("line-0\n".utf8))
    try await rig.turn(
      """
      Use the Monitor tool exactly once to watch the file `\(file)` with the command \
      `tail -f \(file)`, so that each new line reaches you as an event. Then reply with just the word: \
      watching.
      """)
    if let handle = FileHandle(forWritingAtPath: file) {
      handle.seekToEndOfFile()
      handle.write(Data("line-1\n".utf8))
      try? handle.close()
    }
    try await Task.sleep(for: .seconds(10))
    let seen = await rig.all
    let uses = Self.toolUses(seen)
    let started = await rig.frames("task_started")
    for frame in started {
      let useId = frame["tool_use_id"]?.stringValue ?? ""
      print(
        "live check 3: task_started task_type=\(frame["task_type"]?.stringValue ?? "-") toolUse=\(uses[useId] ?? "-") "
          + "kind=\(frame["kind"] ?? .null) ambient=\(frame["ambient"] ?? .null) "
          + "skip_transcript=\(frame["skip_transcript"] ?? .null) keys=\(frame.objectValue?.keys.sorted() ?? [])"
      )
    }
    for frame in await rig.frames("background_tasks_changed") {
      print("live check 3: background_tasks_changed \(frame["tasks"] ?? .null)")
    }
    print("live check 3: tool uses \(uses.values.sorted())")
    try await rig.dump(to: "background-monitor.jsonl")
    let monitorStart = started.first { uses[$0["tool_use_id"]?.stringValue ?? ""] == "Monitor" }
    let frame = try #require(monitorStart, "no task_started for a Monitor tool use")
    #expect(frame["task_type"]?.stringValue == "local_bash")
    await rig.finish(token)
  }

  // MARK: - Check 4

  @Test func check4AShellBackgroundedLaterArrivesAsAPatch() async throws {
    let rig = try await Rig.start()
    let token = Self.token()
    defer { Rig.kill(token) }
    try await rig.send(
      """
      Run exactly this shell command with the Bash tool, with timeout set to 5000 (milliseconds) and \
      WITHOUT run_in_background: `echo begin; sleep 400 # \(token)`. When the tool reports that it is running in \
      the background, do not wait for it and do not check on it; reply with just the word: started.
      """)
    do {
      try await rig.waitFor(timeout: .seconds(120)) { seen in
        seen.contains {
          $0.subtype == "task_updated" && $0.value["patch"]?["is_backgrounded"]?.boolValue == true
        }
      }
    } catch {
      try await rig.dump(to: "background-shell-timeout-failed.jsonl")
      for item in await rig.all where item.type != "stream_event" {
        print("live check 4: frame \(item.type ?? "-")/\(item.subtype ?? "-") \(item.value)".prefix(700))
      }
      throw error
    }
    try await rig.waitFor(timeout: .seconds(120)) { seen in seen.contains { $0.type == "result" } }
    try await Task.sleep(for: .seconds(2))
    let seen = await rig.all
    var order: [String] = []
    for (index, item) in seen.enumerated() {
      if item.subtype == "task_started" {
        order.append(
          "\(index):task_started(is_backgrounded=\(item.value["is_backgrounded"] ?? .null))")
      } else if item.subtype == "task_updated" {
        order.append("\(index):task_updated(patch=\(item.value["patch"] ?? .null))")
      } else if item.subtype == "background_tasks_changed" {
        order.append("\(index):background_tasks_changed(\((item.value["tasks"]?.arrayValue ?? []).count))")
      } else if item.type == "user",
        Self.toolResults([item]).contains(where: { _ in true }),
        let data = try? JSONCoding.encoder.encode(item.value),
        String(decoding: data, as: UTF8.self).contains("backgroundTaskId")
          || String(decoding: data, as: UTF8.self).contains("timedOutAfterMs")
      {
        order.append("\(index):tool_result(\(item.value["tool_use_result"] ?? .null))")
      }
    }
    print("live check 4: order \(order.joined(separator: " -> "))")
    try await rig.dump(to: "background-shell-timeout.jsonl")
    let resultFrame = seen.first {
      $0.type == "user" && $0.value["tool_use_result"]?["timedOutAfterMs"] != nil
    }
    let patch = seen.first {
      $0.subtype == "task_updated" && $0.value["patch"]?["is_backgrounded"]?.boolValue == true
    }
    #expect(patch != nil)
    let result = try #require(resultFrame, "no result with timedOutAfterMs")
    #expect(result.value["tool_use_result"]?["backgroundTaskId"]?.stringValue != nil)
    let launch = seen.first { $0.subtype == "task_started" }
    #expect(launch?.value["is_backgrounded"]?.boolValue != true)
    await rig.finish(token)
  }

  // MARK: - Check 5

  @Test func check5TheWaitCeilingDoesNotEndShellsInOpenStdinSessions() async throws {
    let rig = try await Rig.start()
    let token = Self.token()
    defer { Rig.kill(token) }
    try await rig.turn(Self.launch("sleep 900 # \(token)"))
    #expect(Self.running(token))
    let from = await rig.all.count
    try await Task.sleep(for: .seconds(11 * 60))
    let alive = Self.running(token)
    let after = Array(await rig.all.dropFirst(from))
    let notified = after.contains { $0.subtype == "task_notification" }
    let tail = await rig.recorder.exitTail
    print(
      "live check 5: after 11 minutes running=\(alive) task_notification=\(notified) exited=\(tail != nil) "
        + "stderr=\((tail ?? "").debugDescription) subtypes=\(Set(after.compactMap(\.subtype)).sorted())")
    #expect(alive, "the wait ceiling ended the shell")
    #expect(!notified)
    await rig.finish(token)
  }

  // MARK: - Check 6

  @Test func check6WhetherStopTaskWakesTheModel() async throws {
    let rig = try await Rig.start()
    let token = Self.token()
    defer { Rig.kill(token) }
    try await rig.turn(Self.launch("sleep 300 # \(token)"))
    let started = await rig.frames("task_started")
    let task = try #require(
      started.first { $0["task_type"]?.stringValue == "local_bash" }?["task_id"]?.stringValue)
    #expect(Self.running(token))
    let stopAt = await rig.all.count
    let answer = try await rig.session.control("stop_task", ["task_id": .string(task)])
    print("live check 6: stop_task answered \(answer)")
    try await rig.waitFor(timeout: .seconds(30)) { seen in
      seen.contains {
        $0.subtype == "task_notification" && $0.value["task_id"]?.stringValue == task
          && $0.value["status"]?.stringValue == "stopped"
      }
    }
    try await Task.sleep(for: .seconds(2))
    #expect(!Self.running(token))
    let seenAtNotification = await rig.all
    let notificationIndex =
      try #require(
        seenAtNotification.firstIndex {
          $0.subtype == "task_notification" && $0.value["task_id"]?.stringValue == task
        })
    try await Task.sleep(for: .seconds(30))
    let later = Array(await rig.all.dropFirst(notificationIndex + 1))
    let wakes = later.contains {
      // Top level as the adapter reads it: a null or missing parent.
      ($0.type == "stream_event" || $0.type == "assistant")
        && $0.value["parent_tool_use_id"]?.stringValue == nil
    }
    print(
      "live check 6: stopWakesModel=\(wakes) framesAfterStop=\(later.compactMap { $0.subtype ?? $0.type }) stoppedAt=\(stopAt)"
    )
    try await rig.dump(to: "background-shell-stopped.jsonl")
    await rig.finish(token)
  }
}
