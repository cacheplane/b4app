import SwiftUI

extension EnvironmentValues {
  /// Whether this Mac window is in full screen, where it has no traffic lights to leave room for.
  /// Always false on iOS.
  @Entry var windowIsFullScreen = false
}

#if os(macOS)
  import AppKit

  /// Applied once to the window's root. Sets the window up and publishes `\.windowIsFullScreen`.
  ///
  /// The content goes up to the window's top under a hidden title bar. An empty unified toolbar makes
  /// that bar 52 pt (`TopRow.height`), which centres the traffic lights in our own top row; in full
  /// screen the toolbar would cover the row, so it leaves for as long as that lasts.
  struct WindowChromeHost: ViewModifier {
    @State private var isFullScreen = false

    func body(content: Content) -> some View {
      content
        .environment(\.windowIsFullScreen, isFullScreen)
        .background(WindowChromeSetup(isFullScreen: $isFullScreen))
        .ignoresSafeArea(.container, edges: .top)
    }
  }

  /// Sets up the window it is in, and follows that window in and out of full screen.
  private struct WindowChromeSetup: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> Setup { Setup() }
    func updateNSView(_ view: Setup, context: Context) {
      view.publish = { [$isFullScreen] in $isFullScreen.wrappedValue = $0 }
    }

    final class Setup: NSView {
      var publish: ((Bool) -> Void)?

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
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
        guard window.styleMask.contains(.fullScreen) else { return addToolbar(to: window) }
        window.toolbar = nil
        // Not now: SwiftUI may be adding this view in the middle of an update.
        Task { [weak self] in
          guard let self, let window = self.window else { return }
          self.publish?(window.styleMask.contains(.fullScreen))
        }
      }

      private func addToolbar(to window: NSWindow) {
        window.toolbar = NSToolbar(identifier: "b4app.chrome")
        window.toolbarStyle = .unified
      }

      @objc private func willEnterFullScreen() { window?.toolbar = nil }
      @objc private func didEnterFullScreen() { publish?(true) }
      @objc private func willExitFullScreen() { if let window { addToolbar(to: window) } }
      @objc private func didExitFullScreen() { publish?(false) }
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

  /// An empty stretch of a top row: drags the window; a double click follows the system's setting.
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

      override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        guard event.clickCount == 2 else { return drag(window, event) }
        switch doubleClick() {
        case .zoom: zoom(window)
        case .minimize: minimize(window)
        case .none: break
        }
      }
    }
  }
#endif
