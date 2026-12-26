import Foundation
import Observation

/// One Mac window's left sidebar: shown or not, and how wide. Stored on this device under `key` like
/// `InspectorState`, so a new window and the next launch open as the last-changed window was left.
/// Never synced.
struct SidebarState: Codable, Equatable {
  var isOpen = true
  var width: Double = 240

  static let key = "sidebar"

  init(isOpen: Bool = true, width: Double = 240) {
    self.isOpen = isOpen
    self.width = width
  }

  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    isOpen = try c.decodeIfPresent(Bool.self, forKey: .isOpen) ?? true
    width = try c.decodeIfPresent(Double.self, forKey: .width) ?? Double(WindowColumns.leftDefault)
  }

  /// The stored state, or the default when nothing is stored or it cannot be read. The width is
  /// clamped to `WindowColumns.leftRange`.
  static func load(from preferences: any LocalPreferences) -> SidebarState {
    guard let data = preferences.data(forKey: key),
      var state = try? JSONDecoder().decode(SidebarState.self, from: data)
    else { return SidebarState() }
    state.width = Double(WindowColumns.clamp(CGFloat(state.width), .left))
    return state
  }

  func save(to preferences: any LocalPreferences) {
    preferences.set(try? JSONEncoder().encode(self), forKey: Self.key)
  }
}

#if os(macOS)
  /// One Mac window's two sides: what the owner wants of each, stored on every change, and which one
  /// shows in a window too narrow for both. `WindowColumns` decides what is shown.
  @MainActor @Observable final class ChromeState {
    var sidebar: SidebarState {
      didSet { if sidebar != oldValue { sidebar.save(to: preferences) } }
    }
    var inspector: InspectorState {
      didSet { if inspector != oldValue { inspector.save(to: preferences) } }
    }
    /// Never stored.
    private(set) var narrowPick: WindowColumns.Side = .left

    private let preferences: any LocalPreferences

    init(preferences: any LocalPreferences) {
      self.preferences = preferences
      sidebar = SidebarState.load(from: preferences)
      inspector = InspectorState.load(from: preferences)
    }

    func input(width: CGFloat) -> WindowColumns.Input {
      WindowColumns.Input(
        width: width, wantsLeft: sidebar.isOpen, wantsRight: inspector.isOpen,
        leftWidth: CGFloat(sidebar.width), rightWidth: CGFloat(inspector.width),
        narrowPick: narrowPick)
    }

    /// Closes `side` if it is shown, else opens it: a side that is wanted but gave way opens.
    func toggle(_ side: WindowColumns.Side, windowWidth: CGFloat) {
      if isShown(side, windowWidth: windowWidth) {
        setOpen(false, side)
      } else {
        open(side, windowWidth: windowWidth)
      }
    }

    /// Opens `side` if it is not shown (the palette's "Show Background Tasks"). In a window too narrow
    /// for both, it takes the other's place.
    func open(_ side: WindowColumns.Side, windowWidth: CGFloat) {
      guard !isShown(side, windowWidth: windowWidth) else { return }
      setOpen(true, side)
      if !WindowColumns.fitsBoth(windowWidth) { narrowPick = side }
    }

    /// Called with each resolved layout: both shown puts the pick back to `.left`.
    func resolved(_ columns: WindowColumns) {
      if columns.left != nil, columns.right != nil, narrowPick != .left { narrowPick = .left }
    }

    func setWidth(_ width: CGFloat, of side: WindowColumns.Side) {
      let width = Double(WindowColumns.clamp(width, side))
      switch side {
      case .left: sidebar.width = width
      case .right: inspector.width = width
      }
    }

    func resetWidth(of side: WindowColumns.Side) {
      setWidth(side == .left ? WindowColumns.leftDefault : WindowColumns.rightDefault, of: side)
    }

    private func isShown(_ side: WindowColumns.Side, windowWidth: CGFloat) -> Bool {
      let columns = WindowColumns.resolve(input(width: windowWidth))
      return (side == .left ? columns.left : columns.right) != nil
    }

    private func setOpen(_ isOpen: Bool, _ side: WindowColumns.Side) {
      switch side {
      case .left: sidebar.isOpen = isOpen
      case .right: inspector.isOpen = isOpen
      }
    }
  }
#endif
