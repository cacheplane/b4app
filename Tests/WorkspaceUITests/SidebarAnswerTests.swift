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

  @Test func allowOnceFromACardSendsTheThreadsOwnAnswer() async throws {
    let transport = ScriptedTransport()
    let r1 = approval("r1", in: "ap")
    transport.script(.requestRespond, [try answered(r1)])
    let model = try await ready(transport, r1, laterBriefs: [try brief("ap", [])])
    let content = model.cardContent(for: try listed(model, "ap"))
    #expect(content.requestId == "r1")
    #expect(content.buttons == [.allowOnce(requestId: "r1"), .deny(requestId: "r1")])

    await model.answerFromList(.allowOnce(requestId: "r1"))
    let sent = transport.calls(.requestRespond)
    #expect(sent.count == 1)
    #expect(sent.first?["requestId"] == "r1")
    #expect(sent.first?["decision"] == "allow_once")
    try await waitUntil("brief read again") { model.brief(for: "ap")?.requests == [] }
    #expect(model.cardContent(for: try listed(model, "ap")).requestId == nil)
    #expect(model.answerStates["r1"] == nil)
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

    await model.answerFromList(.allowOnce(requestId: "r1"))
    #expect(transport.recorded(.requestRespond).count == 1)
    #expect(model.answerStates["r1"] == nil)
    #expect(model.lastError == nil)
    await model.disconnect()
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
