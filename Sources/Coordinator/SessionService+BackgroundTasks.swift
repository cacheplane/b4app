import Foundation
import WorkspaceProtocol
import WorkspaceStorage

/// Background tasks in the projection (the background tasks design, "Lifecycle and reconciliation"):
/// the adapters' two task kinds go to `BackgroundTaskService`, the only writer of the rows, with the
/// app ids of the task's thread, turn and step; neither kind reaches a client. The step that launched a
/// task closes when the task is reported (rule 7).
extension SessionService {
  /// Hand a `background_task.reported` or `.snapshot` event to the service. A report's turn is its
  /// step's, else the one its native turn id names; never the thread's active turn, which may be a
  /// later one.
  func projectBackgroundTask(_ raw: AdapterEvent, thread: ConversationThread) async throws {
    guard let service = context.backgroundTasks else { return }
    let report = raw.backgroundTaskReport
    var step: DisplayItem?
    var turnId: String?
    if let report {
      if let native = report.nativeItemId {
        step = try db.displayItem(threadId: thread.id, nativeItemId: native)
      }
      turnId = step?.turnId
      if turnId == nil, let nativeTurnId = report.nativeTurnId {
        turnId = try db.turn(threadId: thread.id, nativeTurnId: nativeTurnId)?.id
      }
    }
    let row = await service.handle(raw, thread: thread, turnId: turnId, displayItemId: step?.id)
    guard report?.phase == .started, let row, let step, row.displayItemId == step.id else { return }
    try await closeLaunchingStep(step, task: row, thread: thread, service: service)
  }

  /// The step that started `task` ends now: completed (when it was still in progress) with its end
  /// stamped, carrying the task's id, announced as `tool.completed`. What it
  /// printed before the task was reported goes to the task's URL scan. A step already closed for this
  /// task is left as it is.
  private func closeLaunchingStep(
    _ step: DisplayItem, task: BackgroundTask, thread: ConversationThread, service: BackgroundTaskService
  ) async throws {
    if let native = step.nativeItemId { await flushLiveOutput(threadId: thread.id, nativeItemId: native) }
    guard let current = try db.displayItem(id: step.id) else { return }
    let closed =
      current.payload["backgroundTaskId"]?.stringValue == task.id
      && current.payload["status"]?.stringValue != "inProgress"
    guard !closed,
      let stamped = try db.updateDisplayItem(
        id: step.id,
        {
          var payload = $0.payload.objectValue ?? [:]
          payload["backgroundTaskId"] = .string(task.id)
          if payload["status"]?.stringValue == "inProgress" {
            payload["status"] = "completed"
            payload["endedAt"] = .string(Timestamp.now())
          }
          $0.payload = .object(payload)
        })
    else { return }
    let turn = try stamped.turnId.flatMap { try db.turn(id: $0) }
    var ids = ["threadId": thread.nativeThreadId]
    if let native = stamped.nativeItemId { ids["itemId"] = native }
    if let nativeTurn = turn?.nativeTurnId { ids["turnId"] = nativeTurn }
    await publishVisibleEvent(
      AdapterEvent(
        kind: .toolCompleted, connectionId: thread.connectionId, threadId: thread.id, turnId: stamped.turnId,
        nativeIds: ids,
        payload: [
          "item": stamped.payload, "role": .string(stamped.role.rawValue), "type": .string(stamped.type),
          "displayItem": try JSONValue(encoding: stamped),
        ]))
    // The step no longer counts as its turn's open work.
    if let turn, turn.openWork > 0 { try await recountOpenWork(turnId: turn.id, thread: thread) }
    if let output = stamped.payload["aggregatedOutput"]?.stringValue, !output.isEmpty {
      await service.feedOutput(taskId: task.id, text: output)
    }
  }

  /// Ask the thread's runtime to stop one task (the service's stopper). A deleted thread's tasks are
  /// stopped too, so the thread is not refused as `threadContext` would.
  func stopBackgroundTask(_ task: BackgroundTask, thread: ConversationThread) async throws {
    let current = try db.thread(id: thread.id) ?? thread
    let (_, adapter) = try connectionAndAdapter(id: current.connectionId)
    try await adapter.stopBackgroundTask(
      try sessionRef(for: current), nativeId: task.nativeId, stopHandle: task.stopHandle)
  }

  /// The threads with an open task, by id, each with its connection id. A thread that cannot be read
  /// has the empty connection id, which names no forced runtime, so its rows still end as deliberate.
  func threadsWithOpenTasks() -> [String: String] {
    do {
      var threads: [String: String] = [:]
      for threadId in Set(try db.openBackgroundTasks().map(\.threadId)) {
        threads[threadId] = (try? db.thread(id: threadId))??.connectionId ?? ""
      }
      return threads
    } catch {
      logger.error("open background task read failed: \(String(describing: error), privacy: .public)")
      return [:]
    }
  }

  /// Every runtime `shutdown` disposed was ended on purpose and took its tasks with it, except one that
  /// had to be killed with a task open (`forcedConnections`): what its tasks did is unknown.
  func endTasksOfStoppedRuntimes(_ threads: [String: String], forcedConnections: Set<String>) async {
    guard let service = context.backgroundTasks else { return }
    for (threadId, connectionId) in threads {
      await service.runtimeEnded(threadId: threadId, deliberate: !forcedConnections.contains(connectionId))
    }
  }
}
