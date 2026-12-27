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
      try screen.scroll(by: 300)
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
