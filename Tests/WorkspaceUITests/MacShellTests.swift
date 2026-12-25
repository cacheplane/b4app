#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The Mac window's three columns, hosted and read by their frames, and pressed as the window sends a
  /// press.
  @Suite(.serialized) @MainActor struct MacShellTests {
    @MainActor @Observable final class Width {
      var value: CGFloat
      init(_ value: CGFloat) { self.value = value }
    }

    private struct Shell: View {
      let model: WorkspaceModel
      let width: Width
      let peek: SidebarPeek
      let active: Bool

      var body: some View {
        MacShell(model: model).frame(width: width.value).frame(maxWidth: .infinity, alignment: .leading)
          .environment(peek)
          .environment(\.appearsActive, active)
      }
    }

    fileprivate static let height: CGFloat = 700

    /// One shell in a window 1300 wide, of which it takes `width`. `titled` gives the window the app's own
    /// chrome.
    @MainActor fileprivate final class Window {
      let model: WorkspaceModel
      let width: Width
      let peek = SidebarPeek()
      let screen: HostedScreen

      init(_ model: WorkspaceModel, width: CGFloat = 1300, active: Bool = false, titled: Bool = false) {
        self.model = model
        self.width = Width(width)
        let shell = Shell(model: model, width: self.width, peek: peek, active: active)
        let size = CGSize(width: 1300, height: MacShellTests.height)
        screen =
          titled
          ? HostedScreen(shell.modifier(WindowChromeHost()), size: size, titled: true)
          : HostedScreen(shell, size: size)
      }

      /// An element's frame from the window's top-left corner.
      func frame(_ id: String) -> CGRect? {
        guard let frame = screen.frame(id) else { return nil }
        let window = screen.window.window.frame
        return CGRect(
          x: frame.minX - window.minX, y: window.maxY - frame.maxY, width: frame.width, height: frame.height)
      }

      /// Whether each side is in its place, or gone from reach, with the slide over.
      func shows(left: Bool, right: Bool) -> Bool {
        guard let middle = frame("thread-column") else { return false }
        let sidebar = frame("sidebar-column")
        let panel = frame("inspector-panel")
        return (sidebar != nil) == left && (panel != nil) == right && sidebar?.minX ?? 0 == 0
          && middle.minX == sidebar?.maxX ?? 0 && middle.maxX == panel?.minX ?? width.value
          && panel?.maxX ?? width.value == width.value
      }

      /// Presses the element as VoiceOver does. The borderless buttons are AppKit's, which follow a mouse
      /// press in a loop of their own that waits for the application's queue; what a mouse press lands on is
      /// `hit`.
      func press(_ id: String) throws {
        let element = try #require(screen.element(id), "no \(id)")
        #expect(element.object.accessibilityPerformPress?() == true, "\(id) took no press")
      }

      func until(_ what: String, left: Bool, right: Bool) async throws {
        try await screen.until(what) { shows(left: left, right: right) }
      }

      /// What a real press at `point`, from the window's top-left corner, lands on.
      func hit(_ point: CGPoint) throws -> NSView? {
        let window = screen.window.window
        let content = try #require(window.contentView)
        return (content.superview ?? content).hitTest(CGPoint(x: point.x, y: window.frame.height - point.y))
      }

      func close() { screen.close() }
    }

    /// `model`'s next windows open with these sides.
    private func open(left: Bool, right: Bool, in model: WorkspaceModel) {
      SidebarState(isOpen: left).save(to: model.preferences)
      InspectorState(isOpen: right).save(to: model.preferences)
    }

    private func passes(_ window: Window, _ seconds: TimeInterval = 0.3) async throws {
      let end = Date.now.addingTimeInterval(seconds)
      try await window.screen.until("a few passes") { Date.now > end }
    }

    // MARK: Columns

    @Test func theColumnsFillTheWindowWithNoGap() async throws {
      let model = try await ListFixture.model()
      open(left: true, right: true, in: model)
      let window = Window(model)
      defer { window.close() }
      try await window.until("the columns", left: true, right: true)
      let height = Self.height
      #expect(window.frame("sidebar-column") == CGRect(x: 0, y: 0, width: 240, height: height))
      #expect(window.frame("thread-column") == CGRect(x: 240, y: 0, width: 760, height: height))
      #expect(window.frame("inspector-panel") == CGRect(x: 1000, y: 0, width: 300, height: height))
      await model.disconnect()
    }

    @Test(arguments: [(1300.0, true, true), (1300, true, false), (900, true, true), (740, false, true)])
    func theSearchIsCentredOnTheMiddleColumn(_ width: Double, _ left: Bool, _ right: Bool) async throws {
      let model = try await ListFixture.model()
      open(left: left, right: right, in: model)
      let window = Window(model, width: width)
      defer { window.close() }
      // At 900 both do not fit, and the right gives way.
      try await window.until("the columns", left: left, right: right && width != 900)
      let middle = try #require(window.frame("thread-column"))
      let search = try #require(window.frame("command-center"))
      #expect(abs(search.midX - middle.midX) <= 0.5, "search \(search), column \(middle)")
      #expect(abs(search.midY - TopRow.height / 2) <= 0.5)
      // As wide as the row's numbers give it, and clear of every button beside it.
      let expected = TopRow.searchWidth(
        middle: middle.width, leading: TopRow.leading(leftShown: left, fullScreen: false),
        trailing: TopRow.trailing(rightShown: right && width != 900, toggle: 28))
      #expect(abs(search.width - expected) <= 0.5)
      for id in ["sidebar-toggle", "new-thread-toolbar", "inspector-toggle"] {
        let button = try #require(window.frame(id), "no \(id)")
        #expect(!button.intersects(search), "\(id) \(button), search \(search)")
        #expect(button.size == CGSize(width: 28, height: 28), "\(id)")
        #expect(abs(button.midY - TopRow.height / 2) <= 0.5, "\(id)")
      }
      await model.disconnect()
    }

    @Test func theTopRowsButtonsStandByTheRowsNumbers() async throws {
      let model = try await ListFixture.model()
      open(left: true, right: true, in: model)
      let window = Window(model)
      defer { window.close() }
      try await window.until("the columns", left: true, right: true)
      #expect(window.frame("sidebar-toggle")?.maxX == 240 - TopRow.edge)
      #expect(window.frame("new-thread-toolbar")?.maxX == 240 - TopRow.edge - 28 - TopRow.gap)
      #expect(window.frame("view-options")?.maxX == 240 - TopRow.edge - 2 * (28 + TopRow.gap))
      #expect(window.frame("inspector-toggle")?.maxX == 1300 - TopRow.edge)
      try window.press("sidebar-toggle")
      try await window.until("the closed sidebar", left: false, right: true)
      #expect(window.frame("sidebar-toggle")?.minX == TopRow.lights)
      #expect(window.frame("new-thread-toolbar")?.minX == TopRow.lights + 28 + TopRow.gap)
      try window.press("inspector-toggle")
      try await window.until("the closed panel", left: false, right: false)
      #expect(window.frame("inspector-toggle")?.maxX == 1300 - TopRow.edge)
      await model.disconnect()
    }

    @Test func closingTheSidebarMovesItsButtonsToTheMiddleRow() async throws {
      let model = try await ListFixture.model()
      let window = Window(model)
      defer { window.close() }
      try await window.until("the sidebar", left: true, right: false)
      #expect(window.screen.has("view-options"))
      #expect(window.screen.label("sidebar-toggle") == "Hide Sidebar")
      try window.press("sidebar-toggle")
      try await window.until("the closed sidebar", left: false, right: false)
      let column = try #require(window.frame("thread-column"))
      #expect(column == CGRect(x: 0, y: 0, width: 1300, height: Self.height))
      for id in ["sidebar-toggle", "new-thread-toolbar"] {
        #expect(column.contains(try #require(window.frame(id))), "\(id)")
      }
      #expect(window.screen.label("sidebar-toggle") == "Show Sidebar")
      #expect(!window.screen.has("view-options"))
      #expect(!window.screen.has("thread-row"))
      await model.disconnect()
    }

    @Test func theHiddenSidebarKeepsItsPressedTile() async throws {
      let model = try await ListFixture.model()
      let window = Window(model)
      defer { window.close() }
      func rows() -> Int { window.screen.elements.filter { $0.identifier == "thread-row" }.count }
      try await window.screen.until("the list") { rows() > 2 }
      try window.press("sidebar-tile-working")
      // The fixture's two working threads.
      try await window.screen.until("the filtered list") { rows() == 2 }
      try window.press("sidebar-toggle")
      try await window.until("the closed sidebar", left: false, right: false)
      try window.press("sidebar-toggle")
      try await window.until("the sidebar", left: true, right: false)
      try await passes(window)
      #expect(rows() == 2)
      await model.disconnect()
    }

    // MARK: Which sides show

    @Test func aPanelThatGaveWayDoesNotMarkFailuresSeen() async throws {
      var thread = PhoneFixture.thread()
      thread.activity?.failedTasks = 1
      let transport = PhoneFixture.transport(threads: [thread])
      transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
      let model = try await PhoneFixture.model(transport, clock: TestClock())
      try #require(model.detail?.thread.id == "t1")
      open(left: true, right: true, in: model)
      func stamps() -> Int { transport.recorded(.threadUpdate).count { $0.params["tasksSeenAt"] != nil } }
      let window = Window(model, width: 800, active: true)
      defer { window.close() }
      try await window.until("the panel to give way", left: true, right: false)
      try await passes(window)
      #expect(stamps() == 0)
      transport.script(
        .threadUpdate, [.result(try JSONValue(encoding: ThreadCreate.Result(thread: PhoneFixture.thread())))])
      window.width.value = 1300
      try await window.until("the panel", left: true, right: true)
      try await window.screen.until("the stamp") { stamps() == 1 }
      await model.disconnect()
    }

    /// Opened when narrow the right takes the left's place, and gives way first again once both have shown.
    @Test func theSideThatGivesWayIsTheRightAgainOnceBothHaveShown() async throws {
      let model = try await ListFixture.model()
      let window = Window(model, width: 800)
      defer { window.close() }
      try await window.until("the sidebar", left: true, right: false)
      try window.press("inspector-toggle")
      try await window.until("the panel in its place", left: false, right: true)
      window.width.value = 1300
      try await window.until("both", left: true, right: true)
      window.width.value = 800
      try await window.until("the right to give way", left: true, right: false)
      await model.disconnect()
    }

    @Test func twoWindowsKeepTheirOwnSides() async throws {
      let model = try await ListFixture.model()
      let first = Window(model)
      defer { first.close() }
      let second = Window(model)
      defer { second.close() }
      try await first.until("the first", left: true, right: false)
      try await second.until("the second", left: true, right: false)
      let before = second.frame("sidebar-column")
      try first.press("sidebar-toggle")
      try await first.until("the first's closed sidebar", left: false, right: false)
      try await passes(second)
      #expect(second.frame("sidebar-column") == before)
      await model.disconnect()
    }

    @Test func aChangeOfTheColumnsClosesThePopover() async throws {
      let model = try await ListFixture.model()
      let window = Window(model)
      defer { window.close() }
      try await window.screen.until("the rows") { window.peek.rowFrames["quiet"] != nil }
      window.peek.hover.toggle("quiet", selected: nil)
      try window.press("inspector-toggle")
      try await window.screen.until("the panel to close it") { window.peek.hover.shown == nil }
      window.peek.hover.toggle("quiet", selected: nil)
      window.width.value = 1200
      try await window.screen.until("the resize to close it") { window.peek.hover.shown == nil }
      await model.disconnect()
    }

    // MARK: Real presses

    /// The top rows are where a title bar would be, and AppKit moves a window by a press on a view that lets
    /// it: every control answers for itself, and an empty stretch is the strip's.
    @Test func theTopRowsControlsTakeTheirPressesAndTheRestDragsTheWindow() async throws {
      let model = try await ListFixture.model()
      open(left: true, right: true, in: model)
      let window = Window(model, titled: true)
      defer { window.close() }
      func check(_ ids: [String]) throws {
        for id in ids {
          let frame = try #require(window.frame(id), "no \(id)")
          let hit = try #require(try window.hit(CGPoint(x: frame.midX, y: frame.midY)), "nothing at \(id)")
          #expect(!(hit is ChromeDragStrip.Handle), "\(id) is under the strip")
          #expect(!hit.mouseDownCanMoveWindow, "\(id): \(type(of: hit))")
        }
      }
      func empty(_ x: CGFloat) throws {
        for y in [CGFloat(4), 26, 48] {
          let hit = try window.hit(CGPoint(x: x, y: y))
          #expect(
            hit is ChromeDragStrip.Handle, "at \(x), \(y): \(hit.map { "\(type(of: $0))" } ?? "nothing")")
        }
      }
      try await window.until("the columns", left: true, right: true)
      #expect(window.frame("thread-column")?.minY == 0)
      try check([
        "view-options", "new-thread-toolbar", "sidebar-toggle", "command-center", "inspector-toggle",
      ])
      // Left of view options; beside the search; between the pane's title and its toggle.
      try empty(110)
      try empty(260)
      try empty(980)
      try empty(1200)
      // The same presses, sent through the window.
      try window.press("sidebar-toggle")
      try await window.until("the closed sidebar", left: false, right: true)
      try window.press("inspector-toggle")
      try await window.until("the closed panel", left: false, right: false)
      try check(["sidebar-toggle", "new-thread-toolbar", "command-center", "inspector-toggle"])
      try empty(200)
      try empty(1200)
      try window.press("sidebar-toggle")
      try await window.until("the sidebar", left: true, right: false)
      await model.disconnect()
    }
  }

  /// In the panels' own suite, which runs one test at a time: a panel closes when it loses the keyboard, so
  /// two tests with a panel each would close one another's.
  extension FloatingPanelTests {
    @Test func thePaletteOpensOverTheSearch() async throws {
      let model = try await ListFixture.model()
      let window = MacShellTests.Window(model)
      defer { window.close() }
      // The panel hangs below the window's top: give it room on the screen.
      let host = window.screen.window.window
      let visible = try #require(host.screen ?? NSScreen.main).visibleFrame
      host.setFrameOrigin(NSPoint(x: visible.minX, y: visible.maxY - MacShellTests.height))
      try await window.screen.until("the search") { window.screen.has("command-center") }
      try window.press("command-center")
      #expect(model.showSearch)
      func panel() -> PalettePanel? {
        host.childWindows?.lazy.compactMap { $0 as? PalettePanel }.first
      }
      try await window.screen.until("the palette") { panel()?.alphaValue == 1 }
      let search = try #require(window.screen.frame("command-center"))
      let frame = try #require(panel()).frame
      #expect(abs(frame.midX - search.midX) <= 0.5)
      #expect(abs(frame.maxY - search.maxY) <= 0.5)
      #expect(abs(search.midX - host.frame.midX) > 100, "the search is in the window's middle")
      model.dismissPalette()
      try await window.screen.until("the palette to close") { panel() == nil }
      await model.disconnect()
    }
  }
#endif
