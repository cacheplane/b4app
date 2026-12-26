import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

private func steps(_ item: SnapshotItem?) -> [TaskList.Step]? {
  item.flatMap { TaskList(payload: $0.payload) }?.steps
}

private func create(
  _ fold: inout ClaudeTaskFold, _ use: String, _ subject: String, number: Int
)
  -> SnapshotItem?
{
  fold.use(id: use, name: "TaskCreate", input: ["subject": .string(subject), "description": "d"])
  return fold.result(
    toolUseId: use, text: "Task #\(number) created successfully: \(subject)", isError: false)
}

private func update(_ fold: inout ClaudeTaskFold, _ use: String, _ input: JSONValue) -> SnapshotItem? {
  fold.use(id: use, name: "TaskUpdate", input: input)
  return fold.result(toolUseId: use, text: "Updated task", isError: false)
}

private func todos(
  _ fold: inout ClaudeTaskFold, _ use: String, _ todos: JSONValue, isError: Bool = false
) -> SnapshotItem? {
  fold.use(id: use, name: "TodoWrite", input: ["todos": todos])
  return fold.result(toolUseId: use, text: "Todos have been modified successfully", isError: isError)
}

@Suite struct ClaudeTaskFoldTests {
  @Test func aTodoWriteIsTheListOnceItsResultArrives() {
    var fold = ClaudeTaskFold()
    fold.use(
      id: "toolu_1", name: "TodoWrite",
      input: [
        "todos": [
          ["content": "Read", "status": "completed", "activeForm": "Reading"],
          ["content": "Write", "status": "in_progress", "activeForm": "Writing"],
          ["content": "Ship", "status": "pending", "activeForm": "Shipping"],
        ]
      ])
    #expect(fold.owns(toolUseId: "toolu_1"))
    let item = fold.result(toolUseId: "toolu_1", text: "Todos have been modified", isError: false)
    #expect(item?.nativeItemId == "tasks:toolu_1")
    #expect(item?.role == "tool" && item?.type == "taskList")
    #expect(
      steps(item) == [
        .init(text: "Read", status: .completed), .init(text: "Write", status: .inProgress),
        .init(text: "Ship", status: .pending),
      ])
  }

  /// A `TodoWrite` Claude Code reports as failed (a refused permission, a bad input) wrote nothing.
  @Test func aFailedTodoWriteKeepsTheList() {
    var fold = ClaudeTaskFold()
    _ = todos(&fold, "toolu_1", [["content": "Read", "status": "in_progress"]])
    fold.beginTurn()
    #expect(todos(&fold, "toolu_2", [["content": "Other", "status": "pending"]], isError: true) == nil)
    // The next change still holds the list as it was, and is the turn's first.
    let next = todos(&fold, "toolu_3", [["content": "Read", "status": "completed"]])
    #expect(next?.nativeItemId == "tasks:toolu_3")
    _ = create(&fold, "toolu_4", "Write", number: 1)
    #expect(todos(&fold, "toolu_5", [["content": "x", "status": "pending"]], isError: true) == nil)
    #expect(
      steps(update(&fold, "toolu_6", ["taskId": "1", "status": "completed"]))
        == [.init(text: "Read", status: .completed), .init(text: "Write", status: .completed)])
  }

  /// The fold holds a tool use only until its result: a long session does not keep every id.
  @Test func aResultEndsTheFoldsHoldOnItsToolUse() {
    var fold = ClaudeTaskFold()
    _ = todos(&fold, "toolu_1", [["content": "Read", "status": "pending"]])
    _ = create(&fold, "toolu_2", "Write", number: 1)
    fold.use(id: "toolu_3", name: "TaskCreate", input: ["subject": "x"])
    _ = fold.result(toolUseId: "toolu_3", text: "no", isError: true)
    #expect(!fold.owns(toolUseId: "toolu_1") && !fold.owns(toolUseId: "toolu_2"))
    #expect(!fold.owns(toolUseId: "toolu_3"))
  }

  @Test func aSecondTodoWriteInTheTurnNamesTheSameItem() {
    var fold = ClaudeTaskFold()
    _ = todos(&fold, "toolu_1", [["content": "a", "status": "pending"]])
    let second = todos(&fold, "toolu_2", [["content": "a", "status": "completed"]])
    #expect(second?.nativeItemId == "tasks:toolu_1")
    #expect(steps(second) == [.init(text: "a", status: .completed)])
  }

  @Test func aNewTurnStartsANewItemWithTheWholeList() {
    var fold = ClaudeTaskFold()
    _ = create(&fold, "toolu_1", "Read", number: 1)
    _ = create(&fold, "toolu_2", "Write", number: 2)
    fold.beginTurn()
    let item = update(&fold, "toolu_3", ["taskId": "2", "status": "in_progress"])
    #expect(item?.nativeItemId == "tasks:toolu_3")
    #expect(
      steps(item) == [.init(text: "Read", status: .pending), .init(text: "Write", status: .inProgress)])
  }

  @Test func createdTasksAppearWhenTheirResultsArrive() {
    var fold = ClaudeTaskFold()
    fold.use(id: "toolu_1", name: "TaskCreate", input: ["subject": "Read"])
    let item = fold.result(toolUseId: "toolu_1", text: "Task #1 created successfully: Read", isError: false)
    #expect(item?.nativeItemId == "tasks:toolu_1")
    #expect(steps(item) == [.init(text: "Read", status: .pending)])
  }

  @Test func anUpdateChangesItsTask() {
    var fold = ClaudeTaskFold()
    _ = create(&fold, "toolu_1", "Read", number: 1)
    #expect(
      steps(update(&fold, "toolu_2", ["taskId": "1", "status": "in_progress"]))
        == [.init(text: "Read", status: .inProgress)])
    #expect(
      steps(update(&fold, "toolu_3", ["taskId": "1", "status": "completed", "subject": "Read it all"]))
        == [.init(text: "Read it all", status: .completed)])
  }

  @Test func aDeletedTaskIsRemoved() {
    var fold = ClaudeTaskFold()
    _ = create(&fold, "toolu_1", "Read", number: 1)
    _ = create(&fold, "toolu_2", "Write", number: 2)
    #expect(
      steps(update(&fold, "toolu_3", ["taskId": "1", "status": "deleted"]))
        == [.init(text: "Write", status: .pending)])
  }

  @Test func aFailedCreateAddsNothing() {
    var fold = ClaudeTaskFold()
    fold.use(id: "toolu_1", name: "TaskCreate", input: ["subject": "Read"])
    #expect(fold.result(toolUseId: "toolu_1", text: "Task #1 created successfully", isError: true) == nil)
    #expect(steps(create(&fold, "toolu_2", "Write", number: 1)) == [.init(text: "Write", status: .pending)])
  }

  @Test func aCreateResultWithNoNumberAddsNothing() {
    var fold = ClaudeTaskFold()
    fold.use(id: "toolu_1", name: "TaskCreate", input: ["subject": "Read"])
    #expect(fold.result(toolUseId: "toolu_1", text: "Created.", isError: false) == nil)
    #expect(steps(create(&fold, "toolu_2", "Write", number: 2)) == [.init(text: "Write", status: .pending)])
  }

  @Test func anUpdateThatChangesNothingWritesNothing() {
    var fold = ClaudeTaskFold()
    _ = create(&fold, "toolu_1", "Read", number: 1)
    #expect(update(&fold, "toolu_2", ["taskId": "9", "status": "completed"]) == nil)
    #expect(update(&fold, "toolu_3", ["taskId": "1", "status": "pending"]) == nil)
    fold.use(id: "toolu_4", name: "TaskUpdate", input: ["taskId": "1", "status": "completed"])
    #expect(fold.result(toolUseId: "toolu_4", text: "Task not found", isError: true) == nil)
  }

  @Test func listingTasksChangesNothing() {
    var fold = ClaudeTaskFold()
    _ = create(&fold, "toolu_1", "Read", number: 1)
    fold.use(id: "toolu_2", name: "TaskList", input: [:])
    #expect(fold.result(toolUseId: "toolu_2", text: "#1 [pending] Read", isError: false) == nil)
    fold.use(id: "toolu_3", name: "TaskGet", input: ["taskId": "1"])
    #expect(!fold.owns(toolUseId: "toolu_2") && fold.owns(toolUseId: "toolu_3"))
  }

  @Test func aResultTheFoldWasNotGivenIsNotItsOwn() {
    var fold = ClaudeTaskFold()
    #expect(!fold.owns(toolUseId: "toolu_9"))
    #expect(fold.result(toolUseId: "toolu_9", text: "Task #4 created successfully", isError: false) == nil)
  }

  @Test func aTodoWriteReplacesCreatedTasks() {
    var fold = ClaudeTaskFold()
    _ = create(&fold, "toolu_1", "Read", number: 1)
    let item = todos(&fold, "toolu_2", [["content": "Other", "status": "pending"]])
    #expect(steps(item) == [.init(text: "Other", status: .pending)])
    #expect(update(&fold, "toolu_3", ["taskId": "1", "status": "completed"]) == nil)
  }
}

private func frames(_ text: String) -> [ClaudeStream.Frame] {
  text.split(separator: "\n").map { ClaudeStream.decodeFrame(String($0)) }
}

private func run(_ tracker: inout ClaudeTurnTracker, _ text: String) -> [AdapterEvent] {
  frames(text).flatMap { tracker.translate($0) }
}

private func use(_ id: String, _ name: String, _ input: String, uuid: String = "a") -> String {
  #"{"type":"assistant","uuid":"\#(uuid)-\#(id)","message":{"id":"msg_\#(id)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]},"session_id":"s1"}"#
}

private func result(_ id: String, _ text: String, error: Bool = false) -> String {
  #"{"type":"user","uuid":"r-\#(id)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(text)","is_error":\#(error)}]},"session_id":"s1"}"#
}

private let twoTasks = [
  use("toolu_1", "TaskCreate", #"{"subject":"Read","description":"d","activeForm":"Reading"}"#),
  result("toolu_1", "Task #1 created successfully: Read"),
  use("toolu_2", "TaskCreate", #"{"subject":"Write","description":"d","activeForm":"Writing"}"#),
  result("toolu_2", "Task #2 created successfully: Write"),
]

private let updateOne = [
  use("toolu_3", "TaskUpdate", #"{"taskId":"1","status":"in_progress"}"#),
  result("toolu_3", "Updated task #1 status"),
]

private func lists(_ events: [AdapterEvent]) -> [(id: String?, list: TaskList)] {
  events.compactMap { event in
    TaskList(payload: event.payload["item"] ?? .null).map { (event.nativeIds["itemId"], $0) }
  }
}

@Suite struct ClaudeTaskListTrackerTests {
  /// A tracker whose send `turn-1` Claude Code has acknowledged by its replayed frame, as it does first.
  private func tracker() -> ClaudeTurnTracker {
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 2)
    tracker.beginTurn(uuid: "turn-1")
    _ = run(
      &tracker,
      #"{"type":"user","message":{"role":"user","content":"hi"},"session_id":"s1","uuid":"turn-1","isReplay":true}"#
    )
    return tracker
  }

  @Test func aTodoWriteEmitsTheListAndNoToolRow() {
    var t = tracker()
    let events = run(
      &t,
      [
        #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_1","role":"assistant","content":[]}},"session_id":"s1"}"#,
        #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"TodoWrite","input":{}}},"session_id":"s1"}"#,
        use(
          "toolu_1", "TodoWrite",
          #"{"todos":[{"content":"Read","status":"in_progress","activeForm":"Reading"}]}"#),
        result("toolu_1", "Todos have been modified successfully"),
      ].joined(separator: "\n"))
    #expect(events.map(\.kind) == [.toolCompleted])
    #expect(events.first?.payload["type"]?.stringValue == "taskList")
    #expect(events.first?.payload["role"]?.stringValue == "tool")
    #expect(events.first?.nativeIds["turnId"] == "turn-1")
    #expect(lists(events).map(\.id) == ["tasks:toolu_1"])
    #expect(lists(events).first?.list.steps == [.init(text: "Read", status: .inProgress)])
  }

  @Test func aFailedTodoWriteEmitsNothing() {
    var t = tracker()
    let events = run(
      &t,
      [
        use("toolu_1", "TodoWrite", #"{"todos":[{"content":"Read","status":"pending"}]}"#),
        result("toolu_1", "Permission denied", error: true),
      ].joined(separator: "\n"))
    #expect(events.isEmpty)
  }

  @Test func taskToolsEmitTheListAsItGrows() {
    var t = tracker()
    let events = run(&t, (twoTasks + updateOne).joined(separator: "\n"))
    #expect(events.allSatisfy { $0.payload["type"]?.stringValue == "taskList" })
    #expect(lists(events).map(\.id) == ["tasks:toolu_1", "tasks:toolu_1", "tasks:toolu_1"])
    #expect(lists(events).map(\.list.steps.count) == [1, 2, 2])
    #expect(
      lists(events).last?.list.steps
        == [.init(text: "Read", status: .inProgress), .init(text: "Write", status: .pending)])
  }

  @Test func otherToolsAreUnchanged() {
    var t = tracker()
    let events = run(
      &t, [use("toolu_1", "Bash", #"{"command":"ls"}"#), result("toolu_1", "file")].joined(separator: "\n"))
    #expect(events.map(\.kind) == [.toolStarted, .toolCompleted])
    #expect(events.allSatisfy { $0.payload["type"]?.stringValue == "toolUse" })
  }

  @Test func aSeededTrackerAppliesAnUpdateToAnEarlierTask() {
    var t = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 2)
    t.seedTasks(transcriptLines: twoTasks)
    t.beginTurn(uuid: "turn-2")
    let events = run(&t, updateOne.joined(separator: "\n"))
    #expect(lists(events).map(\.id) == ["tasks:toolu_3"])
    #expect(
      lists(events).first?.list.steps
        == [.init(text: "Read", status: .inProgress), .init(text: "Write", status: .pending)])
  }

  @Test func anUnseededTrackerIgnoresAnUpdateToATaskItNeverSaw() {
    var t = tracker()
    #expect(run(&t, updateOne.joined(separator: "\n")).isEmpty)
  }

  @Test func historyFoldsTheSameCallsUnderTheSameIds() {
    var t = tracker()
    let live = lists(run(&t, (twoTasks + updateOne).joined(separator: "\n")))
    let items = ClaudeTurnTracker.snapshotItems(
      transcriptLines: [#"{"type":"user","uuid":"u1","message":{"role":"user","content":"go"}}"#] + twoTasks
        + updateOne)
    #expect(items.map(\.type) == ["userMessage", "taskList"])
    #expect(items.last?.nativeItemId == live.last?.id)
    #expect(items.last.flatMap { TaskList(payload: $0.payload) } == live.last?.list)
  }

  /// A turn Claude Code starts itself (a task notification) is never begun by the app: the turn before
  /// it ended, and that is where its list item ends too, as history starts one at the user line.
  @Test func aTurnClaudeCodeStartsItselfGetsItsOwnItem() {
    var t = tracker()
    let done =
      #"{"type":"result","subtype":"success","is_error":false,"duration_ms":5,"num_turns":1,"total_cost_usd":0.01,"result":"ok","session_id":"s1","user_message_uuid":"turn-1"}"#
    let first = run(
      &t,
      [
        use("toolu_1", "TodoWrite", #"{"todos":[{"content":"Read","status":"pending"}]}"#),
        result("toolu_1", "ok"), done,
      ].joined(separator: "\n"))
    let second = run(
      &t,
      [
        use("toolu_2", "TodoWrite", #"{"todos":[{"content":"Read","status":"completed"}]}"#),
        result("toolu_2", "ok"),
      ].joined(separator: "\n"))
    #expect(lists(first).map(\.id) == ["tasks:toolu_1"])
    #expect(lists(second).map(\.id) == ["tasks:toolu_2"])
  }

  /// A sub-agent keeps its own list. Its task tools are not the session's, and its lines are not in
  /// the session's transcript, so history never folds them either.
  @Test func aSubAgentsTaskToolsAreNotTheSessionsList() {
    var t = tracker()
    _ = run(&t, twoTasks.joined(separator: "\n"))
    let inner = [
      #"{"type":"assistant","uuid":"s1","parent_tool_use_id":"toolu_agent","message":{"id":"msg_s","role":"assistant","content":[{"type":"tool_use","id":"toolu_s","name":"TodoWrite","input":{"todos":[{"content":"Inner","status":"pending"}]}}]},"session_id":"s1"}"#,
      #"{"type":"user","uuid":"s2","parent_tool_use_id":"toolu_agent","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_s","content":"ok","is_error":false}]},"session_id":"s1"}"#,
    ]
    #expect(lists(run(&t, inner.joined(separator: "\n"))).isEmpty)
    let after = lists(run(&t, updateOne.joined(separator: "\n")))
    #expect(
      after.last?.list.steps
        == [.init(text: "Read", status: .inProgress), .init(text: "Write", status: .pending)])
  }

  /// A summary Claude Code writes when it compacts mid-turn is a user line with text, and not a turn.
  @Test func aCompactionSummaryDoesNotStartANewItem() {
    let items = ClaudeTurnTracker.snapshotItems(
      transcriptLines: [#"{"type":"user","uuid":"u1","message":{"role":"user","content":"go"}}"#]
        + twoTasks
        + [
          #"{"type":"user","uuid":"c1","isCompactSummary":true,"message":{"role":"user","content":"This session is being continued."}}"#
        ] + updateOne)
    #expect(items.filter { $0.type == "taskList" }.map(\.nativeItemId) == ["tasks:toolu_1"])
  }

  @Test func historyStartsANewItemAtEachTurn() {
    let items = ClaudeTurnTracker.snapshotItems(
      transcriptLines: [
        #"{"type":"user","uuid":"u1","message":{"role":"user","content":"go"}}"#,
        use("toolu_1", "TodoWrite", #"{"todos":[{"content":"Read","status":"pending"}]}"#),
        result("toolu_1", "ok"),
        #"{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"text","text":"more"}]}}"#,
        use("toolu_2", "TodoWrite", #"{"todos":[{"content":"Read","status":"completed"}]}"#),
        result("toolu_2", "ok"),
      ])
    #expect(items.map(\.nativeItemId) == ["u1", "tasks:toolu_1", "u2#0", "tasks:toolu_2"])
    #expect(TaskList(payload: items[1].payload)?.steps == [.init(text: "Read", status: .pending)])
    #expect(TaskList(payload: items[3].payload)?.steps == [.init(text: "Read", status: .completed)])
  }
}

@Suite struct ClaudeSeededTasksTests {
  @Test func resumeReadsLongRecordsAndKeepsOnlyCompletedTaskChanges() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID().uuidString)")
    let project = root.appendingPathComponent("-tmp-project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = project.appendingPathComponent("s1.jsonl")
    let longText = String(repeating: "📚", count: 40_000)
    let lines =
      [
        use("one", "TaskCreate", #"{"subject":"\#(longText)"}"#),
        "malformed", "", result("one", "Task #1 created successfully"),
        use("bad", "TaskUpdate", #"{"taskId":"1","status":"deleted"}"#),
        result("bad", "denied", error: true),
        use("shell", "Bash", "{}"), result("shell", longText),
        use("waiting", "TaskList", "{}"),
      ] + Array(twoTasks.suffix(2))
    // CRLF separators and a final record without a terminator.
    try lines.joined(separator: "\r\n").write(to: file, atomically: true, encoding: .utf8)
    var fold = try #require(await ClaudeAdapter.seededTasks(sessionId: "s1", under: root.path))
    #expect(fold.owns(toolUseId: "waiting"))
    #expect(!fold.owns(toolUseId: "shell"))
    let change = update(&fold, "new", ["taskId": "1", "status": "in_progress"])
    #expect(change?.nativeItemId == "tasks:new")
    #expect(
      steps(change) == [.init(text: longText, status: .inProgress), .init(text: "Write", status: .pending)])

    // A read failure anywhere must discard the entire seed, including earlier valid rows.
    try (Data(lines.joined(separator: "\n").utf8) + Data([10, 255])).write(to: file)
    #expect(await ClaudeAdapter.seededTasks(sessionId: "s1", under: root.path) == nil)
  }

  /// What a session started again reads back: its transcript's list, or nothing to seed.
  @Test func aSessionsTranscriptGivesItsList() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID().uuidString)")
    let project = root.appendingPathComponent("-tmp-project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try twoTasks.joined(separator: "\n").write(
      to: project.appendingPathComponent("s1.jsonl"), atomically: true, encoding: .utf8)

    let seeded = try #require(await ClaudeAdapter.seededTasks(sessionId: "s1", under: root.path))
    var t = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 2)
    t.seedTasks(seeded)
    t.beginTurn(uuid: "turn-2")
    #expect(
      lists(run(&t, updateOne.joined(separator: "\n"))).first?.list.steps
        == [.init(text: "Read", status: .inProgress), .init(text: "Write", status: .pending)])

    #expect(await ClaudeAdapter.seededTasks(sessionId: "s2", under: root.path) == nil)
  }

  /// A coordinator started again has read no history, so nothing has told its adapter where Claude
  /// Code keeps transcripts: the session it starts again still finds its list (D-247).
  @Test func anAdapterThatHasReadNoHistoryStillSeedsAResumedSession() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    try await rig.completedTurn(ref, "make a tasklist")
    await rig.adapter.dispose()

    var env = ProcessInfo.processInfo.environment
    env["CLAUDE_CONFIG_DIR"] = (rig.projects as NSString).deletingLastPathComponent
    env["FAKE_CLAUDE_PROJECTS"] = rig.projects
    env["ANTHROPIC_API_KEY"] = nil
    let restarted = ClaudeAdapter(
      connectionId: "c1", executablePath: fakeClaudePath(), environment: env, clientVersion: "test")
    let collector = EventCollector(restarted.events())
    let receipt = try await restarted.sendTurn(
      ref, input: TurnInput(operationId: UUID().uuidString, text: "advance it", workingDirectory: rig.workDir)
    )
    try await collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == receipt.nativeTurnId }
    #expect(
      lists(await collector.events).last?.list.steps
        == [.init(text: "Read", status: .completed), .init(text: "Write", status: .pending)])
    await restarted.dispose()
  }
}

/// Opt in for the synthetic memory check. A process-wide peak needs a fresh runner.
@Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_RESUME_BENCHMARK"] == "1"))
func syntheticResumeMeasurement() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("measure-\(UUID().uuidString)")
  let project = root.appendingPathComponent("-tmp-project")
  try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = project.appendingPathComponent("s1.jsonl")
  try (twoTasks.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
  let writer = try FileHandle(forWritingTo: file)
  try writer.seekToEnd()
  let payload = String(repeating: "x", count: 8192)
  for i in 0..<10000 {
    try writer.write(
      contentsOf: Data((use("shell\(i)", "Bash", "{}") + "\n" + result("shell\(i)", payload) + "\n").utf8))
  }
  let size = try writer.offset()
  try writer.close()
  let start = Date()
  let seeded = await ClaudeAdapter.seededTasks(sessionId: "s1", under: root.path)
  let elapsed = Date().timeIntervalSince(start)
  var usage = rusage()
  getrusage(RUSAGE_SELF, &usage)
  print(
    "Resume bytes", size, "seconds", elapsed, "peak RSS bytes", usage.ru_maxrss,
    "process user CPU", usage.ru_utime.tv_sec, "s", usage.ru_utime.tv_usec, "µs")
  var fold = try #require(seeded)
  let change = update(&fold, "verify", ["taskId": "1", "status": "in_progress"])
  #expect(
    steps(change) == [.init(text: "Read", status: .inProgress), .init(text: "Write", status: .pending)])
}
