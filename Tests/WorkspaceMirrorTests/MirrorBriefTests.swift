import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol
import WorkspaceSync

@testable import WorkspaceMirror

/// The mirror answers `thread.brief` from its own copy, as the coordinator answers it from its store.
@Suite(.timeLimit(.minutes(1))) struct MirrorBriefTests {
  /// `Tests/Fixtures/sidebar/brief-rows.json`: rows and the briefs they give, here and on the Mac
  /// (`ThreadBriefTests`).
  private struct SharedBriefs: Decodable {
    struct Case: Decodable {
      var name: String
      var threadId: String
      var details: Bool?
      var result: ThreadBrief.Result
    }
    var threads: [JSONValue]
    var turns: [JSONValue]
    var displayItems: [JSONValue]
    var runtimeRequests: [JSONValue]
    var cases: [Case]

    var changes: [StoredChange] {
      get throws {
        try [
          ("threads", threads), ("turns", turns), ("displayItems", displayItems),
          ("runtimeRequests", runtimeRequests),
        ].flatMap { table, rows in
          try rows.map { change(table, try #require($0["id"]?.stringValue), "insert", value: $0) }
        }
      }
    }
  }

  private func brief(
    _ client: WorkspaceClient, _ threadId: String, details: Bool? = nil
  ) async throws -> ThreadBrief.Result {
    try await client.request(ThreadBrief.self, .init(threadId: threadId, details: details))
  }

  private func requestEvent(_ kind: EventKind, _ request: RuntimeRequest) throws -> AdapterEvent {
    AdapterEvent(
      kind: kind, connectionId: "conn-1", threadId: request.threadId,
      payload: ["runtimeRequest": try JSONValue(encoding: request)])
  }

  private func turnEvent(_ kind: EventKind, _ turn: Turn) throws -> AdapterEvent {
    AdapterEvent(
      kind: kind, connectionId: "conn-1", threadId: turn.threadId, turnId: turn.id,
      payload: ["turn": try JSONValue(encoding: turn)])
  }

  @Test func theSharedRowsGiveTheSharedBriefs() async throws {
    let url = URL(fileURLWithPath: "\(#filePath)")
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sidebar/brief-rows.json")
    let shared = try JSONCoding.decoder.decode(SharedBriefs.self, from: Data(contentsOf: url))
    #expect(!shared.cases.isEmpty)
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored().filter { $0.table == "connections" })
    let applied = try store.apply(try shared.changes)
    #expect(applied.skipped == 0 && applied.undecodableRows == 0)
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "test"))
    _ = try await client.ready()
    for expected in shared.cases {
      let result = try await brief(client, expected.threadId, details: expected.details)
      #expect(result == expected.result, "\(expected.name)")
    }
    await client.close()
  }

  @Test func aBriefLeavesOutASwipedQuestion() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    _ = try store.apply([
      change("runtimeRequests", "ask", "insert", value: try JSONValue(encoding: asyncQuestion("ask")))
    ])
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "test"))
    _ = try await client.ready()
    #expect(try await brief(client, "thread-1").requests.map(\.id) == ["request-1", "ask"])
    #expect(try store.queueQuestionDismissal(notificationKey: "request:ask"))
    #expect(try await brief(client, "thread-1").requests.map(\.id) == ["request-1"])
    await client.close()
  }

  @Test func aBriefHasTheOpenThreadsHeldEvents() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "test", relay: h.relay))
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    var answered = try #require(try store.requests(threadId: "thread-1").first)
    answered.state = .resolved
    socket.deliver(.event(try requestEvent(.runtimeRequestResolved, answered)))
    socket.deliver(.event(try requestEvent(.runtimeRequestOpened, asyncQuestion("ask"))))
    _ = try await collect(&events, until: .runtimeRequestOpened)
    #expect(try await brief(client, "thread-1").requests.map(\.id) == ["ask"])
    #expect(try store.requests(threadId: "thread-1").map(\.id) == ["request-1"], "nothing synced yet")
    await client.close()
    await h.relay.stop()
  }

  /// The details count the open thread's held turns and items as a thread read does.
  @Test func aBriefsDetailsHaveTheOpenThreadsHeldRows() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "test", relay: h.relay))
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))

    // The stored reply's finished text, a later blank one, and a step, none of them synced.
    var reply = try #require(try store.item(threadId: "thread-1", nativeItemId: "native-item-4")).item
    reply.payload = ["text": "Found it, and fixed it."]
    let blank = agent("item-5", native: "native-item-5", text: " \n", sequence: 5)
    let step = DisplayItem(
      id: "item-6", threadId: "thread-1", turnId: "turn-2", nativeItemId: "native-item-6", role: .tool,
      type: "commandExecution", payload: ["command": "swift test", "status": "inProgress"], sequence: 6,
      provenance: .live, createdAt: "2026-11-01T10:00:03.000Z")
    socket.deliver(.event(try itemEvent(.messageCompleted, reply)))
    socket.deliver(.event(try itemEvent(.messageCompleted, blank)))
    socket.deliver(.event(try itemEvent(.toolStarted, step)))
    _ = try await collect(&events, until: .toolStarted)
    let working = try await brief(client, "thread-1", details: true)
    #expect(working.turn?.id == "turn-2" && working.turn?.status == .running)
    #expect(working.steps == [step])
    #expect(working.excerpt == "Found it, and fixed it.")

    // A newer turn the mirror has no row of is the latest, with its own steps only.
    let next = relayTurn("turn-3", operationId: "op-3")
    socket.deliver(.event(try turnEvent(.turnAcknowledged, next)))
    _ = try await collect(&events, until: .turnAcknowledged)
    let later = try await brief(client, "thread-1", details: true)
    #expect(later.turn == next)
    #expect(later.steps == [])
    #expect(later.excerpt == "Found it, and fixed it.")
    await client.close()
    await h.relay.stop()
  }

  /// The open thread's held rows are merged without reading the thread whole, or its requests twice.
  @Test func aHeldThreadsBriefReadsOnlyWhatItSays() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "test", relay: h.relay))
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    var reply = try #require(try store.item(threadId: "thread-1", nativeItemId: "native-item-4")).item
    reply.payload = ["text": "Found it, and fixed it."]
    let step = DisplayItem(
      id: "item-6", threadId: "thread-1", turnId: "turn-2", nativeItemId: "native-item-6", role: .tool,
      type: "commandExecution", payload: ["command": "swift test", "status": "inProgress"], sequence: 6,
      provenance: .live, createdAt: "2026-11-01T10:00:03.000Z")
    socket.deliver(.event(try itemEvent(.messageCompleted, reply)))
    socket.deliver(.event(try itemEvent(.toolStarted, step)))
    _ = try await collect(&events, until: .toolStarted)

    store.recordStatements()
    let working = try await brief(client, "thread-1", details: true)
    let statements = store.recordedStatements()
    #expect(working.turn?.id == "turn-2" && working.turn?.status == .running)
    #expect(working.steps == [step])
    #expect(working.excerpt == "Found it, and fixed it.")
    #expect(statements.count { $0.hasPrefix(#"SELECT * FROM "runtimeRequests""#) } == 1)

    // The statements that read a thread whole.
    store.recordStatements()
    _ = try store.turns(threadId: "thread-1")
    _ = try store.items(threadId: "thread-1")
    let whole = store.recordedStatements()
    #expect(whole.count == 2)
    #expect(!statements.contains(where: whole.contains))
    await client.close()
    await h.relay.stop()
  }

  /// A held item says more than its row only once it is complete, and only while the row's turn runs.
  @Test func aHeldRowNeverReplacesAFinalOne() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "test", relay: h.relay))
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    let stored = "Found it: the hash comparison trims the password."
    var held = try #require(try store.item(threadId: "thread-1", nativeItemId: "native-item-4")).item
    held.payload = ["text": "Found"]
    socket.deliver(.event(try itemEvent(.messageStarted, held)))
    _ = try await collect(&events, until: .messageStarted)
    #expect(try await brief(client, "thread-1", details: true).excerpt == stored)

    held.payload = ["text": "Found it, and fixed it."]
    socket.deliver(.event(try itemEvent(.messageCompleted, held)))
    _ = try await collect(&events, until: .messageCompleted)
    #expect(try await brief(client, "thread-1", details: true).excerpt == "Found it, and fixed it.")

    _ = try store.apply([change("turns", "turn-2", "update", column: "status", value: "terminal")])
    #expect(try await brief(client, "thread-1", details: true).excerpt == stored)
    await client.close()
    await h.relay.stop()
  }

  @Test func aHeldSubAgentsMessageIsNotTheReply() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "test", relay: h.relay))
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    var message = agent("item-5", native: "native-item-5", text: "I am the sub-agent.", sequence: 5)
    message.payload = ["text": "I am the sub-agent.", "parentNativeItemId": "native-item-3"]
    socket.deliver(.event(try itemEvent(.messageCompleted, message)))
    _ = try await collect(&events, until: .messageCompleted)
    #expect(
      try await brief(client, "thread-1", details: true).excerpt
        == "Found it: the hash comparison trims the password.")
    await client.close()
    await h.relay.stop()
  }

  /// A thread started here is served before its row syncs, and the brief leaves its placeholder unread:
  /// its events stay held for the first read.
  @Test func aStartedThreadsBriefLeavesItsPlaceholderUnread() async throws {
    let (store, h, socket) = try await relayedMirror()
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "test", relay: h.relay))
    _ = try await client.ready()
    var events = (await client.events()).makeAsyncIterator()
    let turn = relayTurn("turn-new", threadId: "thread-new", operationId: "op-s")
    let thread = ConversationThread(
      id: "thread-new", connectionId: "conn-1", nativeThreadId: "native-new",
      createdAt: "2026-11-01T10:00:00.000Z", updatedAt: "2026-11-01T10:00:00.000Z")
    let params = ThreadStart.Params(
      threadId: "thread-new", environmentId: "p1", connectionId: "conn-1", folder: "/tmp", text: "Hi")
    async let started = client.request(ThreadStart.self, params, options: RequestOptions(operationId: "op-s"))
    _ = try await RelayHarness.nextCommand(socket)
    socket.deliver(
      .reply(id: "op-s", result: try JSONValue(encoding: ThreadStart.Result(thread: thread, turn: turn))))
    _ = try await started

    let result = try await brief(client, "thread-new", details: true)
    #expect(result == ThreadBrief.Result(threadId: "thread-new", requests: [], turn: turn, steps: []))
    let reply = agent(
      "item-a", native: "native-a", turnId: "turn-new", text: "Hello", sequence: 1, threadId: "thread-new")
    socket.deliver(.event(try itemEvent(.messageCompleted, reply)))
    socket.deliver(.event(try requestEvent(.runtimeRequestOpened, asyncQuestion("ask"))))
    #expect(try await collect(&events, until: .runtimeRequestOpened).map(\.kind) == [.runtimeRequestOpened])
    #expect(try await brief(client, "thread-new", details: true).excerpt == "Hello")
    await client.close()
    await h.relay.stop()
  }

  @Test func aBriefMovesNothing() async throws {
    let (store, h, socket) = try await relayedMirror()
    let ended = Turn(
      id: "turn-b", threadId: "thread-2", operationId: "op-b", status: .terminal, submission: .acknowledged,
      outcome: .completed)
    let reply = agent(
      "item-b", native: "native-b", turnId: "turn-b", text: "Done.", sequence: 1, threadId: "thread-2")
    _ = try store.apply([
      change("turns", "turn-b", "insert", value: try JSONValue(encoding: ended)),
      change("displayItems", "item-b", "insert", value: try JSONValue(encoding: reply)),
    ])
    let transport = MirrorTransport(store: store, version: "test", relay: h.relay)
    let client = WorkspaceClient(transport: transport)
    _ = try await client.ready()
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-1"))
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-1"))
    let before = try store.thread(id: "thread-2")
    store.recordStatements()

    let result = try await brief(client, "thread-2", details: true)
    #expect(result.turn == ended && result.excerpt == "Done.")
    // It only read, so no row moved; the unread turn stays unread.
    let statements = store.recordedStatements()
    #expect(!statements.isEmpty)
    #expect(
      statements.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("SELECT") })
    #expect(try store.thread(id: "thread-2") == before)
    #expect(before?.readTurnId == nil)
    #expect(await h.relay.watched == ["thread-1"])
    #expect(transport.overlaidThreadIds == ["thread-1"])
    // The next frame is the next read's, so the brief sent none.
    _ = try await client.request(ThreadRead.self, .init(threadId: "thread-2"))
    #expect(try await RelayHarness.nextFrame(socket) == .unwatch(threadId: "thread-1"))
    #expect(try await RelayHarness.nextFrame(socket) == .watch(threadId: "thread-2"))
    await client.close()
    await h.relay.stop()
  }

  @Test func aDeletedThreadHasNoBrief() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "test"))
    _ = try await client.ready()
    _ = try store.deleteThread(id: "thread-1", at: "2026-12-22T09:00:00.000Z")
    for id in ["thread-1", "no-such-thread"] {
      let missing = await #expect(throws: WorkspaceError.self) { try await brief(client, id) }
      #expect(missing?.code == .notFound, "\(id)")
    }
    await client.close()
  }

  @Test func anUnpairedPhoneReadsBriefsToo() async throws {
    let store = try MirrorStore.inMemory()
    _ = try store.apply(try fixtureAsStored())
    let client = WorkspaceClient(transport: MirrorTransport(store: store, version: "test", relay: nil))
    _ = try await client.ready()
    let result = try await brief(client, "thread-1", details: true)
    #expect(result.requests.map(\.id) == ["request-1"])
    #expect(result.turn?.id == "turn-2")
    #expect(result.excerpt == "Found it: the hash comparison trims the password.")
    await client.close()
  }
}
