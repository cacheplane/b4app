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

/// A prompt of an Agent Protocol turn, which the Mac answers only with all the turn's others.
private func prompt(_ name: String) -> RuntimeRequest {
  let id = "protocol.prompt.\(name)"
  return RuntimeRequest(
    id: id, nativeRequestId: id, threadId: "t1", adapterGeneration: 0, kind: .toolPermission, state: .pending,
    payload: ["kind": "tool", "detail": .string("Verify \(name)"), "allowedDecisions": ["once", "deny"]],
    createdAt: PhoneFixture.at(-60), updatedAt: PhoneFixture.at(-60))
}

/// The prompt's row once the Mac holds an answer to it.
private func kept(_ request: RuntimeRequest) -> RuntimeRequest {
  var copy = request
  var payload = request.payload.objectValue ?? [:]
  payload["answerKept"] = true
  copy.payload = .object(payload)
  copy.updatedAt = PhoneFixture.at(3)
  return copy
}

private func deny(_ request: RuntimeRequest) -> CardButton { .deny(requestId: request.id) }

/// The Mac kept the answer and sends nothing yet, or does not know whether it arrived: either way the
/// request it returns is still pending.
private func drafted(_ request: RuntimeRequest) throws -> ScriptedTransport.Reply {
  .result(try JSONValue(encoding: RequestRespond.Result(request: request)))
}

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

  // MARK: - A hidden card's row

  @Test func aHiddenCardsPreviewSaysItsCardsWords() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    let thread = try #require(model.threads.first)
    model.dismissCard(thread)
    let card = model.cardContent(for: thread, columns: 32)
    #expect(card.columns == 32)
    #expect(model.popoverContent(for: thread, columns: 32).body == .ask(card))
    await model.disconnect()
  }

  private func listed(_ model: WorkspaceModel) throws -> ConversationThread {
    try #require(model.threads.first { $0.id == "t1" })
  }

  /// Hides the card and opens its row's menu.
  private func hide(_ model: WorkspaceModel) throws -> MenuAnswers {
    let thread = try listed(model)
    model.dismissCard(thread)
    #expect(!showsCard(model))
    return try #require(model.menuAnswers(for: thread, columns: 32))
  }

  private func showsCard(_ model: WorkspaceModel) -> Bool {
    model.sidebarLayout(filter: nil, collapsed: []).items.contains { $0.id == "card-t1" }
  }

  private func sent(_ transport: ScriptedTransport) throws -> [RequestRespond.Params] {
    try transport.calls(.requestRespond).map { try $0.decode(RequestRespond.Params.self) }
  }

  @Test func aHiddenCardsRowOffersItsAnswers() async throws {
    var long = approval()
    long.payload = [
      "answerable": true, "request": ["command": .string("echo " + String(repeating: "x", count: 80))],
    ]
    let question = AsyncQuestions.questions(asyncQuestion.payload)[0].id
    let cases: [(request: RuntimeRequest, buttons: [CardButton])] = [
      (approval(), [allow, deny]), (long, [deny]),
      (
        asyncQuestion,
        ["A", "B"].map { .choice(requestId: "r1", questionId: question, label: $0) }
      ),
    ]
    for (request, buttons) in cases {
      let model = try await ready(ScriptedTransport(), request: request)
      let thread = try listed(model)
      #expect(model.menuAnswers(for: thread, columns: 32) == nil, "its card is shown")
      #expect(try hide(model).buttons == buttons)

      var archived = thread
      archived.archived = true
      #expect(model.menuAnswers(for: archived, columns: 32) == nil)
      var failed = thread
      failed.activity?.pendingRequests = 0
      failed.activity?.pendingApprovals = 0
      failed.activity?.latestTurnId = "turn-1"
      failed.activity?.latestTurnStatus = .terminal
      failed.activity?.latestTurnOutcome = .failed
      #expect(model.isCardDismissed(failed) && model.state(of: failed) == .failed)
      #expect(model.menuAnswers(for: failed, columns: 32) == nil)
      await model.disconnect()
    }
  }

  @Test func anAnswerFromTheMenuBringsTheCardBack() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    let drawn = try hide(model)
    transport.script(.requestRespond, [.hold])
    let press = Task { await model.answerFromMenu(allow, drawn: drawn, held: false) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    #expect(showsCard(model))
    #expect(words(model) == "Waiting for your Mac…")
    #expect(model.arrival(for: try listed(model)) == nil)
    let params = try sent(transport)
    #expect(params.map(\.requestId) == ["r1"])
    #expect(params.map(\.decision) == [.allowOnce])
    #expect(transport.release(.requestRespond, with: try accepted()))
    await press.value
    await model.disconnect()
  }

  @Test func aRefusalShowsOnTheCardThatCameBack() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    let drawn = try hide(model)
    transport.script(.requestRespond, [refusal])
    await model.answerFromMenu(allow, drawn: drawn, held: false)
    #expect(showsCard(model))
    #expect(words(model) == "The agent is not running.")
    #expect(isLive(model))
    await model.disconnect()
  }

  /// The menu stays as it opened while the thread's request changes under it. Its card is hidden again
  /// at the new activity, so one that came back would show.
  @Test func anAnswerDrawnForAnotherRequestAnswersNothing() async throws {
    var renamed = approval()
    renamed.nativeRequestId = "n-other"
    var changed = approval()
    changed.payload = ["answerable": true, "request": ["command": "rm -r build"]]
    for later in [[approval("r2")], [renamed], [approval(generation: 2)], [changed], []] {
      let transport = ScriptedTransport()
      let model = try await ready(transport, laterBriefs: [try brief(later)])
      let drawn = try hide(model)
      transport.emit(try .threadUpdated(waiting(at: 3)))
      try await waitUntil("read again") {
        model.threads.first?.activity?.lastActivityAt == PhoneFixture.at(3) && model.isBriefCurrent("t1")
      }
      model.dismissCard(try listed(model))
      for button in [allow, deny] {
        await model.answerFromMenu(button, drawn: drawn, held: false)
        await model.answerFromMenu(button, drawn: drawn, held: true)
      }
      #expect(transport.recorded(.requestRespond).isEmpty, "\(later)")
      #expect(words(model) == nil, "\(later)")
      #expect(!showsCard(model), "\(later)")
      await model.disconnect()
    }
  }

  /// A read of the open thread learned that the request was asked again, before the brief did.
  @Test func anAnswerToAnAskTheModelKnowsHasChangedAnswersNothing() async throws {
    for known in [[approval(generation: 2)], []] {
      let transport = ScriptedTransport()
      let model = try await ready(transport)
      let drawn = try hide(model)
      model.recordRequestTargets(of: "t1", from: known)
      await model.answerFromMenu(allow, drawn: drawn, held: false)
      #expect(transport.recorded(.requestRespond).isEmpty)
      #expect(!showsCard(model))
      await model.disconnect()
    }
  }

  @Test func anotherAskBehindItDoesNotStopTheAnswer() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport, laterBriefs: [try brief([approval(), approval("r2")])])
    let drawn = try hide(model)
    transport.emit(try .threadUpdated(waiting(at: 3)))
    try await waitUntil("next ask") { model.brief(for: "t1")?.requests.count == 2 }
    #expect(try content(model).more == 1)
    transport.script(.requestRespond, [try accepted()])
    await model.answerFromMenu(allow, drawn: drawn, held: false)
    let params = try sent(transport)
    #expect(params.map(\.requestId) == ["r1"])
    #expect(params.map(\.decision) == [.allowOnce])
    await model.disconnect()
  }

  /// The request still waits, so its card comes back unanswered; the press is not kept for later.
  @Test func aHeldOrCoveredMenuAnswersNothing() async throws {
    for covered in [false, true] {
      let transport = ScriptedTransport()
      let model = try await ready(transport)
      let drawn = try hide(model)
      model.listCovered = covered
      await model.answerFromMenu(allow, drawn: drawn, held: !covered)
      #expect(showsCard(model))
      #expect(words(model) == nil)
      model.listCovered = false
      await drain()
      #expect(transport.recorded(.requestRespond).isEmpty)
      #expect(isLive(model))
      await model.disconnect()
    }
  }

  /// What the row of the hidden card gives its menu and VoiceOver, its preview having said `previewed`.
  private func rowAnswers(
    _ model: WorkspaceModel, previewed: MenuAnswers?, list: AnswerHoldBox? = nil,
    own: AnswerHoldBox = AnswerHoldBox(interval: 3600)
  ) throws -> RowAnswers {
    let box = PreviewedAnswers()
    box.answers = previewed
    return RowAnswers(
      model: model, held: HeldRow(model: model, thread: try listed(model), columns: 32), listHold: list,
      answersHeld: false, hold: own, previewed: box)
  }

  private enum Late: CaseIterable { case nothing, list, growth, cover, own }

  /// A menu and VoiceOver's actions keep the closures they were given. What has held the answers, or
  /// covered the list, since then is asked as one is pressed.
  @Test(arguments: [true, false]) func whatRefusesAnAnswerIsAskedAsItIsPressed(menu: Bool) async throws {
    for late in Late.allCases {
      let transport = ScriptedTransport()
      let model = try await ready(transport)
      let drawn = try hide(model)
      let list = AnswerHoldBox(interval: 3600)
      let own = AnswerHoldBox(interval: 3600)
      let answers = try rowAnswers(model, previewed: drawn, list: list, own: own)
      let press = menu ? answers.menu[0].press : answers.actions(open: {})[0].run
      let change = AnswerHold.Watched.list(SidebarList.motion([], contents: [:]), around: .init())
      switch late {
      case .nothing: transport.script(.requestRespond, [.hold])
      case .list: list.note(change)
      case .growth: list.growths.add(ObjectIdentifier(list))
      case .cover: list.covered = true
      case .own: own.note(change)
      }
      press()
      try await waitUntil("the card, \(late)") { showsCard(model) }
      if late == .nothing {
        try await waitUntil("the answer") { transport.heldCount(.requestRespond) == 1 }
      } else {
        await drain()
        #expect(transport.recorded(.requestRespond).isEmpty, "\(late)")
        #expect(words(model) == nil, "\(late)")
      }
      await model.disconnect()
    }
  }

  /// The system makes the preview and the menu. Were the preview over one from before, or none drawn, the
  /// owner has not read what the menu answers: it is not sent, and the card, still asking it, comes back.
  /// VoiceOver has no preview: the row's label says the ask.
  @Test func aMenuAnswersOnlyWhatItsPreviewSaid() async throws {
    var changed = approval()
    changed.payload = ["answerable": true, "request": ["command": "rm -r build"]]
    let transport = ScriptedTransport()
    let model = try await ready(transport, laterBriefs: [try brief([changed])])
    let before = try hide(model)
    transport.emit(try .threadUpdated(waiting(at: 3)))
    try await waitUntil("read again") {
      model.threads.first?.activity?.lastActivityAt == PhoneFixture.at(3) && model.isBriefCurrent("t1")
    }
    let now = try hide(model)
    for previewed in [before, nil] {
      let menu = try rowAnswers(model, previewed: previewed).menu
      #expect(menu.map(\.button) == [allow, deny])
      for answer in menu {
        model.dismissCard(try listed(model))
        answer.press()
        try await waitUntil("the card") { showsCard(model) }
        await drain()
        #expect(transport.recorded(.requestRespond).isEmpty && words(model) == nil)
      }
      model.dismissCard(try listed(model))
    }
    transport.script(.requestRespond, [refusal, .hold])
    try rowAnswers(model, previewed: now).menu[0].press()
    try await waitUntil("the menu's answer") { words(model) == "The agent is not running." }
    model.dismissCard(try listed(model))
    try rowAnswers(model, previewed: nil).actions(open: {})[0].run()
    try await waitUntil("VoiceOver's answer") { transport.heldCount(.requestRespond) == 1 }
    #expect(try sent(transport).map(\.requestId) == ["r1", "r1"])
    await model.disconnect()
  }

  @Test func anAnswerThatCannotArriveIsNotSent() async throws {
    // The link is coming up, then is there again: nothing waited for it.
    var transport = ScriptedTransport()
    var model = try await ready(transport)
    var drawn = try hide(model)
    transport.emit(PhoneFixture.link(.connecting))
    try await waitUntil("link down") { model.hubLinkPhase == .connecting }
    #expect(SidebarCard.disables(allow, model: model))
    await model.answerFromMenu(allow, drawn: drawn, held: false)
    #expect(showsCard(model))
    transport.emit(PhoneFixture.presence(online: true))
    try await waitUntil("link up") { model.hubLinkPhase == .connected && isLive(model) }
    await drain()
    #expect(transport.recorded(.requestRespond).isEmpty)

    // Its Mac has left the hub: the card offers Open, and the request is the same.
    drawn = try hide(model)
    transport.emit(try AdapterEvent.hostPresence(hosts: [], link: .connected))
    try await waitUntil("no Mac") { model.hostPresence.isEmpty }
    #expect(try content(model).buttons == [.open])
    await model.answerFromMenu(allow, drawn: drawn, held: false)
    #expect(transport.recorded(.requestRespond).isEmpty)
    #expect(showsCard(model))
    await model.disconnect()

    // Its row moved and the brief is not read again yet.
    transport = ScriptedTransport()
    model = try await ready(transport, laterBriefs: [.hold])
    drawn = try hide(model)
    transport.emit(try .threadUpdated(waiting(at: 3)))
    try await waitUntil("read held") { transport.heldCount(.threadBrief) == 1 }
    model.dismissCard(try listed(model))
    await model.answerFromMenu(allow, drawn: drawn, held: false)
    #expect(transport.recorded(.requestRespond).isEmpty)
    #expect(showsCard(model))
    await model.disconnect()

    // The Mac already has an answer, and the row has not followed.
    transport = ScriptedTransport()
    model = try await ready(transport)
    drawn = try hide(model)
    await answer(model, transport, try accepted())
    #expect(!showsCard(model))
    await model.answerFromMenu(deny, drawn: drawn, held: false)
    #expect(transport.recorded(.requestRespond).count == 1)
    #expect(showsCard(model))
    #expect(words(model) == "Waiting for your Mac…")
    await model.disconnect()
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

  /// VoiceOver hears why an answer was not taken when the Mac says so, once: a refusal, or an answer the
  /// link may have lost. Nothing while it waits, and nothing for one taken or already given elsewhere.
  @Test func aRefusedAnswerIsSpokenOnce() async throws {
    let replies: [(ScriptedTransport.Reply, [String])] = [
      (refusal, ["The agent is not running."]),
      (
        PhoneFixture.notConfirmed("link_dropped"),
        ["Not confirmed: your Mac may not have received this."]
      ),
      (answeredElsewhere, []),
      (try accepted(), []),
    ]
    for (reply, spoken) in replies {
      let transport = ScriptedTransport()
      let model = try await ready(transport)
      var heard: [String] = []
      model.announce = { heard.append($0) }
      transport.script(.requestRespond, [.hold])
      let press = Task { await model.answerFromList(allow) }
      try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
      #expect(words(model) == "Waiting for your Mac…")
      #expect(heard.isEmpty)
      #expect(transport.release(.requestRespond, with: reply))
      await press.value
      #expect(heard == spoken)
      await model.disconnect()
    }
  }

  /// A request that ended while its answer was out has no card left to say anything about: the answer that
  /// ended it may have been this one, its reply lost with the link.
  @Test func anAnswerToARequestThatHasEndedIsNotSpoken() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport)
    var heard: [String] = []
    model.announce = { heard.append($0) }
    transport.script(.requestRespond, [.hold])
    let press = Task { await model.answerFromList(allow) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    var resolved = approval()
    resolved.state = .resolved
    transport.emit(
      AdapterEvent(
        kind: .runtimeRequestResolved, connectionId: "c1", threadId: "t1",
        nativeIds: ["requestId": resolved.nativeRequestId], adapterGeneration: resolved.adapterGeneration,
        payload: ["runtimeRequest": try JSONValue(encoding: resolved)]))
    try await waitUntil("the end") { model.pendingRequestTargets["r1"] == nil }
    #expect(transport.release(.requestRespond, with: PhoneFixture.notConfirmed("link_dropped")))
    await press.value
    #expect(heard.isEmpty)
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
      var heard: [String] = []
      model.announce = { heard.append($0) }
      let press = Task { await model.answerFromList(allow) }
      try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
      model.forgetWorkspace()
      #expect(transport.release(.requestRespond, with: reply))
      await press.value
      #expect(heard.isEmpty)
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

  // MARK: - Several Agent Protocol prompts

  private let maple = prompt("maple")
  private let oak = prompt("oak")
  private let elm = prompt("elm")

  /// The phone's model with `t1` on a B4 peer, its turn paused for `prompts`, and those also in the open
  /// thread when `opened`.
  private func paused(
    _ transport: ScriptedTransport, for prompts: [RuntimeRequest], clock: TestClock = TestClock(),
    opened: Bool = false, laterBriefs: [ScriptedTransport.Reply] = []
  ) async throws -> WorkspaceModel {
    var connection = PhoneFixture.connection
    connection.kind = .agentProtocol
    connection.peerProfile = .b4
    connection.b4Mode = .remote
    connection.agentId = "/chat#agent"
    var thread = waiting(approvals: prompts.count)
    thread.activity?.pendingRequests = prompts.count
    transport.set(connections: [connection], threads: [thread])
    transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: prompts))
    transport.script(.threadBrief, [try brief(prompts)] + laterBriefs)
    let model = try await PhoneFixture.model(transport, clock: clock, open: nil)
    model.allowsProtocolRelay = { true }
    model.refetchDelay = .seconds(3600)
    try await waitUntil("brief stored") { model.brief(for: "t1")?.requests == prompts }
    if opened { await model.openThread(id: "t1") }
    return model
  }

  private func press(
    _ request: RuntimeRequest, _ model: WorkspaceModel, _ transport: ScriptedTransport,
    _ reply: ScriptedTransport.Reply
  ) async {
    transport.script(.requestRespond, [reply])
    await model.answerFromList(deny(request))
  }

  private func isLive(_ request: RuntimeRequest, _ model: WorkspaceModel) -> Bool {
    !SidebarCard.disables(deny(request), model: model)
  }

  private func words(_ request: RuntimeRequest, _ model: WorkspaceModel) -> String? {
    model.shownAnswerState(requestId: request.id)?.label
  }

  /// The words the thread's card speaks, which are the ones it draws.
  private func spoken(_ model: WorkspaceModel) throws -> String {
    SidebarCard.accessibilityLabel(
      model: model, thread: try #require(model.threads.first), content: try content(model))
  }

  /// The Mac sends nothing until every prompt has an answer, so the first one's brings up the next.
  @Test func aDraftedAnswerBringsUpTheNextPrompt() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let model = try await paused(transport, for: [maple, oak, elm], clock: clock)
    #expect(try content(model).ask == "Verify maple")
    #expect(try content(model).more == 2)
    #expect(isLive(maple, model))

    transport.script(.requestRespond, [.hold])
    let first = Task { await model.answerFromList(deny(maple)) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    #expect(try content(model).requestId == maple.id, "Until the Mac has it, the card stays")
    #expect(words(maple, model) == "Waiting for your Mac…")
    #expect(transport.release(.requestRespond, with: try drafted(maple)))
    await first.value

    #expect(try content(model).ask == "Verify oak")
    #expect(try content(model).buttons == [.review, deny(oak)])
    #expect(try content(model).more == 1)
    #expect(isLive(oak, model))
    #expect(words(oak, model) == nil && words(maple, model) == nil)
    #expect(try !spoken(model).contains("Waiting for your Mac…"))
    #expect(try spoken(model).contains("and 1 more"))

    // The first one's ten seconds are nothing to the second.
    clock.advance(by: .seconds(10))
    try await waitUntil("late") { model.settledAnswers[maple.id]?.late == true }
    #expect(try content(model).buttons == [.review, deny(oak)])
    #expect(isLive(oak, model))

    await press(oak, model, transport, try drafted(oak))
    #expect(try content(model).ask == "Verify elm")
    #expect(try content(model).more == 0)

    // The Mac refuses a second answer to a prompt, so none is sent, from the list or the thread.
    for request in [maple, oak] {
      await model.answerFromList(deny(request))
      await model.respond(requestId: request.id, decision: .allowOnce)
      #expect(!model.canAnswer(request))
    }
    #expect(transport.recorded(.requestRespond).count == 2)
    await model.disconnect()
  }

  /// With the last answer, whether the Mac says it was taken or does not know, the card keeps its face and
  /// waits, then offers Open: never the first prompt's again.
  @Test func theLastPromptsAnswerKeepsItsCardClosed() async throws {
    var taken = oak
    taken.state = .resolved
    for reply in [try drafted(taken), try drafted(oak)] {
      let clock = TestClock()
      let transport = ScriptedTransport()
      let model = try await paused(transport, for: [maple, oak], clock: clock)
      await press(maple, model, transport, try drafted(maple))
      clock.advance(by: .seconds(20))
      try await waitUntil("late") { model.settledAnswers[maple.id]?.late == true }
      let before = try content(model)
      #expect(before.requestId == oak.id && before.more == 0)

      await press(oak, model, transport, reply)
      #expect(try content(model) == before)
      #expect(!isLive(oak, model))
      #expect(words(oak, model) == "Waiting for your Mac…")
      clock.advance(by: .milliseconds(9_900))
      await drain()
      #expect(try content(model) == before)
      clock.advance(by: .milliseconds(100))
      try await waitUntil("Open") { (try? content(model).buttons) == [.open] }
      #expect(try content(model).requestId == oak.id)
      #expect(words(oak, model) == "Waiting for your Mac…")

      // The set was sent: the row moves and the card goes.
      transport.emit(try .threadUpdated(running()))
      try await waitUntil("row moved") { model.brief(for: "t1") == nil }
      await model.disconnect()
    }
  }

  /// One prompt whose answer comes back pending is the only one there is: nothing changes for it.
  @Test func aLonePromptsAnswerWaits() async throws {
    let transport = ScriptedTransport()
    let model = try await paused(transport, for: [maple])
    let before = try content(model)
    await press(maple, model, transport, try drafted(maple))
    #expect(try content(model) == before)
    #expect(words(maple, model) == "Waiting for your Mac…")
    #expect(!isLive(maple, model))
    await model.disconnect()
  }

  @Test func aRefusedLaterAnswerStaysOnItsPrompt() async throws {
    let transport = ScriptedTransport()
    let model = try await paused(transport, for: [maple, oak])
    await press(maple, model, transport, try drafted(maple))
    await press(oak, model, transport, refusal)
    #expect(try content(model).requestId == oak.id)
    #expect(words(oak, model) == "The agent is not running.")
    #expect(words(maple, model) == nil)
    #expect(isLive(oak, model))
    await model.disconnect()
  }

  /// The next prompt is a new ask: the second a change holds the answers starts again, so a second quick
  /// tap answers nothing, on the card as it was or as it is.
  @Test func theNextPromptIsHeldLikeAnyNewAsk() async throws {
    let transport = ScriptedTransport()
    let model = try await paused(transport, for: [maple, oak])
    func motion() -> SidebarList.Motion {
      let items = model.sidebarLayout(filter: nil, collapsed: []).items
      let contents = SidebarList.contents(model: model, items: items)
      return SidebarList.motion(
        items, contents: contents, refusals: SidebarList.refusals(model: model, contents: contents))
    }
    var hold = AnswerHold()
    let start = Date(timeIntervalSince1970: 0)
    hold.note(motion(), now: start)
    #expect(!hold.holds(now: start + 5))

    await press(maple, model, transport, try drafted(maple))
    // Before the list is drawn again the thumb is still over the first prompt's button.
    await model.answerFromList(deny(maple))
    #expect(try content(model).requestId == oak.id)
    hold.note(motion(), now: start + 5)
    #expect(hold.holds(now: start + 5.99))
    #expect(SidebarCard.disables(deny(oak), model: model, held: hold.holds(now: start + 5.5)))
    #expect(!hold.holds(now: start + 6))
    #expect(transport.recorded(.requestRespond).count == 1)
    await model.disconnect()
  }

  /// The drafted prompt's row goes, with or without the others: what is left is what the thread asks.
  @Test func theDraftedPromptsRowGoes() async throws {
    for left in [[oak], [elm]] {
      let transport = ScriptedTransport()
      let model = try await paused(transport, for: [maple, oak], laterBriefs: [try brief(left)])
      await press(maple, model, transport, try drafted(maple))
      var thread = waiting(at: 3)
      thread.activity?.pendingRequests = 1
      transport.emit(try .threadUpdated(thread))
      try await waitUntil("read again") { model.brief(for: "t1")?.requests == left }
      #expect(try content(model).requestId == left[0].id)
      #expect(try content(model).more == 0)
      #expect(isLive(left[0], model))
      await model.disconnect()
    }
  }

  /// The others' rows can come after the drafted answer's reply, and go before the drafted one's.
  @Test func theOtherPromptsComeAndGo() async throws {
    let transport = ScriptedTransport()
    let model = try await paused(
      transport, for: [maple], laterBriefs: [try brief([maple, oak]), try brief([maple])])
    await press(maple, model, transport, try drafted(maple))
    #expect(words(maple, model) == "Waiting for your Mac…")

    var thread = waiting(at: 3, approvals: 2)
    thread.activity?.pendingRequests = 2
    transport.emit(try .threadUpdated(thread))
    try await waitUntil("another prompt") { model.brief(for: "t1")?.requests == [maple, oak] }
    #expect(try content(model).requestId == oak.id)
    #expect(try content(model).more == 0)
    #expect(words(maple, model) == nil)
    #expect(isLive(oak, model))

    transport.emit(try .threadUpdated(waiting(at: 4)))
    try await waitUntil("it went") { model.brief(for: "t1")?.requests == [maple] }
    #expect(try content(model).requestId == maple.id)
    #expect(words(maple, model) == "Waiting for your Mac…")
    #expect(!isLive(maple, model))
    await model.disconnect()
  }

  /// A phone that was restarted, or whose prompt was answered on the Mac, gave no answer of its own: the
  /// synced row says that the Mac keeps one.
  @Test func aPromptWhoseRowSaysItsAnswerIsKeptIsNotOfferedAgain() async throws {
    let transport = ScriptedTransport()
    let model = try await paused(
      transport, for: [kept(maple), oak], opened: true, laterBriefs: [try brief([kept(maple), kept(oak)])])
    #expect(try content(model).requestId == oak.id)
    #expect(try content(model).more == 0)
    #expect(isLive(oak, model) && !isLive(kept(maple), model))
    #expect(!model.canAnswer(kept(maple)) && !model.saysAccessIsUnverified(kept(maple)))
    await model.answerFromList(deny(maple))
    #expect(transport.recorded(.requestRespond).isEmpty)

    // The last one is answered on the Mac too, and the agent has not confirmed: nothing can be pressed.
    transport.emit(try .threadUpdated(waiting(at: 3, approvals: 2)))
    try await waitUntil("read again") { model.brief(for: "t1")?.requests == [kept(maple), kept(oak)] }
    #expect(try content(model).buttons == [.open])
    await model.disconnect()
  }

  /// The row's mark comes after the Mac's reply: the card this phone answered from goes on as it was.
  @Test func theRowsMarkChangesNothingForAnAnswerGivenHere() async throws {
    let clock = TestClock()
    let transport = ScriptedTransport()
    let model = try await paused(
      transport, for: [maple, oak], clock: clock,
      laterBriefs: [try brief([kept(maple), oak]), try brief([kept(maple), kept(oak)])])
    await press(maple, model, transport, try drafted(maple))
    var thread = waiting(at: 3, approvals: 2)
    thread.activity?.pendingRequests = 2
    transport.emit(try .threadUpdated(thread))
    try await waitUntil("first mark") { model.brief(for: "t1")?.requests == [kept(maple), oak] }
    let before = try content(model)
    #expect(before.requestId == oak.id && before.more == 0)
    #expect(isLive(oak, model))

    await press(oak, model, transport, try drafted(oak))
    thread.activity?.lastActivityAt = PhoneFixture.at(4)
    transport.emit(try .threadUpdated(thread))
    try await waitUntil("second mark") { model.brief(for: "t1")?.requests == [kept(maple), kept(oak)] }
    #expect(try content(model) == before)
    #expect(!isLive(oak, model))
    #expect(words(oak, model) == "Waiting for your Mac…")
    clock.advance(by: .seconds(10))
    try await waitUntil("Open") { (try? content(model).buttons) == [.open] }
    await model.disconnect()
  }

  @Test func signingOutForgetsADraftedAnswer() async throws {
    let transport = ScriptedTransport()
    let model = try await paused(transport, for: [maple, oak])
    await press(maple, model, transport, try drafted(maple))
    transport.script(.requestRespond, [.hold])
    let second = Task { await model.answerFromList(deny(oak)) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    model.forgetWorkspace()
    #expect(transport.release(.requestRespond, with: try drafted(oak)))
    await second.value
    #expect(model.settledAnswers.isEmpty && model.settledTimers.isEmpty && model.answerStates.isEmpty)
    #expect(words(maple, model) == nil && words(oak, model) == nil)
    await model.disconnect()
  }

  /// The thread's own cards, one for each prompt: the drafted one is closed and says neither that it waits
  /// nor that the Mac must verify access, and the other can be answered.
  @Test func theThreadsOwnCardsAfterADraftedAnswer() async throws {
    let transport = ScriptedTransport()
    let model = try await paused(transport, for: [maple, oak], opened: true)
    try #require(model.detail?.requests == [maple, oak])
    #expect(!model.saysAccessIsUnverified(maple))
    transport.script(.requestRespond, [.hold])
    let first = Task { await model.respond(requestId: maple.id, decision: .deny) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    #expect(words(maple, model) == "Waiting for your Mac…")
    #expect(!model.saysAccessIsUnverified(maple))
    #expect(transport.release(.requestRespond, with: try drafted(maple)))
    await first.value
    #expect(!model.canAnswer(maple) && model.canAnswer(oak))
    #expect(words(maple, model) == nil)
    #expect(
      model.keptAnswerNote(maple) == "Your answer is saved. It is sent once every request here has one.")
    #expect(!model.saysAccessIsUnverified(maple) && !model.saysAccessIsUnverified(oak))

    transport.script(.requestRespond, [try drafted(oak)])
    await model.respond(requestId: oak.id, decision: .allowOnce)
    #expect(words(maple, model) == "Waiting for your Mac…" && words(oak, model) == "Waiting for your Mac…")
    #expect(model.keptAnswerNote(maple) == nil && model.keptAnswerNote(oak) == nil)
    #expect(!model.saysAccessIsUnverified(maple) && !model.saysAccessIsUnverified(oak))
    await model.disconnect()
  }

  /// A prompt that cannot be answered now, and was not answered here, still says why.
  @Test func aPromptNotAnsweredHereSaysTheMacMustVerify() async throws {
    let transport = ScriptedTransport()
    let model = try await paused(transport, for: [maple], opened: true)
    model.allowsProtocolRelay = { false }
    #expect(!model.canAnswer(maple))
    #expect(model.saysAccessIsUnverified(maple))
    await model.disconnect()
  }
}
