import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import os

/// One `codex app-server` child: handshake, request/response matching, and a single inbound stream of
/// server requests, notifications, and exit markers. Restarting after an exit bumps `generation`.
public actor CodexAppServer {
  public struct Options: Sendable {
    public var executablePath: String
    public var environment: [String: String]
    public var clientVersion: String
    public var requestTimeout: Duration
    public var privateOutputLimit: Int?
    public var handshakeTimeout: Duration

    public init(
      executablePath: String, environment: [String: String], clientVersion: String,
      requestTimeout: Duration = .seconds(30), handshakeTimeout: Duration = .seconds(20)
    ) {
      self.executablePath = executablePath
      self.environment = environment
      self.clientVersion = clientVersion
      self.requestTimeout = requestTimeout
      self.handshakeTimeout = handshakeTimeout
    }
  }

  public enum Inbound: Sendable {
    case message(RpcMessage, generation: Int)
    case exited(generation: Int, status: ExitStatus, stderrTail: String)
  }

  public let inbound: AsyncStream<Inbound>
  private let inboundContinuation: AsyncStream<Inbound>.Continuation
  private let options: Options
  private var process: StreamingProcess?
  private var nextId = 0
  private var pending: [RpcId: CheckedContinuation<JSONValue, any Error>] = [:]
  public private(set) var generation = 0
  private var starting: Task<Void, any Error>?
  private var closed = false
  private var privateReader: Task<Void, Never>?
  private var validOutput = false
  private let logger = CodexLog.logger("codex.app-server")

  public init(options: Options) {
    self.options = options
    (inbound, inboundContinuation) = AsyncStream<Inbound>.makeStream()
  }

  public var isRunning: Bool { process?.isRunning ?? false }

  /// Start the child and complete the handshake if it is not already running. Concurrent callers wait
  /// for the same start.
  public func ensureStarted() async throws {
    if closed { throw WorkspaceError(.endpointUnavailable, "Codex app server was disposed.") }
    if let process, process.isRunning { return }
    if let starting {
      try await starting.value
      return
    }
    let task = Task { try await self.launch() }
    starting = task
    defer { starting = nil }
    try await task.value
  }

  private func launch() async throws {
    guard !closed else { throw WorkspaceError(.endpointUnavailable, "Codex app server was disposed.") }
    let child = try StreamingProcess.start(
      executable: options.executablePath, arguments: ["app-server"], environment: options.environment,
      privateOutputLimit: options.privateOutputLimit)
    generation += 1
    process = child
    let generation = generation
    logger.info(
      "started pid \(child.processIdentifier, privacy: .public) generation \(generation, privacy: .public)")
    let reader = Task { await self.readLoop(child, generation: generation) }
    if options.privateOutputLimit != nil { privateReader = reader }
    do {
      _ = try await request(
        "initialize", CodexProtocol.initializeParams(version: options.clientVersion),
        timeout: options.handshakeTimeout)
      try notify("initialized", [:])
    } catch {
      child.terminate()
      throw WorkspaceError(
        .incompatibleVersion, "Codex app-server handshake failed: \(WorkspaceError.from(error).message)",
        details: ["stderr": .string(child.recentStderr())])
    }
  }

  private func readLoop(_ child: StreamingProcess, generation: Int) async {
    if options.privateOutputLimit != nil {
      await readPrivateReplies(child, generation: generation)
      return
    }
    var decoder = RpcDecoder()
    for await chunk in child.stdout {
      for message in decoder.push(chunk) { dispatch(message, generation: generation) }
    }
    let status = await child.waitForExit()
    handleExit(generation: generation, status: status, stderr: child.recentStderr())
  }

  // No raw errors, notifications, stderr or malformed lines retained by preview readers.
  private func readPrivateReplies(_ child: StreamingProcess, generation: Int) async {
    var valid = true
    var line = Data()
    outer: for await chunk in child.stdout {
      for byte in chunk {
        if byte != 10 { line.append(byte); continue }
        guard !line.isEmpty, String(validating: line, as: UTF8.self) != nil,
          let value = try? JSONCoding.decoder.decode(JSONValue.self, from: line),
          let message = JSONRPC.classify(value)
        else { valid = false; break outer }
        line.removeAll(keepingCapacity: true)
        switch message {
        case .response(let id, _):
          guard pending[id] != nil else { valid = false; break outer }
          dispatch(message, generation: generation)
        case .notification: continue
        case .request, .error: valid = false; break outer
        }
      }
    }
    validOutput = valid && line.isEmpty && !child.exceededOutputLimit && !Task.isCancelled
    if child.isRunning { child.kill() }
    handleExit(generation: generation, status: await child.waitForExit(), stderr: "")
  }

  private func dispatch(_ message: RpcMessage, generation: Int) {
    switch message {
    case .response(let id, let result):
      pending.removeValue(forKey: id)?.resume(returning: result)
    case .error(let id, let error):
      pending.removeValue(forKey: id)?.resume(
        throwing: WorkspaceError(
          .internalError, error.message,
          details: ["rpcCode": .number(Double(error.code)), "data": error.data ?? .null]))
    case .request, .notification:
      inboundContinuation.yield(.message(message, generation: generation))
    }
  }

  private func handleExit(generation: Int, status: ExitStatus, stderr: String) {
    logger.info(
      "exited generation \(generation, privacy: .public): \(String(describing: status), privacy: .public)")
    if self.generation == generation { process = nil }
    let failure = WorkspaceError(
      .endpointUnavailable, "codex app-server exited (\(status)).", details: ["reason": "exited"])
    for continuation in pending.values { continuation.resume(throwing: failure) }
    pending = [:]
    inboundContinuation.yield(.exited(generation: generation, status: status, stderrTail: stderr))
    if closed { inboundContinuation.finish() }
  }

  /// Send a request and await its result. A JSON-RPC error becomes `internal` with `rpcCode` in the
  /// details; a timeout becomes `endpoint_unavailable` with `reason: "timeout"`.
  public func request(
    _ method: String, _ params: JSONValue, timeout: Duration? = nil
  ) async throws -> JSONValue {
    guard let process, process.isRunning else {
      throw WorkspaceError(.endpointUnavailable, "codex app-server is not running.")
    }
    nextId += 1
    let id = RpcId.number(nextId)
    let line = try JSONRPC.encodeRequest(id: id, method: method, params: params)
    let timeout = timeout ?? options.requestTimeout
    return try await withCheckedThrowingContinuation { continuation in
      pending[id] = continuation
      do {
        try process.write(line)
      } catch {
        pending[id] = nil
        continuation.resume(throwing: error)
        return
      }
      Task {
        try? await Task.sleep(for: timeout)
        self.expire(id, method: method, after: timeout)
      }
    }
  }

  private func expire(_ id: RpcId, method: String, after timeout: Duration) {
    pending.removeValue(forKey: id)?.resume(
      throwing: WorkspaceError(
        .endpointUnavailable, "Codex did not answer \"\(method)\" within \(timeout).",
        details: ["reason": "timeout", "method": .string(method)]))
  }

  public func notify(_ method: String, _ params: JSONValue) throws {
    guard let process else { throw WorkspaceError(.endpointUnavailable, "codex app-server is not running.") }
    try process.write(try JSONRPC.encodeNotification(method: method, params: params))
  }

  /// Answer a server-initiated request by its exact id.
  public func respond(id: RpcId, result: JSONValue) throws {
    guard let process else { throw WorkspaceError(.endpointUnavailable, "codex app-server is not running.") }
    try process.write(try JSONRPC.encodeResponse(id: id, result: result))
  }

  public func respondError(id: RpcId, code: Int, message: String) throws {
    guard let process else { throw WorkspaceError(.endpointUnavailable, "codex app-server is not running.") }
    try process.write(
      try JSONRPC.encodeError(id: id, error: RpcError(code: code, message: message, data: nil)))
  }

  /// The last reply alone cannot prove that the bounded stream was complete.
  /// An inherited open descriptor must not hold the reader past shutdown.
  func validatePrivateOutput() async throws {
    guard let reader = privateReader else { throw WorkspaceError(.protocolInvalid, "No preview stream.") }
    let timeout = Task {
      try await Task.sleep(for: .milliseconds(150)); reader.cancel()
    }
    await reader.value
    timeout.cancel()
    guard validOutput && !reader.isCancelled else {
      throw WorkspaceError(.endpointUnavailable, "Preview was incomplete.")
    }
  }

  /// Close stdin, give the child `grace` to exit, then terminate it. Never a remote cancel: Codex
  /// keeps its own thread history. True when the child left by itself (or none was running); false
  /// when it had to be terminated. A cancelled caller stops waiting at once and terminates the child.
  @discardableResult
  public func close(grace: Duration = .seconds(2)) async -> Bool {
    closed = true
    guard let process else {
      inboundContinuation.finish()
      return true
    }
    process.closeInput()
    // Polled, not raced in a task group: a group waits for every child, and `waitForExit` ignores
    // cancellation, so a child that outstayed the grace would hold `close` until it exited.
    let deadline = ContinuousClock.now + grace
    while process.isRunning, ContinuousClock.now < deadline {
      // A cancelled sleep returns at once: stop waiting rather than spin until the deadline.
      do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    guard process.isRunning else { return true }
    process.terminate()
    // A discovery reader may ignore termination. Reap it before releasing the scan.
    let escalation = Task {
      try await Task.sleep(for: .milliseconds(500))
      if process.isRunning { process.kill() }
    }
    _ = await process.waitForExit()
    escalation.cancel()
    return false
  }
}

enum CodexLog {
  static func logger(_ category: String) -> os.Logger {
    os.Logger(subsystem: "com.cacheplane.b4app", category: category)
  }
}
