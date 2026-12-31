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
        #if os(macOS)
          MacShell(model: model)
        #else
          WorkspaceShell(model: model)
        #endif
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

#if os(iOS)
  /// Sidebar plus detail on the iPhone and iPad (the Mac's is `MacShell`). The sidebar holds the actions
  /// and the thread list; the detail shows the selected thread.
  struct WorkspaceShell: View {
    @Bindable var model: WorkspaceModel
    @Environment(\.workspaceStatusBanner) private var statusBanner
    /// On a compact width (iPhone) the split view shows one column; choosing a thread in the sidebar
    /// moves to the detail. Ignored where both columns show.
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    /// Whether the iPad's sidebar is showing.
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    // Popping Background can reset the preferred column to sidebar while the
    // thread remains visible. Only leave its tabs when the list actually appears.
    @State private var sidebarVisible = true
    @State private var detailStack = DetailStack()

    /// Whether the detail column shows: on a compact width (iPhone) only while it is the column showing;
    /// always on a regular width. The selected thread's hold lasts only while it does.
    private var detailColumnShown: Bool {
      return horizontalSizeClass != .compact || compactColumn == .detail || !sidebarVisible
    }

    init(model: WorkspaceModel) {
      self.model = model
    }

    var body: some View {
      NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
        SidebarView(model: model)
          // Not by `onAppear` and `onDisappear`: a list made under a thread, as when a notification's tap
          // launches the app, appears without being on screen (`SidebarView` watches the same way).
          .background { WindowWatch { sidebarVisible = $0 } }
          .navigationSplitViewColumnWidth(min: 240, ideal: 290)
      } detail: {
        // The detail column's own stack, so the thread can push its Background page over itself: a
        // `navigationDestination` in a split view's last column with no stack of its own is ignored.
        NavigationStack {
          detailColumn
            .background { DetailStackMark(stack: detailStack) }
            .modifier(WorkspaceWindowBackground())
            // Empty detail has no scrolling large-title host; use the thread's inline mode there too.
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top, spacing: 0) { statusBanner?() }
        }
      }
      .environment(\.showDetail, showDetail)
      .modifier(DetailVisibility(model: model, detailColumnShown: detailColumnShown))
      // `initial` so a request made before this view mounted (a cold launch from a notification tap)
      // still moves the iPhone to the thread column.
      .onChange(of: model.detailRequest, initial: true) { _, count in
        if count > 0 { show(.detail) }
      }
      // The open thread was deleted (here or on another device), or the account ended: the iPhone goes
      // back to the list. A selection cleared for a new thread keeps the detail column, which shows it.
      .onChange(of: model.sidebarRequest) { show(.sidebar) }
      .onChange(of: detailColumnShown) { _, shown in
        guard !shown else { return }
        model.cancelThreadOpen()
        // The page is pushed in the detail column, so it leaves with it: kept, it would hold back the
        // thread's task notifications while the list is in front.
        model.closeBackgroundPage()
        // The iPhone's tabs: the thread left the screen, so a tab kept only while it showed may go.
        model.threadLeftScreen()
      }
      // Tabs are the iPhone's (a compact width); a regular width keeps none.
      .onChange(of: horizontalSizeClass, initial: true) { _, sizeClass in
        model.tabsEnabled = sizeClass == .compact
      }
      .onDisappear { model.isDetailOnScreen = false }
      // The phone's New environment and Edit environment.
      .sheet(item: $model.environmentSheet) { PhoneEnvironmentSheet(model: model, request: $0) }
      .sheet(isPresented: $model.showSearch) {
        PaletteView(model: model).environment(\.showDetail, showDetail)
      }
      .onChange(of: model.settingsRequest) { model.showSettingsSheet = true }
      .sheet(isPresented: $model.showSettingsSheet) { SettingsSheet(model: model) }
      .onChange(of: model.pendingLoginURL) { _, url in
        guard let url else { return }
        openURL(url)
        model.pendingLoginURL = nil
      }
    }

    /// Shows a column on the iPhone. After Back from the Background page the split view says it prefers the
    /// list while the thread is still in front. Asked for the list then, it moves nothing, and asked for the
    /// detail it pushes the column a second time: so the list is reached as by Back, and the detail is there
    /// already. The model says whether the width is compact: the window's may change during the wait, and this
    /// view is the one of the time it was asked.
    private func show(_ column: NavigationSplitViewColumn) {
      detailStack.settled {
        guard model.tabsEnabled, compactColumn == .sidebar, detailStack.isInFront else {
          compactColumn = column
          return
        }
        if column == .sidebar { detailStack.back() }
      }
    }

    /// The selected thread or the new-thread screen.
    private var detailColumn: some View { ThreadsView(model: model) }

    /// Moves the collapsed iPhone to the thread column. A sheet takes its environment from where
    /// `.sheet` is attached, outside the `.environment` above, so each sheet is given it explicitly.
    private var showDetail: ShowDetail { ShowDetail(column: $compactColumn, stack: detailStack) }

    @Environment(\.openURL) private var openURL
  }
#endif

/// Keep observation of the selection in this modifier. Moving between two
/// visible threads leaves the shell and its environment intact.
struct DetailVisibility: ViewModifier {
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

  /// Told where each button of the phone's cards is drawn, in the window, whether it can be pressed, and
  /// when the list's last hold of the answers began, which is before the button is drawn; `.null` once it is
  /// not drawn. A card is one accessibility element, so a layout test finds its buttons this way. Nil in the
  /// app.
  @Entry public var cardButtonFrames:
    (
      @MainActor (
        _ threadId: String, _ title: String, _ frame: CGRect, _ enabled: Bool, _ heldSince: Date?
      ) -> Void
    )?

  /// Moves a collapsed split view to its detail column (set by `WorkspaceShell`).
  @Entry var showDetail = ShowDetail()
}

/// What `showDetail` does, as a value and not a closure. SwiftUI makes a closure in the environment anew
/// each time the window tells its views something (its screen, the power state, a setting), and never finds
/// it equal to the last: every card and row that reads it was drawn again each time, under a thread too.
struct ShowDetail {
  /// The split view's preferred column; nil where both columns always show.
  var column: Binding<NavigationSplitViewColumn>?
  #if os(iOS)
    /// What `WorkspaceShell.show` waits in: a thread chosen while the list slides in is the last word.
    var stack: DetailStack?
  #endif

  @MainActor func callAsFunction() {
    #if os(iOS)
      stack?.forget()
    #endif
    column?.wrappedValue = .detail
  }
}
