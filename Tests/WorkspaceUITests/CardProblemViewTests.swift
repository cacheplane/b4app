#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// What is wrong with a thread, in its card, and its buttons pressed.
  extension ThreadCardViewTests {
    private static let refusal = WorkspaceError(
      .protocolInvalid, "This thread's folder is gone (/work/lab). Start a new thread to continue.",
      details: ["reason": "folder_gone", "folder": "/work/lab"])

    private func event(
      _ kind: EventKind, _ payload: JSONValue, thread: String = "t1"
    ) -> AdapterEvent {
      AdapterEvent(kind: kind, connectionId: "claude-1", threadId: thread, turnId: "t1", payload: payload)
    }

    private func read(
      _ turns: [Turn], _ items: [DisplayItem], _ model: WorkspaceModel
    ) throws
      -> ScriptedTransport.Reply
    {
      let thread = try #require(model.detail?.thread)
      return .result(
        try JSONValue(
          encoding: ThreadRead.Result(thread: thread, turns: turns, items: F.numbered(items), requests: [])))
    }

    private func setContinuity(
      _ continuity: ThreadContinuity, _ model: WorkspaceModel, _ transport: ScriptedTransport
    ) async throws {
      var thread = try #require(model.detail?.thread)
      thread.continuity = continuity
      transport.emit(
        AdapterEvent(
          kind: .threadUpdated, connectionId: thread.connectionId, threadId: thread.id,
          payload: ["thread": try JSONValue(encoding: thread)]))
      try await waitUntil("the thread's row") { model.detail?.thread.continuity == continuity }
    }

    @Test func lostContactOffersToCheckAndToMoveOn() async throws {
      let transport = ScriptedTransport()
      let lost = [F.turn("t1", .reconciling)]
      let model = try await model(lost, F.working, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      transport.script(.threadReconcile, [try read(lost, F.working, model)])
      try await press(screen, "check-again")
      try await screen.until("no news") { screen.has("problem-result") }
      #expect(screen.label("problem-result") == "Still unknown. Try again in a moment.")
      // What the field said of it is the card's now.
      #expect(!screen.has("error-banner"))
      #expect(frames(screen, "check-again").count == 1)
      #expect(!screen.elements.contains { $0.label?.contains("stopped before this turn") == true })
      transport.script(.turnAbandon, [.failure(WorkspaceError(.internalError, "Not now."))])
      try await press(screen, "abandon")
      try await screen.until("why not") { screen.label("problem-result") == "Not now." }
      #expect(transport.recorded(.turnAbandon).count == 1 && !screen.has("error-banner"))
      await model.disconnect()
    }

    @Test func aSignedOutTurnWaitsForTheSignIn() async throws {
      let transport = ScriptedTransport()
      let items = [F.user(failure: .signedOut)] + F.working.dropFirst()
      let model = try await model([F.ended(.failed)], Array(items), transport: transport, auth: .required)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-problem") }
      #expect(frames(screen, "card-step").count == 4 && !screen.has("turn-line"))
      transport.script(
        .connectionLogin, [.failure(WorkspaceError(.internalError, "The browser did not open."))])
      try await press(screen, "sign-in")
      try await screen.until("why not") { screen.label("problem-result") == "The browser did not open." }
      transport.emit(
        .connectionChanged(
          connectionId: "claude-1", status: .ready, authStatus: .authenticated, transport: .connected))
      try await screen.until("its line") { screen.has("turn-line") && !screen.has("card-problem") }
      await model.disconnect()
    }

    @Test func aGoneFoldersNewThreadTakesTheMessage() async throws {
      let transport = ScriptedTransport()
      let model = try await model([F.ended()], F.finished, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      transport.script(.turnSend, [.failure(Self.refusal)])
      model.composerText = "Now update the notes"
      try await press(screen, "send")
      try await screen.until("the problem") { screen.has("card-problem") }
      #expect(screen.label("problem-path") == "/work/lab" && model.composerText == "Now update the notes")
      model.newThreadDraft.text = "Begun before"
      try await press(screen, "problem-new-thread")
      try await screen.until("the new thread") { model.selectedThreadId == nil }
      #expect(model.newThreadDraft.text == "Now update the notes\n\nBegun before")
      #expect(model.lastError == nil)
      await model.disconnect()
    }

    @Test func aRestartSendsWhatIsInTheField() async throws {
      let transport = ScriptedTransport()
      let model = try await model([F.ended()], F.finished, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      let refusal = WorkspaceError(
        .protocolInvalid, "Claude Code has to restart.",
        details: ["reason": "restart_required", "agents": 0, "commands": 0])
      transport.script(.turnSend, [.failure(refusal), .hold])
      model.composerText = "Go on"
      try await press(screen, "send")
      try await press(screen, "restart-and-send")
      try await screen.until("sent again") { transport.recorded(.turnSend).count == 2 }
      let sent = try #require(transport.recorded(.turnSend).last)
      #expect(sent.params["allowRestart"] == true && sent.params["text"] == "Go on")
      await model.disconnect()
    }

    /// It passes by itself: no lasting error, here or in another thread.
    @Test func tryingAgainPasses() async throws {
      let transport = ScriptedTransport()
      let model = try await model([F.turn()], F.working, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the command") { screen.label("card-doing")?.contains("swift test") == true }
      let retry: JSONValue = ["message": "stream lost", "willRetry": true, "turnFailure": "connection"]
      transport.emit(event(.adapterError, retry, thread: "elsewhere"))
      transport.emit(event(.adapterError, retry))
      try await screen.until("trying again") {
        screen.label("card-doing") == "Connection problem. Trying again."
      }
      #expect(model.lastError == nil && !screen.has("card-problem"))
      transport.emit(
        event(.messageDelta, ["delta": "On", "itemId": "m9"]))
      try await screen.until("at work") { screen.label("card-doing")?.contains("swift test") == true }
      await model.disconnect()
    }

    @Test func anErrorShowsItsDetailsAndGoes() async throws {
      let transport = ScriptedTransport()
      let model = try await model([F.ended()], F.finished, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      transport.emit(
        AdapterEvent(
          kind: .adapterError, connectionId: "claude-1", threadId: "t1",
          payload: ["message": "npm run dev did not stop.", "backgroundTaskId": "b1"]))
      try await screen.until("the error") { screen.has("card-problem") }
      #expect(!screen.has("error-banner"))
      try await press(screen, "recovery-details")
      try await screen.until("its details") { screen.has("problem-details") }
      try await press(screen, "recovery-dismiss")
      try await screen.until("nothing") { !screen.has("thread-card") }
      await model.disconnect()
    }

    @Test func aTurnsOwnFailureIsNotSaidTwice() async throws {
      let transport = ScriptedTransport()
      let model = try await model([F.turn()], F.working, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      transport.emit(event(.adapterError, ["message": "Limit.", "errorCode": "allowance_exceeded"]))
      try await waitUntil("the error") { model.lastError != nil }
      try await Task.sleep(for: .milliseconds(100))
      #expect(!screen.has("card-problem"))
      await model.disconnect()
    }

    /// The card says the session is gone, so the list says the rest.
    @Test func anErrorBesideAStandingProblemIsInTheList() async throws {
      let transport = ScriptedTransport()
      let model = try await model([F.ended()], F.finished, transport: transport)
      model.lastError = "It could not be renamed."
      #expect(model.sidebarError() == nil)
      try await setContinuity(.missing, model, transport)
      #expect(model.sidebarError() == "It could not be renamed.")
      model.drawsThreadCard = false
      #expect(model.sidebarError() == nil)
      await model.disconnect()
    }

    /// It asks nothing of anyone, so an older error is not what came of it.
    @Test func openingConnectionsSaysNothingOfAnOlderError() async throws {
      let model = try await model([F.ended()], F.finished) { $0.connectionId = "gone" }
      model.lastError = "It could not be renamed."
      let screen = try await screen(model)
      defer { screen.close() }
      let asked = model.settingsRequest
      try await press(screen, "problem-connections")
      try await screen.until("the settings") { model.settingsRequest != asked }
      try await Task.sleep(for: .milliseconds(200))
      #expect(!screen.has("problem-result") && model.lastError != nil)
      await model.disconnect()
    }

    @Test func checkingAMissingSessionSaysWhatCameOfIt() async throws {
      let transport = ScriptedTransport()
      let model = try await model([F.ended()], F.finished, transport: transport)
      var gone = try #require(model.detail?.thread)
      gone.continuity = .missing
      transport.setRead(
        ThreadRead.Result(thread: gone, turns: [F.ended()], items: F.numbered(F.finished), requests: []))
      await model.openThread(id: "t1")
      let screen = try await screen(model)
      defer { screen.close() }
      transport.script(.threadReconcile, [try read([F.ended()], F.finished, model)])
      try await press(screen, "check-again")
      try await screen.until("no news") { screen.has("problem-result") }
      #expect(screen.label("problem-result") == "Checked. Nothing has changed.")
      // It was only archived: the session is there, and what the runtime said to do about it stays.
      let archived = WorkspaceError(
        .protocolInvalid, "It is archived. Unarchive it to continue.",
        details: ["reason": "native_session_archived"])
      transport.script(.threadReconcile, [.failure(archived)])
      try await press(screen, "check-again")
      try await screen.until("the reply") { model.lastError != nil }
      // The thread's own row may come after the reply.
      try await setContinuity(.available, model, transport)
      try await screen.until("the error") {
        screen.has("recovery-dismiss") && !screen.has("problem-new-thread")
      }
      #expect(model.lastError != nil && !screen.has("problem-result"))
      await model.disconnect()
    }

    // MARK: To look at

    @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] != nil))
    func capturesOfProblems() async throws {
      let directory = try #require(ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"])
      func capture(
        _ name: String, _ turns: [Turn], _ items: [DisplayItem], auth: AuthStatus = .authenticated,
        send: WorkspaceError? = nil, events: [AdapterEvent] = [],
        change: (inout ConversationThread) -> Void = { _ in }
      ) async throws {
        let transport = ScriptedTransport()
        let model = try await model(turns, items, transport: transport, auth: auth, change: change)
        if let send {
          transport.script(.turnSend, [.failure(send)])
          model.composerText = "Now update the notes"
          await model.send()
        }
        for event in events { transport.emit(event) }
        for width in Self.columns {
          let screen = try await screen(model, width: width, height: 640)
          defer { screen.close() }
          try await Task.sleep(for: .milliseconds(1_150))
          screen.window.host.layoutSubtreeIfNeeded()
          try await screen.capture(to: "\(directory)/problem-\(name)-\(Int(width))")
        }
        await model.disconnect()
      }
      let failed = [F.user(failure: .signedOut)] + F.working.dropFirst()
      try await capture("lost", [F.turn("t1", .reconciling)], F.working)
      try await capture("lost-no-plan", [F.turn("t1", .reconciling)], [F.user(), F.runs("c1")])
      try await capture("signed-out", [F.ended(.failed)], Array(failed), auth: .required)
      try await capture("folder", [F.ended()], F.finished, send: Self.refusal)
      try await capture(
        "restart", [F.ended(openWork: 1)], F.finished + [F.agent("a1")],
        send: WorkspaceError(
          .protocolInvalid, "Restart.",
          details: ["reason": "restart_required", "agents": 1, "commands": 0]))
      try await capture("session", [F.ended()], F.finished) { $0.continuity = .missing }
      try await capture(
        "retrying", [F.turn()], F.working,
        events: [event(.adapterError, ["message": "x", "willRetry": true, "turnFailure": "connection"])])
      try await capture(
        "other", [F.ended()], F.finished,
        send: WorkspaceError(
          .endpointUnavailable, "Claude Code did not answer.", details: ["nativeMessage": "socket closed"]))
    }
  }
#endif
