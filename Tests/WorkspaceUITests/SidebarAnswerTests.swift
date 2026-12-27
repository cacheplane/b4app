import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

private func minutes(_ n: Int) -> String {
  Timestamp.string(from: Date(timeIntervalSince1970: 1_793_000_000 + Double(n) * 60))
}

private let codex = Connection(id: "c1", kind: .codex, label: "Codex", target: "", status: .ready)

private func blocked(
  _ id: String, approvals: Int = 1, connectionId: String = "c1", at: Int = 2
) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: connectionId, nativeThreadId: "n-\(id)", title: id, pinned: false,
    archived: false, createdAt: minutes(0), updatedAt: minutes(0), environmentId: nil,
    activity: ThreadActivity(
      latestTurnId: nil, latestTurnStatus: nil, latestTurnOutcome: nil, pendingRequests: 1,
      pendingApprovals: approvals, lastActivityAt: minutes(at)))
}

private func working(_ id: String) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: id, pinned: false,
    archived: false, createdAt: minutes(0), updatedAt: minutes(0), environmentId: nil,
    activity: ThreadActivity(
      latestTurnId: "u-\(id)", latestTurnStatus: .running, latestTurnOutcome: nil, pendingRequests: 0,
      pendingApprovals: 0, lastActivityAt: minutes(3)))
}

/// A command approval with a short command, so its card offers Allow once and Deny.
private func approval(_ id: String, in threadId: String) -> RuntimeRequest {
  RuntimeRequest(
    id: id, nativeRequestId: "n-\(id)", threadId: threadId, adapterGeneration: 1, kind: .commandApproval,
    state: .pending, payload: ["answerable": true, "request": ["command": "ls -la"]],
    createdAt: minutes(1), updatedAt: minutes(1))
}

/// A harness question with two short options, so its card offers them as buttons.
private func question(_ id: String, in threadId: String) -> RuntimeRequest {
  RuntimeRequest(
    id: id, nativeRequestId: "n-\(id)", threadId: threadId, adapterGeneration: 1, kind: .userQuestion,
    state: .pending,
    payload: [
      "answerable": true,
      "request": [
        "questions": [
          [
            "id": "q0", "question": "Pick one", "isOther": false,
            "options": [["label": "Yes", "description": ""], ["label": "No", "description": ""]],
          ]
        ]
      ],
    ], createdAt: minutes(1), updatedAt: minutes(1))
}

/// A Codex async question with two options.
private func asyncQuestion(_ id: String, in threadId: String) -> RuntimeRequest {
  RuntimeRequest(
    id: id, nativeRequestId: "item-\(id)", threadId: threadId, adapterGeneration: 1, kind: .userQuestion,
    state: .pending,
    payload: [
      "kind": "user_question", "method": "request_user_input_async", "answerable": true,
      "request": AsyncQuestions.requestPayload(
        itemId: "item-\(id)", questions: [["title": "Which one?", "options": ["A", "B"]]]),
    ], createdAt: minutes(1), updatedAt: minutes(1))
}

private func resolved(_ request: RuntimeRequest) -> RuntimeRequest {
  var copy = request
  copy.state = .resolved
  return copy
}

private func brief(_ threadId: String, _ requests: [RuntimeRequest]) throws -> ScriptedTransport.Reply {
  .result(try JSONValue(encoding: ThreadBrief.Result(threadId: threadId, requests: requests)))
}

private func answered(_ request: RuntimeRequest) throws -> ScriptedTransport.Reply {
  .result(try JSONValue(encoding: RequestRespond.Result(request: resolved(request))))
}

@MainActor
private func connected(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
  let model = WorkspaceModel(transportProvider: { transport })
  model.now = { Date(timeIntervalSince1970: 1_793_000_000 + 600) }
  model.isDetailOnScreen = true
  // An event's follow-up `thread.read` would move the request revision under a brief read.
  model.refetchDelay = .seconds(3600)
  model.connect()
  let link = await model.settledLink()
  try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
  return model
}

/// The answer from a sidebar card: the thread's own request, once, with its progress and refusal kept
/// on the request rather than the window.
@Suite(.serialized) @MainActor struct SidebarAnswerTests {
  private func listed(_ model: WorkspaceModel, _ id: String) throws -> ConversationThread {
    try #require(model.threads.first { $0.id == id })
  }

  /// Connects with one blocked thread whose brief holds `request`, and waits for the brief.
  private func ready(
    _ transport: ScriptedTransport, _ request: RuntimeRequest, thread: ConversationThread? = nil,
    connections: [Connection] = [codex], laterBriefs: [ScriptedTransport.Reply] = []
  ) async throws -> WorkspaceModel {
    transport.set(connections: connections, threads: [thread ?? blocked(request.threadId)])
    transport.script(.threadBrief, [try brief(request.threadId, [request])] + laterBriefs)
    let model = try await connected(transport)
    try await waitUntil("brief stored") { model.brief(for: request.threadId)?.requests == [request] }
    return model
  }

  /// The card's face for `threadId` now, as the list would draw it.
  private func face(_ model: WorkspaceModel, _ threadId: String) throws -> CardContent {
    model.cardContent(for: try listed(model, threadId))
  }

  @Test func allowOnceFromACardSendsTheThreadsOwnAnswer() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let buttons: [CardButton] = [.allowOnce(requestId: "r1"), .deny(requestId: "r1")]
    transport.script(.requestRespond, [try answered(r1)])
    let model = try await ready(transport, r1, laterBriefs: [try brief("ap", [])])
    let content = try face(model, "ap")
    #expect(content.requestId == "r1")
    #expect(content.buttons == buttons)
    #expect(!SidebarCard.disables(.allowOnce(requestId: "r1"), model: model))

    await model.answerFromList(.allowOnce(requestId: "r1"))
    let sent = transport.calls(.requestRespond)
    #expect(sent.count == 1)
    #expect(sent.first?["requestId"] == "r1")
    #expect(sent.first?["decision"] == "allow_once")
    #expect(model.answerStates["r1"] == nil)
    // The brief is read again and comes back empty while the thread's row still counts the request:
    // the card keeps the request it showed, with its buttons disabled, and never offers Open.
    try await waitUntil("brief read again") { model.brief(for: "ap")?.key.epoch == 1 }
    let after = try face(model, "ap")
    #expect(after.requestId == "r1")
    #expect(after.buttons == buttons)
    #expect(after.chip == "ls -la")
    #expect(model.brief(for: "ap")?.stale == true)
    #expect(!model.canRespond(requestId: "r1"))
    for button in buttons { #expect(SidebarCard.disables(button, model: model)) }
    #expect(transport.calls(.threadBrief).count == 2)

    // The row catches up: the thread is working, its brief goes and so does its card.
    transport.emit(try .threadUpdated(working("ap")))
    try await waitUntil("brief dropped") { model.brief(for: "ap") == nil }
    #expect(model.sidebarLayout(filter: nil, collapsed: []).items.map(\.id) == ["row-ap"])
    #expect(transport.calls(.requestRespond).count == 1)
    await model.disconnect()
  }

  /// The real ordering after Allow once, with the thread's own re-read running: the resolved event
  /// and the answer's reply (either first), the brief's re-read coming back empty while the row still
  /// counts the request, then the row's update. On the way the card always shows the request it was
  /// answered for, its buttons disabled, and never Open.
  @Test(arguments: [true, false])
  func afterAnAnswerTheCardKeepsItsFaceUntilTheRowMovesOn(eventFirst: Bool) async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let buttons: [CardButton] = [.allowOnce(requestId: "r1"), .deny(requestId: "r1")]
    transport.script(.requestRespond, [.hold])
    transport.script(.threadRead, [.hold])
    let model = try await ready(
      transport, r1, laterBriefs: [.hold] + (try (0..<6).map { _ in try brief("ap", []) }))
    model.refetchDelay = .milliseconds(20)
    func held(_ step: String) throws {
      let content = try face(model, "ap")
      #expect(content.buttons == buttons, "\(step)")
      #expect(content.requestId == "r1", "\(step)")
      #expect(content.chip == "ls -la", "\(step)")
      for button in buttons { #expect(SidebarCard.disables(button, model: model), "\(step)") }
    }
    let resolvedEvent = AdapterEvent(
      kind: .runtimeRequestResolved, connectionId: "c1", threadId: "ap", adapterGeneration: 1,
      payload: ["runtimeRequest": try JSONValue(encoding: resolved(r1))])

    let press = Task { await model.answerFromList(.allowOnce(requestId: "r1")) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    try held("the answer is out")
    if eventFirst {
      transport.emit(resolvedEvent)
      try await waitUntil("the row's re-read is out") { transport.heldCount(.threadRead) == 1 }
      try held("the event came")
      #expect(transport.release(.requestRespond, with: try answered(r1)))
      await press.value
      try held("the reply came")
    } else {
      #expect(transport.release(.requestRespond, with: try answered(r1)))
      await press.value
      try held("the reply came")
      transport.emit(resolvedEvent)
      try await waitUntil("the row's re-read is out") { transport.heldCount(.threadRead) == 1 }
      try held("the event came")
    }
    #expect(model.pendingRequestTargets["r1"] == nil)

    // The brief's re-read comes back empty; the row still counts one pending request.
    try await waitUntil("brief read again") { transport.heldCount(.threadBrief) == 1 }
    #expect(transport.release(.threadBrief, with: try brief("ap", [])))
    try await waitUntil("the empty brief is taken") {
      model.brief(for: "ap")?.key.epoch == model.briefEpochs["ap"] && model.briefReads["ap"] == nil
    }
    try held("the brief came back empty")
    #expect(try listed(model, "ap").activity?.pendingRequests == 1)

    // The row's update: the thread is working, so it has no card.
    #expect(
      transport.release(
        .threadRead,
        with: .result(
          try JSONValue(
            encoding: ThreadRead.Result(thread: working("ap"), turns: [], items: [], requests: []))
        )))
    try await waitUntil("brief dropped") { model.brief(for: "ap") == nil }
    #expect(model.sidebarLayout(filter: nil, collapsed: []).items.map(\.id) == ["row-ap"])
    #expect(transport.calls(.requestRespond).count == 1)
    await model.disconnect()
  }

  /// Two requests, the first answered from the card: until the next brief arrives the card keeps the
  /// first with its buttons disabled, then shows the second, which can be answered.
  @Test func afterAnAnswerTheCardKeepsItsFaceUntilTheNextRequestTakesItsPlace() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    var r2 = approval("r2", in: "ap")
    r2.createdAt = minutes(2)
    transport.set(connections: [codex], threads: [blocked("ap")])
    transport.script(.threadBrief, [try brief("ap", [r1, r2]), .hold])
    transport.script(.requestRespond, [.hold])
    let model = try await connected(transport)
    try await waitUntil("brief stored") { model.brief(for: "ap")?.requests == [r1, r2] }
    let first: [CardButton] = [.allowOnce(requestId: "r1"), .deny(requestId: "r1")]
    func held(_ step: String) throws {
      let content = try face(model, "ap")
      #expect(content.buttons == first, "\(step)")
      #expect(content.requestId == "r1", "\(step)")
      #expect(content.more == 1, "\(step)")
      for button in first { #expect(SidebarCard.disables(button, model: model), "\(step)") }
    }

    let press = Task { await model.answerFromList(.allowOnce(requestId: "r1")) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    try held("the answer is out")
    transport.emit(
      AdapterEvent(
        kind: .runtimeRequestResolved, connectionId: "c1", threadId: "ap", adapterGeneration: 1,
        payload: ["runtimeRequest": try JSONValue(encoding: resolved(r1))]))
    try await waitUntil("brief read again") { transport.heldCount(.threadBrief) == 1 }
    try held("the event came")
    #expect(transport.release(.requestRespond, with: try answered(r1)))
    await press.value
    try held("the reply came")

    #expect(transport.release(.threadBrief, with: try brief("ap", [r2])))
    try await waitUntil("next brief") { model.brief(for: "ap")?.requests == [r2] }
    let next = try face(model, "ap")
    #expect(next.requestId == "r2")
    #expect(next.more == 0)
    #expect(next.buttons == [.allowOnce(requestId: "r2"), .deny(requestId: "r2")])
    #expect(model.brief(for: "ap")?.stale == false)
    #expect(model.canRespond(requestId: "r2"))
    #expect(!SidebarCard.disables(.allowOnce(requestId: "r2"), model: model))
    #expect(transport.calls(.requestRespond).count == 1)
    await model.disconnect()
  }

  /// A request answered somewhere else while its card shows it: the card keeps its face with the
  /// buttons disabled, and a press sends nothing.
  @Test func aRequestAnsweredElsewhereLeavesItsCardsButtonsDisabled() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let model = try await ready(transport, r1, laterBriefs: [.hold])
    transport.emit(
      AdapterEvent(
        kind: .runtimeRequestResolved, connectionId: "c1", threadId: "ap", adapterGeneration: 1,
        payload: ["runtimeRequest": try JSONValue(encoding: resolved(r1))]))
    try await waitUntil("brief read again") { transport.heldCount(.threadBrief) == 1 }
    let content = try face(model, "ap")
    #expect(content.buttons == [.allowOnce(requestId: "r1"), .deny(requestId: "r1")])
    #expect(SidebarCard.disables(.allowOnce(requestId: "r1"), model: model))
    await model.answerFromList(.allowOnce(requestId: "r1"))
    #expect(transport.recorded(.requestRespond).isEmpty)
    await model.disconnect()
  }

  /// The pressed button draws its progress while its request cannot be answered (the answer is out,
  /// or it was taken and the card has not left yet), and not once it can be again, as after a refusal.
  @Test func thePressedButtonShowsProgressUntilItCanBePressedAgain() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let allow = CardButton.allowOnce(requestId: "r1")
    transport.script(.requestRespond, [.hold, .failure(WorkspaceError(.internalError, "Refused."))])
    let model = try await ready(transport, r1, laterBriefs: [try brief("ap", [])])
    #expect(!SidebarCard.showsProgress(allow, pressed: allow, model: model))
    #expect(!SidebarCard.showsProgress(allow, pressed: nil, model: model))

    let press = Task { await model.answerFromList(allow) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    #expect(SidebarCard.showsProgress(allow, pressed: allow, model: model))
    #expect(!SidebarCard.showsProgress(.deny(requestId: "r1"), pressed: allow, model: model))
    #expect(!SidebarCard.showsProgress(.open, pressed: .open, model: model))
    #expect(transport.release(.requestRespond, with: try answered(r1)))
    await press.value
    // Taken: the card has not left, and the progress stays.
    #expect(SidebarCard.showsProgress(allow, pressed: allow, model: model))
    await model.disconnect()

    // A refusal brings the buttons back, with no progress.
    let other = ScriptedTransport()
    other.script(.requestRespond, [.failure(WorkspaceError(.internalError, "Refused."))])
    let refused = try await ready(other, r1)
    await refused.answerFromList(allow)
    #expect(refused.answerStates["r1"] != nil)
    #expect(!SidebarCard.showsProgress(allow, pressed: allow, model: refused))
    await refused.disconnect()
  }

  /// A card's buttons for a request the model has no routing identity for: Open, unless the thread's
  /// brief is stale, where they stay as they were and are disabled. A thread with no runtime gets Open
  /// either way.
  @Test func aStaleBriefKeepsTheButtonsOfARequestThatCanNoLongerBeAnswered() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let gone = approval("r2", in: "old")
    transport.set(connections: [codex], threads: [blocked("ap"), blocked("old", connectionId: "gone")])
    transport.script(.threadBrief, [.hold, .hold, .hold, .hold])
    let model = try await connected(transport)
    let key = BriefKey(lastActivityAt: minutes(2), epoch: 0)
    model.briefs["ap"] = StoredBrief(requests: [r1], key: key)
    model.briefs["old"] = StoredBrief(requests: [gone], key: key)
    #expect(try face(model, "ap").buttons == [.open])
    #expect(!model.canAnswerFromList(r1))

    model.bumpBriefEpoch("ap")
    model.bumpBriefEpoch("old")
    #expect(model.brief(for: "ap")?.stale == true)
    #expect(model.canAnswerFromList(r1))
    #expect(!model.canAnswer(r1))
    #expect(try face(model, "ap").buttons == [.allowOnce(requestId: "r1"), .deny(requestId: "r1")])
    #expect(SidebarCard.disables(.allowOnce(requestId: "r1"), model: model))
    #expect(try face(model, "old").buttons == [.open])
    await model.disconnect()
  }

  @Test func aChoiceAnswersTheQuestion() async throws {
    let transport = ScriptedTransport()
    let r1 = question("r1", in: "qa")
    transport.script(.requestRespond, [try answered(r1)])
    let model = try await ready(transport, r1, thread: blocked("qa", approvals: 0))
    let content = model.cardContent(for: try listed(model, "qa"))
    let yes = CardButton.choice(requestId: "r1", questionId: "q0", label: "Yes")
    #expect(content.buttons == [yes, .choice(requestId: "r1", questionId: "q0", label: "No")])

    await model.answerFromList(yes)
    let sent = transport.calls(.requestRespond)
    #expect(sent.count == 1)
    #expect(sent.first?["requestId"] == "r1")
    #expect(sent.first?["answers"] == ["q0": ["Yes"]])
    #expect(sent.first?["decision"] == nil)
    await model.disconnect()
  }

  @Test func aChoiceAnswersAnAsyncQuestionTheSameWay() async throws {
    let transport = ScriptedTransport()
    let r1 = asyncQuestion("r1", in: "qa")
    transport.script(.requestRespond, [try answered(r1)])
    let model = try await ready(transport, r1, thread: blocked("qa", approvals: 0))
    let content = model.cardContent(for: try listed(model, "qa"))
    let a = CardButton.choice(requestId: "r1", questionId: "q0", label: "A")
    #expect(content.buttons == [a, .choice(requestId: "r1", questionId: "q0", label: "B")])

    await model.answerFromList(a)
    let sent = transport.calls(.requestRespond)
    #expect(sent.count == 1)
    #expect(sent.first?["requestId"] == "r1")
    #expect(sent.first?["answers"] == ["q0": ["A"]])
    await model.disconnect()
  }

  @Test func whileAnAnswerIsOnItsWayTheButtonsStayAndTheStateIsWaiting() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    transport.script(.requestRespond, [.hold])
    let model = try await ready(transport, r1, laterBriefs: [try brief("ap", [])])
    let before = model.cardContent(for: try listed(model, "ap")).buttons

    let press = Task { await model.answerFromList(.allowOnce(requestId: "r1")) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    #expect(model.answerStates["r1"] == .waiting)
    #expect(model.cardContent(for: try listed(model, "ap")).buttons == before)
    #expect(!model.canAnswer(r1))
    #expect(model.canAnswerFromList(r1))

    #expect(transport.release(.requestRespond, with: try answered(r1)))
    await press.value
    #expect(model.answerStates["r1"] == nil)
    await model.disconnect()
  }

  @Test func aSecondPressWhileWaitingSendsNothing() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    transport.script(.requestRespond, [.hold])
    let model = try await ready(transport, r1, laterBriefs: [try brief("ap", [])])

    let press = Task { await model.answerFromList(.allowOnce(requestId: "r1")) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    await model.answerFromList(.allowOnce(requestId: "r1"))
    await model.answerFromList(.deny(requestId: "r1"))
    await model.respond(requestId: "r1", decision: .allowOnce)
    #expect(transport.recorded(.requestRespond).count == 1)

    #expect(transport.release(.requestRespond, with: try answered(r1)))
    await press.value
    #expect(transport.recorded(.requestRespond).count == 1)
    await model.disconnect()
  }

  @Test func aRefusedAnswerIsShownOnTheRequestNotTheWindow() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let refusal = WorkspaceError(.internalError, "The runtime refused the answer.")
    transport.script(.requestRespond, [.failure(refusal)])
    let model = try await ready(transport, r1)
    let before = model.cardContent(for: try listed(model, "ap")).buttons
    #expect(model.lastError == nil)

    await model.answerFromList(.deny(requestId: "r1"))
    #expect(transport.calls(.requestRespond).first?["decision"] == "deny")
    #expect(model.answerStates["r1"] == .failed(WorkspaceModel.describe(refusal)))
    #expect(model.lastError == nil)
    #expect(model.lastFailure == nil)
    #expect(model.cardContent(for: try listed(model, "ap")).buttons == before)
    #expect(model.canAnswer(r1))
    await model.disconnect()
  }

  /// The window's notice takes its words from `lastError` and its fix from `lastFailure`: a refused
  /// answer leaves both on the earlier failure they described.
  @Test func aRefusedAnswerLeavesAnEarlierFailureAsItWas() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    transport.script(
      .requestRespond, [.failure(WorkspaceError(.unsupportedCapability, "The runtime refused the answer."))])
    let model = try await ready(transport, r1)
    // An earlier failure on the window, both fields set together by `perform`.
    transport.script(.workspaceStopLocalWork, [.failure(WorkspaceError(.internalError, "Stop failed."))])
    _ = await model.stopLocalWork()
    let (error, failure) = (model.lastError, model.lastFailure)
    try #require(error != nil && failure?.code == .internalError)

    await model.answerFromList(.allowOnce(requestId: "r1"))
    #expect(transport.recorded(.requestRespond).count == 1)
    #expect(model.answerStates["r1"] != nil)
    #expect(model.lastError == error)
    #expect(model.lastFailure == failure)
    await model.disconnect()
  }

  @Test func aStaleAnswerSaysNothing() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    transport.script(
      .requestRespond, [.failure(WorkspaceError(.staleRuntimeRequest, "Already answered elsewhere."))])
    let model = try await ready(transport, r1)
    var heard: [String] = []
    model.announce = { heard.append($0) }

    await model.answerFromList(.allowOnce(requestId: "r1"))
    #expect(transport.recorded(.requestRespond).count == 1)
    #expect(model.answerStates["r1"] == nil)
    #expect(model.lastError == nil)
    #expect(model.lastFailure == nil)
    #expect(heard.isEmpty)
    await model.disconnect()
  }

  /// VoiceOver hears a refusal's words when it arrives, once, and nothing while the answer is out: from
  /// a card in the list, and from the thread's own card.
  @Test(arguments: [true, false])
  func aRefusedAnswerIsSpokenOnce(fromList: Bool) async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let refusal = WorkspaceError(.internalError, "The runtime refused the answer.")
    transport.script(.requestRespond, [.hold, try answered(r1)])
    let model = try await ready(transport, r1)
    if !fromList {
      transport.setRead(ThreadRead.Result(thread: blocked("ap"), turns: [], items: [], requests: [r1]))
      await model.openThread(id: "ap")
      try #require(model.detail?.requests.map(\.id) == ["r1"])
    }
    var heard: [String] = []
    model.announce = { heard.append($0) }
    func press() async {
      if fromList {
        await model.answerFromList(.allowOnce(requestId: "r1"))
      } else {
        await model.respond(requestId: "r1", decision: .allowOnce)
      }
    }

    let first = Task { await press() }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    #expect(heard.isEmpty)
    #expect(transport.release(.requestRespond, with: .failure(refusal)))
    await first.value
    #expect(heard == [WorkspaceModel.describe(refusal)])

    // The next press is taken: nothing more is said.
    await press()
    #expect(transport.recorded(.requestRespond).count == 2)
    #expect(model.answerStates["r1"] == nil)
    #expect(heard.count == 1)
    await model.disconnect()
  }

  /// The answer to an async question is sent as a message, so a refused one can leave a turn that failed.
  /// Its end and the refusal are one thing that happened: the first to arrive is spoken, the other not.
  @Test(arguments: [true, false])
  func aRefusedAnswerAndItsFailedTurnAreSpokenOnce(turnFirst: Bool) async throws {
    let transport = ScriptedTransport()
    let model = try await openQuestion(transport)
    var heard: [String] = []
    model.announce = { heard.append($0) }
    let refusal = WorkspaceError(.internalError, "Codex is not running.", details: ["turnId": "new"])
    var failed = PhoneFixture.turn("new", in: "ap", operationId: "op-new", status: .terminal)
    failed.outcome = .failed
    failed.submission = .prepared
    let end = PhoneFixture.turnEvent(.turnFinished, failed)

    transport.script(.requestRespond, [.hold])
    let press = Task { await model.answer(requestId: "r1", answers: ["q0": ["A"]]) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    if turnFirst {
      transport.emit(end)
      try await waitUntil("the turn's end") { !heard.isEmpty }
    }
    #expect(transport.release(.requestRespond, with: .failure(refusal)))
    await press.value
    if !turnFirst { transport.emit(end) }
    // A later turn's end is heard, so the first one's has been read.
    transport.emit(
      PhoneFixture.turnEvent(
        .turnFinished, PhoneFixture.turn("later", in: "ap", operationId: "op-l", status: .terminal)))
    try await waitUntil("the later turn's end") { heard.last == "Turn finished." }
    #expect(heard == [turnFirst ? "Not sent." : WorkspaceModel.describe(refusal), "Turn finished."])
    // The words are on the card either way.
    #expect(model.answerStates["r1"] == .failed(WorkspaceModel.describe(refusal)))
    await model.disconnect()
  }

  /// A refusal can name a turn whose end is still to come, or has nothing to do with it: one that was in
  /// the way, or one the runtime may have taken. Both the refusal and that turn's end are heard.
  @Test(
    arguments: [
      WorkspaceError(
        .protocolInvalid, "A turn is still submitting.", details: ["reason": "turn_active", "turnId": "x"]),
      WorkspaceError(.submissionUnknown, "Codex did not confirm.", details: ["turnId": "x"]),
    ], [true, false])
  func aRefusalDoesNotSilenceAnotherTurnsEnd(_ refusal: WorkspaceError, turnFirst: Bool) async throws {
    let transport = ScriptedTransport()
    let model = try await openQuestion(transport)
    var heard: [String] = []
    model.announce = { heard.append($0) }
    let end = PhoneFixture.turnEvent(
      .turnFinished, PhoneFixture.turn("x", in: "ap", operationId: "op-x", status: .terminal))
    if turnFirst {
      transport.emit(end)
      try await waitUntil("the turn's end") { heard == ["Turn finished."] }
    }
    transport.script(.requestRespond, [.failure(refusal)])
    await model.answer(requestId: "r1", answers: ["q0": ["A"]])
    if !turnFirst { transport.emit(end) }
    try await waitUntil("both") { heard.count == 2 }
    #expect(Set(heard) == ["Turn finished.", WorkspaceModel.describe(refusal)])
    await model.disconnect()
  }

  /// A thread on screen with an async question open and no turn running.
  private func openQuestion(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
    let r1 = asyncQuestion("r1", in: "ap")
    let thread = blocked("ap", approvals: 0)
    let model = try await ready(transport, r1, thread: thread)
    transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: [r1]))
    await model.openThread(id: "ap")
    try #require(model.detail?.requests.map(\.id) == ["r1"])
    return model
  }

  /// A refusal for an account that has signed out is not spoken.
  @Test func aRefusalAfterSigningOutIsNotSpoken() async throws {
    let transport = ScriptedTransport()
    transport.script(.requestRespond, [.hold])
    let model = try await ready(transport, approval("r1", in: "ap"))
    var heard: [String] = []
    model.announce = { heard.append($0) }
    let press = Task { await model.answerFromList(.allowOnce(requestId: "r1")) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    model.forgetWorkspace()
    #expect(
      transport.release(.requestRespond, with: .failure(WorkspaceError(.internalError, "Refused."))))
    await press.value
    #expect(heard.isEmpty)
    await model.disconnect()
  }

  enum Unsent: CaseIterable { case answer, command, server }

  /// "Coordinator is not connected." stands without an earlier failure, whose words and fix would
  /// otherwise be shown in its place.
  @Test(arguments: Unsent.allCases)
  func notConnectedDropsAnEarlierFailure(_ unsent: Unsent) async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport, approval("r1", in: "ap"))
    transport.script(.workspaceStopLocalWork, [.failure(WorkspaceError(.internalError, "Stop failed."))])
    _ = await model.stopLocalWork()
    await model.disconnect()
    try #require(model.lastFailure?.code == .internalError)

    switch unsent {
    case .answer: await model.respond(requestId: "r1", decision: .allowOnce)
    case .command: _ = await model.stopLocalWork()
    case .server: await model.stopServer(id: "s1")
    }
    #expect(model.lastError == "Coordinator is not connected.")
    #expect(model.lastFailure == nil)
    #expect(model.sidebarError() == "Coordinator is not connected.")
  }

  @Test func theThreadsOwnCardRecordsTheSameState() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let refusal = WorkspaceError(.internalError, "The runtime refused the answer.")
    transport.script(.requestRespond, [.failure(refusal)])
    let model = try await ready(transport, r1)
    transport.setRead(ThreadRead.Result(thread: blocked("ap"), turns: [], items: [], requests: [r1]))
    await model.openThread(id: "ap")
    try #require(model.detail?.requests.map(\.id) == ["r1"])

    await model.respond(requestId: "r1", decision: .allowOnce)
    #expect(transport.recorded(.requestRespond).count == 1)
    #expect(model.answerStates["r1"] == .failed(WorkspaceModel.describe(refusal)))
    #expect(model.lastError == nil)
    #expect(model.detail?.requests.map(\.id) == ["r1"])
    await model.disconnect()
  }

  /// The Mac's own card draws no words while a local answer is out (its buttons are only disabled),
  /// and draws a refusal's words under the request.
  @Test func onTheMacAWaitingAnswerHasNoWordsAndARefusalHasItsOwn() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let refusal = WorkspaceError(.internalError, "The runtime refused the answer.")
    transport.script(.requestRespond, [.hold])
    let model = try await ready(transport, r1)

    let press = Task { await model.respond(requestId: "r1", decision: .allowOnce) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    #expect(model.answerStates["r1"] == .waiting)
    #expect(model.shownAnswerState(requestId: "r1") == nil)
    #expect(!model.canAnswer(r1))

    #expect(transport.release(.requestRespond, with: .failure(refusal)))
    await press.value
    #expect(model.shownAnswerState(requestId: "r1") == .failed(WorkspaceModel.describe(refusal)))
    #expect(model.shownAnswerState(requestId: "r1")?.label == WorkspaceModel.describe(refusal))
    await model.disconnect()
  }

  @Test func answeringFromACardStartsNoArrival() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    transport.script(.requestRespond, [try answered(r1)])
    let model = try await ready(transport, r1, laterBriefs: [try brief("ap", [])])
    #expect(model.arrival(for: try listed(model, "ap")) == nil)

    await model.answerFromList(.allowOnce(requestId: "r1"))
    #expect(model.arrival(for: try listed(model, "ap")) == nil)
    transport.emit(try .threadUpdated(working("ap")))
    try await waitUntil("thread working") {
      model.threads.first { $0.id == "ap" }.map(model.state) == .working
    }
    #expect(model.arrival(for: try listed(model, "ap")) == nil)
    await model.disconnect()
  }

  @Test func aThreadWithNoRuntimeOffersOpen() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let model = try await ready(transport, r1, thread: blocked("ap", connectionId: "gone"))
    let thread = try listed(model, "ap")
    #expect(model.runtimeUnavailableReason(for: thread) != nil)
    #expect(model.cardContent(for: thread).buttons == [.open])
    await model.disconnect()
  }

  /// How a thread's connection takes an answer: Codex and Claude as a harness, B4 as historical, and
  /// an agent-protocol connection (or a `protocol.prompt.` request on any other) as a prompt, which is
  /// supported only for a B4 peer's own prompt.
  @Test func theConnectionDecidesHowACardsRequestIsAnswered() async throws {
    let transport = ScriptedTransport()
    let connections = [
      codex, Connection(id: "cl", kind: .claude, label: "Claude", target: "", status: .ready),
      Connection(id: "b4", kind: .b4, label: "B4", target: "", status: .ready),
      Connection(
        id: "peer", kind: .agentProtocol, label: "Peer", target: "", peerProfile: .b4, status: .ready),
      Connection(
        id: "other", kind: .agentProtocol, label: "Other", target: "", peerProfile: .agentProtocol,
        status: .ready),
    ]
    let ids = ["c1", "cl", "b4", "peer", "other", "gone"]
    transport.set(connections: connections, threads: ids.map { blocked("t-\($0)", connectionId: $0) })
    transport.script(.threadBrief, ids.map { _ in .hold })
    let model = try await connected(transport)
    func runtime(_ connectionId: String, _ requestId: String?) throws -> CardRuntime {
      let thread = try listed(model, "t-\(connectionId)")
      return model.cardRuntime(thread, shown: requestId.map { approval($0, in: thread.id) })
    }
    let prompt = "protocol.prompt.p1"
    #expect(try runtime("c1", "r1") == .harness)
    #expect(try runtime("c1", nil) == .harness)
    #expect(try runtime("cl", "r1") == .harness)
    #expect(try runtime("gone", "r1") == .harness)
    #expect(try runtime("b4", "r1") == .historical)
    #expect(try runtime("b4", prompt) == .historical)
    #expect(try runtime("peer", prompt) == .prompt(supported: true))
    #expect(try runtime("peer", "r1") == .prompt(supported: false))
    #expect(try runtime("peer", nil) == .prompt(supported: false))
    #expect(try runtime("other", prompt) == .prompt(supported: false))
    #expect(try runtime("c1", prompt) == .prompt(supported: false))
    #expect(try runtime("gone", prompt) == .prompt(supported: false))
    await model.disconnect()
  }

  /// A choice from the card ends the question, so what the owner had chosen and typed for it in the
  /// thread goes, as after the thread's own card answers it. A refused choice keeps it.
  @Test func aChoiceFromACardDropsTheQuestionsDraft() async throws {
    let transport = ScriptedTransport()
    let r1 = asyncQuestion("r1", in: "qa")
    let a = CardButton.choice(requestId: "r1", questionId: "q0", label: "A")
    transport.script(
      .requestRespond, [.failure(WorkspaceError(.internalError, "Refused.")), try answered(r1)])
    let model = try await ready(
      transport, r1, thread: blocked("qa", approvals: 0), laterBriefs: [try brief("qa", [])])
    var draft = model.questionDraft(r1)
    draft.typed["q0"] = "Neither, use C"
    model.setQuestionDraft(draft, requestId: "r1")

    await model.answerFromList(a)
    #expect(model.answerStates["r1"] != nil)
    #expect(model.questionDrafts["r1"] == draft)

    await model.answerFromList(a)
    #expect(transport.recorded(.requestRespond).count == 2)
    #expect(model.answerStates["r1"] == nil)
    #expect(model.questionDrafts["r1"] == nil)
    await model.disconnect()
  }

  /// The card draws a Hide button, which is no element of its own: its actions are its buttons, then Hide
  /// card, before and after an answer.
  @Test func aCardsActionsAreItsButtonsThenHideCard() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let model = try await ready(transport, r1)
    let thread = try listed(model, "ap")
    let screen = HostedScreen(
      SidebarCard(model: model, thread: thread, project: nil, content: try face(model, "ap"), edge: .rest)
        .frame(width: 216), size: CGSize(width: 216, height: 160))
    defer { screen.close() }
    try await screen.until("the card") { screen.has("thread-card") }
    #expect(
      screen.element("thread-card")?.customActions.map(\.name) == ["Allow once", "Deny", "Hide card"])
    #expect(screen.element("thread-card")?.children.isEmpty == true)
    model.answerStates["r1"] = .waiting
    #expect(SidebarCard.disables(.deny(requestId: "r1"), model: model))
    // Long enough for the card to be drawn again.
    var turns = 0
    try await screen.until("the waiting card") {
      turns += 1
      return turns > 40
    }
    #expect(
      screen.element("thread-card")?.customActions.map(\.name) == ["Allow once", "Deny", "Hide card"])
    await model.disconnect()
  }

  @Test func openReviewAndAnswerSendNothing() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    let model = try await ready(transport, r1)

    await model.answerFromList(.open)
    await model.answerFromList(.review)
    await model.answerFromList(.answer)
    #expect(transport.recorded(.requestRespond).isEmpty)
    #expect(model.answerStates.isEmpty)
    #expect(model.selectedThreadId == nil)
    await model.disconnect()
  }
}
