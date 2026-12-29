import SwiftUI
import WorkspaceProtocol

/// The sidebar on both platforms: the count tiles and the list under them, from one `SidebarLayout`. On
/// the Mac, new thread and view options are the buttons over the tiles (`SidebarActions`), and the profile
/// button is at the bottom. On the iPhone the profile menu leads the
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
  @Environment(\.sidebarMetrics) private var metrics
  #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.workspaceStatusText) private var statusText
    @Environment(\.horizontalSizeClass) private var sizeClass
    @BodyScale() private var textScale: CGFloat
    /// When the list, or what is around it, last changed, which holds the cards' answers.
    @State private var hold = AnswerHoldBox(interval: AnswerHold.interval)
    /// The change whose hold has run out: set only to draw the list again with its answers live.
    @State private var holdEnded: Date?
    @State private var chipWidth = ChipWidth()
    /// How long the phone's link has been down.
    @State private var linkWait = LinkWait()
    /// The wait that has been long enough to say so: set only to draw the list again with the notice.
    @State private var linkWaitEnded: Date?
    // The compact split view keeps its list mounted behind the detail.
    // Hold what the list last drew while covered, preserving scroll position. Read
    // the latest model as soon as Back starts revealing the list again, or a wider window shows both.
    // Set only by `updatePresence`.
    @State private var hiddenList: PhoneThreadList.Shown?
    /// Whether the list is in front, for its cards and rows.
    @State private var presence = ListPresence()
    /// The thread being renamed or deleted: here, since its row or card leaves when its state changes.
    @State private var alerts = ThreadAlerts()
  #else
    @Environment(SidebarPeek.self) private var peek: SidebarPeek?
    @Environment(\.sidebarShown) private var sidebarShown
    /// The Mac window's count of waiting threads was pressed: every card is wanted in view.
    @Environment(\.cardsRequest) private var cardsRequest
    @State private var scroll = ScrollPosition(edge: .top)
    /// The list's width in the scroll view, once it has been laid out.
    @State private var listWidth: CGFloat?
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
      // Read here and not reported after the layout: the `List` would measure its rows at the new width
      // with the cards wrapped for the old one, and keep those heights.
      GeometryReader { proxy in
        let room = ListRoom(width: proxy.size.width, scale: textScale)
        let list = (presence.covered ? hiddenList : nil) ?? currentList(in: room)
        shown { content(list, in: room) }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(LLA.Color.surface)
          // Not by `onAppear` and `onDisappear`: a list made under a thread, as when a notification's tap
          // launches the app, appears without being on screen, and Back does not tell it again.
          .background {
            WindowWatch { onScreen in
              updatePresence(drawn: list) { $0.update(onScreen: onScreen, now: model.now()) }
            }
          }
          // Not left to the watch above: a list hidden in a wide window is covered once the window narrows.
          .onChange(of: model.tabsEnabled, initial: true) { _, compact in
            updatePresence(drawn: list) { $0.update(compact: compact, now: model.now()) }
          }
          .onChange(of: scenePhase, initial: true) { _, phase in
            updatePresence(drawn: list) { $0.update(active: phase == .active, now: model.now()) }
          }
          // What a list made under a thread is held from: see `updatePresence`.
          .onChange(of: model.link == .connecting) { updatePresence(drawn: list) { _ in } }
          .modifier(DropsAlertsOfGoneThreads(alerts: alerts, model: model))
          .onChange(of: linkPhase, initial: true) { _, link in
            linkWait.update(down: link.down, active: link.active, now: model.now())
          }
          .task(id: linkWait.until) { await waitForLink() }
          .redraws(atEndOf: hold, ended: $holdEnded)
          // On "Connect your Mac" too, so the account can still be left from there.
          .toolbar {
            ToolbarItem(placement: .topBarLeading) { ProfileToolbarMenu(model: model) }
              .sharedBackgroundVisibility(.hidden)
          }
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
      AccountNoticeBanner(text: notice, box: metrics.notice) { Task { await model.dismissAccountNotice() } }
        .padding(.bottom, metrics.noticeGap)
    }
    if let notice = model.listNotice {
      HostNotice(message: notice, box: metrics.notice)
        .accessibilityIdentifier(notice.kind == .leftHub ? "host-disconnected" : "host-notice")
        .padding(.bottom, metrics.noticeGap)
    }
    #if os(iOS)
      if let notice = connectingNotice {
        HostNotice(message: notice, box: metrics.notice).accessibilityIdentifier("host-connecting")
      }
    #endif
  }

  #if os(macOS)
    // A scroll view and stacks rather than `List`, which the phone's swipes need and the Mac does not.
    /// The notices, new thread and view options, the three count tiles, then the list, which scrolls as one: the error line, the cards,
    /// then the rows in the chosen arrangement (`SidebarLayout`).
    private func content(_ layout: SidebarLayout) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        listNotice
        SidebarActions(model: model)
          .padding(.bottom, metrics.actionsGap)
        SidebarTiles(counts: layout.counts, filter: $filter)
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            SidebarErrorBanner(model: model)
            SidebarList(model: model, layout: layout, collapsed: collapsed, around: aroundTheList)
              // Here and not around the scroll view: a Mac set to always show scroll bars takes the bar's
              // width from the list.
              .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { listWidth = $0 }
          }
          .padding(.horizontal, SidebarRow.sidebarPadding)
          // The gap under the tiles is inside the scroll view, so the first card's upper shadow and glow
          // are drawn whole rather than cut at the scroll view's top edge.
          .padding(.top, SidebarMetrics.mac.tilesGap)
          .padding(.bottom, LLA.Space.l)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition($scroll)
        // The count that was pressed counted the cards, which a pressed tile or a scrolled list hides.
        .onChange(of: cardsRequest) {
          filter = nil
          scroll.scrollTo(edge: .top)
        }
        // A scroll takes the rows from under the pointer, and closes a row's popover.
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, _ in
          peek?.hover.dismiss()
        }
      }
    }

    /// The words of what the sidebar draws around the list and can change its place: the two notices and
    /// the error banner above it, and the footer's notices below. New thread and view options are not
    /// in it, whose height is one number, nor the tiles: their text is one line each, so their height never
    /// changes with their counts or the pressed one. A new view above
    /// the list belongs here too. With them, the list's width and whether it is hidden.
    private var aroundTheList: SidebarList.Around {
      SidebarList.Around(
        accountNotice: model.accountNotice, listNotice: model.listNotice, error: model.sidebarError(),
        footer: AccountNotices.shown(in: model), room: listWidth.map { ListRoom(width: $0, scale: 1) },
        hidden: !sidebarShown)
    }
  #else
    /// Changes `presence`, and with it what goes by the list being covered: the list that is held, from
    /// `drawn`, what it drew last, and the model, which reads no brief meanwhile. A list made under a
    /// thread is not held until the threads are in: Back would show it empty for a moment.
    private func updatePresence(
      drawn: PhoneThreadList.Shown, _ change: (inout ListPresence) -> Void
    ) {
      var changed = presence
      change(&changed)
      presence = changed
      hiddenList = changed.covered ? hiddenList ?? (model.link == .connecting ? nil : drawn) : nil
      model.listCovered = changed.covered
      hold.covered = changed.covered
    }

    /// What the list draws now. It is noted for the hold in the same pass, so a changed card, or one that
    /// something around the list has moved, is never drawn with live answers.
    private func currentList(in room: ListRoom) -> PhoneThreadList.Shown {
      // Read so that the hold running out draws the list again.
      _ = holdEnded
      let lines = chipWidth.note(room.width, held: hold.holds)
      let layout = currentLayout
      return PhoneThreadList.Shown(
        model: model, layout: layout,
        columns: metrics.chipColumns(rowWidth: lines, scale: room.scale)
      ) { motion in
        hold.note(.list(motion, around: around(room, titles: layout.cardTitles)))
        return hold.holds
      }
    }

    /// The words of what is drawn above the list and in the dock under it, the room it has, and its cards'
    /// `titles`.
    private func around(_ room: ListRoom, titles: [String: String]) -> SidebarList.Around {
      SidebarList.Around(
        accountNotice: model.accountNotice, listNotice: model.listNotice,
        error: model.sidebarError(detailVisible: sizeClass != .compact),
        footer: AccountNotices.shown(in: model), dock: model.newThreadEntryReason,
        connecting: connectingNotice?.text, banner: statusText, room: room,
        titles: titles)
    }

    /// The line that says the phone's link is still down, once it has been for `LinkWait.wait`.
    private var connectingNotice: HostNoticeMessage? {
      // Read so that the wait running out draws the notice: the model's time is not observed.
      _ = linkWaitEnded
      return model.connectingNotice(linkWait)
    }

    private struct LinkPhase: Equatable {
      let down: Bool
      let active: Bool
    }

    private var linkPhase: LinkPhase {
      LinkPhase(down: model.hubLinkNotice != nil, active: scenePhase != .background)
    }

    /// Draws the notice when the wait has been long enough.
    private func waitForLink() async {
      guard let until = linkWait.until else { return }
      while model.now() < until {
        let left = until.timeIntervalSince(model.now())
        guard (try? await model.sleeper(.seconds(left))()) != nil, !Task.isCancelled else { return }
      }
      linkWaitEnded = until
    }

    // The phone uses a List: rows need swipe actions, and the split view collapses to one column there.
    // The view options and search are in the navigation bar; the search button opens the Search sheet, so
    // no field sits above the list. New thread is the field at the bottom.
    private func content(_ list: PhoneThreadList.Shown, in room: ListRoom) -> some View {
      List {
        Section {
          PhoneThreadList(model: model, shown: list, hold: hold, filter: $filter, collapsed: collapsed)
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
      .easesPhoneList(
        list, in: room, linkReady: model.link == .ready,
        chosen: ListChoices(filter: filter, collapsed: collapsedRaw, hidden: model.dismissedCards),
        owing: hold.growths
      )
      .environment(\.listPresence, presence)
      .threadAlerts(alerts, model: model)
      .environment(alerts)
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
          Button("Search", systemImage: Glyph.search.symbol) { model.presentPalette(.find) }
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

#if os(iOS)
  /// Closes the list's alerts about a thread once it is gone. It watches the threads itself, so a list held
  /// under a thread is not drawn again for them.
  private struct DropsAlertsOfGoneThreads: ViewModifier {
    let alerts: ThreadAlerts
    let model: WorkspaceModel

    func body(content: Content) -> some View {
      content.onChange(of: model.threads.map(\.id)) { alerts.drop(missingFrom: model.threads) }
    }
  }
#endif

/// A sidebar row's face: a muted glyph, the title, and an optional muted trailing note. Raised when
/// selected.
struct SidebarRowLabel: View {
  let title: String
  let systemImage: Glyph
  var trailing: String?
  var selected = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    HStack(spacing: LLA.Space.s) {
      GlyphImage(systemImage, role: .inline)
        .foregroundStyle(LLA.Color.muted)
      Text(title)
        .foregroundStyle(LLA.Color.ink)
        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
      Spacer(minLength: LLA.Space.s)
      if let trailing {
        Text(trailing).font(LLAFont.caption).foregroundStyle(LLA.Color.muted).lineLimit(1)
      }
    }
    .font(selected ? LLAFont.rowStrong : LLAFont.row)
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
  let systemImage: Glyph
  let shortcut: String?
  var selected = false
  let action: () -> Void

  init(
    title: String, systemImage: Glyph, shortcut: String?, selected: Bool = false,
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

  static func title(_ arrangement: ViewSettings.Arrangement) -> String {
    switch arrangement {
    case .needsYouFirst: return "Needs you first"
    case .byEnvironment: return "By environment"
    }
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
/// "Show archived", and the connection filter. On the Mac it is the square beside
/// New thread (`SidebarActions`), with an "Edit Environment" submenu last that opens an environment's form
/// (D-212), the way to one under "Needs you first"; on the iPhone the navigation bar's button, which keeps
/// Edit Environment at its foot. The items check the stored values; choosing one writes it for every
/// device.
struct MoreMenu: View {
  @Bindable var model: WorkspaceModel
  #if os(macOS)
    @Environment(\.sidebarMetrics) private var metrics
    /// The pointer is over the square, and it is held or its menu open.
    @State private var hovering = false
    @State private var pressed = false
  #endif

  var body: some View {
    Menu {
      Picker("Arrange", selection: arrangement) {
        ForEach(ViewOptions.arrangements, id: \.self) { Text(ViewOptions.title($0)).tag($0) }
      }
      .pickerStyle(.inline)
      Divider()
      Toggle("Show archived", isOn: showArchived)
      connectionPicker
      environmentActions
    } label: {
      #if os(macOS)
        // AppKit's menu button keeps only a label's symbol, and no fill, so its face is drawn behind it.
        Color.clear
      #else
        // Filled while a connection filter narrows the list, as the iPhone's own apps show it.
        Label(
          "View options",
          systemImage: (activeFilter == nil ? Glyph.viewOptions : .viewOptionsFiltered).symbol
        )
        .accessibilityValue(activeFilter ?? "None")
      #endif
    }
    .menuIndicator(.hidden)
    #if os(macOS)
      // AppKit's own, as the top rows' buttons are: a plain one is the hosting view's to answer for, which
      // lets a press where the title bar would be move the window. Flexible, or it takes its press only
      // where a symbol would be.
      .menuStyle(.button)
      .buttonStyle(.borderless)
      .buttonSizing(.flexible)
      .frame(width: metrics.actionHeight, height: metrics.actionHeight)
      .background { face }
      .watchesPress($pressed)
      .onHover { hovering = $0 }
      .help(TopBarButton.viewOptions.help(entryReason: nil))
      .accessibilityLabel(TopBarButton.viewOptions.accessibilityLabel)
      .accessibilityValue(activeFilter ?? "None")
      .accessibilityIdentifier(TopBarButton.viewOptions.identifier)
    #else
      .accessibilityIdentifier("sidebar-more")
    #endif
  }

  #if os(macOS)
    /// The square, which answers the pointer and a press as a tile does: its symbol is filled and in ink
    /// while a connection is picked.
    private var face: some View {
      let face = TopBarButton.viewOptions.face(filtered: model.viewOptionsFiltered)
      return GlyphImage(face.glyph, role: .control)
        .foregroundStyle(face.isInk ? LLA.Color.ink : LLA.Color.muted)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { TileFill(hovering: hovering) }
        .opacity(pressed ? TileFill.pressedOpacity : 1)
        .accessibilityHidden(true)
    }
  #endif

  private var arrangement: Binding<ViewSettings.Arrangement> {
    Binding(
      get: { model.viewSettings.arrangement },
      set: { value in Task { await model.setArrangement(value) } })
  }

  private var showArchived: Binding<Bool> {
    Binding(
      get: { model.viewSettings.showArchived },
      set: { value in Task { await model.setShowArchived(value) } })
  }

  @ViewBuilder private var connectionPicker: some View {
    if model.enabledConnections.count > 1 {
      Divider()
      Picker("Connections", selection: $model.connectionFilter) {
        Text("All connections").tag(String?.none)
        ForEach(model.enabledConnections) { connection in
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
        Menu("Edit Environment", systemImage: Glyph.editEnvironment.symbol) {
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
