#if os(macOS)
  import AppKit
  import SwiftUI
  import WorkspaceProtocol

  /// What the View menu says and does for one window's sides. The shell publishes it as the window's
  /// focused value, so the menu acts on the window in front and is off with none. Equal while the same sides
  /// of the same window show: a resize or a divider's drag gives the menu nothing new, and another window
  /// coming to the front does. The toggles read the window's width when called.
  nonisolated public struct ChromeActions: Equatable {
    public let sidebarShown: Bool, backgroundShown: Bool
    public let toggleSidebar: @MainActor () -> Void, toggleBackground: @MainActor () -> Void

    /// Which window's these are.
    let window: ObjectIdentifier

    public static func == (a: ChromeActions, b: ChromeActions) -> Bool {
      a.window == b.window && a.sidebarShown == b.sidebarShown
        && a.backgroundShown == b.backgroundShown
    }
  }

  extension FocusedValues {
    @Entry public var chromeActions: ChromeActions?
  }

  /// Where the keyboard goes when the side that holds it closes.
  @MainActor enum SideKeyboard {
    /// The shown side whose column the window's first responder lies inside, if any.
    static func holder(
      _ columns: WindowColumns, windowWidth: CGFloat, in window: NSWindow?
    ) -> WindowColumns.Side? {
      guard var view = window?.firstResponder as? NSView else { return nil }
      // A field being edited holds the keyboard through the window's shared editor.
      if let editor = view as? NSText, editor.isFieldEditor, let field = editor.delegate as? NSView {
        view = field
      }
      let frame = view.convert(view.bounds, to: nil)
      if let left = columns.left, frame.minX >= -0.5, frame.maxX <= left + 0.5 { return .left }
      if let right = columns.right, frame.minX >= windowWidth - right - 0.5,
        frame.maxX <= windowWidth + 0.5
      {
        return .right
      }
      return nil
    }

    /// Gives the keyboard to the composer, or to the search when none can take it.
    static func release(in window: NSWindow?, search: CommandCenterAnchor) {
      guard let window else { return }
      if let composer = composer(in: window.contentView), window.makeFirstResponder(composer) { return }
      if let button = control(in: window.contentView, over: search.view), window.makeFirstResponder(button) {
        return
      }
      window.makeFirstResponder(nil)
    }

    /// The composer's editor under `view`, if one is drawn and can be typed in.
    static func composer(in view: NSView?) -> ComposerNSTextView? {
      guard let view, !view.isHidden else { return nil }
      if let editor = view as? ComposerNSTextView { return editor.isEditable ? editor : nil }
      return view.subviews.lazy.compactMap { composer(in: $0) }.first
    }

    /// The AppKit control under `view` that is centred where `anchor` is: the search's button, which
    /// SwiftUI draws and gives no way to reach. An `NSButton` takes the keyboard when asked, with keyboard
    /// navigation off too.
    private static func control(in view: NSView?, over anchor: NSView?) -> NSControl? {
      guard let view, !view.isHidden, let anchor, anchor.window != nil else { return nil }
      if let control = view as? NSControl {
        let frame = control.convert(control.bounds, to: nil)
        let target = anchor.convert(anchor.bounds, to: nil)
        if abs(frame.midX - target.midX) <= 1, abs(frame.midY - target.midY) <= 1 { return control }
      }
      return view.subviews.lazy.compactMap { Self.control(in: $0, over: anchor) }.first
    }
  }

  /// The columns the shell last drew, to see a side go while its views still stand where they were. Not
  /// observed: it is written as the body is read.
  @MainActor private final class DrawnSides {
    private var columns: WindowColumns?
    private(set) var width: CGFloat = 0
    private var lostKeyboard = false

    /// Called with each layout before it is applied.
    func willDraw(_ new: WindowColumns, width newWidth: CGFloat, in window: NSWindow?) {
      if let columns,
        let held = SideKeyboard.holder(columns, windowWidth: width, in: window),
        (held == .left ? new.left : new.right) == nil
      {
        lostKeyboard = true
      }
      columns = new
      width = newWidth
    }

    /// Whether a side took the keyboard with it since this was last asked.
    func takeLostKeyboard() -> Bool {
      defer { lostKeyboard = false }
      return lostKeyboard
    }
  }

  /// The Mac's workspace window: the thread list, the thread and the Background panel as three columns, each
  /// from the window's top edge to its bottom with a top row of its own (`TopRow`). `WindowColumns` decides
  /// which sides show and how wide each column is; this only draws it.
  struct MacShell: View {
    @Bindable var model: WorkspaceModel
    /// This window's sides. Read from this device's preferences when the shell first appears, and stored
    /// on every change, so a new window opens as the last-changed one was left.
    @State private var chrome: ChromeState
    /// Where the search is, for the palette that opens over it.
    @State private var commandCenter = CommandCenterAnchor()
    /// This window, so the palette's "Show Background Tasks" opens the panel in the window it was run over.
    @State private var hostWindow = HostWindow()
    @State private var drawn = DrawnSides()
    /// How many times a press on the count of waiting threads has opened the sidebar (`\.cardsRequest`).
    @State private var cardsRequest = 0
    /// The thread the palette was asked to delete over this window, while it asks.
    @State private var deleting: ConversationThread?
    /// A side's width while its divider is dragged; nil between drags.
    @State private var liveLeft: CGFloat?
    @State private var liveRight: CGFloat?
    @Environment(SidebarPeek.self) private var peek: SidebarPeek?
    @Environment(\.workspaceStatusBanner) private var statusBanner
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(\.openSettings) private var openSettings

    /// Told what the View menu is given, each time that changes; for tests, which cannot read a focused
    /// value from a window that is not in front.
    private let offered: (@MainActor (ChromeActions) -> Void)?

    init(model: WorkspaceModel, offered: (@MainActor (ChromeActions) -> Void)? = nil) {
      self.model = model
      self.offered = offered
      _chrome = State(initialValue: ChromeState(preferences: model.preferences))
    }

    var body: some View {
      GeometryReader { proxy in
        let size = proxy.size
        let actions = chromeActions(windowWidth: size.width)
        let resolved = WindowColumns.resolve(drawnInput(width: size.width))
        let _ = drawn.willDraw(resolved, width: size.width, in: hostWindow.window)
        columns(resolved, in: size)
          .focusedSceneValue(\.chromeActions, actions)
          .onChange(of: actions, initial: true) { offered?(actions) }
          // The palette's "Show Background Tasks": the window in front opens its panel on "tasks". The model
          // has already selected and opened the request's thread, so the panel shows that thread's tasks. The
          // palette still has the keyboard as the command runs, so this window is the key panel's parent.
          .onChange(of: model.backgroundRequest) { _, request in
            guard request != nil,
              BackgroundRequestWindow.takes(hostWindow.window, keyWindow: NSApp.keyWindow)
            else { return }
            chrome.inspector.paneId = "tasks"
            chrome.open(.right, windowWidth: size.width)
          }
          // The palette's "Delete…": the same window, which asks as the thread's row does.
          .onChange(of: model.deleteRequest) { _, thread in
            guard let thread, BackgroundRequestWindow.takes(hostWindow.window, keyWindow: NSApp.keyWindow)
            else { return }
            model.deleteRequest = nil
            deleting = thread
          }
          .deleteThreadAlert(model: model, thread: $deleting)
      }
      .modifier(WorkspaceWindowBackground())
      // Over the columns: a row's popover stands beside the sidebar, above the thread.
      .overlay {
        if let peek { SidebarPopoverLayer(model: model, peek: peek) }
      }
      .background(HostWindowReader(host: hostWindow))
      .modifier(DetailVisibility(model: model, detailColumnShown: true))
      .onDisappear { model.isDetailOnScreen = false }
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
          // Over the search, the palette's field where the search was.
          over: { [commandCenter] in commandCenter.frameOnScreen }, overInset: MacPalette.fieldHeight / 2,
          dismiss: { model.dismissPalette() }
        ) {
          PaletteView(model: model, floating: true)
        }
      )
      .environment(\.floatsPalettes, true)
      .onChange(of: model.settingsRequest) { openSettings() }
      // A join or leave from the CLI, or a name the hub answered late, shows when the window is back.
      .onChange(of: appearsActive) { _, active in if active { Task { await model.refreshAccount() } } }
      // A refusal by the hub (a storage ceiling, a suspension) starts and ends while the window is in
      // front, and no event says so: the footer's notice follows the coordinator's status.
      .task(id: model.link) {
        while model.link == .ready, !Task.isCancelled {
          try? await Task.sleep(for: WorkspaceModel.hubStatusInterval)
          if !Task.isCancelled { await model.refreshAccount() }
        }
      }
      .onChange(of: model.pendingLoginURL) { _, url in
        guard let url else { return }
        openURL(url)
        model.pendingLoginURL = nil
      }
    }

    // MARK: Sides

    private func chromeActions(windowWidth: CGFloat) -> ChromeActions {
      let shown = WindowColumns.resolve(chrome.input(width: windowWidth))
      return ChromeActions(
        sidebarShown: shown.left != nil, backgroundShown: shown.right != nil,
        toggleSidebar: { [chrome, drawn] in chrome.toggle(.left, windowWidth: drawn.width) },
        toggleBackground: { [chrome, drawn] in chrome.toggle(.right, windowWidth: drawn.width) },
        window: ObjectIdentifier(chrome))
    }

    // MARK: Columns

    /// What the columns are drawn from: a dragged side's live width in place of its chosen one.
    private func drawnInput(width: CGFloat) -> WindowColumns.Input {
      var input = chrome.input(width: width)
      if let liveLeft { input.leftWidth = liveLeft }
      if let liveRight { input.rightWidth = liveRight }
      return input
    }

    /// The columns side by side. A side that does not show stands just outside the window: the list always,
    /// so it keeps its pressed tile, collapsed projects and scroll position, and the panel while it is
    /// wanted.
    private func columns(_ columns: WindowColumns, in size: CGSize) -> some View {
      let leftShown = columns.left != nil
      let rightShown = columns.right != nil
      let left = columns.left ?? WindowColumns.clamp(CGFloat(chrome.sidebar.width), .left)
      let right = columns.right ?? WindowColumns.clamp(CGFloat(chrome.inspector.width), .right)
      return ZStack(alignment: .topLeading) {
        sidebar(windowWidth: size.width)
          .environment(\.sidebarShown, leftShown)
          .environment(\.cardsRequest, cardsRequest)
          .modifier(SideColumn(rule: .trailing, identifier: "sidebar-column", shown: leftShown))
          .frame(width: left, height: size.height)
          .offset(x: leftShown ? 0 : -left)

        middle(columns, windowWidth: size.width)
          .frame(width: columns.middle, height: size.height)
          .background(LLA.Color.bg)
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier("thread-column")
          .offset(x: columns.left ?? 0)

        if chrome.inspector.isOpen {
          background(shown: rightShown, windowWidth: size.width)
            .modifier(SideColumn(rule: .leading, identifier: "inspector-panel", shown: rightShown))
            .frame(width: right, height: size.height)
            .offset(x: rightShown ? size.width - right : size.width)
            .transition(.offset(x: right))
        }

        // Centred on each shown side's rule, over both its neighbours.
        let inset = (LLA.Metrics.panelHandle - LLA.Metrics.panelRule) / 2
        if let width = columns.left {
          divider(.left, width: width, live: $liveLeft, windowWidth: size.width)
            .offset(x: width - LLA.Metrics.panelRule - inset)
        }
        if let width = columns.right {
          divider(.right, width: width, live: $liveRight, windowWidth: size.width)
            .offset(x: size.width - width - inset)
        }
      }
      .frame(width: size.width, height: size.height, alignment: .topLeading)
      .animation(motion, value: [leftShown, rightShown])
      .onChange(of: columns, initial: true) { old, new in
        chrome.resolved(new)
        // By any way a side goes (its toggle, the other's in a narrow window, the window narrowing), it
        // hands the keyboard on.
        if drawn.takeLostKeyboard() { SideKeyboard.release(in: hostWindow.window, search: commandCenter) }
        guard old != new else { return }
        peek?.hover.dismiss()
        // The menu stands over the list: left open, it would be there when the list comes back.
        if old.left != nil, new.left == nil { model.showProfileMenu = false }
      }
      // Any resize, though the columns stay as they are: a popover is placed by the window's height too, and
      // its answers would move under the pointer.
      .onChange(of: size) { peek?.hover.dismiss() }
    }

    /// A side's slide, and the middle's with it: only when a side opens, closes, gives way or comes back.
    /// None while the window is resized by hand, which moves the columns itself.
    private var motion: Animation? {
      let resizing = hostWindow.window?.inLiveResize ?? false
      return reduceMotion || resizing ? nil : .easeInOut(duration: 0.22)
    }

    /// A shown side's divider. Its range is measured from the chosen widths, which a drag does not
    /// move, so the other side is never narrower than it was when the drag began.
    @ViewBuilder
    private func divider(
      _ side: WindowColumns.Side, width: CGFloat, live: Binding<CGFloat?>, windowWidth: CGFloat
    ) -> some View {
      if let range = WindowColumns.dragRange(side, in: chrome.input(width: windowWidth)) {
        ColumnDivider(
          side: side, width: width, range: range, liveWidth: live,
          commit: { chrome.setWidth($0, of: side) }, reset: { chrome.resetWidth(of: side) }
        )
        // There or gone at once, while the side slides.
        .transition(.identity)
      }
    }

    private func sidebar(windowWidth: CGFloat) -> some View {
      VStack(spacing: 0) {
        SidebarTopRow { chrome.toggle(.left, windowWidth: windowWidth) }
        SidebarView(model: model)
      }
    }

    private func middle(_ columns: WindowColumns, windowWidth: CGFloat) -> some View {
      VStack(spacing: 0) {
        ThreadTopRow(
          model: model, width: columns.middle, leftShown: columns.left != nil,
          rightShown: columns.right != nil, anchor: commandCenter, showCards: { cardsRequest += 1 }
        ) { chrome.toggle($0, windowWidth: windowWidth) }
        ThreadsView(model: model)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
              statusBanner?()
              if model.signInConfiguration.selfServePreviews {
                HostedProjectEntry(model: model).id(model.accountStatus?.account?.id)
              }
              if columns.left == nil, model.openThreadLeavesErrorOut {
                SidebarErrorBanner(model: model)
                  .padding(.horizontal, LLA.Metrics.margin)
                  .frame(maxWidth: LLA.Metrics.column)
              }
            }
          }
      }
    }

    private func background(shown: Bool, windowWidth: CGFloat) -> some View {
      VStack(spacing: 0) {
        InspectorTopRow(model: model, paneId: chrome.inspector.paneId) {
          chrome.toggle(.right, windowWidth: windowWidth)
        }
        .background { ChromeDragStrip() }
        InspectorPanel(model: model, state: $chrome.inspector, isOnScreen: shown && appearsActive)
      }
    }
  }

  /// A side's face: its background, its rule on its inner edge, and out of reach while it does not show.
  private struct SideColumn: ViewModifier {
    let rule: HorizontalEdge
    let identifier: String
    let shown: Bool

    func body(content: Content) -> some View {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LLA.Color.surface)
        .overlay(alignment: rule == .leading ? .leading : .trailing) {
          Rectangle().fill(LLA.Color.rule).frame(width: LLA.Metrics.panelRule).allowsHitTesting(false)
        }
        .disabled(!shown)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
        .accessibilityHidden(!shown)
    }
  }

  // MARK: Top rows

  /// Over the thread list: room for the traffic lights, and the list's own toggle at the end.
  private struct SidebarTopRow: View {
    let hide: () -> Void

    var body: some View {
      SidebarToggle(isShown: true, action: hide)
        .padding(.trailing, TopRow.toggleInset)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .frame(height: TopRow.height)
        .background { ChromeDragStrip() }
    }
  }

  /// Over the thread: the search, centred on the column, and the toggle of each side that does not show. The
  /// hidden list's toggle says how many other threads wait there.
  private struct ThreadTopRow: View {
    let model: WorkspaceModel
    let width: CGFloat
    let leftShown: Bool
    let rightShown: Bool
    let anchor: CommandCenterAnchor
    /// Called as the count of waiting threads is pressed, before the list opens.
    let showCards: () -> Void
    let toggle: (WindowColumns.Side) -> Void
    @Environment(\.windowIsFullScreen) private var isFullScreen
    /// The left toggle's width, which its count widens.
    @State private var sidebarToggle = TopBarButton.side
    /// The right toggle's width, which its count widens.
    @State private var inspectorToggle = TopBarButton.side

    private var searchWidth: CGFloat {
      TopRow.searchWidth(
        middle: width,
        leading: TopRow.leading(leftShown: leftShown, fullScreen: isFullScreen, toggle: sidebarToggle),
        trailing: TopRow.trailing(rightShown: rightShown, toggle: inspectorToggle))
    }

    var body: some View {
      ZStack {
        if !leftShown {
          let waiting = model.waitingThreads
          SidebarToggle(isShown: false, waiting: waiting) {
            if waiting != nil { showCards() }
            toggle(.left)
          }
          .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { sidebarToggle = $0 }
          .padding(
            .leading, isFullScreen ? SidebarToggle.inset(waiting: waiting != nil) : TopRow.lights
          )
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        CommandCenterButton(model: model)
          .background { CommandCenterAnchorReader(anchor: anchor) }
          .frame(width: searchWidth)
        if !rightShown {
          let button = InspectorButton(model: model, isOpen: false) { toggle(.right) }
          button
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { inspectorToggle = $0 }
            .padding(.trailing, button.inset)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
      }
      .frame(width: width, height: TopRow.height)
      .background { ChromeDragStrip() }
    }
  }

  /// The thread list's toggle, in its own top row while it shows and at the start of the middle's while it
  /// does not. While it does not and other threads wait, it is the most pressing one's mark and how many.
  struct SidebarToggle: View {
    let isShown: Bool
    var waiting: WaitingThreads? = nil
    let action: () -> Void

    static let glyph = Glyph.leftPanel
    /// The padding inside the button at each end of a count.
    private static let countPadding = LLA.Space.xs

    static func help(isShown: Bool) -> String { isShown ? "Hide Sidebar" : "Show Sidebar" }

    /// From its row's end to the button with no traffic lights beside it, which puts the glyph's ink or the
    /// mark's box on the margin.
    static func inset(waiting: Bool) -> CGFloat {
      waiting ? TopRow.edge - countPadding : TopRow.toggleInset
    }

    var body: some View {
      Button(action: action) {
        ZStack {
          if let waiting {
            HStack(spacing: LLA.Metrics.badgeGap) {
              // Still: it says what the hidden list holds, and the list's own marks move.
              ThreadMark(state: waiting.state, acknowledged: true)
              Text("\(waiting.count)").font(LLAFont.badgeCount).foregroundStyle(LLA.Color.ink)
                .monospacedDigit()
            }
            .fixedSize()
            .padding(.horizontal, Self.countPadding)
            .transition(.opacity)
          } else {
            GlyphImage(Self.glyph, role: .control)
              .foregroundStyle(isShown ? LLA.Color.ink : LLA.Color.muted)
              .transition(.opacity)
          }
        }
        .frame(minWidth: TopBarButton.side, minHeight: TopBarButton.side)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.2), value: waiting == nil)
      }
      .buttonStyle(.borderless)
      .tint(isShown ? LLA.Color.ink : LLA.Color.muted)
      .help(waiting?.words ?? Self.help(isShown: isShown))
      .accessibilityLabel(Self.help(isShown: isShown))
      .accessibilityValue(waiting?.words ?? "")
      .accessibilityIdentifier("sidebar-toggle")
    }
  }
#endif
