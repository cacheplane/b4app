#if os(macOS) && DEBUG
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The most work one event may make of a thread on screen. First measured 2026-12-31 at 20 and 400 items,
  /// the key press at 20 only; the orders were read from the code. Whoever improves a number lowers it.
  enum TranscriptBudget {
    static let toolProjections = 1
    static let toolCards = 1
    static let toolOrders = 1
    static let flushProjections = 1
    static let flushCards = 1
    static let flushOrders = 1
    /// The spec's c3 allows a key none. A letter typed while a `Write` of 5,000 lines waits also measured 3, in the
    /// run below.
    static let keyPressDiffSplits = 3
    /// Layouts of the whole draft to find the Mac field's height, for a key. The spec's c2 allows 1: these are what
    /// a key costs today, measured once, 2027-01-02, on a GitHub-hosted Mac, run 53259646464. The same at 1,024
    /// and at 16,384 characters: 10 for a draft of one paragraph and 5 for one with a line break every 80.
    static let keyPressMeasures = 10
    static let keyPressMeasuresOfLines = 5
    /// The same for one reveal of a reply, with the draft unchanged. The spec allows none, and that run measured
    /// none over 51 reveals at each size.
    static let tickMeasures = 0
  }

  /// Prints a test's counts for whoever reads CI's log, at once and before the test judges them: the log is a
  /// pipe, where a line left in the buffer is lost in a crash and may be cut in two by another.
  func printCounts(_ line: String) {
    print(line)
    fflush(stdout)
  }

  /// How much of a hosted thread one event draws again: by count, never by the clock. Each workload is a
  /// thread of its own, so nothing else drawn in the process moves its counts.
  @Suite(.serialized) @MainActor struct TranscriptWorkTests {
    typealias Counts = [RenderWork.Kind: Int]
    /// 20 items and 400.
    nonisolated static let sizes = [4, 80]

    private func made(_ mix: TranscriptWorkload.Mix = .tools, turns: Int = 4) -> TranscriptWorkload {
      TranscriptWorkload(seed: 5, turns: turns, toolsPerTurn: 3, textLength: 200, mix: mix)
    }

    /// Runs `body` on the workload's thread, drawn and at rest. The quiet is longer than a card's first hold
    /// (1.35 s), whose end draws the card once more.
    private func hosted(
      _ workload: TranscriptWorkload, _ body: @MainActor (HostedScreen, WorkloadModel) async throws -> Void
    ) async throws {
      let live = try await WorkloadModel(workload)
      let screen = HostedScreen(
        // GitHub's Macs have Reduce Motion on, which would reveal at once, with no tick.
        ThreadCardViewTests.Live(model: live.model).environment(\._accessibilityReduceMotion, false),
        size: CGSize(width: 720, height: 700), simulatesVisibleWindow: true)
      defer { screen.close() }
      try await settled(screen, live, quiet: .seconds(2))
      try await body(screen, live)
      // An error on screen can build a second card.
      #expect(live.model.lastError == nil)
      await live.model.disconnect()
    }

    private func counts(_ live: WorkloadModel) -> Counts {
      RenderWork.counts(of: live.workload.detail.thread.id)
    }

    /// Returns once the thread is drawn, no read is out, and ten layout passes in a row, over at least
    /// `quiet`, have left the counts as they were.
    private func settled(
      _ screen: HostedScreen, _ live: WorkloadModel, quiet: Duration = .zero
    ) async throws {
      try await screen.until("the thread") {
        screen.has("composer") && screen.has("transcript") && live.isAtRest
      }
      var last = counts(live)
      var since = ContinuousClock.now
      var passes = 0
      try await screen.until("the counts to rest") {
        let now = counts(live)
        if now != last || !live.isAtRest {
          (last, since, passes) = (now, .now, 0)
          return false
        }
        passes += 1
        return passes >= 10 && ContinuousClock.now - since >= quiet
      }
    }

    /// What `change` and all that follows from it add to the counts.
    private func spent(
      _ screen: HostedScreen, _ live: WorkloadModel, _ change: @MainActor () async throws -> Void
    ) async throws -> Counts {
      let before = counts(live)
      try await change()
      try await settled(screen, live)
      return counts(live).merging(before) { $0 - $1 }
    }

    private func pass(_ screen: HostedScreen) async {
      screen.window.host.layoutSubtreeIfNeeded()
      await screen.passHalfAFrame()
      screen.window.host.layoutSubtreeIfNeeded()
    }

    private func editor(in view: NSView) -> ComposerNSTextView? {
      (view as? ComposerNSTextView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
    }

    /// Types `text` at the caret: it reaches the model by the editor's own change, as a key's letter does.
    private func press(_ text: String, in screen: HostedScreen) throws {
      let textView = try #require(editor(in: screen.window.host))
      textView.insertText(text, replacementRange: textView.selectedRange())
    }

    // MARK: a token

    /// The reply's first two deltas, which put the stream in place of the row's stored text, and the rest.
    private struct Reply {
      let native: String
      let opening: [AdapterEvent]
      let rest: [AdapterEvent]

      init(_ workload: TranscriptWorkload) throws {
        let deltas = workload.events.filter { $0.kind == .messageDelta }
        try #require(deltas.count == 24)
        native = try #require(deltas[0].nativeIds["itemId"])
        (opening, rest) = (Array(deltas.prefix(2)), Array(deltas.dropFirst(2)))
      }

      static func text(_ deltas: [AdapterEvent]) -> String {
        deltas.compactMap { $0.payload["delta"]?.stringValue }.joined()
      }
    }

    /// Streams `deltas`, a tick of the reveal and a layout pass after each.
    private func stream(
      _ deltas: [AdapterEvent], to native: String, _ screen: HostedScreen, _ live: WorkloadModel
    ) async throws {
      for delta in deltas {
        let stream = live.model.streams.stream(for: native)
        let received = (stream?.received ?? "") + Reply.text([delta])
        live.transport.emit(delta)
        try await screen.until("a token") {
          live.model.streams.stream(for: native)?.received == received
        }
        live.ticker.fire()
        await pass(screen)
      }
    }

    private func drain(_ screen: HostedScreen, _ live: WorkloadModel) async {
      while live.ticker.running {
        live.ticker.fire()
        await pass(screen)
      }
    }

    @Test(arguments: sizes) func aTokenReachesOneBlock(_ turns: Int) async throws {
      let workload = made(turns: turns)
      let reply = try Reply(workload)
      try await hosted(workload) { screen, live in
        try await stream(reply.opening, to: reply.native, screen, live)
        try await settled(screen, live)
        #expect(live.model.streams.pacing == .paced)

        let revision = live.model.streams.revision
        let spent = try await spent(screen, live) {
          try await stream(reply.rest, to: reply.native, screen, live)
          await drain(screen, live)
        }
        let reveals = live.model.streams.revision - revision
        let bodies = spent[.blockBodies, default: 0]
        #expect(spent[.projections, default: 0] == 0, "\(spent)")
        #expect(spent[.cards, default: 0] == 0, "\(spent)")
        #expect(spent[.orders, default: 0] == 0, "\(spent)")
        #expect(spent[.parses, default: 0] == 0, "\(spent)")
        #expect(reveals > 0)
        #expect(bodies > 0 && bodies <= reveals, "\(bodies) bodies for \(reveals) reveals")
        let shown = live.model.streams.stream(for: reply.native)?.shown
        #expect(shown == Reply.text(reply.opening + reply.rest))
      }
    }

    /// The words of the card's row at work, and the clock it ends with ("42 seconds", "1 hour 2 minutes"). Nil
    /// when the row is not there or has no clock.
    private func clock(in screen: HostedScreen) -> (words: Substring, time: Substring)? {
      guard let said = screen.label("card-doing"),
        let clock = said.firstMatch(of: #/\d+ (?:hour|minute|second)s?(?: \d+ (?:minute|second)s?)*$/#)
      else { return nil }
      return (said[..<clock.range.lowerBound], said[clock.range])
    }

    /// c2: a reply that grows does not measure a draft that does not.
    @Test(arguments: [0, 1_024, 16_384]) func aTickLeavesTheDraftUnmeasured(_ size: Int) async throws {
      let workload = made(turns: 4)
      let reply = try Reply(workload)
      try await hosted(workload) { screen, live in
        live.model.composerText = String((0..<size).map { at -> Character in at % 6 == 5 ? " " : "a" })
        try await settled(screen, live)
        try await stream(reply.opening, to: reply.native, screen, live)
        try await settled(screen, live)
        let textView = try #require(editor(in: screen.window.host))
        let coordinator = try #require(textView.delegate as? ComposerTextView.Coordinator)
        try #require(textView.string.count == size)
        // An immediate store reveals with no tick, and a zero would prove nothing.
        let paced = live.model.streams.pacing == .paced

        // `settled` watches the thread's counts alone, which the field's are not among. The deadlines only end
        // a test that would otherwise hang.
        var last = coordinator.measured
        var passes = 0
        let wait = ContinuousClock.now + .seconds(30)
        while passes < 10, ContinuousClock.now < wait {
          await pass(screen)
          let now = coordinator.measured
          passes = now == last ? passes + 1 : 0
          last = now
        }
        let rested = passes >= 10
        // The control: with no delta the field is not measured, though the card's clock is drawn twice. Only
        // another time beside the same words is a tick of the clock.
        var shown = clock(in: screen)
        var redraws = 0
        let deadline = ContinuousClock.now + .seconds(30)
        while redraws < 2, ContinuousClock.now < deadline {
          await pass(screen)
          guard let now = clock(in: screen) else { continue }
          if let shown, now.words == shown.words, now.time != shown.time { redraws += 1 }
          shown = now
        }
        let moved = coordinator.measured.calls - last.calls
        printCounts(
          "c2 tick \(size): control, \(moved) measures with no delta, \(redraws) redraws of the clock")

        let before = coordinator.measured
        let revision = live.model.streams.revision
        var (calls, characters, reveals) = (0, 0, 0)
        do {
          // A wait that times out still leaves its counts in the log.
          defer {
            calls = coordinator.measured.calls - before.calls
            characters = coordinator.measured.characters - before.characters
            reveals = live.model.streams.revision - revision
            var doubts: [String] = []
            if !paced { doubts.append("the reply was not paced") }
            if !rested { doubts.append("the field did not rest") }
            if redraws < 2 { doubts.append("the control saw no clock") }
            if moved > 0 { doubts.append("the control measured the field") }
            if reveals == 0 { doubts.append("nothing was revealed") }
            let doubt = doubts.isEmpty ? "" : "not judged (\(doubts.joined(separator: ", "))), "
            printCounts(
              "c2 tick \(size): \(doubt)\(calls) measures of \(characters) characters, \(reveals) reveals")
          }
          try await stream(reply.rest, to: reply.native, screen, live)
          await drain(screen, live)
          try await settled(screen, live)
        }
        #expect(paced)
        #expect(rested, "the field did not rest")
        #expect(redraws == 2, "the control saw no clock")
        #expect(moved == 0, "the control")
        #expect(reveals > 0)
        #expect(live.model.composerText.count == size)
        #expect(characters == calls * size, "a measure was not of the whole draft")
        #expect(
          calls <= TranscriptBudget.tickMeasures * reveals,
          "\(calls) measures in \(reveals) reveals at \(size)")

        // The zero was not a dead counter's.
        let untyped = coordinator.measured.calls
        try press("b", in: screen)
        try await settled(screen, live)
        #expect(coordinator.measured.calls > untyped)
      }
    }

    // MARK: a tool

    private func expectWithin(
      _ spent: Counts, turns: Int, projections most: Int, cards mostCards: Int, orders mostOrders: Int,
      _ location: SourceLocation = #_sourceLocation
    ) {
      let projections = spent[.projections, default: 0]
      let cards = spent[.cards, default: 0]
      let orders = spent[.orders, default: 0]
      #expect(projections > 0 && projections <= most, "\(spent)", sourceLocation: location)
      #expect(cards > 0 && cards <= mostCards, "\(spent)", sourceLocation: location)
      // The transcript and the card share it.
      #expect(orders > 0 && orders <= mostOrders, "\(spent)", sourceLocation: location)
      #expect(
        spent[.turnsLaidOut, default: 0] == turns * projections, "\(spent)", sourceLocation: location)
      // The page, and the 30 rows it may look back for a turn's start.
      #expect(spent[.rowsDrawn, default: 0] <= 180 * projections, "\(spent)", sourceLocation: location)
      #expect(spent[.parses, default: 0] == 0, "\(spent)", sourceLocation: location)
    }

    /// Emits a row's event and waits for the row in the open thread as the event has it.
    private func emit(_ event: AdapterEvent, _ screen: HostedScreen, _ live: WorkloadModel) async throws {
      let row = try #require(try event.payload["displayItem"]?.decode(DisplayItem.self))
      live.transport.emit(event)
      try await screen.until("the row") {
        live.model.detail?.items.contains { $0.id == row.id && $0.payload == row.payload } == true
      }
    }

    @Test(arguments: sizes) func aToolsStartIsWithinItsBudget(_ turns: Int) async throws {
      try await hosted(made(turns: turns)) { screen, live in
        let start = try #require(live.workload.events.first { $0.kind == .toolStarted })
        let spent = try await spent(screen, live) { try await emit(start, screen, live) }
        expectWithin(
          spent, turns: turns, projections: TranscriptBudget.toolProjections,
          cards: TranscriptBudget.toolCards, orders: TranscriptBudget.toolOrders)
      }
    }

    @Test(arguments: sizes) func liveOutputIsWithinItsBudget(_ turns: Int) async throws {
      try await hosted(made(turns: turns)) { screen, live in
        // The command's start, then what it has printed so far, three times.
        let events = live.workload.events.filter { $0.kind == .toolStarted }
        try #require(events.count == 4)
        try await emit(events[0], screen, live)
        try await settled(screen, live)
        let spent = try await spent(screen, live) { try await emit(events[1], screen, live) }
        expectWithin(
          spent, turns: turns, projections: TranscriptBudget.flushProjections,
          cards: TranscriptBudget.flushCards, orders: TranscriptBudget.flushOrders)
      }
    }

    // MARK: what must still be drawn

    @Test(arguments: sizes) func anEditInTheMiddleStillShows(_ turns: Int) async throws {
      try await hosted(made(turns: turns)) { screen, live in
        let text = "Edited in the middle."
        let id = "a\(turns - max(1, turns / 8))"
        var reply = try #require(live.workload.detail.items.first { $0.id == id })
        reply.payload = ["text": .string(text)]
        var event = try #require(live.workload.events.first { $0.kind == .messageCompleted })
        event.turnId = reply.turnId
        event.nativeIds["itemId"] = reply.nativeItemId
        event.payload = ["displayItem": try JSONValue(encoding: reply)]
        let spent = try await spent(screen, live) { try await emit(event, screen, live) }
        #expect(screen.elements.contains { $0.label?.contains(text) == true })
        #expect(spent[.parses, default: 0] == 1, "\(spent)")
        #expect(spent[.projections, default: 0] > 0, "\(spent)")
      }
    }

    // MARK: a request

    @Test func aKeyDoesNotProjectTheThread() async throws {
      try await hosted(made(.fileApproval)) { screen, live in
        try await screen.until("the answer to open") { screen.element("allow-once")?.enabled == true }
        // The first key also gives the field something to send.
        live.model.composerText = "a"
        try await settled(screen, live)
        // The card on screen is counted at all.
        #expect(counts(live)[.diffSplits, default: 0] > 0)
        let spent = try await spent(screen, live) { live.model.composerText = "ab" }
        #expect(spent[.projections, default: 0] == 0, "\(spent)")
        #expect(spent[.diffSplits, default: 0] <= TranscriptBudget.keyPressDiffSplits, "\(spent)")
        #expect(editor(in: screen.window.host)?.string == "ab")
      }
    }

    /// c3: Claude waits to write a file of 5,000 lines while the owner types. Each split is of the whole file. The
    /// spec's c3 allows a key none; the budget holds what one costs today.
    @Test func aKeySplitsAWaitingWriteWithinItsBudget() async throws {
      let workload = TranscriptWorkload(seed: 9, turns: 4, toolsPerTurn: 3, textLength: 40, mix: .tools)
      try await hosted(workload) { screen, live in
        var read = live.workload.detail
        let turn = try #require(read.turns.last)
        let file = (1...5_000).map { "line \($0)" }.joined(separator: "\n")
        let request = RuntimeRequest(
          id: "write", nativeRequestId: "n-write", threadId: read.thread.id, turnId: turn.id,
          adapterGeneration: 1, kind: .toolPermission,
          payload: [
            "answerable": true,
            "request": [
              "toolName": "Write", "input": ["file_path": "/tmp/long.txt", "content": .string(file)],
            ],
          ], createdAt: read.thread.updatedAt, updatedAt: read.thread.updatedAt)
        read.requests.append(request)
        live.transport.setRead(read)
        live.transport.emit(
          AdapterEvent(
            kind: .runtimeRequestOpened, connectionId: read.thread.connectionId, threadId: read.thread.id,
            turnId: turn.id, nativeIds: ["requestId": request.nativeRequestId], adapterGeneration: 1,
            payload: ["runtimeRequest": try JSONValue(encoding: request)]))
        try await screen.until("the answer to open") { screen.element("allow-once")?.enabled == true }
        // Longer than the card's hold, whose end draws the card again.
        try await settled(screen, live, quiet: .seconds(2))
        let opened = counts(live)[.diffSplits, default: 0]
        // The first key also gives the field something to send.
        try press("a", in: screen)
        try await settled(screen, live)

        var keys: [Counts] = []
        @MainActor func each(_ kind: RenderWork.Kind) -> [Int] { keys.map { $0[kind, default: 0] } }
        do {
          // A key that never comes to rest still leaves those before it in the log.
          defer {
            printCounts(
              "c3: \(each(.diffSplits)) splits a key, \(each(.projections)) projections, \(each(.cards)) cards, "
                + "\(each(.orders)) orders, \(opened) splits before the first key")
          }
          for key in ["b", "c", "d", "e"] {
            let spent = try await spent(screen, live) { try press(key, in: screen) }
            keys.append(spent)
          }
        }
        // The counter sees this request at all. `card-file`, below, says that the card drew it.
        #expect(opened > 0)
        #expect(each(.projections).allSatisfy { $0 == 0 }, "\(keys)")
        #expect(each(.cards).allSatisfy { $0 == 0 }, "\(keys)")
        #expect(each(.orders).allSatisfy { $0 == 0 }, "\(keys)")
        let splits = each(.diffSplits)
        let most = splits.max() ?? Int.max
        #expect(most <= TranscriptBudget.keyPressDiffSplits, "\(splits) splits a key, of 5,000 lines each")
        #expect(live.model.composerText == "abcde")
        // The label writes the number with the locale's separator.
        let said = screen.label("card-file")?.filter { $0.isNumber || $0.isLetter }
        #expect(said?.contains("5000added") == true)
      }
    }

    @Test func aPlanToApproveIsParsedOnce() async throws {
      try await hosted(made()) { screen, live in
        var read = live.workload.detail
        let turn = try #require(read.turns.last)
        let request = RuntimeRequest(
          id: "plan", nativeRequestId: "n-plan", threadId: read.thread.id, turnId: turn.id,
          adapterGeneration: 1, kind: .toolPermission,
          payload: [
            "answerable": true,
            "request": ["toolName": "ExitPlanMode", "input": ["plan": "1. Write it."]],
          ], createdAt: read.thread.updatedAt, updatedAt: read.thread.updatedAt)
        read.requests.append(request)
        live.transport.setRead(read)
        let spent = try await spent(screen, live) {
          live.transport.emit(
            AdapterEvent(
              kind: .runtimeRequestOpened, connectionId: read.thread.connectionId, threadId: read.thread.id,
              turnId: turn.id, nativeIds: ["requestId": request.nativeRequestId], adapterGeneration: 1,
              payload: ["runtimeRequest": try JSONValue(encoding: request)]))
          try await screen.until("the plan") { screen.has("card-plan") }
        }
        #expect(spent[.parses, default: 0] == 1, "\(spent)")
      }
    }
  }
#endif
