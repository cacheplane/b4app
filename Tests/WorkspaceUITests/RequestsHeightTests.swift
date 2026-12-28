#if os(macOS)
  import Observation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// How the Mac's thread column shares its height between the transcript and the pending requests, read
  /// from the hosted window.
  @Suite(.serialized) @MainActor struct RequestsHeightTests {
    private static func approval(_ id: String) -> RuntimeRequest {
      let long = String(repeating: "git log --oneline --graph --decorate --all ", count: 12)
      return RuntimeRequest(
        id: id, nativeRequestId: id, threadId: "t1", adapterGeneration: 1, kind: .commandApproval,
        payload: ["answerable": true, "request": ["command": .string(long), "cwd": "/work"]])
    }

    private static func question(_ id: String) -> RuntimeRequest {
      let options: [JSONValue] = (1...12).map { .string("Choice \($0)") }
      let question: JSONValue = ["id": "q", "title": "Which one?", "options": .array(options)]
      return RuntimeRequest(
        id: id, nativeRequestId: id, threadId: "t1", adapterGeneration: 1, kind: .userQuestion,
        payload: ["request": ["async": true, "itemId": "i", "questions": .array([question])]])
    }

    private struct Column {
      let model: WorkspaceModel
      let screen: HostedScreen
      let size: Size

      /// An element's frame from the window's top-left corner.
      func frame(_ id: String) -> CGRect? {
        guard let frame = screen.frame(id) else { return nil }
        return CGRect(
          x: frame.minX, y: screen.window.window.frame.maxY - frame.maxY, width: frame.width,
          height: frame.height)
      }

      var transcript: CGRect { frame("transcript") ?? .null }
      var requests: CGRect { frame("runtime-requests") ?? .null }

      /// Until the two stand one on the other, a rule between them, as tall as expected.
      func until(transcript height: CGFloat, requests capped: CGFloat) async throws {
        do {
          try await screen.until("the heights", timeout: .seconds(5)) {
            abs(transcript.height - height) <= 1 && abs(requests.height - capped) <= 1
              && abs(requests.minY - transcript.maxY - 1) <= 0.5
          }
        } catch {
          Issue.record("transcript \(transcript), requests \(requests); not \(height) and \(capped)")
        }
      }

      func until(_ what: String, _ condition: () -> Bool) async throws {
        try await screen.until(what, timeout: .seconds(5), condition)
      }

      func close() async {
        screen.close()
        await model.disconnect()
      }
    }

    @MainActor @Observable final class Size {
      var height: CGFloat
      init(_ height: CGFloat) { self.height = height }
    }

    private struct Shell: View {
      let model: WorkspaceModel
      let size: Size
      let width: CGFloat
      var body: some View {
        MacShell(model: model).frame(width: width, height: size.height)
          .frame(maxHeight: .infinity, alignment: .top).environment(SidebarPeek())
      }
    }

    /// The Mac's window, 1000 wide unless told, with the sidebar shown and one thread open.
    private func column(
      width: CGFloat = 1000, height: CGFloat, requests: [RuntimeRequest],
      continuity: ThreadContinuity = .available
    ) async throws -> Column {
      var thread = PhoneFixture.thread()
      thread.continuity = continuity
      let model = try await PhoneFixture.model(
        PhoneFixture.transport(threads: [thread], requests: requests), clock: TestClock())
      let size = Size(height)
      let screen = HostedScreen(
        Shell(model: model, size: size, width: width), size: CGSize(width: width, height: 900))
      try await screen.until("the thread") {
        screen.has("transcript")
          && screen.has("runtime-requests") != RuntimeRequestList.docked(requests).isEmpty
      }
      return Column(model: model, screen: screen, size: size)
    }

    private static let two = [approval("a"), approval("b")]

    /// In the smallest window the requests have their most; in one 32 pt shorter than there is, they give the
    /// transcript its least height.
    @Test func theRequestsGiveWayInAShortWindow() async throws {
      let column = try await column(height: 600, requests: Self.two)
      try await column.until(transcript: 150, requests: 240)
      column.size.height = 568
      try await column.until(transcript: 120, requests: 238)
      await column.close()
    }

    /// The banner leaves 227 pt for both in a window 32 pt shorter than there is, less than two least heights:
    /// the requests keep theirs. In the smallest window both have it.
    @Test func withTheBannerTheRequestsKeepTheirLeast() async throws {
      let short = try await column(height: 568, requests: Self.two, continuity: .missing)
      try await short.until(transcript: 107, requests: 120)
      await short.close()
      let taller = try await column(height: 600, requests: Self.two, continuity: .missing)
      try await taller.until(transcript: 120, requests: 139)
      await taller.close()
    }

    /// The smallest window there is: the banner's buttons and the composer stay whole and in it.
    @Test func theRecoveryActionsAndTheComposerFitTheSmallestWindow() async throws {
      let minimum = WindowColumns.minimumWindow
      let column = try await column(
        width: minimum.width, height: minimum.height, requests: Self.two, continuity: .missing)
      try await column.until(transcript: 120, requests: 139)
      let actions = try #require(
        column.screen.elements.first { $0.role == .button && $0.label == "Check again" }?.frame)
      let top = column.screen.window.window.frame.maxY - actions.maxY
      let composer = try #require(column.frame("composer"))
      #expect(column.transcript.minY == 140 && column.transcript.height > 40, "\(column.transcript)")
      #expect(top > column.requests.maxY && top + actions.height < composer.minY, "\(actions)")
      #expect(actions.height >= 28 && composer.height >= 20)
      #expect(composer.maxY < minimum.height, "\(composer)")
      await column.close()
    }

    @Test func aTallWindowKeepsTheRequestsMost() async throws {
      for (continuity, transcript) in [(ThreadContinuity.available, CGFloat(450)), (.missing, 319)] {
        let column = try await column(height: 900, requests: Self.two, continuity: continuity)
        try await column.until(transcript: transcript, requests: 240)
        await column.close()
      }
    }

    /// The same window made short and tall again.
    @Test func theHeightsFollowTheWindow() async throws {
      let column = try await column(height: 900, requests: Self.two, continuity: .missing)
      try await column.until(transcript: 319, requests: 240)
      column.size.height = 600
      try await column.until(transcript: 120, requests: 139)
      column.size.height = 568
      try await column.until(transcript: 107, requests: 120)
      column.size.height = 900
      try await column.until(transcript: 319, requests: 240)
      await column.close()
    }

    @Test func withNoRequestsTheTranscriptHasItAll() async throws {
      let column = try await column(height: 600, requests: [])
      #expect(column.transcript.height == 391)
      await column.close()
    }

    /// Codex's question card scrolls by the same rule; 12 choices are taller than it ever gets.
    @Test func aLongQuestionGivesWayToo() async throws {
      let short = try await column(height: 600, requests: [Self.question("q")])
      try await short.until("120 pt of transcript") { abs(short.transcript.height - 120) <= 1 }
      await short.close()
      // With a request as well each keeps its least, and nothing is drawn over the header.
      let both = try await column(height: 600, requests: [Self.question("q"), Self.approval("a")])
      try await both.until("the least heights") {
        abs(both.requests.height - 120) <= 1 && both.transcript.minY == 140 && both.transcript.height > 40
      }
      await both.close()
      let tall = try await column(height: 900, requests: [Self.question("q")])
      let card = try #require(tall.frame("async-question-card"))
      #expect(abs(card.height - 305) <= 1)
      await tall.close()
    }

    // MARK: The rule

    @Test(arguments: [
      // room, lists, cap
      (CGFloat(1000), 1, CGFloat(240)), (360, 1, 240), (359, 1, 239), (300, 1, 180), (240, 1, 120),
      (227, 1, 120),
      (0, 1, 120), (600, 2, 240), (500, 2, 190), (360, 2, 120), (293, 2, 120),
    ])
    func theCap(_ room: CGFloat, _ lists: Int, _ cap: CGFloat) {
      #expect(RequestsHeight.cap(room: room, lists: lists) == cap)
    }

    @Test func theRoomIsWhatThePartsHaveTogether() {
      let room = RequestsRoom()
      room.measured(.transcript, 118)
      #expect(room.cap == nil)
      room.measured(.requests, 240)
      #expect(room.cap == 238)
      // Laid out by that cap, the parts' sum and so the cap stay.
      room.measured(.requests, 238)
      room.measured(.transcript, 120)
      #expect(room.cap == 238)
      room.measured(.requests, nil)
      #expect(room.cap == nil)
    }
  }
#endif
