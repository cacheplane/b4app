#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing

  @testable import WorkspaceUI

  /// The Mac window's own chrome: its hidden title bar, the empty toolbar that leaves for full screen,
  /// and the strip that drags the window.
  @Suite(.serialized) @MainActor struct WindowChromeTests {
    /// Answers the double-click setting itself: a real suite also reads this Mac's global setting.
    private nonisolated final class Setting: UserDefaults {
      nonisolated(unsafe) var value: String?
      override func string(forKey key: String) -> String? {
        key == "AppleActionOnDoubleClick" ? value : nil
      }
    }

    private func setting(_ value: String?) throws -> UserDefaults {
      let defaults = try #require(Setting(suiteName: "b4app.tests.window-chrome"))
      defaults.value = value
      return defaults
    }

    @MainActor private final class FullScreenSeen { var value: Bool? }

    private struct Probe: View {
      let seen: FullScreenSeen
      @Environment(\.windowIsFullScreen) private var isFullScreen
      var body: some View {
        Color.clear.onChange(of: isFullScreen, initial: true) { _, value in seen.value = value }
      }
    }

    private func withWindow(
      seen: FullScreenSeen = FullScreenSeen(), _ body: (NSWindow) async throws -> Void
    ) async throws {
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      window.contentView = NSHostingView(rootView: Probe(seen: seen).modifier(WindowChromeHost()))
      try await turns(window)
      try await body(window)
    }

    private func turns(_ window: NSWindow) async throws {
      for _ in 0..<8 {
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(5))
      }
    }

    @Test func theDoubleClickFollowsTheSystemsSetting() throws {
      #expect(TitleBarDoubleClick.read(try setting("Maximize")) == .zoom)
      #expect(TitleBarDoubleClick.read(try setting("Minimize")) == .minimize)
      #expect(TitleBarDoubleClick.read(try setting("None")) == .none)
      #expect(TitleBarDoubleClick.read(try setting(nil)) == .zoom)
    }

    @Test func aHostedWindowHasAnEmptyUnifiedToolbarAndFullSizeContent() async throws {
      try await withWindow { window in
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.titlebarAppearsTransparent)
        #expect(window.titleVisibility == .hidden)
        #expect(window.toolbar?.items.isEmpty == true)
        #expect(window.toolbarStyle == .unified)
        #expect(window.titlebarSeparatorStyle == .none)
      }
    }

    /// A tab bar would hang from the title bar, whose height is taken off the content, and cover it.
    @Test func theWindowTakesNoTabs() async throws {
      try await withWindow { window in
        #expect(window.tabbingMode == .disallowed)
      }
    }

    @Test func theToolbarLeavesForFullScreenAndReturns() async throws {
      try await withWindow { window in
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        #expect(window.toolbar == nil)
        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
        #expect(window.toolbar?.items.isEmpty == true)
        #expect(window.toolbarStyle == .unified)
      }
    }

    /// AppKit leaves the returned toolbar hidden, and the traffic lights 16 pt down instead of 26.
    @Test func theToolbarIsShownAgainAfterFullScreen() async throws {
      try await withWindow { window in
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
        window.toolbar?.isVisible = false
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        #expect(window.toolbar?.isVisible == true)
      }
    }

    @Test func theContentIsToldOfItsOwnWindowsFullScreen() async throws {
      let seen = FullScreenSeen()
      try await withWindow(seen: seen) { window in
        #expect(seen.value == false)
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: NSWindow())
        try await turns(window)
        #expect(seen.value == false)
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        try await turns(window)
        #expect(seen.value == true)
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        try await turns(window)
        #expect(seen.value == false)
      }
    }

    /// The whole window, its title bar's area included, since the content goes under it.
    @Test func theWindowShrinksToItsMinimumAndNoFurther() async throws {
      func shrunk(_ window: NSWindow) async throws -> CGSize {
        window.setContentSize(CGSize(width: 1000, height: 800))
        try await turns(window)
        window.setContentSize(CGSize(width: 300, height: 300))
        try await turns(window)
        return window.frame.size
      }
      try await withWindow { window in
        #expect(window.contentLayoutRect.height < window.frame.height, "no title bar to allow for")
        var least = try await shrunk(window)
        #expect(least == CGSize(width: 740, height: 600))
        #expect(window.contentMinSize == CGSize(width: 740, height: 600))
        // The toolbar, and so the title bar's height, goes and comes back with full screen.
        for name in [
          NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
          NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification,
        ] {
          NotificationCenter.default.post(name: name, object: window)
          least = try await shrunk(window)
          #expect(least == CGSize(width: 740, height: 600), "after \(name.rawValue)")
        }
      }
    }

    /// The title bar leaves the content no safe area: a scroll view that touched one would reach up over the
    /// top row and take its presses.
    @Test func theTitleBarLeavesNoSafeArea() async throws {
      try await withWindow { window in
        let content = try #require(window.contentView)
        #expect(window.contentLayoutRect.maxY < window.frame.height, "no title bar to allow for")
        #expect(content.safeAreaInsets.top == 0)
        for name in [
          NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
          NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification,
        ] {
          NotificationCenter.default.post(name: name, object: window)
          try await turns(window)
          #expect(content.safeAreaInsets.top == 0, "after \(name.rawValue)")
        }
      }
    }

    @Test func aViewThatChangesWindowsForgetsTheOldOnesFullScreen() async throws {
      let seen = FullScreenSeen()
      try await withWindow(seen: seen) { window in
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        try await turns(window)
        #expect(seen.value == true)
        let host = try #require(window.contentView)
        window.contentView = nil
        let other = NSWindow(
          contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        other.contentView = host
        try await turns(other)
        #expect(seen.value == false)
      }
    }

    /// What a press on the strip, and the mouse events after it, did, with the window's own actions
    /// replaced.
    private func press(
      clicks: Int, setting value: String?, then later: [NSEvent.EventType] = []
    ) throws -> [String] {
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 200, height: 52),
        styleMask: [.titled, .miniaturizable, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      var done: [String] = []
      let defaults = try setting(value)
      let handle = ChromeDragStrip.Handle()
      handle.doubleClick = { TitleBarDoubleClick.read(defaults) }
      handle.drag = { _, _ in done.append("drag") }
      handle.zoom = { _ in done.append("zoom") }
      handle.minimize = { _ in done.append("minimize") }
      window.contentView = handle
      #expect(!handle.mouseDownCanMoveWindow)
      func event(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(
          NSEvent.mouseEvent(
            with: type, location: CGPoint(x: 100, y: 26), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
            pressure: type == .leftMouseUp ? 0 : 1))
      }
      handle.mouseDown(with: try event(.leftMouseDown))
      for type in later {
        switch type {
        case .leftMouseDragged: handle.mouseDragged(with: try event(type))
        case .leftMouseUp: handle.mouseUp(with: try event(type))
        default: break
        }
      }
      return done
    }

    @Test func aPressThatMovesDragsTheWindowOnce() throws {
      #expect(
        try press(clicks: 1, setting: "Maximize", then: [.leftMouseDragged, .leftMouseDragged]) == ["drag"])
    }

    /// A drag begun at the press outlived a quick click and took the next press, so a double click
    /// zoomed nothing.
    @Test func aPressAloneStartsNoDrag() throws {
      #expect(try press(clicks: 1, setting: "Maximize") == [])
      #expect(try press(clicks: 1, setting: "Maximize", then: [.leftMouseUp, .leftMouseDragged]) == [])
    }

    @Test func aDoublePressStartsNoDrag() throws {
      #expect(try press(clicks: 2, setting: nil, then: [.leftMouseDragged]) == ["zoom"])
    }

    @Test func aDoublePressDoesWhatTheSettingSays() throws {
      #expect(try press(clicks: 2, setting: nil) == ["zoom"])
      #expect(try press(clicks: 2, setting: "Minimize") == ["minimize"])
      #expect(try press(clicks: 2, setting: "None") == [])
    }
  }
#endif
