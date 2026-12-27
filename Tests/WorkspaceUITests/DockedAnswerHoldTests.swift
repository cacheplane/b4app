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

    /// Cards taller than the list. The list is scrolled to the first approval's buttons, which goes. The second's command is
    /// at the top, and its Allow once is off, then on.
    @Test func theNextRequestStartsAtItsTopWithItsAnswersHeld() async throws {
      let long = String(repeating: "git log --oneline --graph --decorate --all ", count: 60)
      let store = Store([Self.approval("a", long), Self.approval("b", long)])
      let model = try await PhoneFixture.model(
        PhoneFixture.transport(threads: [PhoneFixture.thread()], requests: store.requests),
        clock: TestClock())
      let screen = HostedScreen(Shell(model: model, store: store), size: CGSize(width: 600, height: 500))
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] { screen.elements.filter { $0.label == "Allow once" } }
      try await screen.until("the first can be answered") { allows().first?.enabled == true }
      let top = try #require(allows().first?.frame?.minY)
      // Past where the second alone ends.
      try screen.scroll(by: 700)
      try await screen.until("scrolled down") { abs((allows().first?.frame?.minY ?? top) - top) > 40 }
      store.requests.removeFirst()
      try await screen.until("the second alone") { allows().count == 1 }
      #expect(allows().first?.enabled == false, "Held")
      let list = try #require(screen.frame("runtime-requests"))
      let heading = try #require(
        screen.elements.first { $0.label == "The agent wants to run a command" }?.frame)
      #expect(abs(list.maxY - heading.maxY) < 40, "Its heading at the top: \(heading) in \(list)")
      try await screen.until("then live", timeout: .seconds(5)) { allows().first?.enabled == true }
      await model.disconnect()
    }

    /// The place that is read next: the first that another request has come to.
    @Test(
      arguments: [
        (["a", "b", "c"], ["b", "c"], 0), (["a", "b", "c"], ["a", "c"], 1),
        (["a", "b", "c"], ["a", "b"], nil),
        // Two at once, and one that takes the place of one gone.
        (["a", "b", "c", "d"], ["b", "d"], 0), (["a", "b", "c", "d"], ["a", "d"], 1),
        (["a", "b", "c"], ["a"], nil), (["a", "b"], ["a", "new"], 1),
        // A new one, over them, between them and after them.
        (["a", "b"], ["new", "a", "b"], 0), (["a", "b"], ["a", "new", "b"], 1),
        (["a", "b"], ["a", "b", "new"], nil),
        ([], ["a"], nil), (["a"], [], nil), (["a", "b"], ["a", "b"], nil),
      ] as [([String], [String], Int?)])
    func thePlaceAnotherRequestHasComeTo(_ old: [String], _ new: [String], _ place: Int?) {
      #expect(DockedPlaces.taken(from: [old], to: [new]) == place)
      // Under other requests in the one scroll, or over them.
      #expect(DockedPlaces.taken(from: [["r"], old], to: [["r"], new]) == place.map { $0 + 1 })
    }

    /// Where the scroll goes, with three requests 800 tall in a list 240 tall. Nil stays.
    @Test(
      arguments: [
        // The third goes. From its buttons, from where the shorter list ends, and from the first.
        (["a", "b", "c"], ["a", "b"], 2160, 1360, 800), (["a", "b", "c"], ["a", "b"], 1361, 1360, 800),
        (["a", "b", "c"], ["a", "b"], 1360, 1360, nil), (["a", "b", "c"], ["a", "b"], 0, 1360, nil),
        // Two at once.
        (["a", "b", "c"], ["a"], 2160, 560, 0), (["a", "b", "c"], ["a"], 300, 560, nil),
        // The one now last is shorter than the list, which ends with it.
        (["a", "b", "c"], ["a", "b"], 1500, 700, 700), (["a", "b", "c"], ["a"], 2160, 0, 0),
        // The only one, one added, and none that changed.
        (["a"], [], 560, 0, nil), (["a", "b"], ["a", "b", "c"], 1360, 2160, nil),
        (["a", "b"], ["a", "b"], 1360, 1000, nil),
        // Another takes a place, wherever the scroll stood.
        (["a", "b", "c"], ["b", "c"], 560, 1360, 0), (["a", "b", "c"], ["a", "c"], 0, 1360, 800),
        (["a", "b", "c"], ["a", "c"], 1360, 700, 700),
      ] as [([String], [String], CGFloat, CGFloat, CGFloat?)])
    func whereTheScrollGoes(
      _ old: [String], _ new: [String], from offset: CGFloat, end: CGFloat, to next: CGFloat?
    ) {
      let tops: [String: CGFloat] = ["a": 0, "b": 800, "c": 1600]
      #expect(DockedPlaces.next(from: [old], to: [new], tops: tops, offset: offset, end: end) == next)
      #expect(
        DockedPlaces.next(from: [old, []], to: [new, []], tops: tops, offset: offset, end: end) == next)
    }

    /// The last request goes with a question under it: in their own list the one before it is next, and in the one
    /// scroll the question.
    @Test func theLastRequestOverAQuestion() {
      let tops: [String: CGFloat] = ["a": 0, "b": 800, "q": 1600]
      #expect(
        DockedPlaces.next(from: [["a", "b"]], to: [["a"]], tops: tops, offset: 1300, end: 560) == 0)
      #expect(
        DockedPlaces.next(
          from: [["a", "b"], ["q"]], to: [["a"], ["q"]], tops: tops, offset: 1300, end: 1360) == 800)
      #expect(
        DockedPlaces.next(
          from: [["a", "b"], ["q"]], to: [["a", "b"], []], tops: tops, offset: 2160, end: 1360) == 800,
        "The question goes: the request over it")
    }

    /// In the one scroll Codex's questions stand under the requests.
    @Test func thePlacesOfTwoLists() {
      #expect(DockedPlaces.taken(from: [["a"], ["q"]], to: [[], ["q"]]) == 0, "The question is next")
      #expect(
        DockedPlaces.taken(from: [["a", "b"], ["q"]], to: [["a"], ["q"]]) == 1, "And after another request")
      #expect(
        DockedPlaces.taken(from: [["a"], ["q"]], to: [["a", "b"], ["q"]]) == nil,
        "Added at the end of its list")
    }

    /// Three cards taller than the list, scrolled to the second's buttons. The second goes, and what
    /// takes its place starts at its top, with the first still over it.
    @Test(arguments: [["a", "c"], ["a", "new"], ["a", "new", "c"]])
    func theRequestAfterALaterOneStartsAtItsTop(_ left: [String]) async throws {
      let long = String(repeating: "git log --oneline --graph --decorate --all ", count: 60)
      let store = Store(["a", "b", "c"].map { Self.approval($0, long) })
      let model = try await PhoneFixture.model(
        PhoneFixture.transport(
          threads: [PhoneFixture.thread()], requests: store.requests + [Self.approval("new", long)]),
        clock: TestClock())
      let screen = HostedScreen(Shell(model: model, store: store), size: CGSize(width: 600, height: 500))
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] { screen.elements.filter { $0.label == "Allow once" } }
      try await screen.until("they can be answered") { allows().count == 3 && allows()[1].enabled }
      let list = try #require(screen.frame("runtime-requests"))
      let down = try #require(allows()[1].frame).midY
      try screen.scroll(by: abs(down - list.midY))
      try await screen.until("at the second's buttons") {
        abs((allows()[1].frame?.midY ?? .infinity) - list.midY) < 60
      }
      let button = try #require(allows()[1].frame)
      store.requests = left.map { Self.approval($0, long) }
      try await screen.until("the second gone") { allows().count == left.count && !allows()[1].enabled }
      let heading = try #require(
        screen.elements.filter { $0.label == "The agent wants to run a command" }[1].frame)
      #expect(abs(list.maxY - heading.maxY) < 40, "Its heading at the top: \(heading) in \(list)")
      try await screen.until("then live", timeout: .seconds(5)) { allows()[1].enabled }
      #expect(try #require(allows()[1].frame).intersects(button) == false, "Not under the same point")
      await model.disconnect()
    }

    /// Three cards taller than the list, scrolled to the third's buttons, which goes with nothing after it, alone or
    /// with the second. The shorter list cannot stay there: the one now last starts at its top, and where it ends
    /// at once, with its buttons where the third's were, is not what its live buttons are seen with.
    @Test(arguments: [["a", "b"], ["a"]])
    func theRequestBeforeTheLastStartsAtItsTop(_ left: [String]) async throws {
      let store = Store(["a", "b", "c"].map { Self.approval($0, Self.long) })
      let (model, screen) = try await Self.host(store)
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] { screen.elements.filter { $0.label == "Allow once" } }
      try await screen.until("they can be answered") { allows().count == 3 && allows()[2].enabled }
      let list = try #require(screen.frame("runtime-requests"))
      let scroll = try #require(screen.scrollView)
      try screen.scroll(by: scroll.end)
      try await screen.until("at the third's buttons") {
        screen.scrollView?.end == screen.scrollView?.offset && list.intersects(allows()[2].frame ?? .zero)
      }
      let button = try #require(allows()[2].frame)
      store.requests.removeAll { !left.contains($0.id) }
      try await screen.until("the third gone") {
        allows().count == left.count && allows().last?.enabled == false
      }
      try await screen.until("then live", timeout: .seconds(5)) { allows().last?.enabled == true }
      let heading = try #require(
        screen.elements.last { $0.label == "The agent wants to run a command" }?.frame)
      #expect(abs(list.maxY - heading.maxY) < 40, "Its heading at the top: \(heading) in \(list)")
      #expect(try #require(allows().last?.frame).intersects(button) == false, "Not under the same point")
      await model.disconnect()
    }

    /// Where the shorter list holds what is in view the owner stays with it.
    @Test(arguments: [(["a", "b"], 300), (["a", "b"], 1000), (["a"], 300)] as [([String], CGFloat)])
    func aRequestThatGoesOutOfViewMovesNothing(_ left: [String], _ offset: CGFloat) async throws {
      let store = Store(["a", "b", "c"].map { Self.approval($0, Self.long) })
      let (model, screen) = try await Self.host(store)
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] { screen.elements.filter { $0.label == "Allow once" } }
      try await screen.until("they can be answered") { allows().count == 3 && allows()[2].enabled }
      try screen.scroll(by: offset)
      try await screen.until("scrolled down") { (screen.scrollView?.offset ?? 0) > offset - 1 }
      let before = try #require(screen.scrollView).offset
      store.requests.removeAll { !left.contains($0.id) }
      try await screen.until("the last gone") {
        allows().count == left.count && allows().last?.enabled == false
      }
      try await screen.until("then live", timeout: .seconds(5)) { allows().last?.enabled == true }
      #expect(try #require(screen.scrollView).offset == before)
      await model.disconnect()
    }

    /// One shorter than the list is whole at the list's end, and so is a list that no longer scrolls.
    @Test(arguments: [["a", "b"], ["b"]])
    func aShortRequestBeforeTheLastIsWhole(_ left: [String]) async throws {
      let store = Store(
        (left + ["c"]).map { Self.approval($0, $0 == "b" ? "swift test" : Self.long) })
      let (model, screen) = try await Self.host(store)
      defer { screen.close() }
      func allows() -> [HostedScreen.Element] { screen.elements.filter { $0.label == "Allow once" } }
      try await screen.until("they can be answered") { allows().last?.enabled == true }
      try screen.scroll(by: try #require(screen.scrollView).end)
      try await screen.until("at the end") { screen.scrollView?.end == screen.scrollView?.offset }
      store.requests.removeLast()
      try await screen.until("the last gone") {
        allows().count == left.count && allows().last?.enabled == false
      }
      try await screen.until("then live", timeout: .seconds(5)) { allows().last?.enabled == true }
      let list = try #require(screen.frame("runtime-requests"))
      let command = try #require(screen.elements.last { $0.label == "swift test" }?.frame)
      let button = try #require(allows().last?.frame)
      #expect(list.contains(command) && list.contains(button), "\(command) and \(button) in \(list)")
      let scroll = try #require(screen.scrollView)
      #expect(scroll.offset == scroll.end)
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

    /// The one scroll of a phone: the requests, a notice, Codex's questions and a line under them, in a room of 240.
    /// Each request and question is 400 tall.
    @Test(
      arguments: [
        // The last request goes and a question stands under them: the question is next.
        (["a", "b"], ["q"], ["a"], ["q"], 560, 400), (["a"], ["q"], [], ["q"], 160, 0),
        // The last question goes: the one before it, or the request over the notice.
        (["a"], ["q", "r"], ["a"], ["q"], 1010, 430), (["a", "b"], ["q"], ["a", "b"], [], 1010, 400),
        // It stood on the first, which stays whole over what goes.
        (["a", "b"], ["q"], ["a", "b"], [], 100, 100),
      ] as [([String], [String], [String], [String], CGFloat, CGFloat)])
    func theOneScroll(
      _ requests: [String], _ questions: [String], _ requestsLeft: [String], _ questionsLeft: [String],
      from offset: CGFloat, to place: CGFloat
    ) async throws {
      let docked = Docked(requests: requests, questions: questions)
      let screen = HostedScreen(OneScroll(docked: docked), size: CGSize(width: 300, height: 240))
      defer { screen.close() }
      try await screen.until("it scrolls") { (screen.scrollView?.end ?? 0) > 100 }
      try screen.scroll(by: offset)
      try await screen.until("scrolled down") { screen.scrollView?.offset == offset }
      docked.requests = requestsLeft
      docked.questions = questionsLeft
      let height = CGFloat(requestsLeft.count + questionsLeft.count) * 400 + 70
      try await screen.until("shorter") { screen.scrollView.map { $0.end + 240 } == height }
      try await screen.until("at \(place)") { screen.scrollView?.offset == place }
    }

    @MainActor @Observable final class Docked {
      var requests: [String]
      var questions: [String]
      init(requests: [String], questions: [String]) {
        self.requests = requests
        self.questions = questions
      }
    }

    private struct OneScroll: View {
      let docked: Docked
      var body: some View {
        DockedScroll(lists: [docked.requests, docked.questions]) {
          VStack(spacing: 0) {
            ForEach(docked.requests, id: \.self) { Color.red.frame(height: 400).dockedRequest($0) }
            Color.blue.frame(height: 30)
            ForEach(docked.questions, id: \.self) { Color.green.frame(height: 400).dockedRequest($0) }
            Color.blue.frame(height: 40)
          }
        }
      }
    }

    private static let long = String(repeating: "git log --oneline --graph --decorate --all ", count: 60)

    private static func host(_ store: Store) async throws -> (WorkspaceModel, HostedScreen) {
      let model = try await PhoneFixture.model(
        PhoneFixture.transport(
          threads: [PhoneFixture.thread()], requests: store.requests + [approval("b", long)]),
        clock: TestClock())
      return (model, HostedScreen(Shell(model: model, store: store), size: CGSize(width: 600, height: 500)))
    }

    @MainActor @Observable final class Store {
      var requests: [RuntimeRequest]
      init(_ requests: [RuntimeRequest]) { self.requests = requests }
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
    /// Where the one scroll view stands, and the furthest it can go.
    fileprivate var scrollView: (offset: CGFloat, end: CGFloat)? {
      func find(_ view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first
      }
      guard let scroll = find(window.host), let content = scroll.documentView else { return nil }
      return (scroll.contentView.bounds.minY, max(0, content.frame.height - scroll.contentView.bounds.height))
    }
  }
#endif
