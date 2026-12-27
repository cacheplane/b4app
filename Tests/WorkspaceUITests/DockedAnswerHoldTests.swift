#if os(macOS)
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
#endif
