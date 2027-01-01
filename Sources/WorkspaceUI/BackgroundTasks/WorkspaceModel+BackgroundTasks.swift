import Foundation
import WorkspaceProtocol

/// An ask to show a thread's background tasks; `serial` counts the asks (`WorkspaceModel.showBackground`).
public nonisolated struct BackgroundRequest: Equatable, Sendable {
  public var threadId: String
  public var serial: Int
}

/// An ask to scroll a thread's transcript to one of its steps; `serial` counts the asks.
public nonisolated struct TranscriptReveal: Equatable, Sendable {
  public var threadId: String
  public var itemId: String
  public var serial: Int
}

/// What became of a `TranscriptReveal`. Each request a transcript takes has one.
nonisolated enum RevealOutcome: Equatable, Sendable {
  /// The row was drawn and the scroll to it was asked for. SwiftUI does not say whether a scroll arrived.
  case shown
  /// The Mac's card holds the step, and shows it there.
  case inCard
  /// The thread as read has no such item.
  case missing
  /// The item has no row, or its row was not drawn in the time a jump waits.
  case notDrawn
  /// The reader went elsewhere first: a newer request, "Jump to latest", a send, another thread or another tab.
  case superseded
}

/// How the open thread's task rows are kept: by event on the Mac, by the read on the phone.
enum BackgroundTaskMerge {
  /// `incoming` folded into `current`, sorted by `(startedAt, id)`. A terminal row never reopens, and an
  /// older row never replaces a newer one.
  static func merged(_ current: [BackgroundTask], with incoming: BackgroundTask) -> [BackgroundTask] {
    var rows = current
    if let index = rows.firstIndex(where: { $0.id == incoming.id }) {
      let existing = rows[index]
      if !existing.isOpen && incoming.isOpen { return rows }
      if incoming.updatedAt < existing.updatedAt { return rows }
      rows[index] = incoming
    } else {
      rows.append(incoming)
    }
    return sorted(rows)
  }

  /// The read's rows, each replaced by its overlay row while that row is newer. Overlay rows the read
  /// lacks are dropped: the row was pruned, or its thread was read without it.
  static func merged(read: [BackgroundTask], over overlay: [String: BackgroundTask]) -> [BackgroundTask] {
    sorted(
      read.map { row in
        if let held = overlay[row.id], held.updatedAt > row.updatedAt { return held }
        return row
      })
  }

  /// A read's rows, each kept as `current` holds it when the current row has ended and the read's is
  /// open, or when the read's is older: a read issued before an event must not undo it. Rows the read
  /// lacks are dropped, as from any read.
  static func folded(read: [BackgroundTask], over current: [BackgroundTask]) -> [BackgroundTask] {
    let held = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return sorted(
      read.map { row in
        guard let existing = held[row.id] else { return row }
        if !existing.isOpen && row.isOpen { return existing }
        if row.updatedAt < existing.updatedAt { return existing }
        return row
      })
  }

  private static func sorted(_ rows: [BackgroundTask]) -> [BackgroundTask] {
    ThreadDetail.ordered(rows)
  }
}

extension WorkspaceModel {
  /// A read's rows as the detail shows them: the overlay over them, folded against the rows the open
  /// detail already holds when the read is of that thread (an ended row never reopens, a newer row is
  /// never replaced by an older one), and a row whose Stop is still in flight as `stopping` while it is
  /// open. A terminal row is never touched.
  func readBackgroundTasks(_ read: [BackgroundTask], threadId: String) -> [BackgroundTask] {
    var rows = BackgroundTaskMerge.merged(read: read, over: taskOverlay)
    if let detail, detail.thread.id == threadId {
      rows = BackgroundTaskMerge.folded(read: rows, over: detail.backgroundTasks)
    }
    return rows.map { row in
      guard pendingStops[row.id] != nil, row.isOpen, row.state != .stopping else { return row }
      var stopping = row
      stopping.status = BackgroundTask.State.stopping.rawValue
      return stopping
    }
  }

  /// A task's row changed or was removed. The open thread's rows are patched at once; every thread is
  /// re-read, since its running and failed counts are computed on read.
  func applyBackgroundTask(_ event: AdapterEvent) {
    // An undecodable row is dropped here; the refetch below reads it from the coordinator.
    let row = try? event.payload["backgroundTask"]?.decode(BackgroundTask.self)
    guard
      let threadId = event.threadId ?? row?.threadId
        ?? event.payload["threadId"]?.stringValue
    else { return }
    switch event.kind {
    case .backgroundTaskChanged:
      if let row {
        patchBackgroundTasks(of: threadId) { BackgroundTaskMerge.merged($0, with: row) }
      }
    case .backgroundTaskRemoved:
      if let id = event.payload["id"]?.stringValue {
        patchBackgroundTasks(of: threadId) { $0.filter { $0.id != id } }
      }
    default: break
    }
    scheduleRefetch(threadId: threadId)
  }
}

// MARK: - The iPhone's page

extension WorkspaceModel {
  /// Pushes the thread's Background page, when it is the selected thread's.
  public func openBackgroundPage(threadId: String) {
    guard threadId == selectedThreadId else { return }
    backgroundPage = threadId
  }

  public func closeBackgroundPage() { backgroundPage = nil }

  /// The badge a surface shows for the listed thread's tasks.
  func taskBadge(forThread id: String) -> TaskBadge {
    let activity = threads.first { $0.id == id }?.activity
    return TaskBadge.of(
      runningTasks: activity?.runningTasks ?? 0, failedTasks: activity?.failedTasks ?? 0)
  }

  /// Whether the open detail is this thread's and holds task rows, running or ended: the capsule that
  /// opens the page.
  public func showsBackgroundCapsule(for thread: ConversationThread) -> Bool {
    guard let detail, detail.thread.id == thread.id else { return false }
    return !detail.backgroundTasks.isEmpty
  }
}

// MARK: - Show in Transcript

extension WorkspaceModel {
  /// Asks the open transcript to show the step that launched `task`. Nothing without a step, or when the
  /// task's thread is not the open one.
  public func revealInTranscript(_ task: BackgroundTask) {
    guard let itemId = task.displayItemId, detail?.thread.id == task.threadId else { return }
    transcriptReveal = TranscriptReveal(
      threadId: task.threadId, itemId: itemId, serial: (transcriptReveal?.serial ?? 0) + 1)
  }

  /// The ask no transcript has answered yet: what a transcript is given. The iPhone's pager drops a page and
  /// makes it again, and the new one does not know what the last one took.
  var unansweredReveal: TranscriptReveal? {
    transcriptReveal.flatMap { $0.serial > answeredReveal ? $0 : nil }
  }

  /// The transcript says what became of a request, which is then answered. Only the newest one's is heard, and
  /// one that came to nothing is spoken; nothing on screen changes.
  func revealed(_ request: TranscriptReveal, _ outcome: RevealOutcome) {
    answeredReveal = max(answeredReveal, request.serial)
    guard request.serial == transcriptReveal?.serial else { return }
    switch outcome {
    case .missing, .notDrawn: announce("That step is not in the transcript.")
    case .shown, .inCard, .superseded: break
    }
  }
}

// MARK: - Stop, and seen

extension WorkspaceModel {
  /// False while the thread's Mac is offline or has left the hub (the phone); always true on the Mac.
  public func canStopBackgroundTasks(in thread: ConversationThread) -> Bool {
    controlsDisabledReason(for: thread) == nil
  }

  /// Asks the runtime to stop one task. The row shows `stopping` at once; the reply's row (still
  /// `stopping`) is kept over an older read, and the row's end arrives as an event.
  public func stopBackgroundTask(id: String) async {
    guard let detail, let row = detail.backgroundTasks.first(where: { $0.id == id }),
      row.isOpen, row.state != .stopping, canStopBackgroundTasks(in: detail.thread)
    else { return }
    await requestStop(
      threadId: detail.thread.id, rows: [row], params: BackgroundTaskStop.Params(taskId: id))
  }

  /// Asks the runtime to stop every open task of the open thread.
  public func stopAllBackgroundTasks(threadId: String) async {
    guard let detail, detail.thread.id == threadId, canStopBackgroundTasks(in: detail.thread) else {
      return
    }
    let open = detail.backgroundTasks.filter { $0.isOpen && $0.state != .stopping }
    guard !open.isEmpty else { return }
    await requestStop(
      threadId: threadId, rows: open, params: BackgroundTaskStop.Params(threadId: threadId, all: true))
  }

  private func requestStop(
    threadId: String, rows: [BackgroundTask], params: BackgroundTaskStop.Params
  ) async {
    guard let client else { return }
    let generation = accountGeneration
    let before = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.status) })
    backgroundTaskNotes[threadId] = nil
    for id in before.keys { pendingStops[id] = threadId }
    patchBackgroundTasks(of: threadId) { current in
      current.map { row in
        guard before[row.id] != nil else { return row }
        var stopping = row
        stopping.status = BackgroundTask.State.stopping.rawValue
        return stopping
      }
    }
    do {
      let result = try await client.request(
        BackgroundTaskStop.self, params,
        options: Self.mutation(
          timeout: relaysThroughHub ? Self.relayTimeout(for: .backgroundTaskStop) : .seconds(30)))
      guard generation == accountGeneration else { return }
      for id in before.keys { pendingStops[id] = nil }
      for row in result.tasks {
        taskOverlay[row.id] = row
        patchBackgroundTasks(of: row.threadId) { BackgroundTaskMerge.merged($0, with: row) }
      }
    } catch {
      guard generation == accountGeneration else { return }
      for id in before.keys { pendingStops[id] = nil }
      // Only a row still showing the optimistic status goes back: an event may have moved it on.
      patchBackgroundTasks(of: threadId) { current in
        current.map { row in
          guard let status = before[row.id], row.state == .stopping else { return row }
          var restored = row
          restored.status = status
          return restored
        }
      }
      backgroundTaskNotes[threadId] = SendRules.reason(WorkspaceError.from(error), now: now())
    }
  }

  /// Tells the coordinator the owner has looked at the thread's failed tasks: once per failure set. Called
  /// only by the background view while it is on screen.
  ///
  /// The stamp is this clock's now, or the newest failed row's end in the open detail when that is later:
  /// the end comes from the Mac's clock, which can run ahead of this one, and a stamp before it would
  /// leave the failure unseen. A reply whose thread still counts a failure leaves the thread unsent, so
  /// the next appearance (or rise) sends again.
  public func markTasksSeen(threadId: String) async {
    guard let thread = threads.first(where: { $0.id == threadId }),
      (thread.activity?.failedTasks ?? 0) > 0, tasksSeenSent[threadId] == nil, let client
    else { return }
    let generation = accountGeneration
    let stamp = seenStamp(threadId: threadId)
    tasksSeenSent[threadId] = stamp
    do {
      let fresh = try await client.request(
        ThreadUpdate.self, ThreadUpdate.Params(threadId: threadId, tasksSeenAt: stamp),
        options: Self.mutation()
      ).thread
      guard generation == accountGeneration else { return }
      store(fresh)
      if (fresh.activity?.failedTasks ?? 0) > 0, tasksSeenSent[threadId] == stamp {
        tasksSeenSent[threadId] = nil
      }
    } catch {
      if generation == accountGeneration, tasksSeenSent[threadId] == stamp {
        tasksSeenSent[threadId] = nil
      }
    }
  }

  /// `now()` as a timestamp, or the newest stored end of a failed row in the open detail of `threadId`
  /// when it is later. Chosen as strings, by the coordinator's own order (`COLLATE "C"`, which is
  /// Swift's `String` order for these ASCII stamps): parsing an end into a `Date` and formatting it back
  /// can lose a millisecond, and a stamp a millisecond before the end leaves the failure unseen.
  private func seenStamp(threadId: String) -> String {
    let clock = Timestamp.string(from: now())
    guard let detail, detail.thread.id == threadId else { return clock }
    let ends = detail.backgroundTasks.filter(\.isFailure).compactMap(\.endedAt)
    return max(clock, ends.max() ?? clock)
  }

  /// A thread whose failures are all seen (or gone) can be marked seen again when one rises.
  func forgetSeenFailuresThatEnded() {
    guard !tasksSeenSent.isEmpty else { return }
    for threadId in Array(tasksSeenSent.keys)
    where (threads.first { $0.id == threadId }?.activity?.failedTasks ?? 0) == 0 {
      tasksSeenSent[threadId] = nil
    }
  }
}
