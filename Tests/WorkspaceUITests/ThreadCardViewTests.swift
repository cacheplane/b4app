#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The Mac's thread with its card and lines as they are drawn.
  @Suite(.serialized) @MainActor struct ThreadCardViewTests {
    typealias F = CardFixture
    static let columns = [WindowColumns.middleFloor, LLA.Metrics.column]

    init() { SystemMotion.on() }

    struct Live: View {
      let model: WorkspaceModel
      var body: some View {
        if let thread = model.detail?.thread { ThreadDetailView(model: model, thread: thread) }
      }
    }

    func model(
      _ turns: [Turn], _ items: [DisplayItem], requests: [RuntimeRequest] = [],
      permission: String? = "acceptEdits", transport: ScriptedTransport = ScriptedTransport(),
      auth: AuthStatus = .authenticated, change: (inout ConversationThread) -> Void = { _ in }
    ) async throws -> WorkspaceModel {
      var thread = PhoneFixture.thread("t1", owner: nil)
      thread.connectionId = "claude-1"
      thread.model = "opus"
      thread.permission = permission
      change(&thread)
      let connections = Phone.macConnections.map { connection in
        var connection = connection
        connection.authStatus = auth
        return connection
      }
      let model = try await Phone.macModel(transport, threads: [thread], connections: connections)
      transport.setRead(
        ThreadRead.Result(thread: thread, turns: turns, items: F.numbered(items), requests: requests))
      await model.openThread(id: "t1")
      return model
    }

    func screen(
      _ model: WorkspaceModel, width: CGFloat = LLA.Metrics.column, height: CGFloat = 700
    ) async throws -> HostedScreen {
      let screen = HostedScreen(Live(model: model), size: CGSize(width: width, height: height))
      try await screen.until("the thread") { screen.has("composer") && screen.has("transcript") }
      return screen
    }

    /// From the view's top-left corner: the tree counts from the bottom.
    func frames(_ screen: HostedScreen, _ id: String) -> [CGRect] {
      let height = screen.window.host.bounds.height
      return screen.elements.filter { $0.identifier == id }.compactMap(\.frame).map {
        CGRect(x: $0.minX, y: height - $0.maxY, width: $0.width, height: $0.height)
      }
    }

    func frame(_ screen: HostedScreen, _ id: String) -> CGRect? { frames(screen, id).first }

    @Test func theCardIsOverTheFieldWithARowAStep() async throws {
      let model = try await model([F.turn()], F.working)
      for width in Self.columns {
        let screen = try await screen(model, width: width)
        defer { screen.close() }
        try await screen.until("the card") { frames(screen, "card-step").count == 4 }
        let card = try #require(frame(screen, "turn-card"))
        let field = try #require(frame(screen, "composer"))
        #expect(card.maxY < field.minY)
        #expect(card.minX >= LLA.Metrics.margin - 0.5 && card.maxX <= width - LLA.Metrics.margin + 0.5)
        let rows = frames(screen, "card-step")
        #expect(rows.allSatisfy { abs($0.height - CardMetrics.row) < 1 }, "\(rows)")
        // Every row is whole in the card.
        #expect(rows.allSatisfy { card.insetBy(dx: -1, dy: -1).contains($0) }, "\(card) \(rows)")
        #expect(screen.label("card-doing")?.contains("swift test --filter SyncTests") == true)
        #expect(!screen.has("activity-line") && !screen.has("task-list"))
      }
      await model.disconnect()
    }

    @Test func aStepOpensInTheCard() async throws {
      let model = try await model([F.turn()], F.working)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the card") { frames(screen, "card-step").count == 4 }
      #expect(!screen.has("step-row"))
      let first = try #require(frames(screen, "card-step").first)
      screen.click(at: CGPoint(x: first.midX, y: first.midY))
      try await screen.until("what ran in it") { frames(screen, "step-row").count == 2 }
      await model.disconnect()
    }

    @Test func anEndedTurnIsItsReplyAndItsLine() async throws {
      let model = try await model([F.ended()], F.finished)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the line") { screen.has("turn-line") }
      #expect(!screen.has("turn-card"))
      #expect(screen.label("turn-line") == "Finished. 4 steps, 2 messages, 2 minutes 10 seconds.")
      #expect(screen.value("turn-line") == "Collapsed")
      let line = try #require(frame(screen, "turn-line"))
      screen.click(at: CGPoint(x: line.minX + 40, y: line.midY))
      try await screen.until("its steps") { frames(screen, "plan-step").count == 4 }
      #expect(screen.value("turn-line") == "Expanded")
      let steps = frames(screen, "plan-step")
      #expect(steps.allSatisfy { $0.minY > line.minY })
      screen.click(at: CGPoint(x: steps[0].midX, y: steps[0].midY))
      try await screen.until("the first step's work") { frames(screen, "step-row").count == 2 }
      await model.disconnect()
    }

    static let longStep =
      "Compare the timings with last month's and write down which of the two indexes to keep"

    /// Steps of 0:38, 0:12, 1:05 and 0:15, the third with `name`; or, `returned`, back to the first at the end.
    private static func timed(_ name: String = F.steps[2], returned: Bool = false) -> [DisplayItem] {
      let steps = [F.steps[0], F.steps[1], name, F.steps[3]]
      let work = [(0, 2), (1, 38), (2, 50), (returned ? 0 : 3, 115)].map { step, at in
        var item = F.runs("c\(at)", at: at)
        item.payload = F.payload(
          item.payload, with: [PlanStep.payloadKey: PlanStep(index: step, text: steps[step]).json])
        return item
      }
      return [F.user(), F.plan(done: 4, steps)] + work + [F.says("reply", "Sync is fast again.")]
    }

    /// The times take no height, and a long step gives way to them.
    @Test func stepTimesKeepTheRowsHeight() async throws {
      let model = try await model([F.ended()], Self.timed(Self.longStep))
      for width in Self.columns + [380] {
        let screen = try await screen(model, width: width)
        defer { screen.close() }
        try await screen.until("the line") { frame(screen, "turn-line") != nil }
        let line = try #require(frame(screen, "turn-line"))
        screen.click(at: CGPoint(x: line.minX + 40, y: line.midY))
        try await screen.until("its steps") { frames(screen, "plan-step").count == 4 }
        let rows = frames(screen, "plan-step")
        #expect(rows.allSatisfy { abs($0.height - CardMetrics.row) < 1 }, "\(width): \(rows)")
        #expect(rows.allSatisfy { $0.maxX <= width }, "\(width): \(rows)")
        #expect(screen.elements.contains { $0.label?.hasSuffix("1 minute 5 seconds, longest step") == true })
      }
      await model.disconnect()
    }

    /// The columns, from the row's left, in which two drawings of a step differ: where its track is.
    private static func track(
      _ time: StepTimes, width: CGFloat, size: DynamicTypeSize = .large
    ) -> ClosedRange<Int>? {
      func columns(_ stretch: StepTimes.Stretch) -> [SidebarPixels.RGB] {
        var time = time
        time.stretches = [stretch]
        let row = CardStepRow(
          text: longStep, mark: Color.clear, weight: .muted, time: time, canOpen: true, open: false,
          toggle: {})
        // One line of pixels through the track.
        return SidebarPixels.colours(
          of: row.environment(\.dynamicTypeSize, size).frame(width: width, height: CardMetrics.row),
          in: CGRect(x: 0, y: CardMetrics.row / 2 - 1, width: width, height: 0.25), scheme: .dark)
      }
      let pair = zip(columns(.init(from: 0, to: 1)), columns(.init(from: 0.5, to: 0.5)))
      let differ = pair.enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
      // At 4 pixels per point a full bar changes hundreds of pixels. A lone edge pixel
      // can differ between renders of the same text.
      guard let first = differ.first, let last = differ.last, first != last else { return nil }
      return first...last
    }

    /// The bars are for a row whose words keep half of it beside them.
    @Test func theBarsLeaveTheWordsHalfTheRow() throws {
      let time = StepTimes(seconds: 38, stretches: [])
      for width in [CGFloat(380), 440, 479] { #expect(Self.track(time, width: width) == nil, "\(width)") }
      for width in [CGFloat(480), 672] {
        let track = try #require(Self.track(time, width: width), "\(width)")
        // Four pixels a point; the mark and its gap before the words, and the arrow after them.
        let words = CGFloat(track.lowerBound) / 4 - (LLA.Metrics.mark + CardMetrics.markGap) - 35
        #expect(words >= width / 2, "\(width): \(words)")
      }
    }

    /// A turn with a step of an hour or more: the bars still stand under one another.
    @Test(arguments: [(3990, DynamicTypeSize.large), (3990, .accessibility2), (39_990, .large)])
    func theBarsLineUpWhateverTheClocksSay(long: Int, size: DynamicTypeSize) throws {
      let steps = Array(F.steps.prefix(2))
      let work = [(0, 0), (1, long)].map { step, at in F.runs("c\(at)", step: step, at: at) }
      let plan = try #require(
        TurnPlan.of(group: "t1", items: F.numbered([F.plan(done: 2, steps)] + work), earlier: nil))
      let times = StepTimes.of(plan, turn: F.ended(took: long + 10)).values.sorted { $0.seconds < $1.seconds }
      try #require(times.map(\.seconds) == [10, long])
      let tracks = times.map { Self.track($0, width: 900, size: size) }
      #expect(tracks[0] != nil && tracks[0]?.lowerBound == tracks[1]?.lowerBound, "\(tracks)")
    }

    @Test func aBarIsAlwaysSeenAndStaysOnItsTrack() {
      #expect(StepTrack.bar(.init(from: 0, to: 0.5)) == (0, 60))
      #expect(StepTrack.bar(.init(from: 0.5, to: 0.5)) == (60, 3))
      #expect(StepTrack.bar(.init(from: 1, to: 1)) == (117, 3))
    }

    /// A turn that did nothing has a line with nothing to press, for VoiceOver too, and the next one has its own.
    @Test func aLineWithNothingInItIsNoButton() async throws {
      let items = [
        F.user("u0", turn: "t0"), F.says("r0", turn: "t0", "Partial reply so far"), F.user(), F.runs("c1"),
        F.says("reply"),
      ]
      let model = try await model([F.ended(.cancelled, "t0"), F.ended()], items)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("both lines") { frames(screen, "turn-line").count == 2 }
      let lines = screen.elements.filter { $0.identifier == "turn-line" }
      #expect(
        lines[0].label?.hasPrefix("Stopped.") == true && lines[0].role != .button, "\(lines.map(\.role))")
      #expect(lines[1].label?.hasPrefix("Finished.") == true && lines[1].role == .button)
      await model.disconnect()
    }

    /// A conversation of a runtime that is gone: its turn never ended, and what it asked can no longer be answered.
    @Test func aHistoricalConversationSaysSoAndOffersNothing() async throws {
      var turn = F.turn()
      turn.status = .reconciling
      turn.submission = .unknown
      let items = [
        F.says("text", "Historical cached text remains readable."), F.runs("tool", "cached lookup"),
        F.item(
          "task", turn: "t1", role: .tool, type: "taskList",
          payload: [
            "type": "taskList", "status": "completed",
            "steps": [["text": "Historical task remains unresolved", "status": "inProgress"]],
          ]),
      ]
      let requests = [
        F.request(kind: .commandApproval, ["command": "cached approval", "cwd": "/old"]),
        F.request(
          "r2", kind: .userQuestion,
          [
            "questions": [
              [
                "id": "old-choice", "header": "Historical choice", "question": "Keep the old choice?",
                "options": [], "isOther": true, "isSecret": false,
              ]
            ]
          ]),
      ]
      let model = try await model([turn], items, requests: requests) { $0.connectionId = "b4-remote" }
      model.composerText = "  Keep this historical draft exactly.  "
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("turn-card") && screen.has("card-step") }
      let step = try #require(frames(screen, "card-step").first)
      screen.click(at: CGPoint(x: step.midX, y: step.midY))
      try await screen.until("its work") {
        screen.elements.contains {
          $0.identifier == "step-row" && $0.label?.contains("cached lookup") == true
        }
      }
      let rows = screen.elements.filter { $0.identifier == "card-step" }.map(\.label)
      #expect(rows.count == 2 && rows.last == "This historical conversation is read-only", "\(rows)")
      for id in ["allow-once", "allow-wider", "deny", "card-choice", "check-again", "abandon", "send"] {
        #expect(!screen.has(id), "It offers \(id)")
      }
      #expect(screen.element("stop")?.enabled == false)
      await model.disconnect()
    }

    /// Commands whose outputs are of very different heights.
    private static let unequal = zip(["c1", "c2", "c3", "c4"], [1, 30, 3, 1]).map { id, lines in
      var item = F.runs(id)
      item.payload = F.payload(
        item.payload,
        with: [
          "cwd": "/Users/me/project",
          "output": .string((1...lines).map { "Line \($0) of \(id)" }.joined(separator: "\n")),
        ])
      return item
    }

    /// Every step's row is as tall as it was closed, and none is over another or over an output.
    private func expectWholeRows(_ screen: HostedScreen, _ height: CGFloat) {
      let rows = frames(screen, "step-row")
      #expect(rows.count == 4 && rows.allSatisfy { abs($0.height - height) < 1 }, "\(height): \(rows)")
      let drawn = (rows + frames(screen, "step-output")).sorted { $0.midY < $1.midY }
      #expect(zip(drawn, drawn.dropFirst()).allSatisfy { $0.maxY <= $1.minY + 1 }, "\(drawn)")
    }

    /// A long output takes no height from the rows around it, its own command's included.
    @Test func openedCommandsInALineKeepTheirRows() async throws {
      let model = try await model([F.ended()], [F.user()] + Self.unequal + [F.says("reply")])
      let screen = try await screen(model, height: 900)
      defer { screen.close() }
      try await screen.until("the line") { screen.has("turn-line") }
      let line = try #require(frame(screen, "turn-line"))
      screen.click(at: CGPoint(x: line.minX + 40, y: line.midY))
      try await screen.until("its commands") { frames(screen, "step-row").count == 4 }
      let closed = try #require(frames(screen, "step-row").first).height
      #expect(closed > 10)
      // One open among closed rows, then a second, shorter one under it.
      for (index, open) in [(1, 1), (2, 2)] {
        let row = frames(screen, "step-row")[index]
        screen.click(at: CGPoint(x: row.midX, y: row.midY))
        try await screen.until("output \(open)") { frames(screen, "step-output").count == open }
        try await Task.sleep(for: .milliseconds(150))
        expectWholeRows(screen, closed)
      }
      await model.disconnect()
    }

    /// The same in the card of a running turn, which scrolls and grows no taller than half the room.
    @Test func openedCommandsInTheCardKeepTheirRowsAndItsCap() async throws {
      let items =
        [F.user()] + Self.unequal + [F.runs("now", "sleep 9", status: "inProgress")]
      let model = try await model([F.turn()], items)
      let screen = try await screen(model, height: WindowColumns.minimumWindow.height)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      model.transcriptReveal = TranscriptReveal(threadId: "t1", itemId: "c2", serial: 1)
      try await screen.until("its commands") { frames(screen, "step-row").count == 4 }
      try await Task.sleep(for: .milliseconds(700))
      let closed = try #require(frames(screen, "step-row").first).height
      #expect(closed > 10)
      let row = frames(screen, "step-row")[1]
      screen.click(at: CGPoint(x: row.midX, y: row.midY))
      try await screen.until("its output") { frames(screen, "step-output").count == 1 }
      try await Task.sleep(for: .milliseconds(700))
      expectWholeRows(screen, closed)
      let card = try #require(frame(screen, "turn-card"))
      let transcript = try #require(frame(screen, "transcript"))
      let output = try #require(frame(screen, "step-output"))
      #expect(output.height > card.height, "The output is too short to test the cap: \(output) \(card)")
      #expect(card.height <= (card.height + transcript.height) / 2 + LLA.Space.s, "\(card) \(transcript)")
      await model.disconnect()
    }

    /// What a line opens to below the view is brought into it, and the line never goes over the top.
    @Test(arguments: [(4, 500), (4, 400), (40, 500), (40, 620)] as [(Int, CGFloat)])
    func openingALineShowsWhatItOpensTo(commands: Int, height: CGFloat) async throws {
      let items =
        [
          F.user("u0", turn: "t0"),
          F.says("long", turn: "t0", String(repeating: "Some words of a long reply. ", count: 120)), F.user(),
        ]
        + (1...commands).map { F.runs("c\($0)") } + [F.says("reply")]
      let model = try await model([F.ended(.completed, "t0"), F.ended()], items)
      let screen = try await screen(model, height: height)
      defer { screen.close() }
      try await screen.until("the line") { screen.has("turn-line") }
      try await Task.sleep(for: .milliseconds(200))
      let before = try #require(frame(screen, "turn-line"))
      screen.click(at: CGPoint(x: before.minX + 40, y: before.midY))
      try await screen.until("its work") { frames(screen, "step-row").count == min(commands, 8) }
      let view = try #require(frame(screen, "transcript"))
      try await Task.sleep(for: .milliseconds(150))
      let last = try #require(frames(screen, "step-row").last)
      let after = try #require(frame(screen, "turn-line"))
      #expect(after.minY >= view.minY - 1 && after.minY <= before.minY + 1, "\(before) \(after) \(view)")
      // In view whole, unless what opened is taller than the view.
      #expect(last.maxY <= view.maxY + 1 || abs(after.minY - view.minY) < 1, "\(last) \(after) \(view)")
      await model.disconnect()
    }

    @Test func aTallCardTakesHalfTheRoomAndKeepsTheCurrentStepInView() async throws {
      let steps = (1...30).map { "Step number \($0)" }
      let items = [F.user(), F.plan(done: 19, running: 1, steps), F.says("m1")]
      let model = try await model([F.turn()], items)
      let screen = try await screen(model, height: WindowColumns.minimumWindow.height)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("turn-card") }
      try await screen.until("the current step in view") {
        guard let card = frame(screen, "turn-card"),
          let doing = frame(screen, "card-doing")
        else { return false }
        return card.contains(doing)
      }
      let card = try #require(frame(screen, "turn-card"))
      let transcript = try #require(frame(screen, "transcript"))
      #expect(card.height <= (card.height + transcript.height) / 2 + LLA.Space.s, "\(card) \(transcript)")
      await model.disconnect()
    }

    /// The conversation starts at the column's top, and what the card says is said nowhere else.
    @Test func nothingIsOverTheConversation() async throws {
      let request = F.request(kind: .commandApproval, ["itemId": "n-c3", "command": "swift test"])
      let model = try await model([F.turn()], F.working, requests: [request]) {
        $0.continuity = .missing
        $0.archived = true
      }
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("allow-once") }
      #expect(try #require(frame(screen, "transcript")).minY == 0)
      for old in [
        "thread-title", "thread-actions", "turn-status", "activity-line", "task-list", "runtime-requests",
        "continuity-banner", "runtime-unavailable-reason",
      ] { #expect(!screen.has(old), "\(old)") }
      await model.disconnect()
    }

    #if DEBUG
      /// The transcript and the card read the same order of it.
      @Test func oneNewItemIsPutInOrderOnce() async throws {
        let work = try await WorkloadModel(
          TranscriptWorkload(seed: 9, turns: 4, toolsPerTurn: 3, textLength: 40, mix: .tools))
        let thread = work.workload.detail.thread.id
        let screen = try await screen(work.model)
        defer { screen.close() }
        func orders() -> Int { RenderWork.counts(of: thread)[.orders] ?? 0 }
        /// Ten passes at rest that build none.
        func settled() async throws {
          var (last, passes) = (-1, 0)
          try await screen.until("nothing left to draw") {
            passes = work.isAtRest && orders() == last ? passes + 1 : 0
            last = orders()
            return passes == 10
          }
        }
        try await screen.until("the card") { screen.has("turn-card") }
        try await settled()
        let before = orders()
        #expect(before > 0)
        work.transport.emit(try #require(work.workload.events.first { $0.kind == .toolStarted }))
        try await screen.until("the new command") {
          work.model.detail?.items.contains { $0.id == "s4.new" } == true
        }
        try await settled()
        #expect(orders() - before == 1)
        await work.model.disconnect()
      }
    #endif

    // MARK: To look at

    /// With B4APP_SNAPSHOT_DIR, each state in both appearances at the narrowest and the full column.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] != nil))
    func captures() async throws {
      let directory = try #require(ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"])
      let long = "Compare the timings with last month's and write down which of the two indexes to keep"
      let agent =
        F.working.dropLast() + [
          F.agent("a1", step: 2),
          F.runs("c9", "psql -c 'explain analyze select 1'", status: "inProgress", parent: "a1"),
        ]
      func stopped(_ failure: TurnFailure? = nil) -> [DisplayItem] {
        [
          F.user(failure: failure), F.plan(done: 1, running: 1), F.runs("c1", step: 0), F.says("m1", step: 0),
          F.runs("c2", step: 1), F.says("m2", "I'm adding the index now.", step: 1),
        ]
      }
      let states: [(String, [Turn], [DisplayItem], [String])] = [
        ("working", [F.turn()], F.working, []),
        ("working-open", [F.turn()], F.working, ["card-step"]),
        (
          "working-long", [F.turn()],
          [F.user(), F.plan(done: 0, running: 1, [long, long]), F.runs("c1", long, status: "inProgress")], []
        ),
        ("working-agent", [F.turn()], Array(agent), []),
        (
          "working-no-plan", [F.turn()],
          [F.user(), F.runs("c1"), F.runs("c2", "swift build", status: "inProgress")], []
        ),
        ("sending", [F.turn("t1", .submitting)], [F.user()], []),
        ("waiting", [F.turn("t1", .waitingForUser)], F.working, []),
        ("finished", [F.ended()], F.finished, []),
        ("finished-open", [F.ended()], F.finished, ["turn-line", "plan-step"]),
        ("times", [F.ended()], Self.timed(), ["turn-line"]),
        ("times-returned", [F.ended()], Self.timed(returned: true), ["turn-line"]),
        ("times-long", [F.ended()], Self.timed(Self.longStep), ["turn-line"]),
        ("times-unknown", [F.ended(submission: .unknown)], Self.timed(), ["turn-line"]),
        ("stopped", [F.ended(.cancelled, took: 48)], stopped(), []),
        ("failed", [F.ended(.failed, took: 52)], stopped(.usageLimit), ["turn-line"]),
        ("unknown", [F.ended(.failed, submission: .unknown)], stopped() + [F.gaveUp()], []),
        (
          "older-agent", [F.ended(openWork: 1), F.turn("t2")],
          [
            F.user(), F.agent("a1"), F.says("reply", "Sync is fast again."),
            F.user("u2", turn: "t2", "And the tests?"),
          ], []
        ),
        (
          "no-plan-open", [F.ended()], [F.user()] + (1...26).map { F.runs("c\($0)") } + [F.says("reply")],
          ["turn-line"]
        ),
      ]
      for (name, turns, items, presses) in states {
        let model = try await model(turns, items)
        for width in Self.columns {
          let screen = try await screen(model, width: width, height: 620)
          defer { screen.close() }
          try await Task.sleep(for: .milliseconds(150))
          for id in presses {
            let frame = try #require(self.frame(screen, id), "\(name): \(id)")
            screen.click(at: CGPoint(x: frame.minX + 40, y: frame.midY))
            try await Task.sleep(for: .milliseconds(150))
          }
          try await screen.capture(to: "\(directory)/card-\(name)-\(Int(width))")
        }
        await model.disconnect()
      }
    }
  }
#endif
