import Darwin
import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol

@testable import ClaudeAdapter

func fakeClaudePath() -> String {
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
    "Fixtures/fake-claude.py"
  ).path
}

actor EventCollector {
  private(set) var events: [AdapterEvent] = []
  init(_ stream: AsyncStream<AdapterEvent>) {
    Task { for await event in stream { await self.append(event) } }
  }
  /// Suspended `waitFor` calls, resumed by the next event (or a deadline).
  private var waiters: [CheckedContinuation<Void, Never>] = []

  private func append(_ event: AdapterEvent) {
    events.append(event)
    wake()
  }

  private func wake() {
    let waiting = waiters
    waiters = []
    for waiter in waiting { waiter.resume() }
  }

  /// The first event matching `predicate`, checked now and again as each event arrives. The timeout
  /// only ends a test that would otherwise hang.
  @discardableResult
  func waitFor(
    timeout: Duration = .seconds(60), _ predicate: @Sendable (AdapterEvent) -> Bool
  ) async throws -> AdapterEvent {
    let deadline = ContinuousClock.now + timeout
    let alarm = Task { [weak self] in
      guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
      await self?.wake()
    }
    defer { alarm.cancel() }
    while true {
      if let match = events.first(where: predicate) { return match }
      guard ContinuousClock.now < deadline else {
        throw WorkspaceError(
          .internalError, "timed out waiting for event; saw \(events.map(\.kind.rawValue))")
      }
      await withCheckedContinuation { waiters.append($0) }
    }
  }
}

struct Rig {
  let adapter: ClaudeAdapter
  let collector: EventCollector
  let workDir: String
  let projects: String
  /// The fake's `FAKE_CLAUDE_LOG`: its argv, control requests, and user messages, one JSON line each.
  let log: String

  init(environment extra: [String: String] = [:]) throws {
    let base = NSTemporaryDirectory() + "b4claude-\(UUID().uuidString.prefix(8))"
    workDir = base + "/work"
    projects = base + "/projects"
    log = base + "/fake-claude.log"
    try FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: projects, withIntermediateDirectories: true)
    var env = ProcessInfo.processInfo.environment
    env["FAKE_CLAUDE_PROJECTS"] = projects
    env["ANTHROPIC_API_KEY"] = nil
    env["FAKE_CLAUDE_LOG"] = log
    // Claude Code's own settings folder is the rig's, so the developer's ~/.claude/settings.json never
    // decides a test; a caller can override it.
    env["CLAUDE_CONFIG_DIR"] = base
    for (key, value) in extra { env[key] = value }
    adapter = ClaudeAdapter(
      connectionId: "c1", executablePath: fakeClaudePath(), environment: env, clientVersion: "test",
      managedSettingsPath: base + "/no-managed-settings.json")
    collector = EventCollector(adapter.events())
  }

  func turn(
    _ ref: NativeSessionRef, _ text: String, model: String? = nil, permission: String? = nil,
    additionalDirectories: [String] = [], allowRestart: Bool = false
  ) async throws -> SubmissionReceipt {
    try await adapter.sendTurn(
      ref,
      input: TurnInput(
        operationId: UUID().uuidString, text: text, workingDirectory: workDir, model: model,
        permission: permission, additionalDirectories: additionalDirectories, allowRestart: allowRestart))
  }

  /// A turn that runs to its end.
  func completedTurn(
    _ ref: NativeSessionRef, _ text: String, model: String? = nil, permission: String? = nil,
    additionalDirectories: [String] = [], allowRestart: Bool = false
  ) async throws {
    let receipt = try await turn(
      ref, text, model: model, permission: permission, additionalDirectories: additionalDirectories,
      allowRestart: allowRestart)
    let finished = try await collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
  }

  /// A project settings file that disables bypass, as a managed setup would.
  func disableBypass() throws {
    try FileManager.default.createDirectory(
      atPath: workDir + "/.claude", withIntermediateDirectories: true)
    try #"{"permissions":{"disableBypassPermissionsMode":"disable"}}"#.write(
      toFile: workDir + "/.claude/settings.json", atomically: true, encoding: .utf8)
  }

  func logLines() throws -> [JSONValue] {
    let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
    return try text.split(separator: "\n").map {
      try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8))
    }
  }

  /// Each launch's arguments, in order.
  /// The permission mode the fake was in when it read each user message, by its text.
  func userModes() throws -> [String: String] {
    var modes: [String: String] = [:]
    for line in try logLines() {
      if let text = line["user"]?.stringValue { modes[text] = line["mode"]?.stringValue }
    }
    return modes
  }

  func launches() throws -> [[String]] {
    try logLines().compactMap { $0["argv"]?.arrayValue?.compactMap(\.stringValue) }
  }

  /// The log entries for control requests of `subtype`.
  func controls(_ subtype: String) throws -> [JSONValue] {
    try logLines().filter { $0["control"]?.stringValue == subtype }
  }
}

/// The values that follow each occurrence of `flag`.
func values(of flag: String, in argv: [String]) -> [String] {
  argv.indices.filter { argv[$0] == flag && $0 + 1 < argv.count }.map { argv[$0 + 1] }
}

@Suite(.serialized) struct ClaudeSessionTests {
  @Test func everyLaunchPassesTheAllowFlagNotBypass() async throws {
    let rig = try Rig()
    _ = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, permission: "plan"))
    let argv = try #require(try rig.launches().first)
    #expect(argv.contains("--allow-dangerously-skip-permissions"))
    #expect(values(of: "--permission-mode", in: argv) == ["plan"])
    #expect(!argv.contains("--dangerously-skip-permissions"))
    await rig.adapter.dispose()
  }

  @Test func aSettingsFileThatDisablesBypassOmitsTheFlag() async throws {
    let rig = try Rig()
    try rig.disableBypass()
    _ = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let argv = try #require(try rig.launches().first)
    #expect(!argv.contains("--allow-dangerously-skip-permissions"))
    await rig.adapter.dispose()
  }

  /// The rig's environment reaches the policy: its CLAUDE_CONFIG_DIR is the folder read.
  @Test func theRigsConfigDirSettingsReachThePolicy() async throws {
    let rig = try Rig()
    let config = try #require(rig.projects.split(separator: "/").dropLast().joined(separator: "/"))
    try #"{"permissions":{"disableBypassPermissionsMode":"disable"}}"#.write(
      toFile: "/" + config + "/settings.json", atomically: true, encoding: .utf8)
    _ = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let argv = try #require(try rig.launches().first)
    #expect(!argv.contains("--allow-dangerously-skip-permissions"))
    await rig.adapter.dispose()
  }

  @Test func readingCommandsDoesNotPassTheFlag() async throws {
    let rig = try Rig()
    _ = try await rig.adapter.readCommands()
    let read = try #require(try rig.logLines().first { $0["commandRead"] != nil })
    let argv = read["commandRead"]?.arrayValue?.compactMap(\.stringValue) ?? []
    #expect(!argv.isEmpty)
    #expect(!argv.contains("--allow-dangerously-skip-permissions"))
    await rig.adapter.dispose()
  }

  private func source(_ rig: Rig) throws -> (NativeSessionRef, URL, String) {
    let cwd = URL(fileURLWithPath: rig.workDir).resolvingSymlinksInPath().path
    let ref = NativeSessionRef(
      nativeSessionId: "external", nativeScope: "owner@example.com", importDirectory: cwd)
    let folder = URL(fileURLWithPath: rig.projects).appendingPathComponent(
      cwd.replacingOccurrences(of: "/", with: "-"))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("external.jsonl")
    let history = #"""
      {"type":"file-history-snapshot","messageId":"x"}
      {"type":"user","uuid":"u","sessionId":"external","cwd":"\#(cwd)","message":{"role":"user","content":"hello"}}
      {"type":"assistant","uuid":"a","sessionId":"external","cwd":"\#(cwd)","message":{"role":"assistant","content":[{"type":"text","text":"hi"}]}}
      """# + "\n"
    try history.write(to: file, atomically: true, encoding: .utf8)
    return (ref, file, history)
  }

  @Test func importedSessionRefusesARegisteredWriterAndRecoversAfterRelease() async throws {
    let rig = try Rig()
    let (ref, file, _) = try source(rig)
    let registrations = URL(fileURLWithPath: rig.projects).deletingLastPathComponent().appendingPathComponent(
      "sessions")
    try FileManager.default.createDirectory(at: registrations, withIntermediateDirectories: true)
    func register(_ pid: Int32, _ session: String) throws {
      let record = try JSONSerialization.data(withJSONObject: ["pid": pid, "sessionId": session])
      try record.write(to: registrations.appendingPathComponent("\(pid).json"), options: .atomic)
    }
    let pid = ProcessInfo.processInfo.processIdentifier
    try register(pid, ref.nativeSessionId)
    let failure = await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
    #expect(failure?.details?["reason"]?.stringValue == "native_session_busy")
    let outcome = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.adapter.reconcile(ref, turn: .init(nativeTurnId: "pending"))
    }
    #expect(outcome?.details?["reason"]?.stringValue == "native_session_busy")
    let steer = await #expect(throws: WorkspaceError.self) {
      try await rig.adapter.steer(ref, turn: .init(nativeTurnId: "pending"), text: "blocked", itemId: "item")
    }
    #expect(steer?.details?["reason"]?.stringValue == "native_session_busy")
    await #expect(throws: WorkspaceError.self) { _ = try await rig.turn(ref, "do not send") }
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.deleteSession(ref) }
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(try rig.launches().isEmpty)
    try register(pid, "unrelated")
    try register(Int32.max, ref.nativeSessionId)
    _ = try await rig.adapter.loadSession(ref)
    await rig.adapter.dispose()
  }

  @Test func aBoundSessionChecksItsAccountBeforeEveryOperation() async throws {
    let email = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: email) }
    try "owner@example.com".write(to: email, atomically: true, encoding: .utf8)
    let rig = try Rig(environment: ["FAKE_CLAUDE_EMAIL_FILE": email.path])
    let (ref, file, _) = try source(rig)
    let snapshot = try await rig.adapter.loadSession(ref)
    #expect(snapshot.items.map(\.nativeItemId) == ["u", "a#0"])
    try "other@example.com".write(to: email, atomically: true, encoding: .utf8)
    let changed = await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
    #expect(changed?.code == .identityChanged)
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.reconcile(ref, turn: nil) }
    let steer = await #expect(throws: WorkspaceError.self) {
      try await rig.adapter.steer(ref, turn: ActiveTurnRef(nativeTurnId: "t"), text: "hello", itemId: "i")
    }
    #expect(steer?.code == .identityChanged)
    await #expect(throws: WorkspaceError.self) { _ = try await rig.turn(ref, "hello") }
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.deleteSession(ref) }
    #expect(try rig.launches().isEmpty)
    #expect(FileManager.default.fileExists(atPath: file.path))
    await rig.adapter.dispose()
  }

  @Test func aBoundSessionRefusesAnAmbiguousOrChangedSource() async throws {
    let rig = try Rig()
    let (ref, file, history) = try source(rig)
    let fm = FileManager.default
    let duplicate = URL(fileURLWithPath: rig.projects).appendingPathComponent("-other/external.jsonl")
    try fm.createDirectory(at: duplicate.deletingLastPathComponent(), withIntermediateDirectories: true)
    try history.write(to: duplicate, atomically: true, encoding: .utf8)
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
    await #expect(throws: WorkspaceError.self) { _ = try await rig.turn(ref, "hello") }
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.deleteSession(ref) }
    try fm.removeItem(at: duplicate)
    try history.replacingOccurrences(of: try #require(ref.importDirectory), with: "/").write(
      to: file, atomically: true, encoding: .utf8)
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
    await #expect(throws: WorkspaceError.self) { _ = try await rig.turn(ref, "hello") }
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.deleteSession(ref) }
    #expect(fm.fileExists(atPath: file.path))
    #expect(try rig.launches().isEmpty)
    await rig.adapter.dispose()
  }

  @Test func aBoundSessionResumesOnlyInItsOwnDirectory() async throws {
    let rig = try Rig()
    let (ref, file, _) = try source(rig)
    let wrong = TurnInput(operationId: "a", text: "hello", workingDirectory: rig.projects)
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.sendTurn(ref, input: wrong) }
    #expect(try rig.launches().isEmpty)
    try await rig.completedTurn(ref, "hello")
    let snapshot = try await rig.adapter.loadSession(ref)
    #expect(snapshot.items.count == 4)
    #expect(try await rig.adapter.deleteSession(ref) == .deleted)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(try await rig.adapter.deleteSession(ref) == .alreadyGone)
    await rig.adapter.dispose()
  }

  @Test func aMalformedTranscriptCannotReplaceGoodHistory() async throws {
    let rig = try Rig()
    var (ref, file, history) = try source(rig)
    _ = try await rig.adapter.loadSession(ref)
    for broken in [
      "", #"{"type":"summary"}"#, history + "{partial", history + #"{"type":"assistant"}"#,
      history.replacingOccurrences(of: "external", with: "wrong"),
      history.replacingOccurrences(of: #""uuid":"u","#, with: ""),
      history.replacingOccurrences(of: #""text":"hi""#, with: #""text":null"#),
    ] {
      try broken.write(to: file, atomically: true, encoding: .utf8)
      let error = await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
      #expect(error?.code == .protocolInvalid)
    }
    ref.nativeSessionId = "../outside"
    let unsafe = await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
    #expect(unsafe?.code == .protocolInvalid)
    await rig.adapter.dispose()
  }

  @Test(arguments: ["project", "transcript", "agents"])
  func anImportNeverFollowsSymbolicLinks(_ kind: String) async throws {
    let rig = try Rig()
    let (ref, file, _) = try source(rig)
    let fm = FileManager.default
    let link: URL
    switch kind {
    case "project": link = file.deletingLastPathComponent()
    case "transcript": link = file
    default:
      link = file.deletingPathExtension()
      try fm.createDirectory(at: link, withIntermediateDirectories: false)
    }
    let target = URL(fileURLWithPath: rig.workDir).appendingPathComponent("outside")
    try fm.moveItem(at: link, to: target)
    try fm.createSymbolicLink(at: link, withDestinationURL: target)
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.deleteSession(ref) }
    #expect(fm.fileExists(atPath: file.path))
    await rig.adapter.dispose()
  }

  /// A dispose is final: no `claude` process starts after it.
  @Test func aDisposedAdapterStartsNoProcessAgain() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    await rig.adapter.dispose()
    let sent = await #expect(throws: WorkspaceError.self) { _ = try await rig.turn(ref, "hello") }
    #expect(sent?.code == .endpointUnavailable)
    await #expect(throws: WorkspaceError.self) {
      _ = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    }
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.startLogin() }
  }

  @Test func inspectsThroughTheFixture() async throws {
    let rig = try Rig()
    let inspection = try await rig.adapter.inspectConnection()
    #expect(inspection.status == .ready)
    #expect(inspection.authStatus == .authenticated)
    #expect(inspection.nativeScope == "owner@example.com")
    #expect(inspection.version == "2.1.282")
    #expect(inspection.capabilities[.permissionDecisions] == .supported)
    #expect(inspection.models?.map(\.id) == ["opus", "sonnet", "haiku"])
    let login = try await rig.adapter.startLogin()
    #expect(login.authUrl.hasPrefix("https://claude.ai/oauth/authorize"))
    try await rig.collector.waitFor {
      $0.kind == .connectionChanged && $0.payload["authStatus"]?.stringValue == "authenticated"
    }
    await rig.adapter.dispose()
  }

  @Test func loginWithoutAURLStopsItsChild() async throws {
    let pidFile = NSTemporaryDirectory() + "b4claude-login-\(UUID().uuidString).pid"
    let rig = try Rig(environment: ["FAKE_CLAUDE_LOGIN_NO_URL_PID_FILE": pidFile])
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.startLogin() }
    let pid = try #require(Int32(String(contentsOfFile: pidFile, encoding: .utf8)))
    defer {
      if ProcessInspector.isAlive(pid: pid) { _ = kill(pid, SIGTERM) }
    }
    for _ in 0..<20 where ProcessInspector.isAlive(pid: pid) {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(!ProcessInspector.isAlive(pid: pid))
    await rig.adapter.dispose()
  }

  @Test func createsASessionAndStreamsATurn() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    #expect(ref.nativeScope == "owner@example.com")
    #expect(UUID(uuidString: ref.nativeSessionId) != nil)
    let receipt = try await rig.turn(ref, "hello")
    #expect(receipt.acknowledged)
    let finished = try await rig.collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    #expect(finished.nativeIds["threadId"] == ref.nativeSessionId)
    #expect(finished.nativeIds["turnId"] == receipt.nativeTurnId)
    let kinds = await rig.collector.events.map(\.kind).filter {
      $0 != .turnStateChanged && $0 != .usageChanged && $0 != .commandsChanged
    }
    #expect(
      kinds == [
        .turnAcknowledged, .messageStarted, .messageDelta, .messageDelta, .messageCompleted, .turnFinished,
      ])
    let acknowledged = await rig.collector.events.first { $0.kind == .turnAcknowledged }
    #expect(acknowledged?.nativeIds["turnId"] == receipt.nativeTurnId)
    #expect(acknowledged?.payload["origin"] == nil)
    let completed = await rig.collector.events.first { $0.kind == .messageCompleted }
    #expect(completed?.payload["item"]?["text"]?.stringValue == "Hello from fake Claude.")
    await rig.adapter.dispose()
  }

  /// Claude Code has no wider allow here: the request offers none, and one sent anyway is refused,
  /// not sent as a plain allow (D-248, amending D-018). The request can still be answered.
  @Test func aWiderAllowOnAToolPermissionIsRefused() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.turn(ref, "use a tool")
    let opened = try await rig.collector.waitFor { $0.kind == .runtimeRequestOpened }
    #expect(AllowScope(requestPayload: opened.payload) == nil)
    let requestRef = RuntimeRequestRef(
      nativeRequestId: opened.nativeIds["requestId"]!, kind: .toolPermission,
      adapterGeneration: opened.adapterGeneration)
    let refused = await #expect(throws: WorkspaceError.self) {
      try await rig.adapter.respond(requestRef, response: .decision(.allowAlways))
    }
    #expect(refused?.code == .unsupportedCapability)
    try await rig.adapter.respond(requestRef, response: .decision(.allowOnce))
    let finished = try await rig.collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    await rig.adapter.dispose()
  }

  /// The fake echoes the rules it was sent as the tool's output.
  @Test func aWiderAllowSendsTheSuggestedRuleForTheSessionOnly() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.turn(ref, "use a suggested tool")
    let opened = try await rig.collector.waitFor { $0.kind == .runtimeRequestOpened }
    #expect(AllowScope(requestPayload: opened.payload) == .session)
    #expect(opened.payload["request"]?["allowRule"]?.stringValue == "Bash(ls -la)")
    let requestRef = RuntimeRequestRef(
      nativeRequestId: opened.nativeIds["requestId"]!, kind: .toolPermission,
      adapterGeneration: opened.adapterGeneration)
    try await rig.adapter.respond(requestRef, response: .decision(.allowAlways))
    let tool = try await rig.collector.waitFor { $0.kind == .toolCompleted }
    let sent = try JSONCoding.decoder.decode(
      JSONValue.self, from: Data((tool.payload["item"]?["output"]?.stringValue ?? "").utf8))
    #expect(
      sent == [
        [
          "type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "ls -la"]], "behavior": "allow",
          "destination": "session",
        ]
      ])
    #expect(try rig.controls("set_permission_mode").isEmpty)
    await rig.adapter.dispose()
  }

  /// A suggestion that only changes the mode offers no allow scope: it is never forwarded.
  @Test func aModeOnlySuggestionIsNeverForwarded() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.turn(ref, "use a modeonly tool")
    let opened = try await rig.collector.waitFor { $0.kind == .runtimeRequestOpened }
    #expect(AllowScope(requestPayload: opened.payload) == nil)
    let requestRef = RuntimeRequestRef(
      nativeRequestId: opened.nativeIds["requestId"]!, kind: .toolPermission,
      adapterGeneration: opened.adapterGeneration)
    let refused = await #expect(throws: WorkspaceError.self) {
      try await rig.adapter.respond(requestRef, response: .decision(.allowAlways))
    }
    #expect(refused?.code == .unsupportedCapability)
    try await rig.adapter.respond(requestRef, response: .decision(.allowOnce))
    let tool = try await rig.collector.waitFor { $0.kind == .toolCompleted }
    #expect(tool.payload["item"]?["output"]?.stringValue == "total 0\n")
    #expect(try rig.controls("set_permission_mode").isEmpty)
    await rig.adapter.dispose()
  }

  @Test func answersAToolPermissionOnceAndPairsTheResult() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.turn(ref, "use a tool")
    let opened = try await rig.collector.waitFor { $0.kind == .runtimeRequestOpened }
    #expect(opened.payload["kind"]?.stringValue == "tool_permission")
    #expect(opened.payload["request"]?["command"]?.stringValue == "ls -la")
    let requestRef = RuntimeRequestRef(
      nativeRequestId: opened.nativeIds["requestId"]!, kind: .toolPermission,
      adapterGeneration: opened.adapterGeneration)
    try await rig.adapter.respond(requestRef, response: .decision(.allowOnce))
    let tool = try await rig.collector.waitFor { $0.kind == .toolCompleted }
    #expect(tool.payload["item"]?["status"]?.stringValue == "completed")
    #expect(tool.payload["item"]?["output"]?.stringValue == "total 0\n")
    let finished = try await rig.collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    do {
      try await rig.adapter.respond(requestRef, response: .decision(.deny))
      Issue.record("second answer must be stale")
    } catch let error as WorkspaceError {
      #expect(error.code == .staleRuntimeRequest)
    }
    await rig.adapter.dispose()
  }

  @Test func deniedToolShowsADeclinedResultAndTheTurnStillCompletes() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.turn(ref, "use a tool")
    let opened = try await rig.collector.waitFor { $0.kind == .runtimeRequestOpened }
    try await rig.adapter.respond(
      RuntimeRequestRef(
        nativeRequestId: opened.nativeIds["requestId"]!, kind: .toolPermission,
        adapterGeneration: opened.adapterGeneration),
      response: .decision(.deny))
    let tool = try await rig.collector.waitFor { $0.kind == .toolCompleted }
    #expect(tool.payload["item"]?["status"]?.stringValue == "declined")
    #expect(tool.payload["item"]?["output"]?.stringValue == "User declined")
    let message = try await rig.collector.waitFor { $0.kind == .messageCompleted }
    #expect(message.payload["item"]?["text"]?.stringValue == "I could not run the command.")
    await rig.adapter.dispose()
  }

  @Test func passesQuestionAnswersThroughAndDeclinesElicitation() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.turn(ref, "ask a question")
    let opened = try await rig.collector.waitFor { $0.kind == .runtimeRequestOpened }
    #expect(opened.payload["kind"]?.stringValue == "user_question")
    try await rig.adapter.respond(
      RuntimeRequestRef(
        nativeRequestId: opened.nativeIds["requestId"]!, kind: .userQuestion,
        adapterGeneration: opened.adapterGeneration),
      response: .answers(["q0": ["blue"]]))
    let message = try await rig.collector.waitFor { $0.kind == .messageCompleted }
    #expect(message.payload["item"]?["text"]?.stringValue == "You chose blue.")
    try await rig.collector.waitFor { $0.kind == .turnFinished }
    _ = try await rig.turn(ref, "trigger elicitation")
    let elicitation = try await rig.collector.waitFor {
      $0.kind == .runtimeRequestOpened && $0.payload["kind"]?.stringValue == "elicitation"
    }
    #expect(elicitation.payload["answerable"]?.boolValue == false)
    let resolved = try await rig.collector.waitFor {
      $0.kind == .runtimeRequestResolved && $0.payload["autoDeclined"]?.boolValue == true
    }
    #expect(resolved.nativeIds["requestId"] == elicitation.nativeIds["requestId"])
    let reply = try await rig.collector.waitFor {
      $0.kind == .messageCompleted
        && $0.payload["item"]?["text"]?.stringValue?.contains("Elicitation") == true
    }
    #expect(reply.payload["item"]?["text"]?.stringValue?.contains("\"action\": \"decline\"") == true)
    await rig.adapter.dispose()
  }

  @Test func interruptEndsAHangingTurnAsCancelled() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let receipt = try await rig.turn(ref, "hang around")
    try await rig.collector.waitFor { $0.kind == .messageDelta }
    let reconcile = try await rig.adapter.reconcile(
      ref, turn: ActiveTurnRef(nativeTurnId: receipt.nativeTurnId!))
    #expect(reconcile.activeTurnOutcome == .unknown)
    let stop = try await rig.adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: receipt.nativeTurnId!))
    #expect(stop.confirmed)
    let finished = try await rig.collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "cancelled")
    await rig.adapter.dispose()
  }

  @Test func crashEndsTheTurnAsFailedAndTheNextSendResumes() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.turn(ref, "crash now")
    let finished = try await rig.collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "failed")
    let changed = try await rig.collector.waitFor {
      $0.kind == .connectionChanged && $0.payload["transport"]?.stringValue == "disconnected"
    }
    #expect(changed.nativeIds["threadId"] == ref.nativeSessionId)
    let after = try await rig.adapter.reconcile(ref, turn: ActiveTurnRef(nativeTurnId: "x"))
    #expect(after.activeTurnOutcome == .known(.failed))
    let receipt = try await rig.turn(ref, "hello again")
    #expect(receipt.acknowledged)
    let again = try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    #expect(again.payload["outcome"]?.stringValue == "completed")
    #expect(again.adapterGeneration == 2)
    await rig.adapter.dispose()
  }

  @Test func failedResultCarriesTheErrorCode() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.turn(ref, "fail please")
    let finished = try await rig.collector.waitFor { $0.kind == .turnFinished }
    #expect(finished.payload["outcome"]?.stringValue == "failed")
    #expect(finished.payload["errorCode"]?.stringValue == "auth_required")
    await rig.adapter.dispose()
  }

  @Test func resumesKnownSessionsAndReportsMissingOnes() async throws {
    let rig = try Rig()
    let known = NativeSessionRef(
      nativeSessionId: "22222222-2222-4222-8222-222222222222", nativeScope: "owner@example.com")
    let receipt = try await rig.turn(known, "hi")
    #expect(receipt.acknowledged)
    try await rig.collector.waitFor { $0.kind == .turnFinished }
    let snapshot = try await rig.adapter.loadSession(known)
    #expect(snapshot.items.map(\.type) == ["userMessage", "agentMessage"])
    #expect(snapshot.items[1].payload["text"]?.stringValue == "Hello from fake Claude.")
    do {
      _ = try await rig.turn(
        NativeSessionRef(nativeSessionId: "missing", nativeScope: "owner@example.com"), "hi")
      Issue.record("expected native_session_missing")
    } catch let error as WorkspaceError {
      #expect(error.code == .nativeSessionMissing)
    }
    await rig.adapter.dispose()
  }

  /// The CLI's "No conversation found" line can arrive after its exit is seen (a grandchild still
  /// holds stderr, or the pipe simply drains late); the session reads stderr to its end before it
  /// reports the exit, so a missing session is still told apart from a crash.
  @Test func aMissingSessionIsRecognisedWhenStderrTrailsTheExit() async throws {
    let rig = try Rig()
    do {
      _ = try await rig.turn(
        NativeSessionRef(nativeSessionId: "missing-late", nativeScope: "owner@example.com"), "hi")
      Issue.record("expected native_session_missing")
    } catch let error as WorkspaceError {
      #expect(error.code == .nativeSessionMissing)
    }
    await rig.adapter.dispose()
  }
  @Test func launchPassesModelPermissionAndDirectories() async throws {
    let rig = try Rig()
    _ = try await rig.adapter.createSession(
      NewSessionInput(
        workingDirectory: rig.workDir, model: "opus", permission: "plan", additionalDirectories: ["/x", "/z"])
    )
    let argv = try #require(try rig.launches().first)
    #expect(argv.filter { $0.hasPrefix("--model") } == ["--model=opus"])
    #expect(values(of: "--permission-mode", in: argv) == ["plan"])
    #expect(!argv.contains("--add-dir"))
    let applied = try rig.controls("apply_flag_settings")
    #expect(
      applied.map { $0["request"]?["settings"] } == [
        ["permissions": ["additionalDirectories": ["/x", "/z"]]]
      ])
    #expect(try rig.controls("list_permission_rules").count == 1)
    await rig.adapter.dispose()
  }

  /// No permission ("As configured"), or one Claude Code does not know, leaves Claude Code's settings.
  @Test func asConfiguredOmitsPermissionMode() async throws {
    let rig = try Rig()
    _ = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    _ = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, permission: "yolo"))
    let launches = try rig.launches()
    #expect(launches.count == 2)
    for argv in launches {
      #expect(!argv.contains("--permission-mode"))
      #expect(!argv.contains { $0.hasPrefix("--model") })
      #expect(!argv.contains("--add-dir"))
    }
    await rig.adapter.dispose()
  }

  @Test func aChangedPermissionIsSentAsAControlRequest() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello")
    try await rig.completedTurn(ref, "hello again", permission: "acceptEdits")
    let sent = try rig.controls("set_permission_mode")
    #expect(sent.map { $0["request"]?["mode"]?.stringValue } == ["acceptEdits"])
    // Sent before the turn's user message, on the same process.
    let order = try rig.logLines().compactMap { $0["control"]?.stringValue ?? $0["user"]?.stringValue }
    #expect(order.suffix(2) == ["set_permission_mode", "hello again"])
    #expect(try rig.launches().count == 1)
    // Unchanged sends nothing more.
    try await rig.completedTurn(ref, "third", permission: "acceptEdits")
    #expect(try rig.controls("set_permission_mode").count == 1)
    #expect(try rig.launches().count == 1)
    // Unset ("As configured") is a control request too: the settings' own mode, here Claude Code's default.
    try await rig.completedTurn(ref, "fourth")
    #expect(try rig.controls("get_settings").count == 1)
    #expect(
      try rig.controls("set_permission_mode").map { $0["request"]?["mode"]?.stringValue }
        == ["acceptEdits", "default"])
    #expect(try rig.launches().count == 1)
    try await rig.completedTurn(ref, "fifth")  // a clear is recorded as cleared
    #expect(try rig.controls("set_permission_mode").count == 2)
    await rig.adapter.dispose()
  }

  @Test func aClearGoesToTheSettingsOwnDefaultMode() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_DEFAULT_MODE": "plan"])
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello")
    try await rig.completedTurn(ref, "second", permission: "acceptEdits")
    try await rig.completedTurn(ref, "third")
    #expect(
      try rig.controls("set_permission_mode").map { $0["request"]?["mode"]?.stringValue }
        == ["acceptEdits", "plan"])
    #expect(try rig.launches().count == 1)
    await rig.adapter.dispose()
  }

  @Test func anUnknownPermissionIdClearsToTheSettingsDefault() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, permission: "acceptEdits"))
    try await rig.completedTurn(ref, "hello", permission: "acceptEdits")
    #expect(try rig.controls("set_permission_mode").isEmpty)
    try await rig.completedTurn(ref, "second", permission: "yolo")
    #expect(
      try rig.controls("set_permission_mode").map { $0["request"]?["mode"]?.stringValue } == ["default"])
    #expect(try rig.launches().count == 1)
    await rig.adapter.dispose()
  }

  /// A process launched with the allow flag switches into `bypassPermissions` live: no restart either way.
  @Test func aChangeToBypassPermissionsIsSentToTheLiveProcess() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, permission: "acceptEdits"))
    try await rig.completedTurn(ref, "hello", permission: "acceptEdits")
    try await rig.completedTurn(ref, "hello again", permission: "bypassPermissions")
    try await rig.completedTurn(ref, "third", permission: "plan")
    #expect(
      try rig.controls("set_permission_mode").map { $0["request"]?["mode"]?.stringValue }
        == ["bypassPermissions", "plan"])
    #expect(try rig.launches().count == 1)
    await rig.adapter.dispose()
  }

  /// A process that cannot enter bypass for want of the flag (`bypass_not_launched`) is restarted on the
  /// same conversation in it; once there, nothing more is asked.
  @Test func bypassRefusedForWantOfTheFlagRestartsWithIt() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_IGNORE_ALLOW_FLAG": "1"])
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, permission: "acceptEdits"))
    try await rig.completedTurn(ref, "hello", permission: "acceptEdits")
    // Without the owner's consent the restart is refused, and nothing reaches Claude Code but the refused
    // switch.
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.turn(ref, "hello again", permission: "bypassPermissions")
    }
    #expect(refused?.details?["reason"]?.stringValue == "restart_required")
    #expect(refused?.details?["restartCause"]?.stringValue == "bypass_not_launched")
    #expect(try rig.launches().count == 1)
    #expect(try rig.logLines().compactMap { $0["user"]?.stringValue } == ["hello"])
    try await rig.completedTurn(ref, "hello again", permission: "bypassPermissions", allowRestart: true)
    // The refused send's switch, then the consented one's: both refused live.
    #expect(
      try rig.controls("set_permission_mode").map { $0["request"]?["mode"]?.stringValue }
        == ["bypassPermissions", "bypassPermissions"])
    let launches = try rig.launches()
    #expect(launches.count == 2)
    let restarted = try #require(launches.last)
    #expect(values(of: "--resume", in: restarted) == [ref.nativeSessionId])
    #expect(values(of: "--permission-mode", in: restarted) == ["bypassPermissions"])
    try await rig.completedTurn(ref, "third", permission: "bypassPermissions")
    #expect(try rig.controls("set_permission_mode").count == 2)
    #expect(try rig.launches().count == 2)
    await rig.adapter.dispose()
  }

  /// Bypass that Claude Code's settings forbid is reported, never restarted for: a launch is refused too.
  @Test(arguments: ["disabled", "restricted"]) func bypassThatSettingsForbidIsReported(
    _ kind: String
  )
    async throws
  {
    let rig = try Rig(environment: ["FAKE_CLAUDE_BYPASS": kind])
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello")
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.turn(ref, "hello again", permission: "bypassPermissions")
    }
    #expect(refused?.code == .unsupportedCapability)
    #expect(refused?.message == "Claude Code's settings do not allow Bypass permissions here.")
    #expect(refused?.details?["reason"]?.stringValue == "bypass_unavailable")
    #expect(refused?.details?["errorCode"]?.stringValue == "bypass_\(kind)")
    #expect(refused?.details?["control"]?.stringValue == "set_permission_mode")
    #expect(try rig.launches().count == 1)
    #expect(try rig.logLines().compactMap { $0["user"]?.stringValue } == ["hello"])
    await rig.adapter.dispose()
  }

  /// A settings file that disables bypass: the switch is reported `bypass_disabled` and never restarted.
  @Test func bypassASettingsFileDisablesIsReported() async throws {
    let rig = try Rig()
    try rig.disableBypass()
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, permission: "acceptEdits"))
    try await rig.completedTurn(ref, "hello", permission: "acceptEdits")
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.turn(ref, "hello again", permission: "bypassPermissions")
    }
    #expect(refused?.code == .unsupportedCapability)
    #expect(refused?.details?["reason"]?.stringValue == "bypass_unavailable")
    #expect(refused?.details?["errorCode"]?.stringValue == "bypass_disabled")
    #expect(try rig.launches().count == 1)
    #expect(try rig.logLines().compactMap { $0["user"]?.stringValue } == ["hello"])
    // Nothing is cached: the next send asks again.
    _ = try? await rig.turn(ref, "once more", permission: "bypassPermissions")
    #expect(try rig.controls("set_permission_mode").count == 2)
    #expect(try rig.launches().count == 1)
    await rig.adapter.dispose()
  }

  /// A Bypass that Claude Code restricts leaves the mode that was applied before it: the next send in
  /// that mode asks nothing and runs in it, and a later Bypass is asked for again, never restarted.
  @Test func aRestrictedBypassLeavesTheAppliedModeAsItWas() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_BYPASS": "restricted"])
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, permission: "acceptEdits"))
    try await rig.completedTurn(ref, "hello", permission: "acceptEdits")
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.turn(ref, "hello again", permission: "bypassPermissions")
    }
    #expect(refused?.details?["reason"]?.stringValue == "bypass_unavailable")
    #expect(refused?.details?["errorCode"]?.stringValue == "bypass_restricted")
    try await rig.completedTurn(ref, "back", permission: "acceptEdits")
    #expect(
      try rig.controls("set_permission_mode").map { $0["request"]?["mode"]?.stringValue }
        == ["bypassPermissions"])
    #expect(try rig.userModes() == ["hello": "acceptEdits", "back": "acceptEdits"])
    let again = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.turn(ref, "once more", permission: "bypassPermissions")
    }
    #expect(again?.details?["reason"]?.stringValue == "bypass_unavailable")
    #expect(try rig.controls("set_permission_mode").count == 2)
    #expect(try rig.launches().count == 1)
    await rig.adapter.dispose()
  }

  /// An approved ExitPlanMode takes Claude Code out of plan mode by itself, reported only in a status
  /// frame. The mode the adapter holds as applied follows it, so a thread still set to plan is put back
  /// in plan on its next send rather than left running in the mode Claude Code chose.
  @Test func plansOwnExitIsFollowedAndAThreadInPlanGoesBack() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, permission: "plan"))
    try await rig.completedTurn(ref, "exitplan", permission: "plan")
    try await rig.completedTurn(ref, "next", permission: "plan")
    #expect(
      try rig.controls("set_permission_mode").map { $0["request"]?["mode"]?.stringValue } == ["plan"])
    #expect(try rig.userModes() == ["exitplan": "plan", "next": "plan"])
    #expect(try rig.launches().count == 1)
    await rig.adapter.dispose()
  }

  /// A send in the mode Claude Code already moved to by itself asks nothing: applied is that mode.
  @Test func aSendInTheModePlanLeftForAsksNothing() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, permission: "plan"))
    try await rig.completedTurn(ref, "exitplan acceptEdits", permission: "plan")
    try await rig.completedTurn(ref, "next", permission: "acceptEdits")
    #expect(try rig.controls("set_permission_mode").isEmpty)
    #expect(try rig.userModes() == ["exitplan acceptEdits": "plan", "next": "acceptEdits"])
    await rig.adapter.dispose()
  }

  @Test func aChangedModelIsSentAsAControlRequest() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, model: "opus"))
    try await rig.completedTurn(ref, "hello", model: "opus")
    #expect(try rig.controls("set_model").isEmpty)
    try await rig.completedTurn(ref, "hello again", model: "sonnet")
    #expect(try rig.controls("set_model").map { $0["request"]?["model"]?.stringValue } == ["sonnet"])
    #expect(try rig.launches().count == 1)
    // Unset ("Default") sends `"model": null`.
    try await rig.completedTurn(ref, "back to default")
    let models = try rig.controls("set_model").map { $0["request"]?["model"] }
    #expect(models == [.string("sonnet"), .null])
    #expect(try rig.launches().count == 1)
    try await rig.completedTurn(ref, "still default")  // nothing more is sent
    #expect(try rig.controls("set_model").count == 2)
    await rig.adapter.dispose()
  }

  @Test func anUnknownModelIsReportedNotRestarted() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello")
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.turn(ref, "hello again", model: "not-a-model")
    }
    #expect(refused?.code == .unsupportedCapability)
    #expect(refused?.message.contains("set_model") == true)
    #expect(refused?.details?["errorCode"]?.stringValue == "catalog_unknown")
    #expect(refused?.details?["control"]?.stringValue == "set_model")
    #expect(try rig.launches().count == 1)
    #expect(try rig.logLines().compactMap { $0["user"]?.stringValue } == ["hello"])
    await rig.adapter.dispose()
  }

  /// A refusal with no `error_code` is the shape of a subtype this Claude Code does not know: the model is
  /// applied by a launch with it instead.
  @Test func aRequestClaudeCodeDoesNotKnowTakesARestart() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_REJECT_CONTROL": "set_model"])
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello")
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.turn(ref, "hello again", model: "sonnet")
    }
    #expect(refused?.details?["reason"]?.stringValue == "restart_required")
    #expect(refused?.details?["restartCause"]?.stringValue == "set_model_refused")
    #expect(try rig.launches().count == 1)
    #expect(try rig.logLines().compactMap { $0["user"]?.stringValue } == ["hello"])
    try await rig.completedTurn(ref, "hello again", model: "sonnet", allowRestart: true)
    let launches = try rig.launches()
    #expect(launches.count == 2)
    #expect(launches.last?.contains("--model=sonnet") == true)
    await rig.adapter.dispose()
  }

  /// A coded refusal of `get_settings` crosses the relay in fixed text; Claude Code's own text stays in the log.
  @Test func aCodedGetSettingsRefusalIsFixedText() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_REFUSE_CODE": "get_settings:internal_failure"])
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello", permission: "acceptEdits")
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.turn(ref, "hello again")  // clearing the permission reads get_settings
    }
    #expect(refused?.code == .unsupportedCapability)
    #expect(refused?.message == "Claude Code refused to report its settings.")
    #expect(refused?.details?["control"]?.stringValue == "get_settings")
    #expect(refused?.details?["errorCode"]?.stringValue == "internal_failure")
    await rig.adapter.dispose()
  }

  /// The process exiting on a settings request is the runtime's failure, not an offer to restart; the next
  /// send starts it again.
  @Test func anExitDuringSettleIsNotARestartOffer() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_EXIT_ON_CONTROL": "set_permission_mode"])
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello")
    let failed = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.turn(ref, "hello again", permission: "acceptEdits")
    }
    #expect(failed?.code == .endpointUnavailable)
    #expect(failed?.details?["reason"]?.stringValue != "restart_required")
    #expect(try rig.launches().count == 1)
    try await rig.completedTurn(ref, "third", permission: "acceptEdits")
    #expect(try rig.launches().count == 2)
    await rig.adapter.dispose()
  }

  /// `admitSend` brings the live process to the send's settings before any turn is made.
  @Test func admitSendAppliesSettingsBeforeTheTurn() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello")
    let input = TurnInput(
      operationId: UUID().uuidString, text: "next", workingDirectory: rig.workDir,
      permission: "acceptEdits", additionalDirectories: ["/x"])
    try await rig.adapter.admitSend(ref, input: input)
    let order = try rig.logLines().compactMap { $0["control"]?.stringValue ?? $0["user"]?.stringValue }
    let hello = try #require(order.firstIndex(of: "hello"))
    #expect(
      Array(order[(hello + 1)...]) == ["apply_flag_settings", "list_permission_rules", "set_permission_mode"])
    let receipt = try await rig.adapter.sendTurn(ref, input: input)
    try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    let after = try rig.logLines().compactMap { $0["control"]?.stringValue ?? $0["user"]?.stringValue }
    #expect(
      Array(after[(hello + 1)...]) == [
        "apply_flag_settings", "list_permission_rules", "set_permission_mode", "next",
      ])
    #expect(try rig.launches().count == 1)
    await rig.adapter.dispose()
  }

  @Test func aRefusalsCodeDecidesWhetherARestartWouldHelp() {
    func refusal(_ code: String?) -> WorkspaceError {
      var details: [String: JSONValue] = ["refused": true]
      if let code { details["errorCode"] = .string(code) }
      return WorkspaceError(.internalError, "no", details: .object(details))
    }
    #expect(
      ClaudeAdapter.restartCause(control: "set_permission_mode", refusal: refusal("bypass_not_launched"))
        == "bypass_not_launched")
    #expect(ClaudeAdapter.restartCause(control: "set_model", refusal: refusal(nil)) == "set_model_refused")
    #expect(
      ClaudeAdapter.restartCause(control: "set_permission_mode", refusal: refusal(nil))
        == "set_permission_mode_refused")
    #expect(
      ClaudeAdapter.restartCause(control: "get_settings", refusal: refusal(nil)) == "get_settings_refused")
    #expect(ClaudeAdapter.restartCause(control: "set_model", refusal: refusal("catalog_unknown")) == nil)
    #expect(ClaudeAdapter.restartCause(control: "apply_flag_settings", refusal: refusal(nil)) == nil)
    #expect(
      ClaudeAdapter.restartCause(control: "set_permission_mode", refusal: refusal("bypass_disabled")) == nil)
  }

  /// A changed folder list is `apply_flag_settings` on the live process: no restart, then the confirmation.
  @Test func changedDirectoriesAreSentToTheLiveProcess() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, additionalDirectories: ["/x"]))
    try await rig.completedTurn(ref, "hello", additionalDirectories: ["/x"])
    try await rig.completedTurn(ref, "hello again", additionalDirectories: ["/y"])
    try await rig.completedTurn(ref, "third", additionalDirectories: ["/y"])
    try await rig.completedTurn(ref, "fourth", additionalDirectories: [])
    let lists = try rig.controls("apply_flag_settings").map {
      $0["request"]?["settings"]?["permissions"]?["additionalDirectories"]?.arrayValue?.compactMap(
        \.stringValue)
    }
    #expect(lists == [["/x"], ["/y"], []])
    #expect(try rig.launches().count == 1)
    // The second turn: the list, its confirmation, then the message.
    let order = try rig.logLines().compactMap { $0["control"]?.stringValue ?? $0["user"]?.stringValue }
    let second = try #require(order.firstIndex(of: "hello again"))
    #expect(
      Array(order[(second - 2)...second]) == ["apply_flag_settings", "list_permission_rules", "hello again"])
    await rig.adapter.dispose()
  }

  @Test func theFolderListIsSentAgainAfterARelaunch() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, additionalDirectories: ["/x"]))
    let crashing = try await rig.turn(ref, "please crash", additionalDirectories: ["/x"])
    let finished = try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == crashing.nativeTurnId
    }
    #expect(finished.payload["outcome"]?.stringValue == "failed")
    try await rig.completedTurn(ref, "after", additionalDirectories: ["/x"])
    #expect(try rig.launches().count == 2)
    let lists = try rig.controls("apply_flag_settings").map {
      $0["request"]?["settings"]?["permissions"]?["additionalDirectories"]?.arrayValue?.compactMap(
        \.stringValue)
    }
    #expect(lists == [["/x"], ["/x"]])
    await rig.adapter.dispose()
  }

  @Test func aSessionWithNoFoldersSendsNothing() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello")
    try await rig.completedTurn(ref, "hello again")
    #expect(try rig.controls("apply_flag_settings").isEmpty)
    #expect(try rig.controls("list_permission_rules").isEmpty)
    await rig.adapter.dispose()
  }

  /// The confirmation compares resolved paths: a symlinked, slash-trailed folder is the folder Claude Code lists.
  @Test func confirmationComparesResolvedPaths() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_RESOLVE_DIRECTORIES": "1"])
    // Outside the session's working folder, so only the normalised comparison can match it.
    let outside = NSTemporaryDirectory() + "b4res-\(UUID().uuidString.prefix(8))"
    defer { try? FileManager.default.removeItem(atPath: outside) }
    let real = outside + "/real"
    try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
    let link = outside + "/link"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "hello", additionalDirectories: [link + "/"])
    #expect(try rig.controls("apply_flag_settings").count == 1)
    await rig.adapter.dispose()
  }

  /// A folder Claude Code's own list does not hold refuses the send: counts only, no path, no message sent.
  @Test func aFolderClaudeCodeDoesNotListRefusesTheSend() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_DROP_DIRECTORY": "/y"])
    let ref = try await rig.adapter.createSession(
      NewSessionInput(workingDirectory: rig.workDir, additionalDirectories: ["/x"]))
    try await rig.completedTurn(ref, "hello", additionalDirectories: ["/x"])
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.turn(ref, "hello again", additionalDirectories: ["/y"])
    }
    #expect(refused?.code == .unsupportedCapability)
    #expect(refused?.details?["control"]?.stringValue == "apply_flag_settings")
    #expect(refused?.details?["missing"]?.numberValue == 1)
    #expect(try rig.logLines().compactMap { $0["user"]?.stringValue } == ["hello"])
    await rig.adapter.dispose()
  }

  /// Neither a missing folder nor a refused request carries a path (the error crosses the relay).
  @Test func aFolderRefusalNamesNoPath() async throws {
    func check(_ environment: [String: String]) async throws {
      let rig = try Rig(environment: environment)
      let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
      try await rig.completedTurn(ref, "hello")
      let refused = await #expect(throws: WorkspaceError.self) {
        _ = try await rig.turn(ref, "hello again", additionalDirectories: ["/y"])
      }
      #expect(refused?.code == .unsupportedCapability)
      #expect(refused?.message.contains("/y") == false)
      if environment.keys.contains("FAKE_CLAUDE_REJECT_CONTROL") {
        // No error_code: an older Claude Code, so the text says what to do.
        #expect(
          refused?.message
            == "Claude Code refused this thread's folders. Update Claude Code to 2.1.282 or later.")
      }
      let detailText = String(describing: refused?.details as Any)
      #expect(!detailText.contains("/"))
      await rig.adapter.dispose()
    }
    try await check(["FAKE_CLAUDE_DROP_DIRECTORY": "/y"])
    try await check(["FAKE_CLAUDE_REJECT_CONTROL": "apply_flag_settings"])
    try await check(["FAKE_CLAUDE_REJECT_CONTROL": "list_permission_rules"])
  }

  /// A folder inside the session's working folder is present though Claude Code does not list it.
  @Test func aFolderInsideTheWorkingFolderCountsAsListed() async throws {
    let parent = NSTemporaryDirectory() + "b4cwd-\(UUID().uuidString.prefix(8))"
    let sub = parent + "/sub"
    try FileManager.default.createDirectory(atPath: sub, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: parent) }
    let rig = try Rig(environment: ["FAKE_CLAUDE_DROP_DIRECTORY": sub])
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: parent))
    let receipt = try await rig.adapter.sendTurn(
      ref,
      input: TurnInput(
        operationId: UUID().uuidString, text: "hello", workingDirectory: parent,
        additionalDirectories: [sub]))
    let finished = try await rig.collector.waitFor {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId
    }
    #expect(finished.payload["outcome"]?.stringValue == "completed")
    await rig.adapter.dispose()
  }

  /// A folder Claude Code lists through an ancestor is present.
  @Test func anAncestorCountsAsListed() async throws {
    let rig = try Rig(environment: ["FAKE_CLAUDE_DROP_DIRECTORY": "/anc/child"])
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    // The fake lists `/anc` too, so the dropped child is covered by its ancestor.
    try await rig.completedTurn(ref, "hello", additionalDirectories: ["/anc", "/anc/child"])
    await rig.adapter.dispose()
  }

  // MARK: Commands

  @Test func aStartedSessionReportsItsCommands() async throws {
    let rig = try Rig()
    _ = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let event = try await rig.collector.waitFor { $0.kind == .commandsChanged }
    let commands = try #require(try event.payload["commands"]?.decode([RuntimeCommand].self))
    // The entry no composer token can spell is dropped; a description keeps its first line.
    #expect(commands.map(\.name) == ["context", "compact", "superpowers:brainstorming"])
    #expect(commands[1].description == "Summarize the conversation so far")
    #expect(commands[1].argumentHint == "[instructions]")
    #expect(commands[0].argumentHint == nil)
    #expect(commands[2].aliases == ["brainstorming"])
    #expect(event.connectionId == "c1")
    #expect(event.nativeIds.isEmpty)
    await rig.adapter.dispose()
  }

  @Test func readsCommandsWithoutSendingAMessage() async throws {
    let rig = try Rig()
    let commands = try await rig.adapter.readCommands()
    #expect(commands.map(\.name) == ["context", "compact", "superpowers:brainstorming"])
    // One launch, and no user message.
    #expect(try rig.logLines().filter { $0["commandRead"] != nil }.count == 1)
    #expect(try rig.launches().isEmpty)
    #expect(try rig.logLines().allSatisfy { $0["user"] == nil })
    // The fixture opens its transcript at launch; nothing was written to it.
    let written = FileManager.default.enumerator(atPath: rig.projects)?.compactMap { $0 as? String } ?? []
    for file in written where file.hasSuffix(".jsonl") {
      #expect(try Data(contentsOf: URL(fileURLWithPath: rig.projects + "/" + file)).isEmpty)
    }
    await rig.adapter.dispose()
  }

  /// As 2.1.282 answers a local command live: one synthetic message, no inference, a plain result.
  @Test func aCommandSentAsAMessageRunsAsATurn() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "/context")
    let completed = await rig.collector.events.first { $0.kind == .messageCompleted }
    #expect(completed?.payload["item"]?["text"]?.stringValue?.hasPrefix("## Context Usage") == true)
    #expect(await rig.collector.events.filter { $0.kind == .messageCompleted }.count == 1)
    await rig.adapter.dispose()
  }
}
