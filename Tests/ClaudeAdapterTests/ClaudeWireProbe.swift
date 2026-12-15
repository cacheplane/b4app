import Foundation
import WorkspacePlatform
import WorkspaceProtocol

@testable import ClaudeAdapter

/// A bare `claude` stream-json process for the live settings checks: the real CLI on the wire, with no
/// adapter between. It keeps every line it reads, answers `can_use_tool` through the caller's closure,
/// and reports a refused control request as data (`error`, `errorCode`) instead of throwing. Test
/// target only; the live suite that uses it is gated on `B4APP_LIVE_CLAUDE=1`.
actor ClaudeWireProbe {
  struct Answer: Sendable {
    var response: JSONValue?
    var error: String?
    var errorCode: String?
  }

  struct TurnRecord: Sendable {
    /// Every `can_use_tool` of the turn.
    var asked: [ClaudeStream.ControlRequestFrame] = []
    /// The `tool_use` blocks of the turn's top-level assistant frames, in order.
    var toolNames: [String] = []
    /// `message.model` of each top-level assistant frame.
    var models: [String] = []
    var result: ClaudeStream.ResultFrame?
    var frames: [ClaudeStream.Frame] = []
  }

  struct ProbeFailure: Error, CustomStringConvertible {
    var description: String
  }

  nonisolated let sessionId: String
  private(set) var initialize: JSONValue = .null
  private let process: StreamingProcess
  private var received: [ClaudeStream.Frame] = []
  private var rawLines: [String] = []
  private var pending: [String: CheckedContinuation<Answer, any Error>] = [:]
  private var counter = 0
  private var exitedWith: ExitStatus?

  private init(process: StreamingProcess, sessionId: String) {
    self.process = process
    self.sessionId = sessionId
  }

  /// `ClaudeStream.LaunchOptions` with `model` and `permissionMode` set, its arguments followed by
  /// `extraArguments`; `initialize` is awaited. `resume` launches with `--resume` on that session id.
  static func launch(
    cwd: String, permissionMode: String?, model: String? = "haiku", extraArguments: [String] = [],
    resume: String? = nil
  ) async throws -> ClaudeWireProbe {
    let environment = ProcessInfo.processInfo.environment
    guard let claude = ExecutableLocator.find("claude", explicitPath: nil, environment: environment) else {
      throw ProbeFailure(description: "no `claude` executable found")
    }
    var options = ClaudeStream.LaunchOptions()
    let sessionId = resume ?? UUID().uuidString.lowercased()
    if resume != nil {
      options.resumeSessionId = sessionId
    } else {
      options.sessionId = sessionId
    }
    options.model = model
    options.permissionMode = permissionMode
    let child = try StreamingProcess.start(
      executable: claude.path, arguments: options.arguments + extraArguments,
      environment: ClaudeStream.childEnvironment(from: environment, clientVersion: "live-test"),
      workingDirectory: cwd)
    let probe = ClaudeWireProbe(process: child, sessionId: sessionId)
    Task { await probe.readLoop() }
    do {
      let answer = try await probe.control("initialize", ["hooks": [:]], timeout: .seconds(60))
      if let error = answer.error {
        throw ProbeFailure(description: "initialize refused: \(error)")
      }
      await probe.setInitialize(answer.response ?? .null)
    } catch {
      child.terminate()
      throw error
    }
    return probe
  }

  private func setInitialize(_ value: JSONValue) { initialize = value }

  private func readLoop() async {
    var lines = LineDecoder()
    for await chunk in process.stdout {
      for line in lines.push(chunk) { dispatch(line) }
    }
    exitedWith = await process.waitForExit()
    let failure = ProbeFailure(description: "claude exited (\(String(describing: exitedWith)))")
    for continuation in pending.values { continuation.resume(throwing: failure) }
    pending = [:]
  }

  private func dispatch(_ line: String) {
    rawLines.append(line)
    let frame = ClaudeStream.decodeFrame(line)
    received.append(frame)
    guard case .controlResponse(let response) = frame,
      let waiter = pending.removeValue(forKey: response.requestId)
    else { return }
    // `decodeFrame` drops `error_code`; read it from the raw line's outer `response`.
    let raw = try? JSONCoding.decoder.decode(JSONValue.self, from: Data(line.utf8))
    waiter.resume(
      returning: Answer(
        response: response.response, error: response.error,
        errorCode: raw?["response"]?["error_code"]?.stringValue))
  }

  /// Send a `control_request` and wait for its answer. A refusal is returned in `error` and
  /// `errorCode`; only a timeout, a dead process or a failed write throws.
  func control(
    _ subtype: String, _ body: [String: JSONValue] = [:], timeout: Duration = .seconds(30)
  ) async throws -> Answer {
    guard exitedWith == nil, process.isRunning else {
      throw ProbeFailure(description: "claude is not running")
    }
    counter += 1
    let requestId = "probe-\(counter)"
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
        self.expire(requestId, subtype: subtype)
      }
    }
  }

  private func expire(_ requestId: String, subtype: String) {
    pending.removeValue(forKey: requestId)?.resume(
      throwing: ProbeFailure(description: "no answer to \"\(subtype)\""))
  }

  /// Send `text` as a user message, answer every `can_use_tool` with `answer`, and return at the turn's
  /// `result` frame (a turn Claude Code started itself, with an `origin`, does not end it).
  func turn(
    _ text: String, timeout: Duration = .seconds(240),
    answer: @Sendable (ClaudeStream.ControlRequestFrame) -> ClaudeStream.PermissionDecision
  ) async throws -> TurnRecord {
    var cursor = received.count
    try process.write(try ClaudeStream.userMessage(text: text, uuid: UUID().uuidString.lowercased()))
    var record = TurnRecord()
    let deadline = ContinuousClock.now + timeout
    while true {
      while cursor < received.count {
        let frame = received[cursor]
        cursor += 1
        record.frames.append(frame)
        switch frame {
        case .controlRequest(let request) where request.subtype == "can_use_tool":
          record.asked.append(request)
          try process.write(
            try ClaudeStream.permissionResponse(
              requestId: request.requestId, toolUseId: request.toolUseId ?? "", decision: answer(request)))
        case .controlRequest(let request):
          try process.write(
            try ClaudeStream.controlErrorResponse(
              requestId: request.requestId, message: "the probe answers no \(request.subtype)"))
        case .assistant(let value) where value["parent_tool_use_id"]?.stringValue == nil:
          if let model = value["message"]?["model"]?.stringValue, model != "<synthetic>" {
            record.models.append(model)
          }
          for block in value["message"]?["content"]?.arrayValue ?? []
          where block["type"]?.stringValue == "tool_use" {
            if let name = block["name"]?.stringValue { record.toolNames.append(name) }
          }
        case .result(let result) where result.originKind == nil:
          record.result = result
          return record
        default:
          break
        }
      }
      if let exitedWith {
        throw ProbeFailure(description: "claude exited during the turn (\(exitedWith))")
      }
      if ContinuousClock.now > deadline {
        throw ProbeFailure(description: "the turn did not finish in \(timeout)")
      }
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  /// Everything received so far.
  func frames() -> [ClaudeStream.Frame] { received }

  /// Every raw stdout line received so far.
  func lines() -> [String] { rawLines }

  /// As `ClaudeSession.close`: close stdin, wait 2 s, then terminate. Returns whether it exited by itself.
  func close() async -> Bool {
    let child = process
    child.closeInput()
    let exitedInTime = await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        _ = await child.waitForExit()
        return true
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(2))
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
    if !exitedInTime { child.terminate() }
    return exitedInTime
  }
}
