#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The Mac thread header's actions menu, beside the title: its place, read by frames at the middle
  /// column's least width, and what it offers.
  @Suite(.serialized) @MainActor struct ThreadHeaderTests {
    private static let width = WindowColumns.middleFloor

    private struct Header {
      let model: WorkspaceModel
      let transport: ScriptedTransport
      let screen: HostedScreen

      /// An element's frame from the column's left edge.
      func frame(_ id: String) throws -> CGRect {
        let frame = try #require(screen.frame(id), "no \(id)")
        return frame.offsetBy(dx: -screen.window.window.frame.minX, dy: 0)
      }
    }

    private func header(_ thread: ConversationThread, turns: [Turn] = []) async throws -> Header {
      let transport = PhoneFixture.transport(threads: [thread], turns: turns)
      let model = try await PhoneFixture.model(transport, clock: TestClock())
      let screen = HostedScreen(ThreadsView(model: model), size: CGSize(width: Self.width, height: 600))
      try await screen.until("the header") { screen.has("thread-title") }
      return Header(model: model, transport: transport, screen: screen)
    }

    private func thread(_ title: String) -> ConversationThread {
      var thread = PhoneFixture.thread()
      thread.title = title
      return thread
    }

    @Test func theMenuFollowsTheTitle() async throws {
      let header = try await header(thread("Hello"))
      defer { header.screen.close() }
      let title = try header.frame("thread-title")
      let menu = try header.frame("thread-actions")
      #expect(menu.minX >= title.maxX)
      #expect(menu.minX - title.maxX <= 12)
      #expect(menu.size == CGSize(width: TopBarButton.side, height: TopBarButton.side))
      #expect(header.screen.label("thread-actions") == "Thread actions")
      await header.model.disconnect()
    }

    /// The widest row: an archived thread with a long title, waiting for its owner.
    @Test func aLongTitleIsCutBeforeTheMenu() async throws {
      var long = thread(String(repeating: "A very long title ", count: 12))
      long.archived = true
      let turn = PhoneFixture.turn("turn-1", operationId: "op-1", status: .waitingForUser)
      let header = try await header(long, turns: [turn])
      defer { header.screen.close() }
      try await header.screen.until("the badge") { header.screen.has("turn-status") }
      let title = try header.frame("thread-title")
      let menu = try header.frame("thread-actions")
      let badge = try header.frame("turn-status")
      #expect(menu.width == TopBarButton.side)
      #expect(title.minX >= LLA.Metrics.margin)
      #expect(title.maxX <= menu.minX)
      #expect(menu.maxX <= badge.minX)
      #expect(badge.maxX <= Self.width - LLA.Metrics.margin)
      // Cut short, on one line.
      #expect(title.width > 100 && title.width < Self.width)
      #expect(title.height < 50)
      await header.model.disconnect()
    }

    @Test func theMenuOffersRenamePinArchiveDelete() async throws {
      let thread = thread("Hello")
      let header = try await header(thread)
      defer { header.screen.close() }
      #expect(header.screen.has("thread-actions"))
      let actions = ThreadDetailView(model: header.model, thread: thread).threadActions

      // The words, as AppKit's menu has them; it takes no identifiers from SwiftUI.
      let menu = NSHostingMenu(rootView: actions)
      menu.update()
      #expect(menu.items.map(\.title) == ["Rename", "Pin", "Archive", "Delete…"])

      // The identifiers, from the same buttons laid out.
      let list = HostedScreen(VStack { actions }, size: CGSize(width: 200, height: 200))
      defer { list.close() }
      let identifiers = ["rename", "pin", "archive", "delete"]
      try await list.until("the buttons") { list.has("delete") }
      #expect(list.elements.compactMap(\.identifier).filter(identifiers.contains) == identifiers)

      menu.performActionForItem(at: 1)
      try await waitUntil("the pin") { header.transport.recorded(.threadUpdate).count == 1 }
      #expect(header.transport.recorded(.threadUpdate).first?.params["pinned"] == true)
      await header.model.disconnect()
    }
  }
#endif
