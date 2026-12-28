#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The Mac thread's field as it is drawn: the two pickers on one row beside the one button at every width,
  /// a shape that no draft and no work changes, and the button's turns between Send and Stop.
  @Suite(.serialized) @MainActor struct FieldPickersTests {
    private static let ids = ["composer", "picker-model", "picker-permission"]
    private static let columns = [WindowColumns.middleFloor, LLA.Metrics.column]

    private func thread(
      _ connection: String, model: String? = nil, permission: String? = nil
    )
      -> ConversationThread
    {
      var thread = PhoneFixture.thread("t1", owner: nil)
      thread.connectionId = connection
      thread.model = model
      thread.permission = permission
      return thread
    }

    private func turn(_ status: TurnStatus = .running, native: String? = "n1") -> Turn {
      Turn(id: "turn", threadId: "t1", operationId: "op", nativeTurnId: native, status: status)
    }

    /// The open thread's model, its detail read as given.
    private func model(
      _ thread: ConversationThread, turns: [Turn] = [], items: [DisplayItem] = []
    ) async throws -> (WorkspaceModel, ScriptedTransport) {
      let transport = ScriptedTransport()
      let model = try await Phone.macModel(transport, threads: [thread])
      transport.setRead(ThreadRead.Result(thread: thread, turns: turns, items: items, requests: []))
      await model.openThread(id: "t1")
      return (model, transport)
    }

    /// The composer as the thread's page draws it, following the model.
    private struct Live: View {
      let model: WorkspaceModel
      var body: some View {
        if let detail = model.detail {
          ComposerView(model: model, detail: detail).frame(maxHeight: .infinity, alignment: .bottom)
        }
      }
    }

    private func screen(_ model: WorkspaceModel, width: CGFloat) async throws -> HostedScreen {
      let screen = HostedScreen(Live(model: model), size: CGSize(width: width, height: 300))
      try await screen.until("the field") {
        screen.has("composer") && (screen.has("send") || screen.has("stop"))
      }
      return screen
    }

    /// Both pickers on the button's row, in order, inside the field.
    private func expectOneRow(_ screen: HostedScreen, button: String, width: CGFloat) throws {
      let frames = try ["picker-model", "picker-permission", button].map { try #require(screen.frame($0)) }
      for (left, right) in zip(frames, frames.dropFirst()) {
        #expect(left.maxX <= right.minX + 0.5, "\(width): \(frames)")
        #expect(abs(left.midY - right.midY) < 1, "\(width): \(frames)")
      }
      let text = try #require(screen.frame("composer"))
      #expect(text.maxX <= frames[0].minX + 0.5, "\(width): \(text), \(frames)")
      #expect(frames[2].maxX <= width - LLA.Metrics.margin + 0.5, "\(width): \(frames)")
    }

    @Test func thePickersShareTheButtonsRowAndTheTextKeepsItsRoom() async throws {
      for (model, permission) in [(nil, nil), ("opus", "acceptEdits"), ("opus", "bypassPermissions")]
        as [(String?, String?)]
      {
        let (model, _) = try await self.model(thread("claude-1", model: model, permission: permission))
        for width in Self.columns {
          let screen = try await screen(model, width: width)
          defer { screen.close() }
          try await screen.until("the pickers") { screen.has("picker-permission") }
          try expectOneRow(screen, button: "send", width: width)
          let text = try #require(screen.frame("composer"))
          // One that never asks keeps its words, at the text's cost.
          let least = permission == "bypassPermissions" ? FieldFit.textFloor : FieldFit.textRoom
          #expect(text.width >= least - 1, "\(width) \(permission ?? "none"): \(text)")
          #expect(screen.element("picker-model")?.role == .menuButton)
          #expect(screen.element("picker-permission")?.role == .menuButton)
        }
        await model.disconnect()
      }
    }

    /// The narrowest column draws "Accept edits" as its shield and still says it; "Bypass permissions", which
    /// never asks, keeps its words there.
    @Test func thePermissionShrinksToItsShieldUnlessItNeverAsks() async throws {
      var widths: [String: [CGFloat]] = [:]
      for permission in ["acceptEdits", "bypassPermissions"] {
        // A long model name, so the narrowest column has too little room for both in words.
        let (model, _) = try await self.model(
          thread("claude-1", model: "a-model-with-a-rather-long-name", permission: permission))
        for width in Self.columns {
          let screen = try await screen(model, width: width)
          defer { screen.close() }
          try await screen.until("the pickers") { screen.has("picker-permission") }
          try expectOneRow(screen, button: "send", width: width)
          widths[permission, default: []].append(try #require(screen.frame("picker-permission")).width)
          #expect(
            screen.value("picker-permission")
              == RuntimeOptions.permissionLabel(permission, kind: .claude))
        }
        await model.disconnect()
      }
      let asks = try #require(widths["acceptEdits"])
      let never = try #require(widths["bypassPermissions"])
      #expect(asks[0] < 50 && asks[1] > 80, "\(asks)")
      #expect(abs(never[0] - never[1]) < 0.5, "\(never)")
    }

    /// The pickers stand still as a draft is typed and as a turn starts, whatever the button says.
    @Test func neitherADraftNorWorkMovesThePickers() async throws {
      for width in Self.columns {
        let (model, transport) = try await self.model(
          thread("claude-1", model: "opus", permission: "acceptEdits"))
        let screen = try await screen(model, width: width)
        defer { screen.close() }
        try await screen.until("the pickers") { screen.has("picker-permission") }
        @MainActor func frames() -> [CGRect?] { ["picker-model", "picker-permission"].map(screen.frame) }
        let still = frames()
        model.composerText = "Hello"
        try await screen.until("Send") { screen.element("send")?.enabled == true }
        #expect(frames() == still)
        model.composerText = ""
        transport.setRead(
          ThreadRead.Result(
            thread: try #require(model.detail?.thread), turns: [turn()], items: [], requests: []))
        await model.openThread(id: "t1")
        try await screen.until("Stop") { screen.has("stop") }
        #expect(frames() == still)
        await model.disconnect()
      }
    }

    /// A choice made while a turn runs is for the next one, and says so to VoiceOver where the row has no room.
    @Test func aChangedChoiceSaysNextTurn() async throws {
      let sent = DisplayItem(
        id: "m", threadId: "t1", turnId: "turn", role: .user, type: "userMessage",
        payload: SentWith(model: "opus", permission: "acceptEdits").recorded(in: ["text": "Go"]), sequence: 0,
        provenance: .live)
      let (model, _) = try await self.model(
        thread("claude-1", model: "sonnet", permission: "acceptEdits"), turns: [turn()], items: [sent])
      for width in Self.columns {
        let screen = try await screen(model, width: width)
        defer { screen.close() }
        try await screen.until("the pickers") { screen.has("picker-permission") }
        #expect(screen.value("picker-model") == "Sonnet, next turn")
        #expect(screen.value("picker-permission") == "Accept edits")
        try expectOneRow(screen, button: "stop", width: width)
      }
      await model.disconnect()
    }

    /// A B4 agent's route decides both, so its field is the text and the button.
    @Test func aB4ThreadHasNoPickers() async throws {
      let (model, _) = try await self.model(thread("b4-p1"))
      let screen = try await screen(model, width: LLA.Metrics.column)
      defer { screen.close() }
      #expect(!screen.has("picker-model") && !screen.has("picker-permission"))
      #expect(screen.label("composer") == "Message")
      await model.disconnect()
    }

    // MARK: The button

    @Test func oneButtonIsStopUntilThereIsTextAndNeverBoth() async throws {
      let (model, _) = try await self.model(thread("claude-1"), turns: [turn()])
      let screen = try await screen(model, width: LLA.Metrics.column)
      defer { screen.close() }
      // Opened at work: it can be stopped at once.
      #expect(screen.element("stop")?.enabled == true)
      #expect(!screen.has("send"))
      model.composerText = "Also this"
      try await screen.until("Send") { screen.element("send")?.enabled == true }
      #expect(!screen.has("stop"))
      await model.disconnect()
    }

    /// The draft emptied under the pointer (sent from another device, or cleared): Stop is there and takes no
    /// press for a second.
    @Test func stopTakesNoPressForASecondAfterSend() async throws {
      let (model, transport) = try await self.model(thread("claude-1"), turns: [turn()])
      let screen = try await screen(model, width: LLA.Metrics.column)
      defer { screen.close() }
      model.composerText = "Also this"
      try await screen.until("Send") { screen.element("send")?.enabled == true }
      let place = try #require(screen.frame("send"))
      model.composerText = ""
      try await screen.until("Stop") { screen.has("stop") }
      #expect(screen.element("stop")?.enabled == false)
      screen.click(at: CGPoint(x: place.midX, y: 300 - place.midY))
      #expect(transport.recorded(.turnInterrupt).isEmpty)
      try await screen.until("the end of the hold") { screen.element("stop")?.enabled == true }
      screen.click(at: CGPoint(x: place.midX, y: 300 - place.midY))
      try await screen.until("the stop") { transport.recorded(.turnInterrupt).count == 1 }
      await model.disconnect()
    }

    @Test func aSendOnItsWayIsAStopThatCannotBePressed() async throws {
      let (model, transport) = try await self.model(thread("claude-1"))
      let screen = try await screen(model, width: LLA.Metrics.column)
      defer { screen.close() }
      model.composerText = "Go"
      try await screen.until("Send") { screen.element("send")?.enabled == true }
      transport.script(.turnSend, [.hold])
      let task = Task { await model.send() }
      try await waitUntil("the send") { transport.heldCount(.turnSend) == 1 }
      try await screen.until("Stop") { screen.has("stop") }
      #expect(screen.element("stop")?.enabled == false)
      #expect(model.sendingThreadId == "t1")
      transport.release(.turnSend, with: .result(try JSONValue(encoding: TurnSend.Result(turn: turn()))))
      await task.value
      #expect(model.sendingThreadId == nil)
      await model.disconnect()
    }

    /// B4 takes no message during its turn: the draft waits, and the button stays Stop.
    @Test func aTurnThatTakesNoMessageKeepsStop() async throws {
      let (model, _) = try await self.model(thread("b4-p1"), turns: [turn()])
      let screen = try await screen(model, width: LLA.Metrics.column)
      defer { screen.close() }
      model.composerText = "Later"
      try await Task.sleep(for: .milliseconds(100))
      try await screen.until("Stop") { screen.has("stop") }
      #expect(!screen.has("send"))
      await model.disconnect()
    }

    /// Return with nothing typed never stops a turn.
    @Test func returnNeverStops() async throws {
      let (model, transport) = try await self.model(thread("claude-1"), turns: [turn()])
      let screen = try await screen(model, width: LLA.Metrics.column)
      defer { screen.close() }
      model.composerFocusRequest += 1
      try await screen.until("the cursor") { screen.firstResponder is ComposerNSTextView }
      let key = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: screen.window.window.windowNumber, context: nil, characters: "\r",
          charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
      screen.window.window.sendEvent(key)
      try await Task.sleep(for: .milliseconds(100))
      #expect(transport.recorded(.turnInterrupt).isEmpty)
      #expect(model.composerText.isEmpty)
      await model.disconnect()
    }
  }
#endif
