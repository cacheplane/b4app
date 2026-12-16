import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

// MARK: - Builders

private func at(_ n: Int) -> String {
  Timestamp.string(from: Date(timeIntervalSince1970: 1_793_000_000 + Double(n) * 60))
}

/// A thread; `approvals` above zero makes it need the owner (approve).
private func thread(_ id: String, approvals: Int = 0, archived: Bool = false) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: id, archived: archived,
    createdAt: at(0), updatedAt: at(0),
    activity: ThreadActivity(
      latestTurnId: nil, latestTurnStatus: nil, latestTurnOutcome: nil, pendingRequests: approvals,
      pendingApprovals: approvals, lastActivityAt: at(1)))
}

/// A transport listing `threads`, each readable.
private func transport(_ threads: [ConversationThread]) -> ScriptedTransport {
  let transport = ScriptedTransport()
  transport.set(threads: threads)
  for thread in threads {
    transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
  }
  return transport
}

/// A connected model with tabs on (the iPhone), on `preferences`.
@MainActor
private func connected(
  _ transport: ScriptedTransport, preferences: any LocalPreferences = InMemoryPreferences()
) async throws -> WorkspaceModel {
  let model = WorkspaceModel(transportProvider: { transport }, preferences: preferences)
  model.tabsEnabled = true
  model.isDetailOnScreen = true
  model.connect()
  try #require(await model.settledLink() == .ready)
  return model
}

/// Applies a changed row as the coordinator would announce it, and has later reads return it.
@MainActor
private func update(_ transport: ScriptedTransport, _ thread: ConversationThread) throws {
  transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
  transport.emit(try .threadUpdated(thread))
}

@MainActor
private func delete(_ transport: ScriptedTransport, _ model: WorkspaceModel, _ id: String) async throws {
  var gone = thread(id)
  gone.userDeletedAt = at(5)
  transport.emit(try .threadUpdated(gone))
  try await waitUntil("\(id) deleted") { !model.threads.contains { $0.id == id } }
}

// MARK: - Tests

@MainActor
@Suite struct ThreadTabsModelTests {
  @Test func openingAddsTab() async throws {
    let model = try await connected(transport([thread("t1"), thread("t2")]))
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    #expect(model.tabs.ids == ["t1", "t2"])
    #expect(model.tabs.current == "t2")
    #expect(model.tabs.onScreen)
  }

  @Test func tabOpenDoesNotPromote() async throws {
    let model = try await connected(transport([thread("t1"), thread("p", approvals: 1)]))
    #expect(model.tabs.tabs == [ThreadTabs.Tab(id: "p", origin: .poppedIn)])
    await model.openThread(id: "p", from: .tab)
    #expect(model.tabs.tabs == [ThreadTabs.Tab(id: "p", origin: .poppedIn)])
    #expect(model.tabs.current == "p")
    // An explicit open makes it the owner's.
    await model.openThread(id: "p")
    #expect(model.tabs.tabs == [ThreadTabs.Tab(id: "p", origin: .opened)])
  }

  @Test func popInFollowsThreads() async throws {
    let transport = transport([thread("t1"), thread("p", approvals: 1)])
    let model = try await connected(transport)
    await model.openThread(id: "p", from: .tab)
    try update(transport, thread("p"))
    try await waitUntil("p answered") {
      model.threads.first { $0.id == "p" }?.activity?.pendingApprovals == 0
    }
    // On screen, it stays.
    #expect(model.tabs.ids == ["p"])
    await model.openThread(id: "t1")
    #expect(model.tabs.ids == ["t1"])
  }

  @Test func deletingCurrentThreadLandsOnNeighbour() async throws {
    let transport = transport([thread("t1"), thread("t2"), thread("t3")])
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    await model.openThread(id: "t3")
    await model.openThread(id: "t2", from: .tab)
    #expect(model.tabs.ids == ["t1", "t2", "t3"])
    let requests = model.sidebarRequest

    try await delete(transport, model, "t2")
    #expect(model.selectedThreadId == "t3")
    #expect(model.tabs.ids == ["t1", "t3"])
    try await waitUntil("t3 open") { model.detail?.thread.id == "t3" }
    #expect(model.tabs.current == "t3")
    #expect(model.tabs.onScreen)

    try await delete(transport, model, "t3")
    #expect(model.selectedThreadId == "t1")
    try await waitUntil("t1 open") { model.detail?.thread.id == "t1" }
    #expect(model.tabs.ids == ["t1"])
    #expect(model.sidebarRequest == requests)

    try await delete(transport, model, "t1")
    #expect(model.selectedThreadId == nil)
    #expect(model.tabs.ids.isEmpty)
    #expect(model.sidebarRequest == requests + 1)
  }

  @Test func archivingCurrentKeepsItUntilLeft() async throws {
    let transport = transport([thread("t1"), thread("t2")])
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    try update(transport, thread("t2", archived: true))
    try await waitUntil("t2 archived") { model.threads.first { $0.id == "t2" }?.archived == true }
    #expect(model.tabs.ids == ["t1", "t2"])
    await model.openThread(id: "t1")
    #expect(model.tabs.ids == ["t1"])
  }

  @Test func accountEndClearsTabs() async throws {
    let preferences = InMemoryPreferences()
    let model = try await connected(transport([thread("t1")]), preferences: preferences)
    await model.openThread(id: "t1")
    #expect(preferences.data(forKey: ThreadTabs.key) != nil)
    model.forgetWorkspace()
    #expect(model.tabs.ids.isEmpty)
    #expect(preferences.data(forKey: ThreadTabs.key) == nil)
  }

  @Test func tabsPersist() async throws {
    let preferences = InMemoryPreferences()
    let first = try await connected(
      transport([thread("t1"), thread("t2"), thread("t3")]), preferences: preferences)
    await first.openThread(id: "t1")
    await first.openThread(id: "t2")
    await first.openThread(id: "t3")
    await first.disconnect()

    // t3 is gone by the next launch: the first snapshot prunes it.
    let second = try await connected(transport([thread("t1"), thread("t2")]), preferences: preferences)
    #expect(second.tabs.ids == ["t1", "t2"])
    // A relaunch is on the list, not on a thread.
    #expect(!second.tabs.onScreen)
    await second.disconnect()
  }

  @Test func startedThreadBecomesOpenedTab() async throws {
    let transport = ScriptedTransport()
    let t1 = thread("t1")
    transport.set(connections: Phone.macConnections, threads: [t1], environments: Phone.macEnvironments)
    transport.setRead(ThreadRead.Result(thread: t1, turns: [], items: [], requests: []))
    let model = WorkspaceModel(transportProvider: { transport })
    model.tabsEnabled = true
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: "t1")
    await model.openNewThread()
    #expect(!model.tabs.onScreen)
    #expect(model.tabs.current == "t1")

    transport.script(.threadStart, [.hold])
    let task = Task {
      await model.startThread(environmentId: "p2", connectionId: "codex-1", folder: nil, text: "Go")
    }
    try await waitUntil("starting") { transport.heldCount(.threadStart) == 1 }
    let pending = try #require(model.pendingSends.values.first { $0.state == .sending })
    var started = PhoneFixture.thread(pending.threadId, owner: nil)
    started.environmentId = "p2"
    transport.setRead(ThreadRead.Result(thread: started, turns: [], items: [], requests: []))
    transport.release(.threadStart, with: Phone.started(started, pending.id))
    await task.value
    #expect(model.tabs.ids == ["t1", pending.threadId])
    #expect(model.tabs.tabs.last?.origin == .opened)
    #expect(model.tabs.current == pending.threadId)
    #expect(model.tabs.onScreen)
  }

  @Test func leavingToListKeepsAnchor() async throws {
    let model = try await connected(transport([thread("t1"), thread("t2"), thread("t3")]))
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    await model.openThread(id: "t1", from: .tab)
    await model.openThread(id: "t2", from: .tab)
    model.threadLeftScreen()
    #expect(!model.tabs.onScreen)
    #expect(model.tabs.current == "t2")
    await model.openThread(id: "t3")
    #expect(model.tabs.ids == ["t1", "t2", "t3"])

    await model.openThread(id: "t1", from: .tab)
    model.threadLeftScreen()
    await model.openThread(id: "t2")
    #expect(model.tabs.ids == ["t1", "t2", "t3"])
  }

  @Test func closingTheShownTabLandsOnANeighbourOrTheList() async throws {
    let model = try await connected(transport([thread("t1"), thread("t2")]))
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    await model.closeTab("t2")
    #expect(model.selectedThreadId == "t1")
    #expect(model.tabs.ids == ["t1"])
    #expect(model.tabs.current == "t1")
    let requests = model.sidebarRequest
    await model.closeTab("t1")
    #expect(model.tabs.ids.isEmpty)
    #expect(model.sidebarRequest == requests + 1)
  }

  @Test func closingOtherTabsKeepsOneOnScreen() async throws {
    let model = try await connected(transport([thread("t1"), thread("t2"), thread("t3")]))
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    await model.openThread(id: "t3")
    await model.closeOtherTabs(keeping: "t2")
    #expect(model.tabs.ids == ["t2"])
    #expect(model.tabs.current == "t2")
    #expect(model.tabs.onScreen)
    #expect(model.selectedThreadId == "t2")
  }

  @Test func landingOpenSkippedWhenSelectionMoved() async throws {
    let transport = transport([thread("t1"), thread("t2"), thread("t3")])
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    await model.openThread(id: "t3")
    await model.openThread(id: "t2", from: .tab)
    // A late neighbour peek is valid. Only opening the new landing is forbidden.
    func opens() -> Int { transport.recorded(.threadRead).filter { $0.params["peek"] != true }.count }
    let reads = opens()
    // t2 goes and t3 takes the screen, but the owner moves to the new-thread composer before the
    // landing opens: it must not open over the owner's choice.
    model.forget(threadId: "t2")
    #expect(model.selectedThreadId == "t3")
    model.selectedThreadId = nil
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.selectedThreadId == nil)
    #expect(opens() == reads)
  }

  @Test func landingOpenSkippedAfterAccountEnded() async throws {
    let transport = transport([thread("t1"), thread("t2"), thread("t3")])
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    await model.openThread(id: "t3")
    await model.openThread(id: "t2", from: .tab)
    // A late neighbour peek is valid. Only opening the new landing is forbidden.
    func opens() -> Int { transport.recorded(.threadRead).filter { $0.params["peek"] != true }.count }
    let reads = opens()
    model.forget(threadId: "t2")
    model.forgetWorkspace()
    try await Task.sleep(for: .milliseconds(100))
    #expect(opens() == reads)
    #expect(model.tabs.ids.isEmpty)
  }

  @Test func pendingSendKeepsItsTab() async throws {
    let transport = transport([thread("t1"), thread("t2")])
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    model.pendingSends["t2"] = PendingSend(id: "s1", threadId: "t2", text: "Go", tappedAt: Date())
    // A snapshot from before t2's start settled lacks it.
    transport.set(threads: [thread("t1")])
    try await model.refreshSnapshot()
    #expect(model.tabs.ids == ["t1", "t2"])
    #expect(model.tabs.current == "t2")
    #expect(model.selectedThreadId == "t2")
  }

  @Test func pendingThreadOpenKeepsItsTab() async throws {
    let transport = transport([thread("t1"), thread("t2")])
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    transport.script(.threadRead, [.hold])
    model.requestOpenThread("t2")
    try await waitUntil("t2 reading") { transport.heldCount(.threadRead) == 1 }
    transport.set(threads: [thread("t1")])
    try await model.refreshSnapshot()
    #expect(model.tabs.ids == ["t1", "t2"])
    #expect(model.selectedThreadId == "t2")
  }

  @Test func leavingForNewThreadDropsAnOnScreenPopIn() async throws {
    let transport = transport([thread("t1"), thread("p", approvals: 1)])
    let model = try await connected(transport)
    await model.openThread(id: "p", from: .tab)
    try update(transport, thread("p"))
    try await waitUntil("p answered") {
      model.threads.first { $0.id == "p" }?.activity?.pendingApprovals == 0
    }
    #expect(model.tabs.ids == ["p"])
    await model.openNewThread()
    #expect(model.tabs.ids.isEmpty)
  }

  @Test func notificationOpenMakesOpenedTab() async throws {
    let model = try await connected(transport([thread("t1"), thread("p", approvals: 1)]))
    #expect(model.tabs.tabs == [ThreadTabs.Tab(id: "p", origin: .poppedIn)])
    model.requestOpenThread("p")
    try await waitUntil("p open") { model.pendingThreadOpen == nil && model.detail?.thread.id == "p" }
    #expect(model.tabs.tabs == [ThreadTabs.Tab(id: "p", origin: .opened)])
    #expect(model.tabs.current == "p")
    #expect(model.tabs.onScreen)
  }

  @Test func swipeMovesToNeighbourKeepingOrigin() async throws {
    let model = try await connected(transport([thread("t1"), thread("t2"), thread("p", approvals: 1)]))
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    #expect(model.tabs.ids == ["p", "t1", "t2"])
    // No tab right of the last: nothing happens.
    await model.moveTab(.right)
    #expect(model.tabs.current == "t2")
    await model.moveTab(.left)
    #expect(model.tabs.current == "t1")
    #expect(model.detail?.thread.id == "t1")
    await model.moveTab(.left)
    #expect(model.selectedThreadId == "p")
    // Landing by a swipe keeps a popped-in tab popped in.
    #expect(model.tabs.tabs.first == ThreadTabs.Tab(id: "p", origin: .poppedIn))
    // No tab left of the first: the swipe is the system's Back, not a move.
    await model.moveTab(.left)
    #expect(model.tabs.current == "p")
  }

  /// The thread view's `.task` for a tab a swipe landed on while its read is out does not read it again.
  @Test func landingIsReadOnce() async throws {
    let transport = transport([thread("t1"), thread("t2")])
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    try await waitUntil("t1 read as a neighbour") { model.neighbourDetails["t1"] != nil }
    func reads() -> Int { transport.calls(.threadRead).filter { $0["threadId"]?.stringValue == "t1" }.count }
    let before = reads()
    transport.script(.threadRead, [.hold, .hold])
    let landing = Task { await model.moveTab(.left) }
    try await waitUntil("t1 being read") {
      model.selectedThreadId == "t1" && model.detailLoading && reads() == before + 1
    }
    await model.openShownThread(id: "t1")
    #expect(reads() == before + 1)
    while transport.heldCount(.threadRead) > 0 {
      transport.release(
        .threadRead,
        with: .result(
          try JSONValue(
            encoding: ThreadRead.Result(
              thread: thread("t1"), turns: [], items: [], requests: []))))
    }
    _ = await landing.value
    // Opening it when it is not being read still opens it.
    await model.openShownThread(id: "t2")
    #expect(model.selectedThreadId == "t2")
    #expect(model.tabs.ids == ["t1", "t2"])
  }

  @Test func turningTabsOnWithAThreadShownMakesItTheCurrentTab() async throws {
    let transport = transport([thread("t1"), thread("t2")])
    let model = WorkspaceModel(transportProvider: { transport }, preferences: InMemoryPreferences())
    model.isDetailOnScreen = true
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: "t2")
    #expect(model.tabs.ids.isEmpty)
    // A regular width turned compact (an iPad's split view, a Plus or Max rotated) with t2 on screen.
    model.tabsEnabled = true
    #expect(model.tabs.ids == ["t2"])
    #expect(model.tabs.current == "t2")
    #expect(model.tabs.onScreen)
  }

  @Test func turningTabsOnWithTheListShownKeepsTheTabsOffScreen() async throws {
    let transport = transport([thread("t1")])
    let model = WorkspaceModel(transportProvider: { transport }, preferences: InMemoryPreferences())
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: "t1")
    model.isDetailColumnShown = false
    model.tabsEnabled = true
    #expect(model.tabs.ids.isEmpty)
    #expect(!model.tabs.onScreen)
  }

  @Test func popInsArriveInAttentionOrder() async throws {
    // A request to approve outranks a reply that needs an answer, whatever the list's order.
    var reply = thread("reply")
    reply.activity?.pendingRequests = 1
    reply.activity?.lastActivityAt = at(9)
    let approve = thread("approve", approvals: 1)
    try #require(Attention.state(of: reply) == .reply && Attention.state(of: approve) == .approve)
    let expected = Attention.ordered([reply, approve]).map(\.id)
    try #require(expected == ["approve", "reply"])
    let model = try await connected(transport([thread("t1"), reply, approve]))
    #expect(model.tabs.ids == expected)
    let reversed = try await connected(transport([thread("t1"), approve, reply]))
    #expect(reversed.tabs.ids == expected)
  }

  @Test func deletingTheShownThreadWithAPendingSendLandsOnTheNeighbour() async throws {
    let transport = transport([thread("t1"), thread("t2")])
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    model.pendingSends["t2"] = PendingSend(id: "s1", threadId: "t2", text: "Go", tappedAt: Date())
    let requests = model.sidebarRequest
    try await delete(transport, model, "t2")
    #expect(model.selectedThreadId == "t1")
    #expect(model.tabs.ids == ["t1"])
    try await waitUntil("t1 open") { model.detail?.thread.id == "t1" }
    #expect(model.sidebarRequest == requests)
  }

  @Test func closingTabsThatNeedTheOwnerKeepsThemClosed() async throws {
    let approve = thread("approve", approvals: 1)
    let other = thread("other", approvals: 1)
    let model = try await connected(transport([thread("t1"), approve, other]))
    await model.openThread(id: "t1")
    #expect(Set(model.tabs.ids) == ["t1", "approve", "other"])
    await model.closeTab("approve")
    #expect(Set(model.tabs.ids) == ["t1", "other"])
    await model.closeOtherTabs(keeping: "t1")
    #expect(model.tabs.ids == ["t1"])
    // Opening one by hand brings it back as the owner's tab.
    await model.openThread(id: "approve")
    #expect(Set(model.tabs.ids) == ["t1", "approve"])
  }

  @Test func swipingRightOnTheFirstTabGoesBack() async throws {
    let model = try await connected(transport([thread("t1"), thread("t2")]))
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    let requests = model.sidebarRequest
    // The last tab has nothing on its right: nothing happens.
    await model.moveTab(.right)
    #expect(model.tabs.current == "t2" && model.sidebarRequest == requests)
    await model.moveTab(.left)
    #expect(model.tabs.current == "t1" && model.sidebarRequest == requests)
    await model.moveTab(.left)
    #expect(model.sidebarRequest == requests + 1)
  }

  @Test func disabledDoesNothing() async throws {
    let preferences = InMemoryPreferences()
    let transport = transport([thread("t1"), thread("t2"), thread("p", approvals: 1)])
    let model = WorkspaceModel(transportProvider: { transport }, preferences: preferences)
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    #expect(model.tabs.ids.isEmpty)
    #expect(preferences.data(forKey: ThreadTabs.key) == nil)
  }
}
