#if os(macOS)
  import AppKit
  import SwiftUI

  extension View {
    /// Says where each left press lands in this view, from its top left corner, whatever takes it: a text view and an
    /// AppKit menu take their own presses, which no gesture here would see. It takes none. A press in another window
    /// (a menu, a panel) never comes.
    func watchesPagePresses(_ press: @escaping (CGPoint) -> Void) -> some View {
      background { PagePress(press: press) }
    }
  }

  private struct PagePress: NSViewRepresentable {
    let press: (CGPoint) -> Void

    func makeNSView(context: Context) -> Watch { Watch() }
    func updateNSView(_ view: Watch, context: Context) { view.press = press }
    static func dismantleNSView(_ view: Watch, coordinator: ()) { view.stop() }

    final class Watch: NSView {
      var press: (CGPoint) -> Void = { _ in }
      private var stopPresses: (() -> Void)?

      override var isFlipped: Bool { true }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        let receive: (NSEvent) -> Void = { [weak self] event in
          guard let self, event.window === window else { return }
          let point = convert(event.locationInWindow, from: nil)
          if bounds.contains(point) { press(point) }
        }
        if let source = window as? any WindowPressState {
          stopPresses = source.monitorPress(receive)
        } else {
          let token = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            receive(event)
            return event
          }
          if let token { stopPresses = { NSEvent.removeMonitor(token) } }
        }
      }

      func stop() {
        stopPresses?()
        stopPresses = nil
      }
    }
  }
#endif
