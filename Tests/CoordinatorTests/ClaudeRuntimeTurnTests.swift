import Foundation
import NIOTransport
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

/// The Claude Code recordings (`Tests/ClaudeAdapterTests/Fixtures/*.jsonl`) replayed by the fake through a
/// real `ClaudeAdapter` and the coordinator's store: the turn rows, their origins and open work, the agent
/// rows, Stop with agents open, and the sends that meet a wake-up or would restart Claude Code (D-263 and
/// the change that amends it).
@Suite(.serialized) struct ClaudeRuntimeTurnTests {
  private static let fakeClaude =
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("ClaudeAdapterTests/Fixtures/fake-claude.py").path

  private static let parallelFirst = "toolu_015sKCn4PL39cMsFcm6hHKj7"
  private static let parallelSecond = "toolu_01FE3VwFN3RiarcpMYMjBrLh"
  private static let stoppedAgent = "toolu_01JTjyVjAARdFodXgKQmjMux"
  /// The `task-notification` user frame of `task-ends-during-turn.jsonl` (line 34).
  private static let taskEndsNotification = "35018358-023a-437f-b194-0156857061a3"

  struct Rig {
    let h: Harness
    let thread: ConversationThread
    let log: String

    static func start(environment: [String: String] = [:]) async throws -> Rig {
      let base = NSTemporaryDirectory() + "b4r-\(UUID().uuidString.prefix(8))"
      try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
      let log = base + "/fake-claude.log"
      let h = try await Harness.start(
        extraEnvironment: ["FAKE_CLAUDE_LOG": log].merging(environment) { $1 })
      let claude = try await h.client.request(
        ConnectionAdd.self,
        ConnectionAdd.Params(kind: .claude, label: "Fake Claude", executablePath: fakeClaude),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
      ).connection
      return Rig(h: h, thread: try await h.newThread(claude), log: log)
    }

    func send(_ text: String, allowRestart: Bool? = nil) async throws -> Turn {
      try await h.send(thread, text, allowRestart: allowRestart)
    }

    /// A send through `turnSend`, with the whole result (a steered send names its item).
    func sendDuringTurn(_ text: String) async throws -> TurnSend.Result {
      try await h.client.request(
        TurnSend.self, TurnSend.Params(threadId: thread.id, text: text),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(60)))
    }

    func finished(_ turn: Turn) async throws {
      try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    }

    func turns() async throws -> [Turn] { try await h.read(thread).turns }
    func items() async throws -> [DisplayItem] { try await h.read(thread).items }

    /// The thread's published turn events, in order.
    func turnEvents() async -> [AdapterEvent] {
      await h.events.events.map(\.event).filter { $0.threadId == thread.id && $0.payload["turn"] != nil }
    }

    /// The open-work values published for `turnId`, each change once, from the first above zero on.
    func openWorkSeries(_ turnId: String) async -> [Int] {
      ClaudeRuntimeTurnTests.openWorkSeries(turnId, in: await h.events.events.map(\.event))
    }

    /// The most turns unfinished at once, after each published turn event in order.
    func mostUnfinishedAtOnce() async -> Int {
      ClaudeRuntimeTurnTests.mostUnfinishedAtOnce(thread.id, in: await h.events.events.map(\.event))
    }

    func launches() throws -> Int {
      let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
      return try text.split(separator: "\n").filter {
        try JSONDecoder().decode([String: JSONValue].self, from: Data($0.utf8))["argv"] != nil
      }.count
    }

    /// The permission mode the fake was in when it read each user message, by its text.
    func userModes() throws -> [String: String] {
      let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
      var modes: [String: String] = [:]
      for line in text.split(separator: "\n") {
        let value = try JSONDecoder().decode([String: JSONValue].self, from: Data(line.utf8))
        if let user = value["user"]?.stringValue { modes[user] = value["mode"]?.stringValue }
      }
      return modes
    }

    /// The thread's permission, as the next send reads it.
    func setPermission(_ id: String) async throws {
      _ = try await h.client.request(
        ThreadUpdate.self, ThreadUpdate.Params(threadId: thread.id, permission: id),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    }
  }

  private static func text(_ item: DisplayItem) -> String { item.payload["text"]?.stringValue ?? "" }

  /// The most turns of `threadId` unfinished at once, after each of its published turn events in order.
  static func mostUnfinishedAtOnce(_ threadId: String, in events: [AdapterEvent]) -> Int {
    var status: [String: String] = [:]
    var most = 0
    for event in events where event.threadId == threadId {
      guard let id = event.turnId, let value = event.payload["turn"]?["status"]?.stringValue else { continue }
      status[id] = value
      most = max(most, status.values.filter { $0 != TurnStatus.terminal.rawValue }.count)
    }
    return most
  }

  /// The open-work values published for `turnId` in `events`, each change once, from the first above zero on.
  static func openWorkSeries(_ turnId: String, in events: [AdapterEvent]) -> [Int] {
    var series: [Int] = []
    for event in events where event.turnId == turnId {
      guard let open = event.payload["turn"]?["openWork"]?.numberValue.map({ Int($0) }) else { continue }
      if series.last != open { series.append(open) }
    }
    return Array(series.drop { $0 == 0 })
  }

  @Test func theParallelRecordingMakesThreeTurnsAndCountsItsAgents() async throws {
    let rig = try await Rig.start()
    let first = try await rig.send("replay subagent-background-parallel.jsonl")
    let thread = rig.thread.id
    _ = await rig.h.events.until { events in
      events.filter { $0.kind == .turnFinished && $0.threadId == thread }.count >= 3
    }
    let turns = try await rig.turns()
    #expect(turns.count == 3)
    #expect(turns.first { $0.id == first.id }?.origin == nil)
    #expect(turns.filter { $0.id != first.id }.map(\.origin) == ["task-notification", "task-notification"])
    #expect(turns.allSatisfy { $0.status == .terminal && $0.outcome == .completed })
    let items = try await rig.items()
    for agent in [Self.parallelFirst, Self.parallelSecond] {
      let row = try #require(items.first { $0.nativeItemId == agent })
      #expect(row.turnId == first.id)
      #expect(row.payload["agent"]?.boolValue == true)
      #expect(row.payload["status"]?.stringValue == "completed")
    }
    let children = items.filter { $0.payload["parentNativeItemId"] != nil }
    #expect(children.count >= 4)
    for child in children {
      let parent = child.payload["parentNativeItemId"]?.stringValue
      #expect(parent == Self.parallelFirst || parent == Self.parallelSecond, "\(child.nativeItemId ?? "")")
      #expect(child.turnId == first.id, "\(child.nativeItemId ?? "")")
    }
    #expect(await rig.openWorkSeries(first.id) == [1, 2, 1, 0])
    #expect(try await rig.h.coordinator.database.activeTurn(threadId: thread) == nil)
    #expect(await rig.mostUnfinishedAtOnce() == 1)
    await rig.h.stop()
  }

  @Test func theStoppedRecordingEndsStoppedWithNoTurnActive() async throws {
    let rig = try await Rig.start()
    let first = try await rig.send("replay subagent-background-stopped.jsonl pause 43")
    try await rig.finished(first)
    _ = try await rig.h.client.request(
      TurnInterrupt.self, TurnInterrupt.Params(threadId: rig.thread.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    let turnId = first.id
    _ = await rig.h.events.until { Self.openWorkSeries(turnId, in: $0) == [1, 0] }
    #expect(await rig.openWorkSeries(turnId) == [1, 0])
    let agent = try #require(try await rig.items().first { $0.nativeItemId == Self.stoppedAgent })
    #expect(agent.payload["status"]?.stringValue == "stopped")
    #expect(agent.turnId == first.id)
    let turns = try await rig.turns()
    #expect(turns.count == 1)
    #expect(turns.first?.openWork == 0)
    #expect(turns.first?.outcome == .completed)
    #expect(try await rig.h.coordinator.database.activeTurn(threadId: rig.thread.id) == nil)
    await rig.h.stop()
  }

  @Test func theShellWakeRecordingMakesOneRuntimeTurn() async throws {
    let rig = try await Rig.start()
    _ = try await rig.send("replay background-shell-wake.jsonl")
    let thread = rig.thread.id
    _ = await rig.h.events.until { events in
      events.filter { $0.kind == .turnFinished && $0.threadId == thread }.count >= 2
    }
    let turns = try await rig.turns()
    #expect(turns.count == 2)
    #expect(turns.map(\.origin) == [nil, "task-notification"])
    #expect(turns.allSatisfy { $0.status == .terminal && $0.outcome == .completed })
    // The shell is a task row, never open work (the background tasks decision): the first turn's count
    // stays zero, and the step that launched it is closed with the task's id.
    let first = turns[0].id
    let opens = await rig.turnEvents().filter { $0.payload["turn"]?["id"]?.stringValue == first }
      .compactMap { $0.payload["turn"]?["openWork"]?.numberValue }
    #expect(!opens.isEmpty)
    #expect(opens.allSatisfy { $0 == 0 })
    #expect(turns.allSatisfy { $0.openWork == 0 })
    let task = try #require(try await rig.h.read(rig.thread).backgroundTasks.first)
    let items = try await rig.items()
    let shell = try #require(items.first { $0.id == task.displayItemId })
    #expect(shell.turnId == first)
    #expect(shell.payload["backgroundTaskId"]?.stringValue == task.id)
    #expect(shell.payload["status"]?.stringValue == "completed")
    #expect(await rig.mostUnfinishedAtOnce() == 1)
    await rig.h.stop()
  }

  @Test func aSendThatMeetsAWakeUpMakesNoRuntimeRow() async throws {
    let rig = try await Rig.start()
    let first = try await rig.send("replay send-meets-wake.jsonl pause 22")
    try await rig.finished(first)
    let second = try await rig.send("Reply with exactly the single word BLUE")
    try await rig.finished(second)
    let turns = try await rig.turns()
    #expect(turns.map(\.id) == [first.id, second.id])
    #expect(turns.allSatisfy { $0.origin == nil && $0.outcome == .completed })
    let items = try await rig.items()
    let wake = try #require(items.first { Self.text($0).hasPrefix("The background command (`sleep 7") })
    let answer = try #require(items.first { $0.type == "agentMessage" && Self.text($0) == "BLUE" })
    #expect(wake.turnId == second.id)
    #expect(answer.turnId == second.id)
    // Running through the wake-up's result (line 36): its one finish comes after the answer.
    let events = await rig.h.events.events.map(\.event).filter { $0.threadId == rig.thread.id }
    let finishes = events.indices.filter {
      events[$0].kind == .turnFinished && events[$0].turnId == second.id
    }
    let answered = try #require(
      events.firstIndex { $0.kind == .messageCompleted && $0.payload["item"]?["text"]?.stringValue == "BLUE" }
    )
    #expect(finishes.count == 1)
    #expect(finishes.allSatisfy { $0 > answered })
    #expect(await rig.mostUnfinishedAtOnce() == 1)
    await rig.h.stop()
  }

  @Test func aTaskThatEndsDuringATurnMakesNoRuntimeRow() async throws {
    let rig = try await Rig.start()
    let first = try await rig.send("replay task-ends-during-turn.jsonl pause 19")
    try await rig.finished(first)
    let second = try await rig.send("Run this exact command with the Bash tool")
    try await rig.finished(second)
    let turns = try await rig.turns()
    #expect(turns.map(\.id) == [first.id, second.id])
    #expect(turns.allSatisfy { $0.origin == nil && $0.status == .terminal })
    let items = try await rig.items()
    #expect(!items.contains { $0.nativeItemId == Self.taskEndsNotification })
    #expect(!items.contains { Self.text($0).contains("<task-notification>") })
    #expect(
      items.contains { $0.type == "agentMessage" && Self.text($0) == "GREEN" && $0.turnId == second.id })
    #expect(await rig.mostUnfinishedAtOnce() == 1)
    await rig.h.stop()
  }

  @Test func aSendDuringOpenWorkWithNoTurnIsAccepted() async throws {
    let rig = try await Rig.start()
    let first = try await rig.send("replay subagent-background-parallel.jsonl pause 30")
    try await rig.finished(first)
    let firstId = first.id
    _ = await rig.h.events.until { events in
      events.contains { $0.turnId == firstId && $0.payload["turn"]?["openWork"]?.numberValue == 2 }
    }
    let second = try await rig.send("and then")
    #expect(second.id != first.id)
    #expect(try await rig.turns().contains { $0.id == second.id && $0.origin == nil })
    // The rest of the recording (lines 30–79): both wake-ups are folded into the send, which the recording
    // never answers (it has no owner message after line 2), so the send's turn is still running at the end.
    let thread = rig.thread.id
    _ = try await rig.h.events.waitFor {
      $0.kind == .messageCompleted && $0.threadId == thread
        && $0.payload["item"]?["text"]?.stringValue?.hasPrefix("Both agents finished") == true
    }
    #expect(await rig.openWorkSeries(first.id) == [1, 2, 1, 0])
    let turns = try await rig.turns()
    #expect(turns.map(\.id) == [first.id, second.id])
    #expect(turns.last?.status != .terminal)
    #expect(await rig.mostUnfinishedAtOnce() == 1)
    await rig.h.stop()
  }

  /// A send only a restart can serve is refused, with what it would end, until it carries the owner's
  /// consent; the consented restart closes the open agents `stopped` and the first turn's open work ends.
  @Test func aRestartingSendNeedsConsent() async throws {
    // A process that ignores the allow flag cannot switch into bypass live: a send in it restarts it.
    let rig = try await Rig.start(environment: ["FAKE_CLAUDE_IGNORE_ALLOW_FLAG": "1"])
    let first = try await rig.send("replay subagent-background-parallel.jsonl pause 30")
    try await rig.finished(first)
    let firstId = first.id
    _ = await rig.h.events.until { events in
      events.contains { $0.turnId == firstId && $0.payload["turn"]?["openWork"]?.numberValue == 2 }
    }
    let launches = try rig.launches()
    #expect(launches == 1)
    let turnsBefore = try await rig.turns().count
    let usersBefore = try await rig.items().filter { $0.role == .user }.count
    // A send in bypass permissions would restart Claude Code.
    try await rig.setPermission("bypassPermissions")
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.send("look elsewhere")
    }
    #expect(refused?.code == .protocolInvalid)
    #expect(refused?.details?["reason"]?.stringValue == "restart_required")
    #expect(refused?.details?["openWork"]?.numberValue == 2)
    #expect(try await rig.turns().count == turnsBefore)
    #expect(try await rig.items().filter { $0.role == .user }.count == usersBefore)
    #expect(try rig.launches() == launches)
    let second = try await rig.send("look elsewhere", allowRestart: true)
    #expect(second.id != firstId)
    #expect(try await rig.turns().count == turnsBefore + 1)
    #expect(try rig.launches() == 2)
    _ = await rig.h.events.until { events in
      events.contains { $0.turnId == firstId && $0.payload["turn"]?["openWork"]?.numberValue == 0 }
    }
    #expect(await rig.openWorkSeries(firstId).last == 0)
    let agents = try await rig.items().filter {
      $0.nativeItemId == Self.parallelFirst || $0.nativeItemId == Self.parallelSecond
    }
    #expect(agents.count == 2)
    #expect(agents.allSatisfy { $0.payload["status"]?.stringValue == "stopped" })
    await rig.h.stop()
  }

  /// Bypass that Claude Code restricts (`bypass_restricted`) is reported to the owner and never
  /// restarted for, consent or not; the refused send writes nothing, and the thread keeps the permission
  /// the owner chose (it is theirs to change), while the process stays in the mode it had.
  @Test func aRestrictedBypassIsReportedAndWritesNothing() async throws {
    let rig = try await Rig.start(environment: ["FAKE_CLAUDE_BYPASS": "restricted"])
    try await rig.setPermission("acceptEdits")
    let first = try await rig.send("hello")
    try await rig.finished(first)
    let turnsBefore = try await rig.turns().count
    let usersBefore = try await rig.items().filter { $0.role == .user }.count
    try await rig.setPermission("bypassPermissions")
    for consent in [nil, true] as [Bool?] {
      let refused = await #expect(throws: WorkspaceError.self) {
        _ = try await rig.send("look elsewhere", allowRestart: consent)
      }
      #expect(refused?.code == .unsupportedCapability)
      #expect(refused?.details?["reason"]?.stringValue == "bypass_unavailable")
      #expect(refused?.details?["errorCode"]?.stringValue == "bypass_restricted")
    }
    #expect(try await rig.turns().count == turnsBefore)
    #expect(try await rig.items().filter { $0.role == .user }.count == usersBefore)
    #expect(try rig.launches() == 1)
    #expect(try await rig.h.read(rig.thread).thread.permission == "bypassPermissions")
    try await rig.setPermission("acceptEdits")
    let after = try await rig.send("back")
    try await rig.finished(after)
    #expect(try rig.launches() == 1)
    #expect(try rig.userModes()["back"] == "acceptEdits")
    await rig.h.stop()
  }

  /// The second owner message of the steer recordings (`docs/verification/2026-12-10-mid-turn-send-recordings.md`).
  private static let banana = "Also say the word banana at the end."

  /// The finishes published for `turnId`.
  private static func finishes(_ turnId: String, in events: [AdapterEvent]) -> Int {
    events.filter { $0.kind == .turnFinished && $0.turnId == turnId }.count
  }

  /// `steer-mid-turn.jsonl`: the second message sent through `turnSend` while `sleep 6` runs (after line
  /// 11). Claude Code takes it into the running turn: one turn, both messages on it in order, one finish.
  @Test func aSendWhileAToolRunsJoinsTheTurn() async throws {
    let rig = try await Rig.start()
    let first = try await rig.send("replay steer-mid-turn steer 11")
    let firstId = first.id
    // Line 11: the `sleep 6` tool use.
    try await rig.h.events.waitFor { $0.kind == .toolStarted && $0.turnId == firstId }
    let steered = try await rig.sendDuringTurn(Self.banana)
    #expect(steered.turn.id == first.id)
    let itemId = try #require(steered.itemId)
    try await rig.finished(first)
    let turns = try await rig.turns()
    #expect(turns.map(\.id) == [first.id])
    #expect(turns.allSatisfy { $0.origin == nil && $0.status == .terminal && $0.outcome == .completed })
    let users = try await rig.items().filter { $0.role == .user }
    #expect(users.map(\.turnId) == [first.id, first.id])
    #expect(users.last?.id == itemId)
    #expect(users.last.map(Self.text) == Self.banana)
    #expect(users.last?.payload["notSent"] == nil)
    let events = await rig.h.events.events.map(\.event)
    #expect(Self.finishes(first.id, in: events) == 1)
    #expect(
      try await rig.items().contains {
        $0.type == "agentMessage" && Self.text($0).hasSuffix("banana") && $0.turnId == first.id
      })
    #expect(await rig.mostUnfinishedAtOnce() == 1)
    await rig.h.stop()
  }

  /// `steer-turn-ends-first.jsonl`: the second message sent at the reply's first delta (after line 6).
  /// The running turn's result comes first, and Claude Code runs the message as a turn of its own: two sent
  /// turns, the message's item moved to the second, never two unfinished at once.
  @Test func aSendAsTheTurnEndsOpensASentTurn() async throws {
    let rig = try await Rig.start()
    let first = try await rig.send("replay steer-turn-ends-first steer 6")
    let firstId = first.id
    try await rig.h.events.waitFor { $0.kind == .messageDelta && $0.turnId == firstId }
    let steered = try await rig.sendDuringTurn(Self.banana)
    let itemId = try #require(steered.itemId)
    try await rig.finished(first)
    let thread = rig.thread.id
    let bothFinished = await rig.h.events.until { events in
      events.filter { $0.kind == .turnFinished && $0.threadId == thread }.count >= 2
    }
    try #require(bothFinished != nil)
    let turns = try await rig.turns()
    try #require(turns.count == 2)
    #expect(turns.first?.id == first.id)
    let second = turns[1]
    #expect(turns.allSatisfy { $0.origin == nil && $0.status == .terminal && $0.outcome == .completed })
    let users = try await rig.items().filter { $0.role == .user }
    #expect(users.map(\.turnId) == [first.id, second.id])
    #expect(users.last?.id == itemId)
    #expect(users.last?.payload["notSent"] == nil)
    #expect(users.last?.payload["operationId"] != nil)
    let items = try await rig.items()
    #expect(items.contains { $0.type == "agentMessage" && Self.text($0) == "hello" && $0.turnId == first.id })
    #expect(
      items.contains {
        $0.type == "agentMessage" && Self.text($0) == "hello banana" && $0.turnId == second.id
      })
    let events = await rig.h.events.events.map(\.event)
    #expect(Self.finishes(first.id, in: events) == 1)
    #expect(Self.finishes(second.id, in: events) == 1)
    #expect(await rig.mostUnfinishedAtOnce() == 1)
    await rig.h.stop()
  }
}
