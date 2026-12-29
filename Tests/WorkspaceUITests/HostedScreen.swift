#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  /// A view in an offscreen window (`SnapshotWindow`), read through the accessibility tree SwiftUI builds
  /// for it: the elements by identifier, their labels, frames and roles. SwiftUI builds the tree only for
  /// an app an assistive client has asked about, so the app is marked as one first. The app's old setting
  /// is put back when the last open screen closes. The flag is application-wide, so other suites running
  /// in the same process see it while a HostedScreen is alive.
  @MainActor final class HostedScreen {
    private static let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    private static var open = 0
    private static var oldValue: Any?
    /// Not private: the window chrome suites read its frame and send it mouse events of their own.
    let window: SnapshotWindow<AnyView>
    private var closed = false

    // Sidebar bitmaps are synchronous on the same main actor as the card's frame reader.
    // Let existing windows finish, but defer new sidebar captures until the recording closes.
    private static weak var recording: HostedScreen?

    func beginRecording() { Self.recording = self }

    static func waitForRecording() async throws {
      let deadline = ContinuousClock.now + .seconds(60)
      while recording != nil {
        guard ContinuousClock.now < deadline else {
          throw WorkspaceError(.internalError, "timed out waiting for the card recording")
        }
        try await Task.sleep(for: .milliseconds(16))
      }
    }

    /// `titled` gives the window a title bar, as the app's has, and the view all of the window. `scale` is
    /// the pixels a point has in it: a Retina display's on every Mac, unless a test asks for another's.
    init<V: View>(_ view: V, size: CGSize, titled: Bool = false, scale: CGFloat = 2) {
      if Self.open == 0 { Self.oldValue = NSApplication.shared.accessibilityAttributeValue(Self.enhanced) }
      Self.open += 1
      NSApplication.shared.accessibilitySetValue(true, forAttribute: Self.enhanced)
      window = SnapshotWindow(
        rootView: titled ? AnyView(view) : AnyView(view.frame(width: size.width, height: size.height)),
        untitled: !titled, size: size, scale: scale)
      window.host.layoutSubtreeIfNeeded()
    }

    /// Layout passes, after a press, until `condition` holds. No clock decides the outcome: the timeout
    /// only ends a test that would otherwise hang.
    func layout(_ what: String, until condition: () -> Bool) throws {
      let deadline = ContinuousClock.now + .seconds(30)
      window.host.layoutSubtreeIfNeeded()
      while !condition() {
        guard ContinuousClock.now < deadline else {
          throw WorkspaceError(.internalError, "timed out waiting for \(what)")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        window.host.layoutSubtreeIfNeeded()
      }
    }

    func close() {
      window.close()
      guard !closed else { return }
      closed = true
      if Self.recording === self { Self.recording = nil }
      Self.open -= 1
      if Self.open == 0 {
        NSApplication.shared.accessibilitySetValue(Self.oldValue ?? false, forAttribute: Self.enhanced)
      }
    }

    /// A click as the window server sends it: a press and a release at `point`, in the hosted view's
    /// points from its top-left corner.
    func click(at point: CGPoint) {
      let inWindow = CGPoint(x: point.x, y: window.host.bounds.height - point.y)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let event = NSEvent.mouseEvent(
          with: type, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: type == .leftMouseDown ? 1 : 0)
        {
          window.window.sendEvent(event)
        }
      }
    }

    /// Writes `<path>-light.png` and `<path>-dark.png` of the view as it stands, a hover included.
    func capture(to path: String) async throws {
      for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        window.appearance = NSAppearance(named: appearance)
        try await window.capture(to: "\(path)-\(suffix).png")
      }
    }

    /// The colour drawn at `point`, in the hosted view's points from its top-left corner.
    func colour(at point: CGPoint) -> NSColor? {
      let bounds = window.host.bounds
      guard let rep = window.host.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
      window.host.cacheDisplay(in: bounds, to: rep)
      let scale = CGFloat(rep.pixelsWide) / bounds.width
      return rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))
    }

    /// Scrolls the window's first scroll view down by `points`.
    func scroll(by points: CGFloat) throws {
      func find(_ view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first
      }
      let scroll = try #require(find(window.host))
      var origin = scroll.contentView.bounds.origin
      origin.y += points
      scroll.contentView.scroll(to: origin)
      scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// What the keys go to in this window.
    var firstResponder: NSResponder? { window.window.firstResponder }

    private var entered: Set<ObjectIdentifier> = []

    /// The pointer moved to `point`, in the hosted view's points from its top-left corner: each tracking
    /// area's owner is sent the enter, leave and move it would be. An event names its area by its address.
    func move(to point: CGPoint) {
      let inWindow = CGPoint(x: point.x, y: window.host.bounds.height - point.y)
      let time = ProcessInfo.processInfo.systemUptime
      let number = window.window.windowNumber
      for area in window.host.trackingAreas {
        let owner = area.owner as? NSResponder
        let rect = area.options.contains(.inVisibleRect) ? window.host.visibleRect : area.rect
        let inside = rect.contains(window.host.convert(inWindow, from: nil))
        if inside != entered.contains(ObjectIdentifier(area)),
          let event = NSEvent.enterExitEvent(
            with: inside ? .mouseEntered : .mouseExited, location: inWindow, modifierFlags: [],
            timestamp: time, windowNumber: number, context: nil, eventNumber: 0,
            trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
            userData: nil)
        {
          if inside {
            entered.insert(ObjectIdentifier(area))
            owner?.mouseEntered(with: event)
          } else {
            entered.remove(ObjectIdentifier(area))
            owner?.mouseExited(with: event)
          }
        }
        if inside, area.options.contains(.mouseMoved),
          let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: inWindow, modifierFlags: [], timestamp: time, windowNumber: number,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        {
          owner?.mouseMoved(with: event)
        }
      }
    }

    /// One element of the tree. SwiftUI's nodes answer the accessibility methods without declaring the
    /// protocol in Swift, so they are called through `AnyObject`.
    struct Element {
      let object: AnyObject
      var role: NSAccessibility.Role? { object.accessibilityRole?() ?? nil }
      var identifier: String? { object.accessibilityIdentifier?() }
      /// What VoiceOver reads: SwiftUI gives static text its words as the value, a control as its label.
      var label: String? {
        if let label = object.accessibilityLabel?() ?? nil, !label.isEmpty { return label }
        if let title = object.accessibilityTitle?() ?? nil, !title.isEmpty { return title }
        return value
      }
      var value: String? {
        let read: (() -> Any?)? = object.accessibilityValue
        return read?() as? String
      }
      var frame: CGRect? { object.accessibilityFrame?() }
      var enabled: Bool { object.isAccessibilityEnabled?() ?? false }
      var children: [Element] {
        ((object.accessibilityChildren?() ?? nil) ?? []).map { Element(object: $0 as AnyObject) }
      }
      var customActions: [NSAccessibilityCustomAction] { (object.accessibilityCustomActions?() ?? nil) ?? [] }
    }

    /// Every element under the hosting view, depth first.
    var elements: [Element] {
      var found: [Element] = []
      func walk(_ element: Element) {
        found.append(element)
        element.children.forEach(walk)
      }
      walk(Element(object: window.host))
      return found
    }

    func element(_ id: String) -> Element? { elements.first { $0.identifier == id } }
    func has(_ id: String) -> Bool { element(id) != nil }
    func label(_ id: String) -> String? { element(id)?.label }
    func value(_ id: String) -> String? { element(id)?.value }
    func frame(_ id: String) -> CGRect? { element(id)?.frame }

    /// The roles of the elements that are buttons, menus or other controls.
    var controls: [NSAccessibility.Role] {
      let roles: Set<NSAccessibility.Role> = [
        .button, .menuButton, .popUpButton, .checkBox, .radioButton, .link, .menu, .menuItem, .slider,
      ]
      return elements.compactMap(\.role).filter(roles.contains)
    }

    /// Returns once `condition` holds after a layout pass. The timeout only ends a test that would
    /// otherwise hang.
    func until(
      _ what: String, timeout: Duration = .seconds(60), _ condition: () -> Bool
    ) async throws {
      let deadline = ContinuousClock.now + timeout
      while true {
        window.host.layoutSubtreeIfNeeded()
        if condition() { return }
        guard ContinuousClock.now < deadline else {
          throw WorkspaceError(.internalError, "timed out waiting for \(what)")
        }
        turnRunLoop()
        await Task.yield()
      }
    }

    /// Synchronous by design: `RunLoop.run` is unavailable from async code.
    private func turnRunLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
  }
#endif
