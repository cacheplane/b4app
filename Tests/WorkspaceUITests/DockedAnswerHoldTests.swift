#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// A request that takes an answered one's place over the composer is read before it can be answered: its list
  /// goes to its top, and its answers wait as the thread list's do.
  @Suite(.serialized) @MainActor struct DockedAnswerHoldTests {
    private static func approval(_ id: String, _ command: String) -> RuntimeRequest {
      RuntimeRequest(
        id: id, nativeRequestId: id, threadId: "t1", adapterGeneration: 1, kind: .commandApproval,
        payload: ["answerable": true, "request": ["command": .string(command), "cwd": "/work"]])
    }

    /// Any change of the cards, of an answer's state or of what is beside them starts the second again.
    @Test func anyChangeHoldsTheAnswersForASecond() {
      let first = Self.approval("a", "swift test")
      let second = Self.approval("b", "rm -rf build")
      func docked(
        _ requests: [RuntimeRequest], _ answers: [String?], _ error: String? = nil,
        _ continuity: ThreadContinuity = .available
      ) -> AnswerHold.Watched {
        .docked(requests, answers: answers, continuity: continuity, error: error)
      }
      var hold = AnswerHold()
      var now = Date(timeIntervalSince1970: 0)
      for step in [
        docked([first, second], [nil, nil]), docked([first, second], ["Waiting", nil]),
        docked([second], [nil]), docked([Self.approval("b", "rm -rf /")], [nil]),
        docked([Self.approval("b", "rm -rf /")], [nil], "It failed."),
        docked([Self.approval("b", "rm -rf /")], [nil], nil, .missing),
      ] {
        now += 10
        hold.note(step, now: now)
        #expect(hold.holds(now: now + 0.99), "\(step)")
        hold.note(step, now: now + 0.5)
        #expect(!hold.holds(now: now + 1), "The same drawn again holds no longer")
      }
    }

    /// Three cards taller than the list, scrolled to the buttons of one that goes, with or without another in its
    /// place, or with the one over it getting shorter in the same update. What the list's edge would cut then is
    /// seen from its top, and nothing of it is under the point of the button that was there.
    @Test(
      arguments: [
        (0, ["b", "c"], 0), (0, ["new", "b"], 0), (1, ["a", "c"], 1), (1, ["a", "new"], 1),
        (1, ["a", "new", "c"], 1), (1, ["a short", "c"], 1), (2, ["a", "b"], 1), (2, ["a"], 0),
        (2, ["a", "b", "new"], 2),
      ] as [(Int, [String], Int)])
    func theRequestThatIsCutIsSeenFromItsTop(
      _ answered: Int, _ left: [String], _ read: Int
    )
      async throws
    {
      let store = Store(["a", "b", "c"].map { Self.approval($0, Self.long) })
      let (model, screen) = try await Self.host(store)
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] {
        screen.elements.filter { $0.label == "Allow once" }
      }
      try await screen.until("they can be answered") {
        allows().count == 3 && allows()[answered].enabled
      }
      let list = try #require(screen.frame("runtime-requests"))
      try screen.scroll(by: abs(try #require(allows()[answered].frame).midY - list.midY))
      try await screen.until("at its buttons") {
        allows()[answered].frame.map { list.contains($0) } == true
      }
      let button = try #require(allows()[answered].frame)
      let changed = ContinuousClock.now
      store.requests = left.map {
        Self.approval(
          String($0.prefix { $0 != " " }), $0.hasSuffix("short") ? "swift test" : Self.long)
      }
      // Whether they are held is only read before a second can have passed, on a busy machine too.
      func headings() -> [CGRect] {
        screen.elements.filter { $0.label == "The agent wants to run a command" }.compactMap(
          \.frame)
      }
      try await screen.until("it is gone") {
        headings().count == left.count && !headings().isEmpty && allows().count == left.count
          && abs(list.maxY - headings()[read].maxY) < 40
      }
      let live = allows()[read].enabled
      if ContinuousClock.now - changed < .seconds(1) { #expect(!live, "Held") }
      try await screen.until("then live") { allows()[read].enabled }
      #expect(abs(list.maxY - headings()[read].maxY) < 40, "Its heading at the top of \(list)")
      #expect(
        try #require(allows()[read].frame).intersects(button) == false, "Not under the same point")
      await model.disconnect()
    }

    /// The owner reads one, some way down it, and stays: another goes, wherever it is under it, a new one comes, or
    /// another takes the place of one that went.
    @Test(
      arguments: [
        (["a", "b"], 300), (["a", "b"], 1000), (["a"], 300), (["a", "c"], 300),
        (["a", "new"], 300),
        (["a", "b", "c", "new"], 1000),
      ] as [([String], CGFloat)])
    func theOneThatIsReadStays(_ left: [String], _ offset: CGFloat) async throws {
      let store = Store(["a", "b", "c"].map { Self.approval($0, Self.long) })
      let (model, screen) = try await Self.host(store)
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] {
        screen.elements.filter { $0.label == "Allow once" }
      }
      try await screen.until("they can be answered") { allows().count == 3 && allows()[2].enabled }
      try screen.scroll(by: offset)
      try await screen.until("scrolled down") { (screen.scrollView?.offset ?? 0) > offset - 1 }
      let before = try #require(screen.scrollView)
      store.requests = left.map { Self.approval($0, Self.long) }
      try await screen.until("changed") {
        allows().count == left.count
          && (left == ["a", "c"] || screen.scrollView?.end != before.end)
      }
      try await screen.until("then live") { allows().allSatisfy(\.enabled) }
      #expect(try #require(screen.scrollView).offset == before.offset)
      await model.disconnect()
    }

    /// The only one goes, and the next to come starts at its top.
    @Test func theOnlyRequestGoes() async throws {
      let store = Store([Self.approval("a", Self.long)])
      let (model, screen) = try await Self.host(store)
      defer { screen.close() }
      try await screen.until("it scrolls") { (screen.scrollView?.end ?? 0) > 100 }
      try screen.scroll(by: try #require(screen.scrollView).end)
      try await screen.until("at the end") { screen.scrollView?.end == screen.scrollView?.offset }
      store.requests = []
      try await screen.until("gone") { screen.frame("runtime-requests") == nil }
      store.requests = [Self.approval("b", Self.long)]
      try await screen.until("the next") { screen.frame("runtime-requests") != nil }
      #expect(screen.scrollView?.offset == 0)
      await model.disconnect()
    }

    /// The one scroll of a phone with the real cards. The owner is at a question's Send answer when an approval
    /// comes over it, and it goes in the same update or still waits. What the edge would cut then, the approval or,
    /// where that is short, the question, is seen from its top, and nothing under the same point answers.
    @Test(arguments: [3, 9, 24], [true, false])
    func anApprovalOverAQuestionIsReadBeforeItCanBeAnswered(
      _ length: Int, _ together: Bool
    )
      async throws
    {
      let command = String(repeating: "git push --force origin main && ", count: length)
      let store = Store([Self.approval("a", "swift test")], questions: [Self.question("q")])
      let (model, screen) = try await Self.hostOneScroll(
        store, coming: [Self.approval("b", command)])
      defer { screen.close() }
      let send = try await Self.atTheEnd(of: screen)
      store.requests.append(Self.approval("b", command))
      if together { store.questions = [] }
      let top = screen.window.host.bounds.maxY
      func starts() -> [CGFloat] {
        screen.elements.filter {
          $0.label == "The agent wants to run a command" || $0.label == Self.title
        }
        .compactMap { $0.frame.map { top - $0.maxY } }
      }
      try await screen.until("one of them from its top") {
        starts().count == (together ? 2 : 3) && starts().contains { $0 > -1 && $0 < 40 }
      }
      try await screen.until("then live") {
        screen.elements.filter { $0.label == "Allow once" }.map(\.enabled) == [true, true]
      }
      #expect(starts().contains { $0 > -1 && $0 < 40 }, "Still \(starts())")
      // A click would be a text's, which AppKit follows until the button is up.
      let under = screen.elements.filter {
        ["Allow once", "Deny", "Send answer", "Dismiss"].contains($0.label)
          && $0.frame?.contains(CGPoint(x: send.midX, y: send.midY)) == true
      }
      #expect(under.isEmpty, "Nothing that answers is under the same point")
      await model.disconnect()
    }

    /// Three approvals in the one scroll, the owner at the Allow once of one that is answered: the next one, or the one
    /// before it where that was the last, is seen from its top, held, and not under the same point.
    @Test(arguments: [(0, 0), (1, 1), (2, 1)]) func theNextInTheOneScrollIsSeenFromItsTop(
      _ answered: Int, _ next: Int
    ) async throws {
      let store = Store(["a", "b", "c"].map { Self.approval($0, Self.long) })
      let (model, screen) = try await Self.hostOneScroll(store, height: 200)
      defer { screen.close() }
      let view = screen.window.host.bounds
      func allows() -> [HostedScreen.Element] { screen.elements.filter { $0.label == "Allow once" } }
      func headings() -> [CGRect] {
        screen.elements.filter { $0.label == "The agent wants to run a command" }.compactMap(\.frame)
      }
      try await screen.until("they can be answered") { allows().count == 3 && allows()[answered].enabled }
      try screen.scroll(by: abs(try #require(allows()[answered].frame).midY - view.midY))
      try await screen.until("at its buttons") {
        allows()[answered].frame.map { view.contains($0) } == true
      }
      let button = try #require(allows()[answered].frame)
      let changed = ContinuousClock.now
      store.requests.remove(at: answered)
      try await screen.until("the next from its top") {
        headings().count == 2 && allows().count == 2 && abs(view.maxY - headings()[next].maxY) < 40
      }
      let live = allows()[next].enabled
      if ContinuousClock.now - changed < .seconds(1) { #expect(!live, "Held") }
      try await screen.until("then live") { allows()[next].enabled }
      #expect(abs(view.maxY - headings()[next].maxY) < 40, "Still")
      #expect(try #require(allows()[next].frame).intersects(button) == false, "Not under the same point")
      await model.disconnect()
    }

    /// The question at whose Send the owner is goes, the continuity banner over it too, in one update. The next
    /// question is seen from its own top, not from where the one before it started.
    @Test func whatIsOverAQuestionGoesWithIt() async throws {
      let store = Store(
        [Self.approval("a", "swift test")], questions: [Self.question("q"), Self.question("r")])
      store.banner = true
      let (model, screen) = try await Self.hostOneScroll(store)
      defer { screen.close() }
      func titles() -> [CGRect] {
        screen.elements.filter { $0.label == Self.title }.compactMap(\.frame)
      }
      func sends() -> [HostedScreen.Element] {
        screen.elements.filter { $0.label == "Send answer" }
      }
      try await screen.until("they can be answered") { sends().count == 2 && sends()[0].enabled }
      let middle = screen.window.host.bounds.midY
      try screen.scroll(by: abs(try #require(sends()[0].frame).midY - middle))
      try await screen.until("at the first's Send") {
        abs((sends()[0].frame?.midY ?? .infinity) - middle) < 30
      }
      store.questions.removeFirst()
      store.banner = false
      try await screen.until("the first gone") { sends().count == 1 }
      try await screen.until("then live") { sends().first?.enabled == true }
      let title = try #require(titles().first)
      #expect(screen.window.host.bounds.contains(title), "Its title, \(title), is seen")
      await model.disconnect()
    }

    /// The list gets more room in a pass of its own, as when the other list beside it goes on the Mac, and ends
    /// sooner: the one whose buttons would come into view is seen from its top.
    @Test func moreRoomShowsNoButtonsWithoutTheirWords() async throws {
      let store = Store([Self.approval("a", Self.long), Self.approval("b", "swift test")])
      store.room = 120
      let (model, screen) = try await Self.hostOneScroll(store, height: 240)
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] { screen.elements.filter { $0.label == "Allow once" } }
      try await screen.until("they can be answered") { allows().count == 2 && allows()[1].enabled }
      try screen.scroll(by: try #require(screen.scrollView).end)
      try await screen.until("at the end") { screen.scrollView?.end == screen.scrollView?.offset }
      let end = try #require(screen.scrollView).end
      store.room = 240
      try await screen.until("more room") { screen.scrollView.map { $0.end < end } == true }
      try await screen.until("at the first's top") { screen.scrollView?.offset == 0 }
      await model.disconnect()
    }

    /// The keyboard closes, or opens, and nothing else changes: the owner at the end of a long approval stays with it.
    @Test(arguments: [(120, 200), (200, 120)] as [(CGFloat, CGFloat)])
    func onlyTheRoomLeavesTheOwnerWhereTheyRead(_ from: CGFloat, _ to: CGFloat) async throws {
      let store = Store([Self.approval("a", Self.long)])
      store.room = from
      let (model, screen) = try await Self.hostOneScroll(store, height: 240)
      defer { screen.close() }
      try await screen.until("it scrolls") { (screen.scrollView?.end ?? 0) > 300 }
      try screen.scroll(by: try #require(screen.scrollView).end)
      try await screen.until("at the end") { screen.scrollView?.end == screen.scrollView?.offset }
      let before = try #require(screen.scrollView)
      store.room = to
      try await screen.until("the room changed") { screen.scrollView.map { $0.end != before.end } == true }
      let changed = ContinuousClock.now
      try await screen.until("a few frames") { ContinuousClock.now - changed > .milliseconds(200) }
      let after = try #require(screen.scrollView)
      #expect(after.offset == min(before.offset, after.end))
      await model.disconnect()
    }

    /// The iPhone's own chain of views. The owner is at the second approval's Allow once when the running turn's line
    /// under it goes. The list gets that much more, ends sooner, and goes to the first one's top, whose Allow once is
    /// then where the second's was: it is held for a second from then.
    @Test(arguments: [180, 190] as [CGFloat]) func aMoveOfItsOwnHoldsTheAnswers(
      _ height: CGFloat
    ) async throws {
      let store = Store([Self.approval("a", "rm -rf /"), Self.approval("b", "swift test")])
      store.line = true
      let (model, screen) = try await Self.hostOneScroll(store, width: 375, height: height) {
        AnyView(Phone(model: $0, store: $1))
      }
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] { screen.elements.filter { $0.label == "Allow once" } }
      try await screen.until("they can be answered") { allows().count == 2 && allows()[1].enabled }
      let list = try #require(
        screen.scrollViews.first { $0.contentView.bounds.height < ($0.documentView?.frame.height ?? 0) - 1 })
      list.contentView.scroll(
        to: CGPoint(x: 0, y: (list.documentView?.frame.height ?? 0) - list.contentView.bounds.height))
      list.reflectScrolledClipView(list.contentView)
      try await screen.until("a few frames", 0.3)
      #expect(allows()[1].enabled, "The owner's own scrolling holds nothing")
      let button = try #require(allows()[1].frame)
      store.line = false
      let gone = ContinuousClock.now
      try await screen.until("the first in its place") { allows()[0].frame?.intersects(button) == true }
      let live = allows()[0].enabled
      let point = CGPoint(
        x: button.midX, y: height - (try #require(allows()[0].frame).intersection(button).midY))
      screen.click(at: point)
      try await screen.until("a few frames", 0.2)
      if ContinuousClock.now - gone < .seconds(1) {
        #expect(!live, "Held")
        #expect(model.shownAnswerState(requestId: "a") == nil, "The press answered nothing")
      }
      try await screen.until("then live") { allows()[0].enabled }
      #expect(ContinuousClock.now - gone >= .seconds(1))
      await model.disconnect()
    }

    /// An approval and a question wait, each in its own list, the owner at the question's Send answer. A line comes
    /// under them, there is no room for each to have its least, and all of it is in one scroll: the approval is whole
    /// there, its Allow once where Send answer was, though no scroll has moved. Then the line goes, and each has its
    /// list again. Both times every answer is held in the layout that changes, for a second.
    @Test(arguments: [(298, 6), (304, 6), (310, 6)] as [(CGFloat, Int)])
    func anotherArrangementHoldsTheAnswers(_ height: CGFloat, _ length: Int) async throws {
      var approval = Self.approval("a", "rm -rf ~/Documents/reports")
      approval.payload = [
        "answerable": true,
        "request": [
          "command": "rm -rf ~/Documents/reports", "cwd": "/work",
          "reason": .string(
            String(repeating: "Clear the old ones that nobody reads any more now. ", count: length)),
        ],
      ]
      let store = Store([approval], questions: [Self.question("q")])
      let (model, screen) = try await Self.hostOneScroll(store, width: 375, height: height) { model, store in
        AnyView(OverField { Lists(model: model, store: store) })
      }
      defer { screen.close() }
      func button(_ label: String) -> HostedScreen.Element? { screen.elements.first { $0.label == label } }
      func areInOneScroll() -> Bool {
        screen.scrollViews.first.map { ($0.documentView?.frame.height ?? 0) > height + 1 } == true
      }
      func areLive() -> [Bool?] { ["Allow once", "Send answer"].map { button($0)?.enabled } }
      try await screen.until("they can be answered") { areLive() == [true, true] }
      #expect(!areInOneScroll())
      let list = try #require(screen.scrollViews.last)
      list.contentView.scroll(
        to: CGPoint(x: 0, y: (list.documentView?.frame.height ?? 0) - list.contentView.bounds.height))
      list.reflectScrolledClipView(list.contentView)
      try await screen.until("a few frames", 0.3)
      #expect(areLive() == [true, true], "The owner's own scrolling holds nothing")
      let send = try #require(button("Send answer")?.frame)

      store.line = true
      var changed = ContinuousClock.now
      try screen.layout("one scroll", until: areInOneScroll)
      #expect(areLive() == [false, false], "Held in that layout")
      let under = try #require(button("Allow once")?.frame).intersection(send)
      try #require(under.height > 2, "Allow once is where Send answer was")
      screen.click(at: CGPoint(x: under.midX, y: height - under.midY))
      try await screen.until("a few frames", 0.2)
      if ContinuousClock.now - changed < .seconds(1) {
        #expect(model.shownAnswerState(requestId: "a") == nil, "The press answered nothing")
      }
      try await screen.until("then live") { areLive() == [true, true] }
      #expect(ContinuousClock.now - changed >= .seconds(1))

      store.line = false
      changed = ContinuousClock.now
      try screen.layout("lists of their own") { !areInOneScroll() }
      #expect(areLive() == [false, false], "Held in that layout")
      try await screen.until("live again") { areLive() == [true, true] }
      #expect(ContinuousClock.now - changed >= .seconds(1))
      await model.disconnect()
    }

    /// The list comes to rest at its end by itself, with nothing to go to: that is a move too.
    @Test func comingToRestAtTheEndHoldsTheAnswers() async throws {
      let store = Store([Self.approval("a", Self.long)])
      store.room = 120
      let (model, screen) = try await Self.hostOneScroll(store, height: 240)
      defer { screen.close() }
      func allow() -> HostedScreen.Element? { screen.elements.first { $0.label == "Allow once" } }
      try await screen.until("it can be answered") { allow()?.enabled == true }
      try screen.scroll(by: try #require(screen.scrollView).end)
      try await screen.until("a few frames", 0.3)
      #expect(allow()?.enabled == true)
      let end = try #require(screen.scrollView).end
      store.room = 200
      let changed = ContinuousClock.now
      try await screen.until("at its new end") {
        screen.scrollView.map { $0.end < end && $0.offset == $0.end } == true
      }
      let live = allow()?.enabled
      if ContinuousClock.now - changed < .seconds(1) { #expect(live == false, "Held") }
      try await screen.until("then live") { allow()?.enabled == true }
      #expect(ContinuousClock.now - changed >= .seconds(1))
      await model.disconnect()
    }

    /// The owner is at the first approval's Allow once, with the heading of the second in view under it and nothing it
    /// asks. An error comes: the second is seen from its top, and does not get its buttons where the first's were.
    @Test(arguments: [46, 52, 58] as [CGFloat]) func aHeadingInViewIsNotWhatItAsks(
      _ shows: CGFloat
    )
      async throws
    {
      let command = String(repeating: "git push --force origin main && ", count: 9)
      let store = Store([Self.approval("a", Self.long), Self.approval("b", command)])
      let (model, screen) = try await Self.hostOneScroll(store, height: 150)
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] { screen.elements.filter { $0.label == "Allow once" } }
      func heading() -> CGRect? {
        screen.elements.filter { $0.label == "The agent wants to run a command" }.last?.frame
      }
      try await screen.until("they can be answered") {
        let buttons = allows()
        return buttons.count == 2 && buttons[1].enabled
      }
      // The card starts 16 points above its heading. Measure the old button only
      // when the requested part of the second card is actually in view.
      let distance = shows - (try #require(heading()).maxY + 16)
      try screen.scroll(by: distance)
      try await screen.until("the second heading at the requested depth") {
        guard let frame = heading(), abs(frame.maxY + 16 - shows) <= 0.5 else { return false }
        let buttons = allows()
        return buttons.count == 2 && buttons[0].frame != nil
      }
      let button = try #require(allows().first?.frame)
      let changed = ContinuousClock.now
      store.error = "It failed."
      // The hold starts when the cards redraw. A busy main actor can defer that first frame.
      try await screen.until("the error is present") { screen.has("recovery-message") }
      try await screen.until("the second approval is live again") {
        let buttons = allows()
        return buttons.count == 2 && buttons[1].enabled
      }
      #expect(ContinuousClock.now - changed >= .seconds(1))
      #expect(try #require(heading()).maxY + 16 <= 150.5, "The second from its top, not \(heading() as Any)")
      let under = allows().filter { $0.frame?.intersects(button) == true }
      #expect(under.isEmpty, "Nothing that answers is under the same point")
      await model.disconnect()
    }

    /// The heading fills the view alone, as at the largest text sizes, whatever the request asks by. That is not what
    /// it asks: an error, here a short one, does not take the owner past it to its buttons. Once it has been in view,
    /// it does, from the heading too.
    @Test(arguments: ["command", "path", "reason", "toolName", "question", "prompt"], [false, true])
    func aHeadingThatFillsTheViewIsNotWhatItAsks(_ asks: String, _ isRead: Bool) async throws {
      let store = Store([Self.asking(by: asks)])
      store.errorHeight = 10
      let (model, screen) = try await Self.hostOneScroll(store, height: 40)
      defer { screen.close() }
      let words = Self.words
      func ask() -> CGRect? { screen.elements.first { $0.label == words }?.frame }
      try await screen.until("it is there") { ask() != nil && (screen.scrollView?.end ?? 0) > 60 }
      let view = screen.window.host.bounds
      #expect(try #require(ask()).maxY <= 0, "The heading alone, not \(ask() as Any)")
      if isRead {
        try screen.scroll(by: view.midY - (try #require(ask())).midY)
        try await screen.until("what it asks") { ask().map { view.contains($0) } == true }
        try await screen.until("a few frames", 0.2)
        try screen.scroll(by: -(try #require(screen.scrollView)).offset)
        try await screen.until("back at the heading") { screen.scrollView?.offset == 0 }
        try await screen.until("a few frames", 0.2)
      }
      let end = try #require(screen.scrollView).end
      store.error = "It failed."
      try await screen.until("the error is there") { (screen.scrollView?.end ?? 0) > end }
      try await screen.until("a few frames", 0.3)
      let scroll = try #require(screen.scrollView)
      #expect(scroll.offset == (isRead ? scroll.end : 0), "\(asks): at \(scroll)")
      await model.disconnect()
    }

    /// The start of a long command is in view under its heading. That is enough at the standard text sizes, as it
    /// was; at the largest, where it is a few words, the command has to fill the view.
    @Test(
      arguments: [(.large, 0, true), (.accessibility5, 0, false), (.accessibility5, 60, true)]
        as [(DynamicTypeSize, CGFloat, Bool)])
    func aLongCommandIsReadByTheViewful(
      _ size: DynamicTypeSize, _ offset: CGFloat, _ isRead: Bool
    )
      async throws
    {
      let store = Store([Self.approval("a", Self.long)])
      store.errorHeight = 10
      let (model, screen) = try await Self.hostOneScroll(store, height: 100) {
        AnyView(OneScroll(model: $0, store: $1).environment(\.dynamicTypeSize, size))
      }
      defer { screen.close() }
      try await screen.until("it scrolls") { (screen.scrollView?.end ?? 0) > 300 }
      try screen.scroll(by: offset)
      try await screen.until("a few frames", 0.2)
      let end = try #require(screen.scrollView).end
      store.error = "It failed."
      try await screen.until("the error is there") { (screen.scrollView?.end ?? 0) > end }
      try await screen.until("a few frames", 0.3)
      let scroll = try #require(screen.scrollView)
      #expect(scroll.offset == (isRead ? scroll.end : 0), "At \(scroll)")
      await model.disconnect()
    }

    /// The iPhone's own scrolls, at the largest text: the command is read in the approvals' own list. Then a short
    /// error puts everything into the one scroll around it, which goes to the error. If the list never showed the
    /// command, that scroll stops at the approval's top.
    @Test(arguments: [true, false]) func whatItsOwnListShowedWasSeen(_ isRead: Bool) async throws {
      let store = Store([Self.approval("a", Self.long)])
      store.errorHeight = 80
      let (model, screen) = try await Self.hostOneScroll(store, width: 375, height: 120) {
        AnyView(Phone(model: $0, store: $1).environment(\.dynamicTypeSize, .accessibility5))
      }
      defer { screen.close() }
      func scrolls() -> [NSScrollView] {
        screen.scrollViews.filter { $0.contentView.bounds.height < ($0.documentView?.frame.height ?? 0) - 1 }
      }
      try await screen.until("the approval's own list scrolls") { scrolls().count == 1 }
      let list = try #require(scrolls().first)
      #expect(list !== screen.scrollViews.first, "Inside the one around it, which does not")
      for offset in isRead ? [100, 0] : [] as [CGFloat] {
        list.contentView.scroll(to: CGPoint(x: 0, y: offset))
        list.reflectScrolledClipView(list.contentView)
        try await screen.until("a few frames", 0.3)
      }
      store.error = "It failed."
      try await screen.until("in one scroll") { (screen.scrollView?.end ?? 0) > 100 }
      try await screen.until("a few frames", 0.3)
      let scroll = try #require(screen.scrollView)
      #expect(scroll.offset == (isRead ? scroll.end : LLA.Space.l), "At \(scroll)")
      await model.disconnect()
    }

    /// The owner is at the first question's field at the largest text, with some of the heading over it, when the
    /// keyboard takes some of the room. The list stays at the field, whether or not another question is under it.
    @Test(arguments: [1, 2]) func theKeyboardLeavesTheFieldInView(_ count: Int) async throws {
      let store = Store([Self.typed(count)])
      store.room = 90
      let (model, screen) = try await Self.hostOneScroll(store, height: 240) {
        AnyView(OneScroll(model: $0, store: $1).environment(\.dynamicTypeSize, .accessibility5))
      }
      defer { screen.close() }
      try await screen.until("it scrolls") { (screen.scrollView?.end ?? 0) > 40 }
      try screen.scroll(by: 10)
      try await screen.until("a few frames", 0.3)
      let end = try #require(screen.scrollView).end
      store.room = 70
      try await screen.until("less room") { (screen.scrollView?.end ?? 0) > end }
      try await screen.until("a few frames", 0.3)
      #expect(screen.scrollView?.offset == 10)
      await model.disconnect()
    }

    /// The question is in view and its field is not, whole: the question is what it asks, so it has been read.
    @Test func aQuestionsFieldIsNotWhatItAsks() async throws {
      let store = Store([Self.typed(1)])
      store.errorHeight = 10
      let (model, screen) = try await Self.hostOneScroll(store, height: 90) {
        AnyView(OneScroll(model: $0, store: $1).environment(\.dynamicTypeSize, .accessibility5))
      }
      defer { screen.close() }
      try await screen.until("it scrolls") { (screen.scrollView?.end ?? 0) > 40 }
      let question = try #require(screen.elements.first { $0.label == "Which folder?" }?.frame)
      #expect(screen.window.host.bounds.contains(question), "\(question)")
      try await screen.until("a few frames", 0.2)
      let end = try #require(screen.scrollView).end
      store.error = "It failed."
      try await screen.until("the error is there") { (screen.scrollView?.end ?? 0) > end }
      try await screen.until("a few frames", 0.3)
      let scroll = try #require(screen.scrollView)
      #expect(scroll.offset == scroll.end, "At \(scroll)")
      await model.disconnect()
    }

    /// The view is made with the error there: what it asks was never on screen, so it is seen from its top.
    @Test func anErrorFromTheStartIsNoReasonToSkipAnApproval() async throws {
      let store = Store([Self.approval("a", Self.long)])
      store.error = "It failed."
      let (model, screen) = try await Self.hostOneScroll(store, height: 160)
      defer { screen.close() }
      try await screen.until("a few frames", 0.4)
      #expect((screen.scrollView?.offset ?? .infinity) <= LLA.Space.l)
      await model.disconnect()
    }

    /// The owner at the end of one long approval stays there when the error under it is dismissed.
    @Test func anErrorThatGoesLeavesTheOwnerWhereTheyRead() async throws {
      let store = Store([Self.approval("a", Self.long)])
      let (model, screen) = try await Self.hostOneScroll(store, height: 160)
      defer { screen.close() }
      try await screen.until("it scrolls") { (screen.scrollView?.end ?? 0) > 300 }
      let end = try #require(screen.scrollView).end
      store.error = "It failed."
      try await screen.until("the error is seen") {
        screen.scrollView.map { $0.offset > end } == true
      }
      try await screen.until("a few frames", 0.3)
      store.error = nil
      try await screen.until("the error gone") { screen.scrollView?.end == end }
      try await screen.until("a few frames", 0.3)
      #expect(screen.scrollView?.offset == end)
      await model.disconnect()
    }

    /// Three approvals, the first in view with some of the second, and an error comes under them. The view does not go
    /// past the second, which had not been whole in view: it stops at its top, and no buttons are in view without
    /// their words.
    @Test func anErrorShowsNoButtonsWithoutTheirWords() async throws {
      let store = Store([
        Self.approval("a", "swift test"), Self.approval("b", "git push"), Self.approval("c", "rm -rf /"),
      ])
      let (model, screen) = try await Self.hostOneScroll(store, height: 240)
      defer { screen.close() }
      func headings() -> [CGRect] {
        screen.elements.filter { $0.label == "The agent wants to run a command" }.compactMap(\.frame)
      }
      func allows() -> [HostedScreen.Element] { screen.elements.filter { $0.label == "Allow once" } }
      try await screen.until("they can be answered") { allows().count == 3 && allows()[0].enabled }
      let view = screen.window.host.bounds
      #expect(try #require(allows()[1].frame).minY < 0, "The second's buttons are not in view")
      store.error = "It failed."
      try await screen.until("the second from its top") {
        headings().count == 3 && abs(view.maxY - headings()[1].maxY - 20) < 20
      }
      try await screen.until("then live") { allows().allSatisfy(\.enabled) }
      for (words, button) in zip(headings(), allows().compactMap(\.frame)) where view.intersects(button) {
        #expect(view.contains(words), "\(button) without \(words)")
      }
      try screen.scroll(by: try #require(screen.scrollView).end - (screen.scrollView?.offset ?? 0))
      try await screen.until("the error, one scroll away") {
        screen.frame("recovery-message").map { view.contains($0) } == true
      }
      await model.disconnect()
    }

    /// The only approval gives way to an error, from its top and from the button that failed at its end.
    @Test(arguments: [false, true]) func anErrorUnderTheOnlyApprovalIsSeen(
      _ atTheEnd: Bool
    )
      async throws
    {
      let store = Store([Self.approval("a", Self.long)])
      let (model, screen) = try await Self.hostOneScroll(store, height: 240)
      defer { screen.close() }
      try await screen.until("it scrolls") { (screen.scrollView?.end ?? 0) > 300 }
      if atTheEnd {
        try screen.scroll(by: try #require(screen.scrollView).end)
        try await screen.until("at the end") { screen.scrollView?.end == screen.scrollView?.offset }
      }
      store.error = "It failed."
      try await screen.until("the error is seen") {
        screen.frame("recovery-message").map { screen.window.host.bounds.contains($0) } == true
      }
      await model.disconnect()
    }

    /// An error that is there from the start is gone to, and so is the next, and not one that has been seen.
    @Test func eachErrorIsGoneToOnce() async throws {
      let store = Store([])
      store.error = "It failed."
      let screen = HostedScreen(Boxes(store: store, heights: [200]), size: CGSize(width: 100, height: 100))
      defer { screen.close() }
      try await screen.until("the first") { screen.scrollView?.offset == 200 }
      try await screen.until("a few frames", 0.2)
      try screen.scroll(by: -150)
      try await screen.until("the owner's own") { screen.scrollView?.offset == 50 }
      try await screen.until("a few frames", 0.2)
      #expect(screen.scrollView?.offset == 50)
      store.error = "Again."
      try await screen.until("the second") { screen.scrollView?.offset == 200 }
    }

    /// The requests were in a list of their own that showed only the first, and are whole in the one scroll once the
    /// error is there: the second is where the view was, but it was not seen.
    @Test(arguments: [(100, 110), (270, 200)] as [(CGFloat, CGFloat)])
    func whatItsOwnListHidWasNotSeen(_ list: CGFloat, _ offset: CGFloat) async throws {
      let store = Store([])
      store.room = list
      let screen = HostedScreen(
        Boxes(store: store, heights: [110, 160], error: 230), size: CGSize(width: 100, height: 300))
      defer { screen.close() }
      try await screen.until("a few frames", 0.2)
      #expect(screen.scrollView?.offset == 0)
      store.error = "It failed."
      store.room = nil
      try await screen.until("gone to") { screen.scrollView?.offset == offset }
      try await screen.until("a few frames", 0.2)
      #expect(screen.scrollView?.offset == offset)
    }

    /// The owner scrolls on while the answers are held, and it is not undone.
    @Test func scrollingWhileTheAnswersAreHeldIsNotUndone() async throws {
      let store = Store(["a", "b", "c"].map { Self.approval($0, Self.long) })
      let (model, screen) = try await Self.host(store)
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] {
        screen.elements.filter { $0.label == "Allow once" }
      }
      try await screen.until("they can be answered") { allows().count == 3 && allows()[2].enabled }
      try screen.scroll(by: try #require(screen.scrollView).end)
      try await screen.until("at the end") { screen.scrollView?.end == screen.scrollView?.offset }
      let end = try #require(screen.scrollView).end
      store.requests.removeLast()
      try await screen.until("at the second") {
        screen.scrollView.map { $0.end < end && $0.offset < $0.end - 100 } == true
      }
      let offset = try #require(screen.scrollView).offset
      // A turn of the wheel in the very frame of the scroll is lost to it.
      let settled = ContinuousClock.now
      try await screen.until("a few frames") { ContinuousClock.now - settled > .milliseconds(100) }
      try screen.wheel(by: 90)
      try await screen.until("scrolled on") { (screen.scrollView?.offset ?? 0) > offset + 40 }
      try await screen.until("then live") { allows().last?.enabled == true }
      #expect((screen.scrollView?.offset ?? 0) > offset + 40)
      await model.disconnect()
    }

    private static let long = String(
      repeating: "git log --oneline --graph --decorate --all ", count: 60)

    private static let words = "rm -rf ~/Documents"

    /// A request of `count` questions, each answered in a field.
    private static func typed(_ count: Int) -> RuntimeRequest {
      RuntimeRequest(
        id: "a", nativeRequestId: "a", threadId: "t1", adapterGeneration: 1, kind: .userQuestion,
        payload: [
          "answerable": true,
          "request": [
            "questions": .array(
              ["Which folder?", "Which branch?"].prefix(count).map {
                ["id": .string($0), "header": "A choice", "question": .string($0)]
              })
          ],
        ])
    }

    /// A request whose card says what it asks in one place only.
    private static func asking(by asks: String) -> RuntimeRequest {
      switch asks {
      case "question":
        RuntimeRequest(
          id: "a", nativeRequestId: "a", threadId: "t1", adapterGeneration: 1, kind: .userQuestion,
          payload: [
            "answerable": true,
            "request": [
              "questions": [["id": "q", "header": .string(words), "question": "Shall it?"]]
            ],
          ])
      case "prompt":
        RuntimeRequest(
          id: "protocol.prompt.a", nativeRequestId: "a", threadId: "t1", adapterGeneration: 1,
          kind: .toolPermission, payload: ["answerable": true, "detail": .string(words)])
      default:
        RuntimeRequest(
          id: "a", nativeRequestId: "a", threadId: "t1", adapterGeneration: 1, kind: .toolPermission,
          payload: ["answerable": true, "request": [asks: .string(words)]])
      }
    }

    private static func host(_ store: Store) async throws -> (WorkspaceModel, HostedScreen) {
      let model = try await PhoneFixture.model(
        PhoneFixture.transport(
          threads: [PhoneFixture.thread()],
          requests: ["a", "b", "c", "new"].map { approval($0, long) }),
        clock: TestClock())
      return (
        model,
        HostedScreen(Shell(model: model, store: store), size: CGSize(width: 600, height: 500))
      )
    }

    private static func hostOneScroll(
      _ store: Store, coming: [RuntimeRequest] = [], width: CGFloat = 340, height: CGFloat = 120,
      as cards: (WorkspaceModel, Store) -> AnyView = { AnyView(OneScroll(model: $0, store: $1)) }
    ) async throws -> (WorkspaceModel, HostedScreen) {
      let model = try await PhoneFixture.model(
        PhoneFixture.transport(
          threads: [PhoneFixture.thread()], requests: store.requests + store.questions + coming),
        clock: TestClock())
      return (
        model,
        HostedScreen(cards(model, store), size: CGSize(width: width, height: height))
      )
    }

    /// Scrolls to the last question's Send answer, and says where it is.
    private static func atTheEnd(of screen: HostedScreen) async throws -> CGRect {
      func send() -> HostedScreen.Element? { screen.elements.last { $0.label == "Send answer" } }
      try await screen.until("it can be answered") { send()?.enabled == true }
      try screen.scroll(by: try #require(screen.scrollView).end)
      try await screen.until("at its end") {
        screen.scrollView.map { $0.end > 100 && $0.end == $0.offset } == true
          && send()?.frame.map { screen.window.host.bounds.contains($0) } == true
      }
      return try #require(send()?.frame)
    }

    private static let title = "Which one of these should it be?"

    private static func question(_ id: String) -> RuntimeRequest {
      RuntimeRequest(
        id: id, nativeRequestId: id, threadId: "t1", adapterGeneration: 1, kind: .userQuestion,
        payload: [
          "answerable": true, "method": "request_user_input_async",
          "request": AsyncQuestions.requestPayload(
            itemId: id,
            questions: [
              ["title": .string(title), "options": ["One", "Two", "Three"]],
              ["title": "And which of these after it?", "options": ["One", "Two", "Three"]],
            ]),
        ])
    }

    /// The cards a phone has in one scroll, in the order it has them. The composer that puts them there does not
    /// build on the Mac.
    private struct OneScroll: View {
      let model: WorkspaceModel
      let store: Store
      @State private var hold = AnswerHoldBox(interval: AnswerHold.interval)
      @State private var ended: Date?
      @State private var seenError: String?
      var body: some View {
        let _ = ended
        let _ = hold.note(
          .docked(store.requests + store.questions, answers: [], continuity: .available, error: store.error)
        )
        DockedScroll {
          VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: LLA.Space.m) {
              ForEach(store.requests) {
                RuntimeRequestCard(model: model, request: $0).dockedRequest($0.id)
              }
            }
            if store.banner { ContinuityBanner(model: model, thread: Self.missing) }
            ForEach(store.questions) {
              AsyncQuestionForm(model: model, request: $0).dockedRequest($0.id)
            }
            if let error = store.error, let height = store.errorHeight {
              Color.clear.frame(height: height).dockedError(isNew: error != seenError)
            } else if let error = store.error {
              ThreadErrorNotice(error: error, failure: nil, remedy: nil, perform: { _ in }, dismiss: {})
                .dockedError(isNew: error != seenError)
            }
          }
        }
        .frame(maxHeight: store.room)
        .task(id: store.error) { seenError = store.error }
        .environment(\.answersHeld, hold.holds)
        .redraws(atEndOf: hold, ended: $ended)
      }
      static let missing: ConversationThread = {
        var thread = PhoneFixture.thread()
        thread.continuity = .missing
        return thread
      }()
    }

    /// The iPhone's chain: a list of the approvals and the notices under it share the room.
    private struct Phone: View {
      let model: WorkspaceModel
      let store: Store
      @State private var seenError: String?
      var body: some View {
        OverField {
          SharedRoom(most: LLA.Metrics.requestsMaxHeight) {
            DockedScroll {
              VStack(alignment: .leading, spacing: LLA.Space.m) {
                ForEach(store.requests) {
                  RuntimeRequestCard(model: model, request: $0).dockedRequest($0.id)
                }
              }
              .padding(.horizontal, LLA.Metrics.margin)
              .padding(.vertical, LLA.Space.l)
            }
          }
          .layoutPriority(-1)
          Hairline()
          if store.line {
            SharedRoom {
              ScrollView {
                Text("A turn is running. What you send joins it.").llaCaption()
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .padding(.top, LLA.Space.s)
                  .padding(.bottom, 1)
              }
            }
            .padding(.bottom, -1)
          }
          if let error = store.error, let height = store.errorHeight {
            Color.clear.frame(height: height).dockedError(isNew: error != seenError)
          }
        }
        .task(id: store.error) { seenError = store.error }
      }
    }

    /// The iPhone's approvals and question, each with its list and the iPhone's least height, and a line under them.
    private struct Lists: View {
      let model: WorkspaceModel
      let store: Store
      @State private var hold = AnswerHoldBox(interval: AnswerHold.interval)
      @State private var ended: Date?
      @Environment(\.answersHeld) private var heldAround
      private static let least: CGFloat = 77
      var body: some View {
        let _ = ended
        let _ = hold.note(
          .docked(store.requests + store.questions, answers: [], continuity: .available, error: nil))
        Group {
          SharedRoom(most: LLA.Metrics.requestsMaxHeight, least: Self.least) {
            DockedScroll {
              VStack(alignment: .leading, spacing: LLA.Space.m) {
                ForEach(store.requests) {
                  RuntimeRequestCard(model: model, request: $0).dockedRequest($0.id)
                }
              }
              .padding(.horizontal, LLA.Metrics.margin)
              .padding(.vertical, LLA.Space.l)
            }
          }
          .layoutPriority(-1)
          Hairline()
          LLACard(fill: .bg) {
            VStack(alignment: .leading, spacing: LLA.Space.m) {
              Text("Codex is asking").font(LLAFont.bodyStrong)
              SharedRoom(most: LLA.Metrics.requestsMaxHeight, least: Self.least) {
                DockedScroll {
                  ForEach(store.questions) {
                    AsyncQuestionForm(model: model, request: $0).dockedRequest($0.id)
                  }
                }
              }
            }
          }
          .padding(.horizontal, LLA.Metrics.margin)
          .padding(.top, LLA.Space.s)
          .layoutPriority(-1)
        }
        .environment(\.answersHeld, hold.holds || heldAround)
        .redraws(atEndOf: hold, ended: $ended)
        if store.line {
          SharedRoom(least: Self.least) {
            ScrollView {
              Text("A turn is running. What you send joins it.").llaCaption()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, LLA.Space.s)
                .padding(.bottom, 1)
            }
          }
          .padding(.bottom, -1)
        }
      }
    }

    /// Requests of exact heights, in a list `store.room` tall or whole, and an error.
    private struct Boxes: View {
      let store: Store
      let heights: [CGFloat]
      var error: CGFloat = 300
      @State private var seenError: String?
      var body: some View {
        DockedScroll {
          VStack(spacing: 0) {
            if let list = store.room {
              DockedScroll { boxes }.frame(height: list)
            } else {
              boxes
            }
            if let shown = store.error {
              Color.clear.frame(height: error).dockedError(isNew: shown != seenError)
            }
          }
        }
        .task(id: store.error) { seenError = store.error }
      }
      private var boxes: some View {
        VStack(spacing: 0) {
          ForEach(heights.indices, id: \.self) {
            Color.clear.frame(height: heights[$0]).dockedRequest("\($0)")
          }
        }
      }
    }

    @MainActor @Observable final class Store {
      var requests: [RuntimeRequest]
      var questions: [RuntimeRequest]
      var banner = false
      var line = false
      var error: String?
      /// Of an error drawn as an empty space, to be shorter than the view. Nil draws the notice.
      var errorHeight: CGFloat?
      var room: CGFloat?
      init(_ requests: [RuntimeRequest], questions: [RuntimeRequest] = []) {
        self.requests = requests
        self.questions = questions
      }
    }

    private struct Shell: View {
      let model: WorkspaceModel
      let store: Store
      var body: some View {
        VStack(spacing: 0) {
          Color.clear
          DockedCards(model: model, thread: PhoneFixture.thread(), requests: store.requests)
        }
      }
    }
  }

  extension HostedScreen {
    fileprivate func until(_ what: String, _ seconds: Double) async throws {
      let from = ContinuousClock.now
      try await until(what) { ContinuousClock.now - from > .seconds(seconds) }
    }

    /// Turns the wheel over the one scroll view, as the owner does: a scroll the view hears of as its own.
    fileprivate func wheel(by points: CGFloat) throws {
      func find(_ view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first
      }
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-points), wheel2: 0,
        wheel3: 0)
      find(window.host)?.scrollWheel(with: try #require(event.flatMap(NSEvent.init(cgEvent:))))
    }

    fileprivate var scrollViews: [NSScrollView] {
      func all(_ view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all)
      }
      return all(window.host)
    }

    /// Where the one scroll view stands, and the furthest it can go.
    fileprivate var scrollView: (offset: CGFloat, end: CGFloat)? {
      func find(_ view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first
      }
      guard let scroll = find(window.host), let content = scroll.documentView else { return nil }
      return (
        scroll.contentView.bounds.minY,
        max(0, content.frame.height - scroll.contentView.bounds.height)
      )
    }
  }
#endif
