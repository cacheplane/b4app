import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceClient

/// In-memory transport: records sent lines and lets the test inject server frames.
final class FakeTransport: WorkspaceTransport, @unchecked Sendable {
  let incoming: AsyncStream<Data>
  private let continuation: AsyncStream<Data>.Continuation
  private let lock = NSLock()
  private var sentLines: [Data] = []

  init() {
    let (stream, continuation) = AsyncStream<Data>.makeStream()
    incoming = stream
    self.continuation = continuation
  }

  private var sentWaiters: [(count: Int, continuation: CheckedContinuation<[Data], Never>)] = []

  var sent: [Data] {
    lock.withLock { sentLines }
  }

  /// The lines sent so far, as soon as there are at least `count`. The timeout only ends a test that
  /// would otherwise hang; it then returns what was sent.
  func sent(atLeast count: Int, timeout: Duration = .seconds(60)) async -> [Data] {
    let alarm = Task { [weak self] in
      guard (try? await Task.sleep(for: timeout)) != nil else { return }
      self?.resumeWaiters(all: true)
    }
    defer { alarm.cancel() }
    return await withCheckedContinuation { continuation in
      let ready: [Data]? = lock.withLock {
        if sentLines.count >= count { return sentLines }
        sentWaiters.append((count, continuation))
        return nil
      }
      if let ready { continuation.resume(returning: ready) }
    }
  }

  func send(_ line: Data) async throws {
    lock.withLock { sentLines.append(line) }
    resumeWaiters(all: false)
  }

  private func resumeWaiters(all: Bool) {
    let (lines, due): ([Data], [CheckedContinuation<[Data], Never>]) = lock.withLock {
      let due = sentWaiters.filter { all || sentLines.count >= $0.count }.map(\.continuation)
      sentWaiters.removeAll { all || sentLines.count >= $0.count }
      return (sentLines, due)
    }
    for waiter in due { waiter.resume(returning: lines) }
  }

  func receive(_ envelope: ServerEnvelope) throws {
    continuation.yield(try envelope.encoded())
  }

  func close() async { continuation.finish() }
}

/// What a test's readers saw, in order (-1 for a desync).
private actor Delivered {
  private var seen: [Int] = []
  func add(_ value: Int) { seen.append(value) }
  /// What was seen once there are `count` entries, or after two seconds.
  func wait(count: Int) async -> [Int] {
    for _ in 0..<200 where seen.count < count { try? await Task.sleep(for: .milliseconds(10)) }
    return seen
  }
}

private let hello = HelloEnvelope(
  epoch: "e1", sequence: 0, coordinator: CoordinatorIdentity(version: "0.0.0", pid: 1))

@Suite struct EventCursorTests {
  @Test func acceptsFirstEventAtAnyPosition() {
    var cursor = EventCursor()
    #expect(cursor.advance(epoch: "e1", sequence: 5) == .ok)
    #expect(cursor.sequence == 5)
  }

  @Test func reportsDuplicatesGapsAndEpochChangesWithoutMoving() {
    var cursor = EventCursor()
    cursor.reset(epoch: "e1", sequence: 10)
    #expect(cursor.advance(epoch: "e1", sequence: 10) == .duplicate)
    #expect(cursor.advance(epoch: "e1", sequence: 12) == .gap)
    #expect(cursor.advance(epoch: "e2", sequence: 11) == .epochChanged)
    #expect(cursor.sequence == 10)
    #expect(cursor.advance(epoch: "e1", sequence: 11) == .ok)
  }
}

@Suite struct WorkspaceClientTests {
  @Test(arguments: [nil, 2] as [Int?])
  func reviewedImportRequiresThisSocketsCapability(_ version: Int?) async throws {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    var peer = hello
    peer.sessionPreviewVersion = version
    peer.guardedSessionImportVersion = version
    try transport.receive(.hello(peer))
    _ = try await client.ready()
    let error = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        ThreadImport.self,
        .init(
          connectionId: "c", nativeSessionId: "s",
          workingDirectory: "/tmp", expectedAccountId: "a", expectedProfileRevision: 1,
          expectedNativeScope: "n"),
        options: .init(operationId: "op", timeout: .milliseconds(100)))
    }
    #expect(error?.code == .incompatibleVersion)
    let rejected = await #expect(throws: WorkspaceError.self) {
      try await client.request(
        ThreadPreview.self,
        .init(
          connectionId: "c", nativeSessionId: "s", workingDirectory: "/tmp", expectedAccountId: "a",
          expectedProfileRevision: 1, expectedNativeScope: "n"))
    }
    #expect(rejected?.code == .unsupportedCapability)
    #expect(transport.sent.isEmpty)
    await client.close()
  }

  private func waitForSent(_ transport: FakeTransport, count: Int) async throws -> [Data] {
    await transport.sent(atLeast: count)
  }

  @Test func sendsCommandEnvelopeAndDecodesTypedResult() async throws {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    try transport.receive(.hello(hello))
    _ = try await client.ready()
    async let pending = client.request(SystemPing.self, EmptyParams())
    let sent = try await waitForSent(transport, count: 1)
    let envelope = try JSONCoding.decoder.decode(CommandEnvelope.self, from: sent[0])
    #expect(envelope.method == "system.ping")
    let result = SystemPing.Result(epoch: "e1", sequence: 0, coordinator: hello.coordinator, startedAt: "x")
    try transport.receive(.response(.success(envelope.requestId, result: try JSONValue(encoding: result))))
    let pong = try await pending
    #expect(pong.pong == true)
    #expect(pong.epoch == "e1")
  }

  @Test func legacyCoordinatorRejectsDiscoveryWithoutStartingAnImport() async throws {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    try transport.receive(.hello(hello))
    _ = try await client.ready()
    let pending = Task { try await client.request(ThreadDiscover.self, .init(connectionId: "c")) }
    let sent = try await waitForSent(transport, count: 1)
    let request = try JSONCoding.decoder.decode(CommandEnvelope.self, from: sent[0])
    #expect(request.method == "thread.discover")
    try transport.receive(
      .response(.failure(request.requestId, error: WorkspaceError(.methodUnknown, "unknown"))))
    let error = await #expect(throws: WorkspaceError.self) { try await pending.value }
    #expect(error?.code == .methodUnknown)
    #expect(transport.sent.count == 1)
    await client.close()
  }

  @Test func surfacesCoordinatorErrorCodes() async throws {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    let pending = Task { try await client.request(ThreadList.self, ThreadList.Params()) }
    let sent = try await waitForSent(transport, count: 1)
    let envelope = try JSONCoding.decoder.decode(CommandEnvelope.self, from: sent[0])
    try transport.receive(
      .response(.failure(envelope.requestId, error: WorkspaceError(.notImplemented, "later"))))
    do {
      _ = try await pending.value
      Issue.record("expected failure")
    } catch let error as WorkspaceError {
      #expect(error.code == .notImplemented)
    }
  }

  @Test func deliversOrderedEventsAndSignalsDesyncOnGap() async throws {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    try transport.receive(.hello(hello))
    _ = try await client.ready()
    let events = await client.events()
    let desync = await client.desync()
    let event = AdapterEvent.connectionChanged(
      connectionId: "c", status: .ready, authStatus: .unknown, transport: .connected)
    try transport.receive(.event(EventEnvelope(epoch: "e1", sequence: 1, event: event)))
    try transport.receive(.event(EventEnvelope(epoch: "e1", sequence: 3, event: event)))
    var iterator = events.makeAsyncIterator()
    let first = await iterator.next()
    #expect(first?.sequence == 1)
    var desyncIterator = desync.makeAsyncIterator()
    let reason = await desyncIterator.next()
    #expect(reason == .gap)
  }

  /// Sends `sequences`, ends the transport, and gives what each stream held.
  private func streams(
    sending sequences: [Int]
  ) async throws -> (events: [Int], desyncs: [DesyncReason]) {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    try transport.receive(.hello(hello))
    _ = try await client.ready()
    let events = await client.events()
    let desync = await client.desync()
    let event = AdapterEvent.connectionChanged(
      connectionId: "c", status: .ready, authStatus: .unknown, transport: .connected)
    for sequence in sequences {
      try transport.receive(.event(EventEnvelope(epoch: "e1", sequence: sequence, event: event)))
    }
    // Not `client.close()`, which can end the streams before the lines are read.
    await transport.close()
    var seen: [Int] = []
    for await envelope in events { seen.append(envelope.sequence) }
    var reasons: [DesyncReason] = []
    for await reason in desync { reasons.append(reason) }
    return (seen, reasons)
  }

  @Test func eventsAfterAGapAreDelivered() async throws {
    let got = try await streams(sending: [1, 3, 4, 5])
    #expect(got.events == [1, 3, 4, 5])
    #expect(got.desyncs == [.gap])
  }

  @Test func signalsNobodyHasTakenBecomeOne() async throws {
    let got = try await streams(sending: [1, 3, 5, 7])
    #expect(got.events == [1, 3, 5, 7])
    #expect(got.desyncs == [.gap])
  }

  private func event(_ sequence: Int, epoch: String = "e1") -> ServerEnvelope {
    .event(
      EventEnvelope(
        epoch: epoch, sequence: sequence,
        event: .connectionChanged(
          connectionId: "c", status: .ready, authStatus: .unknown, transport: .connected)))
  }

  /// One hole is one gap, whether or not the client goes on past it.
  @Test func aHoleIsCountedOnce() async throws {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    try transport.receive(.hello(hello))
    _ = try await client.ready()
    let events = await client.events()
    for sequence in [1, 3, 4] { try transport.receive(event(sequence)) }
    await transport.close()
    for await _ in events {}  // ends once every line has been handled
    #expect(client.faults == ClientFaults(gaps: 1, eventsMissed: 1))
  }

  @Test func aHoleAfterTheCursorMovedIsAnotherGap() async throws {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    try transport.receive(.hello(hello))
    _ = try await client.ready()
    let events = await client.events()
    var desync = await client.desync().makeAsyncIterator()
    for sequence in [1, 3] { try transport.receive(event(sequence)) }
    #expect(await desync.next() == .gap)
    #expect(client.faults == ClientFaults(gaps: 1, eventsMissed: 1))  // counted before its signal
    await client.resetCursor(epoch: "e1", sequence: 3)
    for sequence in [4, 7] { try transport.receive(event(sequence)) }
    await transport.close()
    for await _ in events {}
    #expect(client.faults == ClientFaults(gaps: 2, eventsMissed: 3))
  }

  @Test func anEpochChangeIsCountedOnceAndIsNoGap() async throws {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    try transport.receive(.hello(hello))
    _ = try await client.ready()
    let events = await client.events()
    for sequence in [1, 2] { try transport.receive(event(sequence, epoch: "e2")) }
    await transport.close()
    for await _ in events {}
    #expect(client.faults == ClientFaults(epochChanges: 1))
  }

  /// A snapshot answered before events its caller has not got round to yet (it was still awaiting other
  /// reads) must not move the cursor back: the next event would read as a gap. It would still be
  /// delivered, but the false gap would cost a repair nobody needs.
  @Test func aSnapshotOlderThanDeliveredEventsKeepsTheCursor() async throws {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    try transport.receive(.hello(hello))
    _ = try await client.ready()
    let delivered = Delivered()
    let events = await client.events()
    let desync = await client.desync()
    let readers = [
      Task { for await envelope in events { await delivered.add(envelope.sequence) } },
      Task { for await _ in desync { await delivered.add(-1) } },
    ]
    defer { for reader in readers { reader.cancel() } }
    let event = AdapterEvent.connectionChanged(
      connectionId: "c", status: .ready, authStatus: .unknown, transport: .connected)
    func deliver(_ epoch: String, _ sequence: Int) throws {
      try transport.receive(.event(EventEnvelope(epoch: epoch, sequence: sequence, event: event)))
    }
    try deliver("e1", 1)
    try deliver("e1", 2)
    #expect(await delivered.wait(count: 2) == [1, 2])
    await client.resetCursor(epoch: "e1", sequence: 0)
    try deliver("e1", 3)
    #expect(await delivered.wait(count: 3) == [1, 2, 3])
    // A later snapshot, or another epoch's, still moves it.
    await client.resetCursor(epoch: "e1", sequence: 10)
    try deliver("e1", 11)
    #expect(await delivered.wait(count: 4) == [1, 2, 3, 11])
    await client.resetCursor(epoch: "e2", sequence: 4)
    try deliver("e2", 5)
    #expect(await delivered.wait(count: 5) == [1, 2, 3, 11, 5])
  }

  @Test func failsPendingRequestsWhenTransportCloses() async throws {
    let transport = FakeTransport()
    let client = WorkspaceClient(transport: transport)
    async let pending = client.request(SystemPing.self, EmptyParams())
    _ = try await waitForSent(transport, count: 1)
    await transport.close()
    do {
      _ = try await pending
      Issue.record("expected failure")
    } catch let error as WorkspaceError {
      #expect(error.code == .endpointUnavailable)
    }
  }

  @Test func unavailableTransportRejectsImmediately() async {
    let client = WorkspaceClient(transport: UnavailableTransport(reason: "No relay yet."))
    do {
      _ = try await client.request(
        SystemPing.self, EmptyParams(), options: RequestOptions(timeout: .seconds(2)))
      Issue.record("expected failure")
    } catch let error as WorkspaceError {
      #expect(error.code == .endpointUnavailable)
    } catch {
      Issue.record("unexpected error \(error)")
    }
  }
}
