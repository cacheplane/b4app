#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// Rows that close before they go.
  @Suite @MainActor struct ClosingRowsTests {
    private struct Row: Identifiable, Equatable { var id: String }
    private let start = Date(timeIntervalSince1970: 1_000)

    private func draw(
      _ rows: ClosingRows<Row>, _ ids: String, animates: Bool = true, after: TimeInterval = 0
    )
      -> String
    {
      rows.kept(ids.map { Row(id: String($0)) }, animates: animates, now: start + after)
        .map { $0.closes ? "(\($0.id))" : $0.id }.joined()
    }

    /// Two rows and not one that moves: the next step's name would go up over the command that is still there.
    @Test func aCommandClosesUnderItsStepAsTheNextOpens() throws {
      typealias F = CardFixture
      let next =
        [F.user(), F.plan(done: 3, running: 1)] + F.finished.dropFirst(3).dropLast(2)
        + [F.runs("c4", "swift run sync-bench", status: "inProgress", step: 3, at: 90)]
      for (turn, items, facts) in [
        (F.turn(), next, CardProblem.Facts()), (F.ended(), F.finished, .init(settling: "t1")),
      ] {
        let rows = ClosingRows<WorkCard.Row>()
        let running = try #require(WorkCard.of(F.detail([F.turn()], F.working)))
        let moved = try #require(WorkCard.of(F.detail([turn], items), asking: .init(facts: facts)))
        _ = rows.kept(running.rows, animates: true, now: start)
        let kept = rows.kept(moved.rows, animates: true, now: start + 0.01)
        let tail = kept.suffix(4)
        #expect(tail.map(\.row.isDoing) == [false, true, false, true])
        #expect(tail.map(\.closes) == [false, true, false, false])
        #expect(tail.first?.id == F.stepId(2) && tail.dropFirst(2).first?.id == F.stepId(3))
      }
    }

    @Test func aRowThatGoesClosesWhereItStood() {
      let rows = ClosingRows<Row>()
      #expect(draw(rows, "abcd") == "abcd" && rows.until == nil)
      #expect(draw(rows, "ad") == "a(b)(c)d")
      #expect(rows.until == start + CardMotion.stands)
      // Drawn again on the way, and with a row that came.
      #expect(draw(rows, "adx", after: 0.1) == "a(b)(c)dx")
      #expect(draw(rows, "adx", after: CardMotion.stands) == "adx" && rows.until == nil)
    }

    @Test func oneThatComesBackOpensAgain() {
      let rows = ClosingRows<Row>()
      _ = draw(rows, "abc")
      #expect(draw(rows, "ac") == "a(b)c")
      #expect(draw(rows, "abc", after: 0.1) == "abc" && rows.until == nil)
      #expect(draw(rows, "bc", after: 0.2) == "(a)bc")
    }

    @Test func nothingClosesUnlessAskedNorInAnotherList() {
      let rows = ClosingRows<Row>()
      _ = draw(rows, "abc")
      #expect(draw(rows, "ac", animates: false) == "ac")
      #expect(rows.kept([Row(id: "z")], of: "another", animates: true, now: start).map(\.id) == ["z"])
    }
  }

  /// The card's changes, followed as they are drawn.
  extension ThreadCardViewTests {
    /// Frames by name, and when they were read.
    private struct Seen {
      var at: Date
      var frames: [String: CGRect]
      subscript(_ name: String) -> CGRect? { frames[name] }
    }

    /// The frames read as often as the screen draws for `seconds` at least, and until `isDone` has been so of them
    /// for as long as a movement takes (`stands`): a busy machine begins one late.
    private func follow(
      _ screen: HostedScreen, for seconds: Double, stands: TimeInterval = CardMotion.stands,
      until isDone: (Seen) -> Bool = { _ in true },
      _ read: () -> [String: CGRect]
    ) async throws -> [Seen] {
      var seen: [Seen] = []
      let start = Date.now
      var done: Date?
      while true {
        screen.window.host.layoutSubtreeIfNeeded()
        if (screen.window.window as? BackgroundWindow)?.simulatesVisibleWindow == true {
          screen.window.window.displayIfNeeded()
        }
        let now = Seen(at: .now, frames: read())
        seen.append(now)
        done = isDone(now) ? done ?? now.at : nil
        let past = now.at.timeIntervalSince(start)
        if past > 30 || past > seconds && done.map({ now.at.timeIntervalSince($0) >= stands }) == true {
          return seen
        }
        await screen.passHalfAFrame()
      }
    }

    /// The places of `name` from a little before it left its first until it came to its last.
    private func way(_ name: String, in seen: [Seen]) -> [(at: Date, y: CGFloat)] {
      let places = seen.compactMap { now in now[name].map { (at: now.at, y: $0.minY) } }
      guard let leaves = places.firstIndex(where: { $0.y != places[0].y }),
        let arrives = places.lastIndex(where: { $0.y != places[places.count - 1].y })
      else { return [] }
      return Array(places[max(0, leaves - 8)...min(places.count - 1, arrives + 1)])
    }

    /// The machine was too busy to draw `name` on its way, so what was seen of it says nothing about its motion.
    private func isUnseen(_ name: String, in seen: [Seen]) -> Bool {
      let way = way(name, in: seen)
      return zip(way, way.dropFirst()).contains { $1.at.timeIntervalSince($0.at) > 0.08 }
    }

    /// `name` went to its new place through places between.
    private func passes(_ name: String, in seen: [Seen]) -> Bool {
      isUnseen(name, in: seen) || Set(way(name, in: seen).map(\.y)).count > 3
    }

    private func text(_ screen: HostedScreen, _ words: String) -> CGRect? {
      let height = screen.window.host.bounds.height
      return screen.elements.first { $0.label?.hasPrefix(words) == true && $0.frame != nil }?.frame.map {
        CGRect(x: $0.minX, y: height - $0.maxY, width: $0.width, height: $0.height)
      }
    }

    /// The conversation, the tallest of the thread's scroll views.
    private func conversation(_ screen: HostedScreen) -> NSScrollView? {
      func all(_ view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(all)
      }
      return all(screen.window.host).max { $0.frame.height < $1.frame.height }
    }

    /// The reader scrolls the conversation back.
    private func goBack(_ screen: HostedScreen, by points: CGFloat) {
      guard let scroll = conversation(screen) else { return }
      var origin = scroll.contentView.bounds.origin
      origin.y -= points
      scroll.contentView.setBoundsOrigin(origin)
      scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The reader scrolls the conversation down as far as it goes.
    private func goToEnd(_ screen: HostedScreen) {
      guard let scroll = conversation(screen) else { return }
      var bounds = scroll.contentView.bounds
      bounds.origin.y += 10_000
      scroll.contentView.setBoundsOrigin(scroll.contentView.constrainBoundsRect(bounds).origin)
      scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// More than fits over the card.
    private static let long = [
      F.user("u0", turn: "t0"),
      F.says("long", turn: "t0", String(repeating: "Some words of a long reply. ", count: 120)),
    ]
    private static let done = long + F.finished.dropLast() + [F.says("reply", "All done now.")]

    /// What the coordinator says from now on, and the event that says so.
    private func now(
      _ model: WorkspaceModel, _ transport: ScriptedTransport, _ kind: EventKind, _ payload: JSONValue,
      _ turns: [Turn], _ items: [DisplayItem], _ requests: [RuntimeRequest] = []
    ) throws {
      transport.setRead(
        ThreadRead.Result(
          thread: try #require(model.detail?.thread), turns: turns, items: F.numbered(items),
          requests: requests))
      transport.emit(
        AdapterEvent(kind: kind, connectionId: "claude-1", threadId: "t1", turnId: "t1", payload: payload))
    }

    private func end(_ model: WorkspaceModel, _ transport: ScriptedTransport) throws {
      let turn = F.ended()
      try now(
        model, transport, .turnFinished, ["turn": try JSONValue(encoding: turn)],
        [F.ended(.completed, "t0"), turn], Self.done)
    }

    private func ask(_ model: WorkspaceModel, _ transport: ScriptedTransport, _ items: [DisplayItem]) throws {
      let request = F.request(kind: .commandApproval, ["itemId": "n-c3", "command": "swift test"])
      try now(
        model, transport, .runtimeRequestOpened, ["runtimeRequest": try JSONValue(encoding: request)],
        [F.turn()], items, [request])
    }

    /// What the other tests here stand on: rows do move in this process. So slow that a busy machine sees it too.
    @Test func aRowOpensThroughHeightsBetween() async throws {
      struct Rows: View {
        @State private var isOpen = false
        var body: some View {
          VStack(spacing: 0) {
            if isOpen {
              Color.clear.frame(height: 100)
                .transition(CardMotion.opening(from: .bottom, reduceMotion: false))
            }
            Text("Under").accessibilityIdentifier("under")
          }
          .frame(maxHeight: .infinity, alignment: .top)
          .animation(.linear(duration: 5), value: isOpen)
          .onAppear { isOpen = true }
        }
      }
      let screen = HostedScreen(Rows(), size: CGSize(width: 200, height: 200))
      defer { screen.close() }
      try await screen.until("the row under it to go down") { (frame(screen, "under")?.minY ?? 0) > 5 }
      let place = try #require(frame(screen, "under")).minY
      #expect(place < 95, "It went down in one step, as under Reduce Motion.")
    }

    // A visible window whose view has Reduce Motion off. The suite has it off for the system too (`SystemMotion`):
    // with only this one off, SwiftUI's transitions have no movement and the card's rows no longer add up.
    private func motionScreen(_ model: WorkspaceModel) -> HostedScreen {
      HostedScreen(
        Live(model: model).environment(\._accessibilityReduceMotion, false),
        size: CGSize(width: LLA.Metrics.column, height: 700), simulatesVisibleWindow: true)
    }

    // A single sleep may resume after another window has kept the main actor busy for the
    // entire animation. Require the same 300 ms of settling with the sampler
    // keeping up, before sending the event. Once sent, judge the first recording.
    private func prepareToFollow(_ screen: HostedScreen) async throws {
      let began = ContinuousClock.now
      var start = began
      var previous = began
      var gaps: [Duration] = []
      while previous - start < .milliseconds(300) {
        guard previous - began < .seconds(60) else {
          throw WorkspaceError(
            .internalError, "the frames never kept up; the last came \(gaps.suffix(12)) apart")
        }
        screen.window.host.layoutSubtreeIfNeeded()
        await screen.passHalfAFrame()
        let now = ContinuousClock.now
        gaps.append(now - previous)
        if now - previous > .milliseconds(80) { start = now }
        previous = now
      }
    }

    /// The last mark lands on a card that stands still; then it closes, and the reply goes down with it, one way,
    /// at the same distance over it, to stand over its line.
    @Test func aTurnsEndMovesTheReplyOnce() async throws {
      let transport = ScriptedTransport()
      let working = Self.long + F.working + [F.says("reply", "All done now.")]
      let model = try await model([F.ended(.completed, "t0"), F.turn()], working, transport: transport)
      let screen = motionScreen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") && text(screen, "All done") != nil }
      try await prepareToFollow(screen)
      func positions() -> [String: CGRect] {
        let elements = screen.elements
        let reply = elements.first { $0.label?.hasPrefix("All done") == true && $0.frame != nil }
        return [
          "reply": reply, "card": elements.first { $0.identifier == "turn-card" },
          "field": elements.first { $0.identifier == "composer" },
          "line": elements.first { $0.identifier == "turn-line" },
        ].compactMapValues { position($0, in: screen) }
      }
      let initial = positions()
      let before = try #require(initial["reply"])
      let card = try #require(initial["card"])
      let field = try #require(initial["field"])
      try end(model, transport)
      let ended = { (now: Seen) in now["line"] != nil && now["card"] == nil }
      let seen = try await follow(screen, for: 1.4, until: ended, positions)
      let still = seen.prefix { $0["line"] == nil }
      let moved = still.first { $0["reply"] != before || $0["card"] != card }
      #expect(!still.isEmpty && moved == nil, "Initial \(initial), first change \(String(describing: moved))")
      let reply = seen.compactMap { $0["reply"]?.minY }
      #expect(
        isUnseen("reply", in: seen) || zip(reply, reply.dropFirst()).allSatisfy { $1 >= $0 - 1 }, "\(reply)")
      #expect(passes("reply", in: seen), "\(reply)")
      #expect(seen.allSatisfy { $0["field"] == field })
      let last = try #require(seen.last)
      let line = try #require(last["line"])
      #expect(last["card"] == nil && line.minY > (last["reply"]?.maxY ?? .infinity) && line.maxY < field.minY)
      await model.disconnect()
    }

    private func position(_ element: HostedScreen.Element?, in screen: HostedScreen) -> CGRect? {
      guard let f = element?.frame else { return nil }
      return CGRect(x: f.minX, y: screen.window.host.bounds.height - f.maxY, width: f.width, height: f.height)
    }

    private func samples(_ seen: [Seen]) -> [String] {
      guard let start = seen.first?.at else { return [] }
      return seen.compactMap { sample in
        sample["card"].map { "\(Int(sample.at.timeIntervalSince(start) * 1000))ms: \($0.minY)" }
      }
    }

    /// The old command closes as fast as the next one opens, so only the step between them moves.
    @Test func aPlanMovesOnInACardThatStandsStill() async throws {
      let transport = ScriptedTransport()
      let model = try await model([F.turn()], Self.long + F.working, transport: transport)
      let screen = motionScreen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      try await prepareToFollow(screen)
      func positions() -> [String: CGRect] {
        let elements = screen.elements
        return [
          "card": elements.first { $0.identifier == "turn-card" },
          "step": elements.last { $0.identifier == "card-step" },
        ].compactMapValues { position($0, in: screen) }
      }
      let before = positions()
      let (card, step) = (try #require(before["card"]), try #require(before["step"]))
      let next =
        Self.long + [F.user(), F.plan(done: 3, running: 1)] + F.finished.dropFirst(3).dropLast(2)
        + [F.runs("c4", "swift run sync-bench", status: "inProgress", step: 3, at: 90)]
      try now(
        model, transport, .turnStateChanged, ["turn": try JSONValue(encoding: F.turn())], [F.turn()], next)
      let seen = try await follow(screen, for: 0.8, until: { $0["step"]?.minY == step.minY - 26 }, positions)
      let cards = seen.compactMap { $0["card"] }
      #expect(
        isUnseen("step", in: seen)
          || cards.allSatisfy { abs($0.minY - card.minY) <= 1 && abs($0.height - card.height) <= 1 },
        "\(cards)")
      let steps = seen.compactMap { $0["step"]?.minY }
      #expect(
        isUnseen("step", in: seen) || zip(steps, steps.dropFirst()).allSatisfy { $1 <= $0 + 1 }, "\(steps)")
      #expect(passes("step", in: seen), "\(steps)")
      #expect(steps.last == step.minY - 26)
      await model.disconnect()
    }

    /// Everything over the gap rises as one; the step under it, and the buttons in it, are where they stay.
    @Test func anApprovalOpensAGapUnderItsStep() async throws {
      let transport = ScriptedTransport()
      let model = try await model([F.turn()], Self.long + F.working, transport: transport)
      let screen = motionScreen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      try await prepareToFollow(screen)
      let next = try #require(frames(screen, "card-step").last)
      let rest = try #require(frame(screen, "turn-card"))
      try ask(model, transport, Self.long + F.working)
      let opened = { (now: Seen) in
        now["allow"] != nil && now["card"].map { $0.minY < rest.minY - 5 } == true
      }
      let seen = try await follow(screen, for: 0.8, until: opened) {
        // Read the five positions from one traversal, so the step and the gap belong to the same frame.
        let elements = screen.elements
        let steps = elements.filter { $0.identifier == "card-step" }
        let said = elements.first { $0.label?.hasPrefix("Now the tests") == true && $0.frame != nil }
        let allow = elements.first { $0.label?.hasPrefix("Allow once") == true && $0.frame != nil }
        return [
          "said": said, "card": elements.first { $0.identifier == "turn-card" },
          "first": steps.first, "next": steps.last, "allow": allow,
        ].compactMapValues { position($0, in: screen) }
      }
      let tops = seen.compactMap { $0["card"]?.minY }
      #expect(
        isUnseen("card", in: seen)
          || zip(tops, tops.dropFirst()).allSatisfy { $1 <= $0 + 1 } && passes("card", in: seen),
        "\(samples(seen))")
      let gaps = seen.compactMap { frames in
        frames["said"].flatMap { said in frames["card"].map { $0.minY - said.maxY } }
      }
      #expect(isUnseen("card", in: seen) || gaps.allSatisfy { abs($0 - gaps[0]) <= 1 }, "\(gaps)")
      let firsts = seen.compactMap { frames in
        frames["first"].flatMap { first in frames["card"].map { first.minY - $0.minY } }
      }
      #expect(isUnseen("card", in: seen) || firsts.allSatisfy { abs($0 - firsts[0]) <= 1 }, "\(firsts)")
      let steps = seen.compactMap { $0["next"]?.minY }
      #expect(isUnseen("card", in: seen) || steps.allSatisfy { abs($0 - next.minY) <= 1 }, "\(next) \(steps)")
      let allow = seen.compactMap { $0["allow"]?.minY }
      #expect(
        !allow.isEmpty && (isUnseen("card", in: seen) || allow.allSatisfy { abs($0 - allow[0]) <= 1 }),
        "\(allow)")
      await model.disconnect()
    }

    /// Answered while it still opens, it turns round where it is.
    @Test func aChangeOnTheWayTurnsRoundWithoutAJump() async throws {
      var missed: [[String]] = []
      for _ in 0..<3 {
        guard let late = try await reverseWhileOpening() else { return }
        missed.append(late)
      }
      Issue.record("No opening sampled in time to answer: \(missed)")
    }

    /// A busy main actor can resume after the opening has finished. Start with a fresh fixture
    /// only if the trigger was missed. An answer is sent once and its reversal is always judged.
    private func reverseWhileOpening() async throws -> [String]? {
      let transport = ScriptedTransport()
      let model = try await model([F.turn()], Self.long + F.working, transport: transport)
      let screen = motionScreen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      try await prepareToFollow(screen)
      // Read the same live card throughout. Walking the whole accessibility tree for every sample can
      // take longer than the movement on a busy Mac. Answer as soon as the gap is visibly opening.
      let card = try #require(screen.element("turn-card"))
      let read = { ["card": position(card, in: screen)].compactMapValues { $0 } }
      let rest = try #require(read()["card"])
      let start = ContinuousClock.now
      try ask(model, transport, Self.long + F.working)
      var seen = try await follow(
        screen, for: 0, stands: 0, until: { $0["card"].map { $0.minY < rest.minY - 5 } ?? false }, read)
      try #require(seen.last?["card"].map { $0.minY < rest.minY - 5 } == true, "\(samples(seen))")
      if ContinuousClock.now - start >= .seconds(CardMotion.move) || isUnseen("card", in: seen) {
        await model.disconnect()
        return samples(seen)
      }
      var request = F.request(kind: .commandApproval, ["itemId": "n-c3", "command": "swift test"])
      request.state = .resolved
      try now(
        model, transport, .runtimeRequestResolved, ["runtimeRequest": try JSONValue(encoding: request)],
        [F.turn()], Self.long + F.working)
      seen += try await follow(screen, for: 0.8, until: { $0["card"]?.minY == rest.minY }, read)
      let tops = seen.compactMap { $0["card"]?.minY }
      let highest = try #require(tops.min())
      #expect(highest < rest.minY - 5 && tops.last == rest.minY, "\(tops)")
      // Up, then down again, and never the other way in either.
      let turn = try #require(tops.firstIndex(of: highest))
      let (there, back) = (Array(seen[...turn]), Array(seen[turn...]))
      #expect(
        isUnseen("card", in: there)
          || zip(tops[...turn], tops[...turn].dropFirst()).allSatisfy { $1 <= $0 + 1 },
        "\(tops)")
      #expect(
        isUnseen("card", in: back)
          || zip(tops[turn...], tops[turn...].dropFirst()).allSatisfy { $1 >= $0 - 1 },
        "\(tops)")
      #expect(passes("card", in: back), "\(samples(seen))")
      await model.disconnect()
      return nil
    }

    /// A reader who has gone back keeps what they read where it is, and finds the line when they return: also one
    /// who is so little back that the closing card brings the end into view.
    @Test(arguments: [160.0, 130]) func aReaderElsewhereIsNotMoved(back: Double) async throws {
      let transport = ScriptedTransport()
      let model = try await model(
        [F.ended(.completed, "t0"), F.turn()], Self.long + F.working, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      try await Task.sleep(for: .milliseconds(300))
      goBack(screen, by: back)
      try await screen.until("the way back") { screen.has("jump-to-latest") }
      let read = try #require(text(screen, "Some words"))
      try end(model, transport)
      let seen = try await follow(screen, for: 1.4, until: { $0["card"] == nil }) {
        [
          "read": text(screen, "Some words"), "card": frame(screen, "turn-card"),
          "reply": text(screen, "All done"), "view": conversation(screen)?.contentView.bounds,
          "all": conversation(screen)?.documentView?.frame,
        ].compactMapValues { $0 }
      }
      // A frame in which the text could not be read says nothing of where it is. A machine that drew nothing
      // between the reply and the closing card may take the view to the end it had before the reply.
      let places = seen.compactMap { $0["read"]?.minY }
      let isDrawn = seen.contains { $0["card"] != nil && $0["reply"] != nil }
      #expect(
        !places.isEmpty && (!isDrawn || places.allSatisfy { abs($0 - read.minY) <= 1 }),
        "\(read) \(seen.map(\.frames))")
      #expect(seen.last?["card"] == nil && !screen.has("turn-line"))
      try await press(screen, "jump-to-latest")
      try await screen.until("its line") { screen.has("turn-line") }
      await model.disconnect()
    }

    /// One who is nearer the end than the card was tall has it come down to the field, and nothing folds until they go on.
    @Test func aReaderJustOverTheCardKeepsWhatTheyRead() async throws {
      let transport = ScriptedTransport()
      let model = try await model(
        [F.ended(.completed, "t0"), F.turn()], Self.long + F.working, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      try await Task.sleep(for: .milliseconds(300))
      goBack(screen, by: 60)
      try await screen.until("the way back") { screen.has("jump-to-latest") }
      try end(model, transport)
      let seen = try await follow(screen, for: 1.4, until: { $0["card"] == nil }) {
        ["said": text(screen, "Now the tests"), "card": frame(screen, "turn-card")].compactMapValues { $0 }
      }
      #expect(seen.last?["card"] == nil && seen.allSatisfy { $0["said"] != nil } && !screen.has("turn-line"))
      // Up a little, then down as far as it goes, until a frame was drawn between the two.
      for _ in 0..<20 where !screen.has("turn-line") || screen.has("jump-to-latest") {
        goBack(screen, by: 40)
        try await Task.sleep(for: .milliseconds(200))
        screen.window.host.layoutSubtreeIfNeeded()
        goToEnd(screen)
        try await Task.sleep(for: .milliseconds(200))
        screen.window.host.layoutSubtreeIfNeeded()
      }
      try await screen.until("its line") { screen.has("turn-line") && !screen.has("jump-to-latest") }
      await model.disconnect()
    }

    /// In a thread longer than a page, too, the ended turn folds once the reader is back at the end, and its reply
    /// stands over the field.
    @Test func aLongThreadsTurnFoldsWithTheReaderAtTheEnd() async throws {
      let names = (1...80).map { "o\($0)" }
      let older = names.flatMap {
        [F.user("u-\($0)", turn: $0), F.says("r-\($0)", turn: $0, "Older \($0).")]
      }
      let turns = names.map { F.ended(.completed, $0) } + [F.ended(.completed, "t0")]
      let transport = ScriptedTransport()
      let model = try await model(turns + [F.turn()], older + Self.long + F.working, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") && screen.has("show-earlier") }
      try await Task.sleep(for: .milliseconds(300))
      goBack(screen, by: 160)
      try await screen.until("the way back") { screen.has("jump-to-latest") }
      let turn = F.ended()
      try now(
        model, transport, .turnFinished, ["turn": try JSONValue(encoding: turn)], turns + [turn],
        older + Self.done)
      try await screen.until("no card") { !screen.has("turn-card") }
      #expect(!screen.has("turn-line"))
      for _ in 0..<20 where !screen.has("turn-line") || screen.has("jump-to-latest") {
        goBack(screen, by: 40)
        try await Task.sleep(for: .milliseconds(200))
        screen.window.host.layoutSubtreeIfNeeded()
        goToEnd(screen)
        try await Task.sleep(for: .milliseconds(200))
        screen.window.host.layoutSubtreeIfNeeded()
      }
      try await screen.until("its line") { screen.has("turn-line") && !screen.has("jump-to-latest") }
      let field = try #require(frame(screen, "composer"))
      let reply = try #require(text(screen, "All done"))
      #expect(reply.minY >= 0 && reply.maxY <= field.minY, "\(reply) \(field)")
      await model.disconnect()
    }

    /// Nor when the next turn takes the card: what the last one said stays until they return, or ask to see a step.
    @Test func aReaderElsewhereKeepsATurnWhenTheNextBegins() async throws {
      let transport = ScriptedTransport()
      let before = F.ended(.completed, "t0")
      let model = try await model([before, F.turn()], Self.long + F.working, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      try await Task.sleep(for: .milliseconds(300))
      goBack(screen, by: 160)
      try await screen.until("the way back") { screen.has("jump-to-latest") }
      let said = "Now the tests"
      let read = try #require(text(screen, said))
      let next = F.turn("t2")
      try now(
        model, transport, .turnStateChanged, ["turn": try JSONValue(encoding: next)],
        [before, F.ended(), next], Self.done + [F.user("u2", turn: "t2")])
      let seen = try await follow(screen, for: 1, until: { _ in model.detail?.turns.count == 3 }) {
        ["read": text(screen, said)].compactMapValues { $0 }
      }
      #expect(seen.allSatisfy { abs(($0["read"]?.minY ?? 0) - read.minY) <= 1 })
      // "Show in Transcript" for one of its steps opens its line over there.
      model.transcriptReveal = TranscriptReveal(threadId: "t1", itemId: "c1", serial: 1)
      try await screen.until("the step") { screen.has("turn-line") && screen.has("step-row") }
      await model.disconnect()
    }

    private static let commands = (1...24).map { F.runs("k\($0)", "echo \($0)", step: nil) }

    /// "Show in Transcript" for a late command of the running turn: its row ends up in view, though the card's rows
    /// open under it.
    @Test func aStepAskedForComesIntoViewInTheCard() async throws {
      let items = [F.user()] + Self.commands + [F.runs("now", "sleep 9", status: "inProgress", step: nil)]
      let model = try await model([F.turn()], items)
      let screen = motionScreen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      try await prepareToFollow(screen)
      model.transcriptReveal = TranscriptReveal(threadId: "t1", itemId: "k15", serial: 1)
      // The row can pass through the viewport while the other commands are opening. Read both
      // bounds in one traversal and require the whole row to stay in view for the settling interval.
      var visibleSince: ContinuousClock.Instant?
      try await screen.until("command 15 to stay in the card") {
        screen.window.window.displayIfNeeded()
        let elements = screen.elements
        guard let card = elements.first(where: { $0.identifier == "turn-card" })?.frame,
          let row = elements.first(where: {
            $0.label?.hasPrefix("Completed, echo 15,") == true && $0.frame != nil
          })?.frame,
          card.contains(row)
        else {
          visibleSince = nil
          return false
        }
        let now = ContinuousClock.now
        guard let since = visibleSince else {
          visibleSince = now
          return false
        }
        return now - since >= .milliseconds(700)
      }
      await model.disconnect()
    }

    /// The same for an early command of a long turn that ended while the reader was elsewhere.
    @Test func aStepAskedForComesIntoViewInAnEndedTurn() async throws {
      let transport = ScriptedTransport()
      let before = F.ended(.completed, "t0")
      let items = Self.long + [F.user()] + Self.commands
      let model = try await model([before, F.turn()], items, transport: transport)
      let screen = try await screen(model, height: 460)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("turn-card") }
      try await Task.sleep(for: .milliseconds(300))
      goBack(screen, by: 160)
      try await screen.until("the way back") { screen.has("jump-to-latest") }
      let turn = F.ended()
      try now(
        model, transport, .turnFinished, ["turn": try JSONValue(encoding: turn)], [before, turn],
        items + [F.says("reply", "All done now.")])
      try await screen.until("no card") { !screen.has("turn-card") }
      model.transcriptReveal = TranscriptReveal(threadId: "t1", itemId: "k3", serial: 1)
      let field = try #require(frame(screen, "composer"))
      try await screen.until("its row") {
        text(screen, "Completed, echo 3,").map { $0.minY >= 0 && $0.maxY <= field.minY } == true
      }
      try await Task.sleep(for: .milliseconds(700))
      #expect(screen.has("turn-line"))
      let row = try #require(text(screen, "Completed, echo 3,"))
      #expect(row.minY >= 0 && row.maxY <= field.minY, "\(row) \(field)")
      await model.disconnect()
    }

    /// In a plan longer than the card, what is asked comes into view, whole.
    @Test func aLongPlansRequestComesIntoView() async throws {
      let transport = ScriptedTransport()
      let steps = (1...30).map { "Step number \($0)" }
      let items = [
        F.user(), F.plan(done: 19, running: 1, steps), F.says("m1"),
        F.runs("c3", "swift test", status: "inProgress", step: nil),
      ]
      let model = try await model([F.turn()], items, transport: transport)
      let screen = try await screen(model, height: 560)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      try await Task.sleep(for: .milliseconds(300))
      try ask(model, transport, items)
      try await Task.sleep(for: .milliseconds(900))
      try await screen.until("what is asked") {
        guard let card = frame(screen, "turn-card"), let allow = text(screen, "Allow once") else {
          return false
        }
        return card.contains(allow)
      }
      let card = try #require(frame(screen, "turn-card"))
      let allow = try #require(text(screen, "Allow once"))
      #expect(card.contains(allow), "\(card) \(allow)")
      await model.disconnect()
    }

    /// A turn that only replied leaves no line: its card closes and that is all.
    @Test func aTurnThatOnlyRepliedJustCloses() async throws {
      let transport = ScriptedTransport()
      let items = [F.user(), F.says("reply", "Yes, it does.")]
      let model = try await model([F.turn()], items, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the card") { screen.has("turn-card") }
      let turn = F.ended()
      try now(model, transport, .turnFinished, ["turn": try JSONValue(encoding: turn)], [turn], items)
      try await screen.until("no card") { !screen.has("turn-card") }
      #expect(!screen.has("turn-line") && text(screen, "Yes, it does") != nil)
      await model.disconnect()
    }

    /// Of several quick commands each is up for a second; a word about the turn itself does not wait.
    @Test func aCommandStaysUpForASecond() async throws {
      let doing = { (text: String, startedAt: String?) in
        WorkCard.Doing(id: "d", text: text, isMono: startedAt != nil, startedAt: startedAt)
      }
      let ls = doing("ls", "2026-12-27T10:00:00.000Z")
      #expect(doing("pwd", "2026-12-27T10:00:01.000Z").waits(for: ls) && doing("Working", nil).waits(for: ls))
      #expect(!ls.waits(for: ls) && !doing("Stopping", nil).waits(for: ls) && !doing("", nil).waits(for: ls))
      #expect(!ls.waits(for: doing("Working", nil)))

      let transport = ScriptedTransport()
      let model = try await model([F.turn()], F.working, transport: transport)
      let screen = try await screen(model)
      defer { screen.close() }
      // When it was last seen not to be up: a busy machine sees it late.
      var up = Date.now
      try await screen.until("the command") {
        if screen.label("card-doing")?.contains("swift test") == true { return true }
        up = .now
        return false
      }
      let items = F.working.dropLast() + [F.runs("c9", "ls Sources", status: "inProgress", step: 2)]
      try now(
        model, transport, .turnStateChanged, ["turn": try JSONValue(encoding: F.turn())], [F.turn()],
        Array(items))
      try await screen.until("the next") { screen.label("card-doing")?.contains("ls Sources") == true }
      #expect(Date.now.timeIntervalSince(up) > 0.8)
      await model.disconnect()
    }

    /// With Reduce Motion places change at once, in one step each way.
    @Test func withReduceMotionPlacesChangeAtOnce() async throws {
      let transport = ScriptedTransport()
      let model = try await model([F.turn()], Self.long + F.working, transport: transport)
      let screen = HostedScreen(
        Live(model: model).environment(\._accessibilityReduceMotion, true),
        size: CGSize(width: LLA.Metrics.column, height: 700))
      defer { screen.close() }
      try await screen.until("the card") { screen.has("card-doing") }
      try await Task.sleep(for: .milliseconds(300))
      try ask(model, transport, Self.long + F.working)
      var seen = try await follow(screen, for: 0.6) { ["card": frame(screen, "turn-card") ?? .zero] }
      try end(model, transport)
      seen += try await follow(screen, for: 1, until: { $0["card"] == .zero }) {
        ["card": frame(screen, "turn-card") ?? .zero]
      }
      let tops = seen.compactMap { $0["card"]?.minY }
      var places: [CGFloat] = []
      for top in tops where places.last != top { places.append(top) }
      // As it worked, as it asks, as it stands when the turn has ended, and gone.
      #expect(places.count <= 4 && places.last == 0, "\(places)")
      await model.disconnect()
    }

    /// The transcript, the card and the field are read, and reached with the keyboard, in that order; an answer
    /// leaves the reader in the field.
    @Test func theReaderGoesOnFromAnAnswer() async throws {
      let transport = ScriptedTransport()
      let request = F.request(kind: .commandApproval, ["itemId": "n-c3", "command": "swift test"])
      let model = try await model([F.turn()], F.working, requests: [request], transport: transport)
      var heard: [String] = []
      model.announce = { heard.append($0) }
      let screen = try await screen(model)
      defer { screen.close() }
      try await screen.until("the request") { text(screen, "Allow once") != nil }
      let order = ["transcript", "turn-card", "composer"].map { id in
        screen.elements.firstIndex { $0.identifier == id }
      }
      #expect(order.allSatisfy { $0 != nil } && order.compactMap { $0 } == order.compactMap { $0 }.sorted())
      #expect(!(screen.firstResponder is NSTextView))
      var answered = request
      answered.state = .resolved
      transport.script(
        .requestRespond, [.result(try JSONValue(encoding: RequestRespond.Result(request: answered)))])
      try await press(screen, "allow-once")
      try await screen.until("the field") { screen.firstResponder is NSTextView }
      // What stops the thread is said once, when it comes.
      transport.emit(
        AdapterEvent(
          kind: .adapterError, connectionId: "claude-1", threadId: "t1",
          payload: ["message": "npm run dev did not stop.", "backgroundTaskId": "b1"]))
      try await screen.until("the problem") { screen.has("card-problem") }
      #expect(heard.filter { $0.contains("npm run dev") }.count == 1, "\(heard)")
      await model.disconnect()
    }

    /// With B4APP_SNAPSHOT_DIR: an approval opening and a turn ending, drawn along the way.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] != nil))
    func capturesOfMotion() async throws {
      let directory = try #require(ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"])
      for (name, moments) in [("asks", [0.03, 0.08, 0.14, 0.22, 0.5]), ("ends", [0.3, 0.56, 0.62, 0.7, 1])] {
        let transport = ScriptedTransport()
        let items = Self.long + F.working + (name == "ends" ? [F.says("reply", "All done now.")] : [])
        let model = try await model([F.ended(.completed, "t0"), F.turn()], items, transport: transport)
        let screen = HostedScreen(
          Live(model: model).background(LLA.Color.bg), size: CGSize(width: 560, height: 420))
        defer { screen.close() }
        try await screen.until("the card") { screen.has("card-doing") }
        try await Task.sleep(for: .milliseconds(300))
        let host = screen.window.host
        let pictures = try moments.map { _ in
          try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        }
        if name == "asks" { try ask(model, transport, items) } else { try end(model, transport) }
        let start = Date.now
        for (moment, picture) in zip(moments, pictures) {
          while Date.now.timeIntervalSince(start) < moment {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(3))
          }
          host.cacheDisplay(in: host.bounds, to: picture)
        }
        for (index, picture) in pictures.enumerated() {
          let data = try #require(picture.representation(using: .png, properties: [:]))
          try data.write(to: URL(filePath: "\(directory)/motion-\(name)-\(index).png"))
        }
        await model.disconnect()
      }
    }
  }
#endif
