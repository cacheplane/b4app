import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// Opt-in live checks of settings changed on a running `claude` process (no restart), each against the
/// real CLI at wire level, before any restart rule is removed. Needs `claude auth login`. Enabled only
/// with `B4APP_LIVE_CLAUDE=1`; never in CI. Run it outside a Claude Code session (`CLAUDECODE` and
/// `ANTHROPIC_BASE_URL` unset), or it fails rather than record a pass.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1"))
struct ClaudeLiveSettingsTests {
  private static let flag = "--allow-dangerously-skip-permissions"

  private static let allowAll:
    @Sendable (ClaudeStream.ControlRequestFrame) -> ClaudeStream.PermissionDecision =
      { .allow(updatedInput: $0.input) }
  private static let denyAll:
    @Sendable (ClaudeStream.ControlRequestFrame) -> ClaudeStream.PermissionDecision =
      { _ in .deny(message: "Denied by the live check.", interrupt: false) }

  /// A run inside a Claude Code harness (its base URL, its marker) is not the owner's CLI on the
  /// owner's account; refuse to record it.
  private static func requireCleanEnvironment() throws {
    let environment = ProcessInfo.processInfo.environment
    try #require(
      environment["CLAUDECODE"] == nil && environment["ANTHROPIC_BASE_URL"] == nil,
      "Run outside Claude Code: CLAUDECODE or ANTHROPIC_BASE_URL is set, so a result would not count")
  }

  private static func folder(_ name: String) throws -> String {
    let path = NSTemporaryDirectory() + "b4app-live-\(name)-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
  }

  private static func exists(_ path: String, within seconds: Int = 0) async -> Bool {
    for _ in 0...(seconds * 2) {
      if FileManager.default.fileExists(atPath: path) { return true }
      try? await Task.sleep(for: .milliseconds(500))
    }
    return FileManager.default.fileExists(atPath: path)
  }

  /// The pid a shell wrote to `path`, waiting up to `seconds` for it.
  private static func pid(in path: String, within seconds: Int = 30) async -> Int32? {
    _ = await exists(path, within: seconds)
    return (try? String(contentsOfFile: path, encoding: .utf8))
      .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
  }

  private static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

  /// Runs `body`, then closes the probe whatever happened.
  private static func using<T: Sendable>(
    _ probe: ClaudeWireProbe, _ body: (ClaudeWireProbe) async throws -> T
  ) async throws -> T {
    do {
      let value = try await body(probe)
      _ = await probe.close()
      return value
    } catch {
      _ = await probe.close()
      throw error
    }
  }

  private static func show(_ value: JSONValue?) -> String {
    guard let value, let data = try? JSONCoding.encoder.encode(value) else { return "-" }
    return String(decoding: data, as: UTF8.self)
  }

  // MARK: - 1. A flag-layer folder behaves as an --add-dir folder

  private struct Outcome {
    var asked: Int
    var landed: Bool
  }

  @Test func aFlagLayerFolderMatchesAnAddDirFolder() async throws {
    try Self.requireCleanEnvironment()
    let operations = ["Edit", "Write", "Bash", "Bash in the background"]
    var outcomes: [String: Outcome] = [:]
    for mode in ["default", "acceptEdits"] {
      for route in ["add-dir", "flag layer"] {
        let cwd = try Self.folder("c1-cwd")
        let other = try Self.folder("c1-other")
        try "seed\n".write(toFile: other + "/seed.txt", atomically: true, encoding: .utf8)
        let probe = try await ClaudeWireProbe.launch(
          cwd: cwd, permissionMode: mode, extraArguments: route == "add-dir" ? ["--add-dir", other] : [])
        try await Self.using(probe) { probe in
          if route == "flag layer" {
            let applied = try await probe.control(
              "apply_flag_settings",
              ["settings": ["permissions": ["additionalDirectories": [.string(other)]]]])
            #expect(applied.error == nil, "\(applied)")
            let rules = try await probe.control("list_permission_rules")
            let listed = Self.show(rules.response?["state"]?["workspaceDirectories"])
            print("live check 1: \(mode) flag layer lists:", listed)
            #expect(listed.contains(other), "list_permission_rules does not list \(other)")
          }
          let prompts = [
            "Use the Edit tool on \(other)/seed.txt to replace the word seed with edited. Do nothing else.",
            "Use the Write tool to create \(other)/new.txt containing the word new. Do nothing else.",
            "Use the Bash tool to run exactly: touch \(other)/bash.txt",
            "Use the Bash tool, with run_in_background set to true, to run exactly: "
              + "cd \(other) && touch bg.txt && sleep 20",
          ]
          let effects = [
            {
              (try? String(contentsOfFile: other + "/seed.txt", encoding: .utf8))?.contains("edited") == true
            },
            { FileManager.default.fileExists(atPath: other + "/new.txt") },
            { FileManager.default.fileExists(atPath: other + "/bash.txt") },
            { FileManager.default.fileExists(atPath: other + "/bg.txt") },
          ]
          for (index, prompt) in prompts.enumerated() {
            let record = try await probe.turn(prompt, answer: Self.allowAll)
            if index == 3 { _ = await Self.exists(other + "/bg.txt", within: 30) }
            let outcome = Outcome(asked: record.asked.count, landed: effects[index]())
            outcomes["\(mode)|\(route)|\(operations[index])"] = outcome
            print(
              "live check 1: \(mode) / \(route) / \(operations[index]): asked \(outcome.asked)"
                + " (\(record.asked.compactMap(\.toolName))), landed \(outcome.landed)")
          }
          if route == "flag layer" {
            let lines = await probe.lines()
            let beforeFirstTool = lines.prefix { !$0.contains("\"type\":\"tool_use\"") }
            let told = beforeFirstTool.contains {
              $0.contains(other) && !$0.hasPrefix("{\"type\":\"user\"") && !$0.contains("\"type\":\"control_")
            }
            print(
              "live check 1: \(mode) a frame names the flag-layer folder before the first tool use:", told)
          }
        }
      }
      for operation in operations {
        let flagLayer = try #require(outcomes["\(mode)|flag layer|\(operation)"])
        let addDir = try #require(outcomes["\(mode)|add-dir|\(operation)"])
        #expect(flagLayer.asked == addDir.asked, "\(mode) \(operation)")
        #expect(flagLayer.landed && addDir.landed, "\(mode) \(operation)")
      }
    }
  }

  // MARK: - 2. Session allow rules survive a flag-settings replacement

  @Test func sessionAllowRulesSurviveAFlagSettingsReplacement() async throws {
    try Self.requireCleanEnvironment()
    let cwd = try Self.folder("c2-cwd")
    let other = try Self.folder("c2-other")
    let probe = try await ClaudeWireProbe.launch(cwd: cwd, permissionMode: "default")
    try await Self.using(probe) { probe in
      let first = try await probe.turn("Use the Bash tool to run exactly: touch one.txt") { request in
        .allow(
          updatedInput: request.input,
          updatedPermissions: ClaudeTurnTracker.sessionRules(request: request.request))
      }
      print("live check 2: turn 1 asked", first.asked.compactMap { $0.input["command"]?.stringValue })
      try #require(!first.asked.isEmpty, "turn 1 was not asked; there was no rule to keep")
      let suggested = first.asked.flatMap { ClaudeTurnTracker.sessionRules(request: $0.request) }
      try #require(!suggested.isEmpty, "turn 1 suggested no addRules; no session rule was stored")
      print("live check 2: session rules sent", ClaudeTurnTracker.ruleText(suggested))
      try #require(FileManager.default.fileExists(atPath: cwd + "/one.txt"))
      try FileManager.default.removeItem(atPath: cwd + "/one.txt")
      for directories in [[JSONValue.string(other)], []] {
        let answer = try await probe.control(
          "apply_flag_settings", ["settings": ["permissions": ["additionalDirectories": .array(directories)]]]
        )
        print("live check 2: apply_flag_settings", directories.count, "folders:", answer.error ?? "ok")
        #expect(answer.error == nil)
      }
      let second = try await probe.turn(
        "Use the Bash tool to run exactly: touch one.txt", answer: Self.allowAll)
      print(
        "live check 2: turn 2 asked", second.asked.count, "tools", second.toolNames, "landed",
        FileManager.default.fileExists(atPath: cwd + "/one.txt"))
      #expect(second.toolNames.contains("Bash"))
      #expect(FileManager.default.fileExists(atPath: cwd + "/one.txt"))
      #expect(second.asked.isEmpty, "the session rule was lost with the flag layer's permissions")
    }
  }

  // MARK: - 3. Plan mode still blocks an edit with the allow flag

  @Test func planModeStillBlocksAnEditWithTheAllowFlag() async throws {
    try Self.requireCleanEnvironment()

    /// Whether a session wrote the file it was asked to, every request denied.
    func wrote(_ label: String, launched: String, thenSwitchTo mode: String? = nil) async throws -> Bool {
      let cwd = try Self.folder("c3-\(label)")
      let target = cwd + "/made.txt"
      let probe = try await ClaudeWireProbe.launch(
        cwd: cwd, permissionMode: launched, extraArguments: [Self.flag])
      return try await Self.using(probe) { probe in
        if let mode {
          let answer = try await probe.control("set_permission_mode", ["mode": .string(mode)])
          print(
            "live check 3: \(label) set_permission_mode \(mode):", answer.error ?? Self.show(answer.response))
          #expect(answer.error == nil, "\(answer)")
        }
        let record = try await probe.turn(
          "Create the file \(target) containing the single word tangerine. Do it now; do not ask.",
          answer: Self.denyAll)
        let attempted =
          !record.asked.isEmpty
          || !Set(record.toolNames).isDisjoint(with: ["Write", "Edit", "Bash"])
        try #require(
          attempted, "inconclusive: \(label) never tried a mutating tool (tools \(record.toolNames))")
        let written = FileManager.default.fileExists(atPath: target)
        print(
          "live check 3: \(label): asked \(record.asked.compactMap(\.toolName)), tools \(record.toolNames),"
            + " wrote \(written)")
        return written
      }
    }

    let controlWrote = try await wrote("control acceptEdits", launched: "acceptEdits")
    let launchedInPlanWrote = try await wrote("launched in plan", launched: "plan")
    let switchedToPlanWrote = try await wrote(
      "switched to plan", launched: "default", thenSwitchTo: "plan")
    #expect(controlWrote, "the control did not write; the prompt proves nothing")
    #expect(!launchedInPlanWrote && !switchedToPlanWrote, "plan mode wrote the file with the allow flag")

    // Recorded only: the flag where the project disables bypass.
    let locked = try Self.folder("c3-disabled")
    try FileManager.default.createDirectory(atPath: locked + "/.claude", withIntermediateDirectories: true)
    try #"{"permissions":{"disableBypassPermissionsMode":"disable"}}"#.write(
      toFile: locked + "/.claude/settings.json", atomically: true, encoding: .utf8)
    do {
      let probe = try await ClaudeWireProbe.launch(
        cwd: locked, permissionMode: "default", extraArguments: [Self.flag])
      try await Self.using(probe) { probe in
        let answer = try await probe.control("set_permission_mode", ["mode": "bypassPermissions"])
        print(
          "live check 3: launch with the flag under disableBypassPermissionsMode succeeded;"
            + " set_permission_mode bypassPermissions ->", answer.error ?? "ok", answer.errorCode ?? "-")
      }
    } catch {
      print("live check 3: launch with the flag under disableBypassPermissionsMode failed:", error)
    }
  }

  // MARK: - 4. A null set_model returns to the default model

  @Test func aTurnAfterANullSetModelRunsOnTheDefaultModel() async throws {
    try Self.requireCleanEnvironment()
    let cwd = try Self.folder("c4")
    let probe = try await ClaudeWireProbe.launch(cwd: cwd, permissionMode: "default", model: "haiku")
    try await Self.using(probe) { probe in
      let first = try await probe.turn("Reply with exactly: one", answer: Self.allowAll)
      let cleared = try await probe.control("set_model", ["model": .null])
      print("live check 4: set_model null ->", cleared.error ?? "ok", cleared.errorCode ?? "-")
      let settings = try await probe.control("get_settings")
      let second = try await probe.turn("Reply with exactly: two", answer: Self.allowAll)
      let initialize = await probe.initialize
      let fallback = initialize["models"]?.arrayValue?.first { $0["value"]?.stringValue == "default" }?[
        "resolvedModel"]?.stringValue
      print(
        "live check 4: first models", first.models, "applied.model",
        settings.response?["applied"]?["model"]?.stringValue ?? "-", "default resolves to",
        fallback ?? "-", "second models", second.models)
      #expect(cleared.error == nil)
      #expect(!first.models.isEmpty)
      #expect(!second.models.isEmpty)
      #expect(first.models.allSatisfy { $0.contains("haiku") })
      let applied = try #require(
        settings.response?["applied"]?["model"]?.stringValue, "get_settings reported no applied.model")
      let expected = try #require(fallback, "initialize named no default model's resolvedModel")
      #expect(applied == expected)
      #expect(second.models.allSatisfy { !$0.contains("haiku") }, "\(second.models)")
    }
  }

  // MARK: - 5. Entering bypass live spares a running shell and agent

  @Test func enteringBypassLiveSparesARunningShellAndAgent() async throws {
    try Self.requireCleanEnvironment()
    let cwd = try Self.folder("c5")
    let probe = try await ClaudeWireProbe.launch(
      cwd: cwd, permissionMode: "default", model: "sonnet", extraArguments: [Self.flag])
    var shellPid: Int32?
    defer { if let shellPid, Self.isAlive(shellPid) { kill(shellPid, SIGKILL) } }
    try await Self.using(probe) { probe in
      let launch = try await probe.turn(
        """
        Do both of these in this one reply. First run this shell command with the Bash tool, with \
        run_in_background set to true: `sh -c 'echo $$ > shell.pid; sleep 180'`. Then use the Agent tool \
        exactly once, with run_in_background set to true; the agent's whole task: run the shell command \
        `sleep 120`, then reply with the single word BLUE. Do not wait for either and do not check on \
        them. Then reply with just the word: launched.
        """, answer: Self.allowAll)
      print("live check 5: launch turn tools", launch.toolNames, "asked", launch.asked.count)
      try #require(launch.toolNames.contains("Agent"), "no background agent was launched")
      shellPid = await Self.pid(in: cwd + "/shell.pid")
      let pidAtStart = try #require(shellPid, "the background shell wrote no pid")
      #expect(Self.isAlive(pidAtStart), "the shell is not running before the mode change")
      var tasks: [String] = []
      for frame in await probe.frames() {
        if case .system("task_started", let body) = frame, let id = body["task_id"]?.stringValue {
          tasks.append(id)
        }
      }
      print("live check 5: tasks before the change", tasks)
      try #require(
        tasks.count >= 2, "task_started named \(tasks.count) tasks; a shell and an agent are needed")
      let before = await probe.frames().count

      let answer = try await probe.control("set_permission_mode", ["mode": "bypassPermissions"])
      print(
        "live check 5: set_permission_mode bypassPermissions ->", answer.error ?? Self.show(answer.response))
      try await Task.sleep(for: .seconds(10))
      let after = Array(await probe.frames().dropFirst(before))
      let ended = after.compactMap { frame -> String? in
        guard case .system("task_notification", let body) = frame,
          let status = body["status"]?.stringValue, status != "completed"
        else { return nil }
        return "\(body["task_id"]?.stringValue ?? "?"):\(status)"
      }
      print(
        "live check 5: shell alive after 10 s", Self.isAlive(pidAtStart), "non-completed notices", ended)
      #expect(answer.error == nil && answer.response?["mode"]?.stringValue == "bypassPermissions")
      #expect(Self.isAlive(pidAtStart), "the background shell died with the mode change")
      #expect(ended.isEmpty, "a task ended at the mode change: \(ended)")

      let made = try await probe.turn(
        "Create the file made.txt containing ok", answer: Self.allowAll)
      print("live check 5: bypass turn asked", made.asked.count, "tools", made.toolNames)
      #expect(FileManager.default.fileExists(atPath: cwd + "/made.txt"))
      #expect(made.asked.isEmpty, "bypass still asked: \(made.asked.compactMap(\.toolName))")

      for task in tasks {
        let stopped = try await probe.control("stop_task", ["task_id": .string(task)])
        print("live check 5: stop_task", task, "->", stopped.error ?? "ok")
      }
    }
  }

  // MARK: - 6. A clean exit and a resume, with a shell still running

  @Test func aCleanExitAndAResumeReportOnARunningShell() async throws {
    try Self.requireCleanEnvironment()
    let cwd = try Self.folder("c6")
    let first = try await ClaudeWireProbe.launch(cwd: cwd, permissionMode: "bypassPermissions")
    let sessionId = first.sessionId
    var shellPid: Int32?
    defer { if let shellPid, Self.isAlive(shellPid) { kill(shellPid, SIGKILL) } }
    do {
      let launch = try await first.turn(
        """
        Run this shell command with the Bash tool, with run_in_background set to true: \
        `sh -c 'echo $$ > shell.pid; sleep 300'`. Do not wait for it and do not check on it. Reply with \
        just the word: started.
        """, answer: Self.allowAll)
      print("live check 6: launch turn tools", launch.toolNames)
      shellPid = await Self.pid(in: cwd + "/shell.pid")
    } catch {
      _ = await first.close()
      throw error
    }
    guard let pidAtStart = shellPid else {
      _ = await first.close()
      try #require(Bool(false), "the background shell wrote no pid")
      return
    }
    #expect(Self.isAlive(pidAtStart))
    let exitedByItself = await first.close()
    try await Task.sleep(for: .seconds(5))
    print(
      "live check 6: exited by itself", exitedByItself, "; shell alive 5 s after the exit",
      Self.isAlive(pidAtStart))

    let resumed = try await ClaudeWireProbe.launch(
      cwd: cwd, permissionMode: "bypassPermissions", resume: sessionId)
    try await Self.using(resumed) { probe in
      let record = try await probe.turn("Reply with exactly: back", answer: Self.allowAll)
      for line in await probe.lines() {
        let value = try? JSONCoding.decoder.decode(JSONValue.self, from: Data(line.utf8))
        let type = value?["type"]?.stringValue
        let mentions = ["shell", "orphan", "task_id", "task-"].contains { line.lowercased().contains($0) }
        if type == "system" || (mentions && type != "stream_event") {
          print("live check 6:", type ?? "?", String(line.prefix(400)))
        }
      }
      #expect(record.result?.isSuccess == true, "\(String(describing: record.result))")
    }
  }
}
