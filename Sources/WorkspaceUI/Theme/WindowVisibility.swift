#if os(macOS)
  import AppKit
  import SwiftUI

  extension NSWindow {
    /// Whether any of the window can be seen: AppKit's occlusion state, which turns off while the window
    /// is minimised, its app hidden, it is wholly covered by other windows, on another Space, or the
    /// display sleeps.
    fileprivate var canBeSeen: Bool { occlusionState.contains(.visible) }
  }

  /// Whether the window this view is in can be seen. Told by notification, never polled.
  struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> Observer { Observer(report: report) }
    func updateNSView(_ view: Observer, context: Context) { view.report = report }

    private var report: (Bool) -> Void {
      let binding = $visible
      return { if binding.wrappedValue != $0 { binding.wrappedValue = $0 } }
    }

    final class Observer: NSView {
      var report: (Bool) -> Void

      init(report: @escaping (Bool) -> Void) {
        self.report = report
        super.init(frame: .zero)
      }
      required init?(coder: NSCoder) { nil }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let window {
          NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(
          self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification,
          object: window)
        occlusionChanged()
      }

      @objc private func occlusionChanged() {
        let visible = window?.canBeSeen ?? true
        // After the update that moved the view, never during it.
        DispatchQueue.main.async { [report] in report(visible) }
      }
    }
  }

  /// Whether a window of the app can be seen, told at once and then at each change.
  ///
  /// Not `NSApp.occlusionState`, which is on for as long as the menu bar shows an item of the app's: a
  /// status item has a window of the app's own, and this app keeps one while signed in. Its window has no
  /// title bar. The workspace's windows, in full screen too, Settings and the system's panels have one, so
  /// only a titled window counts.
  public final class AppVisibility: NSObject {
    private let windows: () -> [NSWindow]
    private let report: (Bool) -> Void
    /// What was last reported.
    private var isSeen: Bool?

    /// `report` is not called again for what it was last told. Nothing else keeps this object.
    public convenience init(report: @escaping (Bool) -> Void) {
      self.init(windows: { NSApp.windows }, center: .default, report: report)
    }

    init(
      windows: @escaping () -> [NSWindow], center: NotificationCenter, report: @escaping (Bool) -> Void
    ) {
      self.windows = windows
      self.report = report
      super.init()
      // The first covers, uncovers, minimises, hides and moves to another Space. That it is posted for a
      // window that goes for good is not documented, so those are heard by their own names too.
      for name in [
        NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
        NSWindow.didMiniaturizeNotification, NSApplication.didHideNotification,
      ] {
        center.addObserver(self, selector: #selector(windowsChanged), name: name, object: nil)
      }
      center.addObserver(
        self, selector: #selector(appUpdated), name: NSApplication.didUpdateNotification, object: nil)
      windowsChanged()
    }

    /// Reads now, and once more when this turn of the loop is over: a window that says it will close is
    /// still there, and at launch the first may not be.
    @objc private func windowsChanged() {
      read()
      Task { [weak self] in self?.read() }
    }

    /// Posted after every event the app takes. With no window seen that is rare, and a window that came
    /// with no change of its occlusion state is found here. With one seen it looks at none.
    @objc private func appUpdated() {
      if isSeen != true { read() }
    }

    private func read() {
      let seen = windows().contains { $0.isVisible && $0.styleMask.contains(.titled) && $0.canBeSeen }
      guard seen != isSeen else { return }
      isSeen = seen
      report(seen)
    }
  }
#endif
