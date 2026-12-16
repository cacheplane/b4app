import Foundation
import WorkspaceProtocol
import WorkspaceStorage

/// Stop is a request (the background tasks design, rule 4): the row goes `stopping` and the adapter is
/// asked; the row ends only when the runtime says it ended. A stop the runtime does not confirm goes
/// back to `running` at once (the adapter refused) or after `timing.stopFallback`.
extension BackgroundTaskService {
  /// Ask the runtime to stop one task. The row after the request: `stopping`, or as it was when it is
  /// ended already or a stop is under way.
  public func stop(taskId: String) async throws -> [BackgroundTask] {
    guard !closed, let row = try database.backgroundTask(id: taskId),
      let thread = try database.thread(id: row.threadId), thread.userDeletedAt == nil
    else { throw WorkspaceError(.notFound, "No such background task.") }
    return [try await requestStop(row, thread: thread, reason: nil)]
  }

  /// The `backgroundTask.stop` command: one task by `taskId`, or every open task of `threadId` with
  /// `all: true`. Both the socket and the relay come here.
  public func stop(_ params: BackgroundTaskStop.Params) async throws -> BackgroundTaskStop.Result {
    if let taskId = params.taskId { return .init(tasks: try await stop(taskId: taskId)) }
    guard let threadId = params.threadId, params.all == true else {
      throw WorkspaceError(
        .protocolInvalid, "backgroundTask.stop needs taskId, or threadId with all: true.")
    }
    guard !closed, let thread = try database.thread(id: threadId), thread.userDeletedAt == nil else {
      throw WorkspaceError(.notFound, "No such thread.")
    }
    return .init(tasks: await stopAll(threadId: threadId, reason: "userStop"))
  }

  /// Ask the runtime to stop every open task of a thread; `reason` (`userStop` or `threadDeleted`) is the
  /// end reason each ends with. A task that cannot be asked does not hold up the others. The thread's
  /// tasks, as they stand afterwards.
  public func stopAll(threadId: String, reason: String) async -> [BackgroundTask] {
    guard !closed, let thread = try? database.thread(id: threadId),
      let open = try? database.openBackgroundTasks(threadId: threadId)
    else { return [] }
    var rows: [BackgroundTask] = []
    for row in open {
      guard !closed else { break }
      do {
        rows.append(try await requestStop(row, thread: thread, reason: reason))
      } catch {
        let code = (error as? WorkspaceError)?.code ?? .cancellationUnconfirmed
        await publishStopFailure(row, thread: thread, code: code)
        if let current = try? database.backgroundTask(id: row.id) { rows.append(current) }
      }
    }
    return rows
  }

  private func requestStop(
    _ known: BackgroundTask, thread: ConversationThread, reason: String?
  ) async throws -> BackgroundTask {
    guard !closed else { throw WorkspaceError(.notFound, "No such background task.") }
    // Read again: the caller may have waited. No await lies between this read and the write.
    guard let row = try database.backgroundTask(id: known.id) else {
      throw WorkspaceError(.notFound, "No such background task.")
    }
    guard row.status == BackgroundTask.State.running.rawValue else { return row }
    guard
      let stopping = try database.updateOpenBackgroundTask(
        id: row.id,
        {
          $0.status = BackgroundTask.State.stopping.rawValue
          $0.stopRequestedAt = Timestamp.now()
        })
    else { return row }
    if let reason { pendingStopReasons[row.id] = reason }
    armStopFallback(row.id)
    await publishChanged(stopping, thread: thread)
    // The row may have ended, or the service closed, while the change was published.
    guard !closed, let current = try database.backgroundTask(id: row.id), current.isOpen else {
      return (try? database.backgroundTask(id: row.id)) ?? stopping
    }
    guard let stopper else {
      await revertToRunning(row.id, thread: thread)
      throw WorkspaceError(.cancellationUnconfirmed, "No runtime can stop this task.")
    }
    do {
      try await stopper(current, thread)
    } catch {
      await revertToRunning(row.id, thread: thread)
      throw error
    }
    return (try? database.backgroundTask(id: row.id)) ?? current
  }

  private func armStopFallback(_ id: String) {
    let fallback = timing.stopFallback
    generation += 1
    let token = generation
    stopTimers[id]?.task.cancel()
    stopTimers[id] = (
      token,
      Task { [weak self] in
        try? await Task.sleep(for: fallback)
        if Task.isCancelled { return }
        await self?.stopFallbackExpired(id, token: token)
      }
    )
  }

  func cancelStopTimer(_ id: String) {
    stopTimers.removeValue(forKey: id)?.task.cancel()
  }

  private func stopFallbackExpired(_ id: String, token: Int) async {
    guard !closed, stopTimers[id]?.token == token else { return }
    stopTimers[id] = nil
    guard let row = try? database.backgroundTask(id: id), row.status == "stopping",
      let thread = try? database.thread(id: row.threadId)
    else { return }
    await revertToRunning(id, thread: thread)
    guard !closed else { return }
    await publishStopFailure(row, thread: thread, code: .cancellationUnconfirmed)
  }

  /// A stop that did not happen: `running` again with no stop requested, and no end reason pending.
  private func revertToRunning(_ id: String, thread: ConversationThread) async {
    guard !closed else { return }
    cancelStopTimer(id)
    pendingStopReasons[id] = nil
    guard
      let before = try? database.backgroundTask(id: id), before.status == "stopping",
      let reverted = try? database.updateOpenBackgroundTask(
        id: id,
        {
          guard $0.status == BackgroundTask.State.stopping.rawValue else { return }
          $0.status = BackgroundTask.State.running.rawValue
          $0.stopRequestedAt = nil
        }), reverted != before
    else { return }
    await publishChanged(reverted, thread: thread)
  }

  private func publishStopFailure(
    _ row: BackgroundTask, thread: ConversationThread, code: ErrorCode
  ) async {
    guard !closed else { return }
    await publish(
      AdapterEvent(
        kind: .adapterError, connectionId: thread.connectionId, threadId: thread.id,
        payload: [
          "message": .string("\(row.title) did not stop."), "errorCode": .string(code.rawValue),
          "willRetry": false, "backgroundTaskId": .string(row.id),
        ]))
  }
}
