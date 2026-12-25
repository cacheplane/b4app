#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// Where the Mac's row of choices stands: under the field in a thread and on the new-thread screen,
  /// "Starting…" in its place while a start runs, a failure or a blocked reason under it, and a hidden
  /// question's button on its left. Read from hosted views through their accessibility identifiers, in a
  /// real (offscreen) window. The row itself is `ComposerChoicesRowTests`'.
  @Suite(.serialized) @MainActor struct ComposerRowPlacementTests {
    private static let size = CGSize(width: 720, height: 480)

    /// The snapshot fixture's model.
    private func listModel(
      _ script: ((ScriptedTransport) throws -> Void)? = nil
    ) async throws -> (
      WorkspaceModel, ScriptedTransport
    ) {
      let transport = ScriptedTransport()
      try script?(transport)
      let model = try await ListFixture.model(transport)
      return (model, transport)
    }

    /// The Mac's model of the new-thread tests (`Phone.macModel`).
    private func macModel(
      connections: [Connection] = Phone.macConnections,
      environments: [WorkEnvironment] = Phone.macEnvironments
    ) async throws -> (WorkspaceModel, ScriptedTransport) {
      let transport = ScriptedTransport()
      let model = try await Phone.macModel(transport, connections: connections, environments: environments)
      return (model, transport)
    }

    /// A thread's composer under the fixture's Claude thread, in the reading column.
    private func threadComposer(_ model: WorkspaceModel) throws -> HostedScreen {
      let thread = try #require(model.threads.first { $0.id == "busy" })
      let detail = ThreadDetail(thread: thread, turns: [], items: [], requests: [])
      return HostedScreen(ComposerView(model: model, detail: detail), size: CGSize(width: 720, height: 240))
    }

    private func newThread(_ model: WorkspaceModel) -> HostedScreen {
      HostedScreen(NewThreadView(model: model), size: Self.size)
    }

    // MARK: in a thread

    @Test func aThreadComposerDrawsTheRow() async throws {
      let (model, _) = try await listModel()
      let screen = try threadComposer(model)
      defer { screen.close() }
      try await screen.until("the row") { screen.has("composer-choices") }
      #expect(!screen.has("picker-place"))
      #expect(!screen.has("picker-runtime"))
      #expect(screen.element("picker-provider")?.role == .staticText)
      #expect(screen.value("picker-provider") == "Claude Code")
      for menu in ["picker-model", "picker-permission"] {
        #expect(screen.element(menu)?.role == .menuButton, "\(menu)")
      }
      #expect(screen.has("send"))
      #expect(screen.has("composer"))
      await model.disconnect()
    }

    /// A stored row that still says normal density changes nothing: the Mac draws the same row.
    @Test func aStoredNormalDensityStillDrawsTheRow() async throws {
      let (model, _) = try await listModel { transport in
        transport.script(
          .viewSettingsGet,
          [
            .result(
              .object([
                "arrangement": "needsYouFirst", "quietThreads": "shown", "showArchived": false,
                "density": "normal",
              ]))
          ])
      }
      let screen = try threadComposer(model)
      defer { screen.close() }
      try await screen.until("the row") { screen.has("composer-choices") }
      #expect(screen.has("picker-provider"))
      #expect(!screen.has("picker-runtime"))
      await model.disconnect()
    }

    /// A model whose open thread, a Codex one unless `change` says otherwise, has a question put aside.
    private func modelWithAHiddenQuestion(
      _ change: (inout ConversationThread) -> Void = { _ in }
    ) async throws -> WorkspaceModel {
      var thread = PhoneFixture.thread("t1", owner: nil)
      thread.connectionId = "codex-1"
      change(&thread)
      let question = RuntimeRequest(
        id: "q1", nativeRequestId: "ask", threadId: "t1", turnId: "turn", adapterGeneration: 1,
        kind: .userQuestion,
        payload: [
          "kind": "user_question", "method": "request_user_input_async", "answerable": true,
          "request": AsyncQuestions.requestPayload(
            itemId: "ask", questions: [["title": "Which one?", "options": ["A", "B"]]]),
        ], createdAt: PhoneFixture.at(0), updatedAt: PhoneFixture.at(0))
      let transport = ScriptedTransport()
      let model = try await Phone.macModel(transport, threads: [thread])
      let turn = Turn(id: "turn", threadId: "t1", operationId: "op", nativeTurnId: "n1", status: .running)
      transport.setRead(ThreadRead.Result(thread: thread, turns: [turn], items: [], requests: [question]))
      await model.openThread(id: "t1")
      model.hideQuestionCard(threadId: "t1")
      #expect(model.isQuestionCardHidden(threadId: "t1"))
      return model
    }

    @Test func aHiddenQuestionKeepsItsPlace() async throws {
      let model = try await modelWithAHiddenQuestion()
      let detail = try #require(model.detail)
      // The widest column and the narrowest (the margins are the composer's own).
      for width in [LLA.Metrics.column, InspectorState.detailFloor] {
        let screen = HostedScreen(
          ComposerView(model: model, detail: detail), size: CGSize(width: width, height: 240))
        defer { screen.close() }
        try await screen.until("the row") {
          screen.has("composer-choices") && screen.has("async-question-chip")
        }
        let chip = try #require(screen.frame("async-question-chip"))
        let provider = try #require(screen.frame("picker-provider"))
        let permission = try #require(screen.frame("picker-permission"))
        #expect(chip.maxX < provider.minX, "\(width): chip \(chip), provider \(provider)")
        #expect(abs(chip.midY - provider.midY) < 1, "\(width): chip \(chip), provider \(provider)")
        #expect(permission.maxX <= width - LLA.Metrics.margin)
      }
      await model.disconnect()
    }

    /// The longest words beside a hidden question's button: a long folder, which a thread's row never draws,
    /// and "Bypass permissions". At the narrowest nothing is pushed out, and the button and the permission are
    /// whole. The model gives way, as the row's order says: "Default model" is 43 pt of its 102.5 there.
    @Test func aHiddenQuestionKeepsItsPlaceBesideTheLongestChoices() async throws {
      let model = try await modelWithAHiddenQuestion { thread in
        thread.connectionId = "claude-1"
        thread.context = "/work/" + String(repeating: "a-very-long-folder-name-", count: 5)
        thread.permission = "bypassPermissions"
      }
      let detail = try #require(model.detail)
      let ids = ["async-question-chip", "picker-provider", "picker-model", "picker-permission"]
      var widths: [CGFloat: [CGFloat]] = [:]
      for width in [LLA.Metrics.column, InspectorState.detailFloor] {
        let screen = HostedScreen(
          ComposerView(model: model, detail: detail), size: CGSize(width: width, height: 240))
        defer { screen.close() }
        try await screen.until("the row") { ids.allSatisfy { screen.has($0) } }
        #expect(!screen.has("picker-place"))
        #expect(screen.value("picker-permission") == "Bypass permissions")
        let frames = try ids.map { try #require(screen.frame($0)) }
        for (left, right) in zip(frames, frames.dropFirst()) {
          #expect(left.maxX <= right.minX + 0.5, "\(width): \(frames)")
          #expect(abs(left.midY - right.midY) < 1, "\(width): \(frames)")
        }
        #expect(frames[0].minX >= LLA.Metrics.margin - 0.5)
        #expect(frames[3].maxX <= width - LLA.Metrics.margin + 0.5)
        widths[width] = frames.map(\.width)
      }
      let wide = try #require(widths[LLA.Metrics.column])
      let narrow = try #require(widths[InspectorState.detailFloor])
      #expect(abs(wide[0] - narrow[0]) < 0.5, "The button is whole: \(wide), \(narrow)")
      #expect(abs(wide[3] - narrow[3]) < 0.5, "The permission is whole: \(wide), \(narrow)")
      await model.disconnect()
    }

    /// Opening a thread leaves the cursor where it was; what a choice in the row asks for puts it in the
    /// field.
    @Test func theFieldTakesTheCursorAChoiceAsksFor() async throws {
      let (model, _) = try await listModel()
      let screen = try threadComposer(model)
      defer { screen.close() }
      try await screen.until("the row") { screen.has("composer-choices") }
      #expect(!(screen.firstResponder is ComposerNSTextView))
      model.composerFocusRequest += 1
      try await screen.until("the cursor in the field") { screen.firstResponder is ComposerNSTextView }
      await model.disconnect()
    }

    // MARK: on the new-thread screen

    @Test func aNewThreadDrawsTheRow() async throws {
      let (model, _) = try await macModel()
      let screen = newThread(model)
      defer { screen.close() }
      try await screen.until("the row") { screen.has("composer-choices") }
      #expect(screen.element("picker-place")?.role == .button)
      for menu in ["picker-provider", "picker-model", "picker-permission"] {
        #expect(screen.element(menu)?.role == .menuButton, "\(menu)")
      }
      #expect(!screen.has("picker-runtime"))
      #expect(screen.has("send"))
      #expect(screen.has("composer"))
      await model.disconnect()
    }

    @Test func theFolderOpensTheStartInList() async throws {
      let (model, _) = try await macModel()
      let screen = newThread(model)
      defer { screen.close() }
      try await screen.until("the row") { screen.has("picker-place") }
      #expect(!screen.has("place-palette"))
      let folder = try #require(screen.frame("picker-place"))
      screen.click(at: CGPoint(x: folder.midX, y: Self.size.height - folder.midY))
      try await screen.until("the list") { screen.has("place-palette") }
      #expect(screen.has("no-folder"))
      #expect(screen.has("choose-folder"))
      await model.disconnect()
    }

    @Test func theRowChangesWhenACommandChangesTheChoice() async throws {
      let (model, transport) = try await macModel()
      let draft = model.newThreadDraft
      draft.selectFolder("/work/atlas", in: "p1")
      draft.selectRuntime(connectionId: "codex-1", model: nil)
      let screen = newThread(model)
      defer { screen.close() }
      try await screen.until("the row") { screen.value("picker-provider") == "Codex" }
      let outcome = await model.run(
        .draftRuntime, target: .draft, argument: "claude-1" + WorkspaceModel.choiceSeparator + "opus")
      #expect(outcome == .completed("Claude Code \u{00B7} Opus"))
      try await screen.until("the new runtime") {
        screen.value("picker-provider") == "Claude Code" && screen.value("picker-model") == "Opus"
      }
      #expect(transport.recorded(.threadStart).isEmpty)
      #expect(transport.recorded(.turnSend).isEmpty)
      await model.disconnect()
    }

    // MARK: the status

    @Test func startingTakesTheRowsPlaceAndTheRowReturns() async throws {
      let (model, transport) = try await macModel()
      let draft = model.newThreadDraft
      draft.selectFolder("/work/atlas", in: "p1")
      draft.text = "Find the flaky test"
      let screen = newThread(model)
      defer { screen.close() }
      try await screen.until("the row") { screen.has("composer-choices") }
      let field = try #require(screen.frame("composer"))

      transport.script(.threadStart, [.hold])
      let task = Task { await draft.send() }
      try await waitUntil("starting") { transport.heldCount(.threadStart) == 1 }
      #expect(draft.submitting)
      try await screen.until("Starting…") { screen.has("new-thread-status") }
      #expect(!screen.has("composer-choices"))
      #expect(screen.label("new-thread-status")?.contains(RelayCopy.starting) == true)
      // As tall as the row, so the field, centred over it, does not move.
      let starting = try #require(screen.frame("composer"))
      #expect(abs(starting.midY - field.midY) < 0.5, "before \(field), starting \(starting)")

      // Accepted: no status, and the row is back where it was.
      let pending = try #require(model.pendingSends.values.first { $0.state == .sending })
      var thread = PhoneFixture.thread(pending.threadId, owner: nil)
      thread.environmentId = "p1"
      thread.context = "/work/atlas"
      transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
      transport.release(.threadStart, with: Phone.started(thread, pending.id))
      await task.value
      #expect(draft.status == nil)
      try await screen.until("the row again") { screen.has("composer-choices") }
      #expect(!screen.has("new-thread-status"))
      await model.disconnect()
    }

    @Test func aFailedStartSitsUnderTheRow() async throws {
      let (model, transport) = try await macModel()
      let draft = model.newThreadDraft
      draft.selectFolder("/work/atlas", in: "p1")
      draft.text = "Find the flaky test"
      let screen = newThread(model)
      defer { screen.close() }
      try await screen.until("the row") { screen.has("composer-choices") }
      transport.script(
        .threadStart, [.failure(WorkspaceError(.protocolInvalid, "That folder is not in this environment."))])
      await draft.send()
      #expect(draft.statusIsFailure)
      let status = try #require(draft.status)
      try await screen.until("the failure") {
        screen.label("new-thread-status")?.contains(status) == true && screen.has("composer-choices")
      }
      #expect(
        screen.label("new-thread-status")?.contains(status) == true,
        "\(screen.label("new-thread-status") ?? "")")
      #expect(!screen.has("new-thread-reason"))
      let row = try #require(screen.frame("composer-choices"))
      let under = try #require(screen.frame("new-thread-status"))
      #expect(under.maxY <= row.minY + 0.5, "row \(row), failure \(under)")
      await model.disconnect()
    }

    @Test func theRowFollowsAChangedChoiceWhileTheFailureShows() async throws {
      let (model, transport) = try await macModel()
      let draft = model.newThreadDraft
      draft.selectFolder("/work/atlas", in: "p1")
      draft.selectRuntime(connectionId: "codex-1", model: nil)
      draft.text = "Find the flaky test"
      let screen = newThread(model)
      defer { screen.close() }
      try await screen.until("the row") { screen.value("picker-provider") == "Codex" }
      transport.script(
        .threadStart, [.failure(WorkspaceError(.protocolInvalid, "That folder is not in this environment."))])
      await draft.send()
      let status = try #require(draft.status)
      try await screen.until("the failure") {
        screen.label("new-thread-status")?.contains(status) == true && screen.has("composer-choices")
      }

      let outcome = await model.run(
        .draftRuntime, target: .draft, argument: "claude-1" + WorkspaceModel.choiceSeparator + "opus")
      #expect(outcome == .completed("Claude Code \u{00B7} Opus"))
      try await screen.until("the new runtime") {
        screen.value("picker-provider") == "Claude Code" && screen.value("picker-model") == "Opus"
      }
      #expect(draft.statusIsFailure)
      #expect(screen.has("new-thread-status"))
      await model.disconnect()
    }

    @Test func aBlockedReasonSitsUnderTheRow() async throws {
      // An environment with no folder yet: a ready connection is there, but nothing to start in.
      let empty = WorkEnvironment(
        id: "p4", name: "Empty", createdAt: PhoneFixture.at(-700), updatedAt: PhoneFixture.at(-700),
        folders: [], ownerDeviceId: nil)
      let (model, _) = try await macModel(environments: Phone.macEnvironments + [empty])
      let draft = model.newThreadDraft
      draft.selectEnvironment("p4")
      let reason = try #require(draft.blockedReason)
      #expect(reason == "This environment has no folder yet.")
      let screen = newThread(model)
      defer { screen.close() }
      try await screen.until("the row and the reason") {
        screen.has("composer-choices") && screen.has("new-thread-reason")
      }
      #expect(!screen.has("new-thread-status"))
      let row = try #require(screen.frame("composer-choices"))
      let under = try #require(screen.frame("new-thread-reason"))
      // Screen coordinates: y grows upward, so the line under has the smaller y.
      #expect(under.maxY <= row.minY + 0.5, "row \(row), reason \(under)")
      #expect(screen.label("new-thread-reason") == reason || screen.value("new-thread-reason") == reason)
      await model.disconnect()
    }
  }
#endif
