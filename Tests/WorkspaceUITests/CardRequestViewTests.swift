#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// What the card asks, pressed and typed as the owner does.
  extension ThreadCardViewTests {
    private static let waits = CardFixture.turn("t1", .waitingForUser)

    private static func resolved(_ request: RuntimeRequest) throws -> ScriptedTransport.Reply {
      var request = request
      request.state = .resolved
      return .result(try JSONValue(encoding: RequestRespond.Result(request: request)))
    }

    /// Presses the first element with this identifier, or the one with this label too, once it can be pressed.
    private func press(_ screen: HostedScreen, _ id: String, _ label: String? = nil) async throws {
      func found() -> HostedScreen.Element? {
        screen.elements.first {
          $0.identifier == id && (label == nil || $0.label?.hasPrefix(label!) == true) && $0.enabled
        }
      }
      try await screen.until("\(id) \(label ?? "")") { found() != nil }
      let at = try #require(found()?.frame)
      screen.click(at: CGPoint(x: at.midX, y: screen.window.host.bounds.height - at.midY))
    }

    private func answers(_ transport: ScriptedTransport) -> [JSONValue?] {
      transport.recorded(.requestRespond).map { $0.params["answers"] }
    }

    @Test func anApprovalIsAnsweredInItsStep() async throws {
      let transport = ScriptedTransport()
      let command = "swift test --filter SyncTests"
      let request = F.request(
        kind: .commandApproval, ["itemId": "n-c3", "command": .string(command), "allowScope": "session"])
      let model = try await model([Self.waits], F.working, requests: [request], transport: transport)
      transport.script(.requestRespond, [try Self.resolved(request)])
      let opened = ContinuousClock.now
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the request") { screen.has("card-request") }
      #expect(screen.element("card-command")?.label == command)
      // It is said once: the row in progress has become it.
      #expect(!screen.has("card-doing"))
      #expect(!screen.has("runtime-requests"))
      let steps = frames(screen, "card-step")
      let ask = try #require(frame(screen, "card-request"))
      #expect(ask.minY >= steps[2].maxY - 1 && ask.maxY <= steps[3].minY + 1)
      // Its buttons wait for a second after it came.
      if ContinuousClock.now - opened < .milliseconds(800) {
        #expect(screen.element("allow-once")?.enabled == false)
      }
      try await press(screen, "allow-once")
      try await screen.until("the card at work") { screen.has("card-doing") && !screen.has("card-request") }
      let sent = transport.recorded(.requestRespond)
      #expect(sent.count == 1 && sent.first?.params["decision"] == "allow_once")
      await model.disconnect()
    }

    @Test func aRefusalIsSaidUnderTheButtons() async throws {
      let transport = ScriptedTransport()
      let request = F.request(kind: .commandApproval, ["command": "ls"])
      let model = try await model([Self.waits], F.working, requests: [request], transport: transport)
      transport.script(.requestRespond, [.failure(WorkspaceError(.internalError, "It did not arrive."))])
      let screen = try await screen(model)
      defer { screen.close() }
      try await press(screen, "deny")
      try await screen.until("the refusal") { screen.has("answer-state") }
      #expect(screen.label("answer-state")?.contains("It did not arrive.") == true)
      let buttons = try #require(frame(screen, "deny"))
      #expect(try #require(frame(screen, "answer-state")).minY >= buttons.maxY)
      await model.disconnect()
    }

    /// Two questions, one a line of choices: one press each, Back, then both are sent together.
    @Test func questionsAreAnsweredOneAtATime() async throws {
      let transport = ScriptedTransport()
      let request = F.question(more: [
        ["id": "q1", "question": "Which one?", "options": [["label": "A"], ["label": "B"]]]
      ])
      let model = try await model([Self.waits], F.working, requests: [request], transport: transport)
      transport.script(.requestRespond, [try Self.resolved(request)])
      let screen = try await screen(model)
      defer { screen.close() }
      try await press(screen, "card-choice", "Remove it")
      try await press(screen, "card-back")
      try await press(screen, "card-choice", "Keep it for one release")
      #expect(transport.recorded(.requestRespond).isEmpty)
      try await press(screen, "card-choice", "B")
      try await screen.until("the answer sent") { !transport.recorded(.requestRespond).isEmpty }
      #expect(answers(transport) == [["q0": ["Keep it for one release"], "q1": ["B"]]])
      await model.disconnect()
    }

    @Test func severalPicksAreTickedThenSentWithWhatIsTyped() async throws {
      let transport = ScriptedTransport()
      let request = F.question(multi: true)
      let model = try await model([Self.waits], F.working, requests: [request], transport: transport)
      transport.script(.requestRespond, [try Self.resolved(request)])
      let screen = try await screen(model)
      defer { screen.close() }
      try await press(screen, "card-choice", "Keep it for one release")
      try await screen.until("the tick") {
        model.questionProgress["r1"]?.ticked == ["q0": [1]]
          && screen.element("card-send-answers")?.enabled == true
      }
      model.composerText = "and tell me"
      try await press(screen, "send")
      try await screen.until("the answer sent") { !transport.recorded(.requestRespond).isEmpty }
      #expect(answers(transport) == [["q0": ["Keep it for one release", "and tell me"]]])
      try await screen.until("the field empty") { model.composerText.isEmpty }
      #expect(transport.recorded(.turnSend).isEmpty)
      await model.disconnect()
    }

    /// The card's own button sends what the field holds for the question too, and leaves a message there.
    @Test func sendAnswersTakesWhatIsTypedForTheQuestion() async throws {
      for typedBefore in [false, true] {
        let transport = ScriptedTransport()
        let request = F.question(multi: true)
        let model = try await model([Self.waits], F.working, requests: [request], transport: transport)
        transport.script(.requestRespond, [try Self.resolved(request)])
        if typedBefore { model.composerText = "and tell me" }
        let screen = try await screen(model)
        defer { screen.close() }
        if typedBefore { try await screen.until("the note") { screen.has("card-draft-note") } }
        try await press(screen, "card-choice", "Keep it for one release")
        try await screen.until("the tick") { model.questionProgress["r1"]?.ticked == ["q0": [1]] }
        if !typedBefore {
          model.composerText = "and tell me"
          try await screen.until("an answer") {
            model.draftRole.answers(FieldAsk.Target(requestId: "r1", questionId: "q0"))
          }
        }
        try await press(screen, "card-send-answers")
        try await screen.until("the answer sent") { !transport.recorded(.requestRespond).isEmpty }
        let typed: [JSONValue] = typedBefore ? [] : ["and tell me"]
        #expect(answers(transport) == [["q0": .array(["Keep it for one release"] + typed)]])
        try await screen.until("the request gone") { !screen.has("card-request") }
        #expect(model.composerText == (typedBefore ? "and tell me" : ""))
        #expect(transport.recorded(.turnSend).isEmpty)
        await model.disconnect()
      }
    }

    /// An answer begun, then the thread left for a new one: back in it, what is in the field is a message.
    @Test func anAnswerLeftForANewThreadIsAMessageOnReturn() async throws {
      let model = try await model([Self.waits], F.working, requests: [F.question()])
      let target = FieldAsk.Target(requestId: "r1", questionId: "q0")
      let first = try await screen(model)
      try await first.until("the question") { first.has("card-request") }
      model.composerText = "Neither"
      try await first.until("an answer") { model.draftRole.answers(target) }
      #expect(!first.has("card-draft-note"))
      // New thread takes the thread's column away and keeps its details.
      first.close()
      let second = try await screen(model)
      defer { second.close() }
      try await second.until("the note") { second.has("card-draft-note") }
      #expect(!model.draftRole.answers(target) && model.composerText == "Neither")
      await model.disconnect()
    }

    /// What was being written when the question came is a message, and the card says so.
    @Test func aDraftFromBeforeTheQuestionIsAMessage() async throws {
      let transport = ScriptedTransport()
      let request = F.question()
      let model = try await model([Self.waits], F.working, requests: [request], transport: transport)
      model.composerText = "Also look at the outbox"
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the note") { screen.has("card-draft-note") }
      model.composerText = ""
      try await screen.until("no note") { !screen.has("card-draft-note") }
      model.composerText = "Neither"
      try await Task.sleep(for: .milliseconds(100))
      #expect(!screen.has("card-draft-note"))
      transport.script(.requestRespond, [.failure(WorkspaceError(.staleRuntimeRequest, "It has gone."))])
      try await press(screen, "send")
      try await screen.until("the answer sent") { !transport.recorded(.requestRespond).isEmpty }
      try await Task.sleep(for: .milliseconds(200))
      // The request had gone: the words stay.
      #expect(answers(transport) == [["q0": ["Neither"]]] && model.composerText == "Neither")
      await model.disconnect()
    }

    @Test func aQuestionAsideOutlivesItsTurnUntilDismissed() async throws {
      let transport = ScriptedTransport()
      let request = F.aside()
      let model = try await model([F.ended()], F.finished, requests: [request], transport: transport)
      transport.script(.requestRespond, [try Self.resolved(request)])
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("both") { screen.has("turn-line") && screen.has("card-request") }
      #expect(frames(screen, "card-step").count == 1)
      #expect(!screen.has("async-question-card"))
      try await press(screen, "card-dismiss")
      try await screen.until("the card gone") { !screen.has("thread-card") }
      #expect(transport.recorded(.requestRespond).first?.params["decline"] == true)
      await model.disconnect()
    }

    /// A long command in the least window: all of it can be reached, with its buttons after its last line, and
    /// the transcript keeps its least.
    @Test func aLongAskScrollsAndLeavesTheTranscriptItsRoom() async throws {
      let command = (1...60).map { "echo line \($0)" }.joined(separator: "\n")
      let model = try await model(
        [Self.waits], F.working, requests: [F.request(kind: .commandApproval, ["command": .string(command)])])
      let screen = try await screen(
        model, width: WindowColumns.middleFloor, height: WindowColumns.minimumWindow.height)
      defer { screen.close() }
      try await screen.until("the request") {
        screen.has("card-request") && (frame(screen, "thread-card")?.height ?? 0) > 200
      }
      try await Task.sleep(for: .milliseconds(300))
      screen.window.host.layoutSubtreeIfNeeded()
      let card = try #require(frame(screen, "thread-card"))
      let transcript = try #require(frame(screen, "transcript"))
      #expect(abs(transcript.height - RequestsHeight.transcriptLeast) <= LLA.Space.s + 1, "\(transcript)")
      let text = try #require(frame(screen, "card-command"))
      #expect(text.height > card.height)
      #expect(try #require(frame(screen, "allow-once")).minY >= text.maxY)
      // Its step is at the card's top.
      let step = try #require(frames(screen, "card-step").dropFirst(2).first)
      #expect(step.minY >= card.minY - 1 && step.minY < card.minY + CardMetrics.row, "\(step) \(card)")
      await model.disconnect()
    }

    @Test func aFileOpensToItsDifference() async throws {
      let model = try await model(
        [Self.waits], Self.files, requests: [F.request(kind: .fileChangeApproval, ["itemId": "n-f1"])])
      let screen = try await screen(model)
      defer { screen.close() }
      try await press(screen, "card-file", "0020_index.sql")
      try await screen.until("its content") { screen.elements.contains { $0.label == "Copy diff" } }
      await model.disconnect()
    }

    private static var files: [DisplayItem] {
      Array(CardFixture.working.dropLast()) + [
        CardFixture.item(
          "f1", type: "fileChange",
          payload: [
            "status": "inProgress",
            "changes": [
              [
                "path": "Sources/Sync/Changes.swift", "kind": ["type": "update"],
                "diff": "@@ -1,2 +1,2 @@\n let all = try rows()\n-return all\n+return all.since(cursor)\n",
              ],
              [
                "path": "0020_index.sql", "kind": ["type": "add"],
                "diff": "create index changes_seq\n  on changes (seq);\n",
              ],
            ],
          ], step: 2)
      ]
    }

    // MARK: To look at

    @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] != nil))
    func capturesOfRequests() async throws {
      let directory = try #require(ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"])
      let plan = """
        ## Speed up the sync

        1. Read only the changes after the cursor.
        2. Add an index on `seq`.
        3. Run the sync tests and compare the timings.

        Nothing else changes. The outbox keeps its order.
        """
      let command =
        "git push origin blove/sync-cursor && gh pr create --title \"Read only new changes\" --body-file /tmp/body.md"
      let agent =
        Array(F.working) + [
          F.agent("a1", step: 2), F.runs("c9", "psql", status: "inProgress", parent: "a1"),
        ]
      let approval = F.request(
        kind: .commandApproval,
        [
          "itemId": "n-c3", "command": "swift test --filter SyncTests", "allowScope": "session",
        ])
      let states: [(String, [Turn], [DisplayItem], [RuntimeRequest], String)] = [
        ("approve", [Self.waits], F.working, [approval], ""),
        (
          "approve-two", [Self.waits], F.working,
          [
            F.request(
              kind: .toolPermission,
              [
                "toolName": "Bash", "command": .string(command), "reason": "Open a pull request",
                "allowScope": "session", "allowRule": "Bash(git push:*)",
              ]), F.request("r2", kind: .commandApproval, ["command": "ls"], at: 4),
          ], ""
        ),
        (
          "approve-files", [Self.waits], Self.files,
          [F.request(kind: .fileChangeApproval, ["itemId": "n-f1"])], ""
        ),
        (
          "approve-plan", [Self.waits], [F.user(), F.runs("c1")],
          [F.request(kind: .toolPermission, ["toolName": "ExitPlanMode", "input": ["plan": .string(plan)]])],
          ""
        ),
        (
          "approve-agent", [Self.waits], agent,
          [F.request(kind: .commandApproval, ["itemId": "n-c9", "command": "psql -c 'explain select 1'"])], ""
        ),
        (
          "approve-page", [Self.waits], [F.user(), F.runs("c1")],
          [
            F.request(
              kind: .toolPermission,
              [
                "toolName": "WebFetch",
                "input": ["url": "https://www.postgresql.org/docs/current/indexes.html"],
              ])
          ], ""
        ),
        ("ask", [Self.waits], F.working, [F.question()], ""),
        ("ask-draft", [Self.waits], F.working, [F.question()], "Also look at the outbox"),
        ("ask-multi", [Self.waits], F.working, [F.question(multi: true)], ""),
        (
          "ask-short", [Self.waits], F.working,
          [
            F.request(
              kind: .userQuestion,
              [
                "questions": [
                  [
                    "id": "q0", "question": "Which database?",
                    "options": [["label": "Local"], ["label": "Beta"]],
                  ]
                ]
              ])
          ], ""
        ),
        ("aside", [F.turn()], F.working, [F.aside()], ""),
        ("aside-alone", [F.ended()], F.finished, [F.aside()], ""),
        ("aside-approve", [Self.waits], F.working, [F.aside(), approval], ""),
      ]
      for (name, turns, items, requests, draft) in states {
        let model = try await model(turns, items, requests: requests)
        model.composerText = draft
        for width in Self.columns {
          let screen = try await screen(model, width: width, height: 640)
          defer { screen.close() }
          // Its buttons are live by then.
          try await Task.sleep(for: .milliseconds(1_150))
          screen.window.host.layoutSubtreeIfNeeded()
          try await screen.capture(to: "\(directory)/card-\(name)-\(Int(width))")
        }
        await model.disconnect()
      }
    }
  }
#endif
