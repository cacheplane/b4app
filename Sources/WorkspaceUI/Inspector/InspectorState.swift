import Foundation

/// One Mac window's right panel: open or closed, which pane it shows, and how wide it is. Kept per
/// window by `WorkspaceShell` and stored on this device under `key` on every change, so a new window
/// and the next launch open as the last-changed window was left. Never synced.
struct InspectorState: Codable, Equatable {
  var isOpen = false
  var paneId = "tasks"
  var width: Double = 300

  static let key = "inspector"
  static let defaultWidth = WindowColumns.rightDefault
  static let widthRange = WindowColumns.rightRange

  init(isOpen: Bool = false, paneId: String = "tasks", width: Double = 300) {
    self.isOpen = isOpen
    self.paneId = paneId
    self.width = width
  }

  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    isOpen = try c.decodeIfPresent(Bool.self, forKey: .isOpen) ?? false
    paneId = try c.decodeIfPresent(String.self, forKey: .paneId) ?? "tasks"
    width = try c.decodeIfPresent(Double.self, forKey: .width) ?? Double(Self.defaultWidth)
  }

  /// The stored state, or the default when nothing is stored or it cannot be read. The width is
  /// clamped to `widthRange`, and a pane that is not registered falls back to "tasks".
  static func load(from preferences: any LocalPreferences) -> InspectorState {
    guard let data = preferences.data(forKey: key),
      var state = try? JSONDecoder().decode(InspectorState.self, from: data)
    else { return InspectorState() }
    state.width = Double(clamp(CGFloat(state.width)))
    if !InspectorPanes.all.contains(where: { $0.id == state.paneId }) { state.paneId = "tasks" }
    return state
  }

  func save(to preferences: any LocalPreferences) {
    preferences.set(try? JSONEncoder().encode(self), forKey: Self.key)
  }

  /// A width inside `widthRange`; not a number is the default width.
  static func clamp(_ width: CGFloat) -> CGFloat {
    WindowColumns.clamp(width, .right)
  }
}

#if os(macOS)
  import AppKit
  import SwiftUI

  /// One window's `InspectorState`, held by `WorkspaceShell` as a `StateObject`, whose autoclosure runs
  /// once per shell: the stored state is decoded when the window first appears, not on every `init`.
  final class InspectorStore: ObservableObject {
    @Published var state: InspectorState

    init(preferences: any LocalPreferences) {
      state = InspectorState.load(from: preferences)
    }
  }

  /// Which window takes the palette's "Show Background Tasks": the one in front, that is the key
  /// window or the window a key panel hangs from. The palette is a child panel that takes the keyboard
  /// and never becomes main, and the command runs while it is still up, so its window is not key then.
  /// Gated on SwiftUI's `appearsActive` instead, the request was dropped and the panel stayed shut
  /// (`docs/verification/2026-12-19-background-tasks-mac-window-checks.md`).
  enum BackgroundRequestWindow {
    static func takes(_ window: NSWindow?, keyWindow: NSWindow?) -> Bool {
      guard let window, let keyWindow else { return false }
      return keyWindow === window || keyWindow.parent === window
    }
  }

  /// The window a view is in, for checks AppKit answers and SwiftUI does not. Weak, so it never holds
  /// a closed window.
  @MainActor final class HostWindow {
    weak var window: NSWindow?
  }

  /// Keeps `HostWindow` pointed at the window this view is in.
  struct HostWindowReader: NSViewRepresentable {
    let host: HostWindow

    func makeNSView(context: Context) -> NSView { Reader(host: host) }
    func updateNSView(_ view: NSView, context: Context) { host.window = view.window }

    final class Reader: NSView {
      let host: HostWindow
      init(host: HostWindow) {
        self.host = host
        super.init(frame: .zero)
      }
      required init?(coder: NSCoder) { nil }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        host.window = window
      }
    }
  }
#endif
