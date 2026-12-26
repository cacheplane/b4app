#if os(macOS)
  import SwiftUI

  /// What the two buttons over the Mac sidebar's tiles say and when they are on: new thread (in ink) and
  /// view options (muted), drawn by `SidebarActions`. With the sidebar hidden neither shows. The phone has
  /// none of these: its navigation bar and docked "New thread" field stand in for them.
  public enum TopBarButton: Hashable, Sendable {
    case viewOptions, newThread

    var title: String {
      switch self {
      case .viewOptions: "View options"
      case .newThread: "New thread"
      }
    }

    var systemImage: String {
      switch self {
      case .viewOptions: "line.3.horizontal.decrease"
      case .newThread: "plus"
      }
    }

    /// UI tests find the buttons by these.
    var identifier: String {
      switch self {
      case .viewOptions: "view-options"
      case .newThread: "new-thread-toolbar"
      }
    }

    /// A top row's button's square target, in points.
    static let side = TopRow.button

    /// New thread is the one ink button; view options is muted.
    var isInk: Bool { self == .newThread }

    /// The symbol and its ink. While a filter is active (`WorkspaceModel.viewOptionsFiltered`), view
    /// options is the filled symbol in ink, so the narrowed list is never a surprise; new thread
    /// never changes.
    func face(filtered: Bool) -> (systemImage: String, isInk: Bool) {
      guard self == .viewOptions, filtered else { return (systemImage, isInk) }
      return ("line.3.horizontal.decrease.circle.fill", true)
    }

    /// What VoiceOver says: the title, whatever the symbol. The symbols carry descriptions of their own
    /// ("filter" for both of view options' faces), which AppKit spoke once a thread was open while the
    /// menu's own label was the symbol; `MoreMenu` now gives its menu none.
    var accessibilityLabel: String { title }

    /// The shortcut, from the command catalog, declared once by the app's File menu (so it works with the sidebar hidden and
    /// over the palette or the composer); the button only names it, in its label and its help.
    public var shortcut: KeyboardShortcut? {
      switch self {
      case .viewOptions: nil
      case .newThread: CommandCatalog.definition(.newThread).shortcut
      }
    }

    /// New thread is off while no environment's Mac can take a thread (the list's notice says why).
    /// View options stays on, since every thread is still browsable.
    func isEnabled(entryReason: String?) -> Bool { self != .newThread || entryReason == nil }

    /// The tooltip: the reason new thread is off, else the title and its shortcut.
    func help(entryReason: String?) -> String {
      if self == .newThread, let entryReason { return entryReason }
      guard let shortcut else { return title }
      return "\(title) (\u{2318}\(String(shortcut.key.character).uppercased()))"
    }
  }

  extension WorkspaceModel {
    /// Whether the view-options menu narrows the Mac's list: a connection is picked. The arrangement and
    /// "Show archived" are settings, not filters.
    var viewOptionsFiltered: Bool {
      connectionFilter.flatMap { connection(id: $0) } != nil
    }
  }
#endif
