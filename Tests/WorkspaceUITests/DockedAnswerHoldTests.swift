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

    /// The rule itself, over every way up to three approvals and a question can come, go and take each other's
    /// place, with what is over and between them and the room growing and shrinking in the same pass: no request in
    /// view has its start cut off, unless it is the one that was and stands where it stood, or it is the one that was
    /// and nothing but the room changed. Where that is so without the scroll it is left alone. An error that comes
    /// in the same pass is gone to, unless a request whose start was not seen just before would be cut: then to that
    /// one's top.
    @Test func noRequestIsCutUnlessItStandsWhereItStood() {
      func lists(_ ids: [String], upTo most: Int) -> [[String]] {
        guard most > 0 else { return [[]] }
        return [[]]
          + ids.flatMap { id in lists(ids.filter { $0 != id }, upTo: most - 1).map { [id] + $0 } }
      }
      func drawing(
        _ approvals: [String], _ question: [String], _ heights: [String: CGFloat], notice: CGFloat,
        room: CGFloat
      ) -> DockedDrawing {
        var y: CGFloat = 16
        var requests: [DockedDrawing.Request] = []
        for id in approvals + question {
          if question.contains(id) { y += notice }
          let height = heights[id] ?? 130
          requests.append(.init(id: id, top: y, bottom: y + height))
          y += height + 12
        }
        return DockedDrawing(requests: requests, height: y + 40, room: room, offset: 0)
      }
      let sizes: [[String: CGFloat]] = [
        ["a": 60, "b": 400, "q": 300], ["a": 400, "b": 60, "new": 500],
      ]
      var checked = 0
      var wrong: [String] = []
      // Each way was taken.
      var (stays, goes, short) = (0, 0, 0)
      func check(_ old: DockedDrawing, _ new: DockedDrawing) {
        checked += 1
        let next = new.next(after: old)
        // Where the list has to end up by itself, and where it goes.
        let itself = min(max(old.offset > new.end ? old.offset : new.offset, 0), new.end)
        let stood = old.offset > new.end ? old.offset : itself
        let onlyTheRoom =
          old.requests == new.requests && old.height == new.height && old.room != new.room
        func cut(_ offset: CGFloat) -> Bool {
          new.requests.contains { request in
            request.top < offset - 0.5 && request.bottom > offset + 0.5
              && !old.requests.contains {
                $0.id == request.id && $0.top < stood - 0.5 && $0.bottom > stood + 0.5
                  && (onlyTheRoom || abs(($0.top - stood) - (request.top - offset)) <= 0.5)
              }
          }
        }
        let after = next ?? itself
        if cut(after) || after < 0 || after > new.end || (next != nil) != cut(itself) {
          wrong.append("\(old) then \(new): \(String(describing: next))")
        }
        if onlyTheRoom, next == nil, after > 0 { stays += 1 }
      }
      func checkAnError(_ old: DockedDrawing, _ new: DockedDrawing, tall: CGFloat) {
        checked += 1
        var new = new
        new.newError = new.height
        new.height += tall
        let error = min(new.height - tall, new.end)
        let next = new.next(after: old)
        func unseen(_ request: DockedDrawing.Request) -> Bool {
          let line = min(LLA.Metrics.control, old.room / 2)
          return !old.requests.contains {
            $0.id == request.id && $0.bottom > old.offset + 0.5
              && $0.top + line <= old.offset + old.room + 0.5
          }
        }
        func cut(_ offset: CGFloat) -> DockedDrawing.Request? {
          new.requests.first { $0.top < offset - 0.5 && $0.bottom > offset + 0.5 }
        }
        let stops = cut(error).flatMap { unseen($0) ? $0 : nil }
        if next != (stops?.top ?? error) || next.flatMap(cut).map(unseen) == true {
          wrong.append("\(old) then the error of \(new): \(String(describing: next))")
        }
        if stops == nil { goes += 1 } else { short += 1 }
      }
      for before in lists(["a", "b", "c"], upTo: 3) where before == before.sorted() {
        for after in lists(["a", "b", "c", "new"], upTo: 3) {
          for (asked, asks) in [([], []), ([], ["q"]), (["q"], []), (["q"], ["q"]), (["q"], ["r"])] {
            for (index, room) in [(0, (77, 77)), (1, (240, 240)), (2, (240, 77)), (3, (77, 240))]
              as [(Int, (CGFloat, CGFloat))]
            {
              for size in 0..<4 {
                var old = drawing(
                  before, asked, sizes[size % 2], notice: index % 2 == 0 ? 90 : 0, room: room.0)
                var new = drawing(
                  after, asks, sizes[size / 2], notice: size < 2 ? 0 : 90, room: room.1)
                for part in [0, 0.2, 0.45, 0.7, 0.9, 1] {
                  old.offset = (old.end * part).rounded()
                  new.offset = old.offset
                  check(old, new)
                  for tall in [60, 300] as [CGFloat] { checkAnError(old, new, tall: tall) }
                  // The owner scrolls in the same pass.
                  new.offset = min(old.offset + 55, new.end)
                  check(old, new)
                }
              }
            }
          }
        }
      }
      #expect(checked > 100_000)
      #expect(stays > 0 && goes > 0 && short > 0, "\(stays), \(goes), \(short)")
      #expect(wrong.isEmpty, "\(wrong.count) of \(checked), first \(wrong.first ?? "")")
    }

    /// The owner's own scrolling is no change, wherever it stops, past the end too.
    @Test func theOwnersScrollingIsLeftAlone() {
      var old = DockedDrawing(
        requests: [.init(id: "a", top: 0, bottom: 400), .init(id: "b", top: 412, bottom: 812)],
        height: 812, room: 240, offset: 0)
      for offset in stride(from: -40, through: 640, by: 20) as StrideThrough<CGFloat> {
        var new = old
        new.offset = offset
        #expect(new.next(after: old) == nil)
        old = new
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

    /// Three approvals, the first in view, and an error comes under them. The third, which was not in view, is not
    /// left with its buttons under the finger and its words over the edge: the view stops at its top.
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
      #expect(!view.intersects(headings()[2]), "The third is not in view")
      store.error = "It failed."
      try await screen.until("the third from its top") {
        headings().last.map { view.maxY - $0.maxY > -1 && view.maxY - $0.maxY < 40 } == true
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
    @Test(arguments: [(100, 110), (180, 200)] as [(CGFloat, CGFloat)])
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
      _ store: Store, coming: [RuntimeRequest] = [], height: CGFloat = 120
    ) async throws -> (WorkspaceModel, HostedScreen) {
      let model = try await PhoneFixture.model(
        PhoneFixture.transport(
          threads: [PhoneFixture.thread()], requests: store.requests + store.questions + coming),
        clock: TestClock())
      return (
        model,
        HostedScreen(OneScroll(model: model, store: store), size: CGSize(width: 340, height: height))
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
            if let error = store.error {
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
      var error: String?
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
