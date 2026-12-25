import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import os

/// One `claude` stream-json process for one native session: launch, `initialize` handshake, control
/// request matching, and a single inbound stream of frames with an exit marker at the end.
actor ClaudeSession {
  struct Options: Sendable {
    var executablePath: String
    var environment: [String: String]
    var workingDirectory: String
    var sessionId: String
    var resume: Bool
    var clientVersion: String
    var model: String?
    /// Nil leaves the mode to Claude Code's own settings.
    var permissionMode: String?
    /// Whether the launch passes `--allow-dangerously-skip-permissions` (`ClaudeBypassPolicy`).
    var allowBypass: Bool = false
    var handshakeTimeout: Duration = .seconds(30)
  }

  enum Inbound: Sendable {
    case frame(ClaudeStream.Frame)
    case exited(ExitStatus, stderrTail: String)
  }

  let sessionId: String
  let inbound: AsyncStream<Inbound>
  private let continuation: AsyncStream<Inbound>.Continuation
  private let options: Options
  private var process: StreamingProcess?
  private var pending: [String: CheckedContinuation<JSONValue, any Error>] = [:]
  private var counter = 0
  private var exited: (ExitStatus, String)?
  private let logger = Logger(subsystem: "com.cacheplane.b4app", category: "claude.session")

  init(options: Options) {
    self.options = options
    self.sessionId = options.sessionId
    (inbound, continuation) = AsyncStream<Inbound>.makeStream()
  }

  /// The commands the handshake reported; empty when it named none. Claude Code can answer before
  /// its plugins have loaded, so the list may be short of what a later session reports.
  private(set) var commands: [RuntimeCommand] = []

  /// The permission mode Claude Code last reported: its `system/init`, a `system/status` that names one
  /// (Claude Code changes its own mode, as an approved ExitPlanMode does, and says so only there), or the
  /// answer to `set_permission_mode`. Read off the frames in the order they arrive, before any later
  /// control answer is handed back; nil until one names a mode.
  private(set) var reportedPermissionMode: String?

  var isRunning: Bool { process?.isRunning ?? false }
  var processIdentifier: Int32? { process?.processIdentifier }

  /// Spawn and complete the `initialize` handshake. A process that exits before answering (for
  /// example `--resume` of an unknown id) surfaces as `endpoint_unavailable` with its stderr tail.
  func start() async throws {
    var launch = ClaudeStream.LaunchOptions()
    if options.resume {
      launch.resumeSessionId = options.sessionId
    } else {
      launch.sessionId = options.sessionId
    }
    launch.model = options.model
    launch.permissionMode = options.permissionMode
    launch.allowBypass = options.allowBypass
    let child = try StreamingProcess.start(
      executable: options.executablePath, arguments: launch.arguments,
      environment: ClaudeStream.childEnvironment(
        from: options.environment, clientVersion: options.clientVersion),
      workingDirectory: options.workingDirectory)
    process = child
    logger.info(
      "started pid \(child.processIdentifier, privacy: .public) session \(self.sessionId, privacy: .public)")
    Task { await self.readLoop(child) }
    do {
      let answer = try await control("initialize", ["hooks": [:]], timeout: options.handshakeTimeout)
      commands = ClaudeStream.commands(initialize: answer)
    } catch {
      child.terminate()
      let failure = WorkspaceError.from(error)
      throw WorkspaceError(
        failure.code == .endpointUnavailable ? .endpointUnavailable : .incompatibleVersion,
        "Claude Code handshake failed: \(failure.message)",
        details: ["stderr": .string(child.recentStderr()), "cause": failure.details ?? .null])
    }
  }

  private func readLoop(_ child: StreamingProcess) async {
    var lines = LineDecoder()
    for await chunk in child.stdout {
      for line in lines.push(chunk) { dispatch(ClaudeStream.decodeFrame(line)) }
    }
    let status = await child.waitForExit()
    // The exit can be seen before stderr is read to its end, and the tail is what tells a resume of
    // an unknown session ("No conversation found") from a crash. A grandchild that keeps stderr
    // open must not hold the exit back, hence the bound.
    await Self.stderrEnd(of: child, atMost: .seconds(2))
    let tail = child.recentStderr()
    exited = (status, tail)
    if self.process === child { process = nil }
    let failure = WorkspaceError(
      .endpointUnavailable, "claude exited (\(status)).\(tail.isEmpty ? "" : " \(tail.suffix(400))")",
      details: ["reason": "exited", "stderr": .string(tail)])
    for continuation in pending.values { continuation.resume(throwing: failure) }
    pending = [:]
    continuation.yield(.exited(status, stderrTail: tail))
    continuation.finish()
  }

  /// Returns when `child`'s stderr reaches end of file, or after `limit`, whichever comes first.
  private static func stderrEnd(of child: StreamingProcess, atMost limit: Duration) async {
    let (first, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let ended = Task {
      await child.waitForStderrEnd()
      signal.yield()
    }
    let alarm = Task {
      try? await Task.sleep(for: limit)
      signal.yield()
    }
    for await _ in first { break }
    alarm.cancel()
    ended.cancel()
  }

  private func dispatch(_ frame: ClaudeStream.Frame) {
    switch frame {
    case .systemInit(let initFrame):
      if let mode = initFrame.permissionMode { reportedPermissionMode = mode }
    case .system(subtype: "status", let body):
      if let mode = body["permissionMode"]?.stringValue { reportedPermissionMode = mode }
    default: break
    }
    if case .controlResponse(let response) = frame,
      let waiter = pending.removeValue(forKey: response.requestId)
    {
      if response.subtype == "error" {
        // A refusal: `refused` tells it from a timeout or an exit, `errorCode` is Claude Code's own code.
        var details: [String: JSONValue] = ["refused": true]
        if let code = response.errorCode { details["errorCode"] = .string(code) }
        waiter.resume(
          throwing: WorkspaceError(
            .internalError, response.error ?? "Claude Code rejected the request.", details: .object(details)))
      } else {
        waiter.resume(returning: response.response ?? [:])
      }
      return
    }
    continuation.yield(.frame(frame))
  }

  /// Send a `control_request` and await its `control_response`.
  func control(
    _ subtype: String, _ body: [String: JSONValue], timeout: Duration = .seconds(15)
  ) async throws
    -> JSONValue
  {
    guard let process, process.isRunning else {
      throw WorkspaceError(.endpointUnavailable, "claude is not running for session \(sessionId).")
    }
    counter += 1
    let requestId = "b4-\(counter)"
    var request = body
    request["subtype"] = .string(subtype)
    let line = try NDJSON.encodeLine(
      JSONValue.object([
        "type": "control_request", "request_id": .string(requestId), "request": .object(request),
      ]))
    return try await withCheckedThrowingContinuation { continuation in
      pending[requestId] = continuation
      do {
        try process.write(line)
      } catch {
        pending[requestId] = nil
        continuation.resume(throwing: error)
        return
      }
      Task {
        try? await Task.sleep(for: timeout)
        self.expire(requestId, subtype: subtype, after: timeout)
      }
    }
  }

  private func expire(_ requestId: String, subtype: String, after timeout: Duration) {
    pending.removeValue(forKey: requestId)?.resume(
      throwing: WorkspaceError(
        .endpointUnavailable, "Claude Code did not answer \"\(subtype)\" within \(timeout).",
        details: ["reason": "timeout", "subtype": .string(subtype)]))
  }

  /// `set_model`; nil sends `"model": null`, which resets to Claude Code's default model.
  func setModel(_ model: String?) async throws {
    _ = try await control("set_model", ["model": model.map { .string($0) } ?? .null])
  }

  /// `set_permission_mode`; returns the mode the answer echoes (nil when it echoes none).
  @discardableResult func setPermissionMode(_ mode: String) async throws -> String? {
    let echoed = try await control("set_permission_mode", ["mode": .string(mode)])["mode"]?.stringValue
    reportedPermissionMode = echoed ?? mode
    return echoed
  }

  /// `get_settings`: the whole answer (`effective`, `sources`, `applied`).
  func getSettings() async throws -> JSONValue {
    try await control("get_settings", [:])
  }

  /// `apply_flag_settings` with the whole folder list: the flag layer's `permissions.additionalDirectories`.
  func applyDirectories(_ directories: [String]) async throws {
    _ = try await control(
      "apply_flag_settings",
      ["settings": ["permissions": ["additionalDirectories": .array(directories.map { .string($0) })]]])
  }

  /// `list_permission_rules`: the paths of `state.workspaceDirectories`.
  func workspaceDirectories() async throws -> [String] {
    let answer = try await control("list_permission_rules", [:])
    return answer["state"]?["workspaceDirectories"]?.arrayValue?.compactMap { $0["path"]?.stringValue } ?? []
  }

  /// Write a pre-encoded line (a `user` message or a `control_response`).
  func send(_ line: Data) throws {
    guard let process else {
      throw WorkspaceError(.endpointUnavailable, "claude is not running for session \(sessionId).")
    }
    try process.write(line)
  }

  /// Close stdin (the protocol's end-of-session), let the child exit, then terminate after the grace
  /// period. Polling the child's recorded exit keeps the deadline bounded even when EOF is ignored:
  /// `waitForExit()` cannot be cancelled, so a racing task group would wait for it forever.
  static func closeProcess(_ process: StreamingProcess, grace: Duration = .seconds(2)) async -> Bool {
    process.closeInput()
    let deadline = ContinuousClock.now + grace
    while process.isRunning && ContinuousClock.now < deadline && !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(50))
    }
    if process.isRunning {
      process.terminate()
      return false
    }
    return true
  }

  func close() async {
    guard let process else { return }
    _ = await Self.closeProcess(process)
  }
}
