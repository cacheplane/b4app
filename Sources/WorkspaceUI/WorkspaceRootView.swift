import SwiftUI
import WorkspaceProtocol

/// The app's root on both platforms: the sign-in screen, onboarding, or the workspace, by the account
/// state (`WorkspaceModel.rootScreen`). Nothing of the workspace (Settings, New Thread, the palette) is
/// reachable until someone is signed in. Styling comes from `Theme/` (LLA visual system).
public struct WorkspaceRootView: View {
  @Bindable var model: WorkspaceModel

  public init(model: WorkspaceModel) {
    LLAFonts.register()
    #if os(iOS)
      LLANavigationBar.apply()
    #endif
    self.model = model
  }

  #if os(macOS)
    /// This window's popover beside its thread list.
    @State private var peek = SidebarPeek()
  #endif

  public var body: some View {
    RootScreenView(model: model)
      .task { model.connect() }
      #if os(macOS)
        .environment(peek)
        .modifier(ImportPresenter(model: model))
        // The window's content minimum, the same whichever columns show.
        .frame(minWidth: WindowColumns.minimumWindow.width, minHeight: WindowColumns.minimumWindow.height)
        .modifier(WindowChromeHost())
      #endif
  }
}

/// The screen for the account state. A container, not a `Group`, so what is attached to it runs once
/// rather than once per screen.
struct RootScreenView: View {
  @Bindable var model: WorkspaceModel

  var body: some View {
    ZStack {
      switch model.rootScreen {
      case .loading:
        // Not known yet: a blank themed window, so a restart never flashes the sign-in screen.
        Color.clear
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(LLA.Color.bg)
          .modifier(WorkspaceWindowBackground())
          .accessibilityHidden(true)
          .modifier(TopEdgeDragsWindow())
      case .signIn:
        SignInView(model: model)
          .modifier(TopEdgeDragsWindow())
      case .onboarding:
        OnboardingView(model: model)
          .modifier(TopEdgeDragsWindow())
      case .workspace:
        WorkspaceShell(model: model)
      }
    }
    .tint(LLA.Color.accent)
  }
}

/// The Mac's window has no title bar to take hold of, so a screen with no top row of its own is dragged
/// by its top edge. Nothing on iOS.
private struct TopEdgeDragsWindow: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.overlay(alignment: .top) { ChromeDragStrip().frame(height: TopRow.height) }
    #else
      content
    #endif
  }
}

/// Sidebar plus detail on both platforms. The sidebar holds the actions and the thread list; the
/// detail shows the selected thread.
struct WorkspaceShell: View {
  @Bindable var model: WorkspaceModel
  @Environment(\.workspaceStatusBanner) private var statusBanner
  /// On a compact width (iPhone) the split view shows one column; choosing a thread in the sidebar
  /// moves to the detail. Ignored where both columns show.
  @State private var compactColumn = NavigationSplitViewColumn.sidebar
  /// Whether the Mac's sidebar is showing: while it is hidden, search and new thread move from its top
  /// bar to the main view's toolbar.
  @State private var columnVisibility = NavigationSplitViewVisibility.automatic
  #if os(macOS)
    /// Where the title bar's command centre is, for the palette that opens over it.
    @State private var commandCenter = CommandCenterAnchor()
    /// This window's right panel. Seeded from this device's preferences once, when the window's shell
    /// first appears (`StateObject` builds it once, not on every `init`), and stored on every change, so
    /// a new window opens as the last-changed one was left.
    @StateObject private var inspectorStore: InspectorStore
    @Environment(SidebarPeek.self) private var peek: SidebarPeek?
    /// The panel's width while its handle is dragged; nil otherwise. Not stored until the drag ends.
    @State private var inspectorDragWidth: Double?
    /// This window, so the palette's "Show Background Tasks" opens the panel in the window it was run over.
    @State private var hostWindow = HostWindow()
  #endif
  #if os(macOS)
    @Environment(\.appearsActive) private var appearsActive
  #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    // Popping Background can reset the preferred column to sidebar while the
    // thread remains visible. Only leave its tabs when the list actually appears.
    @State private var sidebarVisible = true
  #endif

  /// Whether the selected thread is in front of the owner, for read marks: the scene is active and,
  /// on the Mac, its window is the active one; on a compact width (iPhone), the detail column is the
  /// one showing, since going back to the list keeps the thread loaded behind it.
  /// Whether the detail column shows: on a compact width (iPhone) only while it is the column showing;
  /// always on the Mac and a regular width. The selected thread's hold lasts only while it does.
  private var detailColumnShown: Bool {
    #if os(macOS)
      return true
    #else
      return horizontalSizeClass != .compact || compactColumn == .detail || !sidebarVisible
    #endif
  }

  init(model: WorkspaceModel) {
    self.model = model
    #if os(macOS)
      let preferences = model.preferences
      _inspectorStore = StateObject(wrappedValue: InspectorStore(preferences: preferences))
    #endif
  }

  #if os(macOS)
    private var inspector: InspectorState {
      get { inspectorStore.state }
      nonmutating set { inspectorStore.state = newValue }
    }
  #endif

  var body: some View {
    NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
      SidebarView(model: model)
        #if os(macOS)
          .environment(\.sidebarVisibility, columnVisibility)
          // Fixed, so the thread rows' geometry (fill, title, mark) is exact.
          .navigationSplitViewColumnWidth(LLA.Metrics.sidebarWidth)
        #else
          .navigationSplitViewColumnWidth(min: 240, ideal: 290)
          .onAppear { sidebarVisible = true }
          .onDisappear { sidebarVisible = false }
        #endif
    } detail: {
      #if os(iOS)
        // The detail column's own stack, so the thread can push its Background page over itself: a
        // `navigationDestination` in a split view's last column with no stack of its own is ignored.
        NavigationStack {
          detailColumn
            .modifier(WorkspaceWindowBackground())
            // Empty detail has no scrolling large-title host; use the thread's inline mode there too.
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top, spacing: 0) { statusBanner?() }
        }
      #else
        detailColumn
          .modifier(WorkspaceWindowBackground())
          // Beside the sidebar toggle, where the sidebar's own buttons were.
          .toolbar {
            TopBarItems(
              model: model, buttons: TopBarButton.mainView(columnVisibility), placement: .navigation)
            // The detail's own toolbar, so it is there with no thread selected, with the sidebar hidden,
            // and on the new-thread screen.
            ToolbarItem(placement: .primaryAction) {
              InspectorButton(model: model, state: $inspectorStore.state)
            }
          }
          // The title bar's middle is the command centre's; the thread's title is the heading under
          // it (and still the window's name in Mission Control and the Window menu).
          .toolbar(removing: .title)
          .safeAreaInset(edge: .top, spacing: 0) { statusBanner?() }
      #endif
    }
    #if os(macOS)
      // Over both columns: a row's popover stands beside the sidebar, above the detail.
      .overlay {
        if let peek { SidebarPopoverLayer(model: model, peek: peek) }
      }
      .onChange(of: columnVisibility) { peek?.hover.dismiss() }
    #endif
    .environment(\.showDetail, showDetail)
    #if os(macOS)
      .preference(
        key: MinimumWindowWidthKey.self,
        value: InspectorState.minimumWindowWidth(
          isOpen: inspector.isOpen, width: CGFloat(inspector.width))
      )
      .onChange(of: inspector) { _, state in state.save(to: model.preferences) }
      // The palette's "Show Background Tasks": the window in front opens its panel on "tasks". The model
      // has already selected and opened the request's thread, so the panel shows that thread's tasks. The
      // palette still has the keyboard as the command runs, so this window is the key panel's parent.
      .background(HostWindowReader(host: hostWindow))
      .onChange(of: model.backgroundRequest) { _, request in
        guard request != nil,
          BackgroundRequestWindow.takes(hostWindow.window, keyWindow: NSApp.keyWindow)
        else { return }
        inspector.paneId = "tasks"
        inspector.isOpen = true
      }
    #endif
    .modifier(DetailVisibility(model: model, detailColumnShown: detailColumnShown))
    // `initial` so a request made before this view mounted (a cold launch from a notification tap)
    // still moves the iPhone to the thread column.
    .onChange(of: model.detailRequest, initial: true) { _, count in
      if count > 0 { compactColumn = .detail }
    }
    // The open thread was deleted (here or on another device), or the account ended: the iPhone goes
    // back to the list. A selection cleared for a new thread keeps the detail column, which shows it.
    .onChange(of: model.sidebarRequest) { compactColumn = .sidebar }
    .onChange(of: detailColumnShown) { _, shown in
      guard !shown else { return }
      model.cancelThreadOpen()
      // The page is pushed in the detail column, so it leaves with it: kept, it would hold back the
      // thread's task notifications while the list is in front.
      model.closeBackgroundPage()
      // The iPhone's tabs: the thread left the screen, so a tab kept only while it showed may go.
      model.threadLeftScreen()
    }
    #if os(iOS)
      // Tabs are the iPhone's (a compact width); a regular width keeps none.
      .onChange(of: horizontalSizeClass, initial: true) { _, sizeClass in
        model.tabsEnabled = sizeClass == .compact
      }
    #endif
    .onDisappear { model.isDetailOnScreen = false }
    // The phone's New environment and Edit environment; the Mac's sheets hang off its sidebar.
    .sheet(item: $model.environmentSheet) { PhoneEnvironmentSheet(model: model, request: $0) }
    #if os(macOS)
      // "Add your iPhone", once after a new account's onboarding (sign-in plan, Task 12).
      .sheet(isPresented: $model.showAddPhone) { AddPhoneView(model: model) }
      // The palette, in a panel of its own over the window: a small window does not cut it, and it
      // can be dragged, and opens where it was last left.
      .background(
        FloatingPanel(
          isPresented: model.showSearch,
          size: CGSize(width: MacPalette.width, height: MacPalette.fullHeight),
          placement: .top(MacPalette.topOffset), cornerRadius: MacPalette.radius, continuousCorners: false,
          draggable: true,
          // Where it was last left on this Mac, from where it would open otherwise.
          offset: PalettePlace.offset(in: model.preferences),
          remember: { PalettePlace.remember($0, in: model.preferences) },
          // Over the title bar's button, the palette's field where the button was.
          over: { [commandCenter] in commandCenter.frameOnScreen }, overInset: MacPalette.fieldHeight / 2,
          dismiss: { model.dismissPalette() }
        ) {
          PaletteView(model: model, floating: true)
        }
      )
      // The palette at rest: a button over the middle of the title bar.
      .background(
        CommandCenterPresenter(model: model, anchor: commandCenter, isActive: model.rootScreen == .workspace)
      )
      .environment(\.floatsPalettes, true)
    #else
      .sheet(isPresented: $model.showSearch) {
        PaletteView(model: model).environment(\.showDetail, showDetail)
      }
    #endif
    #if os(macOS)
      .onChange(of: model.settingsRequest) { openSettings() }
      // A join or leave from the CLI, or a name the hub answered late, shows when the window is back.
      .onChange(of: appearsActive) { _, active in if active { Task { await model.refreshAccount() } } }
    #else
      .onChange(of: model.settingsRequest) { model.showSettingsSheet = true }
      .sheet(isPresented: $model.showSettingsSheet) { SettingsSheet(model: model) }
    #endif
    .onChange(of: model.pendingLoginURL) { _, url in
      guard let url else { return }
      openURL(url)
      model.pendingLoginURL = nil
    }
  }

  /// The selected thread or the new-thread screen; on the Mac with the right panel beside it while it
  /// is open, the detail keeping `InspectorState.detailFloor` of width.
  @ViewBuilder private var detailColumn: some View {
    #if os(macOS)
      HStack(spacing: 0) {
        ThreadsView(model: model)
          .frame(minWidth: InspectorState.detailFloor, maxWidth: .infinity)
        if inspector.isOpen {
          InspectorResizeHandle(width: $inspectorStore.state.width, liveWidth: $inspectorDragWidth)
          InspectorPanel(
            model: model, state: $inspectorStore.state,
            isOnScreen: inspector.isOpen && appearsActive
          )
          .frame(width: InspectorState.clamp(CGFloat(inspectorDragWidth ?? inspector.width)))
        }
      }
    #else
      ThreadsView(model: model)
    #endif
  }

  /// Moves the collapsed iPhone to the thread column. A sheet takes its environment from where
  /// `.sheet` is attached, outside the `.environment` above, so each sheet is given it explicitly.
  private var showDetail: @MainActor @Sendable () -> Void { { compactColumn = .detail } }

  @Environment(\.openURL) private var openURL
  #if os(macOS)
    @Environment(\.openSettings) private var openSettings
  #endif
}

/// Keep observation of the selection in this modifier. Moving between two
/// visible threads leaves the navigation split view and its environment intact.
private struct DetailVisibility: ViewModifier {
  let model: WorkspaceModel
  let detailColumnShown: Bool
  @Environment(\.scenePhase) private var scenePhase
  #if os(macOS)
    @Environment(\.appearsActive) private var appearsActive
  #endif

  private var detailOnScreen: Bool {
    guard scenePhase == .active, model.selectedThreadId != nil else {
      return false
    }
    #if os(macOS)
      return appearsActive
    #else
      // The Background page covers the transcript, so a reply under it is not read.
      return model.backgroundPage == nil && detailColumnShown
    #endif
  }

  func body(content: Content) -> some View {
    content
      // The column first, so a thread opened from the list holds its state before it is marked read.
      .onChange(of: detailColumnShown, initial: true) { _, shown in model.isDetailColumnShown = shown }
      .onChange(of: detailOnScreen, initial: true) { _, onScreen in
        model.isDetailColumnShown = detailColumnShown
        model.isDetailOnScreen = onScreen
      }
  }
}

/// The window's own background in the theme colour on macOS; iOS has no window container.
struct WorkspaceWindowBackground: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.containerBackground(LLA.Color.bg, for: .window)
    #else
      content.background(LLA.Color.bg)
    #endif
  }
}

extension EnvironmentValues {
  /// The app's sync or account notice, placed inside each navigation column so the phone's Back and
  /// toolbar buttons keep their own space. The shared UI receives only a view, never mirror state.
  @Entry public var workspaceStatusBanner: (@MainActor () -> AnyView)? = nil

  /// The words `workspaceStatusBanner` draws now, nil while it draws nothing. The banner stands above the
  /// phone's list, so the list holds its cards' answers when they change (`AnswerHold`).
  @Entry public var workspaceStatusText: String?

  /// Told where each button of the phone's cards is drawn, in the window, and whether it can be pressed;
  /// `.null` once it is not drawn. A card is one accessibility element, so a layout test finds its buttons
  /// this way. Nil in the app.
  @Entry public var cardButtonFrames:
    (@MainActor (_ threadId: String, _ title: String, _ frame: CGRect, _ enabled: Bool) -> Void)?

  /// Moves a collapsed split view to its detail column (set by `WorkspaceRootView`).
  @Entry var showDetail: @MainActor @Sendable () -> Void = {}
}

#if os(macOS)
  // Task 5 removes: the split view's window minimum, as it was before `WindowColumns`.
  extension InspectorState {
    fileprivate static let detailFloor: CGFloat = 480

    /// 900 closed; open, the sidebar (240) and the split view's gap after it (8) + detailFloor (480) +
    /// the panel's width + its 1 pt rule, never under 900.
    fileprivate static func minimumWindowWidth(isOpen: Bool, width: CGFloat) -> CGFloat {
      guard isOpen else { return 900 }
      let sidebar = LLA.Metrics.sidebarWidth + 8
      return max(900, sidebar + detailFloor + clamp(width) + LLA.Metrics.panelRule)
    }
  }

  // Task 5 removes.
  /// The least width `WorkspaceShell` asked for with its panel. Nothing reads it now.
  private struct MinimumWindowWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 900
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
      value = max(value, nextValue())
    }
  }
#endif
