import Darwin
import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// A session on the fake, in a work folder of its own.
private func fakeSession(
  environment extra: [String: String] = [:], permissionMode: String? = nil,
  workingDirectory: String? = nil, configDirectory: String? = nil
) async throws -> ClaudeSession {
  let work = workingDirectory ?? NSTemporaryDirectory() + "b4fake-\(UUID().uuidString.prefix(8))"
  try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
  var env = ProcessInfo.processInfo.environment
  env["CLAUDE_CONFIG_DIR"] = configDirectory ?? work + "/config"
  for key in env.keys where key.hasPrefix("FAKE_CLAUDE_") { env[key] = nil }
  for (key, value) in extra { env[key] = value }
  let session = ClaudeSession(
    options: ClaudeSession.Options(
      executablePath: fakeClaudePath(), environment: env, workingDirectory: work,
      sessionId: UUID().uuidString.lowercased(), resume: false, clientVersion: "test",
      model: nil, permissionMode: permissionMode))
  try await session.start()
  return session
}

private func paths(_ answer: JSONValue) -> [String] {
  (answer["state"]?["workspaceDirectories"]?.arrayValue ?? []).compactMap { $0["path"]?.stringValue }
}

/// The fake driven over its stdin and stdout, for what `ClaudeSession` hides (error codes, frames
/// that are no answer, an exit).
private final class RawFake: @unchecked Sendable {
  let process = Process()
  let input = Pipe()
  private let output = Pipe()
  private let lock = NSLock()
  private var frames: [JSONValue] = []

  init(arguments more: [String] = [], environment extra: [String: String] = [:]) throws {
    var env = ProcessInfo.processInfo.environment
    for key in env.keys where key.hasPrefix("FAKE_CLAUDE_") { env[key] = nil }
    for (key, value) in extra { env[key] = value }
    process.executableURL = URL(fileURLWithPath: fakeClaudePath())
    process.arguments = ["--input-format", "stream-json", "--output-format", "stream-json"] + more
    process.environment = env
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let reader = output.fileHandleForReading
    try process.run()
    Thread.detachNewThread { [self] in
      var buffer = Data()
      while true {
        let chunk = reader.availableData
        if chunk.isEmpty { return }
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 10) {
          let line = buffer[buffer.startIndex..<newline]
          buffer = Data(buffer[(newline + 1)...])
          if let frame = try? JSONDecoder().decode(JSONValue.self, from: Data(line)) {
            lock.lock()
            frames.append(frame)
            lock.unlock()
          }
        }
      }
    }
  }

  deinit { process.terminate() }

  var seen: [JSONValue] {
    lock.lock()
    defer { lock.unlock() }
    return frames
  }

  func write(_ object: JSONValue) throws {
    var data = try JSONEncoder().encode(object)
    data.append(10)
    try input.fileHandleForWriting.write(contentsOf: data)
  }

  /// The response to `request` (a control request body), as `{subtype, response?, error?, error_code?}`.
  func control(_ id: String, _ request: [String: JSONValue]) async throws -> JSONValue {
    try write(
      .object(["type": "control_request", "request_id": .string(id), "request": .object(request)]))
    return try await waitFor {
      $0["type"]?.stringValue == "control_response" && $0["response"]?["request_id"]?.stringValue == id
    }["response"]!
  }

  func waitFor(
    timeout: Duration = .seconds(10), _ predicate: (JSONValue) -> Bool
  ) async throws
    -> JSONValue
  {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if let match = seen.first(where: predicate) { return match }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw WorkspaceError(.internalError, "timed out; saw \(seen)")
  }
}

@Suite(.serialized) struct ClaudeFakeControlTests {
  @Test func closeTerminatesAProcessThatIgnoresInputEOF() async throws {
    let session = try await fakeSession(environment: ["FAKE_CLAUDE_IGNORE_EOF": "1"])
    let pid = try #require(await session.processIdentifier)
    // Release a broken close without depending on a narrow wall-clock bound under suite load.
    let breaker = Task<Bool, Never> {
      do {
        try await Task.sleep(for: .seconds(15))
      } catch {
        return false
      }
      if await session.isRunning {
        _ = kill(pid, SIGTERM)
        return true
      }
      return false
    }
    defer { breaker.cancel() }

    await session.close()
    breaker.cancel()
    let neededBreaker = await breaker.value
    #expect(!neededBreaker, "close needed the emergency breaker for a child that ignored EOF")
  }

  @Test func aNullModelResetsAndAStrangerIsRefused() async throws {
    let session = try await fakeSession()
    _ = try await session.control("set_model", ["model": "sonnet"])
    var settings = try await session.control("get_settings", [:])
    #expect(settings["applied"]?["model"]?.stringValue == "sonnet")
    _ = try await session.control("set_model", ["model": .null])
    settings = try await session.control("get_settings", [:])
    #expect(settings["applied"]?["model"]?.stringValue == "claude-fake-default")
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await session.control("set_model", ["model": "not-a-model"])
    }
    #expect(refused?.message.contains("not found") == true)
    await session.close()
  }

  @Test func theWireCodesOfSetModel() async throws {
    let fake = try RawFake()
    let absent = try await fake.control("m1", ["subtype": "set_model"])
    #expect(absent["subtype"]?.stringValue == "success")
    let number = try await fake.control("m2", ["subtype": "set_model", "model": 5])
    #expect(number["error"]?.stringValue == "set_model: model must be a string")
    #expect(number["error_code"]?.stringValue == "invalid_request")
    let stranger = try await fake.control("m3", ["subtype": "set_model", "model": "not-a-model"])
    #expect(stranger["error"]?.stringValue == "Model 'not-a-model' not found")
    #expect(stranger["error_code"]?.stringValue == "catalog_unknown")
  }

  @Test func aModeIsEchoedAndBypassNeedsTheFlag() async throws {
    let session = try await fakeSession(permissionMode: "default")
    let accepted = try await session.control("set_permission_mode", ["mode": "acceptEdits"])
    #expect(accepted["mode"]?.stringValue == "acceptEdits")
    let manual = try await session.control("set_permission_mode", ["mode": "manual"])
    #expect(manual["mode"]?.stringValue == "default")
    await #expect(throws: WorkspaceError.self) {
      _ = try await session.control("set_permission_mode", ["mode": "bogus"])
    }
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await session.control("set_permission_mode", ["mode": "bypassPermissions"])
    }
    #expect(
      refused?.message.contains("was not launched with --dangerously-skip-permissions") == true)
    await session.close()
  }

  @Test func theWireCodesOfSetPermissionMode() async throws {
    let fake = try RawFake()
    let echoed = try await fake.control("p1", ["subtype": "set_permission_mode", "mode": "plan"])
    #expect(echoed["response"]?["mode"]?.stringValue == "plan")
    let status = try await fake.waitFor {
      $0["subtype"]?.stringValue == "status" && $0["permissionMode"]?.stringValue == "plan"
    }
    #expect(status["status"] == .null)
    for (id, request) in [
      ("p2", ["subtype": "set_permission_mode", "mode": "bogus"]),
      ("p3", ["subtype": "set_permission_mode"]),
    ] as [(String, [String: JSONValue])] {
      let refused = try await fake.control(id, request)
      #expect(
        refused["error"]?.stringValue
          == "Cannot set permission mode: must be one of acceptEdits, auto, bypassPermissions, default, dontAsk, plan"
      )
      #expect(refused["error_code"]?.stringValue == "invalid_mode")
    }
    let null = try await fake.control("p4", ["subtype": "set_permission_mode", "mode": .null])
    #expect(null["error_code"]?.stringValue == "invalid_mode")
    let bypass = try await fake.control(
      "p5", ["subtype": "set_permission_mode", "mode": "bypassPermissions"])
    #expect(bypass["error_code"]?.stringValue == "bypass_not_launched")
  }

  @Test func bypassFollowsHowTheProcessWasLaunched() async throws {
    for flag in ["--allow-dangerously-skip-permissions", "--dangerously-skip-permissions"] {
      let fake = try RawFake(arguments: [flag])
      let answer = try await fake.control(
        "b1", ["subtype": "set_permission_mode", "mode": "bypassPermissions"])
      #expect(answer["subtype"]?.stringValue == "success", "\(flag)")
    }
    let forgetful = try RawFake(
      arguments: ["--allow-dangerously-skip-permissions"],
      environment: ["FAKE_CLAUDE_IGNORE_ALLOW_FLAG": "1"])
    let answer = try await forgetful.control(
      "b2", ["subtype": "set_permission_mode", "mode": "bypassPermissions"])
    #expect(answer["error_code"]?.stringValue == "bypass_not_launched")
    for (value, code) in [("disabled", "bypass_disabled"), ("restricted", "bypass_restricted")] {
      let fake = try RawFake(
        arguments: ["--dangerously-skip-permissions"], environment: ["FAKE_CLAUDE_BYPASS": value])
      let refused = try await fake.control(
        "b3", ["subtype": "set_permission_mode", "mode": "bypassPermissions"])
      #expect(refused["error_code"]?.stringValue == code)
    }
  }

  @Test func aSettingsFileThatDisablesBypassRefusesItFirst() async throws {
    let base = NSTemporaryDirectory() + "b4fake-\(UUID().uuidString.prefix(8))"
    let rig = try Rig()
    try rig.disableBypass()
    let session = try await fakeSession(
      workingDirectory: rig.workDir, configDirectory: base + "/config")
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await session.control("set_permission_mode", ["mode": "bypassPermissions"])
    }
    #expect(refused?.message.contains("disabled by settings or configuration") == true)
    await session.close()
    let config = base + "/config"
    try FileManager.default.createDirectory(atPath: config, withIntermediateDirectories: true)
    try #"{"permissions":{"disableBypassPermissionsMode":"disable"}}"#.write(
      toFile: config + "/settings.json", atomically: true, encoding: .utf8)
    let other = try await fakeSession(configDirectory: config)
    let again = await #expect(throws: WorkspaceError.self) {
      _ = try await other.control("set_permission_mode", ["mode": "bypassPermissions"])
    }
    #expect(again?.message.contains("disabled by settings or configuration") == true)
    await other.close()
  }

  @Test func flagSettingsReplaceTheFolderList() async throws {
    let session = try await fakeSession()
    _ = try await session.control(
      "apply_flag_settings",
      ["settings": ["permissions": ["additionalDirectories": ["/a", "/b"]]]])
    #expect(paths(try await session.control("list_permission_rules", [:])) == ["/a", "/b"])
    _ = try await session.control(
      "apply_flag_settings", ["settings": ["permissions": ["additionalDirectories": ["/b"]]]])
    #expect(paths(try await session.control("list_permission_rules", [:])) == ["/b"])
    _ = try await session.control("apply_flag_settings", ["settings": ["permissions": .null]])
    #expect(paths(try await session.control("list_permission_rules", [:])) == [])
    await session.close()
  }

  @Test func listedFoldersCarrySourcesAndTheDropAndResolveSwitches() async throws {
    let fake = try RawFake(
      arguments: ["--add-dir", "/tmp"],
      environment: ["FAKE_CLAUDE_DROP_DIRECTORY": "/b", "FAKE_CLAUDE_RESOLVE_DIRECTORIES": "1"])
    _ = try await fake.control(
      "f1",
      [
        "subtype": "apply_flag_settings",
        "settings": ["permissions": ["additionalDirectories": ["/a", "/b"]]],
      ])
    let listed = try await fake.control("f2", ["subtype": "list_permission_rules"])
    let directories = listed["response"]?["state"]?["workspaceDirectories"]?.arrayValue ?? []
    #expect(directories.map { $0["source"]?.stringValue } == ["cliArg", "localSettings"])
    #expect(directories.last?["path"]?.stringValue == "/a")
    #expect(
      directories.first?["path"]?.stringValue == "/private/tmp")
    #expect(listed["response"]?["state"]?["managedOnly"] == false)
  }

  @Test func getSettingsReportsTheDefaultModeOnlyWhenSet() async throws {
    let plain = try await fakeSession()
    let bare = try await plain.control("get_settings", [:])
    #expect(bare["effective"]?["permissions"]?["defaultMode"] == nil)
    #expect(bare["sources"]?.arrayValue?.first?["source"]?.stringValue == "flagSettings")
    await plain.close()
    let set = try await fakeSession(environment: ["FAKE_CLAUDE_DEFAULT_MODE": "plan"])
    let answer = try await set.control("get_settings", [:])
    #expect(answer["effective"]?["permissions"]?["defaultMode"]?.stringValue == "plan")
    await set.close()
  }

  @Test func aRejectedSubtypeUsesTheBinarysTextWithNoCode() async throws {
    let fake = try RawFake(environment: ["FAKE_CLAUDE_REJECT_CONTROL": "get_settings"])
    let refused = try await fake.control("r1", ["subtype": "get_settings"])
    #expect(refused["error"]?.stringValue == "Unsupported control request subtype: get_settings")
    #expect(refused["error_code"] == nil)
  }

  @Test func theFakeCanExitOnASubtypeAnsweringNothing() async throws {
    let fake = try RawFake(environment: ["FAKE_CLAUDE_EXIT_ON_CONTROL": "get_settings"])
    try fake.write(
      .object([
        "type": "control_request", "request_id": "x1", "request": ["subtype": "get_settings"],
      ]))
    for _ in 0..<200 where fake.process.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!fake.process.isRunning)
    if !fake.process.isRunning { #expect(fake.process.terminationStatus == 1) }
    #expect(fake.seen.isEmpty)
  }

  @Test func theModeStartsAsLaunchedOrDefaulted() async throws {
    let fake = try RawFake(environment: ["FAKE_CLAUDE_DEFAULT_MODE": "acceptEdits"])
    let initialized = try await fake.control("i1", ["subtype": "initialize"])
    #expect(initialized["response"]?["current_permission_mode"]?.stringValue == "acceptEdits")
  }

  /// A paused replay waits for the owner's message: settings requests are answered and it stays paused.
  @Test func aPausedReplayStaysPausedThroughSettingsRequests() async throws {
    let fake = try RawFake()
    try fake.write(
      .object([
        "type": "user", "uuid": "u1",
        "message": [
          "role": "user", "content": [["type": "text", "text": "replay steer-mid-turn pause 11"]],
        ],
      ]))
    _ = try await fake.waitFor { $0["type"]?.stringValue == "stream_event" }
    try await Task.sleep(for: .milliseconds(500))
    let recorded = fake.seen.filter {
      $0["type"]?.stringValue != "control_response" && $0["subtype"]?.stringValue != "status"
        || $0["status"] != .null
    }
    for (id, request) in [
      ("s1", ["subtype": "set_permission_mode", "mode": "plan"]),
      ("s2", ["subtype": "set_model", "model": "sonnet"]),
      ("s3", ["subtype": "apply_flag_settings", "settings": [:]]),
      ("s4", ["subtype": "list_permission_rules"]),
      ("s5", ["subtype": "get_settings"]),
    ] as [(String, [String: JSONValue])] {
      let answer = try await fake.control(id, request)
      #expect(answer["subtype"]?.stringValue == "success", "\(id)")
    }
    try await Task.sleep(for: .seconds(1))
    func recordedCount() -> Int {
      fake.seen.filter {
        $0["type"]?.stringValue != "control_response"
          && !($0["subtype"]?.stringValue == "status" && $0["status"] == .null)
      }.count
    }
    #expect(recordedCount() == recorded.count)
    try fake.write(
      .object([
        "type": "user", "uuid": "u2",
        "message": ["role": "user", "content": [["type": "text", "text": "go on"]]],
      ]))
    for _ in 0..<100 where recordedCount() == recorded.count { try await Task.sleep(for: .milliseconds(20)) }
    #expect(recordedCount() > recorded.count)
  }
}
