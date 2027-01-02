#if os(macOS)
  import AppKit
  import SwiftUI

  /// Whether the window this view is in can be seen: AppKit's occlusion state, which turns off while
  /// the window is minimised, its app hidden, it is wholly covered by other windows, on another Space,
  /// or the display sleeps. Told by notification, never polled.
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
        let visible = window?.occlusionState.contains(.visible) ?? true
        // After the update that moved the view, never during it.
        DispatchQueue.main.async { [report] in report(visible) }
      }
    }
  }
#endif
