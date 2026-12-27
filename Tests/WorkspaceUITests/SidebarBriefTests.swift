import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

private func minutes(_ n: Int) -> String {
  Timestamp.string(from: Date(timeIntervalSince1970: 1_793_000_000 + Double(n) * 60))
}

private let codex = Connection(id: "c1", kind: .codex, label: "Codex", target: "", status: .ready)

private func thread(
  _ id: String, readTurnId: String? = nil, archived: Bool = false, activity: ThreadActivity? = nil
) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: id, pinned: false,
    archived: archived, createdAt: minutes(0), updatedAt: minutes(0), environmentId: nil,
    readTurnId: readTurnId, activity: activity)
}

private func approving(
  _ id: String, at: Int = 2, archived: Bool = false, pending: Int = 1
) -> ConversationThread {
  thread(
    id, archived: archived,
    activity: ThreadActivity(
      latestTurnId: nil, latestTurnStatus: nil, latestTurnOutcome: nil, pendingRequests: pending,
      pendingApprovals: 1, lastActivityAt: minutes(at)))
}

private func turnActivity(
  _ id: String, status: TurnStatus, outcome: TurnOutcome?, at: Int = 1
) -> ThreadActivity {
  ThreadActivity(
    latestTurnId: "u-\(id)", latestTurnStatus: status, latestTurnOutcome: outcome, pendingRequests: 0,
    pendingApprovals: 0, lastActivityAt: minutes(at))
}

private func working(_ id: String) -> ConversationThread {
  thread(id, activity: turnActivity(id, status: .running, outcome: nil))
}

private func finished(_ id: String) -> ConversationThread {
  thread(id, activity: turnActivity(id, status: .terminal, outcome: .completed))
}

private func quiet(_ id: String) -> ConversationThread {
  thread(id, readTurnId: "u-\(id)", activity: turnActivity(id, status: .terminal, outcome: .completed))
}

private func failed(_ id: String) -> ConversationThread {
  thread(id, activity: turnActivity(id, status: .terminal, outcome: .failed))
}

private func request(_ id: String, in threadId: String, at: Int = 1) -> RuntimeRequest {
  RuntimeRequest(
    id: id, nativeRequestId: "n-\(id)", threadId: threadId, adapterGeneration: 1, kind: .commandApproval,
    state: .pending, payload: ["answerable": true], createdAt: minutes(at), updatedAt: minutes(at))
}

/// An approval whose card says `reason`.
private func asking(_ id: String, in threadId: String, reason: String) -> RuntimeRequest {
  var copy = request(id, in: threadId)
  copy.payload = ["answerable": true, "request": ["command": "npm test", "reason": .string(reason)]]
  return copy
}

private func resolved(_ request: RuntimeRequest) -> RuntimeRequest {
  var copy = request
  copy.state = .resolved
  return copy
}

private func brief(_ threadId: String, _ requests: [RuntimeRequest]) throws -> ScriptedTransport.Reply {
  .result(try JSONValue(encoding: ThreadBrief.Result(threadId: threadId, requests: requests)))
}

private func detailed(
  _ threadId: String, _ requests: [RuntimeRequest] = [], turn: Turn? = nil, steps: [DisplayItem]? = [],
  excerpt: String? = nil
) throws -> ScriptedTransport.Reply {
  .result(
    try JSONValue(
      encoding: ThreadBrief.Result(
        threadId: threadId, requests: requests, turn: turn, steps: steps, excerpt: excerpt)))
}

private func event(_ kind: EventKind, _ request: RuntimeRequest) throws -> AdapterEvent {
  AdapterEvent(
    kind: kind, connectionId: "c1", threadId: request.threadId, adapterGeneration: request.adapterGeneration,
    payload: ["runtimeRequest": try JSONValue(encoding: request)])
}

@MainActor
private func connected(
  _ transport: ScriptedTransport, accountSource: AccountSource = .coordinator
) async throws -> WorkspaceModel {
  let model = WorkspaceModel(transportProvider: { transport }, accountSource: accountSource)
  model.now = { Date(timeIntervalSince1970: 1_793_000_000 + 600) }
  model.isDetailOnScreen = true
  // An event's follow-up `thread.read` would move the request revision under a brief read.
  model.refetchDelay = .seconds(3600)
  model.connect()
  let link = await model.settledLink()
  try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
  return model
}

/// Lets the main actor run what a reply resumed, for state no observer sees: until `condition` holds,
/// or a fixed number of turns when there is nothing to wait for (a reply that must change nothing).
@MainActor
private func drain(until condition: () -> Bool = { false }) async {
  for _ in 0..<1000 where !condition() { await Task.yield() }
}

@Suite(.serialized) @MainActor struct SidebarBriefTests {
  private func briefCalls(_ transport: ScriptedTransport) -> [String] {
    transport.calls(.threadBrief).compactMap { $0["threadId"]?.stringValue }
  }

  private func listed(_ model: WorkspaceModel, _ id: String) throws -> ConversationThread {
    try #require(model.threads.first { $0.id == id })
  }

  /// Whether each brief read asked for details, in the order sent.
  private func detailsAsked(_ transport: ScriptedTransport) -> [Bool] {
    transport.calls(.threadBrief).map { $0["details"]?.boolValue ?? false }
  }

  @Test func aBlockedThreadGetsABrief() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", [r1])])
    let model = try await connected(transport)
    try await waitUntil("brief stored") { model.brief(for: "ap") != nil }
    #expect(briefCalls(transport) == ["ap"])
    #expect(model.brief(for: "ap")?.requests == [r1])
    await model.disconnect()
  }

  @Test func onlyBlockedThreadsAreRead() async throws {
    let transport = ScriptedTransport()
    var deleted = approving("gone")
    deleted.userDeletedAt = minutes(3)
    transport.set(
      connections: [codex],
      threads: [
        working("wo"), finished("fi"), quiet("qu"), failed("fa"), approving("ar", archived: true), deleted,
      ])
    let model = try await connected(transport)
    // A blocked thread arriving afterwards is read, so the silence above is not just a slow start.
    transport.script(.threadBrief, [try brief("ap", [])])
    transport.emit(try .threadUpdated(approving("ap")))
    try await waitUntil("brief stored") { model.brief(for: "ap") != nil }
    #expect(briefCalls(transport) == ["ap"])
    await model.disconnect()
  }

  @Test func aBriefMakesItsRequestsAnswerable() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [.hold])
    transport.script(
      .requestRespond, [.result(try JSONValue(encoding: RequestRespond.Result(request: resolved(r1))))])
    let model = try await connected(transport)
    try await waitUntil("brief read sent") { transport.heldCount(.threadBrief) == 1 }
    #expect(!model.canAnswer(r1))

    #expect(transport.release(.threadBrief, with: try brief("ap", [r1])))
    try await waitUntil("brief stored") { model.brief(for: "ap") != nil }
    #expect(model.canAnswer(r1))
    await model.respond(requestId: "r1", decision: .allowOnce)
    let sent = transport.calls(.requestRespond)
    #expect(sent.count == 1)
    #expect(sent.first?["requestId"]?.stringValue == "r1")
    #expect(transport.recorded(.threadRead).isEmpty)
    await model.disconnect()
  }

  @Test func aRequestEventReadsTheBriefAgain() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    let r2 = request("r2", in: "ap", at: 2)
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", [r1]), try brief("ap", [r1, r2])])
    let model = try await connected(transport)
    try await waitUntil("first brief") { model.brief(for: "ap")?.requests == [r1] }

    transport.emit(try event(.runtimeRequestOpened, r2))
    try await waitUntil("second brief") { model.brief(for: "ap")?.requests == [r1, r2] }
    #expect(briefCalls(transport) == ["ap", "ap"])
    await model.disconnect()
  }

  @Test func aBriefReadOvertakenByARequestEventIsDropped() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [.hold, try brief("ap", [])])
    let model = try await connected(transport)
    try await waitUntil("brief read held") { transport.heldCount(.threadBrief) == 1 }

    transport.emit(try event(.runtimeRequestResolved, resolved(r1)))
    try await waitUntil("a second read") { briefCalls(transport).count == 2 }
    try await waitUntil("second brief stored") { model.brief(for: "ap")?.requests == [] }

    #expect(transport.release(.threadBrief, with: try brief("ap", [r1])))
    // The late reply is dropped: nothing it carried is stored, and no read follows it.
    await drain()
    #expect(model.brief(for: "ap")?.requests == [])
    #expect(model.pendingRequestTargets["r1"] == nil)
    #expect(!model.canAnswer(r1))
    #expect(briefCalls(transport).count == 2)
    await model.disconnect()
  }

  @Test func answeringTheFirstRequestShowsTheNext() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    let r2 = request("r2", in: "ap", at: 2)
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", [r1, r2]), try brief("ap", [r2])])
    transport.script(
      .requestRespond, [.result(try JSONValue(encoding: RequestRespond.Result(request: resolved(r1))))])
    let model = try await connected(transport)
    try await waitUntil("first brief") { model.brief(for: "ap")?.requests == [r1, r2] }

    await model.respond(requestId: "r1", decision: .allowOnce)
    try await waitUntil("next brief") { model.brief(for: "ap")?.requests == [r2] }
    #expect(briefCalls(transport).count == 2)
    #expect(!model.canAnswer(r1))
    #expect(model.canAnswer(r2))
    await model.disconnect()
  }

  /// An empty reply while the thread's row still counts a pending request means the row is behind:
  /// the stored brief stays, marked stale and with no request left to answer, and is not read again
  /// until the row moves. A row that then counts none, at the same activity, is read once more.
  @Test func anEmptyReplyWhileTheRowStillCountsARequestKeepsTheBrief() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", [r1]), try brief("ap", []), try brief("ap", [])])
    let model = try await connected(transport)
    try await waitUntil("first brief") { model.brief(for: "ap")?.requests == [r1] }
    #expect(model.brief(for: "ap")?.stale == false)
    #expect(model.canAnswer(r1))

    transport.emit(try event(.runtimeRequestResolved, resolved(r1)))
    try await waitUntil("second read taken") {
      model.brief(for: "ap")?.key.epoch == 1 && model.briefReads["ap"] == nil
    }
    #expect(model.brief(for: "ap")?.requests == [r1])
    #expect(model.brief(for: "ap")?.stale == true)
    #expect(model.pendingRequestTargets["r1"] == nil)
    #expect(!model.canAnswer(r1))
    model.refreshBriefs()
    await drain()
    #expect(briefCalls(transport).count == 2)

    // The row catches up at the same activity time, still waiting for the owner, with no request.
    var caughtUp = approving("ap")
    caughtUp.activity = ThreadActivity(
      latestTurnId: "u-ap", latestTurnStatus: .waitingForUser, latestTurnOutcome: nil, pendingRequests: 0,
      pendingApprovals: 0, lastActivityAt: minutes(2))
    transport.emit(try .threadUpdated(caughtUp))
    try await waitUntil("third read stored") { model.brief(for: "ap")?.requests == [] }
    #expect(model.brief(for: "ap")?.stale == false)
    #expect(briefCalls(transport).count == 3)
    await model.disconnect()
  }

  @Test func aThreadThatStopsBeingBlockedDropsItsBrief() async throws {
    let transport = ScriptedTransport()
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", [request("r1", in: "ap")])])
    let model = try await connected(transport)
    try await waitUntil("brief stored") { model.brief(for: "ap") != nil }

    transport.emit(try .threadUpdated(quiet("ap")))
    try await waitUntil("brief dropped") { model.brief(for: "ap") == nil }
    #expect(briefCalls(transport).count == 1)
    await model.disconnect()
  }

  @Test func newActivityInABlockedThreadReadsAgain() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    let r2 = request("r2", in: "ap", at: 5)
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", [r1]), try brief("ap", [r2])])
    let model = try await connected(transport)
    try await waitUntil("first brief") { model.brief(for: "ap")?.requests == [r1] }

    let later = approving("ap", at: 5)
    transport.emit(try .threadUpdated(later))
    try await waitUntil("second brief") { model.brief(for: "ap")?.requests == [r2] }
    #expect(model.brief(for: "ap")?.key.lastActivityAt == later.activity?.lastActivityAt)
    #expect(briefCalls(transport).count == 2)
    await model.disconnect()
  }

  @Test func aFailedReadIsNotRepeatedUntilSomethingChanges() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(
      .threadBrief, [.failure(WorkspaceError(.internalError, "no brief")), try brief("ap", [r1])])
    let model = try await connected(transport)
    try await waitUntil("brief read sent") { transport.recorded(.threadBrief).count == 1 }
    await drain { model.briefFailures["ap"] != nil }
    try #require(model.briefFailures["ap"] != nil)
    #expect(model.brief(for: "ap") == nil)
    #expect(model.lastError == nil)
    #expect(!model.busy)

    var renamed = approving("ap")
    renamed.title = "renamed"
    transport.emit(try .threadUpdated(renamed))
    try await waitUntil("rename shown") { model.threads.first?.title == "renamed" }
    #expect(briefCalls(transport).count == 1)

    transport.emit(try event(.runtimeRequestOpened, r1))
    try await waitUntil("brief after the event") { model.brief(for: "ap")?.requests == [r1] }
    #expect(briefCalls(transport).count == 2)
    await model.disconnect()
  }

  @Test func aBriefReadNeverRestoresTheOpenThreadsSettledCard() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    let ap = approving("ap")
    transport.set(connections: [codex], threads: [ap])
    transport.setRead(ThreadRead.Result(thread: ap, turns: [], items: [], requests: [r1]))
    transport.script(.threadBrief, [.hold, try brief("ap", [])])
    transport.script(
      .requestRespond, [.result(try JSONValue(encoding: RequestRespond.Result(request: resolved(r1))))])
    let model = try await connected(transport)
    try await waitUntil("brief read held") { transport.heldCount(.threadBrief) == 1 }
    await model.openThread(id: "ap")
    try #require(model.detail?.requests == [r1])

    await model.respond(requestId: "r1", decision: .allowOnce)
    #expect(model.detail?.requests.isEmpty == true)
    try await waitUntil("brief after the answer") { model.brief(for: "ap")?.requests == [] }

    // The reply taken before the answer arrives last.
    #expect(transport.release(.threadBrief, with: try brief("ap", [r1])))
    await drain()
    #expect(model.detail?.requests.isEmpty == true)
    #expect(!model.canAnswer(r1))
    #expect(model.brief(for: "ap")?.requests == [])
    await model.disconnect()
  }

  /// A read that starts after its thread stopped wanting a brief sends nothing and leaves no mark: a
  /// mark left behind kept the thread from being read when it was blocked again at the same key.
  @Test func aReadThatSendsNothingLeavesNoMark() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [working("ap")])
    transport.script(.threadBrief, [try brief("ap", [r1])])
    let model = try await connected(transport)
    let key = BriefKey(lastActivityAt: minutes(2), epoch: 0)
    // As `refreshBriefs` leaves it for a read whose thread then stopped being blocked.
    model.briefReads["ap"] = key
    await model.readBrief(threadId: "ap")
    #expect(model.briefReads["ap"] == nil)
    #expect(transport.recorded(.threadBrief).isEmpty)

    transport.emit(try .threadUpdated(approving("ap")))
    try await waitUntil("brief stored") { model.brief(for: "ap")?.requests == [r1] }
    #expect(briefCalls(transport) == ["ap"])
    await model.disconnect()
  }

  /// A read still out when a new connection takes over is dropped when it returns, and the thread is
  /// read again through the new connection: the mark it held kept the new link's own refresh from
  /// reading it.
  @Test func aReadThatOutlivesItsConnectionIsReadAgainOnTheNewOne() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [.hold])
    let model = try await connected(transport)
    try await waitUntil("brief read held") { transport.heldCount(.threadBrief) == 1 }

    let next = ScriptedTransport()
    next.script(.threadBrief, [try brief("ap", [r1])])
    model.client = WorkspaceClient(transport: next)
    model.refreshBriefs()
    #expect(transport.release(.threadBrief, with: try brief("ap", [request("r9", in: "ap")])))
    try await waitUntil("read again on the new connection", timeout: .seconds(20)) {
      model.brief(for: "ap")?.requests == [r1]
    }
    #expect(next.calls(.threadBrief).count == 1)
    #expect(model.pendingRequestTargets["r9"] == nil)
    #expect(model.briefReads["ap"] == nil)
    await model.disconnect()
  }

  /// Each wanted thread is judged once per refresh, by its own row: with many blocked threads a
  /// refresh reads each one once.
  @Test func aRefreshReadsEachBlockedThreadOnce() async throws {
    let transport = ScriptedTransport()
    let ids = (0..<40).map { "t\($0)" }
    transport.set(connections: [codex], threads: ids.map { approving($0) } + [working("wo"), quiet("qu")])
    transport.script(.threadBrief, try ids.map { try brief($0, [request("r-\($0)", in: $0)]) })
    let model = try await connected(transport)
    try await waitUntil("every brief stored") { ids.allSatisfy { model.brief(for: $0) != nil } }
    model.refreshBriefs()
    await drain()
    #expect(briefCalls(transport).sorted() == ids.sorted())
    await model.disconnect()
  }

  @Test func signingOutForgetsBriefs() async throws {
    let transport = ScriptedTransport()
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", [request("r1", in: "ap")]), .hold])
    let model = try await connected(transport)
    try await waitUntil("brief stored") { model.brief(for: "ap") != nil }
    transport.emit(try event(.runtimeRequestOpened, request("r2", in: "ap", at: 2)))
    try await waitUntil("second read held") { transport.heldCount(.threadBrief) == 1 }
    model.briefFailures["other"] = BriefKey(lastActivityAt: nil, epoch: 0)
    #expect(model.briefReads["ap"] != nil)
    #expect(model.briefEpochs["ap"] != nil)

    model.forgetWorkspace()
    #expect(model.briefs.isEmpty)
    #expect(model.briefEpochs.isEmpty)
    #expect(model.briefReads.isEmpty)
    #expect(model.briefFailures.isEmpty)

    // The read sent under the account that left is dropped when its answer comes.
    #expect(transport.release(.threadBrief, with: try brief("ap", [request("r9", in: "ap")])))
    await drain()
    #expect(model.briefs.isEmpty)
    #expect(model.pendingRequestTargets.isEmpty)
    await model.disconnect()
  }

  // MARK: - The phone

  @Test func thePhoneReadsABriefForEachCard() async throws {
    let transport = ScriptedTransport()
    let r1 = asking("r1", in: "ap", reason: "Run the unit tests")
    transport.set(connections: [codex], threads: [approving("ap"), quiet("qu")])
    transport.script(.threadBrief, [try brief("ap", [r1])])
    let model = try await connected(transport, accountSource: .host)
    #expect(model.relaysThroughHub)
    try await waitUntil("brief stored") { model.brief(for: "ap") != nil }
    #expect(briefCalls(transport) == ["ap"])
    #expect(detailsAsked(transport) == [false])
    let content = model.cardContent(for: try listed(model, "ap"))
    #expect(content.ask == "Run the unit tests")
    #expect(content.requestId == "r1")
    await model.disconnect()
  }

  /// The phone hears of another thread's requests only through its row, so a count that changes at the
  /// same activity makes the brief old.
  @Test func aChangedCountMakesAPhonesBriefOld() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    let r2 = request("r2", in: "ap", at: 2)
    transport.set(connections: [codex], threads: [approving("ap", pending: 2)])
    transport.script(.threadBrief, [try brief("ap", [r1, r2]), try brief("ap", [r2])])
    let model = try await connected(transport, accountSource: .host)
    try await waitUntil("first brief") { model.brief(for: "ap")?.requests == [r1, r2] }
    #expect(model.brief(for: "ap")?.key.pendingRequests == 2)

    transport.emit(try .threadUpdated(approving("ap", pending: 1)))
    try await waitUntil("second brief") { model.brief(for: "ap")?.requests == [r2] }
    #expect(briefCalls(transport) == ["ap", "ap"])
    await model.disconnect()
  }

  @Test func theMacsKeyHasNoCount() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap", pending: 2)])
    transport.script(.threadBrief, [try brief("ap", [r1])])
    let model = try await connected(transport)
    try await waitUntil("brief stored") { model.brief(for: "ap")?.requests == [r1] }
    #expect(model.brief(for: "ap")?.key.pendingRequests == nil)

    transport.emit(try .threadUpdated(approving("ap", pending: 1)))
    try await waitUntil("update shown") { model.threads.first?.activity?.pendingRequests == 1 }
    await drain()
    #expect(briefCalls(transport) == ["ap"])
    #expect(model.isBriefCurrent("ap"))
    await model.disconnect()
  }

  /// A question swiped away in its notification leaves the mirror's count and its brief, and the
  /// phone's snapshot brings the new count.
  @Test func aSwipedQuestionLeavesTheCard() async throws {
    let transport = ScriptedTransport()
    var question = request("q1", in: "ap")
    question.kind = .userQuestion
    question.payload = [
      "kind": "user_question", "method": "request_user_input_async", "answerable": true,
      "request": AsyncQuestions.requestPayload(
        itemId: "item-q1", questions: [["title": "Which one?", "options": ["A", "B"]]]),
    ]
    let approval = asking("r1", in: "ap", reason: "Run the unit tests")
    transport.set(connections: [codex], threads: [approving("ap", pending: 2)])
    transport.script(.threadBrief, [try brief("ap", [question, approval]), try brief("ap", [approval])])
    let model = try await connected(transport, accountSource: .host)
    try await waitUntil("first brief") { model.brief(for: "ap")?.requests.count == 2 }
    #expect(model.cardContent(for: try listed(model, "ap")).more == 1)

    transport.set(threads: [approving("ap", pending: 1)])
    try await model.refreshSnapshot()
    try await waitUntil("second brief") { model.brief(for: "ap")?.requests == [approval] }
    let content = model.cardContent(for: try listed(model, "ap"))
    #expect(content.ask == "Run the unit tests")
    #expect(content.requestId == "r1")
    #expect(content.more == 0)
    #expect(briefCalls(transport).count == 2)
    await model.disconnect()
  }

  @Test func nothingIsReadUnderAThread() async throws {
    let transport = ScriptedTransport()
    transport.set(connections: [codex], threads: [working("ap")])
    let model = try await connected(transport, accountSource: .host)
    model.listCovered = true
    transport.emit(try .threadUpdated(approving("ap")))
    try await waitUntil("update shown") { model.threads.first.map(model.state(of:)) == .approve }
    await drain()
    #expect(transport.recorded(.threadBrief).isEmpty)
    #expect(model.brief(for: "ap") == nil)
    await model.disconnect()
  }

  /// A read started just before a thread covered the list is not sent, and is not taken for one that is
  /// out when the list returns.
  @Test func aReadNotYetSentWaitsForTheListToReturn() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [working("ap")])
    let model = try await connected(transport, accountSource: .host)
    transport.script(.threadBrief, [try brief("ap", [r1])])
    model.threads = [approving("ap")]
    #expect(model.briefReads["ap"] != nil)
    model.listCovered = true
    await drain { model.briefReads["ap"] == nil }
    #expect(model.briefReads["ap"] == nil)
    #expect(transport.recorded(.threadBrief).isEmpty)

    model.listCovered = false
    try await waitUntil("brief stored") { model.brief(for: "ap")?.requests == [r1] }
    #expect(briefCalls(transport) == ["ap"])
    await model.disconnect()
  }

  @Test func theListCatchesUpWhenItReturns() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    let r2 = request("r2", in: "ap", at: 5)
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", [r1]), .hold])
    let model = try await connected(transport, accountSource: .host)
    try await waitUntil("first brief") { model.brief(for: "ap")?.requests == [r1] }
    #expect(model.isBriefCurrent("ap"))

    model.listCovered = true
    let later = approving("ap", at: 5)
    transport.emit(try .threadUpdated(later))
    try await waitUntil("update shown") {
      model.threads.first?.activity?.lastActivityAt == later.activity?.lastActivityAt
    }
    await drain()
    #expect(briefCalls(transport).count == 1)
    #expect(!model.isBriefCurrent("ap"))

    model.listCovered = false
    try await waitUntil("second read held") { transport.heldCount(.threadBrief) == 1 }
    #expect(model.brief(for: "ap")?.requests == [r1])
    #expect(!model.isBriefCurrent("ap"))
    #expect(transport.release(.threadBrief, with: try brief("ap", [r2])))
    try await waitUntil("second brief") { model.brief(for: "ap")?.requests == [r2] }
    #expect(model.isBriefCurrent("ap"))
    #expect(briefCalls(transport).count == 2)
    await model.disconnect()
  }

  /// The open thread's own request events reach the phone while the thread covers the list: they make
  /// its brief old, and the list reads it once when it returns.
  @Test(arguments: [EventKind.runtimeRequestResolved, .runtimeRequestOpened])
  func aRequestEventUnderAThreadIsReadOnceTheListReturns(kind: EventKind) async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    let r2 = request("r2", in: "ap", at: 3)
    let resolves = kind == .runtimeRequestResolved
    let after = resolves ? [r2] : [r1, r2]
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.setRead(ThreadRead.Result(thread: approving("ap"), turns: [], items: [], requests: [r1]))
    transport.script(.threadBrief, [try brief("ap", [r1]), try brief("ap", after)])
    let model = try await connected(transport, accountSource: .host)
    try await waitUntil("first brief") { model.brief(for: "ap")?.requests == [r1] }
    await model.openThread(id: "ap")
    model.listCovered = true
    #expect(model.isBriefCurrent("ap"))

    transport.emit(try event(kind, resolves ? resolved(r1) : r2))
    try await waitUntil("event applied") { model.brief(for: "ap")?.stale == true }
    await drain()
    #expect(!model.isBriefCurrent("ap"))
    #expect(briefCalls(transport).count == 1)

    model.listCovered = false
    try await waitUntil("second brief") { model.brief(for: "ap")?.requests == after }
    await drain()
    #expect(briefCalls(transport).count == 2)
    #expect(model.isBriefCurrent("ap"))
    await model.disconnect()
  }

  // MARK: - Peeks

  @Test func aPeekReadsADetailedBrief() async throws {
    let transport = ScriptedTransport()
    let turn = Turn(
      id: "u-fi", threadId: "fi", operationId: "o1", status: .terminal, outcome: .completed,
      createdAt: minutes(0), updatedAt: minutes(1))
    let step = DisplayItem(
      id: "i1", threadId: "fi", turnId: "u-fi", role: .tool, type: "commandExecution",
      payload: ["command": "swift test"], sequence: 1, provenance: .live, createdAt: minutes(0))
    transport.set(connections: [codex], threads: [finished("fi")])
    transport.script(
      .threadBrief, [try detailed("fi", turn: turn, steps: [step], excerpt: "The tests pass now.")])
    let model = try await connected(transport)
    #expect(model.brief(for: "fi") == nil)
    #expect(model.popoverContent(for: try listed(model, "fi")).body == .none)
    #expect(transport.recorded(.threadBrief).isEmpty)

    model.beginPeek("fi")
    #expect(model.isPeeked("fi"))
    try await waitUntil("brief stored") { model.brief(for: "fi") != nil }
    #expect(briefCalls(transport) == ["fi"])
    #expect(detailsAsked(transport) == [true])
    #expect(
      model.brief(for: "fi")?.details
        == BriefDetails(turn: turn, steps: [step], excerpt: "The tests pass now."))
    #expect(model.popoverContent(for: try listed(model, "fi")).body == .words("The tests pass now."))
    await model.disconnect()
  }

  @Test func aPeekOfABlockedThreadReadsItsDetails() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", [r1]), try detailed("ap", [r1], excerpt: "Ready.")])
    let model = try await connected(transport)
    try await waitUntil("plain brief") { model.brief(for: "ap")?.requests == [r1] }
    #expect(model.brief(for: "ap")?.details == nil)

    model.beginPeek("ap")
    #expect(model.brief(for: "ap")?.requests == [r1])
    try await waitUntil("details stored") { model.brief(for: "ap")?.details?.excerpt == "Ready." }
    #expect(detailsAsked(transport) == [false, true])
    #expect(model.brief(for: "ap")?.requests == [r1])
    #expect(model.canAnswer(r1))
    let target = try #require(model.pendingRequestTargets["r1"])
    #expect(target.threadId == "ap")
    #expect(target.nativeRequestId == r1.nativeRequestId)
    #expect(target.adapterGeneration == r1.adapterGeneration)
    await model.disconnect()
  }

  /// A plain read already out does not stand in for the detailed one, and its reply arriving last, a
  /// failure or the requests, takes nothing away from it.
  @Test func aPlainReplyArrivingLateKeepsTheDetails() async throws {
    let r1 = request("r1", in: "ap")
    let late: [ScriptedTransport.Reply] = [
      .failure(WorkspaceError(.internalError, "no brief")), try brief("ap", [r1]),
    ]
    for reply in late {
      let transport = ScriptedTransport()
      transport.set(connections: [codex], threads: [approving("ap")])
      transport.script(.threadBrief, [.hold, try detailed("ap", [r1], excerpt: "Ready.")])
      let model = try await connected(transport)
      try await waitUntil("plain read held") { transport.heldCount(.threadBrief) == 1 }

      model.beginPeek("ap")
      try await waitUntil("details stored") { model.brief(for: "ap")?.details?.excerpt == "Ready." }
      let stored = model.brief(for: "ap")
      #expect(transport.release(.threadBrief, with: reply))
      await drain()
      #expect(model.brief(for: "ap") == stored)
      #expect(model.briefFailures["ap"] == nil)
      #expect(detailsAsked(transport) == [false, true])
      await model.disconnect()
    }
  }

  @Test func aPeeksReplyAfterThePeekEndedIsDropped() async throws {
    let transport = ScriptedTransport()
    transport.set(connections: [codex], threads: [finished("fi")])
    transport.script(.threadBrief, [.hold])
    let model = try await connected(transport)
    model.beginPeek("fi")
    try await waitUntil("read held") { transport.heldCount(.threadBrief) == 1 }
    model.endPeek("fi")
    #expect(!model.isPeeked("fi"))

    #expect(transport.release(.threadBrief, with: try detailed("fi", excerpt: "Late.")))
    await drain { model.briefReads["fi"] == nil }
    #expect(model.briefReads["fi"] == nil)
    #expect(model.briefs["fi"] == nil)
    #expect(briefCalls(transport) == ["fi"])
    await model.disconnect()
  }

  /// A blocked thread keeps a detailed reply that arrives after its peek ended: its card wants the
  /// requests in it.
  @Test func aBlockedThreadKeepsAReplyThatOutlivedItsPeek() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", []), .hold])
    let model = try await connected(transport)
    try await waitUntil("plain brief") { model.brief(for: "ap") != nil }
    model.beginPeek("ap")
    try await waitUntil("read held") { transport.heldCount(.threadBrief) == 1 }
    model.endPeek("ap")
    #expect(transport.release(.threadBrief, with: try detailed("ap", [r1])))
    try await waitUntil("requests kept") { model.brief(for: "ap")?.requests == [r1] }
    #expect(model.canAnswer(r1))
    await model.disconnect()
  }

  @Test func peeksAreCounted() async throws {
    let transport = ScriptedTransport()
    transport.set(connections: [codex], threads: [finished("fi")])
    transport.script(.threadBrief, [try detailed("fi", excerpt: "Done.")])
    let model = try await connected(transport)
    model.beginPeek("fi")
    model.beginPeek("fi")
    try await waitUntil("brief stored") { model.brief(for: "fi") != nil }
    model.endPeek("fi")
    #expect(model.isPeeked("fi"))
    #expect(model.brief(for: "fi") != nil)
    model.endPeek("fi")
    #expect(!model.isPeeked("fi"))
    #expect(model.brief(for: "fi") == nil)

    // One end too many is not owed to the next peek.
    model.endPeek("fi")
    transport.script(.threadBrief, [try detailed("fi", excerpt: "Again.")])
    model.beginPeek("fi")
    #expect(model.isPeeked("fi"))
    try await waitUntil("read again") { model.brief(for: "fi")?.details?.excerpt == "Again." }
    #expect(briefCalls(transport) == ["fi", "fi"])
    await model.disconnect()
  }

  @Test func endingAPeekKeepsABlockedThreadsBrief() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(.threadBrief, [try brief("ap", [r1]), try detailed("ap", [r1], excerpt: "Ready.")])
    let model = try await connected(transport)
    try await waitUntil("plain brief") { model.brief(for: "ap") != nil }
    model.beginPeek("ap")
    try await waitUntil("details stored") { model.brief(for: "ap")?.details != nil }
    model.endPeek("ap")
    #expect(model.brief(for: "ap")?.requests == [r1])

    // The details are still current, so the next peek sends nothing.
    model.beginPeek("ap")
    await drain()
    #expect(briefCalls(transport).count == 2)
    await model.disconnect()
  }

  @Test func aFailedPeekIsReadAgainOnTheNextPeek() async throws {
    let transport = ScriptedTransport()
    transport.set(connections: [codex], threads: [finished("fi")])
    transport.script(
      .threadBrief,
      [.failure(WorkspaceError(.internalError, "no brief")), try detailed("fi", excerpt: "Done.")])
    let model = try await connected(transport)
    model.beginPeek("fi")
    try await waitUntil("read sent") { transport.recorded(.threadBrief).count == 1 }
    await drain { model.briefFailures["fi"] != nil }
    try #require(model.briefFailures["fi"] != nil)
    #expect(model.lastError == nil)
    model.refreshBriefs()
    await drain()
    #expect(briefCalls(transport).count == 1)

    model.endPeek("fi")
    model.beginPeek("fi")
    try await waitUntil("read again") { model.brief(for: "fi")?.details?.excerpt == "Done." }
    #expect(briefCalls(transport).count == 2)
    await model.disconnect()
  }

  /// A failed read of the details leaves a blocked thread's current requests, and their buttons, alone.
  @Test func aFailedPeekKeepsABlockedThreadsRequests() async throws {
    let transport = ScriptedTransport()
    let r1 = request("r1", in: "ap")
    transport.set(connections: [codex], threads: [approving("ap")])
    transport.script(
      .threadBrief, [try brief("ap", [r1]), .failure(WorkspaceError(.internalError, "no brief"))])
    let model = try await connected(transport)
    try await waitUntil("plain brief") { model.brief(for: "ap") != nil }
    model.beginPeek("ap")
    try await waitUntil("read sent") { transport.recorded(.threadBrief).count == 2 }
    await drain { model.briefFailures["ap"] != nil }
    try #require(model.briefFailures["ap"] != nil)
    #expect(model.brief(for: "ap")?.requests == [r1])
    #expect(model.canAnswer(r1))
    await model.disconnect()
  }

  @Test func aPeekReadsTheMirrorWhileRelaying() async throws {
    let transport = ScriptedTransport()
    transport.set(connections: [codex], threads: [finished("fi")])
    transport.script(.threadBrief, [try detailed("fi", excerpt: "Done.")])
    let model = try await connected(transport, accountSource: .host)
    #expect(model.relaysThroughHub)
    model.beginPeek("fi")
    try await waitUntil("brief stored") { model.brief(for: "fi")?.details?.excerpt == "Done." }
    #expect(briefCalls(transport) == ["fi"])
    #expect(detailsAsked(transport) == [true])
    model.endPeek("fi")
    #expect(model.brief(for: "fi") == nil)
    await model.disconnect()
  }

  /// The phone's model on `clock`, with the finished thread "fi".
  private func phone(
    _ transport: ScriptedTransport, clock: TestClock, reads: Int = 1
  ) async throws -> WorkspaceModel {
    transport.set(connections: [codex], threads: [finished("fi")])
    transport.script(.threadBrief, try (0..<reads).map { _ in try detailed("fi", excerpt: "Done.") })
    let model = try await connected(transport, accountSource: .host)
    model.clock = clock
    return model
  }

  @Test func aReadAheadLetsGoByItself() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let model = try await phone(transport, clock: clock)
    model.peekAhead("fi")
    #expect(model.isPeeked("fi"))
    try await waitUntil("brief stored") { model.brief(for: "fi")?.details?.excerpt == "Done." }
    clock.advance(by: .milliseconds(1_900))
    await drain()
    #expect(model.isPeeked("fi"))

    clock.advance(by: .milliseconds(100))
    try await waitUntil("let go") { model.brief(for: "fi") == nil }
    #expect(!model.isPeeked("fi"))
    #expect(briefCalls(transport) == ["fi"])
    await model.disconnect()
  }

  @Test func aPreviewOutlivesItsReadAhead() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let model = try await phone(transport, clock: clock)
    model.peekAhead("fi")
    model.beginPeek("fi")
    try await waitUntil("brief stored") { model.brief(for: "fi") != nil }
    clock.advance(by: .seconds(2))
    // No observer sees the count, so this turns the main actor over until the read ahead has let go.
    let deadline = ContinuousClock.now + .seconds(60)
    while model.peeks["fi"] != 1, ContinuousClock.now < deadline { await Task.yield() }
    #expect(model.peeks["fi"] == 1)
    #expect(model.brief(for: "fi")?.details?.excerpt == "Done.")
    #expect(briefCalls(transport) == ["fi"])
    model.endPeek("fi")
    #expect(model.brief(for: "fi") == nil)
    await model.disconnect()
  }

  @Test func aReadAheadOfAnotherAccountEndsNothing() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let model = try await phone(transport, clock: clock, reads: 2)
    model.peekAhead("fi")
    model.accountGeneration += 1
    model.forgetBriefs()
    #expect(!model.isPeeked("fi"))
    model.beginPeek("fi")
    clock.advance(by: .seconds(2))
    await drain()
    #expect(model.isPeeked("fi"))
    await model.disconnect()
  }

  @Test func aPeekUnderAThreadWaitsForTheList() async throws {
    let transport = ScriptedTransport()
    let model = try await phone(transport, clock: TestClock())
    model.listCovered = true
    model.beginPeek("fi")
    await drain()
    #expect(transport.recorded(.threadBrief).isEmpty)
    model.listCovered = false
    try await waitUntil("brief stored") { model.brief(for: "fi")?.details?.excerpt == "Done." }
    #expect(briefCalls(transport) == ["fi"])
    await model.disconnect()
  }

  @Test func refreshBriefsKeepsAPeekedThreadsBrief() async throws {
    let transport = ScriptedTransport()
    transport.set(connections: [codex], threads: [quiet("qu")])
    transport.script(.threadBrief, [try detailed("qu", excerpt: "Done.")])
    let model = try await connected(transport)
    model.beginPeek("qu")
    try await waitUntil("brief stored") { model.brief(for: "qu") != nil }
    model.refreshBriefs()
    await drain()
    #expect(model.brief(for: "qu") != nil)
    #expect(briefCalls(transport) == ["qu"])

    model.endPeek("qu")
    model.refreshBriefs()
    #expect(model.brief(for: "qu") == nil)
    await drain()
    #expect(briefCalls(transport) == ["qu"])
    await model.disconnect()
  }

  @Test func signingOutForgetsPeeks() async throws {
    let transport = ScriptedTransport()
    transport.set(connections: [codex], threads: [finished("fi")])
    transport.script(.threadBrief, [.hold])
    let model = try await connected(transport)
    model.beginPeek("fi")
    try await waitUntil("read held") { transport.heldCount(.threadBrief) == 1 }
    model.forgetWorkspace()
    #expect(!model.isPeeked("fi"))
    model.endPeek("fi")
    #expect(!model.isPeeked("fi"))
    #expect(transport.release(.threadBrief, with: try detailed("fi", excerpt: "Late.")))
    await drain()
    #expect(model.briefs.isEmpty)
    await model.disconnect()
  }
}
