import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

private func at(_ n: Int) -> String {
  Timestamp.string(from: Date(timeIntervalSince1970: 1_793_000_000 + Double(n) * 60))
}

private func thread(_ id: String) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: id, createdAt: at(0), updatedAt: at(0),
    activity: ThreadActivity(
      latestTurnId: nil, latestTurnStatus: nil, latestTurnOutcome: nil, pendingRequests: 0,
      pendingApprovals: 0, lastActivityAt: at(1)))
}

private func read(_ thread: ConversationThread, items: [DisplayItem] = []) -> ThreadRead.Result {
  ThreadRead.Result(thread: thread, turns: [], items: items, requests: [])
}

private func transport(_ ids: [String]) -> ScriptedTransport {
  let transport = ScriptedTransport()
  transport.set(threads: ids.map(thread))
  for id in ids { transport.setRead(read(thread(id))) }
  return transport
}

@MainActor
private func connected(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
  let model = WorkspaceModel(transportProvider: { transport })
  model.tabsEnabled = true
  model.isDetailOnScreen = true
  model.connect()
  try #require(await model.settledLink() == .ready)
  return model
}

/// A connected model with tabs on, three tabs open and t2 on screen.
@MainActor
private func onMiddleTab(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
  let model = try await connected(transport)
  await model.openThread(id: "t1")
  await model.openThread(id: "t2")
  await model.openThread(id: "t3")
  await model.openThread(id: "t2", from: .tab)
  try #require(model.tabs.ids == ["t1", "t2", "t3"])
  try #require(model.tabs.current == "t2")
  await model.neighbourRefresh?.value
  return model
}

@MainActor
@Suite struct NeighbourDetailsTests {
  @Test func promotingAPageDoesNotReplaceTheOutgoingPreviewInTheSameFrame() {
    var buffer = TabPageBuffer()
    let a = ThreadDetail(thread: thread("a"), turns: [], items: [], requests: [])
    let b = ThreadDetail(thread: thread("b"), turns: [], items: [], requests: [])
    for _ in 0..<10 {
      if !buffer.advance(current: "a", neighbours: ["b": b]) { break }
    }
    _ = buffer.advance(current: "b", neighbours: ["a": a])
    var refreshed = b
    refreshed.thread.title = "Synced while switching"
    _ = buffer.advance(current: "a", neighbours: ["b": refreshed])
    #expect(buffer.focus == "a")
    #expect(buffer.pages["b"]?.detail.thread.title == "b")

    // A later sync supersedes that peek before the offscreen refresh.
    refreshed.thread.title = "Newest"
    _ = buffer.advance(current: "a", neighbours: ["b": refreshed])
    #expect(buffer.pages["b"]?.detail == refreshed)
  }

  @Test func departureKeepsTheLiveSnapshotUntilPromotionAndReleasesItOnCancellation() {
    var buffer = TabPageBuffer()
    let a = ThreadDetail(thread: thread("a"), turns: [], items: [], requests: [])
    let b = ThreadDetail(thread: thread("b"), turns: [], items: [], requests: [])
    _ = buffer.advance(current: "a", neighbours: ["b": b])
    buffer.leave(a)
    #expect(buffer.departing == "a")
    _ = buffer.advance(current: "a", neighbours: ["b": b])
    #expect(buffer.departing == nil)
    #expect(buffer.pages["a"] == nil)

    buffer.leave(a)
    var updated = a
    updated.thread.title = "Updated"
    _ = buffer.advance(current: "b", neighbours: ["a": updated])
    #expect(buffer.departing == nil)
    #expect(buffer.pages["a"]?.detail == a)
    _ = buffer.advance(current: "b", neighbours: ["a": updated])
    #expect(buffer.pages["a"]?.detail == updated)
  }

  @Test func tabPagesPromoteTheDestinationBeforeGrowingItsNewNeighbour() throws {
    var buffer = TabPageBuffer()
    let a = ThreadDetail(thread: thread("a"), turns: [], items: [], requests: [])
    let b = ThreadDetail(thread: thread("b"), turns: [], items: [], requests: [])
    let c = ThreadDetail(thread: thread("c"), turns: [], items: [], requests: [])
    for _ in 0..<10 {
      if !buffer.advance(current: "a", neighbours: ["b": b]) { break }
    }
    #expect(buffer.pages["b"]?.limit == DenseTranscript.tabPage)
    let neighbours = ["a": a, "c": c]
    let promoted = buffer.advance(current: "b", neighbours: neighbours)
    #expect(promoted)
    #expect(buffer.focus == "b")
    #expect(buffer.pages["a"]?.limit == DenseTranscript.tabPage)
    #expect(buffer.pages["b"]?.detail == b)
    #expect(buffer.pages["c"] == nil)
    let addedNeighbour = buffer.advance(current: "b", neighbours: neighbours)
    #expect(addedNeighbour)
    let first = try #require(buffer.pages["c"]?.limit)
    #expect(first == 2)

    // A second tap and an offscreen deletion outrun the unfinished preview.
    var changed = b
    changed.thread.title = "Updated"
    for _ in 0..<10 {
      if !buffer.advance(current: "a", neighbours: ["b": changed]) { break }
    }
    #expect(buffer.focus == "a")
    #expect(buffer.pages["c"] == nil)
    #expect(buffer.pages["b"]?.detail == changed)
    let advancedAgain = buffer.advance(current: "a", neighbours: ["b": changed])
    #expect(!advancedAgain)
  }

  @Test(arguments: [false, true])
  func aSyncedRenameKeepsTheTabWidthUntilTheSlideEnds(framePaced: Bool) async throws {
    let model = try await onMiddleTab(transport(["t1", "t2", "t3"]))
    model.requestTab("t1")
    var renamed = thread("t3")
    renamed.title = "A much longer title from another device"
    model.store(renamed)
    #expect(model.threads.first { $0.id == renamed.id }?.title == "t3")
    if framePaced { model.holdTabRenames() }
    await model.settleTab("t1", dragged: false)
    if framePaced {
      #expect(model.detail?.thread.id == "t1")
      #expect(model.threads.first { $0.id == renamed.id }?.title == "t3")
      model.releaseTabRenames()
    }
    #expect(model.threads.first { $0.id == renamed.id }?.title == renamed.title)
  }

  @Test func anApprovalSupersedesAQueuedRenameImmediately() async throws {
    let model = try await onMiddleTab(transport(["t1", "t2", "t3"]))
    model.requestTab("t1")
    var other = thread("t3")
    other.title = "An older name"
    model.store(other)
    other.title = "Needs attention"
    other.activity?.pendingRequests = 1
    other.activity?.pendingApprovals = 1
    model.store(other)
    #expect(model.threads.first { $0.id == other.id } == other)
    model.requestOpenThread(other.id)
    #expect(model.threads.first { $0.id == other.id } == other)
  }

  @Test func onlyTheLastTappedPageBecomesLive() async throws {
    let transport = transport(["t1", "t2", "t3"])
    let model = try await onMiddleTab(transport)
    model.composerText = "draft on t2"
    let reads = transport.recorded(.threadRead).count
    let marks = transport.recorded(.threadMarkRead).count
    model.requestTab("t1")
    model.requestTab("t3")
    await model.settleTab("t1", dragged: false)
    #expect(model.tabDestination == "t3")
    #expect(model.tabs.current == "t2")
    #expect(model.detail?.thread.id == "t2")
    #expect(model.composerText == "draft on t2")
    #expect(transport.recorded(.threadRead).count == reads)
    #expect(transport.recorded(.threadMarkRead).count == marks)
    await model.settleTab("t3", dragged: false)
    #expect(model.tabDestination == nil)
    #expect(model.detail?.thread.id == "t3")
    #expect(model.composerText.isEmpty)
    #expect(transport.recorded(.draftSave).last?.params["threadId"] == "t2")
  }

  @Test func returningToTheOriginOrLeavingThePagerCancelsATap() async throws {
    let model = try await onMiddleTab(transport(["t1", "t2", "t3"]))
    model.requestTab("t1")
    model.requestTab("t2")
    await model.settleTab("t1", dragged: false)
    #expect(model.tabDestination == nil)
    #expect(model.tabs.current == "t2")
    model.requestTab("t3")
    model.threadLeftScreen()
    await model.settleTab("t3", dragged: false)
    #expect(model.tabDestination == nil)
    #expect(!model.tabs.onScreen)
    #expect(model.detail?.thread.id == "t2")
  }

  @Test func backDuringTheDraftSaveCancelsTheLanding() async throws {
    let transport = transport(["t1", "t2", "t3"])
    let model = try await onMiddleTab(transport)
    transport.script(.draftSave, [.hold])
    model.composerText = "unsent"
    model.cancelPendingDraftSave()
    model.requestTab("t1")
    let landing = Task { await model.settleTab("t1", dragged: false) }
    try await waitUntil("draft save") { transport.heldCount(.draftSave) == 1 }
    model.threadLeftScreen()
    let saved = DraftSave.Result(draft: Draft(threadId: "t2", text: "unsent"))
    try #require(transport.release(.draftSave, with: .result(try JSONValue(encoding: saved))))
    await landing.value
    #expect(!model.tabs.onScreen)
    #expect(model.tabPreparation == nil)
    #expect(model.detail?.thread.id == "t2")
  }

  @Test func notificationSupersedesAnUnsettledTap() async throws {
    let model = try await onMiddleTab(transport(["t1", "t2", "t3"]))
    model.requestTab("t1")
    model.requestOpenThread("t3")
    #expect(model.tabDestination == nil)
    await model.settleTab("t1", dragged: false)
    try await waitUntil("notification opened") { model.pendingThreadOpen == nil }
    #expect(model.detail?.thread.id == "t3")
    await model.settleTab("t1", dragged: false)
    #expect(model.tabs.current == "t3")
  }

  @Test func loadsBothNeighbours() async throws {
    let transport = transport(["t1", "t2", "t3"])
    let model = try await onMiddleTab(transport)
    model.composerText = "typing"
    let reads = transport.recorded(.threadRead).count
    let drafts = transport.recorded(.draftRead).count
    let marks = transport.recorded(.threadMarkRead).count
    await model.refreshNeighbours()
    #expect(model.neighbourDetails.keys.sorted() == ["t1", "t3"])
    #expect(model.neighbourDetails["t1"]?.thread.id == "t1")
    #expect(transport.recorded(.threadRead).count == reads + 2)
    // Neighbour reads are peeks, so the phone's relay watch stays on t2; the open thread's own read is not.
    let neighbourReads = transport.recorded(.threadRead).dropFirst(reads)
    #expect(neighbourReads.allSatisfy { $0.params["peek"] == true })
    #expect(transport.recorded(.threadRead).contains { $0.params == ["threadId": "t2"] })
    #expect(transport.recorded(.draftRead).count == drafts)
    #expect(transport.recorded(.threadMarkRead).count == marks)
    #expect(model.detail?.thread.id == "t2")
    #expect(model.composerText == "typing")
  }

  @Test func dropsNonNeighbours() async throws {
    let model = try await onMiddleTab(transport(["t1", "t2", "t3"]))
    await model.refreshNeighbours()
    await model.openThread(id: "t3", from: .tab)
    await model.refreshNeighbours()
    #expect(model.neighbourDetails.keys.sorted() == ["t2"])
  }

  @Test func refreshesOnChange() async throws {
    let transport = transport(["t1", "t2", "t3"])
    let model = try await onMiddleTab(transport)
    await model.refreshNeighbours()
    #expect(model.neighbourDetails["t3"]?.items.isEmpty == true)
    let item = DisplayItem(
      id: "i1", threadId: "t3", turnId: "x", role: .assistant, type: "agentMessage",
      payload: ["text": "Hello"], sequence: 1, provenance: .live)
    transport.setRead(read(thread("t3"), items: [item]))
    transport.emit(try .threadUpdated(thread("t3")))
    try await waitUntil("t3's neighbour grew") { model.neighbourDetails["t3"]?.items.count == 1 }
    #expect(model.detail?.thread.id == "t2")
    // The background refetch of a thread that is not the open one is a peek too.
    let refetch = try #require(transport.recorded(.threadRead).last)
    #expect(refetch.params["threadId"] == "t3" && refetch.params["peek"] == true)
  }

  @Test func updatesDuringOneRefreshJoinASingleFollowUp() async throws {
    let transport = transport(["t1", "t2", "t3"])
    let model = try await onMiddleTab(transport)
    model.refetchDelay = .zero
    transport.script(.threadRead, [.hold, .hold])
    let baseline = transport.recorded(.threadRead).count
    model.scheduleRefetch(threadId: "t3")
    try await waitUntil("first read held") { transport.heldCount(.threadRead) == 1 }
    for _ in 0..<20 { model.scheduleRefetch(threadId: "t3") }
    let first = try JSONValue(encoding: read(thread("t3")))
    try #require(transport.release(.threadRead, with: .result(first)))
    try await waitUntil("follow-up read held") { transport.heldCount(.threadRead) == 1 }
    try #require(model.refetchTasks["t3"] != nil)
    var latest = thread("t3")
    latest.title = "Latest"
    let second = try JSONValue(encoding: read(latest))
    try #require(transport.release(.threadRead, with: .result(second)))
    try await waitUntil("follow-up applied") { model.refetchTasks["t3"] == nil }
    #expect(model.neighbourDetails["t3"]?.thread.title == "Latest")
    #expect(transport.recorded(.threadRead).count == baseline + 2)
  }

  @Test func aLateBackgroundSummaryCannotReplaceTheNewlyOpenedDetail() async throws {
    let transport = transport(["t1", "t2", "t3"])
    let model = try await onMiddleTab(transport)
    model.refetchDelay = .zero
    transport.script(.threadRead, [.hold])
    model.scheduleRefetch(threadId: "t3")
    try await waitUntil("peek held") { transport.heldCount(.threadRead) == 1 }
    let item = DisplayItem(
      id: "new", threadId: "t3", turnId: nil, role: .assistant, type: "agentMessage",
      payload: ["text": "Latest"], sequence: 1, provenance: .live)
    transport.setRead(read(thread("t3"), items: [item]))
    await model.openThread(id: "t3", from: .tab)
    let old = try JSONValue(encoding: read(thread("t3")))
    try #require(transport.release(.threadRead, with: .result(old)))
    await model.refetchTasks["t3"]?.value
    #expect(model.detail?.items == [item])
  }

  @Test func failedReadLeavesNoEntry() async throws {
    let transport = transport(["t1", "t2"])
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    await model.neighbourRefresh?.value
    #expect(model.neighbourDetails.keys.sorted() == ["t1"])
    transport.script(.threadRead, [.failure(WorkspaceError(.notFound, "gone"))])
    await model.refreshNeighbours()
    #expect(model.neighbourDetails.isEmpty)
    #expect(model.lastError == nil)
    #expect(model.selectedThreadId == "t2")
  }

  @Test func closingANeighbourDropsItAtOnce() async throws {
    let model = try await onMiddleTab(transport(["t1", "t2", "t3"]))
    #expect(model.neighbourDetails.keys.sorted() == ["t1", "t3"])
    await model.closeTab("t3")
    #expect(model.tabs.ids == ["t1", "t2"])
    #expect(model.neighbourDetails.keys.sorted() == ["t1"])
  }

  @Test func popInNeighbourGetsADetail() async throws {
    let transport = transport(["t1", "p"])
    let model = try await connected(transport)
    await model.openThread(id: "t1")
    await model.neighbourRefresh?.value
    #expect(model.neighbourDetails.isEmpty)
    // p starts needing the owner: it pops in beside t1.
    var needing = thread("p")
    needing.activity?.pendingApprovals = 1
    needing.activity?.pendingRequests = 1
    transport.setRead(read(needing))
    transport.emit(try .threadUpdated(needing))
    try await waitUntil("p popped in") { model.tabs.ids == ["p", "t1"] }
    await model.neighbourRefresh?.value
    #expect(model.neighbourDetails.keys.sorted() == ["p"])
  }

  @Test func turningTabsOffEmptiesAndOnRefills() async throws {
    let model = try await onMiddleTab(transport(["t1", "t2", "t3"]))
    #expect(model.neighbourDetails.count == 2)
    model.tabsEnabled = false
    #expect(model.neighbourDetails.isEmpty)
    model.tabsEnabled = true
    // Back from the list: the stored current tab (t2) is the anchor.
    await model.neighbourRefresh?.value
    #expect(model.neighbourDetails.keys.sorted() == ["t1", "t3"])
  }

  @Test func accountEndClearsNeighbours() async throws {
    let model = try await onMiddleTab(transport(["t1", "t2", "t3"]))
    await model.refreshNeighbours()
    #expect(!model.neighbourDetails.isEmpty)
    model.forgetWorkspace()
    #expect(model.neighbourDetails.isEmpty)
  }

  @Test func disabledReadsNothing() async throws {
    let transport = transport(["t1", "t2", "t3"])
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: "t1")
    await model.openThread(id: "t2")
    let reads = transport.recorded(.threadRead).count
    await model.refreshNeighbours()
    #expect(model.neighbourDetails.isEmpty)
    #expect(transport.recorded(.threadRead).count == reads)
  }
}
