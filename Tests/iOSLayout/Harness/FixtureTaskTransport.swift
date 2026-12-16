import Foundation
import Synchronization
import WorkspaceClient
import WorkspaceMirror
import WorkspaceProtocol

/// The Background screens' transport: the harness's `MirrorTransport`, with one thread's background
/// tasks laid over what it answers.
///
/// The mirror does not carry `backgroundTasks` rows yet, so this overlay stands in for them: it adds the
/// rows to the thread's read, the running and unseen failed counts (and `tasksSeenAt`) to every copy of
/// the thread it passes on, records the seen stamp the model writes, and answers `backgroundTask.stop`
/// with the named rows as `stopping`. Once the mirror carries `backgroundTasks`, the screens apply the
/// rows as `StoredChange`s and this file goes.
nonisolated final class FixtureTaskTransport: WorkspaceTransport {
  let incoming: AsyncStream<Data>
  private let base: MirrorTransport
  private let threadId: String
  private let continuation: AsyncStream<Data>.Continuation
  private let state: Mutex<State>
  private let pump: Mutex<Task<Void, Never>?> = Mutex(nil)

  private struct State {
    var tasks: [BackgroundTask]
    var seenAt: String?
  }

  /// `tasks` are `threadId`'s rows, as the Mac would have them.
  init(base: MirrorTransport, threadId: String, tasks: [BackgroundTask]) {
    self.base = base
    self.threadId = threadId
    state = Mutex(State(tasks: tasks))
    (incoming, continuation) = AsyncStream.makeStream(of: Data.self)
    let task = Task { [weak self] in
      for await line in base.incoming {
        guard let self else { return }
        self.continuation.yield(self.patched(line))
      }
      self?.continuation.finish()
    }
    pump.withLock { $0 = task }
  }

  /// The fixture's three rows for `threadId`, timed from now: a dev server with its URL and a type
  /// check running, and a test watcher that failed.
  static func fixtureTasks(threadId: String, now: Date = Date()) -> [BackgroundTask] {
    func ago(_ seconds: TimeInterval) -> String { Timestamp.string(from: now.addingTimeInterval(-seconds)) }
    return [
      BackgroundTask(
        id: "task-dev", threadId: threadId, runtime: "claude", nativeId: "native-dev", title: "npm run dev",
        details: ["v": 1, "command": "npm run dev", "url": "http://localhost:5173"], startedAt: ago(724),
        updatedAt: ago(724)),
      BackgroundTask(
        id: "task-tsc", threadId: threadId, runtime: "claude", nativeId: "native-tsc",
        title: "npx tsc --watch --noEmit", details: ["v": 1, "command": "npx tsc --watch --noEmit"],
        startedAt: ago(700), updatedAt: ago(700)),
      BackgroundTask(
        id: "task-test", threadId: threadId, runtime: "claude", nativeId: "native-test",
        status: BackgroundTask.State.failed.rawValue, endReason: "exited", title: "npm test -- --watch",
        details: ["v": 1, "command": "npm test -- --watch", "exitCode": 1], startedAt: ago(900),
        endedAt: ago(180), updatedAt: ago(180)),
    ]
  }

  func send(_ line: Data) async throws {
    guard let command = try? JSONCoding.decoder.decode(CommandEnvelope.self, from: line) else {
      return try await base.send(line)
    }
    if command.method == WorkspaceProtocol.Method.backgroundTaskStop.rawValue {
      continuation.yield(try stop(command))
      return
    }
    if command.method == WorkspaceProtocol.Method.threadUpdate.rawValue,
      let params = try? command.params?.decode(ThreadUpdate.Params.self), params.threadId == threadId,
      let stamp = params.tasksSeenAt
    {
      // Recorded before the mirror answers, so its reply and its `thread.updated` carry the new counts.
      state.withLock { state in state.seenAt = max(state.seenAt ?? stamp, stamp) }
    }
    try await base.send(line)
  }

  func close() async {
    pump.withLock { $0?.cancel() }
    continuation.finish()
    await base.close()
  }

  /// The named open rows as `stopping`, kept so on every later read.
  private func stop(_ command: CommandEnvelope) throws -> Data {
    let params = try command.params?.decode(BackgroundTaskStop.Params.self) ?? BackgroundTaskStop.Params()
    let stamp = Timestamp.now()
    let stopped = state.withLock { state in
      var stopped: [BackgroundTask] = []
      for index in state.tasks.indices where state.tasks[index].isOpen {
        let row = state.tasks[index]
        let named =
          params.taskId == row.id || (params.all == true && params.threadId == row.threadId)
        guard named else { continue }
        state.tasks[index].status = BackgroundTask.State.stopping.rawValue
        state.tasks[index].stopRequestedAt = stamp
        state.tasks[index].updatedAt = stamp
        stopped.append(state.tasks[index])
      }
      return stopped
    }
    return try NDJSON.encodeLine(
      ResponseEnvelope.success(
        command.requestId, result: try JSONValue(encoding: BackgroundTaskStop.Result(tasks: stopped))))
  }

  /// `line` with every copy of the thread given its task counts, and the thread's read given its rows.
  /// A line this cannot read passes unchanged.
  private func patched(_ line: Data) -> Data {
    guard let value = try? JSONCoding.decoder.decode(JSONValue.self, from: line) else { return line }
    let (tasks, seenAt) = state.withLock { ($0.tasks, $0.seenAt) }
    let result = patch(value, tasks: tasks, seenAt: seenAt)
    guard result != value, let encoded = try? NDJSON.encodeLine(result) else { return line }
    return encoded
  }

  private func patch(_ value: JSONValue, tasks: [BackgroundTask], seenAt: String?) -> JSONValue {
    switch value {
    case .array(let elements):
      return .array(elements.map { patch($0, tasks: tasks, seenAt: seenAt) })
    case .object(var members):
      for (key, member) in members { members[key] = patch(member, tasks: tasks, seenAt: seenAt) }
      // A thread row: its id, and the columns only a thread has.
      if members["id"]?.stringValue == threadId, members["nativeThreadId"] != nil {
        members = counted(members, tasks: tasks, seenAt: seenAt)
      }
      // A `thread.read` result: the thread with its turns and items.
      if members["thread"]?["id"]?.stringValue == threadId, members["turns"] != nil, members["items"] != nil,
        let rows = try? JSONValue(encoding: tasks)
      {
        members["backgroundTasks"] = rows
      }
      return .object(members)
    default:
      return value
    }
  }

  /// The thread's `activity` with the open rows and the failures ended after `seenAt`, and its stamp.
  private func counted(
    _ thread: [String: JSONValue], tasks: [BackgroundTask], seenAt: String?
  ) -> [String: JSONValue] {
    var thread = thread
    var activity = thread["activity"]?.objectValue ?? [:]
    if activity["lastActivityAt"] == nil { activity["lastActivityAt"] = thread["createdAt"] ?? .string("") }
    let failed = tasks.filter { row in
      row.isFailure && (seenAt.map { (row.endedAt ?? row.updatedAt) > $0 } ?? true)
    }
    activity["runningTasks"] = .number(Double(tasks.filter(\.isOpen).count))
    activity["failedTasks"] = .number(Double(failed.count))
    thread["activity"] = .object(activity)
    if let seenAt { thread["tasksSeenAt"] = .string(seenAt) }
    return thread
  }
}
