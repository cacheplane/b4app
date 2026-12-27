import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

private func minutes(_ n: Int) -> String {
  Timestamp.string(from: Date(timeIntervalSince1970: 1_793_000_000 + Double(n) * 60))
}

private func thread(
  _ id: String, connection: String = "c1", readTurnId: String? = nil, activity: ThreadActivity? = nil
) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: connection, nativeThreadId: "n-\(id)", title: id, pinned: false,
    archived: false, createdAt: minutes(0), updatedAt: minutes(0), environmentId: nil,
    readTurnId: readTurnId, activity: activity)
}

private func approving(_ id: String, at: Int = 2, connection: String = "c1") -> ConversationThread {
  thread(
    id, connection: connection,
    activity: ThreadActivity(
      latestTurnId: nil, latestTurnStatus: nil, latestTurnOutcome: nil, pendingRequests: 1,
      pendingApprovals: 1, lastActivityAt: minutes(at)))
}

private func quiet(_ id: String) -> ConversationThread {
  thread(
    id, readTurnId: "u-\(id)",
    activity: ThreadActivity(
      latestTurnId: "u-\(id)", latestTurnStatus: .terminal, latestTurnOutcome: .completed,
      pendingRequests: 0, pendingApprovals: 0, lastActivityAt: minutes(1)))
}

private func failed(_ id: String, read: Bool = false) -> ConversationThread {
  thread(
    id, readTurnId: read ? "u-\(id)" : nil,
    activity: ThreadActivity(
      latestTurnId: "u-\(id)", latestTurnStatus: .terminal, latestTurnOutcome: .failed,
      pendingRequests: 0, pendingApprovals: 0, lastActivityAt: minutes(3)))
}

private func read(_ thread: ConversationThread) -> ThreadRead.Result {
  ThreadRead.Result(thread: thread, turns: [], items: [], requests: [])
}

@MainActor
private func connected(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
  let model = WorkspaceModel(transportProvider: { transport })
  model.now = { Date(timeIntervalSince1970: 1_793_000_000 + 600) }
  model.isDetailOnScreen = true
  model.connect()
  let link = await model.settledLink()
  try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
  return model
}

@Suite(.serialized) @MainActor struct SidebarModelTests {
  private func ids(_ layout: SidebarLayout) -> [String] { layout.items.map(\.id) }

  private func layout(_ model: WorkspaceModel, filter: SidebarFilter? = nil) -> SidebarLayout {
    model.sidebarLayout(filter: filter, collapsed: [])
  }

  @Test func aDismissedCardBecomesARow() async throws {
    let transport = ScriptedTransport()
    let ap = approving("ap")
    transport.set(threads: [ap, quiet("q")])
    let model = try await connected(transport)
    #expect(ids(layout(model)).contains("card-ap"))
    #expect(!model.isCardDismissed(ap))

    model.dismissCard(ap)
    #expect(model.isCardDismissed(ap))
    #expect(ids(layout(model)).contains("row-ap"))
    #expect(!ids(layout(model)).contains("card-ap"))
  }

  @Test func aDismissedCardReturnsOnNewActivity() async throws {
    let transport = ScriptedTransport()
    let ap = approving("ap")
    transport.set(threads: [ap])
    let model = try await connected(transport)
    model.dismissCard(ap)
    #expect(ids(layout(model)).contains("row-ap"))

    let later = approving("ap", at: 5)
    transport.setRead(read(later))
    transport.emit(try .threadUpdated(later))
    try await waitUntil("new activity") {
      model.threads.first?.activity?.lastActivityAt == later.activity?.lastActivityAt
    }
    #expect(!model.isCardDismissed(later))
    #expect(ids(layout(model)).contains("card-ap"))
  }

  @Test func aFailedCardIsHeldWhileSelectedThenBecomesARow() async throws {
    let transport = ScriptedTransport()
    let failedThread = failed("fa")
    transport.set(threads: [failedThread, quiet("q")])
    transport.setRead(read(failedThread))
    transport.setRead(read(quiet("q")))
    let model = try await connected(transport)
    #expect(ids(layout(model)).contains("card-fa"))

    await model.openThread(id: "fa")
    #expect(model.heldCardThreadId == "fa")
    let readFailed = failed("fa", read: true)
    transport.setRead(read(readFailed))
    transport.emit(try .threadUpdated(readFailed))
    try await waitUntil("read") { model.threads.first { $0.id == "fa" }?.readTurnId == "u-fa" }
    #expect(ids(layout(model)).contains("card-fa"))

    await model.openThread(id: "q")
    #expect(model.heldCardThreadId == nil)
    #expect(ids(layout(model)).contains("row-fa"))
    #expect(!ids(layout(model)).contains("card-fa"))
  }

  /// At a compact width the thread covers the list, so no card can leave from under the finger: the
  /// failure the owner opened is a row when the list is back.
  @Test func aCompactWidthHoldsNoCard() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [failed("fa"), quiet("q")])
    transport.setRead(read(failed("fa")))
    let model = try await connected(transport)
    model.tabsEnabled = true
    await model.openThread(id: "fa")
    #expect(model.heldCardThreadId == nil)

    let readFailed = failed("fa", read: true)
    transport.setRead(read(readFailed))
    transport.emit(try .threadUpdated(readFailed))
    try await waitUntil("read") { model.threads.first { $0.id == "fa" }?.readTurnId == "u-fa" }
    #expect(model.heldCardThreadId == nil)
    #expect(ids(layout(model)).contains("row-fa"))
    #expect(!ids(layout(model)).contains("card-fa"))
  }

  /// An iPad that goes back to showing both columns holds the selected card again, and one that turns
  /// compact lets it go.
  @Test func leavingACompactWidthHoldsAgain() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [failed("fa"), quiet("q")])
    transport.setRead(read(failed("fa")))
    let model = try await connected(transport)
    model.tabsEnabled = true
    await model.openThread(id: "fa")
    try #require(model.heldCardThreadId == nil)

    model.tabsEnabled = false
    #expect(model.heldCardThreadId == "fa")
    model.tabsEnabled = true
    #expect(model.heldCardThreadId == nil)
  }

  @Test func selectingARowHoldsNoCard() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [approving("ap"), quiet("q")])
    transport.setRead(read(quiet("q")))
    transport.setRead(read(approving("ap")))
    let model = try await connected(transport)
    await model.openThread(id: "q")
    #expect(model.heldCardThreadId == nil)
    await model.openThread(id: "ap")
    #expect(model.heldCardThreadId == "ap")
    await model.openThread(id: "q")
    #expect(model.heldCardThreadId == nil)
  }

  /// The owner sends, switches to another app, and the turn fails: the selected thread's failure is
  /// unread while the window is inactive, so it is a card; coming back reads it, and the card stays
  /// until the selection moves.
  @Test func aFailureOnTheSelectedThreadIsHeldWhenTheOwnerReturns() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [quiet("fa"), quiet("q")])
    transport.setRead(read(quiet("fa")))
    transport.setRead(read(quiet("q")))
    let model = try await connected(transport)
    model.isDetailOnScreen = false
    await model.openThread(id: "fa")
    #expect(model.heldCardThreadId == nil)

    let unread = failed("fa")
    transport.setRead(read(unread))
    transport.emit(try .threadUpdated(unread))
    try await waitUntil("the failure") { model.threads.first { $0.id == "fa" }?.activity == unread.activity }
    #expect(ids(layout(model)).contains("card-fa"))

    model.isDetailOnScreen = true
    let readFailed = failed("fa", read: true)
    transport.setRead(read(readFailed))
    transport.emit(try .threadUpdated(readFailed))
    try await waitUntil("read") { model.threads.first { $0.id == "fa" }?.readTurnId == "u-fa" }
    #expect(ids(layout(model)).contains("card-fa"))
    #expect(layout(model).counts.needYou == 1)

    await model.openThread(id: "q")
    #expect(ids(layout(model)).contains("row-fa"))
    #expect(!ids(layout(model)).contains("card-fa"))
  }

  /// Hiding the held failed card releases the hold: the read failure is a row, and Need you no
  /// longer counts it.
  @Test func hidingTheHeldCardReleasesIt() async throws {
    let transport = ScriptedTransport()
    let failedThread = failed("fa")
    transport.set(threads: [failedThread, quiet("q")])
    transport.setRead(read(failedThread))
    let model = try await connected(transport)
    await model.openThread(id: "fa")
    let readFailed = failed("fa", read: true)
    transport.setRead(read(readFailed))
    transport.emit(try .threadUpdated(readFailed))
    try await waitUntil("read") { model.threads.first { $0.id == "fa" }?.readTurnId == "u-fa" }
    #expect(ids(layout(model)).contains("card-fa"))
    #expect(layout(model).counts.needYou == 1)

    model.dismissCard(readFailed)
    #expect(model.heldCardThreadId == nil)
    #expect(ids(layout(model)).contains("row-fa"))
    #expect(layout(model).counts.needYou == 0)
    #expect(ids(layout(model, filter: .needYou)) == ["empty"])
  }

  /// Hiding a card ends its thread's arrival, so no light laps the row it becomes.
  @Test func hidingACardEndsItsArrival() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [quiet("q")])
    let model = try await connected(transport)
    let ap = approving("ap")
    transport.emit(try .threadUpdated(ap))
    try await waitUntil("the arrival") { model.threads.contains { $0.id == "ap" } }
    #expect(model.arrival(for: ap) != nil)

    model.dismissCard(ap)
    #expect(model.arrival(for: ap) == nil)
  }

  /// Signing out forgets the hidden cards and the held one with the account's rows.
  @Test func signingOutForgetsHiddenAndHeldCards() async throws {
    let transport = ScriptedTransport()
    let ap = approving("ap")
    transport.set(threads: [ap, quiet("q")])
    transport.setRead(read(ap))
    let model = try await connected(transport)
    await model.openThread(id: "ap")
    #expect(model.heldCardThreadId == "ap")
    model.dismissCard(ap)
    #expect(!model.dismissedCards.isEmpty)

    model.forgetWorkspace()
    #expect(model.dismissedCards.isEmpty)
    #expect(model.heldCardThreadId == nil)
  }

  /// Signing out forgets what the owner had typed for a question, and which threads they had seen.
  @Test func signingOutForgetsQuestionDraftsAndSeenThreads() async throws {
    let transport = ScriptedTransport()
    let ap = approving("ap")
    transport.set(threads: [ap])
    transport.setRead(read(ap))
    let model = try await connected(transport)
    await model.openThread(id: "ap")
    var draft = QuestionDraft(questions: [])
    draft.typed["q0"] = "Half an answer"
    model.setQuestionDraft(draft, requestId: "r1")
    try #require(model.isAcknowledged(ap))

    model.forgetWorkspace()
    #expect(model.questionDrafts.isEmpty)
    #expect(!model.isAcknowledged(ap))
  }

  /// A click on a row or a card selects after the click's own update, never in it: inside the clicked
  /// button that update carries no animation, so a list change made in it (the held card turning back
  /// into a row) would move the clicked row without the list's easing.
  @Test func openingFromTheSidebarSelectsAfterTheClick() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [failed("fa"), quiet("q")])
    transport.setRead(read(failed("fa")))
    transport.setRead(read(quiet("q")))
    let model = try await connected(transport)
    await model.openThread(id: "fa")
    #expect(model.heldCardThreadId == "fa")
    var shown = 0
    model.openFromSidebar(quiet("q")) { shown += 1 }
    #expect(model.selectedThreadId == "fa")
    #expect(model.heldCardThreadId == "fa")
    try await waitUntil("selected") { model.selectedThreadId == "q" }
    #expect(shown == 1)
    #expect(model.heldCardThreadId == nil)
  }

  @Test func theCountsRespectTheConnectionFilter() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [approving("a1"), approving("a2", connection: "c2"), quiet("q")])
    let model = try await connected(transport)
    #expect(layout(model).counts.needYou == 2)
    model.connectionFilter = "c1"
    #expect(layout(model).counts.needYou == 1)
    #expect(!ids(layout(model)).contains("card-a2"))
  }

  private static func connection(_ id: String) -> Connection {
    Connection(id: id, kind: .codex, label: id, target: "", status: .ready)
  }

  /// A model filtered to `c2`, whose list hides `c1`'s threads.
  private func filteredToC2(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
    transport.set(
      connections: [Self.connection("c1"), Self.connection("c2")],
      threads: [approving("a1"), quiet("q"), approving("a2", connection: "c2")])
    let model = try await connected(transport)
    model.connectionFilter = "c2"
    #expect(ids(layout(model)) == ["card-a2"])
    return model
  }

  /// The menu no longer offers a removed connection, so a filter left on it would hide every thread.
  @Test func aSnapshotWithoutTheFilteredConnectionClearsTheFilter() async throws {
    let transport = ScriptedTransport()
    let model = try await filteredToC2(transport)
    transport.set(connections: [Self.connection("c1")], threads: [approving("a1"), quiet("q")])
    try await model.refreshSnapshot()
    #expect(model.connectionFilter == nil)
    #expect(ids(layout(model)) == ["card-a1", "gap-cards", "gap-quiet", "row-q"])
  }

  /// Clearing the filter shows another list, not a changed one: a thread the filter hid does not arrive,
  /// even one that changed in the same snapshot, and a change after it still does.
  @Test func clearingARemovedConnectionsFilterPlaysNoArrival() async throws {
    let transport = ScriptedTransport()
    let model = try await filteredToC2(transport)
    transport.set(connections: [Self.connection("c1")], threads: [approving("a1"), approving("q")])
    try await model.refreshSnapshot()
    #expect(ids(layout(model)).contains("card-q"))
    #expect(model.threads.allSatisfy { model.arrival(for: $0) == nil })

    let later = approving("later")
    transport.emit(try .threadUpdated(later))
    try await waitUntil("the arrival") { model.threads.contains { $0.id == "later" } }
    #expect(model.arrival(for: later) != nil)
  }

  @Test func aSnapshotWithTheFilteredConnectionKeepsTheFilter() async throws {
    let transport = ScriptedTransport()
    let model = try await filteredToC2(transport)
    transport.set(connections: [Self.connection("c2")], threads: [approving("a2", connection: "c2")])
    try await model.refreshSnapshot()
    #expect(model.connections.map(\.id) == ["c2"])
    #expect(model.connectionFilter == "c2")
  }

  @Test func aSnapshotThatFailsKeepsTheFilter() async throws {
    let transport = ScriptedTransport()
    let model = try await filteredToC2(transport)
    transport.script(.eventsSnapshot, [.failure(WorkspaceError(.endpointUnavailable, "The link dropped."))])
    await #expect(throws: WorkspaceError.self) { try await model.refreshSnapshot() }
    #expect(model.connectionFilter == "c2")
    #expect(ids(layout(model)) == ["card-a2"])
  }

  /// A live event about the filtered connection keeps the filter; one that makes the model read the list
  /// again, which no longer has the connection, clears it.
  @Test func aLiveChangeClearsTheFilterOnlyWhenItsConnectionIsGone() async throws {
    let transport = ScriptedTransport()
    let model = try await filteredToC2(transport)
    transport.emit(
      .connectionChanged(
        connectionId: "c2", status: .offline, authStatus: .unknown, transport: .disconnected))
    try await waitUntil("offline") { model.connection(id: "c2")?.status == .offline }
    #expect(model.connectionFilter == "c2")

    transport.set(
      connections: [Self.connection("c1"), Self.connection("c3")], threads: [approving("a1"), quiet("q")])
    transport.emit(
      .connectionChanged(
        connectionId: "c3", status: .ready, authStatus: .authenticated, transport: .connected))
    try await waitUntil("the new list") { model.connection(id: "c3") != nil }
    #expect(model.connectionFilter == nil)
    #expect(ids(layout(model)) == ["card-a1", "gap-cards", "gap-quiet", "row-q"])
  }

  @Test func aCardAsksForAttentionUntilItsThreadIsOpened() async throws {
    let transport = ScriptedTransport()
    let ap = approving("ap")
    transport.set(threads: [ap, quiet("q")])
    transport.setRead(read(ap))
    transport.setRead(read(quiet("q")))
    let model = try await connected(transport)
    #expect(model.cardAsksForAttention(ap))
    await model.openThread(id: "ap")
    #expect(!model.cardAsksForAttention(ap))
    await model.openThread(id: "q")
    #expect(!model.cardAsksForAttention(ap))

    let later = approving("ap", at: 5)
    transport.setRead(read(later))
    transport.emit(try .threadUpdated(later))
    try await waitUntil("new activity") {
      model.threads.first { $0.id == "ap" }?.activity?.lastActivityAt == later.activity?.lastActivityAt
    }
    #expect(model.cardAsksForAttention(later))
  }

  // MARK: - The prompts

  /// The rename alert and the delete confirmation close once their thread is gone, and only then.
  @Test func aPromptGoesWithItsThread() {
    let alerts = ThreadAlerts()
    alerts.renaming = quiet("t1")
    alerts.newTitle = "Half typed"
    alerts.deleting = quiet("t1")

    var archived = quiet("t1")
    archived.archived = true
    for threads in [[archived], [quiet("t2"), approving("t1")]] {
      alerts.drop(missingFrom: threads)
      #expect(alerts.renaming?.id == "t1" && alerts.deleting?.id == "t1")
      #expect(alerts.newTitle == "Half typed")
    }

    alerts.deleting = quiet("t2")
    alerts.drop(missingFrom: [quiet("t2")])
    #expect(alerts.renaming == nil)
    #expect(alerts.deleting?.id == "t2", "Each goes by its own thread")
    alerts.drop(missingFrom: [quiet("t1")])
    #expect(alerts.deleting == nil)
  }

  // MARK: - The popover

  /// A card the owner hid is a row whose popover says and offers what the card did, and names the
  /// thread's project and agent.
  @Test func thePopoverOfAThreadThatNeedsTheOwnerCarriesItsCard() async throws {
    let transport = ScriptedTransport()
    var ap = approving("ap")
    ap.environmentId = "p1"
    let request = RuntimeRequest(
      id: "r1", nativeRequestId: "n-r1", threadId: "ap", adapterGeneration: 1, kind: .commandApproval,
      state: .pending, payload: ["answerable": true, "request": ["command": "swift test"]],
      createdAt: minutes(1), updatedAt: minutes(1))
    transport.set(
      connections: [Connection(id: "c1", kind: .codex, label: "Codex", target: "", status: .ready)],
      threads: [ap, quiet("q")], environments: [WorkEnvironment(id: "p1", name: "hub")])
    transport.script(
      .threadBrief,
      [.result(try JSONValue(encoding: ThreadBrief.Result(threadId: "ap", requests: [request])))])
    let model = try await connected(transport)
    try await waitUntil("brief stored") { model.brief(for: "ap") != nil }
    try await waitUntil("projects") { !model.environments.isEmpty }
    model.dismissCard(ap)
    #expect(ids(layout(model)).contains("row-ap"))

    let card = model.cardContent(for: ap)
    #expect(card.buttons == [.allowOnce(requestId: "r1"), .deny(requestId: "r1")])
    let content = model.popoverContent(for: ap)
    #expect(content.state == .approve)
    #expect(content.body == .ask(card))
    #expect(content.actions == .card(card.buttons))
    #expect(content.statusLine == "Waiting 8 min")
    #expect(content.footer == "hub · Codex")

    let other = model.popoverContent(for: quiet("q"))
    #expect(other.footer == "Codex")
    #expect(other.actions == .archive)
  }

  /// The held failed card is one by the list's own rule, so its popover agrees with it.
  @Test func thePopoverOfTheHeldFailureCarriesItsCard() async throws {
    let transport = ScriptedTransport()
    let readFailed = failed("fa", read: true)
    transport.set(threads: [failed("fa")])
    transport.setRead(read(failed("fa")))
    let model = try await connected(transport)
    #expect(model.popoverContent(for: readFailed).actions == .archive)
    await model.openThread(id: "fa")
    try #require(model.heldCardThreadId == "fa")
    let card = model.cardContent(for: readFailed)
    #expect(model.popoverContent(for: readFailed).body == .ask(card))
    #expect(model.popoverContent(for: readFailed).actions == .card(card.buttons))
  }

  @Test func archivingFromThePopoverArchivesTheThread() async throws {
    let transport = ScriptedTransport()
    var archived = quiet("q")
    archived.archived = true
    transport.set(threads: [quiet("q")])
    transport.script(
      .threadUpdate,
      try [archived, quiet("q")].map {
        .result(try JSONValue(encoding: ThreadUpdate.Result(thread: $0)))
      })
    let model = try await connected(transport)
    await model.archiveFromList(quiet("q"), archived: true)
    await model.archiveFromList(archived, archived: false)
    let sent = transport.calls(.threadUpdate)
    #expect(sent.map { $0["threadId"]?.stringValue } == ["q", "q"])
    #expect(sent.map { $0["archived"]?.boolValue } == [true, false])
    #expect(model.lastError == nil)
  }
}
