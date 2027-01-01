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

  private func item(_ text: String) -> DisplayItem {
    DisplayItem(
      id: "i1", threadId: "t", turnId: nil, nativeItemId: "n-i1", role: .assistant, type: "agentMessage",
      payload: ["text": .string(text)], sequence: 1, provenance: .live, createdAt: "2026-10-31T10:00:00Z")
  }

  private func started(_ item: DisplayItem) throws -> AdapterEvent {
    AdapterEvent(
      kind: .messageStarted, connectionId: "c1", threadId: "t", nativeIds: ["itemId": "n-i1"],
      payload: ["displayItem": try JSONValue(encoding: item)])
  }

  /// Both transports use one epoch name, so only the hello says that the numbers begin again.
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
    for n in 1...5 {
      var row = thread("t")
      row.title = "event \(n)"
      first.emit(try .threadUpdated(row))
    }
    // On the title, which is observed; `appliedSequence` is not.
    try await waitUntil("five events") { model.threads.first?.title == "event 5" }
    try #require(model.appliedSequence == 5)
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
}
