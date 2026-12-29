#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// New thread and view options over the sidebar's tiles, read from the hosted sidebar.
  @Suite(.serialized) @MainActor struct SidebarActionsTests {
    private static func ink(
      _ screen: HostedScreen, _ line: CGRect, from x: CGFloat, to end: CGFloat
    ) -> ClosedRange<CGFloat>? {
      SidebarPixels.inkColumns(
        of: screen.window.host, in: CGRect(x: x, y: line.minY + 6, width: end - x, height: line.height - 12))
    }

    @Test(arguments: [CGFloat(220), 240, 400])
    func theButtonsStandOnTheGrid(_ width: CGFloat) async throws {
      let model = try await ListFixture.model()
      let screen = try await HostedScreen.sidebar(model, width: width)
      defer { screen.close() }
      let new = try screen.place("new-thread-toolbar")
      let options = try screen.place("view-options")
      #expect(new == CGRect(x: 12, y: 0, width: width - 62, height: 32), "\(new)")
      #expect(options == CGRect(x: width - 44, y: 0, width: 32, height: 32), "\(options)")
      let tile = try screen.place("sidebar-tile-needYou")
      #expect(tile.minX == 12 && tile.minY == 40, "\(tile)")

      // The fills are the tiles', as large as the frames, with nothing between them.
      let x = [new.minX + 0.5, new.maxX - 0.5, options.minX + 0.5, options.maxX - 0.5]
      let filled = SidebarPixels.rgb(
        of: screen.window.host, at: x.map { CGPoint(x: $0, y: 16) } + [CGPoint(x: tile.midX, y: 43)])
      #expect(filled.allSatisfy { $0 != nil && $0 == filled[0] }, "\(filled)")
      let bare = SidebarPixels.rgb(
        of: screen.window.host,
        at: [
          CGPoint(x: new.minX - 0.5, y: 16), CGPoint(x: new.maxX + 3, y: 16),
          CGPoint(x: options.maxX + 0.5, y: 16), CGPoint(x: new.midX, y: 36),
        ])
      #expect(bare.allSatisfy { $0 != nil && $0 == bare[0] && $0 != filled[0] }, "\(bare)")
      // The tiles' corners.
      let corner = SidebarPixels.rgb(
        of: screen.window.host, at: [new, options].map { CGPoint(x: $0.minX + 1, y: 1) })
      #expect(corner.allSatisfy { $0 == bare[0] }, "\(corner)")
      await model.disconnect()
    }

    /// New thread's plus starts where the marks of the tiles under it do, and its words 8 pt after it. The
    /// words' start is what a Retina display draws, and one that is not.
    @Test(arguments: [(CGFloat(2), CGFloat(44)), (1, 45.5)])
    func thePlusStandsOverTheTilesMarks(_ scale: CGFloat, _ start: CGFloat) async throws {
      let model = try await ListFixture.model()
      let screen = try await HostedScreen.sidebar(model, scale: scale)
      defer { screen.close() }
      let line = try screen.place("new-thread-toolbar")
      let tile = try screen.place("sidebar-tile-needYou")
      let mark = SidebarPixels.inkColumns(
        of: screen.window.host, in: CGRect(x: 14, y: tile.minY + 8, width: 20, height: 18))
      let plus = Self.ink(screen, line, from: 14, to: 40)?.lowerBound
      #expect(SidebarPixels.isNear(plus, try #require(mark).lowerBound, display: scale), "\(plus ?? -1)")
      let words = Self.ink(screen, line, from: 40, to: 120)?.lowerBound
      #expect(SidebarPixels.isNear(words, start, display: scale), "\(words ?? -1)")
      await model.disconnect()
    }

    @Test func theWordsAndTheShortcutAreWholeAtTheNarrowest() async throws {
      let model = try await ListFixture.model()
      let wide = try await HostedScreen.sidebar(model, width: 400)
      defer { wide.close() }
      let narrow = try await HostedScreen.sidebar(model, width: 220)
      defer { narrow.close() }
      let line = try narrow.place("new-thread-toolbar")
      // In the wide one the words end long before the middle and the shortcut starts long after it.
      let words = try #require(Self.ink(wide, line, from: 14, to: 200))
      let shortcut = try #require(Self.ink(wide, line, from: 200, to: 348))
      #expect(words.upperBound < 150 && shortcut.lowerBound > 300, "\(words) \(shortcut)")
      let split = words.upperBound + 3
      #expect(Self.ink(narrow, line, from: 14, to: split) == words)
      let end = line.maxX - 2
      let cut = try #require(Self.ink(narrow, line, from: split, to: end))
      #expect(cut.lowerBound == shortcut.lowerBound - 180 && cut.upperBound == shortcut.upperBound - 180)
      await model.disconnect()
    }

    /// Every part of each button takes its press. Under the app's title bar is `MacShellTests`'.
    @Test func aPressAnywhereOnAButtonReachesIt() async throws {
      let model = try await ListFixture.model()
      let screen = try await HostedScreen.sidebar(model)
      defer { screen.close() }
      for id in ["new-thread-toolbar", "view-options"] {
        let frame = try screen.place(id)
        let window = screen.window.window
        let content = try #require(window.contentView)
        func hit(_ x: CGFloat, _ y: CGFloat) -> NSView? {
          (content.superview ?? content).hitTest(CGPoint(x: x, y: window.frame.height - y))
        }
        let control = try #require(hit(frame.midX, frame.midY) as? NSControl, "\(id)")
        #expect(!control.mouseDownCanMoveWindow)
        for (x, y) in [
          (frame.minX + 4, frame.minY + 4), (frame.maxX - 4, frame.minY + 4),
          (frame.minX + 4, frame.maxY - 4), (frame.maxX - 4, frame.maxY - 4),
        ] {
          #expect(hit(x, y) === control, "\(id) at \(x), \(y)")
        }
      }
      await model.disconnect()
    }

    @Test func newThreadOpensTheComposer() async throws {
      let model = try await ListFixture.model()
      model.selectedThreadId = "quiet"
      let screen = try await HostedScreen.sidebar(model)
      defer { screen.close() }
      let asked = model.newThreadFocusRequest
      let button = try #require(screen.element("new-thread-toolbar"))
      #expect(button.label == "New thread")
      #expect(button.object.accessibilityHelp?() == "New thread (\u{2318}N)")
      #expect(button.object.accessibilityPerformPress?() == true)
      try await screen.until("the composer") { model.newThreadFocusRequest == asked + 1 }
      #expect(model.selectedThreadId == nil)
      await model.disconnect()
    }

    @Test(arguments: [CGFloat(2), 1])
    func withNoMacToTakeAThreadItIsDimmedAndSaysWhy(_ scale: CGFloat) async throws {
      let model = try await ListFixture.model()
      let live = try await HostedScreen.sidebar(model, scale: scale)
      defer { live.close() }
      let blocked = WorkspaceModel(transportProvider: {
        throw WorkspaceError(.endpointUnavailable, "offline")
      })
      let reason = try #require(blocked.newThreadEntryReason)
      let screen = try await HostedScreen.sidebar(blocked, scale: scale)
      defer { screen.close() }
      let button = try #require(screen.element("new-thread-toolbar"))
      #expect(button.object.accessibilityHelp?() == reason)
      #expect(button.object.isAccessibilityEnabled?() == false)
      #expect(screen.element("view-options")?.object.isAccessibilityEnabled?() == true)
      let words = CGRect(x: 14, y: 4, width: 100, height: 24)
      let ink = try #require(SidebarPixels.darkest(of: live.window.host, in: words))
      let dimmed = try #require(SidebarPixels.darkest(of: screen.window.host, in: words))
      #expect(ink.red < 40 && dimmed.red > 100 && dimmed.red < 180, "\(ink) \(dimmed)")
      // The words fade and the box does not.
      let box = SidebarPixels.rgb(
        of: screen.window.host, at: [CGPoint(x: 100, y: 3), CGPoint(x: 212, y: 3)])
      #expect(box[0] != nil && box[0] == box[1], "\(box)")
      await model.disconnect()
    }

    /// A box over the tiles' row or in it: a point of its fill clear of its words, and the box its ink is in.
    private struct Face {
      struct Drawn: Equatable {
        /// The fill, and the darkest of the words or the symbol.
        var fill: SidebarPixels.RGB
        var ink: SidebarPixels.RGB
      }

      let id: String
      let fill: CGPoint
      let words: CGRect

      init(_ id: String, in screen: HostedScreen) throws {
        let frame = try screen.place(id)
        self.id = id
        fill = CGPoint(x: frame.midX, y: frame.minY + 2)
        words = frame.insetBy(dx: 5, dy: 5)
      }

      @MainActor func drawn(in screen: HostedScreen) throws -> Drawn {
        let host = screen.window.host
        let fill = try #require(SidebarPixels.rgb(of: host, at: [fill])[0])
        return Drawn(fill: fill, ink: try #require(SidebarPixels.darkest(of: host, in: words)))
      }
    }

    private static let faces = ["new-thread-toolbar", "view-options", "sidebar-tile-needYou"]

    /// New thread, view options and a tile darken alike under the pointer, and only the one it is over.
    @Test(arguments: [CGFloat(2), 1])
    func theThreeAnswerThePointerAlike(_ scale: CGFloat) async throws {
      let model = try await ListFixture.model()
      let screen = try await HostedScreen.sidebar(model, scale: scale)
      defer { screen.close() }
      let faces = try Self.faces.map { try Face($0, in: screen) }
      // All three fills belong to one frame. Drawing a whole bitmap for each fill and each unused
      // ink sample held the main actor through other screens' animations.
      func fills() -> [SidebarPixels.RGB?] {
        SidebarPixels.rgb(of: screen.window.host, at: faces.map(\.fill))
      }
      let rest = try fills().map { try #require($0) }
      #expect(rest.allSatisfy { $0 == SidebarPixels.RGB(LLA.Palette.surfaceRaised, .light) }, "\(rest)")
      var over: [SidebarPixels.RGB] = []
      for (index, face) in faces.enumerated() {
        screen.move(to: CGPoint(x: face.fill.x, y: face.words.midY))
        var sample: [SidebarPixels.RGB?] = []
        try await screen.until("\(face.id) under the pointer", timeout: .seconds(30)) {
          sample = fills()
          return sample[index] != nil && sample[index] != rest[index]
        }
        over.append(try #require(sample[index]))
        for other in faces.indices where other != index {
          #expect(sample[other] == rest[other], "\(faces[other].id) under \(face.id)")
        }
        await Task.yield()
      }
      #expect(over.allSatisfy { $0 == over[0] && $0.red < rest[0].red }, "\(over)")
      screen.move(to: CGPoint(x: 120, y: 480))
      try await screen.until("nothing under the pointer", timeout: .seconds(30)) {
        fills().elementsEqual(rest) { $0 == $1 }
      }
      await model.disconnect()
    }

    private static func mouse(
      _ type: NSEvent.EventType, on face: Face, in screen: HostedScreen
    ) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type,
          location: CGPoint(x: face.fill.x, y: screen.window.host.bounds.height - face.words.midY),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: screen.window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: type == .leftMouseDown ? 1 : 0))
    }

    /// What a tile draws while the mouse is held on it, then the release. Its button is SwiftUI's own.
    private static func heldTile(in screen: HostedScreen) throws -> Face.Drawn {
      let tile = try Face("sidebar-tile-needYou", in: screen)
      let rest = try tile.drawn(in: screen)
      screen.window.window.sendEvent(try mouse(.leftMouseDown, on: tile, in: screen))
      try screen.layout("the held tile") { (try? tile.drawn(in: screen) != rest) ?? false }
      defer { (try? mouse(.leftMouseUp, on: tile, in: screen)).map(screen.window.window.sendEvent) }
      return try tile.drawn(in: screen)
    }

    /// What `face` draws while its AppKit button is highlighted, as AppKit keeps it while it follows a press
    /// and `begin` says one began; then the face at rest again. AppKit's own loop is never entered: it takes
    /// the release from the application's queue, and an event posted there stops the main run loop, which
    /// ends the test process.
    private static func held(
      _ face: Face, in screen: HostedScreen, by begin: () -> Void
    ) throws -> Face.Drawn {
      let rest = try face.drawn(in: screen)
      let window = screen.window.window
      let content = try #require(window.contentView)
      let point = CGPoint(x: face.fill.x, y: window.frame.height - face.words.midY)
      func button() -> NSButton? { (content.superview ?? content).hitTest(point) as? NSButton }
      // Keep the button down even through a frame without a highlight, as when the pointer
      // leaves the button and comes back. Wait for an actual sample before restoring it.
      let background = try #require(window as? BackgroundWindow)
      try #require(button()).isHighlighted = false
      background.simulatedButton = true
      defer {
        background.simulatedButton = nil
        button()?.isHighlighted = false
      }
      begin()
      try screen.layout("\(face.id) tracking the press") {
        button()?.isHighlighted = false
        return background.sampledButton
      }
      #expect(try face.drawn(in: screen) == rest)
      try screen.layout("\(face.id) held") {
        button()?.isHighlighted = true
        return (try? face.drawn(in: screen) != rest) ?? false
      }
      let held = try face.drawn(in: screen)
      background.simulatedButton = false
      button()?.isHighlighted = false
      try screen.layout("\(face.id) at rest") {
        background.sampledButton && ((try? face.drawn(in: screen)) == rest)
      }
      return held
    }

    /// Held, New thread dims as a tile does.
    @Test(arguments: [CGFloat(2), 1])
    func newThreadDimsUnderAPressAsATileDoes(_ scale: CGFloat) async throws {
      let model = try await ListFixture.model()
      let screen = try await HostedScreen.sidebar(model, scale: scale)
      defer { screen.close() }
      let new = try Face("new-thread-toolbar", in: screen)
      let rest = try new.drawn(in: screen)
      let press = try Self.mouse(.leftMouseDown, on: new, in: screen)
      try #require(press.window === screen.window.window)
      var deliveries = 0
      let held = try Self.held(new, in: screen) {
        deliveries += 1
        screen.window.window.sendEvent(press)
      }
      #expect(deliveries == 1)
      let tile = try Self.heldTile(in: screen)
      #expect(tile.ink.red > rest.ink.red + 30, "\(tile)")
      #expect(
        held.ink.distance(to: tile.ink) <= 3 && held.fill.distance(to: tile.fill) <= 2, "\(held), \(tile)")
      await model.disconnect()
    }

    /// Follows `menu` from its opening, reads the screen in the menu's own event loop, and closes it once what
    /// it read `settled`, after a few passes at the least and ten seconds' worth at the most.
    @MainActor private final class OpenMenu<Value> {
      let menu: NSMenu
      let read: () throws -> Value
      let settled: (Value) -> Bool
      private(set) var result: Result<Value, Error>?
      private(set) var ended = false
      private var began = false
      private var passes = 0

      init(_ menu: NSMenu, read: @escaping () throws -> Value, settled: @escaping (Value) -> Bool) {
        self.menu = menu
        self.settled = settled
        self.read = read
      }

      func tracking(_ now: Bool) { if now { began = true } else { ended = true } }

      func pass() {
        guard began, !ended else { return }
        passes += 1
        guard passes >= 6 else { return }
        let read = Result(catching: read)
        result = read
        if passes >= 200 || (try? settled(read.get())) ?? true { menu.cancelTracking() }
      }
    }

    /// Runs `open`, which opens `menu`: what `read` gave while it was open. A click anywhere, or another app
    /// coming forward, closes a menu; one closed before it was read is opened again.
    private static func whileOpen<Value>(
      _ menu: NSMenu, tries: Int = 5, read: @escaping () throws -> Value,
      settled: @escaping (Value) -> Bool = { _ in true },
      by open: () -> Void
    ) throws -> Value {
      let opened = OpenMenu(menu, read: read, settled: settled)
      let watches = [
        (NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false),
      ].map { name, now in
        NotificationCenter.default.addObserver(forName: name, object: menu, queue: nil) { _ in
          MainActor.assumeIsolated { opened.tracking(now) }
        }
      }
      // The common modes are also the open menu's.
      let timer = Timer(timeInterval: 0.05, repeats: true) { _ in MainActor.assumeIsolated { opened.pass() } }
      RunLoop.main.add(timer, forMode: .common)
      defer {
        timer.invalidate()
        watches.forEach(NotificationCenter.default.removeObserver)
      }
      open()
      // The menu's closing can stop the run loop it was opened in, and the main one's stopping ends the
      // process, so it is waited for in loops of its own.
      let deadline = Date.now + 60
      while !opened.ended, Date.now < deadline { CFRunLoopRunInMode(.defaultMode, 0.01, false) }
      if opened.result == nil, opened.ended, tries > 1 {
        return try whileOpen(menu, tries: tries - 1, read: read, settled: settled, by: open)
      }
      return try #require(opened.result).get()
    }

    /// The menu button drawn over view options, and its own menu.
    private static func menuButton(
      _ options: Face, in screen: HostedScreen
    ) throws -> (button: NSPopUpButton, menu: NSMenu) {
      let window = screen.window.window
      let content = try #require(window.contentView)
      let point = CGPoint(x: options.fill.x, y: window.frame.height - options.words.midY)
      let button = try #require((content.superview ?? content).hitTest(point) as? NSPopUpButton)
      return (button, try #require(button.menu))
    }

    /// From its own menu's saying that it opens until it says that it has closed, view options is dimmed as a
    /// held tile is, whatever AppKit does with the button's highlight. Another's menu leaves it as it is. No
    /// menu is opened here: `aRealMenuDimsViewOptions` opens it.
    @Test(arguments: [CGFloat(2), 1])
    func viewOptionsIsDimmedWhileItsMenuSaysItIsOpen(_ scale: CGFloat) async throws {
      let model = try await ListFixture.model()
      let screen = try await HostedScreen.sidebar(model, scale: scale)
      defer { screen.close() }
      let options = try Face("view-options", in: screen)
      let rest = try options.drawn(in: screen)
      let tile = try Self.heldTile(in: screen)
      let (button, menu) = try Self.menuButton(options, in: screen)
      func say(_ name: Notification.Name, _ menu: NSMenu) {
        NotificationCenter.default.post(name: name, object: menu)
      }
      func afterAFewPasses() async throws -> Face.Drawn {
        let end = Date.now + 0.3
        try await screen.until("a few passes") { Date.now > end }
        return try options.drawn(in: screen)
      }
      let other = NSMenu()
      say(NSMenu.didBeginTrackingNotification, other)
      #expect(try await afterAFewPasses() == rest)
      say(NSMenu.didBeginTrackingNotification, menu)
      let open = try await afterAFewPasses()
      #expect(!button.isHighlighted)
      #expect(open.fill.distance(to: tile.fill) <= 2 && open.ink.red > rest.ink.red + 20, "\(open), \(tile)")
      say(NSMenu.didEndTrackingNotification, other)
      #expect(try await afterAFewPasses() == open)
      say(NSMenu.didEndTrackingNotification, menu)
      #expect(try await afterAFewPasses() == rest)
      await model.disconnect()
    }

    /// The same of the real menu, opened as a click opens it, by an accessibility press, and by the
    /// accessibility action that shows a menu, for which AppKit does not highlight the button.
    ///
    /// Only with `B4APP_REAL_MENU=1`, never in CI: the menus show on this Mac's screen for a moment, and a
    /// click or another app can close one. In a process of its own: once AppKit has run a menu, a window
    /// closing later can stop the main run loop, which ends the process with a code of 0 and no failure. So
    /// only the code given at the end passes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_REAL_MENU"] == "1"))
    func aRealMenuDimsViewOptions() async {
      await #expect(processExitsWith: .exitCode(73)) {
        try await Self.checkViewOptionsWhileItsMenuIsOpen()
        exit(73)
      }
    }

    private static func checkViewOptionsWhileItsMenuIsOpen() async throws {
      let model = try await ListFixture.model()
      // Left open: its closing is what could end the process.
      let screen = try await HostedScreen.sidebar(model)
      let options = try Face("view-options", in: screen)
      let rest = try options.drawn(in: screen)
      let (button, menu) = try Self.menuButton(options, in: screen)

      let other = NSMenu()
      other.addItem(withTitle: "Another", action: nil, keyEquivalent: "")
      let beside = try Self.whileOpen(other, read: { try options.drawn(in: screen) }) {
        other.popUp(positioning: nil, at: .zero, in: screen.window.host)
      }
      #expect(beside == rest)

      let tile = try Self.heldTile(in: screen)
      let ways: [(String, () -> Void)] = [
        ("a click", { button.performClick(nil) }),
        ("an accessibility press", { _ = button.accessibilityPerformPress() }),
        ("the accessibility menu action", { _ = button.accessibilityPerformShowMenu() }),
      ]
      for (way, open) in ways {
        let drawn = try Self.whileOpen(
          menu,
          read: {
            screen.window.host.layoutSubtreeIfNeeded()
            return try options.drawn(in: screen)
          }, settled: { $0 != rest }, by: open)
        #expect(drawn.fill.distance(to: tile.fill) <= 2, "\(way): \(drawn), \(tile)")
        #expect(drawn.ink.red > rest.ink.red + 20, "\(way): \(drawn), \(rest)")
        try await screen.until("at rest after \(way)") { (try? options.drawn(in: screen) == rest) ?? false }
      }
      await model.disconnect()
    }

    /// On a Retina display and on one that is not.
    @Test(arguments: [CGFloat(2), 1])
    func aFilterFillsViewOptionsInInk(_ scale: CGFloat) async throws {
      let model = try await ListFixture.model()
      let screen = try await HostedScreen.sidebar(model, scale: scale)
      defer { screen.close() }
      let box = try screen.place("view-options").insetBy(dx: 5, dy: 5)
      func face() throws -> (area: CGFloat, ink: Int) {
        let ink = try #require(SidebarPixels.inkColumns(of: screen.window.host, in: box))
        let darkest = try #require(SidebarPixels.darkest(of: screen.window.host, in: box))
        #expect(abs((ink.lowerBound + ink.upperBound) / 2 - box.midX) <= 0.5, "\(ink) in \(box)")
        return (try #require(SidebarPixels.inkArea(of: screen.window.host, in: box)), darkest.red)
      }
      #expect(screen.label("view-options") == "View options")
      #expect(screen.value("view-options") == "None")
      let plain = try face()
      #expect(plain.ink > 60, "\(plain)")
      model.connectionFilter = "c1"
      try await screen.until("the filled symbol") { (try? face().ink) ?? 255 < 40 }
      // The disc is drawn on far more of the button than the plain symbol's three lines.
      let filled = try face()
      #expect(filled.area > 2 * plain.area, "\(filled), \(plain)")
      #expect(screen.label("view-options") == "View options")
      #expect(screen.value("view-options") == "Codex")
      await model.disconnect()
    }
  }
#endif
