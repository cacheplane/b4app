import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

/// Hands out one transport per connect, in order; a `nil` entry fails that connect.
nonisolated final class TransportQueue: @unchecked Sendable {
  private let lock = NSLock()
  private var queue: [ScriptedTransport?]
  private(set) var connects = 0

  init(_ queue: [ScriptedTransport?]) { self.queue = queue }

  var count: Int { lock.withLock { connects } }

  func next() throws -> any WorkspaceTransport {
    let transport = lock.withLock { () -> ScriptedTransport?? in
      connects += 1
      return queue.isEmpty ? .some(nil) : queue.removeFirst()
    }
    ConditionNudge.post()
    guard let transport = transport ?? nil else {
      throw WorkspaceError(.endpointUnavailable, "no coordinator")
    }
    return transport
  }
}

private func thread(_ id: String) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: "c1", nativeThreadId: "n-\(id)", nativeScope: "owner@example.com", title: id,
    context: "/tmp")
}

/// The coordinator restarts (an update, `coordinator restart`, a crash) and its socket closes. The
/// Mac connects again by itself, so a thread made meanwhile, from the CLI or elsewhere, is listed.
@Suite(.serialized) @MainActor struct LinkReconnectTests {
  @Test func aClosedLinkConnectsAgainByItself() async throws {
    let first = ScriptedTransport()
    first.set(threads: [thread("before")])
    let second = ScriptedTransport()
    second.set(threads: [thread("before"), thread("made-meanwhile")])
    let transports = TransportQueue([first, second])
    let clock = TestClock()
    let model = WorkspaceModel(transportProvider: { try transports.next() })
    model.clock = clock
    model.connect()
    try #require(await model.settledLink() == .ready)

    await first.close()
    try await waitUntil("the next attempt waits") { model.link == .unavailable && clock.sleepingCount > 0 }
    clock.advance(by: WorkspaceModel.reconnectDelays[0])
    try await waitUntil("connected again") { model.link == .ready && transports.count == 2 }
    #expect(model.threads.map(\.id).sorted() == ["before", "made-meanwhile"])
    await model.disconnect()
  }

  @Test func aFailedAttemptTriesAgainLater() async throws {
    let first = ScriptedTransport()
    let second = ScriptedTransport()
    second.set(threads: [thread("made-meanwhile")])
    let transports = TransportQueue([first, nil, second])
    let clock = TestClock()
    let model = WorkspaceModel(transportProvider: { try transports.next() })
    model.clock = clock
    model.connect()
    try #require(await model.settledLink() == .ready)

    await first.close()
    try await waitUntil("the first attempt waits") { clock.sleepingCount > 0 }
    clock.advance(by: WorkspaceModel.reconnectDelays[0])
    try await waitUntil("the second attempt waits") { transports.count == 2 && clock.sleepingCount > 0 }
    #expect(model.link == .unavailable)
    clock.advance(by: WorkspaceModel.reconnectDelays[1])
    try await waitUntil("connected again") { model.link == .ready && transports.count == 3 }
    #expect(model.threads.map(\.id) == ["made-meanwhile"])
    await model.disconnect()
  }

  @Test func disconnectingStopsTheAttempts() async throws {
    let first = ScriptedTransport()
    let transports = TransportQueue([first])
    let clock = TestClock()
    let model = WorkspaceModel(transportProvider: { try transports.next() })
    model.clock = clock
    model.connect()
    try #require(await model.settledLink() == .ready)

    await first.close()
    try await waitUntil("the next attempt waits") { clock.sleepingCount > 0 }
    await model.disconnect()
    try await waitUntil("the wait is cancelled") { clock.sleepingCount == 0 }
    clock.advance(by: .seconds(60))
    #expect(transports.count == 1)
    #expect(model.link == .unavailable)
  }

  /// A reconcile can outlive its connection: its answer says nothing of the new one.
  @Test func aReconcileOfAReplacedConnectionIsDropped() async throws {
    let first = ScriptedTransport()
    let second = ScriptedTransport()
    for transport in [first, second] { transport.set(threads: [thread("t")]) }
    let transports = TransportQueue([first, second])
    let model = WorkspaceModel(transportProvider: { try transports.next() })
    model.connect()
    try #require(await model.settledLink() == .ready)
    first.script(.threadReconcile, [.hold])
    let reconcile = Task { await model.reconcileThread(id: "t") }
    try await waitUntil("the reconcile is out") { first.heldCount(.threadReconcile) == 1 }
    // Unlike `reconnect()`, this leaves the old client open, so its answer still comes.
    model.connect()
    try #require(await model.settledLink() == .ready)
    var old = thread("t")
    old.title = "from the old connection"
    let read = ThreadRead.Result(thread: old, turns: [], items: [], requests: [])
    #expect(first.release(.threadReconcile, with: .result(try JSONValue(encoding: read))))
    await reconcile.value
    #expect(model.threads.first?.title == "t")
    await first.close()
    await model.disconnect()
  }

  private func item(_ text: String, id: String = "i1", at sequence: Int = 1) -> DisplayItem {
    DisplayItem(
      id: id, threadId: "t", turnId: nil, nativeItemId: "n-\(id)", role: .assistant, type: "agentMessage",
      payload: ["text": .string(text)], sequence: sequence, provenance: .live,
      createdAt: "2026-10-31T10:00:00Z")
  }

  private func started(_ item: DisplayItem) throws -> AdapterEvent {
    AdapterEvent(
      kind: .messageStarted, connectionId: "c1", threadId: "t", nativeIds: ["itemId": "n-i1"],
      payload: ["displayItem": try JSONValue(encoding: item)])
  }

  /// Five events of the stream, so that its numbers are above those the next one begins with.
  private func hearFive(_ model: WorkspaceModel, from transport: ScriptedTransport) async throws {
    for n in 1...5 {
      var row = thread("t")
      row.title = "event \(n)"
      transport.emit(try .threadUpdated(row))
    }
    // On the title, which is observed; `appliedSequence` is not.
    try await waitUntil("five events") { model.threads.first?.title == "event 5" }
    try #require(model.appliedSequence == 5)
  }

  /// Both transports use one epoch name, so only the new connection says that the numbers begin again.
  @Test(arguments: [false, true])
  func aReconnectStartsTheNumbersAgain(pages: Bool) async throws {
    let history: ThreadHistoryState = pages ? .onMac : .local
    let old = item("before")
    let first = ScriptedTransport()
    let second = ScriptedTransport()
    for transport in [first, second] {
      transport.set(threads: [thread("t")])
      transport.setRead(
        ThreadRead.Result(
          thread: thread("t"), turns: [], items: pages ? [] : [old], requests: [], history: history))
    }
    first.script(.threadHistory, [.result(try JSONValue(encoding: ThreadHistoryPage(items: [old])))])
    let transports = TransportQueue([first, second])
    let clock = TestClock()
    let model = WorkspaceModel(transportProvider: { try transports.next() })
    model.clock = clock
    model.refetchDelay = .seconds(3600)
    model.connect()
    try #require(await model.settledLink() == .ready)
    try await hearFive(model, from: first)
    // The read is taken, and the page asked for, at 5.
    await model.openThread(id: "t")
    try await waitUntil("opened") { model.detail?.items == [old] }

    await first.close()
    try await waitUntil("the next attempt waits") { model.link == .unavailable && clock.sleepingCount > 0 }
    clock.advance(by: WorkspaceModel.reconnectDelays[0])
    try await waitUntil("connected again") { model.link == .ready && transports.count == 2 }

    let new = item("after")
    second.emit(try started(new))
    try await waitUntil("event 1 of the new stream shows") { model.detail?.items == [new] }
    second.setRead(
      ThreadRead.Result(thread: thread("t"), turns: [], items: [new], requests: [], history: history))
    await model.openThread(id: "t")
    // Not the page's copy, which was asked for on the old stream.
    #expect(model.detail?.items == [new])
    await model.disconnect()
  }

  private func olderThread(_ transports: [ScriptedTransport]) {
    for transport in transports {
      transport.set(threads: [thread("t")])
      transport.setRead(
        ThreadRead.Result(thread: thread("t"), turns: [], items: [], requests: [], history: .onMac))
    }
  }

  /// The old client's page was asked for before all that the new stream says.
  /// A guard: green before the numbers were reset with the client.
  @Test func aPageFromAReplacedConnectionDoesNotHideWhatTheNewOneSays() async throws {
    let first = ScriptedTransport()
    let second = ScriptedTransport()
    olderThread([first, second])
    first.script(.threadHistory, [.hold])
    let transports = TransportQueue([first, second])
    let model = WorkspaceModel(transportProvider: { try transports.next() })
    model.refetchDelay = .seconds(3600)
    model.connect()
    try #require(await model.settledLink() == .ready)
    try await hearFive(model, from: first)
    await model.openThread(id: "t")
    try await waitUntil("the page is out") { first.heldCount(.threadHistory) == 1 }
    let page = try #require(model.historyTask)
    // Unlike `reconnect()`, this leaves the old client open, so its page still comes.
    model.connect()
    try #require(await model.settledLink() == .ready)
    let new = item("after")
    second.emit(try started(new))
    try await waitUntil("event 1 of the new stream shows") { model.detail?.items == [new] }
    let old = ThreadHistoryPage(items: [item("before")])
    #expect(first.release(.threadHistory, with: .result(try JSONValue(encoding: old))))
    await page.value
    #expect(model.remoteHistory == .loaded(more: false))
    #expect(model.detail?.items == [new])
    await first.close()
    await model.disconnect()
  }

  /// A page can be asked for through the new client before its hello. It has no number of the old stream.
  @Test func aPageAskedForBeforeTheHelloDoesNotHideWhatComesAfterIt() async throws {
    let first = ScriptedTransport()
    let second = ScriptedTransport(greets: false)
    olderThread([first, second])
    let newest = item("newest", id: "i9", at: 9)
    first.script(
      .threadHistory, [.result(try JSONValue(encoding: ThreadHistoryPage(items: [newest], next: 9)))])
    second.script(.threadHistory, [.hold])
    let transports = TransportQueue([first, second])
    let model = WorkspaceModel(transportProvider: { try transports.next() })
    model.refetchDelay = .seconds(3600)
    model.connect()
    try #require(await model.settledLink() == .ready)
    try await hearFive(model, from: first)
    await model.openThread(id: "t")
    try await waitUntil("the newest page") { model.detail?.items == [newest] }
    let replaced = model.client
    model.connect()
    try await waitUntil("the new client") { model.client !== replaced }
    let older = Task { await model.loadOlderHistory() }
    try await waitUntil("the older page is out") { second.heldCount(.threadHistory) == 1 }
    second.greet()
    try #require(await model.settledLink() == .ready)
    let new = item("after")
    second.emit(try started(new))
    try await waitUntil("event 1 of the new stream shows") { model.detail?.items == [new, newest] }
    let old = ThreadHistoryPage(items: [item("before")])
    #expect(second.release(.threadHistory, with: .result(try JSONValue(encoding: old))))
    await older.value
    #expect(model.remoteHistory == .loaded(more: false))
    #expect(model.detail?.items == [new, newest])
    await first.close()
    await model.disconnect()
  }
}
