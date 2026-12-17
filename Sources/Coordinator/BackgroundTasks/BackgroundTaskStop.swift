import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

/// Stop is a request (the background tasks design, rule 4): the row goes `stopping` and the adapter is
/// asked; the row ends only when the runtime says it ended. A stop the runtime does not confirm goes
/// back to `running` at once (the adapter refused) or after `timing.stopFallback`.
extension BackgroundTaskService {
  /// Ask the runtime to stop one task. The row after the request: `stopping`, or as it was when it is
  /// ended already or a stop is under way. A request that ends with the row `running` again (its
  /// fallback fired while the runtime was still being asked) throws `cancellationUnconfirmed`, so the
  /// caller hears the stop did not happen rather than reading a running row as an answer.
  public func stop(taskId: String) async throws -> [BackgroundTask] {
    guard !closed, let row = try database.backgroundTask(id: taskId),
      let thread = try database.thread(id: row.threadId), thread.userDeletedAt == nil
    else { throw WorkspaceError(.notFound, "No such background task.") }
    let wasRunning = row.status == BackgroundTask.State.running.rawValue
    let after = try await requestStop(row, thread: thread, reason: nil)
    if wasRunning, after.status == BackgroundTask.State.running.rawValue {
      throw WorkspaceError(.cancellationUnconfirmed, "\(after.title) did not stop.")
    }
    return [after]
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
        // A task that ended while it was asked did stop: no error for it.
        let current = try? database.backgroundTask(id: row.id)
        if current?.isOpen != false {
          let code = (error as? WorkspaceError)?.code ?? .cancellationUnconfirmed
          await publishStopFailure(row, thread: thread, code: code)
        }
        if let current { rows.append(current) }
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
    let token = armStopFallback(row.id)
    await publishChanged(stopping, thread: thread)
    // The row may have ended, or the service closed, while the change was published.
    guard !closed, let current = try database.backgroundTask(id: row.id), current.isOpen else {
      return (try? database.backgroundTask(id: row.id)) ?? stopping
    }
    guard let stopper else {
      await revertToRunning(row.id, token: token, thread: thread)
      throw WorkspaceError(.cancellationUnconfirmed, "No runtime can stop this task.")
    }
    do {
      try await stopper(current, thread)
    } catch {
      // The runtime may have ended the task while it was asked: that is the stop, not a failure.
      guard let after = try? database.backgroundTask(id: row.id) else { throw error }
      guard after.isOpen else { return after }
      // Only this request's own failure reverts it: after its fallback fired, or a newer stop was
      // requested, the row is that one's.
      guard stopTimers[row.id]?.token == token else { return after }
      await revertToRunning(row.id, token: token, thread: thread)
      throw error
    }
    return (try? database.backgroundTask(id: row.id)) ?? current
  }

  /// Arm the row's stop fallback; the token names this stop request.
  private func armStopFallback(_ id: String) -> Int {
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
    return token
  }

  func cancelStopTimer(_ id: String) {
    stopTimers.removeValue(forKey: id)?.task.cancel()
  }

  /// Tests: run the row's armed stop fallback now, through the same token check as its timer. False
  /// when none is armed.
  @discardableResult
  func fireStopFallback(id: String) async -> Bool {
    guard let timer = stopTimers[id] else { return false }
    timer.task.cancel()
    await stopFallbackExpired(id, token: timer.token)
    return true
  }

  private func stopFallbackExpired(_ id: String, token: Int) async {
    guard !closed, stopTimers[id]?.token == token else { return }
    // A row (or its thread) that went while the stop was asked leaves nothing behind.
    guard let row = try? database.backgroundTask(id: id), let thread = try? database.thread(id: row.threadId)
    else { return forget(id) }
    guard await revertToRunning(id, token: token, thread: thread) else { return }
    await publishStopFailure(row, thread: thread, code: .cancellationUnconfirmed)
  }

  /// A stop that did not happen: `running` again with no stop requested, and no end reason pending.
  /// Only while the stop request `token` is still the row's; true when the row was reverted.
  @discardableResult
  private func revertToRunning(_ id: String, token: Int, thread: ConversationThread) async -> Bool {
    guard !closed, stopTimers[id]?.token == token else { return false }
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
    else { return false }
    await publishChanged(reverted, thread: thread)
    return true
  }

  private func publishStopFailure(
    _ row: BackgroundTask, thread: ConversationThread, code: ErrorCode
  ) async {
    guard !closed else { return }
    await publish(
      AdapterEvent(
        kind: .adapterError, connectionId: thread.connectionId, threadId: thread.id,
        payload: [
          "message": .string(LogRedactor.redact("\(row.title) did not stop.")),
          "errorCode": .string(code.rawValue),
          "willRetry": false, "backgroundTaskId": .string(row.id),
        ]))
  }
}
