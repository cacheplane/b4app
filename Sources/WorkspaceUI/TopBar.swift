#if os(macOS)
  import SwiftUI

  /// The buttons of the Mac window's top rows beside the two sides' toggles (`MacShell`): view options
  /// (muted) and new thread (in ink) in the sidebar's row. With the sidebar hidden, new thread moves to
  /// the middle row. The phone has none of these: its navigation bar and docked "New thread" field stand
  /// in for them.
  public enum TopBarButton: Hashable, Sendable {
    case viewOptions, newThread

    /// The sidebar's top row, in order, before its toggle.
    static let sidebar: [TopBarButton] = [.viewOptions, .newThread]

    var title: String {
      switch self {
      case .viewOptions: "View options"
      case .newThread: "New thread"
      }
    }

    var systemImage: String {
      switch self {
      case .viewOptions: "line.3.horizontal.decrease"
      case .newThread: "square.and.pencil"
      }
    }

    /// UI tests find the buttons by these.
    var identifier: String {
      switch self {
      case .viewOptions: "view-options"
      case .newThread: "new-thread-toolbar"
      }
    }

    /// Each button's square target, in points.
    static let side: CGFloat = 28

    /// New thread is the row's one ink button; view options is muted.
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
    /// label sat only on a wrapper outside the menu's own label; `TopBarLabel` sets this on the symbol.
    var accessibilityLabel: String { title }

    /// The shortcut, from the command catalog, declared once by the app's File menu (so it works with the sidebar hidden and
    /// over the palette or the composer); the buttons only name it in their help.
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

  /// One top-bar button. View options is the list's view menu (`MoreMenu`); new thread
  /// opens the composer.
  struct TopBarButtonView: View {
    @Bindable var model: WorkspaceModel
    let button: TopBarButton

    var body: some View {
      let face = button.face(filtered: model.viewOptionsFiltered)
      Group {
        switch button {
        case .viewOptions:
          MoreMenu(model: model)
        case .newThread:
          Button {
            Task { await model.openNewThread() }
          } label: {
            TopBarLabel(button: button)
          }
        }
      }
      .buttonStyle(.borderless)
      .menuStyle(.button)
      .tint(face.isInk ? LLA.Color.ink : LLA.Color.muted)
      .disabled(!button.isEnabled(entryReason: model.newThreadEntryReason))
      .help(button.help(entryReason: model.newThreadEntryReason))
      .accessibilityLabel(button.accessibilityLabel)
      .accessibilityIdentifier(button.identifier)
    }
  }

  /// A top-bar button's face: its symbol alone, in ink or muted (`TopBarButton.face`).
  struct TopBarLabel: View {
    let button: TopBarButton
    var filtered = false

    var body: some View {
      let face = button.face(filtered: filtered)
      Image(systemName: face.systemImage)
        .foregroundStyle(face.isInk ? LLA.Color.ink : LLA.Color.muted)
        .frame(width: TopBarButton.side, height: TopBarButton.side)
        .contentShape(Rectangle())
        // On the symbol itself, so no host of the button (the menu's) falls back on the
        // symbol's own description.
        .accessibilityLabel(button.accessibilityLabel)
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
