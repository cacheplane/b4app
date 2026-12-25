import SwiftUI

extension EnvironmentValues {
  /// Whether this Mac window is in full screen, where it has no traffic lights to leave room for.
  /// Always false on iOS.
  @Entry var windowIsFullScreen = false
}

#if os(macOS)
  import AppKit

  /// Applied once to the window's root. Sets the window up, holds it to `WindowColumns.minimumWindow`
  /// and publishes `\.windowIsFullScreen`.
  ///
  /// The content goes up to the window's top under a hidden title bar. An empty unified toolbar centres
  /// the traffic lights 26 pt down, the middle of our own 52 pt top row (`TopRow.height`), though the
  /// safe area it leaves at the top is taller, 66 pt on macOS 26. In full screen the toolbar would
  /// cover the row, so it leaves for as long as that lasts.
  struct WindowChromeHost: ViewModifier {
    @State private var isFullScreen = false
    @State private var titleBarHeight: CGFloat = 0

    func body(content: Content) -> some View {
      content
        .environment(\.windowIsFullScreen, isFullScreen)
        // The system adds the title bar's safe area to the window's minimum even though the content
        // ignores it, so it is taken off here.
        .frame(
          minWidth: WindowColumns.minimumWindow.width,
          minHeight: max(0, WindowColumns.minimumWindow.height - titleBarHeight)
        )
        .background(WindowChromeSetup(isFullScreen: $isFullScreen, titleBarHeight: $titleBarHeight))
        .ignoresSafeArea(.container, edges: .top)
    }
  }

  /// Sets up the window it is in, and follows that window in and out of full screen.
  private struct WindowChromeSetup: NSViewRepresentable {
    @Binding var isFullScreen: Bool
    @Binding var titleBarHeight: CGFloat

    func makeNSView(context: Context) -> Setup { Setup() }
    func updateNSView(_ view: Setup, context: Context) {
      view.publishFullScreen = { [$isFullScreen] in $isFullScreen.wrappedValue = $0 }
      view.publishTitleBarHeight = { [$titleBarHeight] height in
        if $titleBarHeight.wrappedValue != height { $titleBarHeight.wrappedValue = height }
      }
    }

    final class Setup: NSView {
      var publishFullScreen: ((Bool) -> Void)?
      var publishTitleBarHeight: ((CGFloat) -> Void)?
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
        if window.styleMask.contains(.fullScreen) {
          window.toolbar = nil
        } else {
          addToolbar(to: window)
        }

        // Neither is published now: SwiftUI may be in the middle of an update, here and whenever the
        // window lays itself out.
        Task { [weak self] in
          guard let self, let window = self.window else { return }
          self.publishFullScreen?(window.styleMask.contains(.fullScreen))
        }
        // Read from the window, not from SwiftUI's safe area, which moves with the minimum it sets.
        layoutObservation = window.observe(\.contentLayoutRect, options: .initial) { [weak self] _, _ in
          Task { @MainActor in
            guard let self, let window = self.window else { return }
            self.publishTitleBarHeight?(window.frame.height - window.contentLayoutRect.maxY)
          }
        }
      }

      private func addToolbar(to window: NSWindow) {
        window.toolbar = NSToolbar(identifier: "b4app.chrome")
        window.toolbarStyle = .unified
      }

      @objc private func willEnterFullScreen() { window?.toolbar = nil }
      @objc private func didEnterFullScreen() { publishFullScreen?(true) }
      @objc private func willExitFullScreen() { if let window { addToolbar(to: window) } }
      @objc private func didExitFullScreen() { publishFullScreen?(false) }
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
