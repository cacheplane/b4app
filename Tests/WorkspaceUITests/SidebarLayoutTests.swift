import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The Mac sidebar's list as one pure value: cards first, then the rows in their sections or under
/// their project headings, the gaps between them, the counts and the empty line.
@Suite struct SidebarLayoutTests {
  private func stamp(_ minute: Int) -> String {
    Timestamp.string(from: Date(timeIntervalSince1970: 1_793_000_000 + Double(minute) * 60))
  }

  private enum Kind { case approve, reply, failed, finished, working, quiet }

  private func thread(
    _ id: String, _ kind: Kind, at minute: Int = 0, read: Bool = false, pinned: Bool = false,
    archived: Bool = false, environment: String? = nil
  ) -> ConversationThread {
    let turn = "u-\(id)"
    let activity: ThreadActivity
    var readTurn: String?
    switch kind {
    case .approve:
      activity = ThreadActivity(pendingRequests: 1, pendingApprovals: 1, lastActivityAt: stamp(minute))
    case .reply:
      activity = ThreadActivity(pendingRequests: 1, lastActivityAt: stamp(minute))
    case .failed:
      activity = ThreadActivity(
        latestTurnId: turn, latestTurnStatus: .terminal, latestTurnOutcome: .failed,
        lastActivityAt: stamp(minute))
      if read { readTurn = turn }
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
      readTurn = turn
    }
    return ConversationThread(
      id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: id, pinned: pinned, archived: archived,
      createdAt: stamp(0), updatedAt: stamp(0), environmentId: environment, readTurnId: readTurn,
      activity: activity)
  }

  private func input(
    _ threads: [ConversationThread], arrangement: ViewSettings.Arrangement = .needsYouFirst,
    environments: [WorkEnvironment] = [], showArchived: Bool = false, filter: SidebarFilter? = nil,
    dismissed: Set<String> = [], heldCard: String? = nil, selection: ListLayout.Selection? = nil,
    collapsed: Set<String> = []
  ) -> SidebarLayout.Input {
    SidebarLayout.Input(
      threads: threads, environments: environments, arrangement: arrangement, showArchived: showArchived,
      filter: filter, dismissed: dismissed, heldCard: heldCard, selection: selection, collapsed: collapsed)
  }

  private func ids(_ input: SidebarLayout.Input) -> [String] {
    SidebarLayout.build(input).items.map(\.id)
  }

  private let projects = [
    WorkEnvironment(id: "pz", name: "zulu"),
    WorkEnvironment(id: "pa", name: "Alpha"),
  ]

  @Test func cardsComeFirstMostUrgentFirst() {
    let threads = [
      thread("q", .quiet, at: 1), thread("w", .working, at: 2), thread("d", .finished, at: 3),
      thread("f", .failed, at: 4), thread("r", .reply, at: 5), thread("a", .approve, at: 6),
    ]
    #expect(
      ids(input(threads)) == [
        "card-a", "card-r", "card-f", "gap-cards", "row-d", "gap-working", "row-w", "gap-quiet", "row-q",
      ])
  }

  @Test func aReadFailureIsARowInTheTopSection() {
    let threads = [thread("x", .failed, at: 2, read: true), thread("d", .finished, at: 1)]
    let built = SidebarLayout.build(input(threads))
    #expect(built.items.map(\.id) == ["row-x", "row-d"])
    #expect(built.counts.needYou == 0)
  }

  @Test func aDismissedCardIsARowWhereItsStatePutsIt() {
    let threads = [thread("a", .approve, at: 1), thread("d", .finished, at: 2)]
    let built = SidebarLayout.build(input(threads, dismissed: ["a"]))
    #expect(built.items.map(\.id) == ["row-a", "row-d"])
    #expect(built.counts.needYou == 1)
  }

  @Test func theHeldFailedCardStaysACard() {
    let threads = [thread("x", .failed, at: 1, read: true)]
    #expect(ids(input(threads, heldCard: "x")) == ["card-x"])
    #expect(ids(input(threads, heldCard: nil)) == ["row-x"])
  }

  @Test func theHeldCardCountsAndShowsUnderNeedYou() {
    let threads = [thread("x", .failed, at: 1, read: true), thread("d", .finished, at: 2)]
    let held = input(threads, filter: .needYou, heldCard: "x")
    #expect(SidebarLayout.build(held).counts.needYou == 1)
    #expect(ids(held) == ["card-x"])
  }

  @Test func onlyAFailedThreadCanBeHeld() {
    let threads = [thread("w", .working, at: 1)]
    #expect(ids(input(threads, heldCard: "w")) == ["row-w"])
  }

  @Test func gapsAppearOnlyBetweenTwoPresentSections() {
    #expect(ids(input([thread("w", .working)])) == ["row-w"])
    #expect(
      ids(input([thread("a", .approve), thread("q", .quiet)])) == [
        "card-a", "gap-cards", "gap-quiet", "row-q",
      ])
    #expect(
      ids(input([thread("d", .finished), thread("q", .quiet)])) == ["row-d", "gap-quiet", "row-q"])
  }

  @Test func theCountsIgnoreTheFilterAndArchivedThreads() {
    let threads = [
      thread("a", .approve), thread("r", .reply), thread("w", .working), thread("d", .finished),
      thread("q", .quiet), thread("old", .approve, archived: true),
      thread("oldw", .working, archived: true),
    ]
    let expected = SidebarLayout.Counts(needYou: 2, working: 1, finished: 1)
    #expect(SidebarLayout.build(input(threads)).counts == expected)
    #expect(SidebarLayout.build(input(threads, showArchived: true, filter: .working)).counts == expected)
    #expect(expected[.needYou] == 2 && expected[.working] == 1 && expected[.finished] == 1)
  }

  @Test func aFilterShowsOnlyItsThreads() {
    let threads = [
      thread("a", .approve, at: 3), thread("r", .reply, at: 2), thread("w", .working),
      thread("d", .finished), thread("q", .quiet),
    ]
    #expect(ids(input(threads, filter: .working)) == ["row-w"])
    #expect(ids(input(threads, filter: .finished)) == ["row-d"])
    #expect(ids(input(threads, filter: .needYou)) == ["card-a", "card-r"])
    #expect(ids(input(threads, filter: .needYou, dismissed: ["r"])) == ["card-a", "gap-cards", "row-r"])
  }

  @Test func aFilterWithNothingToShowSaysSo() {
    let threads = [thread("d", .finished)]
    #expect(SidebarLayout.build(input(threads, filter: .working)).items == [.empty("Nothing is working.")])
    #expect(SidebarLayout.build(input(threads, filter: .needYou)).items == [.empty("Nothing needs you.")])
    #expect(
      SidebarLayout.build(input([thread("w", .working)], filter: .finished)).items == [
        .empty("Nothing has finished.")
      ])
  }

  @Test func noThreadsAtAllSaysSo() {
    #expect(SidebarLayout.build(input([])).items == [.empty("No threads yet.")])
  }

  @Test func archivedRowsFollowA24PointGapAndHideUnderAFilter() {
    let threads = [
      thread("d", .finished, at: 5), thread("old1", .quiet, at: 1, archived: true),
      thread("old2", .quiet, at: 2, archived: true),
    ]
    let built = SidebarLayout.build(input(threads, showArchived: true))
    #expect(built.items.map(\.id) == ["row-d", "gap-archived", "row-old2", "row-old1"])
    #expect(built.items[1] == .gap(id: "gap-archived", height: 24))
    #expect(ids(input(threads, showArchived: true, filter: .finished)) == ["row-d"])
    #expect(ids(input(threads)) == ["row-d"])
    // With nothing above, the archived block has no gap and is not an empty list.
    #expect(
      ids(input([thread("old", .quiet, archived: true)], showArchived: true)) == ["row-old"])
  }

  /// Cards followed only by the archived block: one 24 pt gap before it, and no 8 pt gap after the
  /// cards.
  @Test func cardsThenOnlyArchivedRowsHaveOneGap() {
    let threads = [thread("a", .approve, at: 5), thread("old", .quiet, at: 1, archived: true)]
    let built = SidebarLayout.build(input(threads, showArchived: true))
    #expect(built.items.map(\.id) == ["card-a", "gap-archived", "row-old"])
    #expect(built.items[1] == .gap(id: "gap-archived", height: 24))
  }

  @Test func thePhonesGapsAreItsOwn() {
    var phone = input(
      [
        thread("a", .approve), thread("d", .finished), thread("w", .working), thread("q", .quiet),
        thread("old", .quiet, archived: true),
      ], showArchived: true)
    phone.metrics = .phone
    let gaps = SidebarLayout.build(phone).items.compactMap { item -> CGFloat? in
      if case .gap(_, let height) = item { height } else { nil }
    }
    #expect(gaps == [16, 16, 16, 24])
  }

  /// Under "By environment" a row is ranked by its real state, so the selected row's hold changes
  /// neither its place nor its identity.
  @Test func byProjectTheSelectedRowIsRankedByItsRealState() {
    let threads = [
      thread("s", .quiet, at: 1, environment: "pa"), thread("q", .quiet, at: 2, environment: "pa"),
    ]
    let held = ListLayout.Selection(threadId: "s", held: .finished)
    let built = SidebarLayout.build(
      input(threads, arrangement: .byEnvironment, environments: projects, selection: held))
    let row = built.items.first { $0.id == "row-s" }
    #expect(row?.identity == "row-s-quiet")
    #expect(built == SidebarLayout.build(input(threads, arrangement: .byEnvironment, environments: projects)))
  }

  @Test func byProjectDrawsCardsThenHeadingsInNameOrder() {
    let threads = [
      thread("a", .approve, at: 9, environment: "pz"),
      thread("z1", .finished, at: 1, environment: "pz"),
      thread("p1", .working, at: 2, environment: "pa"),
      thread("n1", .finished, at: 3),
    ]
    let built = SidebarLayout.build(
      input(threads, arrangement: .byEnvironment, environments: projects))
    #expect(
      built.items.map(\.id) == [
        "card-a", "gap-cards", "heading-pa", "row-p1", "heading-pz", "row-z1", "heading-other", "row-n1",
      ])
    guard case .card(_, let project) = built.items[0] else {
      Issue.record("The first item is a card")
      return
    }
    #expect(project == "zulu")
    guard case .card(_, let none) = SidebarLayout.build(input([thread("a", .approve)])).items[0] else {
      Issue.record("The first item is a card")
      return
    }
    #expect(none == nil)
    let loose = SidebarLayout.build(
      input([thread("a", .approve)], arrangement: .byEnvironment, environments: projects))
    guard case .card(_, let noFolder) = loose.items[0] else {
      Issue.record("The first item is a card")
      return
    }
    #expect(noFolder == "No folder")
  }

  @Test func aProjectOfOnlyCardsHasNoHeading() {
    let threads = [thread("a", .approve, environment: "pz"), thread("d", .finished, environment: "pa")]
    #expect(
      ids(input(threads, arrangement: .byEnvironment, environments: projects)) == [
        "card-a", "gap-cards", "heading-pa", "row-d",
      ])
  }

  @Test func aProjectHiddenByTheFilterHasNoHeading() {
    let threads = [thread("w", .working, environment: "pz"), thread("d", .finished, environment: "pa")]
    #expect(
      ids(input(threads, arrangement: .byEnvironment, environments: projects, filter: .working)) == [
        "heading-pz", "row-w",
      ])
  }

  @Test func aCollapsedProjectHasNoRows() {
    let threads = [thread("d", .finished, environment: "pa"), thread("w", .working, environment: "pz")]
    let built = SidebarLayout.build(
      input(threads, arrangement: .byEnvironment, environments: projects, collapsed: ["pa"]))
    #expect(built.items.map(\.id) == ["heading-pa", "heading-pz", "row-w"])
    guard case .heading(_, let collapsed, let rollup) = built.items[0] else {
      Issue.record("The first item is a heading")
      return
    }
    #expect(collapsed)
    #expect(rollup?.thread.id == "d")
    guard case .heading(_, let openCollapsed, let openRollup) = built.items[1] else {
      Issue.record("The second item is a heading")
      return
    }
    #expect(!openCollapsed)
    #expect(openRollup == nil)
  }

  @Test func aCollapsedProjectRollsUpItsMostUrgentRowNotACard() {
    let threads = [
      thread("a", .approve, at: 3, environment: "pa"), thread("r", .reply, at: 2, environment: "pa"),
      thread("w", .working, at: 1, environment: "pa"),
    ]
    let built = SidebarLayout.build(
      input(
        threads, arrangement: .byEnvironment, environments: projects, dismissed: ["r"],
        collapsed: ["pa"]))
    #expect(built.items.map(\.id) == ["card-a", "gap-cards", "heading-pa"])
    guard case .heading(_, _, let rollup) = built.items[2] else {
      Issue.record("The last item is a heading")
      return
    }
    #expect(rollup?.thread.id == "r")
    #expect(rollup?.state == .reply)
    #expect(rollup?.needsOwner == true)
  }

  @Test func anAllQuietCollapsedProjectHasNoRollup() {
    let threads = [thread("q", .quiet, environment: "pa")]
    let built = SidebarLayout.build(
      input(threads, arrangement: .byEnvironment, environments: projects, collapsed: ["pa"]))
    #expect(built.items.map(\.id) == ["heading-pa"])
    guard case .heading(_, true, let rollup) = built.items[0] else {
      Issue.record("The only item is a collapsed heading")
      return
    }
    #expect(rollup == nil)
  }

  @Test func theSelectedRowKeepsItsHold() {
    let threads = [thread("d", .finished, at: 5), thread("s", .quiet, at: 1), thread("q", .quiet, at: 2)]
    let held = ListLayout.Selection(threadId: "s", held: .finished)
    #expect(ids(input(threads, selection: held)) == ["row-d", "row-s", "gap-quiet", "row-q"])
    #expect(ids(input(threads)) == ["row-d", "gap-quiet", "row-q", "row-s"])
  }

  @Test func pinnedThreadsLeadTheirState() {
    let threads = [
      thread("d", .finished, at: 9), thread("dp", .finished, at: 1, pinned: true),
      thread("w", .working, at: 9), thread("a", .approve, at: 1),
    ]
    #expect(
      ids(input(threads, dismissed: ["a"])) == ["row-a", "row-dp", "row-d", "gap-working", "row-w"])
  }

  @Test func aRowThatChangesStateHasANewIdentity() {
    let working = SidebarLayout.build(input([thread("w", .working)])).items[0]
    let quiet = SidebarLayout.build(input([thread("w", .quiet)])).items[0]
    #expect(working.id == "row-w" && quiet.id == "row-w")
    #expect(working.identity == "row-w-working")
    #expect(quiet.identity == "row-w-quiet")
    #expect(SidebarLayout.Item.gap(id: "gap-cards", height: 8).identity == "gap-cards")
  }
}
