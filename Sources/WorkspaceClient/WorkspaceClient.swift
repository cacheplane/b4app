import Foundation
import Synchronization
import WorkspaceProtocol

public enum DesyncReason: Sendable, Equatable {
  case gap, epochChanged
}

/// How often a client's event stream broke its order.
public struct ClientFaults: Sendable, Equatable {
  /// Holes in the event sequence, each counted once: the cursor moves on past it.
  public var gaps: Int
  /// The events those holes skipped: the event's sequence minus the cursor's, minus 1.
  public var eventsMissed: Int
  /// The first event of another epoch at each cursor position.
  public var epochChanges: Int

  public init(gaps: Int = 0, eventsMissed: Int = 0, epochChanges: Int = 0) {
    self.gaps = gaps
    self.eventsMissed = eventsMissed
    self.epochChanges = epochChanges
  }
}

public struct RequestOptions: Sendable {
  public var operationId: String?
  public var timeout: Duration
  /// What `timeout` is measured on; a test gives its own.
  public var clock: any Clock<Duration> = ContinuousClock()
  public init(operationId: String? = nil, timeout: Duration = .seconds(15)) {
    self.operationId = operationId
    self.timeout = timeout
  }
}

/// Typed client over any `WorkspaceTransport`. One actor owns the pending request table, the event
/// cursor, and fan-out streams for events and desync signals.
public actor WorkspaceClient {
  private let transport: any WorkspaceTransport
  private let lifecycleObserver: ClientLifecycleObserver?
  private var pending: [String: CheckedContinuation<ResponseEnvelope, any Error>] = [:]
  private var cursor = EventCursor()
  private nonisolated let faultCounts = Mutex(ClientFaults())
  /// Where the cursor stood when the last gap, and the last epoch change, was counted.
  private var countedGapAt: EventCursor?
  private var countedEpochChangeAt: EventCursor?
  private var counter = 0
  private var helloContinuations: [CheckedContinuation<HelloEnvelope, any Error>] = []
  private var hello: HelloEnvelope?
  private var closed = false
  private var closeError: WorkspaceError?
  private var eventContinuations: [UUID: AsyncStream<EventEnvelope>.Continuation] = [:]
  private var desyncContinuations: [UUID: AsyncStream<DesyncReason>.Continuation] = [:]
  private var readerTask: Task<Void, Never>?
  private var closeTask: Task<Void, Never>?
  private var sendTasks: [String: Task<Void, Never>] = [:]

  /// Preparation is optional. A miss or error falls through to a normal open.
  public func prepareThread(id: String) async -> PreparedThread? {
    guard !closed, !Task.isCancelled, let local = transport as? any LocalThreadTransport else {
      return nil
    }
    return try? await local.prepareThread(id: id)
  }

  /// Local mirrors can answer without serializing a transcript. Keep the
  /// existing wire contract for other transports.
  public func peekThread(id: String, scope: ThreadPeek) async throws -> ThreadRead.Result {
    try Task.checkCancellation()
    guard !closed else { throw closeError ?? WorkspaceError(.endpointUnavailable, "Connection closed.") }
    if let local = transport as? any LocalThreadTransport {
      return try await local.peekThread(id: id, scope: scope)
    }
    return try await request(
      ThreadRead.self, .init(threadId: id, peek: true), options: RequestOptions(timeout: .seconds(60)))
  }

  public init(transport: any WorkspaceTransport) {
    self.transport = transport
    lifecycleObserver = nil
    Task { await self.startReading() }
  }

  init(transport: any WorkspaceTransport, lifecycleObserver: ClientLifecycleObserver?) {
    self.transport = transport
    self.lifecycleObserver = lifecycleObserver
    Task { await self.startReading() }
  }

  private func startReading() {
    guard !closed, readerTask == nil else { return }
    readerTask = Task { [transport] in
      for await line in transport.incoming {
        self.handle(line: line)
      }
      self.handleClosed(error: nil)
    }
  }

  /// Resolves once the coordinator's hello has been received.
  public func ready() async throws -> HelloEnvelope {
    if let closeError { throw closeError }
    if let hello { return hello }
    return try await withCheckedThrowingContinuation { continuation in
      helloContinuations.append(continuation)
    }
  }

  public var currentCursor: EventCursor { cursor }

  /// What has gone wrong with the event order, over this client's whole life. Read without suspending,
  /// and already counted when `desync()` gives its signal.
  public nonisolated var faults: ClientFaults { faultCounts.withLock { $0 } }

  /// Positions the cursor after a snapshot. A snapshot of the current epoch older than the events
  /// already delivered leaves it where it is: its caller may have awaited other reads after it while
  /// those events arrived (and were delivered), and moving back would read the next one as a gap.
  public func resetCursor(epoch: String, sequence: Int) {
    if cursor.epoch == epoch, cursor.sequence > sequence { return }
    cursor.reset(epoch: epoch, sequence: sequence)
  }

  /// Send a typed command and decode its result. Coordinator errors surface as `WorkspaceError`.
  public func request<C: WorkspaceCommand>(
    _ command: C.Type, _ params: C.Params, options: RequestOptions = RequestOptions()
  ) async throws -> C.Result {
    if let closeError { throw closeError }
    if C.method == .threadPreview, hello?.sessionPreviewVersion != 1 {
      throw WorkspaceError(.unsupportedCapability, "Local previews are unavailable.")
    }
    // Wait for ready() before issuing a reviewed import. Legacy coordinators silently
    // discard unknown Codable fields, so reject them locally, including manual retries.
    if let selection = params as? ThreadImport.Params,
      selection.expectedAccountId != nil || selection.expectedProfileRevision != nil
        || selection.expectedNativeScope != nil,
      hello?.guardedSessionImportVersion != 1
    {
      throw WorkspaceError(
        .incompatibleVersion, "Connect to an updated coordinator before importing a reviewed session.")
    }
    counter += 1
    let requestId = "\(ProcessInfo.processInfo.processIdentifier)-\(counter)-\(UUID().uuidString.prefix(8))"
    let envelope = CommandEnvelope(
      requestId: requestId, method: C.method.rawValue, params: try JSONValue(encoding: params),
      operationId: options.operationId)
    let line = try NDJSON.encodeLine(envelope)
    let response: ResponseEnvelope = try await withCheckedThrowingContinuation { continuation in
      pending[requestId] = continuation
      sendTasks[requestId] = Task {
        defer { sendTasks[requestId] = nil }
        // This actor turn is the last admission check before calling a foreign transport.
        guard !closed, !Task.isCancelled else { return }
        do {
          try await transport.send(line)
        } catch {
          self.fail(requestId: requestId, with: WorkspaceError.from(error))
        }
      }
      Task {
        try? await options.clock.sleep(for: options.timeout)
        self.fail(
          requestId: requestId,
          with: WorkspaceError(
            .endpointUnavailable, "Request \"\(C.method.rawValue)\" timed out after \(options.timeout)."))
      }
    }
    if response.ok {
      // A success envelope is evidence of a possible commit, even when its body
      // cannot be decoded. Preserve the reviewed operation for ownership recovery.
      func invalidImportResponse() -> WorkspaceError {
        WorkspaceError(.submissionUnknown, "Check the session’s import status before trying again.")
      }
      guard let result = response.result else {
        if C.method == .threadImport { throw invalidImportResponse() }
        throw WorkspaceError(.protocolInvalid, "Response for \"\(C.method.rawValue)\" carried no result.")
      }
      do {
        return try result.decode(C.Result.self)
      } catch {
        if C.method == .threadImport { throw invalidImportResponse() }
        if C.method == .threadPreview { throw WorkspaceError(.protocolInvalid, "Invalid local preview.") }
        throw WorkspaceError(
          .protocolInvalid, "Invalid result for \"\(C.method.rawValue)\".",
          details: ["reason": .string(String(describing: error))])
      }
    }
    throw response.error ?? WorkspaceError(.internalError, "Coordinator returned an error without details.")
  }

  /// Ordered events after the cursor. Duplicates are dropped. A gap is signalled on `desync()` and the
  /// event that revealed it is delivered, so the events go on. Events of another epoch are only signalled.
  public func events() -> AsyncStream<EventEnvelope> {
    let id = UUID()
    return AsyncStream { continuation in
      eventContinuations[id] = continuation
      continuation.onTermination = { _ in Task { await self.removeEventContinuation(id) } }
    }
  }

  /// Fired when events were missed; fetch a fresh `events.snapshot`. After a gap the cursor has already
  /// moved on; after an epoch change the caller resets it. Signals nobody has taken become one, the newest.
  public func desync() -> AsyncStream<DesyncReason> {
    let id = UUID()
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      desyncContinuations[id] = continuation
      continuation.onTermination = { _ in Task { await self.removeDesyncContinuation(id) } }
    }
  }

  public func close() async {
    if let closeTask {
      await lifecycleObserver?(.existingCompletion)
      await closeTask.value
      return
    }
    handleClosed(error: nil)
    readerTask?.cancel()
    let reader = readerTask
    let task = Task { [transport, lifecycleObserver] in
      await lifecycleObserver?(.cleanupStarted)
      await transport.close()
      await reader?.value
      await lifecycleObserver?(.cleanupFinished)
    }
    closeTask = task
    await task.value
  }

  // MARK: - Internals

  private func removeEventContinuation(_ id: UUID) { eventContinuations[id] = nil }
  private func removeDesyncContinuation(_ id: UUID) { desyncContinuations[id] = nil }

  private func fail(requestId: String, with error: WorkspaceError) {
    if let continuation = pending.removeValue(forKey: requestId) {
      continuation.resume(throwing: error)
    }
  }

  private func handle(line: Data) {
    guard !closed, let message = ServerEnvelope.decode(line) else { return }
    switch message {
    case .hello(let hello):
      self.hello = hello
      cursor.reset(epoch: hello.epoch, sequence: hello.sequence)
      let waiting = helloContinuations
      helloContinuations = []
      for continuation in waiting { continuation.resume(returning: hello) }
    case .response(let response):
      if let continuation = pending.removeValue(forKey: response.requestId) {
        continuation.resume(returning: response)
      }
    case .event(let event):
      switch cursor.advance(epoch: event.epoch, sequence: event.sequence) {
      case .ok:
        for continuation in eventContinuations.values { continuation.yield(event) }
      case .duplicate:
        break
      case .gap:
        countGap(before: event.sequence)
        for continuation in desyncContinuations.values { continuation.yield(.gap) }
        // Go on from this event, or every later one would be a gap too.
        cursor.reset(epoch: event.epoch, sequence: event.sequence)
        for continuation in eventContinuations.values { continuation.yield(event) }
      case .epochChanged:
        countEpochChange()
        for continuation in desyncContinuations.values { continuation.yield(.epochChanged) }
      }
    }
  }

  private func countGap(before sequence: Int) {
    guard countedGapAt != cursor else { return }
    countedGapAt = cursor
    let missed = sequence - cursor.sequence - 1
    faultCounts.withLock {
      $0.gaps += 1
      $0.eventsMissed += missed
    }
  }

  private func countEpochChange() {
    guard countedEpochChangeAt != cursor else { return }
    countedEpochChangeAt = cursor
    faultCounts.withLock { $0.epochChanges += 1 }
  }

  private func handleClosed(error: Error?) {
    guard !closed else { return }
    closed = true
    let failure = WorkspaceError(
      .endpointUnavailable,
      error.map { String(describing: $0) } ?? transport.unavailableReason ?? "Coordinator connection closed.")
    closeError = failure
    // Retain raw sends until they finish, but do not join arbitrary custom transports.
    for task in sendTasks.values { task.cancel() }
    for continuation in pending.values { continuation.resume(throwing: failure) }
    pending = [:]
    for continuation in helloContinuations { continuation.resume(throwing: failure) }
    helloContinuations = []
    for continuation in eventContinuations.values { continuation.finish() }
    for continuation in desyncContinuations.values { continuation.finish() }
    eventContinuations = [:]
    desyncContinuations = [:]
  }
}

// Module-internal witnesses; production initialization supplies nil.
enum ClientLifecycleEvent: String, Sendable {
  case existingCompletion, cleanupStarted, cleanupFinished
}
typealias ClientLifecycleObserver = @Sendable (ClientLifecycleEvent) async -> Void
