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
}
