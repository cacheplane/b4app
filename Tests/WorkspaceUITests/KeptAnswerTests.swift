import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

private func minutes(_ n: Int) -> String {
  Timestamp.string(from: Date(timeIntervalSince1970: 1_793_000_000 + Double(n) * 60))
}

/// A thread on a B4 peer whose turn is paused for `prompts` prompts.
private func paused(_ prompts: Int, at: Int = 2) -> ConversationThread {
  ConversationThread(
    id: "ap", connectionId: "c1", nativeThreadId: "n-ap", title: "ap", pinned: false, archived: false,
    createdAt: minutes(0), updatedAt: minutes(0), environmentId: nil,
    activity: ThreadActivity(
      latestTurnId: nil, latestTurnStatus: nil, latestTurnOutcome: nil, pendingRequests: prompts,
      pendingApprovals: prompts, lastActivityAt: minutes(at)))
}

private func prompt(_ name: String) -> RuntimeRequest {
  let id = "protocol.prompt.\(name)"
  return RuntimeRequest(
    id: id, nativeRequestId: id, threadId: "ap", adapterGeneration: 0, kind: .toolPermission, state: .pending,
    payload: ["kind": "tool", "detail": .string("Verify \(name)"), "allowedDecisions": ["once", "deny"]],
    createdAt: minutes(1), updatedAt: minutes(1))
}

/// The prompt as the coordinator's store has it once it holds an answer to it.
private func kept(_ request: RuntimeRequest, at: Int = 3) -> RuntimeRequest {
  var copy = request
  var payload = request.payload.objectValue ?? [:]
  payload["answerKept"] = true
  copy.payload = .object(payload)
  copy.updatedAt = minutes(at)
  return copy
}

private func deny(_ request: RuntimeRequest) -> CardButton { .deny(requestId: request.id) }

private func brief(_ requests: [RuntimeRequest]) throws -> ScriptedTransport.Reply {
  .result(try JSONValue(encoding: ThreadBrief.Result(threadId: "ap", requests: requests)))
}

private func reply(_ request: RuntimeRequest) throws -> ScriptedTransport.Reply {
  .result(try JSONValue(encoding: RequestRespond.Result(request: request)))
}

/// An Agent Protocol turn that asks several things at once is answered as a whole: the coordinator keeps
/// each answer until every prompt has one, and says so in the prompt's row.
@Suite(.serialized) @MainActor struct KeptAnswerTests {
  private let maple = prompt("maple")
  private let oak = prompt("oak")
  private let elm = prompt("elm")

  /// The Mac's model with a thread paused for `prompts`, and those also in the open thread when `opened`.
  private func ready(
    _ transport: ScriptedTransport, _ prompts: [RuntimeRequest], opened: Bool = false,
    laterBriefs: [ScriptedTransport.Reply] = []
  ) async throws -> WorkspaceModel {
    let connection = Connection(
      id: "c1", kind: .agentProtocol, label: "B4", target: "https://example.invalid", b4Mode: .remote,
      peerProfile: .b4, agentId: "/chat#agent", authMode: .some(.none), status: .ready)
    transport.set(connections: [connection], threads: [paused(prompts.count)])
    transport.setRead(
      ThreadRead.Result(thread: paused(prompts.count), turns: [], items: [], requests: prompts))
    transport.script(.threadBrief, [try brief(prompts)] + laterBriefs)
    let model = WorkspaceModel(transportProvider: { transport })
    model.allowsProtocolExecution = { _ in true }
    model.now = { Date(timeIntervalSince1970: 1_793_000_000 + 600) }
    model.isDetailOnScreen = opened
    model.refetchDelay = .seconds(3600)
    model.connect()
    let link = await model.settledLink()
    try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
    try await waitUntil("brief stored") { model.brief(for: "ap")?.requests == prompts }
    if opened { await model.openThread(id: "ap") }
    return model
  }

  private func card(_ model: WorkspaceModel) throws -> CardContent {
    model.cardContent(for: try #require(model.threads.first))
  }

  private func popover(_ model: WorkspaceModel) throws -> PopoverContent {
    model.popoverContent(for: try #require(model.threads.first))
  }

  private func isLive(_ request: RuntimeRequest, _ model: WorkspaceModel) -> Bool {
    !SidebarCard.disables(deny(request), model: model)
  }

  private func press(
    _ request: RuntimeRequest, _ model: WorkspaceModel, _ transport: ScriptedTransport,
    _ answer: ScriptedTransport.Reply
  ) async {
    transport.script(.requestRespond, [answer])
    await model.answerFromList(deny(request))
  }

  @Test func aKeptAnswerBringsUpTheNextPromptOnTheCardAndInThePopover() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport, [maple, oak, elm])
    #expect(try card(model).ask == "Verify maple")
    #expect(try card(model).more == 2)
    #expect(isLive(maple, model))

    await press(maple, model, transport, try reply(kept(maple)))
    #expect(try card(model).ask == "Verify oak")
    #expect(try card(model).buttons == [.review, deny(oak)])
    #expect(try card(model).more == 1)
    #expect(try popover(model).body == .ask(card(model)))
    #expect(try popover(model).actions == .card(card(model).buttons))
    #expect(isLive(oak, model))

    await press(oak, model, transport, try reply(kept(oak)))
    #expect(try card(model).ask == "Verify elm")
    #expect(try card(model).more == 0)
    #expect(isLive(elm, model))

    // The coordinator refuses a second answer to a prompt, so none is sent, from the list or the thread.
    for request in [maple, oak] {
      #expect(!isLive(request, model))
      await model.answerFromList(deny(request))
      await model.respond(requestId: request.id, decision: .allowOnce)
    }
    #expect(transport.calls(.requestRespond).count == 2)
    await model.disconnect()
  }

  /// The next prompt is a new ask, so the second in which a change holds the answers starts again.
  @Test func theNextPromptIsHeldLikeAnyNewAsk() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport, [maple, oak])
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

    await press(maple, model, transport, try reply(kept(maple)))
    // Before the list is drawn again the pointer is still over the first prompt's button.
    await model.answerFromList(deny(maple))
    #expect(try card(model).requestId == oak.id)
    hold.note(motion(), now: start + 5)
    #expect(hold.holds(now: start + 5.99))
    #expect(!hold.holds(now: start + 6))
    #expect(transport.calls(.requestRespond).count == 1)
    await model.disconnect()
  }

  /// Answered on the phone, from the CLI, or before the app started: the brief alone says so.
  @Test func anAnswerGivenElsewhereBringsUpTheNextPrompt() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport, [maple, oak], laterBriefs: [try brief([kept(maple), oak])])
    #expect(try card(model).requestId == maple.id)
    transport.emit(try .threadUpdated(paused(2, at: 3)))
    try await waitUntil("read again") { model.brief(for: "ap")?.requests.first == kept(maple) }
    #expect(try card(model).requestId == oak.id)
    #expect(try card(model).more == 0)
    #expect(!isLive(maple, model) && isLive(oak, model))
    await model.answerFromList(deny(maple))
    #expect(transport.calls(.requestRespond).isEmpty)
    await model.disconnect()
  }

  /// Every prompt has an answer and the agent has not confirmed them: the last one stays, keeps its face
  /// while its answer is out, and then only opens the thread.
  @Test func onceEveryPromptIsAnsweredTheCardOnlyOpensTheThread() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(
      transport, [kept(maple), oak], laterBriefs: [try brief([kept(maple), kept(oak, at: 4)])])
    let before = try card(model)
    #expect(before.requestId == oak.id && before.more == 0)

    transport.script(.requestRespond, [.hold])
    let last = Task { await model.answerFromList(deny(oak)) }
    try await waitUntil("answer sent") { transport.heldCount(.requestRespond) == 1 }
    transport.emit(try .threadUpdated(paused(2, at: 4)))
    try await waitUntil("read again") { model.brief(for: "ap")?.requests.last == kept(oak, at: 4) }
    #expect(try card(model) == before)
    #expect(!isLive(oak, model))

    #expect(transport.release(.requestRespond, with: try reply(kept(oak, at: 4))))
    await last.value
    #expect(try card(model).requestId == oak.id)
    #expect(try card(model).buttons == [.open])
    #expect(!isLive(maple, model) && !isLive(oak, model))
    await model.disconnect()
  }

  @Test func aRefusedLaterAnswerStaysOnItsPrompt() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport, [maple, oak])
    await press(maple, model, transport, try reply(kept(maple)))
    let refusal = WorkspaceError(.internalError, "The agent is not running.")
    await press(oak, model, transport, .failure(refusal))
    #expect(try card(model).requestId == oak.id)
    #expect(model.shownAnswerState(requestId: oak.id) == .failed(WorkspaceModel.describe(refusal)))
    #expect(isLive(oak, model) && !isLive(maple, model))
    await model.disconnect()
  }

  /// The thread's own cards: the kept one is closed at once, with no read in between.
  @Test func theThreadsOwnCardIsClosedForAKeptPrompt() async throws {
    let transport = ScriptedTransport()
    let model = try await ready(transport, [maple, oak], opened: true)
    try #require(model.detail?.requests == [maple, oak])
    transport.script(.requestRespond, [try reply(kept(maple))])
    await model.respond(requestId: maple.id, decision: .deny)
    #expect(model.detail?.requests == [kept(maple), oak])
    #expect(!model.canAnswer(maple) && !model.canAnswer(kept(maple)) && model.canAnswer(oak))
    #expect(!model.saysAccessIsUnverified(kept(maple)))

    // It says why, in other words once nothing is left for the owner to answer.
    let waits = try #require(model.keptAnswerNote(kept(maple)))
    #expect(waits == "Your answer is saved. It is sent once every request here has one.")
    #expect(model.keptAnswerNote(oak) == nil)
    transport.script(.requestRespond, [try reply(kept(oak, at: 4))])
    await model.respond(requestId: oak.id, decision: .allowOnce)
    for request in [kept(maple), kept(oak, at: 4)] {
      #expect(!model.canAnswer(request))
      #expect(model.keptAnswerNote(request) == "Your answer is saved. Waiting for the agent to confirm it.")
    }
    await model.disconnect()
  }
}
