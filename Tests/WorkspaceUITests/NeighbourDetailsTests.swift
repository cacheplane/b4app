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
    try await waitUntil("p popped in") { model.tabs.ids == ["t1", "p"] }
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
