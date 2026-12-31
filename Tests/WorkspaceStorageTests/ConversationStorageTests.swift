import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceStorage

private func seeded() throws -> WorkspaceDatabase {
  let db = try WorkspaceDatabase.temporary()
  _ = try db.insertConnection(Connection(id: "c1", kind: .codex, label: "Codex", target: "/opt/codex"))
  _ = try db.insertThread(
    ConversationThread(id: "t1", connectionId: "c1", nativeThreadId: "thr_1", nativeScope: "me", title: "One")
  )
  return db
}

@Suite struct ConversationStorageTests {
  @Test func sessionOwnersIncludeHiddenThreadsOnlyOnTheSelectedConnection() throws {
    let db = try seeded()
    defer { try? db.close() }
    _ = try db.insertConnection(Connection(id: "c2", kind: .codex, label: "Other", target: "/opt/codex"))
    _ = try db.insertThread(
      ConversationThread(id: "t2", connectionId: "c2", nativeThreadId: "thr_1", title: "Other"))
    _ = try db.updateThread(id: "t1") { $0.archived = true }
    let owners = try db.sessionOwners(connectionId: "c1", ids: ["thr_1", "unknown"])
    #expect(owners.count == 1)
    #expect(owners["thr_1"]?.id == "t1")
    #expect(owners["thr_1"]?.archived == true)
    _ = try db.markThreadDeleted(id: "t1", at: Timestamp.now())
    #expect(try db.sessionOwners(connectionId: "c1", ids: ["thr_1"])["thr_1"]?.deleted == true)
    #expect(try db.sessionOwners(connectionId: "c1", ids: []).isEmpty)
  }

  @Test func upsertReplacesByNativeIdAndKeepsSequence() throws {
    let db = try seeded()
    _ = try db.insertTurn(Turn(id: "turn_a", threadId: "t1", operationId: "op-a"))
    #expect(try !db.hasDisplayItems(threadId: "t1"))
    let started = try db.upsertDisplayItem(
      threadId: "t1", turnId: nil, nativeItemId: "item_1", role: .assistant, type: "agentMessage",
      payload: ["text": ""], provenance: .live)
    #expect(try db.hasDisplayItems(threadId: "t1"))
    #expect(try !db.hasDisplayItems(threadId: "other"))
    let user = try db.upsertDisplayItem(
      threadId: "t1", turnId: nil, nativeItemId: nil, role: .user, type: "userMessage",
      payload: ["text": "hi"],
      provenance: .live)
    let completed = try db.upsertDisplayItem(
      threadId: "t1", turnId: "turn_a", nativeItemId: "item_1", role: .assistant, type: "agentMessage",
      payload: ["text": "Hello"], provenance: .live)
    #expect(completed.id == started.id)
    #expect(completed.sequence == 0)
    #expect(completed.turnId == "turn_a")
    #expect(user.sequence == 1)
    let items = try db.displayItems(threadId: "t1")
    #expect(items.count == 2)
    #expect(items[0].payload["text"]?.stringValue == "Hello")
    try db.close()
  }

  @Test func activeTurnIsTheNonTerminalOne() throws {
    let db = try seeded()
    let turn = try db.insertTurn(Turn(id: "u1", threadId: "t1", operationId: "op1"))
    #expect(try db.activeTurn(threadId: "t1")?.id == turn.id)
    _ = try db.updateTurn(id: "u1") {
      $0.status = .terminal
      $0.outcome = .completed
    }
    #expect(try db.activeTurn(threadId: "t1") == nil)
    #expect(try db.turns(threadId: "t1").count == 1)
    try db.close()
  }

  @Test func expiresPendingRequestsAcrossAConnection() throws {
    let db = try seeded()
    _ = try db.insertThread(
      ConversationThread(
        id: "t2", connectionId: "c1", nativeThreadId: "thr_2", nativeScope: "me", title: "Two"))
    for (id, thread) in [("q1", "t1"), ("q2", "t2")] {
      _ = try db.insertRuntimeRequest(
        RuntimeRequest(
          id: id, nativeRequestId: "7", threadId: thread, adapterGeneration: 1, kind: .commandApproval,
          payload: [:]))
    }
    #expect(try db.runtimeRequest(threadId: "t2", nativeRequestId: "7", adapterGeneration: 1)?.id == "q2")
    #expect(try db.expireRuntimeRequests(connectionId: "c1") == 2)
    #expect(try db.runtimeRequest(id: "q1")?.state == .expired)
    #expect(try db.pendingRuntimeRequests(threadId: "t2").isEmpty)
    try db.close()
  }

  @Test func snapshotReplacementKeepsLiveItems() throws {
    let db = try seeded()
    _ = try db.upsertDisplayItem(
      threadId: "t1", turnId: nil, nativeItemId: "old", role: .assistant, type: "agentMessage",
      payload: ["text": "cached"], provenance: .snapshot)
    let live = try db.upsertDisplayItem(
      threadId: "t1", turnId: nil, nativeItemId: "live_1", role: .user, type: "userMessage",
      payload: ["text": "now"], provenance: .live)
    let replacement = DisplayItem(
      id: "s1", threadId: "t1", nativeItemId: "new", role: .assistant, type: "agentMessage",
      payload: ["text": "fresh"], sequence: 100, provenance: .snapshot)
    try db.replaceSnapshotItems(threadId: "t1", with: [replacement])
    let ids = try db.displayItems(threadId: "t1").map(\.id)
    #expect(ids == [live.id, "s1"])
    try db.close()
  }
}

/// The reads behind a detailed `thread.brief`.
@Suite struct ThreadBriefStorageTests {
  /// Thread t1 with an older turn (its own reply) and a newer one (a sub-agent call, the call's child,
  /// the child's message, then the reply), and thread t2 with a later turn and reply of its own.
  private func twoTurns() throws -> WorkspaceDatabase {
    let db = try seeded()
    _ = try db.insertThread(
      ConversationThread(
        id: "t2", connectionId: "c1", nativeThreadId: "thr_2", nativeScope: "me", title: "Two"))
    // The newer turn is inserted first: `createdAt` decides, not the insert order.
    for (id, thread, at) in [
      ("new", "t1", "2026-12-21T09:05:00.000Z"), ("old", "t1", "2026-12-21T09:00:00.000Z"),
      ("other", "t2", "2026-12-21T09:10:00.000Z"),
    ] {
      _ = try db.insertTurn(
        Turn(id: id, threadId: thread, operationId: "op-\(id)", createdAt: at, updatedAt: at))
    }
    try add(db, "old", "u1", .user, "userMessage", ["text": "first"])
    try add(db, "old", "r1", .assistant, "agentMessage", ["text": "First reply"])
    try add(db, "new", "u2", .user, "userMessage", ["text": "second"])
    try add(db, "new", "call", .tool, "toolUse", ["agent": true, "status": "inProgress"])
    try add(db, "new", "child", .tool, "toolUse", ["status": "inProgress", "parentNativeItemId": "call"])
    try add(db, "new", "r2", .assistant, "agentMessage", ["text": "Second reply"])
    try add(
      db, "new", "said", .assistant, "agentMessage",
      ["text": "The agent's own words", "parentNativeItemId": "call"])
    try add(db, "other", "r3", .assistant, "agentMessage", ["text": "Another thread"], thread: "t2")
    return db
  }

  private func add(
    _ db: WorkspaceDatabase, _ turn: String, _ native: String, _ role: DisplayItemRole, _ type: String,
    _ payload: JSONValue, thread: String = "t1"
  ) throws {
    _ = try db.upsertDisplayItem(
      threadId: thread, turnId: turn, nativeItemId: native, role: role, type: type, payload: payload,
      provenance: .live)
  }

  @Test func theLatestTurnIsTheThreadsNewest() throws {
    let db = try twoTurns()
    defer { try? db.close() }
    #expect(try db.latestTurn(threadId: "t1")?.id == "new")
    #expect(try db.latestTurn(threadId: "t2")?.id == "other")
    #expect(try db.latestTurn(threadId: "none") == nil)
  }

  @Test func aTurnsItemsAreItsOwnInSequenceOrder() throws {
    let db = try twoTurns()
    defer { try? db.close() }
    let items = try db.displayItems(turnId: "new")
    #expect(items.map(\.nativeItemId) == ["u2", "call", "child", "r2", "said"])
    #expect(items.map(\.sequence) == [2, 3, 4, 5, 6])
    #expect(try db.displayItems(turnId: "old").map(\.nativeItemId) == ["u1", "r1"])
    #expect(try db.displayItems(turnId: "none").isEmpty)
  }

  @Test func pagedItemsAreTheNewestBelowBefore() throws {
    let db = try twoTurns()
    defer { try? db.close() }
    let all = try db.displayItems(threadId: "t1")
    let sequences = all.map(\.sequence)
    #expect(sequences.count > 4)
    // The newest, returned oldest first.
    #expect(try db.displayItems(threadId: "t1", before: nil, limit: 3) == Array(all.suffix(3)))
    // `before` itself is left out.
    let boundary = sequences[4]
    #expect(try db.displayItems(threadId: "t1", before: boundary, limit: 2) == Array(all[2..<4]))
    // Fewer than `limit` remain.
    #expect(try db.displayItems(threadId: "t1", before: sequences[1], limit: 5) == [all[0]])
    #expect(try db.displayItems(threadId: "t1", before: Int.max, limit: 100) == all)
    #expect(try db.displayItems(threadId: "t1", before: sequences[0], limit: 5).isEmpty)
    #expect(try db.displayItems(threadId: "t1", before: -5, limit: 5).isEmpty)
    #expect(try db.displayItems(threadId: "none", before: nil, limit: 5).isEmpty)
  }

  @Test func theLatestReplyIsTheLastReadableOneOfTheThreadsOwn() throws {
    let db = try twoTurns()
    defer { try? db.close() }
    #expect(try db.latestReplyText(threadId: "t1") == "Second reply")
    // None of these is a reply: blank text, no text, another type, the owner's words.
    try add(db, "new", "blank", .assistant, "agentMessage", ["text": " \n\t "])
    try add(db, "new", "none", .assistant, "agentMessage", [:])
    try add(db, "new", "thought", .assistant, "reasoning", ["text": "Thinking"])
    try add(db, "new", "u3", .user, "userMessage", ["text": "third"])
    #expect(try db.latestReplyText(threadId: "t1") == "Second reply")
    try add(db, "new", "r4", .assistant, "agentMessage", ["text": "  Third\nreply "])
    #expect(try db.latestReplyText(threadId: "t1") == "  Third\nreply ")
    #expect(try db.latestReplyText(threadId: "none") == nil)
  }
}

@Suite struct SnapshotMergeTests {
  @Test func canonicalHistoryIdsReuseMessagesWithinAcknowledgedNativeTurns() throws {
    let db = try seeded()
    defer { try? db.close() }
    var live: [DisplayItem] = []
    for index in 1...2 {
      let turnId = "local-\(index)"
      _ = try db.insertTurn(
        Turn(
          id: turnId, threadId: "t1", operationId: "op-\(index)", nativeTurnId: "turn-\(index)",
          status: .terminal, submission: .acknowledged, outcome: .completed))
      for role in [DisplayItemRole.user, .assistant] {
        live.append(
          try db.upsertDisplayItem(
            threadId: "t1", turnId: turnId,
            nativeItemId: role == .user ? nil : "turn-\(index):m1", role: role,
            type: role == .user ? "userMessage" : "agentMessage",
            payload: ["text": role == .user ? "same question" : "same answer"], provenance: .live))
      }
    }
    // A refused attempt with the same text is not part of native history.
    _ = try db.insertTurn(
      Turn(id: "refused", threadId: "t1", operationId: "refused", status: .terminal, outcome: .failed))
    let refused = try db.upsertDisplayItem(
      threadId: "t1", turnId: "refused", nativeItemId: nil, role: .user, type: "userMessage",
      payload: ["text": "same question"], provenance: .live)
    let history = try (1...2).flatMap { index in
      try ["user", "assistant"].map { role in
        // Decode the additive adapter field as a real snapshot payload, including on the old code
        // which ignores it. The pre-fix merge inserts duplicate rows instead of preserving identity.
        try JSONValue.object([
          "nativeItemId": .string("history-\(index)-\(role)"), "nativeTurnId": .string("turn-\(index)"),
          "role": .string(role), "type": .string(role == "user" ? "userMessage" : "agentMessage"),
          "payload": ["text": role == "user" ? "same question" : "same answer"],
        ]).decode(SnapshotItem.self)
      }
    }
    for _ in 0..<2 {
      _ = try db.mergeSnapshotItems(threadId: "t1", items: history)
      let rows = try db.displayItems(threadId: "t1")
      #expect(rows.map(\.id) == live.map(\.id) + [refused.id])
      #expect(rows.map(\.turnId) == ["local-1", "local-1", "local-2", "local-2", "refused"])
      #expect(rows.map(\.nativeItemId) == history.map(\.nativeItemId) + [nil])
      #expect(rows.allSatisfy { $0.provenance == .live })
    }
  }

  @Test func scopedFallbackReservesLaterExactMatches() throws {
    let db = try seeded()
    defer { try? db.close() }
    _ = try db.insertTurn(
      Turn(
        id: "local", threadId: "t1", operationId: "op", nativeTurnId: "turn-1", status: .terminal,
        submission: .acknowledged, outcome: .completed))
    var live: [DisplayItem] = []
    for nativeId in ["canonical-second", "turn-1:m2"] {
      live.append(
        try db.upsertDisplayItem(
          threadId: "t1", turnId: "local", nativeItemId: nativeId, role: .assistant, type: "agentMessage",
          payload: ["text": "same answer"], provenance: .live))
    }
    let history = ["canonical-first", "canonical-second"].map {
      SnapshotItem(
        nativeItemId: $0, role: "assistant", type: "agentMessage", payload: ["text": "same answer"],
        nativeTurnId: "turn-1")
    }
    _ = try db.mergeSnapshotItems(threadId: "t1", items: history)
    #expect(try db.displayItems(threadId: "t1").map(\.id) == [live[1].id, live[0].id])
  }

  @Test(arguments: ["ambiguous", "prepared", "unknown", "running", "wrong-turn", "wrong-text", "wrong-type"])
  func scopedFallbackDoesNotGuessAcrossUnconfirmedIdentities(_ scenario: String) throws {
    let db = try seeded()
    defer { try? db.close() }
    let turn = Turn(
      id: "local", threadId: "t1", operationId: "op", nativeTurnId: "turn-1",
      status: scenario == "running" ? .running : .terminal,
      submission: scenario == "prepared" ? .prepared : scenario == "unknown" ? .unknown : .acknowledged,
      outcome: scenario == "running" ? nil : .completed)
    _ = try db.insertTurn(turn)
    if scenario == "ambiguous" {
      var other = turn
      other.id = "other"
      other.operationId = "other"
      _ = try db.insertTurn(other)
    }
    let live = try db.upsertDisplayItem(
      threadId: "t1", turnId: turn.id, nativeItemId: nil, role: .user, type: "userMessage",
      payload: ["text": "question"], provenance: .live)
    let item = SnapshotItem(
      nativeItemId: nil, role: "user", type: scenario == "wrong-type" ? "other" : "userMessage",
      payload: ["text": scenario == "wrong-text" ? "other question" : "question"],
      nativeTurnId: scenario == "wrong-turn" ? "turn-2" : "turn-1")
    _ = try db.mergeSnapshotItems(threadId: "t1", items: [item])
    let rows = try db.displayItems(threadId: "t1")
    #expect(rows.count == 2)
    #expect(rows.last?.id == live.id)
    #expect(rows.first?.turnId == nil)
  }

  /// Live rows of one finished turn, in order; `nil` text makes a task list, which history never names.
  private func liveTurn(
    _ db: WorkspaceDatabase, _ turn: String, _ rows: [(id: String, role: DisplayItemRole)]
  )
    throws
  {
    _ = try db.insertTurn(
      Turn(
        id: turn, threadId: "t1", operationId: "op-\(turn)", nativeTurnId: "native-\(turn)",
        status: .terminal, submission: .acknowledged, outcome: .completed))
    for row in rows {
      _ = try db.upsertDisplayItem(
        threadId: "t1", turnId: turn, nativeItemId: row.id, role: row.role,
        type: row.role == .tool ? "taskList" : row.role == .user ? "userMessage" : "agentMessage",
        payload: ["text": .string(row.id)], provenance: .live)
    }
  }

  private func order(_ db: WorkspaceDatabase) throws -> [String] {
    try db.displayItems(threadId: "t1").map { $0.nativeItemId ?? "-" }
  }

  @Test func anUnmatchedLiveRowStaysAfterTheRowOfItsTurnBeforeIt() throws {
    let db = try seeded()
    defer { try? db.close() }
    try liveTurn(db, "one", [("u1", .user), ("tasks:t1", .tool), ("a1", .assistant)])
    try liveTurn(db, "two", [("u2", .user), ("a2", .assistant)])
    let history = [("u1", "user"), ("a1", "assistant"), ("u2", "user"), ("a2", "assistant")].map {
      snapshot($0.0, $0.1, $0.0)
    }
    for _ in 0..<2 {
      _ = try db.mergeSnapshotItems(threadId: "t1", items: history)
      #expect(try order(db) == ["u1", "tasks:t1", "a1", "u2", "a2"])
    }
  }

  @Test func twoUnmatchedLiveRowsInARowKeepTheirOrder() throws {
    let db = try seeded()
    defer { try? db.close() }
    try liveTurn(db, "one", [("u1", .user), ("x", .tool), ("y", .tool), ("a1", .assistant)])
    _ = try db.mergeSnapshotItems(
      threadId: "t1", items: [snapshot("u1", "user", "u1"), snapshot("a1", "assistant", "a1")])
    #expect(try order(db) == ["u1", "x", "y", "a1"])
  }

  @Test func aRowHistoryAddsDoesNotMoveALiveRowOfTheTurn() throws {
    let db = try seeded()
    defer { try? db.close() }
    try liveTurn(db, "one", [("u1", .user), ("x", .tool)])
    _ = try db.mergeSnapshotItems(
      threadId: "t1", items: [snapshot("u1", "user", "u1"), snapshot("a1", "assistant", "new")])
    #expect(try order(db) == ["u1", "x", "a1"])
  }

  /// A turn history does not hold yet stays after everything history brings, as before.
  @Test func anUnmatchedLiveRowWithNothingOfItsTurnBeforeItGoesLast() throws {
    let db = try seeded()
    defer { try? db.close() }
    try liveTurn(db, "one", [("u1", .user), ("a1", .assistant)])
    try liveTurn(db, "two", [("u2", .user), ("x", .tool)])
    _ = try db.mergeSnapshotItems(
      threadId: "t1",
      items: [
        snapshot("u1", "user", "u1"), snapshot("a1", "assistant", "a1"), snapshot("h1", "user", "elsewhere"),
      ])
    #expect(try order(db) == ["u1", "a1", "h1", "u2", "x"])
  }

  private func snapshot(_ id: String?, _ role: String, _ text: String) -> SnapshotItem {
    SnapshotItem(
      nativeItemId: id, role: role, type: role == "user" ? "userMessage" : "agentMessage",
      payload: ["text": .string(text)])
  }

  @Test func extendingImportedHistoryOnlySyncsTheNewRows() throws {
    let db = try seeded()
    defer { try? db.close() }
    var rows = [snapshot("u1", "user", "one"), snapshot("a1", "assistant", "two")]
    _ = try db.mergeSnapshotItems(threadId: "t1", items: rows)
    let before = try db.changes(after: 0).last?.seq ?? 0
    rows.append(snapshot("u2", "user", "three"))
    _ = try db.mergeSnapshotItems(threadId: "t1", items: rows, preservingImportedRows: true)
    let changes = try db.changes(after: before).filter { $0.table == "displayItems" }
    #expect(changes.map(\.op) == ["insert"])
    #expect(try order(db) == ["u1", "a1", "u2"])
    rows[1] = snapshot("a1", "assistant", "edited")
    let result = try db.mergeSnapshotItems(threadId: "t1", items: rows, preservingImportedRows: true)
    #expect(result == .init(updated: 1, skipped: 2))
    let edits = try db.changes(after: changes.last?.seq ?? 0).filter { $0.table == "displayItems" }
    #expect(edits.compactMap(\.column) == ["payload"])
  }

  @Test func emptyCacheTakesTheSnapshotInOrderAndASecondMergeChangesNothing() throws {
    let db = try seeded()
    let first = try db.mergeSnapshotItems(
      threadId: "t1",
      items: [snapshot("u1", "user", "earlier question"), snapshot("a1", "assistant", "answer")])
    #expect(first == .init(inserted: 2))
    let items = try db.displayItems(threadId: "t1")
    #expect(items.map(\.nativeItemId) == ["u1", "a1"])
    #expect(items.map(\.sequence) == [0, 1])
    #expect(items.allSatisfy { $0.provenance == .snapshot })
    let second = try db.mergeSnapshotItems(
      threadId: "t1",
      items: [snapshot("u1", "user", "earlier question"), snapshot("a1", "assistant", "answer (edited)")])
    #expect(second == .init(updated: 2))
    let after = try db.displayItems(threadId: "t1")
    #expect(after.map(\.id) == items.map(\.id))
    #expect(after[1].payload["text"]?.stringValue == "answer (edited)")
    try db.close()
  }

  /// D-238: Claude Code's history names the app's own message by a `uuid` the live row never had. The
  /// row is found by its text, takes the id, and a second merge finds it by that id; an assistant row
  /// is never matched by text alone.
  @Test func theAppsOwnMessageIsFoundUnderTheIdHistoryGivesIt() throws {
    let db = try seeded()
    let question = try db.upsertDisplayItem(
      threadId: "t1", turnId: nil, nativeItemId: nil, role: .user, type: "userMessage",
      payload: ["text": "question"], provenance: .live)
    let answer = try db.upsertDisplayItem(
      threadId: "t1", turnId: nil, nativeItemId: "msg_1#0", role: .assistant, type: "agentMessage",
      payload: ["text": "answer"], provenance: .live)
    let history = [snapshot("u1", "user", "question"), snapshot("msg_1#0", "assistant", "answer")]
    let first = try db.mergeSnapshotItems(threadId: "t1", items: history)
    #expect(first.inserted == 0)
    let rows = try db.displayItems(threadId: "t1")
    #expect(rows.map(\.id) == [question.id, answer.id])
    #expect(rows.map(\.nativeItemId) == ["u1", "msg_1#0"])
    #expect(try db.mergeSnapshotItems(threadId: "t1", items: history).inserted == 0)
    #expect(try db.displayItems(threadId: "t1").map(\.id) == [question.id, answer.id])

    let other = try db.mergeSnapshotItems(
      threadId: "t1", items: history + [snapshot("other", "assistant", "answer")])
    #expect(other.inserted == 1)
    try db.close()
  }

  @Test func liveItemsAreKeptMatchedByIdOrTextAndNeverDuplicated() throws {
    let db = try seeded()
    let liveUser = try db.upsertDisplayItem(
      threadId: "t1", turnId: nil, nativeItemId: nil, role: .user, type: "userMessage",
      payload: ["text": "hello there"], provenance: .live)
    let liveReply = try db.upsertDisplayItem(
      threadId: "t1", turnId: nil, nativeItemId: "a2", role: .assistant, type: "agentMessage",
      payload: ["text": "live reply"], provenance: .live)
    let inFlight = try db.upsertDisplayItem(
      threadId: "t1", turnId: nil, nativeItemId: nil, role: .user, type: "userMessage",
      payload: ["text": "still running"], provenance: .live)
    let stale = try db.upsertDisplayItem(
      threadId: "t1", turnId: nil, nativeItemId: "gone", role: .assistant, type: "agentMessage",
      payload: ["text": "no longer in history"], provenance: .snapshot)
    let summary = try db.mergeSnapshotItems(
      threadId: "t1",
      items: [
        snapshot("u0", "user", "earlier question"), snapshot("a0", "assistant", "earlier answer"),
        snapshot(nil, "user", "hello there"), snapshot("a2", "assistant", "live reply (native copy)"),
      ])
    #expect(summary == .init(inserted: 2, updated: 0, skipped: 2, removed: 1))
    let items = try db.displayItems(threadId: "t1")
    #expect(items.map(\.nativeItemId) == ["u0", "a0", nil, "a2", nil])
    #expect(items.map(\.id)[2...] == [liveUser.id, liveReply.id, inFlight.id][...])
    #expect(items[3].payload["text"]?.stringValue == "live reply")
    #expect(items.map(\.sequence) == [0, 1, 2, 3, 4])
    #expect(!items.contains { $0.id == stale.id })
    #expect(items.filter { Self.text($0) == "hello there" }.count == 1)
    try db.close()
  }

  @Test func openAgentCountCountsOnlyOpenAgentsOfTheTurn() throws {
    let db = try seeded()
    _ = try db.insertTurn(Turn(id: "ta", threadId: "t1", operationId: "op-a"))
    _ = try db.insertTurn(Turn(id: "tb", threadId: "t1", operationId: "op-b"))
    func item(_ turn: String, _ native: String, _ payload: JSONValue) throws -> String {
      try db.upsertDisplayItem(
        threadId: "t1", turnId: turn, nativeItemId: native, role: .tool, type: "toolUse",
        payload: payload, provenance: .live
      ).id
    }
    let a1 = try item("ta", "a1", ["agent": true, "status": "inProgress"])
    let a2 = try item("ta", "a2", ["agent": true, "status": "inProgress"])
    _ = try item("ta", "a3", ["agent": true, "status": "completed"])
    _ = try item("ta", "a4", ["status": "inProgress"])
    _ = try item("tb", "b1", ["agent": true, "status": "inProgress"])
    #expect(try db.openAgentCount(threadId: "t1", turnId: "ta") == 2)
    #expect(try db.openAgentCount(threadId: "t1", turnId: "tb") == 1)
    _ = try db.updateTurn(id: "ta") { $0.openWork = 2 }
    _ = try db.updateTurn(id: "tb") { $0.openWork = 0 }
    #expect(try db.openAgentItemIds(threadId: nil) == ["t1": [a1, a2]])
    #expect(try db.openAgentItemIds(threadId: "t1") == ["t1": [a1, a2]])
    #expect(try db.openAgentItemIds(threadId: "other").isEmpty)
    try db.close()
  }

  private static func text(_ item: DisplayItem) -> String? { item.payload["text"]?.stringValue }
}
