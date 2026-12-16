import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// The session's own background shells are reported as terminal tasks, and the step that launched one
/// closes at its launch note (the background tasks design, "Claude Code"; amends D-295).
@Suite struct ClaudeBackgroundTaskTests {
  /// `background-shell-wake`: the call (line 5), its task (line 9's `task_started`, line 10's launch note).
  private static let shell = "toolu_01JgSNVtZKkDfzPyKJSA6v6V"
  private static let shellTask = "bc5319n5a"

  private func reports(_ events: [AdapterEvent]) -> [BackgroundTaskReport] {
    events.compactMap(\.backgroundTaskReport)
  }

  private func snapshots(_ events: [AdapterEvent]) -> [AdapterEvent] {
    events.filter { $0.kind == .backgroundTaskSnapshot }
  }

  private func isShellClose(_ event: AdapterEvent) -> Bool {
    event.kind == .toolCompleted && event.nativeIds["itemId"] == Self.shell
  }

  /// A line of `fixture` with `edit` applied to its decoded object.
  private func edited(_ fixture: String, line: Int, _ edit: (inout [String: Any]) -> Void) throws -> String {
    var object = try #require(
      try JSONSerialization.jsonObject(with: Data(fixtureLines(fixture)[line].utf8)) as? [String: Any])
    edit(&object)
    return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  @Test func aBackgroundShellIsReportedAtItsTaskStart() throws {
    let run = replayed("background-shell-wake")
    let sent = try #require(sentUuids("background-shell-wake").first)
    #expect(reports(Array(run.byLine[0..<9].joined())).isEmpty)
    let started = reports(run.byLine[9])
    try #require(started.count == 1)
    let report = started[0]
    #expect(report.phase == .started)
    #expect(report.kind == "terminal")
    #expect(report.nativeId == Self.shellTask)
    #expect(report.nativeItemId == Self.shell)
    #expect(report.nativeTurnId == sent)
    #expect(report.title == "sleep 8; echo done")
    #expect(report.details?["command"]?.stringValue == "sleep 8; echo done")
    #expect(report.details?["monitor"]?.boolValue == false)
    #expect(report.details?["backgroundedBy"]?.stringValue == "model")
    #expect(report.details?["v"]?.numberValue == 1)
    let event = try #require(run.byLine[9].first { $0.kind == .backgroundTaskReported })
    #expect(event.nativeIds["threadId"] == "session-1")
  }

  @Test func theLaunchNoteClosesTheStepAndNamesTheOutputFile() throws {
    let run = replayed("background-shell-wake")
    let close = try #require(run.byLine[10].first(where: isShellClose))
    #expect(close.payload["item"]?["status"]?.stringValue == "completed")
    #expect(close.payload["item"]?["background"] == nil)
    let updated = reports(run.byLine[10])
    try #require(updated.count == 1)
    #expect(updated[0].phase == .updated)
    #expect(updated[0].nativeId == Self.shellTask)
    #expect(updated[0].outputPath == "/work/tasks/tasks/bc5319n5a.output")
    #expect(updated[0].details?["backgroundedBy"]?.stringValue == "model")
    // The step that started the shell was never marked background.
    #expect(!run.events.contains { $0.payload["item"]?["background"] != nil })
  }

  @Test func theStepIsNoLongerOpenWork() {
    let tracker = replayed("background-shell-wake", through: 18).tracker
    #expect(tracker.openAgentIds == [])
    #expect(tracker.openShellTaskIds == [Self.shellTask])
  }

  @Test func eachTaskListIsASnapshot() throws {
    let run = replayed("background-shell-wake")
    let first = try #require(snapshots(run.byLine[8]).first)
    #expect(first.payload["nativeIds"] == [.string(Self.shellTask)])
    #expect(first.payload["reported"]?.boolValue == true)
    let empty = try #require(snapshots(run.byLine[19]).first)
    #expect(empty.payload["nativeIds"] == [])
    #expect(empty.payload["reported"]?.boolValue == true)
  }

  @Test func theTaskEndsOnceAtItsFirstEndFrame() throws {
    let run = replayed("background-shell-wake")
    let ended = reports(run.byLine[20])
    try #require(ended.count == 1)
    #expect(ended[0].phase == .ended)
    #expect(ended[0].nativeId == Self.shellTask)
    #expect(ended[0].outcome == "completed")
    #expect(ended[0].endReason == "exited")
    #expect(reports(run.byLine[21]).isEmpty)
    #expect(reports(run.events).filter { $0.phase == .ended }.count == 1)
    #expect(run.tracker.openShellTaskIds == [])
  }

  @Test(
    arguments: [
      (
        #"{"type":"system","subtype":"task_notification","task_id":"bc5319n5a","status":"completed"}"#,
        "completed", "exited"
      ),
      (
        #"{"type":"system","subtype":"task_notification","task_id":"bc5319n5a","status":"failed"}"#, "failed",
        "exited"
      ),
      (
        #"{"type":"system","subtype":"task_notification","task_id":"bc5319n5a","status":"stopped"}"#,
        "stopped", "modelStop"
      ),
      (
        #"{"type":"system","subtype":"task_notification","task_id":"bc5319n5a","status":"stopped","reason":"worker_restart"}"#,
        "lost", "runtimeExited"
      ),
      (
        #"{"type":"system","subtype":"task_updated","task_id":"bc5319n5a","patch":{"status":"killed"}}"#,
        "stopped", "modelStop"
      ),
      (
        #"{"type":"system","subtype":"task_updated","task_id":"bc5319n5a","patch":{"status":"failed"}}"#,
        "failed", "exited"
      ),
    ])
  func aNotificationMapsEachStatus(line: String, outcome: String, endReason: String) throws {
    var run = replayed("background-shell-wake", through: 18)
    let ended = reports(run.tracker.translate(ClaudeStream.decodeFrame(line)))
    try #require(ended.count == 1)
    #expect(ended[0].phase == .ended)
    #expect(ended[0].outcome == outcome)
    #expect(ended[0].endReason == endReason)
    #expect(run.tracker.openShellTaskIds == [])
  }

  /// An agent's completed close waits for the wake-up turn; a task's end goes out at once, with no turn.
  @Test func theEndIsNotHeldForTheWakeUp() {
    let run = replayed("background-shell-wake", through: 20)
    #expect(run.tracker.activeTurnUuid == nil)
    #expect(reports(run.byLine[20]).map(\.phase) == [.ended])
    #expect(!run.tracker.hasHeldCloses)
  }

  @Test func theWakeUpIsStillARuntimeTurn() throws {
    let run = replayed("background-shell-wake")
    let ack = try #require(run.byLine[24].first)
    #expect(ack.kind == .turnAcknowledged)
    #expect(ack.payload["origin"]?.stringValue == "runtime")
    // The wake-up closes no step: the shell's closed at its launch note.
    #expect(run.events.filter(isShellClose).count == 1)
  }

  /// `background-shell-timeout`: the task starts in the foreground (line 27), a patch backgrounds it
  /// (line 29), and the launch note (line 30) says its timeout did.
  @Test func aShellBackgroundedLaterIsReportedAtItsPatch() throws {
    let run = replayed("background-shell-timeout")
    let call = "toolu_01Q18d3Y4cjcUbYhL1HsNZV5"
    #expect(reports(Array(run.byLine[0...28].joined())).isEmpty)
    let started = reports(run.byLine[29])
    try #require(started.count == 1)
    #expect(started[0].phase == .started)
    #expect(started[0].nativeId == "bsyzj39ps")
    #expect(started[0].nativeItemId == call)
    #expect(started[0].title == "echo begin; sleep 400 # b4app-live-TOKEN")
    let updated = reports(run.byLine[30])
    try #require(updated.count == 1)
    #expect(updated[0].phase == .updated)
    #expect(updated[0].details?["backgroundedBy"]?.stringValue == "timeout")
    #expect(updated[0].outputPath == "/work/tasks/tasks/bsyzj39ps.output")
    let close = try #require(
      run.byLine[30].first { $0.kind == .toolCompleted && $0.nativeIds["itemId"] == call })
    #expect(close.payload["item"]?["status"]?.stringValue == "completed")
    #expect(run.tracker.openShellTaskIds == ["bsyzj39ps"])
  }

  @Test func aLaunchNoteAloneDiscoversTheTask() throws {
    let lines = fixtureLines("background-shell-wake")
    let sent = try #require(sentUuids("background-shell-wake").first)
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "session-1", generation: 1)
    tracker.beginTurn(uuid: sent)
    var note: [AdapterEvent] = []
    for (index, line) in lines.enumerated() where index <= 10 && index != 9 {
      let events = tracker.translate(ClaudeStream.decodeFrame(line))
      if index == 10 { note = events } else { #expect(reports(events).isEmpty) }
    }
    let found = reports(note)
    #expect(found.map(\.phase) == [.started, .updated])
    #expect(found.first?.nativeId == Self.shellTask)
    #expect(found.first?.nativeItemId == Self.shell)
    #expect(found.first?.nativeTurnId == sent)
    #expect(found.first?.title == "sleep 8; echo done")
    #expect(found.last?.outputPath == "/work/tasks/tasks/bc5319n5a.output")
    #expect(tracker.openShellTaskIds == [Self.shellTask])
  }

  @Test func aMonitorWatchIsATerminalFlaggedMonitor() throws {
    let run = replayed("background-monitor")
    let started = reports(run.events).filter { $0.phase == .started }
    try #require(started.count == 1)
    #expect(started[0].nativeId == "bcp1z43un")
    #expect(started[0].kind == "terminal")
    #expect(started[0].title == "tail -f /work/proj/b4app-live-TOKEN.log")
    #expect(started[0].details?["monitor"]?.boolValue == true)
  }

  @Test func anAmbientTaskIsIgnored() {
    let run = replayed("background-shell-ambient")
    #expect(reports(run.events).isEmpty)
    #expect(replayed("background-shell-ambient", through: 18).tracker.openShellTaskIds == [])
  }

  /// `background-shell-under-agent`: a foreground agent (line 3) runs the shell (lines 4-11) and ends
  /// (line 12).
  @Test func aShellOwnedByASubAgentIsNotARow() throws {
    let agent = "toolu_01AgentUnderAgentShell00"
    let run = replayed("background-shell-under-agent")
    #expect(reports(run.events).isEmpty)
    #expect(replayed("background-shell-under-agent", through: 19).tracker.openShellTaskIds == [])
    let shellClose = try #require(run.events.first(where: isShellClose))
    #expect(shellClose.payload["item"]?["parentNativeItemId"]?.stringValue == agent)
    let agentClose = try #require(
      run.byLine[12].first { $0.kind == .toolCompleted && $0.nativeIds["itemId"] == agent })
    #expect(agentClose.payload["item"]?["status"]?.stringValue == "completed")
    #expect(run.tracker.openAgentIds == [])
  }

  @Test(arguments: ["subagent-background-parallel", "subagent-background-stopped"])
  func anAgentsTaskFramesStillOnlyDriveItsRow(fixture: String) {
    let run = replayed(fixture)
    #expect(!run.events.contains { $0.kind == .backgroundTaskReported })
    #expect(run.tracker.openShellTaskIds == [])
  }

  @Test func aStoppedProcessEndsItsOpenShells() throws {
    var tracker = replayed("background-shell-wake", through: 18).tracker
    let events = tracker.endShellTasks(endReason: "runtimeStopped")
    let ended = reports(events)
    try #require(ended.count == 1)
    #expect(ended[0].phase == .ended)
    #expect(ended[0].nativeId == Self.shellTask)
    #expect(ended[0].outcome == "stopped")
    #expect(ended[0].endReason == "runtimeStopped")
    #expect(events.first?.nativeIds["threadId"] == "session-1")
    #expect(tracker.openShellTaskIds == [])
    #expect(tracker.endShellTasks(endReason: "runtimeStopped").isEmpty)
    // A later frame for the task reports nothing more.
    let late = tracker.translate(
      ClaudeStream.decodeFrame(fixtureLines("background-shell-wake")[21]))
    #expect(reports(late).isEmpty)
  }

  @Test func aBackgroundShellThatFailsToStartReportsNothing() throws {
    var run = replayed("background-shell-wake", through: 8)
    let line = try edited("background-shell-wake", line: 10) { note in
      var message = note["message"] as? [String: Any] ?? [:]
      var blocks = message["content"] as? [[String: Any]] ?? []
      blocks[0]["is_error"] = true
      message["content"] = blocks
      note["message"] = message
    }
    let events = run.tracker.translate(ClaudeStream.decodeFrame(line))
    let close = try #require(events.first(where: isShellClose))
    #expect(close.payload["item"]?["status"]?.stringValue == "failed")
    #expect(reports(events).isEmpty)
    #expect(run.tracker.openShellTaskIds == [])
  }

  /// A title is one line for the tile; `details.command` keeps the whole text.
  @Test func aCommandOfSeveralLinesIsTitledByItsDescription() throws {
    let heredoc = "\n  cat > /tmp/serve.py <<'EOF'\nimport http.server\nEOF\npython3 /tmp/serve.py\n"
    let call = ClaudeShellTasks.Call(
      name: "Bash", input: ["command": .string(heredoc)], underAgent: false, turn: "turn-1")
    func started(_ description: String?) -> BackgroundTaskReport? {
      var tasks = ClaudeShellTasks()
      var body: [String: JSONValue] = [
        "task_id": "b1", "tool_use_id": "toolu_1", "task_type": "local_bash", "is_backgrounded": true,
      ]
      if let description { body["description"] = .string(description) }
      return tasks.started(.object(body), call: call).first
    }
    let described = try #require(started("Serve the scratch page"))
    #expect(described.title == "Serve the scratch page")
    #expect(described.details?["command"]?.stringValue == heredoc)
    #expect(try #require(started(nil)).title == "cat > /tmp/serve.py <<'EOF' …")
    #expect(try #require(started("  ")).title == "cat > /tmp/serve.py <<'EOF' …")
    #expect(
      ClaudeShellTasks.title(command: "  npm run dev  \n\n", description: "Dev server") == "npm run dev")
    #expect(ClaudeShellTasks.title(command: nil, description: "Dev server") == "Dev server")
  }
}
