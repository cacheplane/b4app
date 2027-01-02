#if DEBUG
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  @Suite @MainActor struct TranscriptSignpostsTests {
    typealias F = CardFixture
    typealias Mark = TranscriptSignposts.Probe.Mark

    @Test func anIntervalEndsOnceWithItsValues() {
      let probe = TranscriptSignposts.Probe()
      TranscriptSignposts.$probe.withValue(probe) {
        let interval = TranscriptSignposts.begin("apply", .toolStarted)
        interval.end(3, 40)
        interval.end()
        TranscriptSignposts.event("turn-ended")
      }
      #expect(
        probe.marks == [
          Mark(phase: .began, name: "apply", kind: .toolStarted),
          Mark(phase: .ended, name: "apply", values: [3, 40]),
          Mark(phase: .event, name: "turn-ended"),
        ])
    }

    @Test func anEndCanHaveOneValueOrNone() {
      let probe = TranscriptSignposts.Probe()
      heard(by: probe) {
        TranscriptSignposts.begin("open").end()
        TranscriptSignposts.begin("card").end(1)
      }
      #expect(
        probe.marks == [
          Mark(phase: .began, name: "open"), Mark(phase: .ended, name: "open"),
          Mark(phase: .began, name: "card"), Mark(phase: .ended, name: "card", values: [1]),
        ])
    }

    /// A task begun under a probe is heard by it, and another suite's, which runs meanwhile, is not.
    @Test func aProbeHearsOnlyItsOwnTest() async {
      let probe = TranscriptSignposts.Probe()
      await TranscriptSignposts.$probe.withValue(probe) {
        TranscriptSignposts.begin("card").end(1)
        await Task { TranscriptSignposts.begin("card").end(2) }.value
        await Task.detached { @MainActor in TranscriptSignposts.begin("card").end(3) }.value
      }
      TranscriptSignposts.begin("card").end(4)
      #expect(ends("card", in: probe) == [[1], [2]])
    }

    /// Nothing the wrapper takes can hold a text. What it may take is listed, since a text has many types (`some
    /// StringProtocol`, a generic, a `URL`).
    @Test func theWrapperTakesNoText() throws {
      let sources = try SourceScan.code(in: "Sources/WorkspaceUI")
      let wrapper = try #require(sources["Sources/WorkspaceUI/TranscriptSignposts.swift"])
      // To the body's brace, so a signature over several lines is read whole.
      let pattern = #"\b(?:func|init|subscript)\b[^{]*"#
      let signatures = try SourceScan.matches(of: pattern, in: wrapper).map { $0[0] }
      #expect(signatures.count >= 3)
      let allowed: Set = ["StaticString", "EventKind?", "Int?", "OSSignpostIntervalState", "Mark"]
      for signature in signatures {
        // What follows each colon: a parameter's type, or a generic's bound.
        let types = try SourceScan.matches(of: #":\s*([^,=)]*[^,=)\s])"#, in: signature).map { $0[1] }
        #expect(!types.isEmpty && allowed.isSuperset(of: types), "\(signature)")
      }
      // Nor can one be set on it: only the tests' mark and probe have a variable that is not private.
      let variables = try SourceScan.matches(of: #"^(?!.*\bprivate\b).*\bvar\s+(\w+)"#, in: wrapper)
      #expect(variables.map { $0[1] } == ["phase", "name", "kind", "values", "probe"])
    }

    // MARK: - The model's marks

    /// On a signed-in connection the scripted Mac has, so the card has no trouble to show.
    private func thread(_ id: String) -> ConversationThread {
      var thread = PhoneFixture.thread(id, owner: nil)
      thread.connectionId = "claude-1"
      return thread
    }

    /// Two threads: `t1` with a turn at work, `t2` empty. Neither is open yet.
    private func model(
      _ transport: ScriptedTransport, turns: [Turn] = [F.turn()]
    ) async throws -> WorkspaceModel {
      let threads = [thread("t1"), thread("t2")]
      let connections = Phone.macConnections.map { connection in
        var connection = connection
        connection.authStatus = .authenticated
        return connection
      }
      let model = try await Phone.macModel(transport, threads: threads, connections: connections)
      model.refetchDelay = .seconds(60)
      transport.setRead(read(threads[0], turns: turns, items: F.numbered(F.working)))
      transport.setRead(read(threads[1]))
      return model
    }

    private func read(
      _ thread: ConversationThread, turns: [Turn] = [], items: [DisplayItem] = []
    ) -> ThreadRead.Result {
      ThreadRead.Result(thread: thread, turns: turns, items: items, requests: [])
    }

    private func event(
      _ kind: EventKind, turn: Turn? = nil, item: DisplayItem? = nil, delta: String? = nil
    ) throws -> AdapterEvent {
      var payload: [String: JSONValue] = [:]
      if let turn { payload["turn"] = try JSONValue(encoding: turn) }
      if let item { payload["displayItem"] = try JSONValue(encoding: item) }
      if let delta { payload["delta"] = .string(delta) }
      return AdapterEvent(
        kind: kind, connectionId: "claude-1", threadId: "t1", turnId: turn?.id,
        nativeIds: delta == nil ? [:] : ["itemId": "n-live"], payload: .object(payload))
    }

    private func ends(_ name: String, in probe: TranscriptSignposts.Probe) -> [[Int]] {
      probe.marks.filter { $0.phase == .ended && $0.name == name }.map(\.values)
    }

    private func count(_ phase: Mark.Phase, _ name: String, in probe: TranscriptSignposts.Probe) -> Int {
      probe.marks.count { $0.phase == phase && $0.name == name }
    }

    /// For work that does not suspend. Not async itself, so it takes the `withValue` that is not.
    private func heard(by probe: TranscriptSignposts.Probe, _ work: () throws -> Void) rethrows {
      try TranscriptSignposts.$probe.withValue(probe) { try work() }
    }

    @Test func openingAThreadMarksTheOpenAndTheReadInIt() async throws {
      let model = try await model(ScriptedTransport())
      let probe = TranscriptSignposts.Probe()
      await TranscriptSignposts.$probe.withValue(probe) { await model.openThread(id: "t1") }
      let items = F.working.count
      #expect(
        probe.marks == [
          Mark(phase: .began, name: "open"), Mark(phase: .began, name: "read"),
          Mark(phase: .ended, name: "read", values: [items]),
          Mark(phase: .ended, name: "open", values: [items]),
        ])
      await model.disconnect()
    }

    @Test func aReadThatFailsEndsBothWithNoValue() async throws {
      let transport = ScriptedTransport()
      let model = try await model(transport)
      transport.script(.threadRead, [.failure(WorkspaceError(.internalError, "No."))])
      let probe = TranscriptSignposts.Probe()
      await TranscriptSignposts.$probe.withValue(probe) { await model.openThread(id: "t1") }
      #expect(ends("read", in: probe) == [[]] && ends("open", in: probe) == [[]])
      await model.disconnect()
    }

    @Test func aLinkThatDropsDuringTheReadEndsBothWithNoValue() async throws {
      let transport = ScriptedTransport()
      let model = try await model(transport)
      transport.script(.threadRead, [.hold])
      let probe = TranscriptSignposts.Probe()
      try await TranscriptSignposts.$probe.withValue(probe) {
        let opening = Task { await model.openThread(id: "t1") }
        try await waitUntil("the read") { transport.heldCount(.threadRead) == 1 }
        #expect(ends("read", in: probe).isEmpty && ends("open", in: probe).isEmpty)
        await model.disconnect()
        await opening.value
      }
      #expect(model.detail == nil)
      #expect(ends("read", in: probe) == [[]] && ends("open", in: probe) == [[]])
    }

    @Test func anOpenOvertakenByAnotherStillEnds() async throws {
      let transport = ScriptedTransport()
      let model = try await model(transport)
      transport.script(.threadRead, [.hold])
      let late = try JSONValue(encoding: read(thread("t1"), items: F.numbered(F.working)))
      let probe = TranscriptSignposts.Probe()
      try await TranscriptSignposts.$probe.withValue(probe) {
        let first = Task { await model.openThread(id: "t1") }
        try await waitUntil("the first read") { transport.heldCount(.threadRead) == 1 }
        await model.openThread(id: "t2")
        #expect(transport.release(.threadRead, with: .result(late)))
        await first.value
      }
      #expect(model.detail?.thread.id == "t2")
      #expect(count(.began, "open", in: probe) == 2)
      #expect(ends("open", in: probe) == [[0], []])  // t2 is published first; t1 never is
      await model.disconnect()
    }

    @Test func aRereadOfTheOpenThreadIsMarkedAndAPeekIsNot() async throws {
      let transport = ScriptedTransport()
      // At rest, so the reread calls `streams.turnFinished()`, which is no turn's end.
      let model = try await model(transport, turns: [F.ended()])
      await model.openThread(id: "t1")
      model.refetchDelay = .zero
      let cases: [(String, [[Int]])] = [("t1", [[F.working.count]]), ("t2", [])]
      for (id, expected) in cases {
        let reads = transport.recorded(.threadRead).count
        let probe = TranscriptSignposts.Probe()
        try await TranscriptSignposts.$probe.withValue(probe) {
          try model.apply(.threadUpdated(thread(id)))
          await model.refetchTasks[id]?.value
        }
        #expect(transport.recorded(.threadRead).count == reads + 1)
        #expect(ends("read", in: probe) == expected)
        #expect(count(.began, "open", in: probe) == 0)
        #expect(count(.event, "turn-ended", in: probe) == 0)
      }
      await model.disconnect()
    }

    @Test func anEventAppliedToTheThreadOnScreenIsMarkedButNotAToken() async throws {
      let model = try await model(ScriptedTransport())
      await model.openThread(id: "t1")
      let probe = TranscriptSignposts.Probe()
      try heard(by: probe) {
        for index in 0..<50 { model.apply(try event(.messageDelta, delta: "word\(index) ")) }
        #expect(count(.began, "apply", in: probe) == 0)
        model.apply(try event(.toolStarted, item: F.runs("c9", status: "inProgress")))
      }
      #expect(
        probe.marks.filter { $0.name == "apply" } == [
          Mark(phase: .began, name: "apply", kind: .toolStarted), Mark(phase: .ended, name: "apply"),
        ])
      #expect(model.detail?.items.contains { $0.id == "c9" } == true)
      await model.disconnect()
    }

    @Test func onlyATurnsOwnEndIsMarkedAsOne() async throws {
      func marks(_ turns: [Turn], _ made: AdapterEvent) async throws -> Int {
        let model = try await model(ScriptedTransport(), turns: turns)
        await model.openThread(id: "t1")
        let probe = TranscriptSignposts.Probe()
        heard(by: probe) { model.apply(made) }
        #expect(ends("apply", in: probe) == [[]])
        await model.disconnect()
        return count(.event, "turn-ended", in: probe)
      }
      #expect(try await marks([F.turn()], event(.turnFinished, turn: F.ended())) == 1)
      // Its `turn.finished` was lost: another event says it is over.
      #expect(try await marks([F.turn()], event(.turnStateChanged, turn: F.ended())) == 0)
      // Another turn is still at work.
      #expect(try await marks([F.turn(), F.turn("t2")], event(.turnFinished, turn: F.ended())) == 0)
    }

    @Test func theReadCountsItsAnswerAndTheOpenWhatItShows() async throws {
      let transport = ScriptedTransport()
      let model = try await model(transport)
      transport.script(.threadRead, [.hold])
      let answer = try JSONValue(
        encoding: read(thread("t1"), turns: [F.turn()], items: F.numbered(F.working)))
      let probe = TranscriptSignposts.Probe()
      try await TranscriptSignposts.$probe.withValue(probe) {
        let opening = Task { await model.openThread(id: "t1") }
        try await waitUntil("the read") { transport.heldCount(.threadRead) == 1 }
        // Heard while the thread opens, after the read was asked for: it stands over the answer.
        model.apply(try event(.toolStarted, item: F.runs("c9", status: "inProgress")), at: 1)
        #expect(transport.release(.threadRead, with: .result(answer)))
        await opening.value
      }
      #expect(ends("read", in: probe) == [[F.working.count]])
      #expect(ends("open", in: probe) == [[F.working.count + 1]])
      #expect(count(.began, "apply", in: probe) == 0)  // nothing was on screen for it to change
      await model.disconnect()
    }

    // MARK: - The drawing's marks

    @Test func aRevealIsMarkedWithTheBytesItShowed() {
      let ticker = ManualTicker()
      let stream = MessageStream(pacing: .paced, ticker: ticker)
      let probe = TranscriptSignposts.Probe()
      TranscriptSignposts.$probe.withValue(probe) {
        stream.append(String(repeating: "é", count: 120))
        #expect(probe.marks.isEmpty)  // nothing has been shown yet
        ticker.fire()
      }
      #expect(ends("reveal", in: probe) == [[20]])  // ten characters of two bytes
    }

    /// A tick that comes late is one reveal, so one mark, with all the bytes it caught up on.
    @Test func aLateTickIsOneMark() {
      let ticker = ManualTicker()
      let stream = MessageStream(pacing: .paced, ticker: ticker)
      let probe = TranscriptSignposts.Probe()
      TranscriptSignposts.$probe.withValue(probe) {
        stream.append(String(repeating: "a", count: 120))
        ticker.fire(beats: 3)
      }
      #expect(ends("reveal", in: probe) == [[29]])
    }

    // The hosted tests read the first mark, made as their own screen is first laid out: a later turn of the run
    // loop could draw another suite's window under the same probe.

    @Test func aProjectionIsMarkedWithItsItemsAndEveryEntryItBuilt() throws {
      let turns = (1...20).map { F.ended(.completed, "t\($0)") }
      let items = turns.flatMap { [F.user("u-\($0.id)", turn: $0.id), F.says("a-\($0.id)", turn: $0.id)] }
      let detail = F.detail(turns, items)
      let built = DenseTranscript.entries(items: detail.items, turns: detail.turns, open: []).count
      try #require(built > 12)
      // The thread's own page, and a neighbour's, which is cut on a path of its own.
      for previewLimit in [nil, 12] as [Int?] {
        let probe = TranscriptSignposts.Probe()
        try heard(by: probe) {
          let screen = HostedScreen(
            TranscriptView(
              detail: detail, streams: MessageStreamStore(), folds: TranscriptFolds(initialRows: 12),
              previewLimit: previewLimit),
            size: CGSize(width: 720, height: 480))
          defer { screen.close() }
          try screen.layout("the transcript") { !ends("project", in: probe).isEmpty }
        }
        #expect(ends("project", in: probe).first == [40, built])
      }
    }

    @Test func theCardIsMarkedWithItsRows() async throws {
      let model = try await model(ScriptedTransport())
      await model.openThread(id: "t1")
      let working = try #require(model.detail)
      let rows = try #require(WorkCard.of(working, asking: model.asking(in: working.thread))).rows.count
      var atRest = working
      (atRest.turns, atRest.items) = ([], [])
      try #require(WorkCard.of(atRest, asking: model.asking(in: atRest.thread)) == nil)
      for (detail, expected) in [(working, rows), (atRest, 0)] {
        let probe = TranscriptSignposts.Probe()
        try heard(by: probe) {
          let screen = HostedScreen(
            ThreadCardView(model: model, detail: detail), size: CGSize(width: 720, height: 480))
          defer { screen.close() }
          try screen.layout("the card") { !ends("card", in: probe).isEmpty }
        }
        #expect(ends("card", in: probe).first == [expected])
      }
      await model.disconnect()
    }
  }
#endif
