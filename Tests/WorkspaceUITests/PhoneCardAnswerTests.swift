import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

private let allow = CardButton.allowOnce(requestId: "r1")
private let deny = CardButton.deny(requestId: "r1")

/// `t1` waiting for the owner, its last activity `seconds` from the clock's start.
private func waiting(at seconds: Double = -60, approvals: Int = 1) -> ConversationThread {
  var thread = PhoneFixture.thread(at: seconds)
  thread.activity?.pendingRequests = 1
  thread.activity?.pendingApprovals = approvals
  return thread
}

/// `t1` once its request was answered: its turn runs again.
private func running(at seconds: Double = 5) -> ConversationThread {
  var thread = PhoneFixture.thread(at: seconds)
  thread.activity?.latestTurnId = "turn-1"
  thread.activity?.latestTurnStatus = .running
  return thread
}

/// A command approval with a short command, so its card offers Allow once and Deny.
private func approval(_ id: String = "r1", generation: Int = 1) -> RuntimeRequest {
  RuntimeRequest(
    id: id, nativeRequestId: "n-\(id)", threadId: "t1", adapterGeneration: generation,
    kind: .commandApproval, state: .pending,
    payload: ["answerable": true, "request": ["command": "ls -la"]], createdAt: PhoneFixture.at(-60),
    updatedAt: PhoneFixture.at(-60))
}

/// A Codex async question with two options.
private let asyncQuestion = RuntimeRequest(
  id: "r1", nativeRequestId: "item-r1", threadId: "t1", adapterGeneration: 1, kind: .userQuestion,
  state: .pending,
  payload: [
    "kind": "user_question", "method": "request_user_input_async", "answerable": true,
    "request": AsyncQuestions.requestPayload(
      itemId: "item-r1", questions: [["title": "Which one?", "options": ["A", "B"]]]),
  ], createdAt: PhoneFixture.at(-60), updatedAt: PhoneFixture.at(-60))

private func brief(_ requests: [RuntimeRequest]) throws -> ScriptedTransport.Reply {
  .result(try JSONValue(encoding: ThreadBrief.Result(threadId: "t1", requests: requests)))
}

private func accepted(_ request: RuntimeRequest = approval()) throws -> ScriptedTransport.Reply {
  var copy = request
  copy.state = .resolved
  return .result(try JSONValue(encoding: RequestRespond.Result(request: copy)))
}

private let answeredElsewhere = ScriptedTransport.Reply.failure(
  WorkspaceError(.staleRuntimeRequest, "This request was already answered."))
private let refusal = ScriptedTransport.Reply.failure(
  WorkspaceError(.internalError, "The agent is not running."))

/// Lets the main actor run what a reply or the clock resumed, when nothing must come of it.
@MainActor
private func drain() async {
  for _ in 0..<1000 { await Task.yield() }
}

/// When an answer in the phone's list can be pressed: only when the link can carry it, once, and only
/// for what the thread's row still says.
@Suite(.serialized) @MainActor struct PhoneCardAnswerTests {
  /// The phone's model on `clock`, its list showing `t1`, whose brief holds `request`.
  private func ready(
    _ transport: ScriptedTransport, clock: TestClock = TestClock(), request: RuntimeRequest = approval(),
    online: Bool? = true, laterBriefs: [ScriptedTransport.Reply] = []
  ) async throws -> WorkspaceModel {
    let approvals = request.kind == .userQuestion ? 0 : 1
    transport.set(connections: [PhoneFixture.connection], threads: [waiting(approvals: approvals)])
    transport.script(.threadBrief, [try brief([request])] + laterBriefs)
    let model = try await PhoneFixture.model(transport, clock: clock, online: online, open: nil)
    // An event's follow-up `thread.read` would move the request revision under a brief read.
    model.refetchDelay = .seconds(3600)
    try await waitUntil("brief stored") { model.brief(for: "t1")?.requests == [request] }
    return model
  }

  private func content(_ model: WorkspaceModel) throws -> CardContent {
    model.cardContent(for: try #require(model.threads.first { $0.id == "t1" }))
  }

  /// Presses Allow once and gives the Mac's `reply`.
  private func answer(
    _ model: WorkspaceModel, _ transport: ScriptedTransport, _ reply: ScriptedTransport.Reply
  ) async {
    transport.script(.requestRespond, [reply])
    await model.answerFromList(allow)
  }

  private func isLive(_ model: WorkspaceModel) -> Bool {
    !SidebarCard.disables(allow, model: model) && !SidebarCard.disables(deny, model: model)
  }

  private func words(_ model: WorkspaceModel) -> String? {
    model.shownAnswerState(requestId: "r1")?.label
  }

  // MARK: - Once

  @Test func anAcceptedAnswerKeepsItsCardClosed() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    let before = try content(model)
    #expect(before.buttons == [allow, deny])
    #expect(isLive(model))
    #expect(words(model) == nil)

    transport.script(.requestRespond, [.hold])
    let press = Task { await model.answerFromList(allow) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    #expect(words(model) == "Waiting for your Mac…")
    #expect(transport.release(.requestRespond, with: try accepted()))
    await press.value

    // The Mac has it and the row has not moved: the card is as it was, closed.
    #expect(model.answerStates.isEmpty)
    #expect(try content(model) == before)
    #expect(!model.canRespond(requestId: "r1"))
    #expect(!model.canAnswer(approval()))
    #expect(SidebarCard.disables(allow, model: model) && SidebarCard.disables(deny, model: model))
    #expect(SidebarCard.showsProgress(allow, pressed: allow, model: model))
    #expect(!SidebarCard.showsProgress(deny, pressed: allow, model: model))
    #expect(words(model) == "Waiting for your Mac…")

    await model.answerFromList(allow)
    await model.answerFromList(deny)
    await model.respond(requestId: "r1", decision: .deny)
    #expect(transport.recorded(.requestRespond).count == 1)
    await model.disconnect()
  }

  @Test func theCardGoesWhenItsRowMoves() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    await answer(model, transport, try accepted())
    transport.emit(try .threadUpdated(running()))
    try await waitUntil("row moved") { model.threads.first.map(model.state(of:)) == .working }
    #expect(model.brief(for: "t1") == nil)
    let layout = model.sidebarLayout(filter: nil, collapsed: [])
    #expect(
      !layout.items.contains {
        if case .card = $0 { true } else { false }
      })
    // The card's last face, still easing out, answers nothing.
    #expect(SidebarCard.disables(allow, model: model))
    await model.disconnect()
  }

  @Test func aRowThatMovesWithTheRequestStillPendingKeepsItClosed() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport, laterBriefs: [try brief([approval()])])
    await answer(model, transport, try accepted())
    transport.emit(try .threadUpdated(waiting(at: 3)))
    try await waitUntil("brief read again") {
      model.threads.first?.activity?.lastActivityAt == PhoneFixture.at(3) && model.isBriefCurrent("t1")
    }
    #expect(try content(model).buttons == [allow, deny])
    #expect(SidebarCard.disables(allow, model: model))
    #expect(words(model) == "Waiting for your Mac…")
    await model.answerFromList(allow)
    #expect(transport.recorded(.requestRespond).count == 1)
    await model.disconnect()
  }

  /// The Mac relays the open thread's own events, so its request's end reaches the phone before the reply
  /// to the answer that ended it, and before the row.
  @Test func aResolvedEventBeforeItsReplyKeepsTheCardClosed() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    transport.setRead(ThreadRead.Result(thread: waiting(), turns: [], items: [], requests: [approval()]))
    let model = try await ready(transport, clock: clock, laterBriefs: [try brief([])])
    await model.openThread(id: "t1")
    let before = try content(model)
    transport.script(.requestRespond, [.hold])
    let press = Task { await model.answerFromList(allow) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }

    var ended = approval()
    ended.state = .resolved
    transport.emit(
      AdapterEvent(
        kind: .runtimeRequestResolved, connectionId: "c1", threadId: "t1", adapterGeneration: 1,
        payload: ["runtimeRequest": try JSONValue(encoding: ended)]))
    try await waitUntil("request gone") { model.detail?.requests.isEmpty == true }
    #expect(model.pendingRequestTargets["r1"] == nil)
    #expect(transport.release(.requestRespond, with: try accepted()))
    await press.value
    // The brief is read again, empty, while the row still counts the request.
    try await waitUntil("read again") {
      transport.recorded(.threadBrief).count == 2 && model.isBriefCurrent("t1")
    }
    #expect(try content(model) == before)
    #expect(SidebarCard.disables(allow, model: model) && SidebarCard.disables(deny, model: model))
    #expect(words(model) == "Waiting for your Mac…")

    clock.advance(by: .seconds(10))
    try await waitUntil("Open") { (try? content(model).buttons) == [.open] }
    #expect(words(model) == "Waiting for your Mac…")
    #expect(transport.recorded(.requestRespond).count == 1)
    await model.disconnect()
  }

  /// The row and the next request reach the phone before the reply: the next one can be answered while
  /// the first answer is still out, and the reply closes only its own.
  @Test func theNextAskIsNotClosedByTheLastOnesReply() async throws {
    let transport = ScriptedTransport()
    let next = approval("r2")
    let model = try await ready(transport, laterBriefs: [try brief([next])])
    transport.script(.requestRespond, [.hold])
    let press = Task { await model.answerFromList(allow) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    transport.emit(try .threadUpdated(waiting(at: 3)))
    try await waitUntil("next ask") { model.brief(for: "t1")?.requests == [next] }
    #expect(!SidebarCard.disables(.allowOnce(requestId: "r2"), model: model))
    #expect(transport.release(.requestRespond, with: try accepted()))
    await press.value
    #expect(SidebarCard.disables(allow, model: model))
    #expect(!SidebarCard.disables(.allowOnce(requestId: "r2"), model: model))
    #expect(model.shownAnswerState(requestId: "r2") == nil)
    await model.disconnect()
  }

  @Test func tenSecondsAfterAnAcceptedAnswerTheCardOffersOpen() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let model = try await ready(transport, clock: clock)
    await answer(model, transport, try accepted())
    clock.advance(by: .milliseconds(9_900))
    await drain()
    #expect(try content(model).buttons == [allow, deny])
    clock.advance(by: .milliseconds(100))
    try await waitUntil("Open") { (try? content(model).buttons) == [.open] }
    #expect(try content(model).requestId == "r1")
    #expect(words(model) == "Waiting for your Mac…")
    #expect(!model.canRespond(requestId: "r1"))
    await model.disconnect()
  }

  @Test func aRefusedAnswerCanBeGivenAgain() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    await answer(model, transport, refusal)
    #expect(words(model) == "The agent is not running.")
    #expect(try content(model).buttons == [allow, deny])
    #expect(isLive(model))
    #expect(!SidebarCard.showsProgress(allow, pressed: allow, model: model))

    await answer(model, transport, try accepted())
    #expect(transport.recorded(.requestRespond).count == 2)
    #expect(words(model) == "Waiting for your Mac…")
    #expect(!isLive(model))
    await model.disconnect()
  }

  @Test func aRequestSettledElsewhereSaysNothingAndStaysClosed() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let model = try await ready(transport, clock: clock)
    await answer(model, transport, answeredElsewhere)
    #expect(words(model) == nil)
    #expect(model.lastError == nil)
    #expect(try content(model).buttons == [allow, deny])
    #expect(SidebarCard.disables(allow, model: model) && SidebarCard.disables(deny, model: model))
    clock.advance(by: .seconds(10))
    try await waitUntil("Open") { (try? content(model).buttons) == [.open] }
    #expect(words(model) == nil)
    await model.disconnect()
  }

  /// An answer refused as already given may have lost to one that then failed: 10 s later the thread's
  /// own card can answer, while the list's offers Open. An accepted answer stays closed in both.
  @Test func onlyAStaleAnswerCanBeTriedAgainFromTheThread() async throws {
    for (reply, triedAgain) in [(answeredElsewhere, true), (try accepted(), false)] {
      let clock = TestClock()
      let transport = ScriptedTransport()
      let model = try await ready(transport, clock: clock)
      await answer(model, transport, reply)
      clock.advance(by: .milliseconds(9_900))
      await drain()
      #expect(!model.canAnswer(approval()))
      #expect(try content(model).buttons == [allow, deny])
      #expect(!isLive(model))

      clock.advance(by: .milliseconds(100))
      try await waitUntil("Open") { (try? content(model).buttons) == [.open] }
      #expect(model.canAnswer(approval()) == triedAgain)
      // Never from the list, whatever it still draws.
      #expect(SidebarCard.disables(allow, model: model))
      await model.answerFromList(allow)
      #expect(transport.recorded(.requestRespond).count == 1)

      transport.script(.requestRespond, [try accepted()])
      await model.respond(requestId: "r1", decision: .deny)
      #expect(transport.recorded(.requestRespond).count == (triedAgain ? 2 : 1))
      guard triedAgain else {
        await model.disconnect()
        continue
      }

      // Accepted this time: closed in both, with 10 s of its own before the list offers Open.
      #expect(!model.canAnswer(approval()))
      #expect(words(model) == "Waiting for your Mac…")
      #expect(try content(model).buttons == [allow, deny])
      #expect(!isLive(model))
      await model.respond(requestId: "r1", decision: .deny)
      clock.advance(by: .milliseconds(9_900))
      await drain()
      #expect(try content(model).buttons == [allow, deny])
      clock.advance(by: .milliseconds(100))
      try await waitUntil("Open again") { (try? content(model).buttons) == [.open] }
      #expect(!model.canAnswer(approval()))
      await model.respond(requestId: "r1", decision: .deny)
      #expect(transport.recorded(.requestRespond).count == 2)
      await model.disconnect()
    }
  }

  @Test func aRequestAskedAgainCanBeAnswered() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let again = approval(generation: 2)
    let model = try await ready(transport, clock: clock, laterBriefs: [try brief([again])])
    await answer(model, transport, try accepted())
    #expect(!isLive(model))
    transport.emit(try .threadUpdated(waiting(at: 3)))
    try await waitUntil("asked again") { model.brief(for: "t1")?.requests == [again] }
    #expect(isLive(model))
    #expect(words(model) == nil)

    // The first answer's 10 s are not the new ask's.
    clock.advance(by: .seconds(10))
    try await waitUntil("the first answer is late") { model.settledAnswers["r1"]?.late == true }
    #expect(try content(model).buttons == [allow, deny])
    #expect(isLive(model))

    await answer(model, transport, try accepted(again))
    #expect(transport.recorded(.requestRespond).count == 2)
    #expect(!isLive(model))
    #expect(try content(model).buttons == [allow, deny])
    await model.disconnect()
  }

  // MARK: - Another account

  @Test func signingOutForgetsSettledAnswers() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let model = try await ready(transport, clock: clock)
    await answer(model, transport, try accepted())
    #expect(model.isSettled("r1"))
    model.forgetWorkspace()
    #expect(!model.isSettled("r1"))
    #expect(model.settledAnswers.isEmpty && model.settledTimers.isEmpty)
    #expect(words(model) == nil)
    clock.advance(by: .seconds(10))
    await drain()
    #expect(model.settledAnswers.isEmpty)
    await model.disconnect()
  }

  @Test func aReplyAfterSigningOutLeavesNoMark() async throws {
    for reply in [try accepted(), refusal, answeredElsewhere] {
      let transport = ScriptedTransport()
      let model = try await ready(transport)
      transport.script(.requestRespond, [.hold])
      let press = Task { await model.answerFromList(allow) }
      try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
      model.forgetWorkspace()
      #expect(transport.release(.requestRespond, with: reply))
      await press.value
      #expect(model.answerStates.isEmpty)
      #expect(model.settledAnswers.isEmpty && model.settledTimers.isEmpty)
      await model.disconnect()
    }
  }

  /// Closing the connection fails the answer that is out; nothing of it is left for the next one.
  @Test func disconnectingLeavesNoMark() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    transport.script(.requestRespond, [.hold])
    let press = Task { await model.answerFromList(allow) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    await model.disconnect()
    await press.value
    #expect(model.answerStates.isEmpty)
    #expect(model.settledAnswers.isEmpty)
  }

  // MARK: - The link

  @Test func anAnswerCutOffByTheLinkSaysSoAndIsNotResent() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    transport.script(.requestRespond, [.hold])
    let press = Task { await model.answerFromList(allow) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    transport.emit(PhoneFixture.link(.offline))
    try await waitUntil("link down") { model.hubLinkPhase == .offline }
    #expect(transport.release(.requestRespond, with: PhoneFixture.notConfirmed("link_dropped")))
    await press.value
    #expect(words(model) == "Not confirmed: your Mac may not have received this.")
    #expect(try content(model).buttons == [allow, deny])
    #expect(SidebarCard.disables(allow, model: model) && SidebarCard.disables(deny, model: model))
    // Closed by the link, not by an answer on its way.
    #expect(!SidebarCard.showsProgress(allow, pressed: allow, model: model))

    transport.emit(PhoneFixture.presence(online: true))
    try await waitUntil("link up") { model.hubLinkPhase == .connected }
    #expect(isLive(model))
    await drain()
    #expect(transport.recorded(.requestRespond).count == 1)
    await model.disconnect()
  }

  @Test func buttonsWaitForTheLink() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    let thread = try #require(model.threads.first)
    let connected = try content(model)
    #expect(model.answerLink(for: thread) == .up)
    for link in [HubLinkStatus.State.offline, .connecting] {
      transport.emit(PhoneFixture.link(link))
      try await waitUntil("link down") { model.hubLinkPhase == link }
      #expect(model.answerLink(for: thread) == .comingUp)
      #expect(try content(model) == connected)
      #expect(SidebarCard.disables(allow, model: model) && SidebarCard.disables(deny, model: model))
      #expect(!SidebarCard.showsProgress(allow, pressed: allow, model: model))
      await model.answerFromList(allow)
      #expect(transport.recorded(.requestRespond).isEmpty)
      // The thread's own card keeps its rule.
      #expect(model.canRespond(requestId: "r1"))
    }
    transport.emit(PhoneFixture.presence(online: true))
    try await waitUntil("link up") { model.hubLinkPhase == .connected }
    #expect(model.answerLink(for: thread) == .up)
    #expect(try content(model) == connected)
    #expect(isLive(model))
    await model.disconnect()
  }

  /// The link is up a moment before the hub says which Macs are online.
  @Test func buttonsWaitForPresence() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    let thread = try #require(model.threads.first)
    let connected = try content(model)
    transport.emit(PhoneFixture.link(.connecting))
    transport.emit(PhoneFixture.link(.connected))
    try await waitUntil("link up") { model.hubLinkPhase == .connected && model.hostPresence.isEmpty }
    #expect(model.answerLink(for: thread) == .comingUp)
    #expect(try content(model) == connected)
    #expect(SidebarCard.disables(allow, model: model) && SidebarCard.disables(deny, model: model))
    await model.answerFromList(allow)
    #expect(transport.recorded(.requestRespond).isEmpty)
    // A snapshot taken now knows no more.
    transport.setPresence(PresenceSnapshot(link: .connected, hosts: []))
    try await model.refreshSnapshot()
    #expect(model.answerLink(for: thread) == .comingUp)

    transport.emit(PhoneFixture.presence(online: true))
    try await waitUntil("presence") { model.hostPresence["mac-1"] != nil }
    #expect(try content(model) == connected)
    #expect(isLive(model))
    await model.disconnect()
  }

  /// A Mac that is away: no moment of the phone's link coming up gives its card a live button.
  @Test func anAwayMacsCardIsNeverLiveWhileTheLinkComesUp() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    let steps: [(event: AdapterEvent, buttons: [CardButton], applied: @MainActor () -> Bool)] = [
      (PhoneFixture.link(.connecting), [allow, deny], { model.hubLinkPhase == .connecting }),
      (PhoneFixture.link(.connected), [allow, deny], { model.hubLinkPhase == .connected }),
      (
        PhoneFixture.presence(online: false, lastSeen: -3600), [.open],
        { model.hostPresence["mac-1"]?.online == false }
      ),
    ]
    for (index, step) in steps.enumerated() {
      transport.emit(step.event)
      try await waitUntil("step \(index)", step.applied)
      #expect(try content(model).buttons == step.buttons, "\(index)")
      #expect(SidebarCard.disables(allow, model: model), "\(index)")
      #expect(SidebarCard.disables(deny, model: model), "\(index)")
    }
    await model.disconnect()
  }

  /// Presence names every Mac still on the hub, so one it leaves out has left: its cards offer Open,
  /// whether or not another Mac is online.
  @Test func presenceWithoutTheThreadsMac() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    let thread = try #require(model.threads.first)
    transport.emit(try AdapterEvent.hostPresence(hosts: [], link: .connected))
    try await waitUntil("no Mac") { model.hostPresence.isEmpty }
    #expect(model.answerLink(for: thread) == .none)
    #expect(try content(model).buttons == [.open])
    // A snapshot of the same moment does not undo it.
    transport.setPresence(PresenceSnapshot(link: .connected, hosts: []))
    try await model.refreshSnapshot()
    #expect(model.answerLink(for: thread) == .none)

    let other = HostPresence(deviceId: "mac-2", name: "Studio", online: true)
    transport.emit(try AdapterEvent.hostPresence(hosts: [other], link: .connected))
    try await waitUntil("another Mac") { model.hostPresence["mac-2"] != nil }
    #expect(model.answerLink(for: thread) == .none)
    #expect(try content(model).buttons == [.open])
    #expect(SidebarCard.disables(allow, model: model))
    await model.answerFromList(allow)
    #expect(transport.recorded(.requestRespond).isEmpty)

    let own = HostPresence(deviceId: "mac-1", name: PhoneFixture.macName, online: true)
    transport.emit(try AdapterEvent.hostPresence(hosts: [own, other], link: .connected))
    try await waitUntil("its Mac") { model.hostPresence["mac-1"] != nil }
    #expect(isLive(model))
    await model.disconnect()
  }

  @Test func aMacThatIsAwayLeavesOpen() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let model = try await ready(transport, clock: clock)
    let thread = try #require(model.threads.first)
    transport.emit(PhoneFixture.presence(online: false, lastSeen: 0))
    try await waitUntil("reconnecting") { model.hostPresence["mac-1"]?.online == false }
    #expect(model.answerLink(for: thread) == .up)
    #expect(try content(model).buttons == [allow, deny])
    #expect(isLive(model))

    clock.advance(by: .seconds(60))
    try await waitUntil("disconnected") { model.answerLink(for: thread) == .none }
    #expect(try content(model).buttons == [.open])
    #expect(SidebarCard.disables(allow, model: model))

    transport.emit(PhoneFixture.presence(online: true))
    try await waitUntil("back") { model.hostPhase(deviceId: "mac-1") == .connected }
    #expect(isLive(model))

    model.hostDisconnected = true
    #expect(model.answerLink(for: thread) == .none)
    #expect(try content(model).buttons == [.open])
    model.hostDisconnected = false
    model.hubLinkRefused = true
    #expect(model.answerLink(for: thread) == .none)
    #expect(try content(model).buttons == [.open])
    #expect(SidebarCard.disables(allow, model: model))
    model.hubLinkRefused = false
    #expect(isLive(model))
    await model.disconnect()

    let unpaired = try await ready(ScriptedTransport(), online: nil)
    #expect(unpaired.hubLinkPhase == nil)
    #expect(unpaired.answerLink(for: thread) == .none)
    #expect(try content(unpaired).buttons == [.open])
    #expect(SidebarCard.disables(allow, model: unpaired))
    await unpaired.disconnect()
  }

  // MARK: - What the row says

  @Test func anAskTheRowMovedPastCannotBePressed() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport, laterBriefs: [.hold])
    let before = try content(model)
    transport.emit(try .threadUpdated(waiting(at: 3)))
    try await waitUntil("read held") { transport.heldCount(.threadBrief) == 1 }
    #expect(try content(model) == before)
    #expect(SidebarCard.disables(allow, model: model) && SidebarCard.disables(deny, model: model))
    #expect(!model.canPressInList(requestId: "r1"))
    await model.answerFromList(allow)
    #expect(transport.recorded(.requestRespond).isEmpty)

    #expect(transport.release(.threadBrief, with: try brief([approval()])))
    try await waitUntil("read landed") { model.isBriefCurrent("t1") }
    #expect(isLive(model))
    await model.disconnect()
  }

  /// A read of the open thread learned that the request was asked again under its id: the card still
  /// shows the earlier ask, which its buttons must not answer.
  @Test func anotherAskUnderTheSameIdCannotBePressed() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    model.recordRequestTargets(of: "t1", from: [approval(generation: 2)])
    #expect(model.isBriefCurrent("t1"))
    #expect(!model.canPressInList(requestId: "r1"))
    await model.answerFromList(allow)
    #expect(transport.recorded(.requestRespond).isEmpty)
    await model.disconnect()
  }

  /// The list comes back from under a thread whose refetch replaced the requests' targets, with no
  /// event: until the brief is read again the card keeps its answers, which cannot be pressed.
  @Test func aCardKeepsItsAnswersUntilTheListHasCaughtUp() async throws {
    let targets = [[approval("r2")], [approval(generation: 2)], []]
    for replaced in targets {
      let transport = ScriptedTransport()
      let model = try await ready(transport, laterBriefs: [.hold])
      let before = try content(model)
      model.listCovered = true
      transport.emit(try .threadUpdated(waiting(at: 3)))
      try await waitUntil("row moved") {
        model.threads.first?.activity?.lastActivityAt == PhoneFixture.at(3)
      }
      model.recordRequestTargets(of: "t1", from: replaced)
      #expect(model.brief(for: "t1")?.stale == false)

      model.listCovered = false
      try await waitUntil("read held") { transport.heldCount(.threadBrief) == 1 }
      #expect(try content(model) == before)
      #expect(SidebarCard.disables(allow, model: model) && SidebarCard.disables(deny, model: model))
      await model.answerFromList(allow)
      await model.answerFromList(deny)
      #expect(transport.recorded(.requestRespond).isEmpty)

      // What has no answer to wait for still offers Open.
      model.hubLinkRefused = true
      #expect(try content(model).buttons == [.open])
      model.hubLinkRefused = false

      let next = approval("r2")
      #expect(transport.release(.threadBrief, with: try brief([next])))
      try await waitUntil("read landed") { model.brief(for: "t1")?.requests == [next] }
      #expect(try content(model).requestId == "r2")
      #expect(!SidebarCard.disables(.allowOnce(requestId: "r2"), model: model))
      #expect(SidebarCard.disables(allow, model: model))
      await model.disconnect()
    }
  }

  /// Ten seconds after an accepted answer the card offers Open even while its brief is old.
  @Test func anOldBriefDoesNotKeepALateAnswersButtons() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let model = try await ready(transport, clock: clock, laterBriefs: [.hold])
    await answer(model, transport, try accepted())
    transport.emit(try .threadUpdated(waiting(at: 3)))
    try await waitUntil("read held") { transport.heldCount(.threadBrief) == 1 }
    model.recordRequestTargets(of: "t1", from: [])
    #expect(try content(model).buttons == [allow, deny])
    #expect(!isLive(model))
    clock.advance(by: .seconds(10))
    try await waitUntil("Open") { (try? content(model).buttons) == [.open] }
    await model.disconnect()
  }

  /// The owner opened the thread, chose something, and went back to the list: the thread's detail still
  /// holds the question when the list's answer is accepted.
  @Test func aChoiceSentFromAPhonesCardDropsItsDraft() async throws {
    let transport = ScriptedTransport()
    transport.setRead(
      ThreadRead.Result(
        thread: waiting(approvals: 0), turns: [], items: [], requests: [asyncQuestion]))
    let model = try await ready(transport, request: asyncQuestion)
    await model.openThread(id: "t1")
    try #require(model.detail?.requests == [asyncQuestion])
    var draft = model.questionDraft(asyncQuestion)
    draft.typed["q0"] = "Neither"
    model.setQuestionDraft(draft, requestId: "r1")
    let a = CardButton.choice(requestId: "r1", questionId: "q0", label: "A")
    #expect(try content(model).buttons.first == a)

    transport.script(.requestRespond, [refusal, try accepted(asyncQuestion)])
    await model.answerFromList(a)
    #expect(model.questionDrafts["r1"] == draft)
    await model.answerFromList(a)
    #expect(transport.calls(.requestRespond).last?["answers"] == ["q0": ["A"]])
    #expect(model.questionDrafts["r1"] == nil)
    await model.disconnect()
  }

  /// An answer refused as already given may have to be given again, from the thread: what the owner typed
  /// there stays while the question is still asked, and goes once it is not.
  @Test func aStaleChoiceKeepsTheDraftWhileTheQuestionIsAsked() async throws {
    for ended in [false, true] {
      let transport = ScriptedTransport()
      let model = try await ready(transport, request: asyncQuestion)
      var draft = model.questionDraft(asyncQuestion)
      draft.typed["q0"] = "Neither"
      model.setQuestionDraft(draft, requestId: "r1")
      transport.script(.requestRespond, [.hold])
      let press = Task {
        await model.answerFromList(.choice(requestId: "r1", questionId: "q0", label: "A"))
      }
      try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
      if ended { model.recordRequestTargets(of: "t1", from: []) }
      #expect(transport.release(.requestRespond, with: answeredElsewhere))
      await press.value
      #expect(model.isSettled("r1"))
      #expect(model.questionDrafts["r1"] == (ended ? nil : draft))
      await model.disconnect()
    }
  }
}
