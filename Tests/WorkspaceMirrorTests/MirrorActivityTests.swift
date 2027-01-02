import Foundation
import Testing
import WorkspaceProtocol
import WorkspaceSync

@testable import WorkspaceMirror

/// `Tests/Fixtures/sync/attention.json`, which `ActivityQueryTests` (the Mac's Postgres query) and the
/// protocol tests also read. Its rows are applied as the hub would serve them: one insert per row,
/// connections, threads, turns, then requests.
struct AttentionFixture: Decodable {
  struct Expected: Decodable {
    var bands: [String: String]
    var order: [String]
  }
  var connections: [JSONValue]
  var threads: [JSONValue]
  var turns: [JSONValue]
  var runtimeRequests: [JSONValue]
  var backgroundTasks: [JSONValue]
  var expected: Expected

  static func load(file: StaticString = #filePath) throws -> AttentionFixture {
    let url = URL(fileURLWithPath: "\(file)")
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sync/attention.json")
    return try JSONCoding.decoder.decode(AttentionFixture.self, from: Data(contentsOf: url))
  }

  var inserts: [StoredChange] {
    let tables: [(String, [JSONValue])] = [
      ("connections", connections), ("threads", threads), ("turns", turns),
      ("runtimeRequests", runtimeRequests), ("backgroundTasks", backgroundTasks),
    ]
    return tables.flatMap { table, rows in
      rows.map { row in change(table, row["id"]?.stringValue ?? "", "insert", value: row) }
    }
  }

  func store() throws -> MirrorStore {
    let store = try MirrorStore.inMemory()
    let batch = try store.apply(inserts)
    #expect(batch.skipped == 0)
    #expect(batch.undecodableRows == 0)
    return store
  }
}

/// The fixture's band name for a state (approve and reply were "needs input", failed and finished
/// "unread"; the fixture has no read failure).
private func fixtureBandName(_ state: ThreadState) -> String {
  switch state {
  case .approve, .reply: "needsInput"
  case .failed, .finished: "unread"
  case .working: "working"
  case .quiet: "quiet"
  }
}

/// The fixture's pinned-first `order`, stably re-sorted by state and then pin (decision 5): inside one
/// (state, pin) group the fixture's activity-and-id order still decides.
private func fixtureStateOrder(_ order: [String], threads: [ConversationThread]) -> [String] {
  let byId = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) })
  return order.enumerated().sorted { lhs, rhs in
    let (l, r) = (byId[lhs.element]!, byId[rhs.element]!)
    let (ls, rs) = (Attention.state(of: l), Attention.state(of: r))
    if ls != rs { return ls < rs }
    if l.pinned != r.pinned { return l.pinned }
    return lhs.offset < rhs.offset
  }.map(\.element)
}

private func requestRow(
  _ id: String, thread: String, kind: RuntimeRequestKind, state: RuntimeRequestState = .pending
) throws -> JSONValue {
  try JSONValue(
    encoding: RuntimeRequest(
      id: id, nativeRequestId: "n-\(id)", threadId: thread, adapterGeneration: 1, kind: kind, state: state,
      payload: [:], createdAt: "2026-10-31T13:00:00Z", updatedAt: "2026-10-31T13:00:00Z"))
}

/// One case of `Tests/Fixtures/sidebar/plan-progress.json`, as the rows it stands for: the turn before (only
/// where it left a plan), the latest turn, and their plans.
private struct PlanCase: Decodable {
  var name: String
  var status: TurnStatus
  var expected: PlanProgress?
  var list: [[String]]?
  var earlier: [[String]]?
  /// The plan of a turn before `earlier`'s.
  var older: [[String]]?
  /// The turn of `earlier` is gone, and its plan is left in the thread.
  var earlierDeleted: Bool?
  var subAgent: [[String]]?

  static func load(file: StaticString = #filePath) throws -> [PlanCase] {
    struct File: Decodable { var cases: [PlanCase] }
    let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sidebar/plan-progress.json")
    return try JSONCoding.decoder.decode(File.self, from: Data(contentsOf: url)).cases
  }

  var turns: [Turn] {
    func turn(_ id: String, _ status: TurnStatus, _ hour: Int) -> Turn {
      let at = "2026-10-31T1\(hour):00:00Z"
      return Turn(
        id: "\(id)-\(name)", threadId: name, operationId: "op-\(id)-\(name)", status: status,
        submission: .acknowledged, outcome: status == .terminal ? .completed : nil, createdAt: at,
        updatedAt: at)
    }
    return (older == nil ? [] : [turn("oldest", .terminal, 0)])
      + (earlier == nil ? [] : [turn("old", .terminal, 1)]) + [turn("new", status, 2)]
  }

  /// The turn's plan written twice, so that the last one counts, and the sub-agent's after it.
  var items: [DisplayItem] {
    func item(
      _ id: String, _ turn: String, _ sequence: Int, _ steps: [[String]], parent: String? = nil
    ) -> DisplayItem {
      let list = TaskList(steps: steps.map { .init(text: $0[0], status: TaskList.status($0[1])) })
      var payload = list.payload.objectValue ?? [:]
      if let parent { payload["parentNativeItemId"] = .string(parent) }
      return DisplayItem(
        id: "\(id)-\(name)", threadId: name, turnId: "\(turn)-\(name)",
        nativeItemId: TaskList.nativeItemId(turn: "\(id)-\(name)"),
        role: .tool,
        type: TaskList.itemType, payload: .object(payload), sequence: sequence, provenance: .live)
    }
    var items: [DisplayItem] = []
    if let older { items.append(item("older", "oldest", 0, older)) }
    if let earlier { items.append(item("earlier", "old", 1, earlier)) }
    if let list {
      items.append(
        item("first", "new", 2, [["Another", "completed"], ["Thing", "inProgress"], ["Last", "pending"]]))
      items.append(item("list", "new", 3, list))
    }
    if let subAgent { items.append(item("agents", "new", 4, subAgent, parent: "call")) }
    return items
  }

  var deletedTurn: String? { earlierDeleted == true ? "old-\(name)" : nil }
}

@Suite struct MirrorActivityTests {
  @Test func planProgressFollowsTheFixture() throws {
    let connection = Connection(id: "c1", kind: .codex, label: "Codex", target: "/usr/local/bin/codex")
    var rows = [change("connections", "c1", "insert", value: try JSONValue(encoding: connection))]
    let cases = try PlanCase.load()
    for one in cases {
      let thread = ConversationThread(
        id: one.name, connectionId: "c1", nativeThreadId: "n-\(one.name)", title: one.name, context: "/tmp/p",
        createdAt: "2026-10-31T09:00:00Z", updatedAt: "2026-10-31T09:00:00Z")
      rows.append(change("threads", thread.id, "insert", value: try JSONValue(encoding: thread)))
      for turn in one.turns {
        rows.append(change("turns", turn.id, "insert", value: try JSONValue(encoding: turn)))
      }
      for item in one.items {
        rows.append(change("displayItems", item.id, "insert", value: try JSONValue(encoding: item)))
      }
      if let turn = one.deletedTurn { rows.append(change("turns", turn, "delete")) }
    }
    let store = try MirrorStore.inMemory()
    let batch = try store.apply(rows)
    #expect(batch.skipped == 0 && batch.undecodableRows == 0)
    let threads = try store.threads(includeArchived: false, connectionId: nil, query: nil)
    let listed = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) })
    for one in cases {
      #expect(try store.thread(id: one.name)?.activity?.planProgress == one.expected, "\(one.name)")
      #expect(listed[one.name]?.activity?.planProgress == one.expected, "\(one.name), listed")
    }
  }

  /// The list shows a plan, so a change to one is a change to its thread; other items are not.
  @Test func aChangedPlanTouchesItsThread() throws {
    let store = try MirrorStore.inMemory()
    let one = try #require(try PlanCase.load().first { $0.name == "three-of-five" })
    let connection = Connection(id: "c1", kind: .codex, label: "Codex", target: "/usr/local/bin/codex")
    let thread = ConversationThread(
      id: one.name, connectionId: "c1", nativeThreadId: "n1", title: "One", context: "/tmp/p",
      createdAt: "2026-10-31T09:00:00Z", updatedAt: "2026-10-31T09:00:00Z")
    var rows = [
      change("connections", "c1", "insert", value: try JSONValue(encoding: connection)),
      change("threads", thread.id, "insert", value: try JSONValue(encoding: thread)),
    ]
    for turn in one.turns {
      rows.append(change("turns", turn.id, "insert", value: try JSONValue(encoding: turn)))
    }
    _ = try store.apply(rows)
    let plan = try #require(one.items.last)
    let synced = try store.apply([
      change("displayItems", plan.id, "insert", value: try JSONValue(encoding: plan))
    ])
    #expect(synced.touchedThreadIds == [one.name])
    var said = plan
    (said.id, said.nativeItemId, said.type, said.role) = ("said", "n-said", "agentMessage", .assistant)
    said.sequence = 9
    said.payload = ["type": "agentMessage", "text": "Hello."]
    let message = try store.apply([
      change("displayItems", said.id, "insert", value: try JSONValue(encoding: said))
    ])
    #expect(message.touchedThreadIds.isEmpty && message.touchedItems.count == 1)
  }

  /// The same computation `ActivityQueryTests` checks the Postgres query against, so both stores agree
  /// value for value, not only on bands.
  @Test func activityMatchesTheFixtureValueForValue() throws {
    let fixture = try AttentionFixture.load()
    let store = try fixture.store()
    let threads = try store.threads(includeArchived: true, connectionId: nil, query: nil)
    #expect(threads.count == fixture.threads.count)
    #expect(threads.allSatisfy { $0.activity != nil })
    for thread in threads {
      #expect(
        fixtureBandName(Attention.state(of: thread)) == fixture.expected.bands[thread.id], "\(thread.id)")
    }
    #expect(
      Attention.ordered(threads).map(\.id) == fixtureStateOrder(fixture.expected.order, threads: threads))
    for thread in threads { #expect(try store.thread(id: thread.id)?.activity == thread.activity) }
    let turns = try fixture.turns.map { try $0.decode(Turn.self) }
    let requests = try fixture.runtimeRequests.map { try $0.decode(RuntimeRequest.self) }
    let tasks = try fixture.backgroundTasks.map { try $0.decode(BackgroundTask.self) }
    for row in fixture.threads {
      let thread = try row.decode(ConversationThread.self)
      let latest = turns.filter { $0.threadId == thread.id }.max {
        ($0.createdAt, $0.id) < ($1.createdAt, $1.id)
      }
      let own = requests.filter { $0.threadId == thread.id }
      let stamps = [thread.createdAt] + [latest?.updatedAt].compactMap { $0 } + own.map(\.updatedAt)
      let expected = ThreadActivity(
        latestTurnId: latest?.id, latestTurnStatus: latest?.status, latestTurnOutcome: latest?.outcome,
        pendingRequests: own.filter { $0.state == .pending }.count,
        pendingApprovals: own.filter { $0.state == .pending && $0.kind.isApproval }.count,
        openWork: turns.filter { $0.threadId == thread.id }.reduce(0) { $0 + $1.openWork },
        runningTasks: tasks.filter {
          $0.threadId == thread.id && ($0.status == "running" || $0.status == "stopping")
        }.count,
        lastActivityAt: stamps.max()!)
      #expect(try store.thread(id: thread.id)?.activity == expected, "\(thread.id)")
    }
    let count = fixture.expected.bands.values.filter { $0 == "needsInput" || $0 == "unread" }.count
    #expect(try store.needsYouCount() == count)
    #expect(try MirrorStore.inMemory().needsYouCount() == 0)
  }

  @Test func tasksAreCountedAndNeverChangeAState() throws {
    let store = try AttentionFixture.load().store()
    func thread() throws -> ConversationThread { try #require(try store.thread(id: "t-task-running")) }
    #expect(try thread().activity?.runningTasks == 1 && thread().activity?.failedTasks == 0)
    #expect(Attention.state(of: try thread()) == .quiet)
    _ = try store.apply([
      change("backgroundTasks", "bt-1", "update", column: "status", value: "failed"),
      change("backgroundTasks", "bt-1", "update", column: "endReason", value: "exited"),
      change("backgroundTasks", "bt-1", "update", column: "endedAt", value: "2026-10-31T06:00:00Z"),
    ])
    #expect(try thread().activity?.runningTasks == 0 && thread().activity?.failedTasks == 1)
    #expect(Attention.state(of: try thread()) == .quiet)
    _ = try store.apply([
      change("threads", "t-task-running", "update", column: "tasksSeenAt", value: "2026-10-31T06:00:00Z")
    ])
    #expect(try thread().activity?.failedTasks == 0)
    _ = try store.apply([
      change("backgroundTasks", "bt-1", "update", column: "status", value: "lost"),
      change("backgroundTasks", "bt-1", "update", column: "endReason", value: "coordinatorRestarted"),
      change("threads", "t-task-running", "update", column: "tasksSeenAt", value: .null),
    ])
    #expect(try thread().activity?.failedTasks == 0)
    _ = try store.apply([change("backgroundTasks", "bt-1", "update", column: "endReason", value: "vanished")])
    #expect(try thread().activity?.failedTasks == 1)
  }

  @Test func tasksAreReadOpenFirstByStartAndEndedOnlyIfRecent() throws {
    let store = try AttentionFixture.load().store()
    func row(_ id: String, startedAt: String, endedAt: String) throws -> JSONValue {
      try JSONValue(
        encoding: BackgroundTask(
          id: id, threadId: "t-task-running", runtime: "claude", nativeId: "native-\(id)",
          status: "completed", endReason: "exited", startedAt: startedAt, endedAt: endedAt,
          updatedAt: endedAt))
    }
    _ = try store.apply([
      change(
        "backgroundTasks", "bt-2", "insert",
        value: try row("bt-2", startedAt: "2026-10-31T05:20:00Z", endedAt: "2026-10-31T06:00:00Z")),
      change(
        "backgroundTasks", "bt-3", "insert",
        value: try row("bt-3", startedAt: "2026-10-30T04:00:00Z", endedAt: "2026-10-30T05:00:00Z")),
    ])
    let rows = try store.backgroundTasks(threadId: "t-task-running", endedSince: "2026-10-30T06:00:00Z")
    #expect(rows.map(\.id) == ["bt-1", "bt-2"])
    #expect(try store.backgroundTask(id: "bt-3")?.endedAt == "2026-10-30T05:00:00Z")
    #expect(try store.backgroundTasks(threadId: "t-working", endedSince: "").isEmpty)
  }

  /// Tasks that started together are ordered by id, and one that ended exactly at the window's start
  /// is still in it.
  @Test func tasksStartedTogetherOrderByIdAndTheWindowIncludesItsEdge() throws {
    let store = try AttentionFixture.load().store()
    func row(_ id: String, endedAt: String) throws -> JSONValue {
      try JSONValue(
        encoding: BackgroundTask(
          id: id, threadId: "t-working", runtime: "claude", nativeId: "native-\(id)",
          status: "completed", endReason: "exited", startedAt: "2026-10-31T05:00:00.000Z",
          endedAt: endedAt, updatedAt: endedAt))
    }
    _ = try store.apply([
      change(
        "backgroundTasks", "bt-b", "insert", value: try row("bt-b", endedAt: "2026-10-31T06:00:00.000Z")),
      change(
        "backgroundTasks", "bt-a", "insert", value: try row("bt-a", endedAt: "2026-10-31T06:00:00.000Z")),
      change(
        "backgroundTasks", "bt-c", "insert", value: try row("bt-c", endedAt: "2026-10-31T05:59:59.999Z")),
    ])
    let rows = try store.backgroundTasks(threadId: "t-working", endedSince: "2026-10-31T06:00:00.000Z")
    #expect(rows.map(\.id) == ["bt-a", "bt-b"])
  }

  @Test func pendingApprovalsCountOnlyPendingApprovalKinds() throws {
    let store = try AttentionFixture.load().store()
    func activity() throws -> ThreadActivity? { try store.thread(id: "t-working")?.activity }
    _ = try store.apply([
      change(
        "runtimeRequests", "r-cmd", "insert",
        value: try requestRow("r-cmd", thread: "t-working", kind: .commandApproval)),
      change(
        "runtimeRequests", "r-ask", "insert",
        value: try requestRow("r-ask", thread: "t-working", kind: .userQuestion)),
    ])
    #expect(try activity()?.pendingRequests == 2 && activity()?.pendingApprovals == 1)
    _ = try store.apply([
      change(
        "runtimeRequests", "r-done", "insert",
        value: try requestRow("r-done", thread: "t-working", kind: .fileChangeApproval, state: .resolved)),
      change(
        "runtimeRequests", "r-tool", "insert",
        value: try requestRow("r-tool", thread: "t-working", kind: .toolPermission)),
      change(
        "runtimeRequests", "r-file", "insert",
        value: try requestRow("r-file", thread: "t-working", kind: .fileChangeApproval)),
    ])
    let after = try activity()
    #expect(after?.pendingRequests == 4 && after?.pendingApprovals == 3)
    let listed = try store.threads(includeArchived: true, connectionId: nil, query: nil).first {
      $0.id == "t-working"
    }
    #expect(listed?.activity == after)
    #expect(listed.map(Attention.state(of:)) == .approve)
  }

  @Test func openWorkIsSummedOverTheThreadsTurns() throws {
    let store = try AttentionFixture.load().store()
    func openWork(_ thread: String) throws -> Int? { try store.thread(id: thread)?.activity?.openWork }
    let before = try openWork("t-working")
    #expect(before == 0)
    let rows = try [("ow-a", 2), ("ow-b", 0), ("ow-c", 1)].map { id, n in
      var turn = Turn(
        id: id, threadId: "t-working", operationId: "op-\(id)", status: .terminal, outcome: .completed,
        createdAt: "2026-11-01T09:0\(n):00Z", updatedAt: "2026-11-01T09:0\(n):00Z")
      turn.openWork = n
      return change("turns", id, "insert", value: try JSONValue(encoding: turn))
    }
    _ = try store.apply(rows)
    #expect(try openWork("t-working") == 3)
    let listed = try store.threads(includeArchived: true, connectionId: nil, query: nil).first {
      $0.id == "t-working"
    }
    #expect(listed?.activity?.openWork == 3)
    #expect(try openWork("t-no-turns") == 0)
  }

  @Test func threadsFilterByEnvironment() throws {
    let fixture = try AttentionFixture.load()
    let store = try fixture.store()
    _ = try store.apply([
      change("environments", "p1", "insert", value: environmentJSON("p1")),
      change("threads", "t-working", "update", column: "environmentId", value: "p1"),
    ])
    #expect(
      try store.threads(includeArchived: true, connectionId: nil, query: nil, environmentId: "p1").map(\.id)
        == [
          "t-working"
        ])
  }
}

func environmentJSON(_ id: String, name: String = "", created: String = "2026-10-31T05:00:00Z") -> JSONValue {
  [
    "id": .string(id), "name": .string(name), "manual": false, "createdAt": .string(created),
    "updatedAt": .string(created),
  ]
}

func folderJSON(
  _ id: String, environmentId: String, path: String, created: String = "2026-10-31T05:00:00Z"
)
  -> JSONValue
{
  [
    "id": .string(id), "environmentId": .string(environmentId), "path": .string(path),
    "createdAt": .string(created),
  ]
}

extension JSONValue {
  func decode<T: Decodable>(_ type: T.Type) throws -> T {
    try JSONCoding.decoder.decode(T.self, from: try JSONCoding.encoder.encode(self))
  }
}
