import SwiftUI

extension EnvironmentValues {
  /// Whether this Mac window is in full screen, where it has no traffic lights to leave room for.
  /// Always false on iOS.
  @Entry var windowIsFullScreen = false

  /// Whether this Mac window's sidebar shows. A hidden one stays mounted beside the window, and nothing in
  /// it moves. Always true on iOS, whose list has `listPresence`.
  @Entry var sidebarShown = true

  /// Rises each time this Mac window's count of waiting threads is pressed: its list then shows the cards,
  /// letting go of its pressed tile and its scrolled place.
  @Entry var cardsRequest = 0
}

#if os(macOS)
  import AppKit

  /// Applied once to the window's root. Sets the window up, holds it to `WindowColumns.minimumWindow`
  /// and publishes `\.windowIsFullScreen`.
  ///
  /// The content goes up to the window's top under a hidden title bar. An empty unified toolbar centres
  /// the traffic lights 26 pt down, the middle of our own 52 pt top row (`TopRow.height`), and the safe
  /// area it leaves at the top, 66 pt on macOS 26, is taken away. In full screen the toolbar would
  /// cover the row, so it leaves for as long as that lasts.
  struct WindowChromeHost: ViewModifier {
    @State private var isFullScreen = false

    func body(content: Content) -> some View {
      content
        .environment(\.windowIsFullScreen, isFullScreen)
        .frame(minWidth: WindowColumns.minimumWindow.width, minHeight: WindowColumns.minimumWindow.height)
        .background(WindowChromeSetup(isFullScreen: $isFullScreen))
        .ignoresSafeArea(.container, edges: .top)
    }
  }

  /// Sets up the window it is in, and follows that window in and out of full screen.
  private struct WindowChromeSetup: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> Setup { Setup() }
    func updateNSView(_ view: Setup, context: Context) {
      view.publishFullScreen = { [$isFullScreen] in $isFullScreen.wrappedValue = $0 }
    }

    final class Setup: NSView {
      var publishFullScreen: ((Bool) -> Void)?
      private var layoutObservation: NSKeyValueObservation?

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        layoutObservation = nil
        guard let window else { return }
        for (name, action) in [
          (NSWindow.willEnterFullScreenNotification, #selector(willEnterFullScreen)),
          (NSWindow.didEnterFullScreenNotification, #selector(didEnterFullScreen)),
          (NSWindow.willExitFullScreenNotification, #selector(willExitFullScreen)),
          (NSWindow.didExitFullScreenNotification, #selector(didExitFullScreen)),
        ] {
          center.addObserver(self, selector: action, name: name, object: window)
        }

        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        // A tab bar hangs from the title bar, whose height `dropTitleBarSafeArea` takes off the content:
        // it would cover what is under the top rows.
        window.tabbingMode = .disallowed
        if window.styleMask.contains(.fullScreen) {
          window.toolbar = nil
        } else {
          addToolbar(to: window)
        }

        // Not published now: SwiftUI may be in the middle of an update.
        Task { [weak self] in
          guard let self, let window = self.window else { return }
          self.publishFullScreen?(window.styleMask.contains(.fullScreen))
        }
        layoutObservation = window.observe(\.contentLayoutRect, options: .initial) { window, _ in
          MainActor.assumeIsolated { Self.dropTitleBarSafeArea(of: window) }
        }
      }

      /// The title bar's safe area, taken off the content. SwiftUI's scroll views reach into a safe area
      /// they touch whatever is laid out there: under the 52 pt top rows they covered the rows, and took
      /// their presses. It also counts towards the window's minimum though the content ignores it.
      private static func dropTitleBarSafeArea(of window: NSWindow) {
        guard let content = window.contentView else { return }
        let height = window.frame.height - window.contentLayoutRect.maxY
        guard content.additionalSafeAreaInsets.top != -height else { return }
        content.additionalSafeAreaInsets.top = -height
      }

      private func addToolbar(to window: NSWindow) {
        window.toolbar = NSToolbar(identifier: "b4app.chrome")
        window.toolbarStyle = .unified
      }

      @objc private func willEnterFullScreen() { window?.toolbar = nil }
      @objc private func didEnterFullScreen() { publishFullScreen?(true) }
      @objc private func willExitFullScreen() { if let window { addToolbar(to: window) } }
      @objc private func didExitFullScreen() {
        // AppKit leaves the returned toolbar hidden, which puts the traffic lights 16 pt down.
        window?.toolbar?.isVisible = true
        publishFullScreen?(false)
      }
    }
  }

  /// What a double click on a title bar does on this Mac (System Settings, Desktop & Dock).
  nonisolated enum TitleBarDoubleClick {
    case zoom, minimize, none

    /// Zoom, the system's own default, unless the setting says otherwise.
    static func read(_ defaults: UserDefaults = .standard) -> TitleBarDoubleClick {
      switch defaults.string(forKey: "AppleActionOnDoubleClick") {
      case "Minimize": .minimize
      case "None": .none
      default: .zoom
      }
    }
  }

  /// An empty stretch of a top row: a press that moves drags the window; a double click follows the
  /// system's setting.
  /// Goes behind the row's controls, which keep their own clicks.
  struct ChromeDragStrip: NSViewRepresentable {
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}

    final class Handle: NSView {
      // The window's own actions, replaced in tests.
      var doubleClick: () -> TitleBarDoubleClick = { TitleBarDoubleClick.read() }
      var drag: (NSWindow, NSEvent) -> Void = { $0.performDrag(with: $1) }
      var zoom: (NSWindow) -> Void = { $0.performZoom(nil) }
      var minimize: (NSWindow) -> Void = { $0.performMiniaturize(nil) }

      // The press is ours: AppKit moving the window itself would take the double click with it.
      override var mouseDownCanMoveWindow: Bool { false }
      // As a title bar does, it drags a window that is not in front with the first press.
      override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

      /// A press that has not moved yet. The window follows only once the pointer moves: a drag begun
      /// at the press outlives a quick click, and takes the second press of a double click with it.
      private var pressed = false

      override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        guard event.clickCount == 2 else {
          pressed = true
          return
        }
        pressed = false
        switch doubleClick() {
        case .zoom: zoom(window)
        case .minimize: minimize(window)
        case .none: break
        }
      }

      override func mouseDragged(with event: NSEvent) {
        guard let window, pressed else { return }
        pressed = false
        drag(window, event)
      }

      override func mouseUp(with event: NSEvent) { pressed = false }
    }
  }
#endif
