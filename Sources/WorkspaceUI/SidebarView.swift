import SwiftUI
import WorkspaceProtocol

/// The sidebar on both platforms: the count tiles and the list under them, from one `SidebarLayout`. On
/// the Mac, view options, search, and new thread are icon buttons in the sidebar's top bar
/// (`TopBarButton`), and the profile button is at the bottom. On the iPhone the profile menu leads the
/// navigation bar, the view-options menu and a search button (for the Search sheet) trail it, no title is
/// drawn, and a "New thread" field sits at the bottom (D-053; the new-thread composer spec, "The iPhone").
/// No surfaces: Connections, B4 projects, and Diagnostics live in Settings, reached from the profile menu.
struct SidebarView: View {
  @Bindable var model: WorkspaceModel
  /// The phone's "Connect your Mac", which takes the list's place while the account has no Mac.
  @Environment(\.connectMacContent) private var connectMacContent
  @Environment(\.workspaceStatusBanner) private var statusBanner
  /// The pressed tile: per window, never stored, so a new window and a relaunch show everything.
  @State private var filter: SidebarFilter?
  /// The collapsed projects (`CollapsedEnvironments`): per window, on this device.
  @SceneStorage("collapsedEnvironments") private var collapsedRaw = ""
  #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    // The compact split view keeps its list mounted behind the detail.
    // Hold what the list last drew while hidden, preserving scroll position. Read
    // the latest model as soon as Back starts revealing the list again.
    @State private var hiddenList: PhoneThreadList.Shown?
    /// Whether the list is in front, for its cards and rows. Covered exactly while the list is held, and
    /// changed with it.
    @State private var presence = ListPresence()
  #else
    @Environment(\.sidebarVisibility) private var visibility
    @Environment(SidebarPeek.self) private var peek: SidebarPeek?
  #endif

  private var collapsed: Binding<Set<String>> {
    Binding(
      get: { CollapsedEnvironments.parse(collapsedRaw) },
      set: { collapsedRaw = CollapsedEnvironments.encode($0) })
  }

  /// What the threads and the settings give to draw now.
  private var currentLayout: SidebarLayout {
    model.sidebarLayout(filter: filter, collapsed: collapsed.wrappedValue)
  }

  var body: some View {
    #if os(iOS)
      let list = hiddenList ?? PhoneThreadList.Shown(model: model, layout: currentLayout)
      shown { content(list) }
        .background(LLA.Color.surface)
        .onDisappear {
          guard model.tabsEnabled else { return }
          hiddenList = list
          presence.update(covered: true, now: model.now())
        }
        .onAppear {
          hiddenList = nil
          presence.update(covered: false, now: model.now())
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
          presence.update(active: phase == .active, now: model.now())
        }
        // On "Connect your Mac" too, so the account can still be left from there.
        .toolbar {
          ToolbarItem(placement: .topBarLeading) { ProfileToolbarMenu(model: model) }
            .sharedBackgroundVisibility(.hidden)
        }
    #else
      shown { content(currentLayout) }
        .background(LLA.Color.surface)
        .overlay {
          // A click anywhere else in the sidebar closes the profile menu.
          if model.showProfileMenu {
            Color.clear.contentShape(Rectangle())
              .onTapGesture { model.showProfileMenu = false }
              .accessibilityHidden(true)
          }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { SidebarFooter(model: model) }
    #endif
  }

  /// The list, or the phone's "Connect your Mac" in its place while the account has no Mac.
  @ViewBuilder private func shown<Content: View>(@ViewBuilder _ list: () -> Content) -> some View {
    if model.showsConnectMac, let connectMacContent {
      connectMacContent()
        .safeAreaInset(edge: .top, spacing: 0) { statusBanner?() }
    } else {
      list()
    }
  }

  /// The Mac left the hub, or the primary Mac is offline: a persistent notice above the list, which
  /// stays browsable (M8c; this replaced M8b's empty state).
  @ViewBuilder private var listNotice: some View {
    if let notice = model.accountNotice {
      AccountNoticeBanner(text: notice) { Task { await model.dismissAccountNotice() } }
    }
    if let notice = model.listNotice {
      HostNotice(message: notice)
        .accessibilityIdentifier(notice.kind == .leftHub ? "host-disconnected" : "host-notice")
    }
  }

  #if os(macOS)
    // A scroll view and stacks rather than `List`: inside the split view's sidebar column a List drew
    // nothing on macOS 26 (seen in the app and reproduced by `SnapshotTests` in root mode).
    /// The notices, the three count tiles, then the list, which scrolls as one: the error line, the cards,
    /// then the rows in the chosen arrangement (`SidebarLayout`).
    private func content(_ layout: SidebarLayout) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        listNotice
        SidebarTiles(counts: layout.counts, filter: $filter)
          .padding(.top, LLA.Space.s)
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            SidebarErrorBanner(model: model)
            SidebarList(model: model, layout: layout, collapsed: collapsed, around: aroundTheList)
          }
          .padding(.horizontal, ThreadRow.sidebarPadding)
          // The gap under the tiles is inside the scroll view, so the first card's upper shadow and glow
          // are drawn whole rather than cut at the scroll view's top edge.
          .padding(.top, SidebarMetrics.mac.tilesGap)
          .padding(.bottom, LLA.Space.l)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A scroll takes the rows from under the pointer, and closes a row's popover.
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, _ in
          peek?.hover.dismiss()
        }
      }
      // The top bar: a flexible space after the traffic lights, then view options, search, and new
      // thread; the system's sidebar toggle follows.
      .toolbar {
        ToolbarSpacer(.flexible)
        TopBarItems(model: model, buttons: TopBarButton.sidebar(visibility))
      }
    }

    /// The words of what the sidebar draws around the list and can change its place: the two notices and
    /// the error banner above it, and the footer's notices below. The tiles are not in it: their text is
    /// one line each, so their height never changes with their counts or the pressed one. A new view above
    /// the list belongs here too.
    private var aroundTheList: SidebarList.Around {
      SidebarList.Around(
        accountNotice: model.accountNotice, listNotice: model.listNotice, error: model.sidebarError(),
        footer: AccountNotices.shown(in: model))
    }
  #else
    // The phone uses a List: rows need swipe actions, and the split view collapses to one column there.
    // The view options and search are in the navigation bar; the search button opens the Search sheet, so
    // no field sits above the list. New thread is the field at the bottom.
    private func content(_ list: PhoneThreadList.Shown) -> some View {
      List {
        Section {
          PhoneThreadList(model: model, shown: list, filter: $filter, collapsed: collapsed)
        } header: {
          VStack(spacing: 0) {
            statusBanner?()
            listNotice
          }
          .textCase(nil)
          .listRowInsets(EdgeInsets())
        }
        // Without the system's 22 pt over a section, so the counts start under the bar or the notices.
        .listSectionMargins(.top, 0)
      }
      .easesPhoneList(list, linkReady: model.link == .ready)
      .environment(\.listPresence, presence)
      .listStyle(.plain)
      // The screen's name, for VoiceOver and for Back, is never drawn: the bar's middle holds a clear
      // point that speaks it, where an inline title would be.
      .navigationTitle(Self.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          Color.clear.frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel(Self.title)
            .accessibilityAddTraits(.isHeader)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          MoreMenu(model: model)
          Button("Search", systemImage: "magnifyingglass") { model.presentPalette(.find) }
            .accessibilityIdentifier("list-search")
        }
      }
      .scrollContentBackground(.hidden)
      // Every row gives its own height, and the gaps between sections are rows shorter than a thread's.
      .environment(\.defaultMinListRowHeight, 1)
      // Plain-list section headers pin below the navigation bar.
      .environment(\.defaultMinListHeaderHeight, 0)
      .safeAreaInset(edge: .bottom, spacing: 0) { NewThreadDock(model: model) }
    }

    private static let title = "Threads"
  #endif
}

/// A sidebar row's face: an SF Symbol in ink, the title, and an optional muted trailing note. Raised
/// when selected.
struct SidebarRowLabel: View {
  let title: String
  let systemImage: String
  var trailing: String?
  var selected = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.dynamicTypeSize) private var typeSize
  /// The symbol's column grows with the text, so a large size never runs the symbol into the title.
  @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = 18

  var body: some View {
    HStack(spacing: LLA.Space.s) {
      Image(systemName: systemImage)
        .font(LLAFont.row)
        .foregroundStyle(LLA.Color.ink)
        .frame(width: symbolWidth)
      Text(title)
        .font(selected ? LLAFont.rowStrong : LLAFont.row)
        .foregroundStyle(LLA.Color.ink)
        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
      Spacer(minLength: LLA.Space.s)
      if let trailing {
        Text(trailing).font(LLAFont.caption).foregroundStyle(LLA.Color.muted).lineLimit(1)
      }
    }
    .opacity(isEnabled ? 1 : 0.45)
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .frame(minHeight: LLA.Metrics.row)
    .background(
      RoundedRectangle(cornerRadius: LLA.Radius.input, style: .continuous)
        .fill(selected ? LLA.Color.surfaceRaised : .clear)
    )
    .contentShape(Rectangle())
  }
}

/// A sidebar action: symbol, title, and the shortcut at the trailing edge.
struct SidebarActionRow: View {
  let title: String
  let systemImage: String
  let shortcut: String?
  var selected = false
  let action: () -> Void

  init(
    title: String, systemImage: String, shortcut: String?, selected: Bool = false,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.systemImage = systemImage
    self.shortcut = shortcut
    self.selected = selected
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      SidebarRowLabel(title: title, systemImage: systemImage, trailing: shortcut, selected: selected)
    }
    .buttonStyle(.llaRow)
  }
}

/// The view-options menu's words and rules, apart from the view so they can be tested (decision 11).
enum ViewOptions {
  static let arrangements = ViewSettings.Arrangement.allCases
  static let quietThreads = ViewSettings.QuietThreads.allCases
  /// The heading of the three ways of drawing the threads that do not need the owner.
  static let quietThreadsTitle = "Threads that don\u{2019}t need you"
  /// Whether the menu offers them: the phone's list reads the setting; the Mac's list does not.
  static var showsQuietThreads: Bool {
    #if os(macOS)
      false
    #else
      true
    #endif
  }

  static func title(_ arrangement: ViewSettings.Arrangement) -> String {
    switch arrangement {
    case .needsYouFirst: return "Needs you first"
    case .byEnvironment: return "By environment"
    }
  }

  static func title(_ quietThreads: ViewSettings.QuietThreads) -> String {
    switch quietThreads {
    case .shown: return "Shown"
    case .collapsed: return "Collapsed"
    case .hidden: return "Hidden"
    }
  }

  /// "By environment" draws every thread in its environment's group, so how quiet threads are drawn does
  /// not apply and its items are disabled.
  static func quietThreadsDisabled(_ settings: ViewSettings) -> Bool {
    settings.arrangement == .byEnvironment
  }

  /// The Mac's "Environments" submenu: every environment, with threads or not, by display name ignoring
  /// case, then id. Empty, and the submenu absent, without environments.
  static func environments(_ environments: [WorkEnvironment]) -> [WorkEnvironment] {
    environments.sorted { lhs, rhs in
      switch lhs.displayName.caseInsensitiveCompare(rhs.displayName) {
      case .orderedAscending: true
      case .orderedDescending: false
      case .orderedSame: lhs.id < rhs.id
      }
    }
  }
}

/// The list's view options, a menu behind a toolbar button on both platforms (decision 11): Arrange,
/// "Threads that don't need you" (the phone's only), "Show archived", and the connection filter. On
/// the Mac it is the top bar's view-options button (`TopBarButton.viewOptions`), with an "Edit
/// Environment" submenu last that opens an environment's form (D-212), the way to one under "Needs you
/// first"; on the iPhone the navigation bar's button, which keeps Edit Environment at its foot. The items
/// check the stored values; choosing one writes it for every device.
struct MoreMenu: View {
  @Bindable var model: WorkspaceModel

  var body: some View {
    Menu {
      Picker("Arrange", selection: arrangement) {
        ForEach(ViewOptions.arrangements, id: \.self) { Text(ViewOptions.title($0)).tag($0) }
      }
      .pickerStyle(.inline)
      if ViewOptions.showsQuietThreads {
        Picker(ViewOptions.quietThreadsTitle, selection: quietThreads) {
          ForEach(ViewOptions.quietThreads, id: \.self) { Text(ViewOptions.title($0)).tag($0) }
        }
        .pickerStyle(.inline)
        .disabled(ViewOptions.quietThreadsDisabled(model.viewSettings))
      }
      Divider()
      Toggle("Show archived", isOn: showArchived)
      connectionPicker
      environmentActions
    } label: {
      #if os(macOS)
        // Filled and in ink while a connection is picked; "View options" whatever the symbol.
        TopBarLabel(button: .viewOptions, filtered: model.viewOptionsFiltered)
          .accessibilityValue(activeFilter ?? "None")
      #else
        // Filled while a connection filter narrows the list, as the iPhone's own apps show it.
        Label(
          "View options",
          systemImage: activeFilter == nil
            ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
        )
        .accessibilityValue(activeFilter ?? "None")
      #endif
    }
    .menuIndicator(.hidden)
    #if os(macOS)
      // The menu's button sizes itself to the symbol; this gives it the other buttons' 28 pt target.
      .frame(width: TopBarButton.side, height: TopBarButton.side)
      .contentShape(Rectangle())
      .accessibilityLabel(TopBarButton.viewOptions.accessibilityLabel)
      .accessibilityIdentifier(TopBarButton.viewOptions.identifier)
    #else
      .accessibilityIdentifier("sidebar-more")
    #endif
  }

  private var arrangement: Binding<ViewSettings.Arrangement> {
    Binding(
      get: { model.viewSettings.arrangement },
      set: { value in Task { await model.setArrangement(value) } })
  }

  private var quietThreads: Binding<ViewSettings.QuietThreads> {
    Binding(
      get: { model.viewSettings.quietThreads },
      set: { value in Task { await model.setQuietThreads(value) } })
  }

  private var showArchived: Binding<Bool> {
    Binding(
      get: { model.viewSettings.showArchived },
      set: { value in Task { await model.setShowArchived(value) } })
  }

  @ViewBuilder private var connectionPicker: some View {
    if model.connections.count > 1 {
      Divider()
      Picker("Connections", selection: $model.connectionFilter) {
        Text("All connections").tag(String?.none)
        ForEach(model.connections) { connection in
          Text(connection.label).tag(String?.some(connection.id))
        }
      }
      .pickerStyle(.inline)
    }
  }

  #if os(macOS)
    /// Every environment, each opening its form in the main view (D-212): the way to one under "Needs you
    /// first", and to an environment without live threads.
    @ViewBuilder private var environmentActions: some View {
      let environments = ViewOptions.environments(model.environments)
      if !environments.isEmpty {
        Divider()
        Menu("Edit Environment") {
          ForEach(environments) { environment in
            Button("\(environment.displayName)\u{2026}") { model.openEnvironmentForm(id: environment.id) }
          }
        }
        .accessibilityIdentifier("view-options-environments")
      }
    }
  #else
    /// Edit Environment, which has no other home on the phone. A name alone saves through the change log;
    /// folders and Delete go to the environment's Mac. There is no New Environment: starting a thread in
    /// a folder makes one (D-212).
    @ViewBuilder private var environmentActions: some View {
      if !model.filterEnvironments.isEmpty {
        Divider()
        Menu("Edit Environment", systemImage: "pencil") {
          ForEach(model.filterEnvironments) { environment in
            Button("\(environment.displayName)\u{2026}") {
              model.environmentSheet = .edit(environmentId: environment.id)
            }
          }
        }
        .accessibilityIdentifier("edit-environment")
      }
    }
  #endif

  /// What the menu narrows the list to, if anything (the button's accessibility value).
  private var activeFilter: String? {
    guard let id = model.connectionFilter, let connection = model.connection(id: id) else { return nil }
    return connection.label
  }
}
