#if os(macOS)
  import AppKit
  import SwiftUI

  /// A window following its own pointer can supply the button state for that window.
  /// Ordinary windows use the hardware state, even when a drag leaves the control.
  @MainActor protocol WindowPressState: AnyObject {
    var leftButtonDown: Bool? { get }
    func monitorPress(_ receive: @escaping (NSEvent) -> Void) -> () -> Void
  }

  extension View {
    /// Says in `pressed` whether the AppKit control drawn here is held, or its menu open. SwiftUI's
    /// borderless button and menu are AppKit's own, which take a press where the title bar would be, but
    /// give a label nothing to draw one by.
    func watchesPress(_ pressed: Binding<Bool>) -> some View {
      background { PressWatch { pressed.wrappedValue = $0 } }
    }
  }

  /// Stands behind a control. The control's menu says itself when it opens and closes, however it was
  /// opened; AppKit does not highlight the control for every way. Nothing announces a press: AppKit follows
  /// it in an event loop of its own, so the highlight is read every frame from the mouse's going down until
  /// it is over, and never otherwise.
  private struct PressWatch: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> Watch { Watch() }
    func updateNSView(_ view: Watch, context: Context) { view.changed = changed }
    static func dismantleNSView(_ view: Watch, coordinator: ()) { view.stop() }

    final class Watch: NSView {
      var changed: (Bool) -> Void = { _ in }
      private var pressed = false
      private var stopPresses: (() -> Void)?
      private var menus: [NSObjectProtocol] = []
      private var timer: Timer?
      private var highlighted = false
      /// The control's own menu, while it is open.
      private var openMenu: NSMenu?

      /// The control in front takes every press.
      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        let receive: (NSEvent) -> Void = { [weak self] event in
          if let self, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) {
            follow()
          }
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
        menus = [
          (NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false),
        ].map { name, opens in
          NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
            guard let menu = (note.object as? NSMenu).map(ObjectIdentifier.init) else { return }
            MainActor.assumeIsolated { self?.tracking(menu, opens: opens) }
          }
        }
      }

      private func tracking(_ id: ObjectIdentifier, opens: Bool) {
        if opens {
          guard let own = (control as? NSPopUpButton)?.menu, ObjectIdentifier(own) == id else { return }
          openMenu = own
        } else if openMenu.map(ObjectIdentifier.init) == id {
          openMenu = nil
        }
        say()
      }

      func stop() {
        stopPresses?()
        menus.forEach(NotificationCenter.default.removeObserver)
        (stopPresses, menus, openMenu) = (nil, [], nil)
        end()
      }

      private func follow() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
          MainActor.assumeIsolated { self?.read() }
        }
        self.timer = timer
        // The common modes include the one a held button is followed in.
        RunLoop.main.add(timer, forMode: .common)
      }

      private func read() {
        highlighted = control?.isHighlighted ?? false
        say()
        // Dragged off, a held button is not highlighted, and is again when the pointer comes back.
        guard !highlighted else { return }
        let down =
          (window as? any WindowPressState)?.leftButtonDown ?? (NSEvent.pressedMouseButtons & 1 != 0)
        if !down { end() }
      }

      private func end() {
        timer?.invalidate()
        timer = nil
        highlighted = false
        say()
      }

      private func say() {
        let now = highlighted || openMenu != nil
        guard now != pressed else { return }
        pressed = now
        changed(now)
      }

      private var control: NSControl? {
        guard let content = window?.contentView else { return nil }
        let middle = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
        return (content.superview ?? content).hitTest(middle) as? NSControl
      }
    }
  }
#endif
