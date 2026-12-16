import Foundation
import WorkspaceProtocol

/// The session's own background shells: Claude Code's `local_bash` tasks, reported to the coordinator as
/// terminal tasks (the background tasks design, "Claude Code"). A task is recorded at its `task_started`
/// (or at the launch note that names it), reported once it is backgrounded, and ended once, at its first
/// end frame. A shell is never open work: its step closes at its launch note as any step does.
struct ClaudeShellTasks: Sendable {
  /// What the tracker knows of the call that launched a task.
  struct Call {
    var name: String?
    var input: JSONValue
    /// The call runs under a sub-agent: the shell lives and dies with that agent, whose row it is.
    var underAgent: Bool
    /// The turn the call belongs to.
    var turn: String?
  }

  struct ShellTask: Sendable {
    var call: String
    var turn: String?
    var description: String?
    var command: String?
    var monitor: Bool
    /// `model`, `owner` or `timeout`, once known.
    var backgroundedBy: String?
    var ignored: Bool
    var reported = false
    var ended = false
  }

  static let taskType = "local_bash"
  static let monitorToolName = "Monitor"
  /// What precedes the output file's path in a Bash launch note's text.
  static let outputPathLead = "Output is being written to: "

  /// Every task recorded this session, by task id. Kept for the session (the tracker's life, one
  /// process): a late frame of an ended task must find it ended.
  private var tasks: [String: ShellTask] = [:]
  /// The reported tasks' ids, in report order.
  private var reportOrder: [String] = []

  /// The reported tasks not ended, in report order.
  var openIds: [String] { reportOrder.filter { tasks[$0]?.ended == false } }

  /// A `task_started`: records a `local_bash` task, and reports it if it starts backgrounded.
  mutating func started(_ body: JSONValue, call: Call?) -> [BackgroundTaskReport] {
    guard body["task_type"]?.stringValue == Self.taskType, let id = body["task_id"]?.stringValue,
      let callId = body["tool_use_id"]?.stringValue
    else { return [] }
    if tasks[id] == nil {
      let ignored =
        body["ambient"]?.boolValue == true || body["skip_transcript"]?.boolValue == true
        || body["owned_by_subagent"]?.boolValue == true || call?.underAgent == true
      tasks[id] = Self.record(
        callId, call: call, description: body["description"]?.stringValue, ignored: ignored)
    }
    guard body["is_backgrounded"]?.boolValue == true else { return [] }
    return report(id, backgroundedBy: "model")
  }

  /// A `task_updated`: a patch that backgrounds a recorded task reports it; one that ends it ends it.
  mutating func updated(_ body: JSONValue) -> [BackgroundTaskReport] {
    guard let id = body["task_id"]?.stringValue, tasks[id] != nil else { return [] }
    let patch = body["patch"] ?? [:]
    var reports: [BackgroundTaskReport] = []
    if patch["is_backgrounded"]?.boolValue == true { reports += report(id, backgroundedBy: nil) }
    switch patch["status"]?.stringValue {
    case "completed": reports += end(id, outcome: "completed", reason: "exited")
    case "failed": reports += end(id, outcome: "failed", reason: "exited")
    case "killed": reports += end(id, outcome: "stopped", reason: "modelStop")
    default: break
    }
    return reports
  }

  /// A launch note (a successful result whose `tool_use_result.backgroundTaskId` is `id`): reports the
  /// task if no frame did, then names its output file and what backgrounded it.
  mutating func launchNote(
    _ id: String, callId: String, call: Call, note: JSONValue, text: String
  ) -> [BackgroundTaskReport] {
    if tasks[id] == nil {
      tasks[id] = Self.record(callId, call: call, description: nil, ignored: call.underAgent)
    }
    let by: String
    if note["timedOutAfterMs"] != nil {
      by = "timeout"
    } else if note["backgroundedByUser"]?.boolValue == true {
      by = "owner"
    } else {
      by = "model"
    }
    var reports = report(id, backgroundedBy: by)
    guard var task = tasks[id], task.reported, !task.ended else { return reports }
    task.backgroundedBy = by
    tasks[id] = task
    reports.append(
      BackgroundTaskReport(
        nativeId: id, phase: .updated, nativeItemId: task.call, nativeTurnId: task.turn,
        title: Self.title(task), details: Self.details(task), outputPath: Self.outputPath(in: text)))
    return reports
  }

  /// A `task_notification`: ends the task, if its first end frame.
  mutating func notification(_ body: JSONValue) -> [BackgroundTaskReport] {
    guard let id = body["task_id"]?.stringValue, tasks[id] != nil else { return [] }
    if body["reason"]?.stringValue == "worker_restart" {
      return end(id, outcome: "lost", reason: "runtimeExited")
    }
    switch body["status"]?.stringValue {
    case "completed": return end(id, outcome: "completed", reason: "exited")
    case "failed": return end(id, outcome: "failed", reason: "exited")
    case "stopped": return end(id, outcome: "stopped", reason: "modelStop")
    default: return end(id, outcome: "lost", reason: "unknown")
    }
  }

  /// End every open task: the process is being stopped on purpose.
  mutating func endAll(endReason: String) -> [BackgroundTaskReport] {
    openIds.flatMap { end($0, outcome: "stopped", reason: endReason) }
  }

  /// The `local_bash` task ids a `background_tasks_changed` frame lists.
  static func listed(_ body: JSONValue) -> [String] {
    (body["tasks"]?.arrayValue ?? []).filter { $0["task_type"]?.stringValue == taskType }
      .compactMap { $0["task_id"]?.stringValue }
  }

  private static func record(_ callId: String, call: Call?, description: String?, ignored: Bool) -> ShellTask
  {
    ShellTask(
      call: callId, turn: call?.turn, description: description ?? call?.input["description"]?.stringValue,
      command: call?.input["command"]?.stringValue,
      monitor: call?.name == monitorToolName, ignored: ignored)
  }

  /// The task's `started` report, the first time it is backgrounded and while it runs.
  private mutating func report(_ id: String, backgroundedBy: String?) -> [BackgroundTaskReport] {
    guard var task = tasks[id], !task.ignored, !task.reported, !task.ended else { return [] }
    task.reported = true
    if let backgroundedBy { task.backgroundedBy = backgroundedBy }
    tasks[id] = task
    reportOrder.append(id)
    return [
      BackgroundTaskReport(
        nativeId: id, phase: .started, nativeItemId: task.call, nativeTurnId: task.turn,
        title: Self.title(task),
        details: Self.details(task))
    ]
  }

  /// The task ends: an `ended` report if it was reported. A task ends once; later end frames say nothing.
  private mutating func end(_ id: String, outcome: String, reason: String) -> [BackgroundTaskReport] {
    guard var task = tasks[id], !task.ended else { return [] }
    task.ended = true
    tasks[id] = task
    guard task.reported else { return [] }
    return [
      BackgroundTaskReport(
        nativeId: id, phase: .ended, nativeItemId: task.call, nativeTurnId: task.turn, outcome: outcome,
        endReason: reason)
    ]
  }

  /// One line for the tile: the command's first non-empty line, trimmed. A command of several lines
  /// (a heredoc, a script) gives the task's description instead, or its first line and " …" when
  /// there is none. `details.command` keeps the whole text.
  static func title(command: String?, description: String?) -> String? {
    let description = description?.trimmingCharacters(in: .whitespacesAndNewlines)
    let described = description?.isEmpty == false ? description : nil
    guard let command else { return described }
    let lines = command.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard let first = lines.first else { return described }
    if lines.count == 1 { return first }
    return described ?? first + " …"
  }

  private static func title(_ task: ShellTask) -> String? {
    title(command: task.command, description: task.description)
  }

  private static func details(_ task: ShellTask) -> JSONValue {
    [
      "v": 1, "command": task.command.map(JSONValue.string) ?? .null, "cwd": .null,
      "monitor": .bool(task.monitor), "backgroundedBy": task.backgroundedBy.map(JSONValue.string) ?? .null,
    ]
  }

  /// The output file a launch note's text names: the rest of its sentence, without the final full stop.
  static func outputPath(in text: String) -> String? {
    guard let lead = text.range(of: outputPathLead) else { return nil }
    let line = text[lead.upperBound...].prefix { $0 != "\n" }
    let sentence = line.range(of: ". ").map { line[..<$0.lowerBound] } ?? line
    var path = sentence.trimmingCharacters(in: .whitespaces)
    if path.hasSuffix(".") { path.removeLast() }
    return path.isEmpty ? nil : path
  }
}
