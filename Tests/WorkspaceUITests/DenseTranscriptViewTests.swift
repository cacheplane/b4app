#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// What the transcript draws, measured on hosted views at the reading column's width.
  @Suite(.serialized) @MainActor struct DenseTranscriptViewTests {
    // MARK: fixtures

    /// No message streams: every row draws its stored text.
    private let streams = MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })

    private func item(
      _ id: String, turn: String? = "t1", role: DisplayItemRole, type: String, status: String? = nil,
      payload: [String: JSONValue] = [:], thread: String = "th"
    ) -> DisplayItem {
      var members = payload
      if let status { members["status"] = .string(status) }
      return DisplayItem(
        id: id, threadId: thread, turnId: turn, role: role, type: type, payload: .object(members),
        sequence: 0, provenance: .live)
    }

    /// A user message, reasoning, two commands and an answer, numbered in order.
    private func fiveItems(turn: String? = "t1") -> [DisplayItem] {
      [
        item(
          "u1", turn: turn, role: .user, type: "userMessage",
          payload: ["text": .string("Fix the build")]),
        item(
          "r1", turn: turn, role: .assistant, type: "reasoning",
          payload: ["text": .string("Looking at the failure first.")]),
        item(
          "c1", turn: turn, role: .tool, type: "commandExecution", status: "completed",
          payload: ["command": .string("swift build")]),
        item(
          "c2", turn: turn, role: .tool, type: "commandExecution", status: "completed",
          payload: ["command": .string("swift test")]),
        item(
          "a1", turn: turn, role: .assistant, type: "agentMessage",
          payload: ["text": .string("The build passes now.")]),
      ].enumerated().map { index, item in
        var copy = item
        copy.sequence = index + 1
        return copy
      }
    }

    /// A turn the runtime took (its submission acknowledged), as every turn that ran is.
    private func turn(_ status: TurnStatus = .terminal, _ outcome: TurnOutcome? = .completed) -> Turn {
      Turn(
        id: "t1", threadId: "th", operationId: "op-t1", status: status, submission: .acknowledged,
        outcome: outcome)
    }

    private func conversation(_ id: String) -> ConversationThread {
      ConversationThread(
        id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: id, createdAt: "2026-11-11T10:00:00Z",
        updatedAt: "2026-11-11T10:00:00Z")
    }

    private func detail(
      _ items: [DisplayItem], turns: [Turn]? = nil, thread: String = "th"
    ) -> ThreadDetail {
      ThreadDetail(
        thread: conversation(thread), turns: turns ?? [turn()], items: items, requests: [])
    }

    private func height<V: View>(_ view: V, width: CGFloat = 720) -> CGFloat {
      let host = NSHostingView(rootView: view.frame(width: width))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height
    }

    /// The transcript's spacing, padding and end marker around `rows`.
    private func column<Rows: View>(@ViewBuilder _ rows: () -> Rows) -> some View {
      VStack(alignment: .leading, spacing: LLA.Space.l) {
        rows()
        Color.clear.frame(height: 1)
      }
      .padding(.horizontal, LLA.Metrics.margin)
      .padding(.vertical, LLA.Metrics.margin)
      .frame(maxWidth: LLA.Metrics.column, alignment: .leading)
      .frame(maxWidth: .infinity)
    }

    private func row(_ item: DisplayItem) -> TranscriptRow { TranscriptRow(item: item, streams: streams) }

    @Test func importedCodexPromptDrawsItsTextBlocks() {
      let imported = item(
        "native", turn: nil, role: .user, type: "userMessage",
        payload: [
          "content": [
            ["type": "text", "text": "First line"],
            ["type": "image", "text": "Ignore this block"],
            ["type": "text", "text": "Second line"],
          ]
        ])
      let plain = item(
        "plain", turn: nil, role: .user, type: "userMessage",
        payload: ["text": "First line\nSecond line"])
      #expect(TranscriptRow.userText(imported) == "First line\nSecond line")
      var both = imported
      both.payload = ["text": "Original", "content": [["type": "text", "text": "Duplicate"]]]
      #expect(TranscriptRow.userText(both) == "Original")
      #expect(height(row(imported)) == height(row(plain)))
    }

    private func line(
      counted: Int = 4, failed: Int = 0, state: DenseTranscript.ActivityLine.State = .ended,
      name: String? = nil, folded: Int = 1, duration: Int? = nil, messages: Int = 0
    ) -> DenseTranscript.ActivityLine {
      DenseTranscript.ActivityLine(
        group: "t1",
        folded: (0..<folded).map {
          item("f\($0)", role: .assistant, type: "reasoning")
        }, messages: messages, counted: counted, failed: failed, declined: 0, state: state, runningName: name,
        startedAt: state == .ended ? nil : Timestamp.now(), duration: duration)
    }

    private func lineRow(_ line: DenseTranscript.ActivityLine, open: Bool = false) -> ActivityLineRow {
      ActivityLineRow(line: line, open: open, toggle: {})
    }

    // MARK: the one transcript

    @Test func aTurnIsTheMessageTheLineAndTheAnswer() {
      let items = fiveItems()
      let drawn = height(TranscriptContent(detail: detail(items), streams: streams, folds: TranscriptFolds()))
      let reference = column {
        row(items[0])
        lineRow(line())
        row(items[4])
      }
      #expect(drawn == height(reference))
      let open = height(
        TranscriptContent(detail: detail(items), streams: streams, folds: TranscriptFolds(open: ["t1"])))
      #expect(drawn < open)
    }

    /// Opened, the line and one row per folded item stand close together, between the message and the
    /// answer.
    @Test func anOpenTurnIsItsLineAndOneRowPerStep() {
      let items = fiveItems()
      let open = height(
        TranscriptContent(detail: detail(items), streams: streams, folds: TranscriptFolds(open: ["t1"])))
      let reference = column {
        row(items[0])
        VStack(alignment: .leading, spacing: 0) {
          lineRow(line(), open: true)
          ForEach(items[1...3]) { item in
            StepRowView(
              row: DenseTranscript.stepRow(item, in: .terminal), streams: streams, open: false, toggle: {})
          }
        }
        row(items[4])
      }
      #expect(open == height(reference))
    }

    /// A terminal turn with open work draws its running line, and opened, the line and an open
    /// agent's rows: each opening adds height.
    @Test func anOpenWorkTurnLaysOut() {
      func nativeItem(_ item: DisplayItem, parent: String? = nil) -> DisplayItem {
        var copy = item
        copy.nativeItemId = "n-\(item.id)"
        if let parent, case .object(var members) = copy.payload {
          members["parentNativeItemId"] = .string("n-\(parent)")
          copy.payload = .object(members)
        }
        return copy
      }
      let items = [
        item("u1", role: .user, type: "userMessage", payload: ["text": .string("Start an agent")]),
        nativeItem(
          item(
            "a1", role: .tool, type: "toolUse", status: "inProgress",
            payload: [
              "name": .string("Task"), "agent": true, "input": .object(["description": .string("look")]),
            ])),
        nativeItem(
          item(
            "k1", role: .tool, type: "commandExecution", status: "inProgress",
            payload: ["command": .string("swift test")]), parent: "a1"),
        item("m1", role: .assistant, type: "agentMessage", payload: ["text": .string("Started.")]),
      ].enumerated().map { index, item in
        var copy = item
        copy.sequence = index + 1
        return copy
      }
      var working = turn()
      working.openWork = 1
      func drawn(_ open: Set<String>) -> CGFloat {
        height(
          TranscriptContent(
            detail: detail(items, turns: [working]), streams: streams, folds: TranscriptFolds(open: open)))
      }
      let closed = drawn([])
      let line = drawn(["t1"])
      let agent = drawn(["t1", "a1"])
      #expect(closed > 0)
      #expect(line > closed)
      #expect(agent > line)
    }

    @Test func aThreadFromHistoryDrawsAsAThreadWithATurn() {
      let withTurn = height(
        TranscriptContent(detail: detail(fiveItems()), streams: streams, folds: TranscriptFolds()))
      let history = height(
        TranscriptContent(
          detail: detail(fiveItems(turn: nil), turns: []), streams: streams, folds: TranscriptFolds())
      )
      #expect(history == withTurn)
    }

    /// A turn that ended with no outcome recorded (a synced status ahead of its outcome, or an
    /// outcome this build does not know) did not fail as far as anyone knows, and is not drawn as one.
    @Test func aTurnThatEndedWithNoOutcomeIsNotDrawnAsFailed() {
      let ended = TurnNoteRow(turn: turn(.terminal, nil))
      #expect(ended.text == "Turn ended.")
      #expect(!ended.isFailure)
      #expect(TurnNoteRow(turn: turn(.terminal, .failed)).isFailure)
      #expect(TurnNoteRow(turn: turn(.terminal, .cancelled)).text == "Turn stopped.")
      #expect(!TurnNoteRow(turn: turn(.terminal, .cancelled)).isFailure)
    }

    /// A send the runtime refused before it took the message (another app holds the thread, the folder
    /// is gone) never ran: its note says so, muted, where a red "Turn failed." said it had failed.
    @Test func aTurnThatWasNeverSentSaysNotSent() {
      let unsent = TurnNoteRow(
        turn: Turn(
          id: "t1", threadId: "th", operationId: "op-t1", status: .terminal, submission: .prepared,
          outcome: .failed))
      #expect(unsent.text == "Not sent.")
      #expect(!unsent.isFailure)
      let failed = TurnNoteRow(turn: turn(.terminal, .failed))
      #expect(failed.text == "Turn failed.")
      #expect(failed.isFailure)
      // Its outcome unknown after a lost reply, a turn may have run: it is not called unsent.
      let unknown = TurnNoteRow(
        turn: Turn(
          id: "t1", threadId: "th", operationId: "op-t1", status: .terminal, submission: .unknown,
          outcome: .failed))
      #expect(unknown.text == "Turn failed.")
    }

    @Test func anArchivedRefusalExplainsRecoveryWhenReopened() {
      var refused = turn(.terminal, .failed)
      refused.submission = .prepared
      func measured(_ reason: String) -> CGFloat {
        let message = item(
          "u1", role: .user, type: "userMessage",
          payload: ["text": "continue", "sendFailure": .string(reason)])
        return height(
          TranscriptContent(
            detail: detail([message], turns: [refused]), streams: streams, folds: TranscriptFolds()))
      }
      #expect(measured("native_session_archived") > measured("unknown"))
    }

    /// A B4 server's refusal is kept with the message, and its note says why and what to do.
    @Test func aServersRefusalSaysWhyTheMessageWasNotSent() {
      var refused = turn(.terminal, .failed)
      refused.submission = .prepared
      func note(_ reason: String, turn: Turn) -> String {
        let message = item(
          "u1", role: .user, type: "userMessage",
          payload: ["text": "continue", "sendFailure": .string(reason)])
        return TurnNoteRow(turn: turn, detail: detail([message], turns: [turn])).text
      }
      #expect(
        note("protocol_not_supported", turn: refused)
          == "Not sent. The server can't continue this thread. Start a new one.")
      #expect(
        note("protocol_thread_busy", turn: refused)
          == "Not sent. The server is running another turn in this thread. Try again when it ends.")
      // A reason this build does not know is never shown raw.
      #expect(note("protocol_something_new", turn: refused) == "Not sent.")
      #expect(note("private diagnostic", turn: refused) == "Not sent.")
      // One the server took and then failed is not called unsent.
      #expect(note("protocol_not_supported", turn: turn(.terminal, .failed)) == "Turn failed.")
    }

    @Test func archiveRecoveryOnlyUsesTheMatchingRefusalAndCanonicalID() throws {
      var refused = turn(.terminal, .failed)
      refused.submission = .prepared
      let message = item(
        "u1", role: .user, type: "userMessage",
        payload: ["text": "continue", "sendFailure": "native_session_archived", "command": "ignored"])
      var cached = detail([message], turns: [refused])
      let id = "01900000-0000-7000-8000-000000000001"
      cached.thread.nativeThreadId = id
      let recovery = try #require(ArchivedSendRecovery(turn: refused, detail: cached))
      #expect(recovery.command == "codex unarchive " + id)
      #expect(recovery.message == "continue")
      #expect(TurnNoteRow(turn: refused, recovery: recovery).text.contains("Unarchive"))
      cached.thread.nativeThreadId = id + " && echo unsafe"
      #expect(ArchivedSendRecovery(turn: refused, detail: cached)?.command == nil)
      cached.items[0].turnId = "other"
      #expect(ArchivedSendRecovery(turn: refused, detail: cached) == nil)
      cached.items[0] = message
      var later = turn()
      later.id = "new"
      cached.turns.append(later)
      #expect(ArchivedSendRecovery(turn: refused, detail: cached) == nil)
      cached.turns.removeLast()
      refused.submission = .unknown
      #expect(ArchivedSendRecovery(turn: refused, detail: cached) == nil)
    }

    @Test func archivedSendCopyActionsStaySeparateAtPhoneWidth() throws {
      var refused = turn(.terminal, .failed)
      refused.submission = .prepared
      let message = item(
        "u1", role: .user, type: "userMessage",
        payload: ["text": "my original message", "sendFailure": "native_session_archived"])
      var cached = detail([message], turns: [refused])
      let id = "01900000-0000-7000-8000-000000000001"
      cached.thread.nativeThreadId = id
      let recovery = try #require(ArchivedSendRecovery(turn: refused, detail: cached))
      var copied: [String] = []
      let view = TurnNoteRow(turn: refused, recovery: recovery)
        .environment(\.copyText) { copied.append($0) }
      let screen = HostedScreen(view, size: CGSize(width: 288, height: 400))
      defer { screen.close() }
      for label in ["Copy command", "Copy message"] {
        let control = try #require(screen.elements.first { $0.role == .button && $0.label == label })
        _ = control.object.accessibilityPerformPress?()
      }
      #expect(copied == ["codex unarchive " + id, "my original message"])
    }

    @Test func aFailedTurnsNoteIsDrawn() {
      let items = Array(fiveItems().prefix(1))
      #expect(TurnNoteRow(turn: turn(.terminal, .failed)).text == "Turn failed.")
      func content(_ turn: Turn) -> some View {
        TranscriptContent(detail: detail(items, turns: [turn]), streams: streams, folds: TranscriptFolds())
      }
      #expect(height(content(turn(.terminal, .failed))) > height(content(turn())))
    }

    /// A message sent during a turn that the runtime refused stays on its turn and says "Not sent."
    /// under it, muted, as a turn that never ran does (D-270); a sent one says nothing more.
    @Test func aMessageTheRuntimeRefusedSaysNotSent() {
      func user(_ payload: [String: JSONValue]) -> DisplayItem {
        item(
          "u2", role: .user, type: "userMessage", payload: payload.merging(["text": "And this"]) { a, _ in a }
        )
      }
      let refused = user(["notSent": true, "operationId": "op-2"])
      let sent = user(["operationId": "op-2"])
      #expect(TranscriptRow.note(for: refused) == "Not sent.")
      #expect(TranscriptRow.note(for: sent) == nil)
      #expect(TranscriptRow.note(for: user(["notSent": false])) == nil)
      #expect(
        height(TranscriptRow(item: refused, streams: streams))
          > height(TranscriptRow(item: sent, streams: streams)))
    }

    // MARK: the line

    @Test func theLineReadsAsOneElement() {
      #expect(lineRow(line(counted: 4, failed: 1)).label == "4 steps, 1 failed, Show")
      #expect(lineRow(line(counted: 4, failed: 1, duration: 72)).label == "4 steps, 1 failed, 1m 12s, Show")
      #expect(lineRow(line(counted: 0)).label == "Show working")
      #expect(lineRow(line(counted: 0, folded: 0)).label == "")
      #expect(lineRow(line(state: .running, name: "swift test")).label == "swift test, Show")
      #expect(lineRow(line(state: .running, name: nil, folded: 0)).label == "Working")
      #expect(lineRow(line(counted: 4), open: true).label == "4 steps, Hide")
    }

    /// A running turn's line is one row high at a phone's width, whatever its step is called.
    @Test func aLongRunningNameKeepsTheLineOneRowHigh() {
      let long = String(repeating: "x", count: 200)
      let cut = lineRow(line(state: .running, name: long))
      let plain = height(lineRow(line(state: .running, name: nil)), width: 320)
      #expect(plain >= LLA.Metrics.row)
      #expect(height(cut, width: 320) == plain)
      #expect(height(lineRow(line(state: .stopping, folded: 0)), width: 320) == plain)
      // The action word is part of the label whatever the name's length.
      #expect(cut.label.hasSuffix(", Show"))
    }

    /// "2 messages · 4 steps, 1 failed · 1m 12s", and "1 message" alone when only a message folds: a
    /// line with no counted step has no duration, as before.
    @Test func foldedMessagesLeadTheLine() {
      typealias Segment = ActivityLineRow.Segment
      let both = line(counted: 4, failed: 1, duration: 72, messages: 2)
      #expect(
        lineRow(both).segments.map(\.text) == [
          "2 messages", " · ", "4 steps", ", ", "1 failed", " · ", "1m 12s",
        ])
      #expect(lineRow(both).segments.first == Segment(text: "2 messages", tone: .muted))
      let alone = line(counted: 0, duration: 9, messages: 1)
      #expect(lineRow(alone).segments.map(\.text) == ["1 message"])
      // A running line names none.
      #expect(lineRow(line(counted: 0, state: .running, messages: 2)).segments.map(\.text) == ["Working"])
    }

    @Test func onlyTheFailedCountIsInDanger() {
      typealias Segment = ActivityLineRow.Segment
      var both = line(counted: 4, failed: 1)
      both.declined = 1
      #expect(
        lineRow(both).segments == [
          Segment(text: "4 steps", tone: .muted), Segment(text: ", ", tone: .muted),
          Segment(text: "1 failed", tone: .danger), Segment(text: ", ", tone: .muted),
          Segment(text: "1 declined", tone: .muted),
        ])
      both.duration = 72
      #expect(
        lineRow(both).segments.suffix(2) == [
          Segment(text: " · ", tone: .muted), Segment(text: "1m 12s", tone: .muted),
        ])
      #expect(lineRow(line(counted: 0)).segments.isEmpty)
    }

    /// A running line says how long it has run, in words, ahead of its action: the clock speaks it.
    @Test func aRunningLineSpeaksItsElapsedTime() throws {
      var running = line(state: .running, name: "swift test")
      running.startedAt = Timestamp.string(from: Date().addingTimeInterval(-75))
      let screen = HostedScreen(lineRow(running), size: CGSize(width: 400, height: 60))
      defer { screen.close() }
      let heard = screen.elements.compactMap(\.label)
      #expect(
        heard.contains("swift test, 1 minute 15 seconds, Show")
          || heard.contains("swift test, 1 minute 16 seconds, Show"), "\(heard)")
      // A line that opens says whether it is open, as a step row does, and keeps its spoken word.
      #expect(screen.value("activity-line") == "Collapsed")
      // An ended line has no clock to speak.
      let done = HostedScreen(lineRow(line(duration: 72)), size: CGSize(width: 400, height: 60))
      defer { done.close() }
      #expect(!done.elements.compactMap(\.label).contains { $0.hasSuffix("seconds") })
      let opened = HostedScreen(lineRow(line(duration: 72), open: true), size: CGSize(width: 400, height: 60))
      defer { opened.close() }
      #expect(opened.value("activity-line") == "Expanded")
      #expect(opened.label("activity-line") == "4 steps, 1m 12s, Hide")
      // A line with nothing to open is no control and has no state.
      let still = HostedScreen(
        lineRow(line(state: .running, name: nil, folded: 0)), size: CGSize(width: 400, height: 60))
      defer { still.close() }
      #expect(still.value("activity-line") != "Collapsed" && still.value("activity-line") != "Expanded")
    }

    /// Only a line that has not ended draws a clock.
    @Test func onlyALineThatHasNotEndedTicks() {
      for state: DenseTranscript.ActivityLine.State in [.running, .waiting, .stopping] {
        #expect(ActivityLineRow.ticks(line(state: state)), "\(state)")
      }
      #expect(!ActivityLineRow.ticks(line(duration: 72)))
    }

    /// The clock counts from the turn's start, once a second, and is the only thing that moves.
    @Test func theClockCountsAndTheProjectionDoesNot() async throws {
      let began = Timestamp.string(from: Date().addingTimeInterval(-42))
      let running = Turn(
        id: "t1", threadId: "clock-th", operationId: "op-t1", status: .running, createdAt: began)
      // A thread of its own: the projection counter is by thread, and other suites use "th".
      var first = fiveItems()[0]
      first.threadId = "clock-th"
      let screen = HostedScreen(
        TranscriptContent(
          detail: detail([first], turns: [running], thread: "clock-th"), streams: streams,
          folds: TranscriptFolds()),
        size: CGSize(width: 720, height: 400))
      defer { screen.close() }
      let before = RenderWork.counts(of: "clock-th")[.projections, default: 0]
      #expect(before > 0)
      // The running line draws its clock: 42 s since the turn began, spoken in words.
      #expect(
        screen.elements.compactMap(\.label).contains {
          $0.hasPrefix("Working, 4") && $0.hasSuffix(" seconds")
        })
      try await Task.sleep(for: .seconds(1.3))
      #expect(RenderWork.counts(of: "clock-th")[.projections] == before)
    }

    @Test func stackedTheActionWordWraps() {
      func stacked(width: CGFloat) -> CGFloat {
        height(
          lineRow(line(counted: 0), open: true).environment(\.dynamicTypeSize, .accessibility5), width: width)
      }
      // "Hide working" alone on a row narrower than it takes a second line instead of running past it.
      #expect(stacked(width: 40) > stacked(width: 400))

      // A line with every part wraps as one text: the count is not squeezed by the parts after it.
      var every = line(counted: 4, failed: 1)
      every.declined = 1
      let both = lineRow(every)
        .environment(\.dynamicTypeSize, .accessibility5)
      let oneLine = height(
        Text("Show").font(LLAFont.small).environment(\.dynamicTypeSize, .accessibility5), width: 320)
      // macOS does not scale the type with `dynamicTypeSize`, so 320 pt holds the whole line here; 100 pt
      // is as tight for the Mac's type as 320 pt is for the phone's largest.
      for width: CGFloat in [320, 100] {
        let tall = height(both, width: width)
        #expect(tall <= oneLine * 5 + LLA.Space.xs, "\(width) pt: \(tall) pt against a line of \(oneLine) pt")
        let fitting = NSHostingController(rootView: both).sizeThatFits(
          in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        #expect(fitting.width <= width, "\(width) pt: \(fitting.width) pt wide")
      }
    }

    @Test func anAnswerKeepsItsRowWhenItsTurnEnds() throws {
      var items = fiveItems()
      items.insert(
        item(
          "a0", role: .assistant, type: "agentMessage", payload: ["text": .string("On it.")]), at: 1)
      items = items.enumerated().map { index, item in
        var copy = item
        copy.sequence = index + 1
        return copy
      }
      func answerId(_ turn: Turn) throws -> String {
        let entries = DenseTranscript.entries(items: items, turns: [turn], open: [])
        return try #require(
          entries.last {
            if case .item(let item) = $0 { return item.role == .assistant }
            return false
          }?.id)
      }
      #expect(try answerId(turn(.running, nil)) == "a1")
      #expect(try answerId(turn()) == "a1")
    }

    /// A preview has no reader: what it draws is not noted, so nothing can hold it.
    @Test func aPreviewNotesNothing() {
      let folds = TranscriptFolds()
      func lay(limit: Int?) -> CGFloat {
        height(
          TranscriptContent(
            detail: detail(fiveItems()), streams: streams, folds: folds, previewLimit: limit))
      }
      #expect(lay(limit: 2) > 0)
      folds.hold()
      #expect(!folds.holds && !folds.draws("a1"))
      // The same rows drawn for a reader.
      #expect(lay(limit: nil) > 0)
      folds.hold()
      #expect(folds.holds && folds.draws("a1"))
    }

    // MARK: forgetting

    @Observable @MainActor final class Host {
      var detail: ThreadDetail
      let streams = MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })
      init(_ detail: ThreadDetail) { self.detail = detail }
    }

    private struct HostView: View {
      let host: Host
      let folds: TranscriptFolds
      var body: some View {
        TranscriptView(detail: host.detail, streams: host.streams, folds: folds)
      }
    }

    @Test func openTurnsAreForgottenWithTheThread() async throws {
      let first = detail(fiveItems())
      let other = detail(
        fiveItems().map { item in
          var copy = item
          copy.id = "o-\(item.id)"
          copy.threadId = "other"
          return copy
        }, thread: "other")
      let host = Host(first)
      let folds = TranscriptFolds()
      let window = SnapshotWindow(
        rootView: HostView(host: host, folds: folds).frame(width: 720, height: 560),
        size: CGSize(width: 720, height: 560))
      defer { window.close() }
      folds.toggle("t1")
      #expect(folds.open == ["t1"])
      host.detail = other
      try await waitUntil("the turn is closed") { folds.open.isEmpty }
      host.detail = first
      window.host.layoutSubtreeIfNeeded()
      #expect(folds.open.isEmpty)
    }
  }

  /// Where the transcript's scroll view stands when a turn is opened and the stream goes on, read from
  /// the real `TranscriptView` (its stack inside its `ScrollView`) hosted in a 720 by 480 window.
  @Suite(.serialized) @MainActor struct TranscriptScrollTests {
    // MARK: fixtures

    private static let thread = "th"

    private func item(
      _ id: String, turn: String, role: DisplayItemRole, type: String, sequence: Int,
      native: String? = nil, payload: [String: JSONValue] = [:]
    ) -> DisplayItem {
      DisplayItem(
        id: id, threadId: Self.thread, turnId: turn, nativeItemId: native, role: role, type: type,
        payload: .object(payload), sequence: sequence, provenance: .live)
    }

    private func turn(_ number: Int, _ status: TurnStatus = .terminal) -> Turn {
      Turn(
        id: "t\(number)", threadId: Self.thread, operationId: "op-\(number)", status: status,
        outcome: status == .terminal ? .completed : nil,
        createdAt: String(format: "2026-11-11T10:%02d:00Z", number))
    }

    private func message(
      _ id: String, turn: String, sequence: Int, native: String? = nil, text: String
    )
      -> DisplayItem
    {
      item(
        id, turn: turn, role: .assistant, type: "agentMessage", sequence: sequence, native: native,
        payload: ["text": .string(text)])
    }

    private func step(_ id: String, turn: String, sequence: Int, status: String = "completed") -> DisplayItem
    {
      item(
        id, turn: turn, role: .tool, type: "commandExecution", sequence: sequence,
        payload: ["command": .string("swift test --filter \(id)"), "status": .string(status)])
    }

    private func user(_ id: String, turn: String, sequence: Int) -> DisplayItem {
      item(
        id, turn: turn, role: .user, type: "userMessage", sequence: sequence,
        payload: ["text": .string("Next, please: \(id)")])
    }

    /// One ended turn: the message, four steps and the answer, from `sequence` on.
    private func endedTurn(_ number: Int, from sequence: Int) -> [DisplayItem] {
      let id = "t\(number)"
      return [user("u\(number)", turn: id, sequence: sequence)]
        + (1...4).map { step("s\(number)-\($0)", turn: id, sequence: sequence + $0) }
        + [message("a\(number)", turn: id, sequence: sequence + 5, text: "Turn \(number) is done.")]
    }

    /// Twelve ended turns, each of four steps.
    private func twelveTurns() -> ThreadDetail {
      ThreadDetail(
        thread: conversation(), turns: (1...12).map { turn($0) },
        items: (1...12).flatMap { endedTurn($0, from: $0 * 10) }, requests: [])
    }

    /// Twelve ended turns and a thirteenth running, its reply streaming as `n13`.
    private func twelveAndARunningTurn() -> ThreadDetail {
      var detail = twelveTurns()
      detail.turns.append(turn(13, .running))
      detail.items += [
        user("u13", turn: "t13", sequence: 130),
        message("a13", turn: "t13", sequence: 131, native: "n13", text: ""),
      ]
      return detail
    }

    /// The running reply of `twelveAndARunningTurn()` as it starts.
    private static let starting = ["n13": "Starting."]

    private func conversation() -> ConversationThread {
      ConversationThread(
        id: Self.thread, connectionId: "c1", nativeThreadId: "n-th", title: "th",
        createdAt: "2026-11-11T10:00:00Z", updatedAt: "2026-11-11T10:00:00Z")
    }

    /// A reply of `count` paragraphs, one line each, a blank line between them.
    private func lines(_ count: Int) -> String {
      (1...count).map { "Line \($0) of the streamed reply." }.joined(separator: "\n\n")
    }

    // MARK: the hosted transcript

    @Observable @MainActor final class Host {
      var detail: ThreadDetail
      /// An iPhone page trades them as its tab is left and shown.
      var streams: MessageStreamStore
      /// The Mac's form; nil draws the iPhone's.
      var card: CardTranscript?
      /// The reader's own sends in this thread (`WorkspaceModel.ownSends`).
      var sent = 0
      /// The height of what is docked under the transcript (a request card, an error, the composer).
      var dock: CGFloat = 0
      /// The pages of history still on the Mac.
      var older: OlderHistory?
      /// A "Show in Transcript", and what became of each one.
      var reveal: TranscriptReveal?
      var outcomes: [RevealOutcome] = []
      /// Who else is told, as the model is in the app.
      @ObservationIgnored var answer: (TranscriptReveal, RevealOutcome) -> Void = { _, _ in }
      /// A ticker was given: the view then keeps Reduce Motion off, whatever the machine's setting.
      let isPaced: Bool
      /// Immediate reveal unless a ticker is given: then the reveal is paced and the test fires it.
      init(_ detail: ThreadDetail, ticker: ManualTicker? = nil) {
        self.detail = detail
        isPaced = ticker != nil
        streams =
          ticker.map { ticker in MessageStreamStore(pacing: .paced, makeTicker: { ticker }) }
          ?? MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })
      }

      /// The reply `native` streams and shows `text`, as `detail.liveText[native] = text` did: a fresh
      /// stream, so a text that does not extend the last one replaces it.
      func live(_ native: String, _ text: String) {
        streams.reset()
        streams.append(text, to: native)
      }
    }

    private struct HostView: View {
      let host: Host
      let folds: TranscriptFolds
      var body: some View {
        VStack(spacing: 0) {
          TranscriptView(
            detail: host.detail, streams: host.streams, sent: host.sent, reveal: host.reveal,
            revealed: { request, outcome in
              host.outcomes.append(outcome)
              host.answer(request, outcome)
            }, older: host.older, folds: folds, card: host.card)
          Color.clear.frame(height: host.dock)
        }
        // GitHub's Macs have Reduce Motion on, which would reveal at once.
        .transformEnvironment(\._accessibilityReduceMotion) { if host.isPaced { $0 = false } }
      }
    }

    /// The window, the scroll view AppKit made for the transcript's `ScrollView`, and its clip view's
    /// origin (the document view is flipped: y grows downward from the transcript's top).
    @MainActor final class Hosted {
      let host: Host
      let folds: TranscriptFolds
      private let root: NSView
      private let window: NSWindow
      let scroll: NSScrollView

      init(
        _ detail: ThreadDetail, live: [String: String] = [:], ticker: ManualTicker? = nil,
        initialRows: Int = DenseTranscript.page, card: CardTranscript? = nil
      ) throws {
        host = Host(detail, ticker: ticker)
        host.card = card
        for (native, text) in live { host.streams.append(text, to: native) }
        folds = TranscriptFolds(initialRows: initialRows)
        let snapshot = SnapshotWindow(
          rootView: HostView(host: host, folds: folds).frame(width: 720, height: 480),
          untitled: true, size: CGSize(width: 720, height: 480), simulatesVisibleWindow: true)
        root = snapshot.host
        window = snapshot.window
        root.layoutSubtreeIfNeeded()
        scroll = try #require(Self.scrollView(in: root), "no NSScrollView under the hosting view")
        #expect(scroll.documentView?.isFlipped == true)
      }

      private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
          if let found = scrollView(in: subview) { return found }
        }
        return nil
      }

      func close() { window.close() }

      /// Covers the window, or uncovers it, and has AppKit's notification say so.
      func cover(_ covered: Bool) {
        guard let background = window as? BackgroundWindow else {
          Issue.record("the window cannot be covered")
          return
        }
        background.simulatesCoveredWindow = covered
        NotificationCenter.default.post(
          name: NSWindow.didChangeOcclusionStateNotification, object: background)
      }

      /// One turn of the main queue and no layout pass: what the notification set going has arrived.
      func heard() async {
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
          DispatchQueue.main.async { turn.resume() }
        }
      }

      var origin: CGFloat { scroll.contentView.bounds.origin.y }
      var documentHeight: CGFloat { scroll.documentView?.frame.height ?? 0 }
      var viewportHeight: CGFloat { scroll.contentView.bounds.height }
      /// From the viewport's bottom edge to the document's.
      var below: CGFloat { documentHeight - (origin + viewportHeight) }
      /// The end marker is in view: following the stream (`scrollTo("bottom")`) puts the 1 pt marker at
      /// the viewport's bottom edge, leaving the transcript's bottom padding below it; a reader's scroll
      /// to the end leaves nothing below.
      var atEnd: Bool { below >= -0.5 && below <= LLA.Metrics.margin + 1.5 }
      /// Nothing at all below the viewport.
      var atDocumentEnd: Bool { abs(below) <= 0.5 }

      /// One layout pass alone: the view sees a change, and no waiting task gets its turn.
      func layout() { root.layoutSubtreeIfNeeded() }

      /// Layout passes alone, ten at most, until `condition` holds: SwiftUI may take more than one to see a change.
      /// False when it never did.
      func layoutBrings(_ condition: () -> Bool) -> Bool {
        for _ in 0..<10 {
          if condition() { return true }
          layout()
        }
        return condition()
      }

      /// One layout pass and one turn of the main run loop.
      private func pass() async {
        root.layoutSubtreeIfNeeded()
        turnRunLoop()
        await Task.yield()
      }

      /// Synchronous by design: `RunLoop.run` is unavailable from async code.
      private func turnRunLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }

      /// Returns once `condition` holds after a pass. No clock decides the outcome: the timeout only
      /// ends a test that would otherwise hang.
      func until(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition() {
          guard ContinuousClock.now < deadline else {
            throw WorkspaceError(.internalError, "timed out waiting for \(what)")
          }
          await pass()
        }
      }

      /// Returns once the origin and the document's height have not moved for ten passes in a row: the
      /// transcript has laid out what it shows and nothing is left to scroll.
      func settle() async throws {
        var last = (origin, documentHeight)
        var still = 0
        try await until("the transcript to settle") {
          let now = (origin, documentHeight)
          still = abs(now.0 - last.0) < 0.01 && abs(now.1 - last.1) < 0.01 ? still + 1 : 0
          last = now
          return still >= 10
        }
      }

      /// How far a reader's scroll to the end moves the view from where it is: at most the bottom padding
      /// when the end marker is already in view. Read when the document's height may still be estimated.
      func distanceToEnd() async throws -> CGFloat {
        let from = origin
        try await scrollToEnd()
        return origin - from
      }

      /// Moves the clip view as a reader's scroll would, and lets the transcript see it.
      func scroll(to y: CGFloat) async throws {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, y)))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle()
      }

      /// The accessibility frames, in screen coordinates (y grows upward), of the elements under the
      /// transcript that `match` picks. The tree is read with the enhanced interface on, as a screen reader
      /// has it, and the setting is put back.
      func frames(_ match: (HostedScreen.Element) -> Bool) -> [CGRect] {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let old = NSApplication.shared.accessibilityAttributeValue(enhanced)
        NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApplication.shared.accessibilitySetValue(old ?? false, forAttribute: enhanced) }
        var found: [CGRect] = []
        func walk(_ element: HostedScreen.Element) {
          if match(element), let frame = element.frame { found.append(frame) }
          element.children.forEach(walk)
        }
        walk(HostedScreen.Element(object: root))
        return found
      }

      /// Presses the first element under the transcript that `match` picks, with the tree read as
      /// `frames` reads it. False when there is none.
      func press(_ match: (HostedScreen.Element) -> Bool) -> Bool {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let old = NSApplication.shared.accessibilityAttributeValue(enhanced)
        NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApplication.shared.accessibilitySetValue(old ?? false, forAttribute: enhanced) }
        func find(_ element: HostedScreen.Element) -> HostedScreen.Element? {
          if match(element) { return element }
          for child in element.children {
            if let found = find(child) { return found }
          }
          return nil
        }
        guard let found = find(HostedScreen.Element(object: root)) else { return false }
        return found.object.accessibilityPerformPress?() ?? false
      }

      /// Written when the transcript was a lazy stack, whose end moved as it was reached; kept as it is.
      func scrollToEnd() async throws {
        try await settle()
        try await until("the end") {
          if atDocumentEnd { return true }
          scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, documentHeight - viewportHeight)))
          scroll.reflectScrolledClipView(scroll.contentView)
          return false
        }
        try await settle()
        #expect(atDocumentEnd, "below the viewport: \(below)")
      }
    }

    // MARK: older history on the Mac

    /// Ended turns by number, each of four steps.
    private func turns(_ numbers: ClosedRange<Int>) -> ThreadDetail {
      ThreadDetail(
        thread: conversation(), turns: numbers.map { turn($0) },
        items: numbers.flatMap { endedTurn($0, from: $0 * 10) }, requests: [])
    }

    /// A transcript of `shown` whose Mac holds the turns before it, `size` to a page. `asked` counts the
    /// pages asked for.
    private func olderPages(
      _ shown: ClosedRange<Int>, size: Int, asked: @escaping @MainActor () -> Void
    ) throws -> Hosted {
      let view = try Hosted(turns(shown))
      let host = view.host
      var first = shown.lowerBound
      func offer() {
        guard first > 1 else { return host.older = nil }
        host.older = OlderHistory(isLoading: false) {
          asked()
          host.older?.isLoading = true
          await Task.yield()
          first = max(1, first - size)
          host.detail = turns(first...shown.upperBound)
          offer()
          return true
        }
      }
      offer()
      return view
    }

    /// Longer than the row's own wait before it asks.
    private func rest(_ view: Hosted) async throws {
      let end = ContinuousClock.now + .milliseconds(700)
      try await view.until("the rest") { ContinuousClock.now >= end }
      try await view.settle()
    }

    @Test func reachingTheTopAsksForOneOlderPageAndKeepsTheReadersPlace() async throws {
      var asked = 0
      let view = try olderPages(41...59, size: 20) { asked += 1 }
      defer { view.close() }
      try await view.settle()
      try await rest(view)
      #expect(asked == 0 && view.atEnd, "opening at the end asked for \(asked)")

      // Scrolling waits for layout to settle. On a busy Mac the older page
      // can arrive during that wait, so measure the original height first.
      let height = view.documentHeight
      try await view.scroll(to: 0)
      try await view.until("the older page") { asked == 1 && view.documentHeight > height + 100 }
      try await rest(view)
      #expect(asked == 1, "asked for \(asked)")
      // The older turns are above; what stood at the top of the view still does.
      #expect(view.origin > 100, "at \(view.origin)")
      #expect(!view.atEnd)
    }

    @Test func aTranscriptTooShortToScrollAsksUntilItFills() async throws {
      var asked = 0
      let view = try olderPages(59...59, size: 1) { asked += 1 }
      defer { view.close() }
      try await view.until("the view is full") { view.documentHeight > view.viewportHeight }
      let filled = asked
      try await rest(view)
      #expect(asked >= 1 && asked <= filled + 1 && asked < 58, "asked for \(asked)")
      #expect(view.atEnd && !view.folds.holds)
    }

    // MARK: opening a turn

    @Test func openingATurnLeavesItsLineWhereItWas() async throws {
      let view = try Hosted(twelveTurns())
      defer { view.close() }
      try await view.scrollToEnd()
      let origin = view.origin
      let closed = view.documentHeight

      view.folds.toggle("t12")
      try await view.until("the turn's steps are drawn") { view.documentHeight > closed + 1 }
      try await view.settle()
      #expect(abs(view.origin - origin) <= 0.5, "moved by \(view.origin - origin)")
      #expect(view.documentHeight > closed)

      let open = view.documentHeight
      view.folds.toggle("t12")
      try await view.until("the turn's steps are gone") { view.documentHeight < open - 1 }
      try await view.settle()
      #expect(abs(view.origin - origin) <= 0.5 || view.atDocumentEnd, "moved by \(view.origin - origin)")
    }

    /// Opening a step in a thread taller than the window holds the view, and the output is drawn under
    /// the pressed row without moving it: the view's top edge stays, and so does everything above the
    /// row's own bottom edge.
    @Test func openingAStepLeavesItsRowWhereItWas() async throws {
      let view = try Hosted(twelveTurns())
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      view.folds.toggle("t10")
      try await view.settle()
      view.folds.release()
      #expect(!view.folds.holds)
      let origin = view.origin
      let closed = view.documentHeight
      func pressed() -> [CGRect] {
        view.frames { $0.identifier == "step-row" && ($0.label ?? "").hasSuffix("--filter s10-2") }
      }
      let before = try #require(pressed().first, "the pressed row is not in view")
      #expect(view.frames { $0.identifier == "step-output" }.isEmpty)

      view.folds.toggle("s10-2")
      #expect(view.folds.holds)
      try await view.until("the step's output is drawn") { view.documentHeight > closed + 1 }
      try await view.settle()
      #expect(abs(view.origin - origin) <= 0.5, "moved by \(view.origin - origin)")
      #expect(view.folds.open == ["t10", "s10-2"])
      // The row's own top edge (maxY: screen coordinates grow upward) is where it was, and the output
      // stands under the row's bottom edge.
      let after = try #require(pressed().first, "the pressed row is gone from view")
      #expect(abs(after.maxY - before.maxY) <= 0.5, "the row moved by \(after.maxY - before.maxY)")
      let output = try #require(view.frames { $0.identifier == "step-output" }.first, "no output drawn")
      #expect(
        output.maxY <= after.minY + 0.5,
        "the output's top \(output.maxY) is above the row's bottom \(after.minY)")
    }

    /// "Show all" on an output at the end of the thread holds the view, as every toggle does: the lines
    /// are drawn under the step's row, which stays where it was, rather than pushing it up.
    @Test func showingAllOfAnOutputHoldsTheView() async throws {
      var detail = twelveTurns()
      let index = try #require(detail.items.firstIndex { $0.id == "s12-4" })
      detail.items[index] = item(
        "s12-4", turn: "t12", role: .tool, type: "commandExecution", sequence: 124,
        payload: [
          "command": "swift test --filter s12-4", "status": "completed",
          "aggregatedOutput": .string((1...25).map { "line \($0)" }.joined(separator: "\n")),
        ])
      let view = try Hosted(detail)
      defer { view.close() }
      view.folds.toggle("t12")
      view.folds.toggle("s12-4")
      try await view.settle()
      try await view.scrollToEnd()
      view.folds.release()
      try await view.settle()
      #expect(!view.folds.holds)
      #expect(view.atEnd || view.atDocumentEnd)
      func pressed() -> [CGRect] {
        view.frames { $0.identifier == "step-row" && ($0.label ?? "").hasSuffix("--filter s12-4") }
      }
      let before = try #require(pressed().first, "the step's row is not in view")
      let closed = view.documentHeight

      #expect(view.press { $0.role == .button && $0.label == "Show all 25 lines" })
      #expect(view.folds.holds)
      try await view.until("all the lines are drawn") { view.documentHeight > closed + 1 }
      try await view.settle()
      let after = try #require(pressed().first, "the step's row is gone from view")
      #expect(abs(after.maxY - before.maxY) <= 0.5, "the row moved by \(after.maxY - before.maxY)")
    }

    /// Twelve ended turns whose tenth turn's second step is a sub-agent's call with two children and
    /// its own result.
    private func twelveTurnsWithAnAgent() -> ThreadDetail {
      var detail = twelveTurns()
      guard let index = detail.items.firstIndex(where: { $0.id == "s10-2" }) else { return detail }
      detail.items[index] = item(
        "s10-2", turn: "t10", role: .tool, type: "toolUse", sequence: 102, native: "n-s10-2",
        payload: [
          "name": "Agent", "status": "completed", "output": "Three files.",
          "input": ["description": "Count Swift files in src", "prompt": "Count them."],
        ])
      for (offset, id) in ["c10-1", "c10-2"].enumerated() {
        detail.items.append(
          item(
            id, turn: "t10", role: .tool, type: "commandExecution", sequence: 106 + offset,
            payload: [
              "command": .string("ls --filter \(id)"), "status": "completed",
              "parentNativeItemId": "n-s10-2",
            ]))
      }
      return detail
    }

    /// Opening a sub-agent inside an opened turn holds the view like any step, leaves its row where it
    /// was, and draws its children one level further in than its own row, then its own result.
    @Test func openingAnAgentIndentsItsChildrenOneLevel() async throws {
      let view = try Hosted(twelveTurnsWithAnAgent())
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      view.folds.toggle("t10")
      try await view.settle()
      view.folds.release()
      let origin = view.origin
      let closed = view.documentHeight
      func rows(_ suffix: String) -> [CGRect] {
        view.frames { $0.identifier == "step-row" && ($0.label ?? "").hasSuffix(suffix) }
      }
      let before = try #require(
        rows("Count Swift files in src · 2 steps").first, "the agent row is not in view")
      #expect(rows("--filter c10-1").isEmpty)

      view.folds.toggle("s10-2")
      #expect(view.folds.holds)
      try await view.until("the agent's steps are drawn") { view.documentHeight > closed + 1 }
      try await view.settle()
      #expect(abs(view.origin - origin) <= 0.5, "moved by \(view.origin - origin)")
      let agent = try #require(rows("Count Swift files in src · 2 steps").first, "the agent row is gone")
      #expect(abs(agent.maxY - before.maxY) <= 0.5, "the row moved by \(agent.maxY - before.maxY)")
      let first = try #require(rows("--filter c10-1").first, "the first child is not drawn")
      let last = try #require(rows("--filter c10-2").first, "the second child is not drawn")
      #expect(abs(first.minX - agent.minX - StepRowView.level) <= 0.5, "\(first.minX) \(agent.minX)")
      #expect(abs(last.minX - first.minX) <= 0.5)
      // The children stand under the agent's row, and its own result under the last of them.
      #expect(first.maxY <= agent.minY + 0.5)
      let output = try #require(view.frames { $0.identifier == "step-output" }.first, "no result drawn")
      #expect(
        output.maxY <= last.minY + 0.5, "the result's top \(output.maxY), the child's bottom \(last.minY)")
    }

    @Test func aStreamDoesNotMoveAnOpenedTurn() async throws {
      let view = try Hosted(twelveAndARunningTurn(), live: Self.starting)
      defer { view.close() }
      try await view.scrollToEnd()
      // Reading back a little, where the tenth turn is.
      try await view.scroll(to: view.origin - 300)
      let origin = view.origin

      view.folds.toggle("t10")
      try await view.settle()
      #expect(view.folds.holds)
      #expect(abs(view.origin - origin) <= 0.5, "opening moved it by \(view.origin - origin)")

      let height = view.documentHeight
      view.host.live("n13", lines(20))
      view.host.detail.items.append(step("s13-1", turn: "t13", sequence: 132, status: "inProgress"))
      try await view.until("the reply grows") { view.documentHeight > height + 1 }
      try await view.settle()
      #expect(abs(view.origin - origin) <= 0.5, "the stream moved it by \(view.origin - origin)")
    }

    @Test func scrollingBackToTheEndFollowsTheStreamAgain() async throws {
      let view = try Hosted(twelveAndARunningTurn(), live: Self.starting)
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      view.folds.toggle("t10")
      try await view.settle()
      view.host.live("n13", lines(10))
      try await view.settle()
      #expect(view.folds.holds)

      try await view.scrollToEnd()
      try await view.until("the hold is released") { !view.folds.holds }
      let height = view.documentHeight
      view.host.live("n13", lines(30))
      try await view.until("the reply grows") { view.documentHeight > height + 1 }
      try await view.settle()
      #expect(view.atEnd, "below the viewport: \(view.below)")
      #expect(!view.folds.holds)
    }

    @Test func aTurnEndingDoesNotMoveAnOpenedTurn() async throws {
      var detail = twelveTurns()
      detail.turns.append(turn(13, .running))
      detail.items += [
        user("u13", turn: "t13", sequence: 130),
        message("m13-1", turn: "t13", sequence: 131, text: "Looking at the build first."),
        step("s13-1", turn: "t13", sequence: 132),
        message("a13", turn: "t13", sequence: 133, native: "n13", text: ""),
      ]
      let view = try Hosted(detail, live: ["n13": lines(4)])
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      view.folds.toggle("t10")
      try await view.settle()
      #expect(view.folds.holds)
      let origin = view.origin
      let height = view.documentHeight

      var ended = view.host.detail
      if let index = ended.items.firstIndex(where: { $0.id == "a13" }) {
        ended.items[index].payload = .object(["text": .string(lines(4))])
      }
      ended.turns[ended.turns.count - 1] = turn(13)
      view.host.streams.turnFinished()
      view.host.detail = ended
      try await view.until("the interim message folds") { view.documentHeight < height - 1 }
      try await view.settle()
      #expect(view.folds.holds)
      #expect(abs(view.origin - origin) <= 0.5, "the turn's end moved it by \(view.origin - origin)")
    }

    @Test func anotherThreadShownWhileHeldOpensAtItsEnd() async throws {
      let view = try Hosted(twelveTurns())
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      view.folds.toggle("t10")
      try await view.settle()
      #expect(view.folds.holds)

      // Another long thread with as many items and turns, so no count changes with the switch.
      var other = twelveTurns()
      other.thread.id = "other"
      other.turns = other.turns.map { turn in
        var copy = turn
        copy.id = "o-\(turn.id)"
        copy.threadId = "other"
        return copy
      }
      other.items = other.items.map { item in
        var copy = item
        copy.id = "o-\(item.id)"
        copy.threadId = "other"
        copy.turnId = item.turnId.map { "o-\($0)" }
        return copy
      }
      view.host.detail = other
      try await view.until("the turn is closed") { view.folds.open.isEmpty }
      try await view.settle()
      #expect(!view.folds.holds)
      // The document's height is still the lazy stack's estimate for rows of the old thread it has not
      // laid out again, so the end is found by going there, as a reader would.
      let short = try await view.distanceToEnd()
      #expect(short >= -0.5 && short <= LLA.Metrics.margin + 1.5, "short of the end by \(short)")
    }

    @Test func sendingAMessageReleasesTheHold() async throws {
      let view = try Hosted(twelveTurns())
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      view.folds.toggle("t10")
      try await view.settle()
      #expect(view.folds.holds)

      let height = view.documentHeight
      view.host.sent += 1
      view.host.detail.turns.append(turn(13, .running))
      view.host.detail.items.append(user("u13", turn: "t13", sequence: 130))
      try await view.until("the message is drawn") { view.documentHeight > height + 1 }
      try await view.settle()
      #expect(!view.folds.holds)
      #expect(view.atEnd, "below the viewport: \(view.below)")
    }

    /// A turn the reader did not send from this app (another device, the CLI) is drawn at the end and
    /// leaves them where they were reading (D-254).
    @Test func aTurnFromAnotherDeviceDoesNotMoveAReaderWhoScrolledBack() async throws {
      let view = try Hosted(twelveTurns())
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      try await view.settle()
      #expect(view.folds.holds)
      let origin = view.origin

      let height = view.documentHeight
      view.host.detail.turns.append(turn(13, .running))
      view.host.detail.items.append(user("u13", turn: "t13", sequence: 130))
      try await view.until("the message is drawn") { view.documentHeight > height + 1 }
      try await view.settle()
      #expect(view.folds.holds)
      #expect(abs(view.origin - origin) <= 0.5, "moved by \(view.origin - origin)")
    }

    /// A request card, an error or a taller draft takes height from the transcript: a reader at the end
    /// still sees the end.
    @Test func theEndStaysInViewWhenTheDockGrows() async throws {
      let view = try Hosted(twelveTurns())
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.settle()
      #expect(view.atEnd)
      let viewport = view.viewportHeight

      view.host.dock = 160
      try await view.until("the transcript is shorter") { view.viewportHeight < viewport - 100 }
      try await view.settle()
      #expect(view.atEnd, "below the viewport: \(view.below)")
      #expect(!view.folds.holds)
    }

    /// A reader who scrolled back is reading: the dock growing does not take them to the end.
    @Test func aGrowingDockLeavesAReaderWhoScrolledBack() async throws {
      let view = try Hosted(twelveTurns())
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      try await view.settle()
      #expect(view.folds.holds)
      let origin = view.origin
      let viewport = view.viewportHeight

      view.host.dock = 160
      try await view.until("the transcript is shorter") { view.viewportHeight < viewport - 100 }
      try await view.settle()
      #expect(view.folds.holds)
      #expect(abs(view.origin - origin) <= 0.5, "moved by \(view.origin - origin)")
    }

    @Test func aShortThreadStillFollowsItsStream() async throws {
      var detail = ThreadDetail(thread: conversation(), turns: [turn(1, .running)], items: [], requests: [])
      detail.items =
        [user("u1", turn: "t1", sequence: 1)]
        + (1...4).map { step("s1-\($0)", turn: "t1", sequence: 1 + $0) }
        + [message("a1", turn: "t1", sequence: 6, native: "n1", text: "")]
      let view = try Hosted(detail, live: ["n1": "Starting."])
      defer { view.close() }
      try await view.settle()

      let closed = view.documentHeight
      view.folds.toggle("t1")
      try await view.until("the turn's steps are drawn") { view.documentHeight > closed + 1 }
      try await view.settle()
      #expect(view.documentHeight <= view.viewportHeight + 0.5, "the open turn should still fit")
      #expect(!view.folds.holds)

      view.host.live("n1", lines(60))
      try await view.until("the reply outgrows the window") {
        view.documentHeight > view.viewportHeight * 2
      }
      try await view.settle()
      #expect(view.atEnd, "below the viewport: \(view.below)")
    }

    @Test func theAnswerStaysPutWhenItsTurnEnds() async throws {
      var detail = twelveTurns()
      detail.turns.append(turn(13, .running))
      detail.items += [
        user("u13", turn: "t13", sequence: 130),
        message("m13-1", turn: "t13", sequence: 131, text: "Looking at the build first."),
        step("s13-1", turn: "t13", sequence: 132),
        message("m13-2", turn: "t13", sequence: 133, text: "The test target fails to link."),
        step("s13-2", turn: "t13", sequence: 134),
        message("m13-3", turn: "t13", sequence: 135, text: "Fixed the link; running the tests again."),
        step("s13-3", turn: "t13", sequence: 136),
        message("a13", turn: "t13", sequence: 137, native: "n13", text: ""),
      ]
      let view = try Hosted(detail, live: ["n13": "Starting."])
      defer { view.close() }
      try await view.scrollToEnd()
      // The view follows the stream, as it does while a reply arrives.
      let streaming = view.documentHeight
      view.host.live("n13", lines(4))
      try await view.until("the reply grows") { view.documentHeight > streaming + 1 }
      try await view.settle()
      #expect(view.atEnd, "below the viewport: \(view.below)")
      // The answer is the last row: from its bottom edge to the document's end is the transcript's
      // bottom padding and end marker, whatever is folded above it.
      let below = view.below
      let height = view.documentHeight

      var ended = view.host.detail
      if let index = ended.items.firstIndex(where: { $0.id == "a13" }) {
        ended.items[index].payload = .object(["text": .string(lines(4))])
      }
      ended.turns[ended.turns.count - 1] = turn(13)
      view.host.streams.turnFinished()
      view.host.detail = ended
      try await view.until("the interim messages fold") { view.documentHeight < height - 1 }
      try await view.settle()
      #expect(abs(view.below - below) <= 0.5, "the answer moved by \(below - view.below)")
    }

    // MARK: a tall reply, and a long thread

    /// A thread whose first reply is several windows tall opens at its end, with the messages after
    /// the reply laid out. Run by itself too: a lazy stack passed this only after other tests had run.
    @Test func aThreadWithAVeryTallReplyOpensAtItsEnd() async throws {
      let detail = ThreadDetail(
        thread: conversation(), turns: [turn(1, .running)],
        items: [
          user("u1", turn: "t1", sequence: 1),
          message("m1", turn: "t1", sequence: 2, text: lines(120)),
          message("m2", turn: "t1", sequence: 3, text: "Run them like this."),
          message("m3", turn: "t1", sequence: 4, text: "End of the reading fixture."),
        ], requests: [])
      let view = try Hosted(detail)
      defer { view.close() }
      try await view.settle()
      #expect(view.documentHeight > 2_000, "the document is \(view.documentHeight) pt tall")
      #expect(view.atEnd || view.atDocumentEnd, "below the viewport: \(view.below)")
      #expect(!view.folds.holds)
    }

    /// A thread longer than a page draws its latest page and opens at its end; "Show earlier" draws
    /// a page more above and leaves the row that stood first where it was.
    @Test func aLongThreadDrawsItsLatestPageAndShowsEarlierInPlace() async throws {
      let turns = 120
      let detail = ThreadDetail(
        thread: conversation(), turns: (1...turns).map { turn($0) },
        items: (1...turns).flatMap { endedTurn($0, from: $0 * 10) }, requests: [])
      let all = DenseTranscript.entries(items: detail.items, turns: detail.turns, open: [])
      #expect(all.count == 360)
      let view = try Hosted(detail)
      defer { view.close() }
      try await view.settle()
      #expect(view.atEnd || view.atDocumentEnd, "below the viewport: \(view.below)")
      #expect(view.folds.shown == DenseTranscript.page)
      let page = view.documentHeight

      // Up to the top of what is drawn, as a reader looking for earlier messages.
      try await view.scroll(to: 0)
      #expect(view.folds.holds)
      let first = DenseTranscript.window(all, shown: DenseTranscript.page).entries.first?.id
      let fromEnd = view.documentHeight - view.origin
      view.folds.showEarlier(keeping: first)
      try await view.until("the earlier rows are drawn") { view.documentHeight > page * 1.5 }
      try await view.settle()
      #expect(view.folds.shown == 2 * DenseTranscript.page)
      #expect(view.folds.holds)
      // The row that stood first is still at the top of the view, under the button's row.
      let moved = (view.documentHeight - view.origin) - fromEnd
      #expect(abs(moved) <= LLA.Metrics.row + LLA.Space.l + LLA.Metrics.margin + 44, "it moved by \(moved)")
      #expect(view.origin > 1_000, "the view is at \(view.origin), not among the earlier rows' end")

      // Back to the end: the count stays as "Show earlier" left it, and the row kept at the top is let go of.
      try await view.scrollToEnd()
      try await view.until("the hold is released") { !view.folds.holds }
      try await view.settle()
      #expect(view.folds.kept == nil && view.folds.shown == 2 * DenseTranscript.page)
      #expect(view.atDocumentEnd, "below the viewport: \(view.below)")
    }

    // MARK: reading back (F14)

    /// A reader who scrolled back, with nothing opened, is left where they are while the reply streams
    /// and a step arrives; going back to the end follows the stream again.
    @Test func readingBackIsNotPulledToTheEndByTheStream() async throws {
      let view = try Hosted(twelveAndARunningTurn(), live: Self.starting)
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      let origin = view.origin

      let height = view.documentHeight
      view.host.live("n13", lines(20))
      view.host.detail.items.append(step("s13-1", turn: "t13", sequence: 132, status: "inProgress"))
      try await view.until("the reply grows") { view.documentHeight > height + 1 }
      try await view.settle()
      #expect(abs(view.origin - origin) <= 0.5, "the stream moved the reader by \(view.origin - origin)")

      try await view.scrollToEnd()
      let later = view.documentHeight
      view.host.live("n13", lines(40))
      try await view.until("the reply grows again") { view.documentHeight > later + 1 }
      try await view.settle()
      #expect(view.atEnd, "below the viewport: \(view.below)")
    }

    /// An ended turn whose reply is taller than most of the view.
    private func tallTurn(_ number: Int) -> [DisplayItem] {
      let id = "t\(number)"
      let from = number * 100
      return [
        user("u\(number)", turn: id, sequence: from), step("s\(number)", turn: id, sequence: from + 1),
        message(
          "a\(number)", turn: id, sequence: from + 2, text: "Turn \(number) is done.\n\n" + lines(12)),
      ]
    }

    /// A tab draws twelve rows. Those that arrive below a reader take none away above them.
    @Test func readingBackOnATabKeepsTheRowBeingReadInPlace() async throws {
      let detail = ThreadDetail(
        thread: conversation(), turns: (1...5).map { turn($0) } + [turn(6, .running)],
        items: (1...5).flatMap(tallTurn) + [
          user("u6", turn: "t6", sequence: 600), message("m6-0", turn: "t6", sequence: 601, text: "Looking."),
        ], requests: [])
      let view = try Hosted(detail, initialRows: DenseTranscript.tabPage)
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      #expect(view.folds.holds)
      func read() -> CGRect? { view.frames { ($0.label ?? "").hasPrefix("Turn 5 is done.") }.first }
      let before = try #require(read(), "the row being read is not drawn")

      let height = view.documentHeight
      view.host.detail.items += (1...6).map {
        message("m6-\($0)", turn: "t6", sequence: 601 + $0, text: "Still looking, \($0).")
      }
      try await view.until("the messages are drawn") { abs(view.documentHeight - height) > 1 }
      try await view.settle()
      let during = try #require(read(), "the row being read is gone")
      #expect(abs(during.maxY - before.maxY) <= 0.5, "the messages moved it by \(during.maxY - before.maxY)")

      let grown = view.documentHeight
      view.host.detail.turns[5] = turn(6)
      try await view.until("the messages fold") { abs(view.documentHeight - grown) > 1 }
      try await view.settle()
      let after = try #require(read(), "the row being read is gone")
      #expect(abs(after.maxY - before.maxY) <= 0.5, "the end moved it by \(after.maxY - before.maxY)")
    }

    /// A tab held while `count` messages arrive in the running turn, more than the hold draws.
    private func heldPast(_ count: Int) async throws -> Hosted {
      let detail = ThreadDetail(
        thread: conversation(), turns: (1...5).map { turn($0) } + [turn(6, .running)],
        items: (1...5).flatMap(tallTurn) + [user("u6", turn: "t6", sequence: 600)], requests: [])
      let view = try Hosted(detail, initialRows: DenseTranscript.tabPage)
      do {
        try await view.scrollToEnd()
        try await view.scroll(to: view.origin - 300)
        #expect(view.folds.holds)
        let height = view.documentHeight
        view.host.detail.items += (1...count).map {
          message("m\($0)", turn: "t6", sequence: 600 + $0, text: "Message number \($0).")
        }
        try await view.until("the messages are drawn") { view.documentHeight > height + 1 }
        try await view.settle()
      } catch {
        // The caller closes only what it was given.
        view.close()
        throw error
      }
      #expect(view.folds.holds && !view.folds.draws("m\(count)"), "the last one waits below")
      return view
    }

    private func isAtTheLast(_ view: Hosted, _ count: Int) async throws {
      try await view.until("the hold is released") { !view.folds.holds }
      try await view.settle()
      #expect(!view.folds.holds, "the release's own layout was taken for the reader going back")
      #expect(view.atEnd || view.atDocumentEnd, "below the viewport: \(view.below)")
      #expect(view.folds.draws("m\(count)") && view.folds.shown == DenseTranscript.heldLimit)
    }

    @Test func jumpToLatestAfterMoreThanTheLimitArrivedEndsAtTheEnd() async throws {
      let view = try await heldPast(400)
      defer { view.close() }
      #expect(view.press { $0.identifier == "jump-to-latest" })
      try await isAtTheLast(view, 400)
    }

    @Test func aSendAfterMoreThanTheLimitArrivedEndsAtTheEnd() async throws {
      let view = try await heldPast(400)
      defer { view.close() }
      view.host.sent += 1
      try await isAtTheLast(view, 400)
    }

    #if DEBUG
      /// A hold by itself draws no more rows.
      @Test func theRowsATabDrawsAreCounted() async throws {
        // The suite's thread id is shared, and the counts are by thread.
        var detail = twelveTurns()
        let id = UUID().uuidString
        detail.thread.id = id
        for index in detail.turns.indices { detail.turns[index].threadId = id }
        for index in detail.items.indices { detail.items[index].threadId = id }
        let view = try Hosted(detail, initialRows: DenseTranscript.tabPage)
        defer { view.close() }
        try await view.settle()
        let before = RenderWork.counts(of: id)
        view.folds.hold()
        try await view.settle()
        let after = RenderWork.counts(of: id)
        // SwiftUI may draw more than once: each time it is the twelve rows.
        let times = after[.projections, default: 0] - before[.projections, default: 0]
        #expect(times >= 1)
        #expect(after[.rowsDrawn, default: 0] - before[.rowsDrawn, default: 0] == 12 * times)
      }
    #endif

    /// The turn the reader was not following ends: the view stays where they are reading.
    @Test func readingBackIsNotPulledToTheEndWhenTheTurnEnds() async throws {
      let view = try Hosted(twelveAndARunningTurn(), live: Self.starting)
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      let origin = view.origin

      var ended = view.host.detail
      if let index = ended.items.firstIndex(where: { $0.id == "a13" }) {
        ended.items[index].payload = .object(["text": .string(lines(12))])
      }
      ended.turns[ended.turns.count - 1] = turn(13)
      let height = view.documentHeight
      view.host.streams.turnFinished()
      view.host.detail = ended
      try await view.until("the answer is drawn") { view.documentHeight > height + 1 }
      try await view.settle()
      #expect(abs(view.origin - origin) <= 0.5, "the turn's end moved the reader by \(view.origin - origin)")
    }

    // MARK: the cut, in the card's form

    /// The cut passes an opened turn's line while its steps are still drawn: they are the same rows, and one whose
    /// output was shown whole stays so.
    @Test func aStepKeepsItsStateAsItsLineGoesAboveTheCut() async throws {
      var items = endedTurn(1, from: 10)
      items[4] = item(
        "s1-4", turn: "t1", role: .tool, type: "commandExecution", sequence: 14,
        payload: [
          "command": "swift test --filter s1-4", "status": "completed",
          "aggregatedOutput": .string((1...25).map { "line \($0)" }.joined(separator: "\n")),
        ])
      // The opened turn's seven rows: the message, the reply, the line and four steps.
      let view = try Hosted(
        ThreadDetail(thread: conversation(), turns: [turn(1)], items: items, requests: []), initialRows: 7,
        card: CardTranscript(agent: "Codex"))
      defer { view.close() }
      func shows(_ control: String) -> Bool {
        !view.frames { $0.role == .button && $0.label == control }.isEmpty
      }
      try await view.settle()
      view.folds.toggle("t1")
      view.folds.toggle("s1-4")
      try await view.until("the step is open") { view.folds.draws("s1-4") }
      try await view.scrollToEnd()
      let cut = view.documentHeight
      #expect(view.press { $0.role == .button && $0.label == "Show all 25 lines" })
      try await view.until("all the lines are drawn") { view.documentHeight > cut + 1 }
      try await view.scrollToEnd()
      view.folds.release()
      try await view.settle()
      #expect(shows("Show fewer lines"))
      #expect(!view.folds.holds && view.folds.shown == 7 && view.folds.draws("steps-t1"))

      // Three rows more, and the first three are left out.
      view.host.detail.turns.append(turn(2))
      view.host.detail.items += endedTurn(2, from: 20)
      try await view.until("the next turn is drawn") { view.folds.draws("a2") }
      try await view.settle()
      #expect(!view.folds.draws("steps-t1") && view.folds.draws("s1-1") && view.folds.draws("s1-4"))
      #expect(shows("Show fewer lines") && !shows("Show all 25 lines"))
    }

    // MARK: Show in Transcript

    private func asks(_ item: String, _ serial: Int) -> TranscriptReveal {
      TranscriptReveal(threadId: Self.thread, itemId: item, serial: serial)
    }

    @Test func theNewestOfTwoRevealsWins() async throws {
      let view = try Hosted(twelveTurns())
      defer { view.close() }
      try await view.settle()
      // Nothing is awaited between the two, so the first jump is still on its way.
      view.host.reveal = asks("s1-1", 1)
      #expect(view.layoutBrings { view.folds.open.contains("t1") })
      view.host.reveal = asks("s2-1", 2)
      #expect(view.layoutBrings { view.folds.open.contains("t2") })
      try await view.until("both outcomes") { view.host.outcomes.count == 2 }
      try await view.settle()
      #expect(view.host.outcomes == [.superseded, .shown])
      let window = try #require(view.scroll.window)
      let viewport = window.convertToScreen(view.scroll.convert(view.scroll.bounds, to: nil))
      let row = try #require(
        view.frames { $0.identifier == "step-row" && ($0.label ?? "").hasSuffix("--filter s2-1") }.first)
      #expect(viewport.contains(row), "\(row) is not in \(viewport)")
    }

    @Test func aRequestIsAnsweredOnce() async throws {
      let view = try Hosted(twelveTurns())
      defer { view.close() }
      let request = asks("s1-1", 1)
      view.host.reveal = request
      try await view.until("the outcome") { view.host.outcomes == [.shown] }
      // An iPhone tab that is left and shown again has its request taken away and given back.
      view.host.reveal = nil
      try await view.settle()
      view.host.reveal = request
      try await view.settle()
      #expect(view.host.outcomes == [.shown])
      // The jump is over: a send has none to end.
      view.host.sent += 1
      try await view.until("the hold is released") { !view.folds.holds }
      try await view.settle()
      #expect(view.host.outcomes == [.shown])
    }

    /// The iPhone's pager drops a page that is no longer a neighbour and makes it again: the new view has taken
    /// nothing, and the model gives it no request that was answered.
    @Test(arguments: ["s1-1", "nope"])
    func aPageMadeAgainDoesNotAnswerAnOldRequest(_ step: String) async throws {
      let outcome: RevealOutcome = step == "nope" ? .missing : .shown
      let model = WorkspaceModel(transportProvider: { throw CancellationError() })
      var heard: [String] = []
      model.announce = { heard.append($0) }
      model.transcriptReveal = asks(step, 1)
      let first = try Hosted(twelveTurns())
      defer { first.close() }
      first.host.answer = { model.revealed($0, $1) }
      first.host.reveal = model.unansweredReveal
      try await first.until("the outcome") { !first.host.outcomes.isEmpty }
      #expect(first.host.outcomes == [outcome])
      let said = heard.count
      #expect(said == (outcome == .missing ? 1 : 0))

      let again = try Hosted(twelveTurns())
      defer { again.close() }
      again.host.answer = { model.revealed($0, $1) }
      try await again.settle()
      let origin = again.origin
      again.host.reveal = model.unansweredReveal
      try await again.settle()
      #expect(again.host.outcomes.isEmpty && !again.folds.holds && heard.count == said)
      #expect(abs(again.origin - origin) <= 0.5, "the old request moved it by \(again.origin - origin)")

      // A new request is taken there.
      model.transcriptReveal = asks("s2-1", 2)
      again.host.reveal = model.unansweredReveal
      try await again.until("the new outcome") { !again.host.outcomes.isEmpty }
      #expect(again.host.outcomes == [.shown])
    }

    /// `nope` is not in the thread. `plan` is, as a plan with no steps, which has no row.
    @Test(arguments: ["nope", "plan"])
    func aJumpToAStepWithNoRowSaysSoAndMovesNothing(_ step: String) async throws {
      var detail = twelveTurns()
      detail.items.append(item("plan", turn: "t12", role: .tool, type: TaskList.itemType, sequence: 126))
      let view = try Hosted(detail)
      defer { view.close() }
      try await view.settle()
      let origin = view.origin
      view.host.reveal = asks(step, 1)
      try await view.until("the outcome") { !view.host.outcomes.isEmpty }
      try await view.settle()
      let outcome: RevealOutcome = step == "nope" ? .missing : .notDrawn
      #expect(view.host.outcomes == [outcome] && !view.folds.holds)
      #expect(view.folds.open.isEmpty && view.folds.shown == DenseTranscript.page)
      #expect(abs(view.origin - origin) <= 0.5, "moved by \(view.origin - origin)")
    }

    /// `streams`: an iPhone tab that is left keeps its thread and trades its streams.
    enum Elsewhere: CaseIterable { case latest, send, thread, streams }

    /// "Jump to latest", a send, another thread or another tab ends a jump that has not come to its row.
    @Test(arguments: Elsewhere.allCases)
    func aJumpEndsWhenTheReaderGoesElsewhere(_ elsewhere: Elsewhere) async throws {
      let view = try Hosted(twelveTurns())
      defer { view.close() }
      try await view.settle()
      // Nothing is awaited from here to the last layout, so the jump is still on its way.
      view.host.reveal = asks("s1-1", 1)
      #expect(view.layoutBrings { view.folds.open.contains("t1") })
      switch elsewhere {
      // The jump holds the view, which brings the button.
      case .latest: #expect(view.layoutBrings { view.press { $0.identifier == "jump-to-latest" } })
      case .send: view.host.sent += 1
      case .thread: view.host.detail.thread.id = "other"
      case .streams:
        view.host.streams = MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })
      }
      view.layout()
      try await view.until("the outcome") { !view.host.outcomes.isEmpty }
      try await view.settle()
      #expect(view.host.outcomes == [.superseded] && !view.folds.holds)
    }

    // MARK: a paced reveal

    /// Waits for the transcript to register with the store as one that is seen. The view settles first: a
    /// store starts with the pacing it was made with, so before its transcript has registered `.paced` says
    /// nothing.
    private func paced(_ view: Hosted) async throws {
      try await view.settle()
      try await view.until("the reveal is paced") { view.host.streams.pacing == .paced }
    }

    /// Nobody reads a covered window: its reply is shown whole and its timer stops, with no layout pass, which
    /// a covered window may not get. Seen again, only what comes after is paced.
    @Test func aCoveredWindowIsNotPaced() async throws {
      let ticker = ManualTicker()
      let view = try Hosted(twelveAndARunningTurn(), ticker: ticker)
      defer { view.close() }
      try await paced(view)
      let first = lines(40)
      view.host.streams.append(first, to: "n13")
      #expect(ticker.running)
      view.cover(true)
      await view.heard()
      #expect(view.host.streams.stream(for: "n13")?.shown == first && !ticker.running)
      view.cover(false)
      try await paced(view)
      view.host.streams.append("\n\nAnd more.", to: "n13")
      #expect(view.host.streams.stream(for: "n13")?.shown == first && ticker.running)
    }

    /// A reader at the end stays there while a reply taller than the window is revealed tick by tick.
    @Test func aPinnedReaderStaysAtTheEndThroughAPacedReveal() async throws {
      let ticker = ManualTicker()
      let view = try Hosted(twelveAndARunningTurn(), ticker: ticker)
      defer { view.close() }
      try await view.scrollToEnd()
      try await paced(view)
      view.host.streams.append(lines(40), to: "n13")
      #expect(ticker.running)
      var ticks = 0
      while ticker.running {
        ticker.fire()
        ticks += 1
        try await view.settle()
        // Following rests the end marker at the viewport's bottom edge, with the bottom padding below
        // it: from there to the end is at most 8 pt.
        #expect(
          view.below >= -0.5 && view.below - LLA.Metrics.margin <= 8,
          "after tick \(ticks), below the viewport: \(view.below)")
      }
      #expect(view.documentHeight > view.viewportHeight * 2)
    }

    /// A reader who scrolled back is left where they are while a reply is revealed tick by tick.
    @Test func aHeldReaderIsNotMovedByAPacedReveal() async throws {
      let ticker = ManualTicker()
      let view = try Hosted(twelveAndARunningTurn(), ticker: ticker)
      defer { view.close() }
      try await view.scrollToEnd()
      try await view.scroll(to: view.origin - 300)
      #expect(view.folds.holds)
      let origin = view.origin
      let height = view.documentHeight
      try await paced(view)
      view.host.streams.append(lines(40), to: "n13")
      #expect(ticker.running)
      var ticks = 0
      while ticker.running {
        ticker.fire()
        ticks += 1
        try await view.settle()
        #expect(abs(view.origin - origin) <= 0.5, "tick \(ticks) moved the reader by \(view.origin - origin)")
      }
      #expect(view.documentHeight > height + 1)
    }

    @Test func withNothingToggledTheTranscriptFollowsItsStream() async throws {
      let view = try Hosted(twelveAndARunningTurn(), live: Self.starting)
      defer { view.close() }
      try await view.scrollToEnd()
      let height = view.documentHeight
      view.host.live("n13", lines(20))
      try await view.until("the reply grows") { view.documentHeight > height + 1 }
      try await view.settle()
      #expect(view.atEnd, "below the viewport: \(view.below)")
    }
  }
#endif
