import Foundation

/// One Mac window's right panel: open or closed, which pane it shows, and how wide it is. Kept per
/// window by `WorkspaceShell` and stored on this device under `key` on every change, so a new window
/// and the next launch open as the last-changed window was left. Never synced.
struct InspectorState: Codable, Equatable {
  var isOpen = false
  var paneId = "tasks"
  var width: Double = 300

  static let key = "inspector"
  static let defaultWidth: CGFloat = 300
  static let widthRange: ClosedRange<CGFloat> = 260...420
  /// The detail's least width beside the open panel.
  static let detailFloor: CGFloat = 480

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
    guard !width.isNaN else { return defaultWidth }
    return min(max(width, widthRange.lowerBound), widthRange.upperBound)
  }

  /// 900 closed; open, the sidebar (240) + detailFloor (480) + the panel's width + its 1 pt rule, never
  /// under 900.
  static func minimumWindowWidth(isOpen: Bool, width: CGFloat) -> CGFloat {
    let closed = LLA.Metrics.minimumWindow.width
    guard isOpen else { return closed }
    return max(
      closed, LLA.Metrics.sidebarWidth + detailFloor + clamp(width) + LLA.Metrics.panelRule)
  }
}

#if os(macOS)
  import SwiftUI

  /// One window's `InspectorState`, held by `WorkspaceShell` as a `StateObject`, whose autoclosure runs
  /// once per shell: the stored state is decoded when the window first appears, not on every `init`.
  final class InspectorStore: ObservableObject {
    @Published var state: InspectorState

    init(preferences: any LocalPreferences) {
      state = InspectorState.load(from: preferences)
    }
  }

  /// The least width the window's content asks for: `WorkspaceShell` publishes it from its panel and
  /// `WorkspaceRootView` applies it, so a window too narrow for an opened panel widens.
  struct MinimumWindowWidthKey: PreferenceKey {
    static let defaultValue = LLA.Metrics.minimumWindow.width
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
      value = max(value, nextValue())
    }
  }
#endif
