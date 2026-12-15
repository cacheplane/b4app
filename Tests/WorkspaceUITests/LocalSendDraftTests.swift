import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite @MainActor struct LocalSendDraftTests {
  @Test(arguments: [false, true], [false, true])
  func unavailableEndpointPreservesCurrentDraft(eventFirst: Bool, newerText: Bool) async throws {
    let transport = ScriptedTransport()
    let connection = Connection(
      id: "codex", kind: .codex, label: "Current Codex", enabled: true,
      target: "/fixture/codex", status: .ready, authStatus: .authenticated)
    let thread = ConversationThread(
      id: "current-thread", connectionId: connection.id, nativeThreadId: "native-thread")
    transport.set(connections: [connection], threads: [thread])
    transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
    transport.script(.turnSend, [.hold])
    let draft = Draft(threadId: thread.id, text: "keep this current runtime draft")
    transport.script(.draftSave, [.result(try JSONValue(encoding: DraftSave.Result(draft: draft)))])
    let model = WorkspaceModel(transportProvider: { transport })
    model.draftSaveDelay = .seconds(30)
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: thread.id)
    model.composerText = draft.text
    let sending = Task { await model.send() }
    try await waitUntil("held local send") { transport.heldCount(.turnSend) == 1 }
    let expected = newerText ? "newer text while sending" : draft.text
    if newerText { model.composerText = expected }
    let turn = Turn(
      id: "refused", threadId: thread.id, operationId: "send", status: .terminal,
      submission: .prepared, outcome: .failed)
    let event = AdapterEvent(
      kind: .turnFinished, connectionId: connection.id, threadId: thread.id, turnId: turn.id,
      payload: ["turn": try JSONValue(encoding: turn)])
    if eventFirst {
      transport.emit(event)
      try await waitUntil("terminal refusal") { model.detail?.turns.first?.status == .terminal }
    }
    try #require(
      transport.release(
        .turnSend,
        with: .failure(
          WorkspaceError(
            .endpointUnavailable, "Current runtime is stopped", details: ["turnId": "refused"])))
    )
    await sending.value
    #expect(model.lastFailure?.code == .endpointUnavailable)
    #expect(model.composerText == expected)
    if !eventFirst {
      transport.emit(event)
      try await waitUntil("late terminal refusal") { model.detail?.turns.first?.status == .terminal }
      #expect(model.composerText == expected)
    }
    await model.persistDraftNow()
    #expect(transport.calls(.draftSave).last?["text"]?.stringValue == expected)
    #expect(transport.calls(.turnSend).count == 1, "Restoring a draft must not resend it")
    await model.disconnect()
  }

  /// A message sent during a running turn that the runtime refused after the Mac stored it (the item
  /// reads "Not sent.") comes back to the composer, as any failed send's does (D-270).
  @Test func aRefusedSteerRestoresTheDraft() async throws {
    let transport = ScriptedTransport()
    let connection = Connection(
      id: "codex", kind: .codex, label: "Codex", enabled: true, target: "/fixture/codex", status: .ready,
      authStatus: .authenticated)
    let thread = ConversationThread(id: "th", connectionId: connection.id, nativeThreadId: "native-thread")
    let running = Turn(
      id: "turn-1", threadId: thread.id, operationId: "op-first", nativeTurnId: "n-1", status: .running,
      submission: .acknowledged)
    transport.set(connections: [connection], threads: [thread])
    transport.setRead(ThreadRead.Result(thread: thread, turns: [running], items: [], requests: []))
    transport.script(
      .turnSend,
      [
        .failure(
          WorkspaceError(
            .protocolInvalid, "Codex did not take the message.",
            details: ["reason": "command_during_turn", "itemId": "u2"]))
      ])
    let model = WorkspaceModel(transportProvider: { transport })
    model.draftSaveDelay = .seconds(30)
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: thread.id)
    #expect(model.detail?.activeTurn?.id == "turn-1")
    model.composerText = "and this"
    await model.send()
    #expect(transport.calls(.turnSend).count == 1)
    #expect(model.lastFailure?.code == .protocolInvalid)
    #expect(model.composerText == "and this")
    await model.disconnect()
  }

  private static func restartModel(
    _ replies: [ScriptedTransport.Reply]
  ) async throws
    -> (WorkspaceModel, ScriptedTransport)
  {
    let transport = ScriptedTransport()
    let connection = Connection(
      id: "claude", kind: .claude, label: "Claude", enabled: true, target: "/fixture/claude",
      status: .ready, authStatus: .authenticated)
    let thread = ConversationThread(id: "th", connectionId: connection.id, nativeThreadId: "native")
    transport.set(connections: [connection], threads: [thread])
    transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
    transport.script(.turnSend, replies)
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.openThread(id: thread.id)
    return (model, transport)
  }

  private static let restartRefusal = ScriptedTransport.Reply.failure(
    WorkspaceError(
      .protocolInvalid, "Claude Code has to restart.", details: ["reason": "restart_required"]))

  @Test func restartAndSendSendsTheCurrentDraftOnce() async throws {
    let turn = Turn(
      id: "turn-2", threadId: "th", operationId: "op", status: .running, submission: .acknowledged)
    let (model, transport) = try await Self.restartModel([
      Self.restartRefusal, .result(try JSONValue(encoding: TurnSend.Result(turn: turn))),
    ])
    model.composerText = "first"
    await model.send()
    #expect(model.remediation?.action == .restartAndSend)
    #expect(model.composerText == "first")
    model.composerText = "first, edited"
    await model.perform(.restartAndSend)
    let calls = transport.calls(.turnSend)
    #expect(calls.count == 2)
    #expect(calls[0]["allowRestart"] == nil)
    #expect(calls[1]["allowRestart"] == true)
    #expect(calls[1]["text"] == "first, edited")
    #expect(model.composerText.isEmpty)
    #expect(model.lastError == nil)
    await model.disconnect()
  }

  @Test func aFailedRestartAndSendKeepsItsOwnError() async throws {
    let (model, _) = try await Self.restartModel([
      Self.restartRefusal, .failure(WorkspaceError(.endpointUnavailable, "claude exited")),
    ])
    model.composerText = "first"
    await model.send()
    await model.perform(.restartAndSend)
    #expect(model.lastFailure?.code == .endpointUnavailable)
    #expect(model.composerText == "first")
    await model.disconnect()
  }
}
