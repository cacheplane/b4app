import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// What the owner's agents are doing, from the states the thread list shows, for the words of a new thread's page
/// (`Greeter`). A thread's title, a command or a path is never in it.
struct WorkNow: Equatable {
  struct Item: Equatable {
    var threadId: String
    var turnId: String?
    /// Nil for a thread in no project.
    var project: String?
    /// It waits with a question, not an approval.
    var asks = false
    var at: Date?
    /// The share of its plan that is done; nil with no plan.
    var progress: Double?
  }

  var waiting: [Item] = []
  /// Failed and unread.
  var failed: [Item] = []
  /// Completed and unread.
  var finished: [Item] = []
  var working: [Item] = []
  /// Threads that are none of these and yet not quiet: a stopped turn not read, a card the owner hid, a turn on a
  /// Mac that is offline.
  var others = 0
  /// Threads with a background task that runs, or failed and has not been seen.
  var tasks = 0

  var isQuiet: Bool {
    waiting.isEmpty && failed.isEmpty && finished.isEmpty && working.isEmpty && others == 0
      && tasks == 0
  }

  static func of(
    _ threads: [ConversationThread], environments: [WorkEnvironment], dismissed: Set<String>,
    isOffline: (ConversationThread) -> Bool
  ) -> WorkNow {
    let names = Dictionary(
      environments.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    var now = WorkNow()
    for thread in threads where !thread.archived && thread.userDeletedAt == nil {
      let activity = thread.activity
      if let activity, activity.runningTasks + activity.failedTasks > 0 { now.tasks += 1 }
      var item = Item(
        threadId: thread.id, turnId: activity?.latestTurnId,
        project: thread.environmentId.flatMap { names[$0] },
        at: activity.flatMap { Timestamp.date(from: $0.lastActivityAt) },
        progress: activity?.planProgress.map { Double($0.done) / Double($0.total) })
      switch Attention.state(of: thread) {
      case .approve, .reply, .failed:
        guard Attention.needsOwner(thread) else { continue }
        guard !dismissed.contains(thread.id) else {
          now.others += 1
          continue
        }
        if Attention.state(of: thread) == .failed {
          now.failed.append(item)
        } else {
          item.asks = Attention.state(of: thread) == .reply && (activity?.pendingRequests ?? 0) > 0
          now.waiting.append(item)
        }
      case .finished:
        if activity?.latestTurnOutcome == .completed { now.finished.append(item) } else { now.others += 1 }
      case .working:
        if isWorking(thread, isOffline: isOffline) { now.working.append(item) } else { now.others += 1 }
      case .quiet: break
      }
    }
    return now
  }

  /// Whether an agent is at work in the thread: not on a Mac that cannot be reached.
  static func isWorking(_ thread: ConversationThread, isOffline: (ConversationThread) -> Bool) -> Bool {
    !thread.archived && thread.userDeletedAt == nil && Attention.state(of: thread) == .working
      && !isOffline(thread)
  }
}

extension WorkspaceModel {
  var knowsWork: Bool { link == .ready && (!relaysThroughHub || hubLinkPhase == .connected) }

  /// Nil while it is not known: until the list has loaded, and on a phone that cannot reach the hub.
  var workNow: WorkNow? {
    guard knowsWork else { return nil }
    return WorkNow.of(threads, environments: environments, dismissed: dismissedCardIds) {
      activeTurnLabel(for: $0) != nil
    }
  }
}
