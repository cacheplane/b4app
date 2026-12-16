import Foundation
import WorkspaceProtocol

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

  private static func sorted(_ rows: [BackgroundTask]) -> [BackgroundTask] {
    rows.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
  }
}

extension WorkspaceModel {
  /// A task's row changed or was removed. The open thread's rows are patched at once; every thread is
  /// re-read, since its running and failed counts are computed on read.
  func applyBackgroundTask(_ event: AdapterEvent) {
    let row = try? event.payload["backgroundTask"]?.decode(BackgroundTask.self)
    guard
      let threadId = event.threadId ?? row?.threadId
        ?? event.payload["threadId"]?.stringValue
    else { return }
    if var current = detail, current.thread.id == threadId {
      switch event.kind {
      case .backgroundTaskChanged:
        if let row {
          current.backgroundTasks = BackgroundTaskMerge.merged(current.backgroundTasks, with: row)
        }
      case .backgroundTaskRemoved:
        if let id = event.payload["id"]?.stringValue {
          current.backgroundTasks.removeAll { $0.id == id }
        }
      default: break
      }
      detail = current
    }
    scheduleRefetch(threadId: threadId)
  }
}
