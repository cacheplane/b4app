import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

extension SidebarLayout {
  /// The project headings' groups, in the list's order.
  var groups: [ListLayout.Group] {
    items.compactMap { if case .heading(let group, _, _) = $0 { group } else { nil } }
  }
}

/// The order and the grouping `ListLayout` gives the list, read off the layout built with them: the
/// states' order, the pins, the selected thread's hold, the archived rows, and "By environment"'s groups
/// (decision 8), by name, "No folder" last.
@Suite struct ListLayoutTests {
  private func stamp(_ minute: Int) -> String {
    Timestamp.string(from: Date(timeIntervalSince1970: 1_793_000_000 + Double(minute) * 60))
  }

  private enum Kind { case approve, reply, failed, finished, working, quiet }

  private func thread(
    _ id: String, _ kind: Kind, at minute: Int, pinned: Bool = false, archived: Bool = false,
    environment: String? = nil, runningTasks: Int = 0
  ) -> ConversationThread {
    let turn = "u-\(id)"
    let activity: ThreadActivity
    var read: String?
    switch kind {
    case .approve:
      activity = ThreadActivity(pendingRequests: 1, pendingApprovals: 1, lastActivityAt: stamp(minute))
    case .reply:
      activity = ThreadActivity(pendingRequests: 1, lastActivityAt: stamp(minute))
    case .failed:
      activity = ThreadActivity(
        latestTurnId: turn, latestTurnStatus: .terminal, latestTurnOutcome: .failed,
        lastActivityAt: stamp(minute))
    case .finished:
      activity = ThreadActivity(
        latestTurnId: turn, latestTurnStatus: .terminal, latestTurnOutcome: .completed,
        lastActivityAt: stamp(minute))
    case .working:
      activity = ThreadActivity(latestTurnId: turn, latestTurnStatus: .running, lastActivityAt: stamp(minute))
    case .quiet:
      activity = ThreadActivity(
        latestTurnId: turn, latestTurnStatus: .terminal, latestTurnOutcome: .completed,
        lastActivityAt: stamp(minute))
      read = turn
    }
    var withTasks = activity
    withTasks.runningTasks = runningTasks
    return ConversationThread(
      id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: id, pinned: pinned, archived: archived,
      createdAt: stamp(0), updatedAt: stamp(0), environmentId: environment, readTurnId: read,
      activity: withTasks)
  }

  /// The list the threads give, with every card hidden, so that each thread is a row in its rank's place
  /// or in its group; `cards` leaves the cards shown.
  private func layout(
    _ threads: [ConversationThread], _ settings: ViewSettings = ViewSettings(),
    environments: [WorkEnvironment] = [], selection: ListLayout.Selection? = nil, cards: Bool = false,
    collapsed: Set<String> = []
  ) -> SidebarLayout {
    SidebarLayout.build(
      SidebarLayout.Input(
        threads: threads, environments: environments, arrangement: settings.arrangement,
        showArchived: settings.showArchived, filter: nil, dismissed: cards ? [] : Set(threads.map(\.id)),
        heldCard: nil, selection: selection, collapsed: collapsed))
  }

  private func ids(_ layout: SidebarLayout) -> [String] { layout.items.map(\.id) }

  private func groups(
    _ threads: [ConversationThread], _ environments: [WorkEnvironment]
  ) -> [ListLayout.Group] {
    layout(threads, ViewSettings(arrangement: .byEnvironment), environments: environments).groups
  }

  private let named = [
    WorkEnvironment(id: "pz", name: "zulu"),
    WorkEnvironment(id: "pa", name: "Alpha"),
    WorkEnvironment(id: "pm", name: "mike"),
    WorkEnvironment(id: "pb", name: "alpha"),
  ]

  private var mixed: [ConversationThread] {
    [
      thread("quiet-old", .quiet, at: 1),
      thread("finished", .finished, at: 9),
      thread("working-old", .working, at: 2),
      thread("reply", .reply, at: 3),
      thread("failed", .failed, at: 8),
      thread("approve-old", .approve, at: 4),
      thread("quiet-new", .quiet, at: 7),
      thread("approve-new", .approve, at: 5),
      thread("working-new", .working, at: 6),
    ]
  }

  @Test func theStatesComeInOrderNewestFirst() {
    let below = [
      "gap-working", "row-working-new", "row-working-old", "gap-quiet", "row-quiet-new", "row-quiet-old",
    ]
    #expect(
      ids(layout(mixed)) == [
        "row-approve-new", "row-approve-old", "row-reply", "row-failed", "row-finished",
      ] + below)
    #expect(
      ids(layout(mixed, cards: true)) == [
        "card-approve-new", "card-approve-old", "card-reply", "card-failed", "gap-cards", "row-finished",
      ] + below)
  }

  @Test func aPinnedThreadSortsFirstWithinItsStateOnly() {
    let threads = [
      thread("approve", .approve, at: 1),
      thread("finished-pinned", .finished, at: 2, pinned: true),
      thread("finished", .finished, at: 9),
      thread("quiet-pinned", .quiet, at: 1, pinned: true),
      thread("working", .working, at: 3),
      thread("quiet", .quiet, at: 5),
    ]
    // A pin never lifts a thread above a more urgent state, and there is no Pinned group.
    #expect(
      ids(layout(threads)) == [
        "row-approve", "row-finished-pinned", "row-finished", "gap-working", "row-working", "gap-quiet",
        "row-quiet-pinned", "row-quiet",
      ])
  }

  @Test func archivedAreABlockOnlyWhenShown() {
    let threads = [
      thread("live", .quiet, at: 1),
      thread("archived-old", .finished, at: 2, archived: true),
      thread("archived-new", .quiet, at: 5, archived: true),
    ]
    #expect(ids(layout(threads)) == ["row-live"])

    // Shown: a final block, newest first whatever their state, in both arrangements.
    let block = ["gap-archived", "row-archived-new", "row-archived-old"]
    #expect(ids(layout(threads, ViewSettings(showArchived: true))) == ["row-live"] + block)
    let grouped = layout(threads, ViewSettings(arrangement: .byEnvironment, showArchived: true))
    #expect(ids(grouped) == ["heading-other", "row-live"] + block)
    #expect(grouped.groups.flatMap(\.threads).map(\.id) == ["live"])
  }

  /// "No threads yet." is said only when there is no live thread and no archived row is drawn.
  @Test func noThreadsYetIsNotSaidAboveArchivedRows() {
    let none = [SidebarLayout.Item.empty("No threads yet.")]
    let archivedOnly = [thread("old", .quiet, at: 1, archived: true)]
    #expect(ids(layout(archivedOnly, ViewSettings(showArchived: true))) == ["row-old"])
    #expect(layout(archivedOnly).items == none)
    #expect(layout([]).items == none)
    #expect(ids(layout([thread("q", .quiet, at: 1)])) == ["row-q"])
  }

  // MARK: By environment

  @Test func groupsSortByNameAndNoFolderIsLast() {
    let threads = [
      thread("loose", .approve, at: 9),
      thread("z", .quiet, at: 1, environment: "pz"),
      thread("m", .quiet, at: 2, environment: "pm"),
      thread("a", .quiet, at: 3, environment: "pa"),
      thread("b", .quiet, at: 4, environment: "pb"),
    ]
    let built = groups(threads, named)
    // By name, ignoring case; "Alpha" and "alpha" tie and fall back to their ids. "No folder" is last
    // although it holds the only thread that needs you.
    #expect(built.map(\.title) == ["Alpha", "alpha", "mike", "zulu", "No folder"])
    #expect(built.map(\.id) == ["pa", "pb", "pm", "pz", ListLayout.Group.noFolderId])
    #expect(built.map(\.environmentId) == ["pa", "pb", "pm", "pz", nil])
  }

  @Test func groupOrderDoesNotChangeWhenAThreadNeedsYou() {
    var threads = [
      thread("a", .quiet, at: 1, environment: "pa"),
      thread("z", .working, at: 2, environment: "pz"),
    ]
    let before = groups(threads, named).map(\.id)
    #expect(before == ["pa", "pz"])
    threads[1] = thread("z", .approve, at: 3, environment: "pz")
    #expect(groups(threads, named).map(\.id) == before)
  }

  @Test func anEnvironmentWithNoLiveThreadsHasNoGroup() {
    let threads = [
      thread("a", .quiet, at: 1, environment: "pa"),
      // Mike's only thread is archived; zulu and the second alpha have none.
      thread("m", .finished, at: 2, archived: true, environment: "pm"),
    ]
    #expect(groups(threads, named).map(\.id) == ["pa"])
    // Shown archived threads are the archived block, never a group.
    let shown = layout(
      threads, ViewSettings(arrangement: .byEnvironment, showArchived: true), environments: named)
    #expect(
      shown.groups == [
        ListLayout.Group(id: "pa", title: "Alpha", environmentId: "pa", threads: [threads[0]])
      ])
    #expect(ids(shown) == ["heading-pa", "row-a", "gap-archived", "row-m"])
    // No threads at all: no group, not even "No folder".
    #expect(groups([], named).isEmpty)
  }

  @Test func threadsInsideAGroupAreInStateOrder() {
    let threads = mixed.map { thread in
      var filed = thread
      filed.environmentId = "pa"
      return filed
    }
    let built = groups(threads, named)
    #expect(built.count == 1)
    #expect(
      built[0].threads.map(\.id) == [
        "approve-new", "approve-old", "reply", "failed", "finished", "working-new", "working-old",
        "quiet-new", "quiet-old",
      ])
  }

  @Test func aCollapsedGroupReportsItsMostUrgentState() {
    let threads = [
      thread("q", .quiet, at: 9, environment: "pa"),
      thread("w", .working, at: 8, environment: "pa"),
      thread("ap", .approve, at: 1, environment: "pa"),
      thread("f", .finished, at: 5, environment: "pz"),
      thread("q2", .quiet, at: 5, environment: "pm"),
    ]
    let built = layout(
      threads, ViewSettings(arrangement: .byEnvironment), environments: named, collapsed: ["pa", "pm", "pz"])
    let rollups = built.items.map { item -> ThreadState? in
      if case .heading(_, true, let rollup) = item { rollup?.state } else { nil }
    }
    // Alpha, mike (all quiet, so nothing to report) and zulu.
    #expect(ids(built) == ["heading-pa", "heading-pm", "heading-pz"])
    #expect(rollups == [.approve, nil, .finished])
  }

  @Test func aThreadWhoseEnvironmentIsUnknownIsUnderNoFolder() {
    let threads = [
      thread("gone", .reply, at: 2, environment: "deleted"),
      thread("loose", .quiet, at: 3),
      thread("a", .quiet, at: 1, environment: "pa"),
    ]
    let built = groups(threads, named)
    #expect(built.map(\.title) == ["Alpha", "No folder"])
    #expect(built.last?.threads.map(\.id) == ["gone", "loose"])
  }

  // MARK: The selected thread

  /// C6: the selected thread is ordered by the most urgent state it has had since it was selected
  /// (`held`), so a finished thread read on opening keeps its slot; without a hold it takes its real
  /// place. Only the order changes: `Attention.state(of:)` stays the real state.
  @Test func aHeldThreadKeepsTheSlotOfItsMostUrgentState() {
    // "t" was finished when selected and has been read since: it is quiet now.
    let threads = [
      thread("a", .approve, at: 5),
      thread("t", .quiet, at: 4),
      thread("f", .finished, at: 3),
      thread("q", .quiet, at: 9),
    ]
    let released = ["row-a", "row-f", "gap-quiet", "row-q", "row-t"]
    #expect(ids(layout(threads)) == released)

    let held = ListLayout.Selection(threadId: "t", held: .finished)
    #expect(ids(layout(threads, selection: held)) == ["row-a", "row-t", "row-f", "gap-quiet", "row-q"])
    #expect(Attention.state(of: threads[1]) == .quiet)

    // A hold of approve orders it among the approvals, newest first.
    let asks = ListLayout.Selection(threadId: "t", held: .approve)
    #expect(ids(layout(threads, selection: asks)) == ["row-a", "row-t", "row-f", "gap-quiet", "row-q"])
    var newer = threads
    newer[1] = thread("t", .quiet, at: 6)
    #expect(ids(layout(newer, selection: asks)) == ["row-t", "row-a", "row-f", "gap-quiet", "row-q"])

    // A hold never lowers a thread: the real state wins when it is more urgent.
    let stale = ListLayout.Selection(threadId: "f", held: .quiet)
    #expect(ids(layout(threads, selection: stale)) == released)
  }

  // MARK: Background tasks

  @Test func tasksNeverMoveAThread() {
    func order(_ tasks: Int) -> [String] {
      ids(
        layout([
          thread("a", .quiet, at: 3), thread("b", .quiet, at: 2, runningTasks: tasks),
          thread("c", .quiet, at: 1),
        ]))
    }
    #expect(order(0) == ["row-a", "row-b", "row-c"])
    #expect(order(1) == order(0))
  }
}
