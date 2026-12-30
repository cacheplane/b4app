#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The Mac window's three columns, hosted and read by their frames. Buttons are pressed through
  /// accessibility, and what a mouse press would land on is read by hit testing; no mouse event is sent.
  @Suite(.serialized) @MainActor struct MacShellTests {
    @MainActor @Observable final class Size {
      var width: CGFloat
      var height = MacShellTests.height
      init(width: CGFloat) { self.width = width }
    }

    private struct Shell: View {
      let model: WorkspaceModel
      let size: Size
      let peek: SidebarPeek
      let active: Bool
      let offered: @MainActor (ChromeActions) -> Void

      var body: some View {
        MacShell(model: model, offered: offered).frame(width: size.width, height: size.height)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .environment(peek)
          .environment(\.appearsActive, active)
      }
    }

    fileprivate static let height: CGFloat = 700

    /// Hands a shell's actions to its `Window`, which is not made yet when the shell is.
    @MainActor private final class Offers {
      private var last: ChromeActions?
      private(set) var count = 0
      weak var window: Window? { didSet { window?.actions = last } }
      func take(_ actions: ChromeActions) {
        last = actions
        count += 1
        window?.actions = actions
      }
    }

    /// One shell in a window 1300 wide, of which it takes `width`. `titled` gives the window the app's own
    /// chrome.
    @MainActor fileprivate final class Window {
      let model: WorkspaceModel
      let size: Size
      let peek = SidebarPeek()
      let screen: HostedScreen
      /// What this window's shell last gave the View menu.
      fileprivate(set) var actions: ChromeActions?
      private let offers = Offers()
      /// How many times it has given it something new.
      var offerCount: Int { offers.count }

      init(
        _ model: WorkspaceModel, width: CGFloat = 1300, active: Bool = false, titled: Bool = false,
        scale: CGFloat = 2
      ) {
        self.model = model
        self.size = Size(width: width)
        let shell = Shell(model: model, size: self.size, peek: peek, active: active) { [offers] in
          offers.take($0)
        }
        let window = CGSize(width: 1300, height: MacShellTests.height)
        screen =
          titled
          ? HostedScreen(shell.modifier(WindowChromeHost()), size: window, titled: true, scale: scale)
          : HostedScreen(shell, size: window, scale: scale)
        offers.window = self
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
          && middle.minX == sidebar?.maxX ?? 0 && middle.maxX == panel?.minX ?? size.width
          && panel?.maxX ?? size.width == size.width
      }

      /// Presses the element through accessibility, as VoiceOver does: it does not show that a mouse press
      /// reaches it. The borderless buttons are AppKit's, which follow a mouse press in a loop of their own
      /// that waits for the application's queue; the view a mouse press would be given to is `hit`.
      func press(_ id: String) throws {
        let element = try #require(screen.element(id), "no \(id)")
        #expect(element.object.accessibilityPerformPress?() == true, "\(id) took no press")
      }

      func until(_ what: String, left: Bool, right: Bool) async throws {
        try await screen.until(what) { shows(left: left, right: right) }
      }

      /// The view AppKit's hit testing finds at `point`, from the window's top-left corner. No press is sent.
      func hit(_ point: CGPoint) throws -> NSView? {
        let window = screen.window.window
        let content = try #require(window.contentView)
        return (content.superview ?? content).hitTest(CGPoint(x: point.x, y: window.frame.height - point.y))
      }

      /// Puts the keyboard on the control drawn at `id`.
      @discardableResult func focus(_ id: String) throws -> NSResponder {
        let host = screen.window.window
        let drawn = try #require(self.frame(id), "no \(id)")
        let view = try #require(try hit(CGPoint(x: drawn.midX, y: drawn.midY)))
        #expect(host.makeFirstResponder(view), "\(id): \(type(of: view)) takes no keyboard")
        #expect(host.firstResponder === view)
        return view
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
      // As wide as the row's numbers give it, and clear of every button beside it. The hidden list's toggle
      // is its count: the fixture has threads that wait.
      let toggle = try #require(window.frame("sidebar-toggle")).width
      #expect((toggle > 28) == !left)
      let expected = TopRow.searchWidth(
        middle: middle.width,
        leading: TopRow.leading(leftShown: left, fullScreen: false, toggle: toggle),
        trailing: TopRow.trailing(rightShown: right && width != 900, toggle: 28))
      #expect(abs(search.width - expected) <= 0.5)
      for id in ["sidebar-toggle", "inspector-toggle"] {
        let button = try #require(window.frame(id), "no \(id)")
        #expect(!button.intersects(search), "\(id) \(button), search \(search)")
        #expect(button.height == 28 && (button.width == 28 || id == "sidebar-toggle" && !left), "\(id)")
        #expect(abs(button.midY - TopRow.height / 2) <= 0.5, "\(id)")
      }
      await model.disconnect()
    }

    /// On a Retina display and on one that is not, where a frame is rounded to a whole point.
    @Test(arguments: [CGFloat(2), 1])
    func theTopRowsButtonsStandByTheRowsNumbers(_ scale: CGFloat) async throws {
      let model = try await ListFixture.model()
      open(left: true, right: true, in: model)
      let window = Window(model, scale: scale)
      defer { window.close() }
      try await window.until("the columns", left: true, right: true)
      // Each square reaches past its glyph, which ends on the margin (`SidebarGridTests`).
      let overhang = TopRow.edge - TopRow.toggleInset
      #expect(overhang > 0)
      func expectEnd(_ id: String, _ end: CGFloat) throws {
        let drawn = try #require(window.frame(id), "no \(id)").maxX
        #expect(abs(drawn - (end - TopRow.edge + overhang)) <= 0.5, "\(id) ends at \(drawn)")
      }
      try expectEnd("sidebar-toggle", 240)
      try expectEnd("inspector-toggle", 1300)
      // The list's toggle is alone in its row: New thread and view options are under it.
      for id in ["new-thread-toolbar", "view-options"] {
        #expect(window.frame(id)?.minY == TopRow.height, "\(id)")
      }
      try window.press("sidebar-toggle")
      try await window.until("the closed sidebar", left: false, right: true)
      #expect(window.frame("sidebar-toggle")?.minX == TopRow.lights)
      try window.press("inspector-toggle")
      try await window.until("the closed panel", left: false, right: false)
      try expectEnd("inspector-toggle", 1300)
      await model.disconnect()
    }

    @Test func closingTheSidebarMovesItsToggleAloneToTheMiddleRow() async throws {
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
      for id in ["sidebar-toggle", "command-center"] {
        #expect(column.contains(try #require(window.frame(id))), "\(id)")
      }
      #expect(window.screen.label("sidebar-toggle") == "Show Sidebar")
      for id in ["new-thread-toolbar", "view-options", "thread-row"] {
        #expect(!window.screen.has(id), "\(id)")
      }
      await model.disconnect()
    }

    /// With the sidebar hidden no button starts a thread. What the File menu's ⌘N runs does, and so does the
    /// search's own "New thread": each puts the composer in the thread's place.
    @Test func withTheSidebarHiddenAThreadCanStillBeStarted() async throws {
      let model = try await ListFixture.model()
      open(left: false, right: false, in: model)
      let window = Window(model)
      defer { window.close() }
      try await window.until("the hidden sidebar", left: false, right: false)
      #expect(CommandCatalog.definition(.newThread).shortcut == KeyboardShortcut("n"))
      // The menu's button (`B4AppMac`) and the palette over the search, neither of them shown here.
      let menu = {
        guard case .completed = await model.run(.newThread, target: .workspace) else {
          Issue.record("the command was refused")
          return
        }
      }
      let search = {
        let palette = PaletteModel(workspace: model, purpose: .find)
        let item = try #require(palette.items.first { $0.kind == .command(.newThread, .workspace) })
        palette.select(item.id)
        await palette.activate()
      }
      for (name, start) in [("the menu", menu), ("the search", search)] as [(String, () async throws -> Void)]
      {
        model.selectedThreadId = "quiet"
        try await window.screen.until("the thread") {
          !window.screen.has("new-thread")
        }
        try await start()
        try await window.screen.until("the composer, by \(name)") {
          window.screen.has("new-thread")
        }
        #expect(!window.screen.has("new-thread-toolbar") && !window.screen.has("sidebar-column"))
      }
      await model.disconnect()
    }

    /// The fixture's cards: a question, `asks`, and a failure, `failed`.
    @Test func theHiddenSidebarsToggleCountsTheOtherThreadsThatWait() async throws {
      let transport = ScriptedTransport()
      let model = try await ListFixture.model(transport, extra: [ListFixture.approving])
      transport.setRead(
        ThreadRead.Result(thread: ListFixture.approving, turns: [], items: [], requests: []))
      open(left: false, right: false, in: model)
      let window = Window(model)
      defer { window.close() }
      try await window.until("the hidden sidebar", left: false, right: false)
      func says() -> String? { window.screen.element("sidebar-toggle")?.value }
      #expect(says() == "Approve the deploy needs your approval, and 2 more")
      #expect(window.screen.label("sidebar-toggle") == "Show Sidebar")
      // The open thread does not count itself.
      await model.openThread(id: "approving")
      #expect(model.selectedThreadId == "approving")
      try await window.screen.until("the open thread left out") {
        says() == "Approve the migration run needs your reply, and 1 more"
      }
      // Nor does a card the owner hid, and at none it is the plain toggle.
      for id in ["asks", "failed"] { model.dismissCard(try #require(model.threads.first { $0.id == id })) }
      try await window.screen.until("the plain toggle") {
        (says() ?? "").isEmpty && window.frame("sidebar-toggle")?.width == 28
      }
      // While the list shows it says nothing of them.
      model.showCard("asks")
      try await window.screen.until("the count again") {
        says() == "Approve the migration run needs your reply"
      }
      try window.press("sidebar-toggle")
      try await window.until("the sidebar", left: true, right: false)
      #expect((says() ?? "").isEmpty && window.frame("sidebar-toggle")?.width == 28)
      await model.disconnect()
    }

    /// The list says an error the thread's card has no room for, so while it is hidden the thread's column does.
    @Test func withTheSidebarHiddenAnErrorIsStillSaid() async throws {
      let transport = ScriptedTransport()
      let model = try await ListFixture.model(transport, extra: [ListFixture.approving])
      var gone = ListFixture.approving
      gone.continuity = .missing
      transport.setRead(ThreadRead.Result(thread: gone, turns: [], items: [], requests: []))
      open(left: false, right: false, in: model)
      let window = Window(model)
      defer { window.close() }
      try await window.until("the hidden sidebar", left: false, right: false)
      await model.openThread(id: gone.id)
      try await window.screen.until("the card") { window.screen.has("card-problem") }
      #expect(!window.screen.has("sidebar-error"))
      model.lastError = "It could not be renamed."
      try await window.screen.until("the error") { window.screen.has("sidebar-error") }
      let column = try #require(window.frame("thread-column"))
      #expect(column.contains(try #require(window.frame("sidebar-error"))))
      try window.press("sidebar-toggle")
      try await window.until("the sidebar", left: true, right: false)
      // Then only the list does.
      let edge = window.screen.window.window.frame.minX + 240
      try await window.screen.until("the list's own") {
        let said = window.screen.elements.filter { $0.identifier == "sidebar-error" }.compactMap(\.frame)
        return !said.isEmpty && said.allSatisfy { $0.maxX <= edge }
      }
      await model.disconnect()
    }

    @Test func pressingTheCountLetsGoOfThePressedTile() async throws {
      let model = try await ListFixture.model()
      let window = Window(model)
      defer { window.close() }
      func rows() -> Int { window.screen.elements.filter { $0.identifier == "thread-row" }.count }
      func cards() -> Int { window.screen.elements.filter { $0.identifier == "thread-card" }.count }
      try await window.screen.until("the list") { rows() > 2 && cards() == 2 }
      try window.press("sidebar-tile-working")
      try await window.screen.until("the filtered list") { rows() == 2 && cards() == 0 }
      try window.press("sidebar-toggle")
      try await window.until("the closed sidebar", left: false, right: false)
      try window.press("sidebar-toggle")
      try await window.until("the sidebar", left: true, right: false)
      try await window.screen.until("the counted cards") { cards() == 2 && rows() > 2 }
      await model.disconnect()
    }

    /// With no card to show, the toggle only toggles.
    @Test func theHiddenSidebarKeepsItsPressedTile() async throws {
      let model = try await ListFixture.model()
      let window = Window(model)
      defer { window.close() }
      func rows() -> Int { window.screen.elements.filter { $0.identifier == "thread-row" }.count }
      try await window.screen.until("the list") { rows() > 2 }
      try window.press("sidebar-tile-working")
      // The fixture's two working threads.
      try await window.screen.until("the filtered list") { rows() == 2 }
      for id in ["asks", "failed"] { model.dismissCard(try #require(model.threads.first { $0.id == id })) }
      try window.press("sidebar-toggle")
      try await window.until("the closed sidebar", left: false, right: false)
      try window.press("sidebar-toggle")
      try await window.until("the sidebar", left: true, right: false)
      try await passes(window)
      #expect(rows() == 2)
      await model.disconnect()
    }

    @Test func theProfileMenuClosesWithTheSidebar() async throws {
      let model = try await ListFixture.model()
      let window = Window(model)
      defer { window.close() }
      try await window.until("the columns", left: true, right: false)
      model.showProfileMenu = true
      // The other side is no reason to close it.
      try window.press("inspector-toggle")
      try await window.until("the panel", left: true, right: true)
      #expect(model.showProfileMenu)
      try window.press("sidebar-toggle")
      try await window.until("the closed sidebar", left: false, right: true)
      #expect(!model.showProfileMenu)
      await model.disconnect()
    }

    // MARK: The View menu

    @Test func theActionsToggleThisWindowsSides() async throws {
      let model = try await ListFixture.model()
      let first = Window(model)
      defer { first.close() }
      let second = Window(model)
      defer { second.close() }
      try await first.until("the first", left: true, right: false)
      try await second.until("the second", left: true, right: false)
      func says(_ window: Window, sidebar: Bool, background: Bool) async throws {
        try await window.screen.until("the menu's words") {
          window.actions?.sidebarShown == sidebar && window.actions?.backgroundShown == background
        }
      }
      try await says(first, sidebar: true, background: false)
      try await says(second, sidebar: true, background: false)
      // The same words, but another window's: the menu must take them when that window comes to the front.
      #expect(try #require(first.actions) != #require(second.actions))
      try #require(first.actions).toggleSidebar()
      try await first.until("the closed sidebar", left: false, right: false)
      try await says(first, sidebar: false, background: false)
      try #require(first.actions).toggleBackground()
      try await first.until("the panel", left: false, right: true)
      try await says(first, sidebar: false, background: true)
      try #require(first.actions).toggleSidebar()
      try await first.until("both", left: true, right: true)
      try await says(first, sidebar: true, background: true)
      #expect(second.shows(left: true, right: false))
      try await says(second, sidebar: true, background: false)
      // Too narrow for both: the words follow what shows, not what is wanted.
      first.size.width = 800
      try await first.until("the panel to give way", left: true, right: false)
      try await says(first, sidebar: true, background: false)
      try #require(first.actions).toggleBackground()
      try await first.until("the panel in the sidebar's place", left: false, right: true)
      try await says(first, sidebar: false, background: true)
      await model.disconnect()
    }

    /// A resize gives the menu nothing new until a side comes or goes, and what it was given before goes by
    /// the window's width now.
    @Test func aResizeAloneGivesTheMenuNothingNew() async throws {
      let model = try await ListFixture.model()
      let window = Window(model)
      defer { window.close() }
      try await window.until("the sidebar", left: true, right: false)
      try await window.screen.until("the actions") { window.actions != nil }
      let before = window.offerCount
      let held = try #require(window.actions)
      for width in [1200.0, 1000, 800] {
        window.size.width = width
        try await window.until("\(width)", left: true, right: false)
      }
      #expect(window.offerCount == before)
      // Both fitted when these were given; now the panel takes the sidebar's place.
      held.toggleBackground()
      try await window.until("the panel in the sidebar's place", left: false, right: true)
      #expect(window.offerCount == before + 1)
      await model.disconnect()
    }

    @Test func hidingTheSidebarWithFocusInItMovesFocusToTheComposer() async throws {
      let model = try await ListFixture.model()
      let window = Window(model)
      defer { window.close() }
      try await window.until("the sidebar", left: true, right: false)
      let host = window.screen.window.window
      var composer: ComposerNSTextView? { SideKeyboard.composer(in: host.contentView) }
      try await window.screen.until("the composer") { composer != nil && window.actions != nil }
      try window.focus("view-options")
      try #require(window.actions).toggleSidebar()
      try await window.until("the closed sidebar", left: false, right: false)
      #expect(host.firstResponder === composer, "\(String(describing: host.firstResponder))")
      // Showing a side takes the keyboard from nothing.
      let elsewhere = try window.focus("command-center")
      try #require(window.actions).toggleSidebar()
      try await window.until("the sidebar", left: true, right: false)
      #expect(host.firstResponder === elsewhere)
      // Nor does hiding a side that does not hold it: the middle's button keeps it.
      try #require(window.actions).toggleBackground()
      try await window.until("the panel", left: true, right: true)
      let middle = try window.focus("command-center")
      try #require(window.actions).toggleSidebar()
      try await window.until("the closed sidebar again", left: false, right: true)
      #expect(host.firstResponder === middle)
      // The panel's toggle button, pressed through accessibility with the keyboard inside the panel.
      try window.focus("inspector-toggle")
      try window.press("inspector-toggle")
      try await window.until("the closed panel", left: false, right: false)
      #expect(host.firstResponder === composer, "\(String(describing: host.firstResponder))")
      await model.disconnect()
    }

    /// The environment form has the middle column, so there is no composer to hand the keyboard to.
    @Test func withNoComposerTheKeyboardGoesToTheSearch() async throws {
      let model = try await ListFixture.model()
      let window = Window(model)
      defer { window.close() }
      try await window.until("the sidebar", left: true, right: false)
      model.openEnvironmentForm(id: ListFixture.b4app)
      let host = window.screen.window.window
      try await window.screen.until("the form") {
        SideKeyboard.composer(in: host.contentView) == nil && window.actions != nil
      }
      try window.focus("view-options")
      try #require(window.actions).toggleSidebar()
      try await window.until("the closed sidebar", left: false, right: false)
      try await passes(window)
      let frame = try #require(window.frame("command-center"))
      let search = try #require(try window.hit(CGPoint(x: frame.midX, y: frame.midY)))
      #expect(search is NSControl)
      #expect(host.firstResponder === search, "\(String(describing: host.firstResponder))")
      await model.disconnect()
    }

    /// A side closed by no toggle: the window narrows and the panel gives way.
    @Test func aSideThatGivesWayWithFocusInItHandsItOn() async throws {
      let model = try await ListFixture.model()
      open(left: true, right: true, in: model)
      let window = Window(model)
      defer { window.close() }
      try await window.until("the columns", left: true, right: true)
      let host = window.screen.window.window
      try await window.screen.until("the composer") { SideKeyboard.composer(in: host.contentView) != nil }
      try window.focus("inspector-toggle")
      window.size.width = 800
      try await window.until("the panel to give way", left: true, right: false)
      try await passes(window)
      #expect(
        host.firstResponder === SideKeyboard.composer(in: host.contentView),
        "\(String(describing: host.firstResponder))")
      // And the menu's way: opening the panel here takes the sidebar's place.
      try window.focus("view-options")
      try #require(window.actions).toggleBackground()
      try await window.until("the panel in the sidebar's place", left: false, right: true)
      try await passes(window)
      #expect(
        host.firstResponder === SideKeyboard.composer(in: host.contentView),
        "\(String(describing: host.firstResponder))")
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
      window.size.width = 1300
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
      window.size.width = 1300
      try await window.until("both", left: true, right: true)
      window.size.width = 800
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

    @Test func aChangeOfTheColumnsOrTheWindowsSizeClosesThePopover() async throws {
      let model = try await ListFixture.model()
      let window = Window(model)
      defer { window.close() }
      try await window.screen.until("the rows") { window.peek.rowFrames["quiet"] != nil }
      window.peek.hover.toggle("quiet", selected: nil)
      try window.press("inspector-toggle")
      try await window.screen.until("the panel to close it") { window.peek.hover.shown == nil }
      window.peek.hover.toggle("quiet", selected: nil)
      window.size.width = 1200
      try await window.screen.until("the resize to close it") { window.peek.hover.shown == nil }
      // The columns stay as they are, but the window's bottom margin moves the popover.
      window.peek.hover.toggle("quiet", selected: nil)
      #expect(window.peek.hover.shown == "quiet")
      window.size.height = 640
      try await window.screen.until("the shorter window to close it") { window.peek.hover.shown == nil }
      await model.disconnect()
    }

    // MARK: Hit testing

    /// The top rows are where a title bar would be, and AppKit moves a window by a press on a view that lets
    /// it: hit testing finds each control itself, and the strip in an empty stretch. No press is sent.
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
      // New thread and view options take a press at their edges too, where AppKit's title bar still is.
      for id in ["view-options", "new-thread-toolbar"] {
        let frame = try #require(window.frame(id))
        for x in [frame.minX + 4, frame.maxX - 4] {
          for y in [frame.minY + 4, frame.maxY - 4] {
            let hit = try window.hit(CGPoint(x: x, y: y))
            #expect(hit is NSControl && hit?.mouseDownCanMoveWindow == false, "\(id) at \(x), \(y)")
          }
        }
      }
      // Where view options and New thread were; beside the search; between the pane's title and its toggle.
      for x in [CGFloat(110), 150, 182, 200] { try empty(x) }
      try empty(255)
      try empty(985)
      try empty(1200)
      // Each divider is found at its centre over the side's rule, in the top rows too.
      for id in ["sidebar-resize", "inspector-resize"] {
        let divider = try #require(window.frame(id), "no \(id)")
        #expect(divider.width == 8, "\(id)")
        for y in [CGFloat(26), 400] {
          let hit = try window.hit(CGPoint(x: divider.midX, y: y))
          #expect(
            hit is ColumnDivider.Handle,
            "\(id) at \(y): \(hit.map { "\(type(of: $0))" } ?? "nothing")")
          #expect(hit?.mouseDownCanMoveWindow == false, "\(id) at \(y) moves the window")
        }
      }
      // The same with each side closed: the toggles are pressed through accessibility.
      try window.press("sidebar-toggle")
      try await window.until("the closed sidebar", left: false, right: true)
      try window.press("inspector-toggle")
      try await window.until("the closed panel", left: false, right: false)
      try check(["sidebar-toggle", "command-center", "inspector-toggle"])
      // The columns have their places before the list has slid away from over them.
      try await window.screen.until("the slide to end") {
        (try? window.hit(CGPoint(x: 122, y: 26))) is ChromeDragStrip.Handle
      }
      // Where New thread was, beside the list's toggle.
      for x in [CGFloat(122), 134, 146, 200] { try empty(x) }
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
      let host = window.screen.window.window
      let visible = try #require(host.screen ?? NSScreen.main).visibleFrame
      try await window.screen.until("the search") { window.screen.has("command-center") }
      // The palette is kept on the screen, which may be narrower than the window: the search goes to its
      // middle, with room under it for the panel, so that nothing holds the palette back.
      let across = try #require(window.screen.frame("command-center")).midX - host.frame.minX
      host.setFrameOrigin(NSPoint(x: visible.midX - across, y: visible.maxY - MacShellTests.height))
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
