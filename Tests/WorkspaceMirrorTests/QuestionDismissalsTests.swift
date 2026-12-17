import Foundation
import Synchronization
import Testing
import WorkspaceProtocol
import WorkspaceSync

@testable import WorkspaceMirror

/// Swiping away a Codex question's notification dismisses it (the Codex async questions design): the
/// phone queues the dismissal at once, stops counting the question, and sends it when it can.
@Suite struct QuestionDismissalsTests {
  private let thread = "t-completed-read"

  private func request(
    _ id: String, kind: RuntimeRequestKind = .userQuestion, async: Bool = true,
    state: RuntimeRequestState = .pending
  ) throws -> JSONValue {
    let inner: JSONValue =
      async
      ? AsyncQuestions.requestPayload(
        itemId: "item-\(id)", questions: [["title": "Which?", "options": ["A"]]])
      : ["questions": [["id": "color", "question": "Which?"]]]
    return try JSONValue(
      encoding: RuntimeRequest(
        id: id, nativeRequestId: "n-\(id)", threadId: thread, turnId: nil, adapterGeneration: 1, kind: kind,
        state: state, payload: ["kind": .string(kind.rawValue), "answerable": true, "request": inner],
        createdAt: "2026-10-31T13:00:00Z", updatedAt: "2026-10-31T13:00:00Z"))
  }

  private func store(with rows: [(String, JSONValue)]) throws -> MirrorStore {
    let store = try AttentionFixture.load().store()
    _ = try store.apply(rows.map { change("runtimeRequests", $0.0, "insert", value: $0.1) })
    return store
  }

  @Test func onlyAPendingAsyncQuestionIsQueued() throws {
    let store = try store(with: [
      ("ask", try request("ask")),
      ("approve", try request("approve", kind: .commandApproval, async: false)),
      ("blocking", try request("blocking", async: false)),
      ("done", try request("done", state: .resolved)),
    ])
    for key in [
      "turn:ask", "task:ask", "request:approve", "request:blocking", "request:done", "request:", "ask",
    ] {
      #expect(try !store.queueQuestionDismissal(notificationKey: key), "\(key)")
    }
    #expect(try store.queuedQuestionDismissals().isEmpty)
    #expect(try store.queueQuestionDismissal(notificationKey: "request:ask"))
    #expect(try store.queuedQuestionDismissals().map(\.requestId) == ["ask"])
    #expect(try store.queuedQuestionDismissals().map(\.threadId) == [thread])
    // A second swipe of the same question queues nothing more.
    #expect(try store.queueQuestionDismissal(notificationKey: "request:ask"))
    #expect(try store.queuedQuestionDismissals().count == 1)
  }

  /// A swipe can come before the request's row reaches the mirror: it is kept, unconfirmed, and takes
  /// effect once the row arrives as a pending async question.
  @Test func aSwipeBeforeTheRowArrivesIsKept() throws {
    let store = try store(with: [])
    let before = try store.needsYouCount()
    #expect(try store.queueQuestionDismissal(notificationKey: "request:late"))
    #expect(try store.queuedQuestionDismissals().isEmpty, "nothing to send until the row is known")
    _ = try store.apply([change("runtimeRequests", "late", "insert", value: try request("late"))])
    #expect(try store.queuedQuestionDismissals().map(\.requestId) == ["late"])
    #expect(try store.queuedQuestionDismissals().map(\.threadId) == [thread])
    #expect(try store.needsYouCount() == before)
    #expect(try store.requests(threadId: thread).isEmpty)
  }

  /// An unconfirmed swipe whose row turns out not to be an async question changes nothing.
  @Test func anUnconfirmedSwipeOfAnotherRequestIsDropped() throws {
    let store = try store(with: [])
    #expect(try store.queueQuestionDismissal(notificationKey: "request:blocking"))
    _ = try store.apply([
      change("runtimeRequests", "blocking", "insert", value: try request("blocking", async: false))
    ])
    #expect(try store.requests(threadId: thread).map(\.id) == ["blocking"])
    #expect(try store.stillOutstanding(keys: ["request:blocking"]) == ["request:blocking"])
    #expect(try store.queuedQuestionDismissals().isEmpty)
  }

  /// An unconfirmed swipe whose row never comes lapses after a day.
  @Test func anUnconfirmedSwipeLapses() throws {
    let store = try store(with: [])
    #expect(try store.queueQuestionDismissal(notificationKey: "request:never"))
    let later = Date().addingTimeInterval(25 * 3600)
    #expect(try store.queuedQuestionDismissals(now: later).isEmpty)
    _ = try store.apply([change("runtimeRequests", "never", "insert", value: try request("never"))])
    #expect(try store.queuedQuestionDismissals().isEmpty, "the lapsed swipe is gone")
    #expect(try store.requests(threadId: thread).map(\.id) == ["never"])
  }

  @Test func aQueuedQuestionNoLongerNeedsYou() throws {
    let store = try store(with: [("ask", try request("ask"))])
    let before = try store.needsYouCount()
    let asking = try #require(try store.thread(id: thread))
    #expect(Attention.state(of: asking) == .reply)
    #expect(try store.stillOutstanding(keys: ["request:ask"]) == ["request:ask"])
    #expect(try store.queueQuestionDismissal(notificationKey: "request:ask"))
    #expect(try store.needsYouCount() == before - 1)
    let dismissed = try #require(try store.thread(id: thread))
    #expect(Attention.state(of: dismissed) != .reply)
    #expect(try store.stillOutstanding(keys: ["request:ask"]).isEmpty)
    #expect(try store.requests(threadId: thread).isEmpty)
  }

  @Test func theQueueSurvivesReopening() throws {
    let path = NSTemporaryDirectory() + "mirror-\(UUID().uuidString.prefix(8)).sqlite"
    defer { MirrorStoreTests.remove(path) }
    do {
      let store = try MirrorStore(path: path)
      _ = try store.apply(AttentionFixture.load().inserts)
      _ = try store.apply([change("runtimeRequests", "ask", "insert", value: try request("ask"))])
      #expect(try store.queueQuestionDismissal(notificationKey: "request:ask"))
    }
    let reopened = try MirrorStore(path: path)
    #expect(try reopened.queuedQuestionDismissals().map(\.requestId) == ["ask"])
  }

  /// What the flusher sent, and what it answers each send with.
  private final class Sender: Sendable {
    let sent = Mutex<[RequestRespond.Params]>([])
    let replies = Mutex<[WorkspaceError?]>([])
    func send(_ params: RequestRespond.Params) throws {
      sent.withLock { $0.append(params) }
      if let error = replies.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { throw error }
    }
  }

  private func flusher(_ store: MirrorStore, _ sender: Sender) -> QuestionDismissalFlusher {
    QuestionDismissalFlusher(store: store) { try sender.send($0) }
  }

  @Test func flushRemovesOnSuccess() async throws {
    let store = try store(with: [("ask", try request("ask"))])
    #expect(try store.queueQuestionDismissal(notificationKey: "request:ask"))
    let sender = Sender()
    await flusher(store, sender).flush()
    #expect(sender.sent.withLock { $0 } == [RequestRespond.Params(requestId: "ask", decline: true)])
    #expect(try store.queuedQuestionDismissals().isEmpty)
  }

  @Test func aStaleDismissalIsDropped() async throws {
    let store = try store(with: [("ask", try request("ask")), ("gone", try request("gone"))])
    #expect(try store.queueQuestionDismissal(notificationKey: "request:ask"))
    #expect(try store.queueQuestionDismissal(notificationKey: "request:gone"))
    let sender = Sender()
    sender.replies.withLock {
      $0 = [WorkspaceError(.staleRuntimeRequest, "already answered"), WorkspaceError(.notFound, "gone")]
    }
    await flusher(store, sender).flush()
    #expect(sender.sent.withLock { $0.count } == 2)
    #expect(try store.queuedQuestionDismissals().isEmpty)
  }

  @Test func flushKeepsOnHostOffline() async throws {
    let store = try store(with: [("ask", try request("ask"))])
    #expect(try store.queueQuestionDismissal(notificationKey: "request:ask"))
    let sender = Sender()
    sender.replies.withLock { $0 = [WorkspaceError(.endpointUnavailable, "Your Mac is offline.")] }
    await flusher(store, sender).flush()
    #expect(try store.queuedQuestionDismissals().map(\.requestId) == ["ask"])
    sender.replies.withLock { $0 = [WorkspaceError(.submissionUnknown, "no answer")] }
    await flusher(store, sender).flush()
    #expect(try store.queuedQuestionDismissals().map(\.requestId) == ["ask"])
    await flusher(store, sender).flush()
    #expect(try store.queuedQuestionDismissals().isEmpty)
    #expect(sender.sent.withLock { $0.count } == 3)
  }

  @Test func aSyncedResolveRemovesTheEntry() async throws {
    let store = try store(with: [("ask", try request("ask"))])
    #expect(try store.queueQuestionDismissal(notificationKey: "request:ask"))
    _ = try store.apply([change("runtimeRequests", "ask", "update", column: "state", value: "resolved")])
    #expect(try store.queuedQuestionDismissals().isEmpty)
    let sender = Sender()
    await flusher(store, sender).flush()
    #expect(sender.sent.withLock { $0.isEmpty })
  }

  @Test func logOutClearsTheQueue() throws {
    let store = try store(with: [("ask", try request("ask"))])
    #expect(try store.queueQuestionDismissal(notificationKey: "request:ask"))
    try store.forgetAccount()
    #expect(try store.queuedQuestionDismissals().isEmpty)
  }

  @Test func schemaMigratesFrom13() throws {
    #expect(MirrorSchema.version == 14)
    #expect(MirrorSchema.migrations.last?.version == 14)
  }
}
