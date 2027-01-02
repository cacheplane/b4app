import AppKit
import Foundation
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import Coordinator
@testable import WorkspaceUI

private let fakeClaude =
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("ClaudeAdapterTests/Fixtures/fake-claude.py").path

/// Renders the real root view, over a real coordinator and the fixture runtimes, into PNGs for a
/// visual check without screen access. Opt in with `B4APP_SNAPSHOT_DIR=<dir> swift test --filter
/// SnapshotTests`; the files are `<view>-<light|dark>.png`. The window is never ordered on screen.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] != nil))
@MainActor struct SnapshotTests {
  @Test func rendersEverySurfaceInBothAppearances() async throws {
    let dir = ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"]!
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model

    let codex = try #require(
      await model.addConnection(kind: .codex, label: "Codex", executablePath: fakeCodex))
    _ = await model.addConnection(kind: .claude, label: "Claude Code", executablePath: fakeClaude)
    try FileManager.default.createDirectory(atPath: h.workDir + "/b", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: h.workDir + "/c", withIntermediateDirectories: true)

    // Threads 2 and 3 first: the fixture blocks while an approval is pending (thread 1, below).
    await model.createThread(
      connectionId: codex.id, directory: h.workDir + "/b", title: "Pricing page research")
    let research = try #require(model.threads.first { $0.title == "Pricing page research" })
    await model.updateThread(id: research.id, pinned: true)
    await model.openThread(id: research.id)
    model.composerText = "hang around while I think"
    await model.send()
    try await waitUntil("running") { model.threadState(research) == .running }
    await model.createThread(
      connectionId: codex.id, directory: h.workDir + "/c", title: "Old migration experiment")
    let old = try #require(model.threads.first { $0.title == "Old migration experiment" })
    await model.updateThread(id: old.id, archived: true)

    // Thread 1: a finished exchange, then a turn waiting on a command approval.
    await model.createThread(connectionId: codex.id, directory: h.workDir, title: "Release notes draft")
    let release = try #require(model.threads.first { $0.title == "Release notes draft" })
    await model.openThread(id: release.id)
    model.composerText = "Summarize the commits since the last tag and draft the release notes."
    await model.send()
    try await waitUntil("first turn done") {
      model.activeTurns[release.id] == nil && (model.detail?.items.count ?? 0) >= 2
    }
    model.composerText = "Now approve running the test suite before we publish."
    await model.send()
    try await waitUntil("approval pending") { model.detail?.requests.count == 1 }
    await model.refreshDiagnostics()
    model.composerText = "Ship it once the tests are green."

    let paletteHolder = PaletteHolder()
    let window = SnapshotWindow(rootView: SnapshotShell(model: model, paletteHolder: paletteHolder))
    // B4APP_SNAPSHOT_ROOT=1 renders the real root on screen instead (debugging aid).
    if ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_ROOT"] == "1" {
      let real = SnapshotWindow(rootView: SnapshotShell(model: model, useRoot: true), onScreen: true)
      try await real.capture(to: "\(dir)/root-light.png")
      model.selectedThreadId = nil
      try await real.capture(to: "\(dir)/root-empty-light.png")
      model.selectedThreadId = release.id
      await model.openThread(id: release.id)
      real.close()
    }
    let settings = SnapshotWindow(
      rootView: WorkspaceSettingsView(model: model), size: CGSize(width: 760, height: 500))
    let signedIn = WorkspaceAccount(username: "blove", displayName: "Brian Love")
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      window.appearance = NSAppearance(named: appearance)
      settings.appearance = NSAppearance(named: appearance)
      model.account = signedIn
      try await window.capture(to: "\(dir)/sidebar-\(suffix).png")
      model.showProfileMenu = true
      try await window.capture(to: "\(dir)/profile-menu-\(suffix).png")
      model.showProfileMenu = false
      model.showSearch = true
      try await window.capture(to: "\(dir)/search-\(suffix).png")
      model.showSearch = false
      // The card as the app shows it, alone in a panel that is exactly its size (`FloatingPanel`).
      do {
        let card = SnapshotWindow(
          rootView: PaletteView(model: model, floating: true)
            .frame(width: MacPalette.width, height: MacPalette.fullHeight, alignment: .top)
            .environment(\.isInFloatingPanel, true),
          untitled: true, size: CGSize(width: MacPalette.width, height: MacPalette.fullHeight))
        card.appearance = window.appearance
        try await card.capture(to: "\(dir)/palette-panel-\(suffix).png")
        card.close()
      }
      // The top row's resting control: the card's top row, drawn flat, on the window's colour.
      do {
        let rest = SnapshotWindow(
          rootView: CommandCenterButton(model: model)
            .frame(width: MacPalette.width).padding(8).background(LLA.Color.bg),
          untitled: true, size: CGSize(width: MacPalette.width + 16, height: MacPalette.fieldHeight + 16))
        rest.appearance = window.appearance
        try await rest.capture(to: "\(dir)/command-centre-rest-\(suffix).png")
        rest.close()
      }
      // The palette's pages, each put in its state before it is drawn.
      func palette(
        _ name: String, _ purpose: PalettePurpose, _ prepare: (PaletteModel) async -> Void
      )
        async throws
      {
        let state = PaletteModel(workspace: model, purpose: purpose)
        await prepare(state)
        paletteHolder.palette = state
        model.showSearch = true
        try await window.capture(to: "\(dir)/palette-\(name)-\(suffix).png")
        model.showSearch = false
        paletteHolder.palette = nil
      }
      try await palette("typed", .find) { $0.setQuery("re") }
      try await palette("no-matches", .find) { $0.setQuery("why is the badge stale") }
      try await palette("commands", .commands) { _ in }
      try await palette("actions", .find) {
        $0.setQuery("pricing")
        $0.showActions()
      }
      try await palette("model", .commands) {
        $0.setQuery("model")
        await $0.activate()
      }
      try await palette("rename", .commands) {
        $0.setQuery("rename")
        await $0.activate()
      }
      // The composer's completions: a slash typed into an empty draft.
      let draft = model.composerText
      model.composerText = ""
      try await window.capture(to: "\(dir)/palette-closed-\(suffix).png")
      model.composerText = "/"
      try await window.capture(to: "\(dir)/slash-\(suffix).png")
      model.composerText = "/pe"
      try await window.capture(to: "\(dir)/slash-filtered-\(suffix).png")
      model.composerText = draft
      model.hostNote = "The background agent is not running. Open Login Items to allow it."
      model.hostActionTitle = "Open Login Items"
      model.hostAction = {}
      try await window.capture(to: "\(dir)/notice-\(suffix).png")
      model.hostNote = nil
      model.account = nil
      try await window.capture(to: "\(dir)/not-signed-in-\(suffix).png")
      model.account = signedIn
      model.hostDisconnected = true
      try await window.capture(to: "\(dir)/host-disconnected-\(suffix).png")
      model.hostDisconnected = false
      model.selectedThreadId = nil
      try await window.capture(to: "\(dir)/new-thread-\(suffix).png")
      model.selectedThreadId = release.id
      await model.openThread(id: release.id)
      for page in SettingsPage.allCases {
        model.settingsPage = page
        try await settings.capture(to: "\(dir)/settings-\(page.rawValue)-\(suffix).png")
      }
    }
    settings.close()
    window.close()
    #expect(FileManager.default.fileExists(atPath: "\(dir)/settings-diagnostics-dark.png"))
  }

  /// Codex's async question on the Mac (D-317), in the thread's card. `async-question-<light|dark>.png`.
  @Test func asyncQuestionInTheCard() async throws {
    let dir = ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"]!
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    let codex = try #require(
      await model.addConnection(kind: .codex, label: "Codex", executablePath: fakeCodex))
    await model.createThread(connectionId: codex.id, directory: h.workDir, title: "Greeting script")
    let thread = try #require(model.threads.first { $0.title == "Greeting script" })
    await model.openThread(id: thread.id)
    model.composerText = "async ask"
    await model.send()
    try await waitUntil("question open") { model.asyncQuestions(threadId: thread.id).count == 1 }
    let window = SnapshotWindow(rootView: SnapshotShell(model: model))
    defer { window.close() }
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      window.appearance = NSAppearance(named: appearance)
      try await window.capture(to: "\(dir)/async-question-\(suffix).png")
    }
  }
}

/// The sidebar and the detail side by side without `NavigationSplitView`, whose sidebar column only
/// draws for a window the user can see. Every piece is the app's own view.
/// A palette put in a state by the test, for the shell's overlay to draw.
@MainActor final class PaletteHolder {
  var palette: PaletteModel?
}

struct SnapshotShell: View {
  @Bindable var model: WorkspaceModel
  var paletteHolder = PaletteHolder()
  var useRoot = false

  var body: some View {
    if useRoot {
      WorkspaceRootView(model: model).frame(width: 1200, height: 800)
    } else {
      shell
    }
  }

  private var shell: some View {
    HStack(spacing: 0) {
      SidebarView(model: model).frame(width: LLA.Metrics.sidebarWidth)
      Rectangle().fill(LLA.Color.rule).frame(width: 1)
      ThreadsView(model: model)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LLA.Color.bg)
    }
    .overlay { if model.showSearch { PaletteView(model: model, palette: paletteHolder.palette) } }
    .tint(LLA.Color.accent)
    .frame(width: 1200, height: 800)
  }
}

/// An offscreen window hosting a SwiftUI view; `capture` lets the run loop settle and draws the
/// content view into a bitmap (no screen recording permission needed).
/// A window for a render nobody sees. It never counts as the app's key or main window, so code under
/// test that looks for a window to present in (the sign-in sheets) still finds none while a snapshot
/// in another suite has one open. Nor is it cut to the width of the screen it happens to be on,
/// as AppKit does to a titled window; and with a `scale`, SwiftUI snaps its glyphs and frames to those pixels
/// and not the screen's.
final class BackgroundWindow: NSWindow, WindowPressState {
  // A synthetic mouse-down reaches local monitors without changing the physical pointer.
  var simulatedButton: Bool? {
    didSet { sampledButton = false }
  }
  private(set) var sampledButton = false
  var leftButtonDown: Bool? {
    sampledButton = true
    return simulatedButton
  }

  /// The pixels a point has here; nil for the screen's own.
  var scale: CGFloat?
  // Motion tests model an unobscured window even though the fixture sits below the desktop.
  var simulatesVisibleWindow = false
  /// Nobody can see the window, whatever else is set.
  var simulatesCoveredWindow = false
  override var occlusionState: NSWindow.OcclusionState {
    if simulatesCoveredWindow { return [] }
    return simulatesVisibleWindow ? [.visible] : super.occlusionState
  }
  override var backingScaleFactor: CGFloat { scale ?? super.backingScaleFactor }
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  // Send the down to this window's monitors without entering AppKit's button tracking loop
  // or routing a synthetic event through a different test's menu.
  private var monitors: [UUID: (NSEvent) -> Void] = [:]
  func monitorPress(_ receive: @escaping (NSEvent) -> Void) -> () -> Void {
    let id = UUID()
    monitors[id] = receive
    return { [weak self] in self?.monitors[id] = nil }
  }

  override func sendEvent(_ event: NSEvent) {
    if simulatedButton != nil && event.type == .leftMouseDown {
      for receive in monitors.values { receive(event) }
    } else {
      if event.type == .leftMouseDown { for receive in monitors.values { receive(event) } }
      super.sendEvent(event)
    }
  }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor final class SnapshotWindow<Content: View> {
  let window: NSWindow
  let host: NSHostingView<Content>

  /// `untitled` gives the window no title bar, so content laid out from y 0 has no top safe area for
  /// a scroll view's edge to be drawn across. `scale` lays the content out for a screen with that many
  /// pixels to a point, whatever this Mac's has (not `onScreen`).
  init(
    rootView: Content, onScreen: Bool = false, untitled: Bool = false,
    size: CGSize = CGSize(width: 1200, height: 800), scale: CGFloat? = nil,
    simulatesVisibleWindow: Bool = false
  ) {
    host = NSHostingView(rootView: rootView)
    // Offscreen, the sidebar's `.toolbar` would be bridged into this plain window and its bottom edge
    // drawn across the content (the first row cut by a hairline). The root render keeps it, as the
    // app does.
    if !onScreen { host.sceneBridgingOptions = [] }
    window = (onScreen ? NSWindow.self : BackgroundWindow.self).init(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: untitled ? [.borderless] : [.titled, .closable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    (window as? BackgroundWindow)?.scale = scale
    (window as? BackgroundWindow)?.simulatesVisibleWindow = simulatesVisibleWindow
    window.contentView = host
    // AppKit populates the split view's sidebar only once the window is on screen, so the window is
    // ordered in beneath the desktop picture: the window server draws it, nobody sees it.
    if !onScreen {
      window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
      window.collectionBehavior = [.ignoresCycle, .stationary]
    }
    window.setFrameOrigin(NSPoint(x: 0, y: 0))
    window.orderFrontRegardless()
    window.layoutIfNeeded()
  }

  var appearance: NSAppearance? {
    get { window.appearance }
    set { window.appearance = newValue }
  }

  /// `crop` keeps the top-left corner of that size (points), for content smaller than the window.
  func capture(to path: String, crop: CGSize? = nil) async throws {
    // Timed on purpose: SwiftUI and AppKit render on later run-loop passes and report no "drawn" event.
    for _ in 0..<12 {
      pump()
      try await Task.sleep(for: .milliseconds(50))
    }
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    let bounds = host.bounds
    guard let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else {
      throw WorkspaceError(.internalError, "no bitmap for \(path)")
    }
    host.cacheDisplay(in: bounds, to: rep)
    var output = rep
    if let crop, let image = rep.cgImage {
      let scale = CGFloat(rep.pixelsWide) / bounds.width
      let rect = CGRect(x: 0, y: 0, width: crop.width * scale, height: crop.height * scale)
      if let cut = image.cropping(to: rect) { output = NSBitmapImageRep(cgImage: cut) }
    }
    guard let png = output.representation(using: .png, properties: [:]) else {
      throw WorkspaceError(.internalError, "no png for \(path)")
    }
    try png.write(to: URL(fileURLWithPath: path))
  }

  /// Spins the main run loop so AppKit and SwiftUI lay out and draw (synchronous by design).
  private func pump() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

  func close() { window.close() }
}

// MARK: - The lists (M8b)

/// The thread lists over a scripted coordinator, so the data is the same on every run. The tests run
/// by default (they only prove the views render); `B4APP_SNAPSHOT_DIR` also writes `<name>-<light|dark>.png`.
@Suite(.serialized) @MainActor struct ListSnapshotTests {
  private var directory: String? { ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] }

  private func render<V: View>(
    _ name: String, size: CGSize, window frame: CGSize = CGSize(width: 1200, height: 900),
    @ViewBuilder _ content: () -> V
  ) async throws {
    // The window is larger than the content: a ScrollView drew nothing in a window as narrow as the
    // sidebar. The capture is cropped back to the content's size, from the window's top edge. The window
    // has no title bar: a scroll view under one drew its top edge across content that starts at y 0.
    let window = SnapshotWindow(
      rootView: content().frame(width: size.width, height: size.height).background(LLA.Color.surface)
        .tint(LLA.Color.accent).frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .ignoresSafeArea(),
      untitled: true, size: frame)
    defer { window.close() }
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      window.appearance = NSAppearance(named: appearance)
      guard let directory else {
        // Without an output directory, one draw proves the view lays out and renders.
        window.host.layoutSubtreeIfNeeded()
        #expect(window.host.fittingSize.width > 0)
        break
      }
      try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
      let path = "\(directory)/\(name)-\(suffix).png"
      try await window.capture(to: path, crop: size)
    }
  }

  /// As `render`, with no window: for a view whose shadow falls to one side, which `cacheDisplay` draws
  /// on the opposite side from the one the screen shows.
  private func renderPicture<V: View>(
    _ name: String, size: CGSize, @ViewBuilder _ content: () -> V
  ) throws {
    let view = content().frame(width: size.width, height: size.height).tint(LLA.Color.accent)
    for (scheme, suffix) in [(ColorScheme.light, "light"), (.dark, "dark")] {
      let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
      renderer.scale = 2
      let image = try #require(renderer.cgImage)
      guard let directory else { continue }
      try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
      let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      try png.write(to: URL(fileURLWithPath: "\(directory)/\(name)-\(suffix).png"))
    }
  }

  /// B4 project cards from fixed server rows: one running with an agent to connect, one starting, one
  /// that failed (settings connections design, card option A).
  @Test func b4ProjectCards() async throws {
    let model = try await ListFixture.model()
    let home = NSHomeDirectory()
    let servers = [
      LocalServer(
        id: "s1", name: "support-bot", projectPath: home + "/repos/support-bot", nodePath: "/n",
        cliPath: "/c",
        launchMode: .development, requestedPort: 3000, actualPort: 3000, pid: 4242, health: .ready,
        routes: [
          LocalServerRoute(id: "/chat", kind: "agent", entryFile: "src/app/chat/agent.ts"),
          LocalServerRoute(id: "/triage", kind: "agent", entryFile: "src/app/triage/agent.ts"),
        ]),
      LocalServer(
        id: "s2", name: "research-agent", projectPath: home + "/repos/research-agent", nodePath: "/n",
        cliPath: "/c", launchMode: .source, requestedPort: 3100, pid: 4343, health: .starting),
      LocalServer(
        id: "s3", name: "playground", projectPath: home + "/scratch/playground", nodePath: "/n",
        cliPath: "/c",
        launchMode: .development, requestedPort: 3200, health: .unhealthy,
        statusMessage: "The server exited during startup (exit 1)."),
    ]
    try await render("b4ProjectCards", size: CGSize(width: 560, height: 520)) {
      VStack(spacing: LLA.Space.m) {
        ForEach(servers) { B4ProjectCard(model: model, server: $0) }
      }
      .padding(LLA.Space.xl)
      .frame(maxHeight: .infinity, alignment: .top)
      .background(LLA.Color.bg)
    }
  }

  /// The settings sheets: adding a B4 connection, editing one with a saved key, and attaching an environment.
  @Test func settingsSheets() async throws {
    let model = try await ListFixture.model()
    let saved = Connection(
      id: "b", kind: .b4, label: "Support", target: "https://agents.example.com", routeKey: "/chat#agent",
      authReference: "secret:x", status: .ready, authStatus: .notRequired)
    try await render("addB4Sheet", size: CGSize(width: 480, height: 400)) {
      B4ConnectionSheet(model: model, connection: nil).frame(maxHeight: .infinity, alignment: .top)
    }
    try await render("editB4Sheet", size: CGSize(width: 480, height: 380)) {
      B4ConnectionSheet(model: model, connection: saved).frame(maxHeight: .infinity, alignment: .top)
    }
    try await render("attachProjectSheet", size: CGSize(width: 480, height: 460)) {
      AttachB4ProjectSheet(model: model).frame(maxHeight: .infinity, alignment: .top)
    }
  }

  /// The blank new-thread composer, and the place palette open over it.
  @Test func newThreadComposer() async throws {
    let model = try await ListFixture.model()
    try await render("newThreadComposer", size: CGSize(width: 760, height: 420)) {
      NewThreadView(model: model, greeting: Greeting(text: "Good morning"))
    }
    // The place palette open over the veiled view: each environment, its folders when it has several,
    // the check on the current place, and the footer's two actions.
    try await render("placePalette", size: CGSize(width: 760, height: 520)) {
      NewThreadView(model: model, placesOpen: true, greeting: Greeting(text: "Good morning"), isStarted: true)
    }
  }

  /// The Mac's environment form (D-212): the fixture's b4app with a second folder, so the first carries
  /// "Threads start here" and the second Remove; then the delete confirmation in place.
  @Test func environmentForm() async throws {
    let model = try await ListFixture.model()
    var environment = try #require(model.environments.first { $0.id == ListFixture.b4app })
    environment.folders.append(
      EnvironmentFolder(id: "f2", environmentId: environment.id, path: NSHomeDirectory() + "/repos/b4"))
    try await render("environmentForm", size: CGSize(width: 760, height: 640)) {
      EnvironmentForm(model: model, environment: environment)
    }
  }

  /// "By environment" with a thread in each of the six states: b4app, Marketing site, and No folder by
  /// name (Docs has no live thread, so no heading), under the cards; then b4app collapsed; then with
  /// "Show archived" on, the archived rows after the last group.
  @Test func macSidebarGroupsByEnvironment() async throws {
    let transport = ScriptedTransport()
    var archived = ListFixture.thread(
      "old", "Old spike", environment: ListFixture.docs, turn: "t10", status: .terminal, outcome: .completed,
      read: "t10", at: 5)
    archived.archived = true
    let model = try await ListFixture.model(transport, extra: [ListFixture.approving, archived])
    model.account = WorkspaceAccount(username: "blove", displayName: "Brian Love")
    transport.emit(try .viewSettingsChanged(ViewSettings(arrangement: .byEnvironment)))
    try await waitUntil("by environment") { model.viewSettings.arrangement == .byEnvironment }
    let size = CGSize(width: LLA.Metrics.sidebarWidth, height: 520)
    try await render("macSidebarGroupsByEnvironment", size: size) { SidebarView(model: model) }
    let layout = model.sidebarLayout(filter: nil, collapsed: [])
    let groups = layout.groups
    #expect(groups.map(\.title) == ["b4app", "Marketing site", "No folder"])
    #expect(layout.items.prefix(3).map(\.id) == ["card-approving", "card-asks", "card-failed"])
    // Each group's rows in state order; the cards, the archived thread and Docs, which has no live
    // thread, are in none.
    #expect(
      groups.map { $0.threads.map(\.id) } == [
        ["unread", "pinned", "quiet"], ["busy", "copy"], ["loose"],
      ])
    #expect(groups.map(\.environmentId) == [ListFixture.b4app, ListFixture.marketing, nil])
    #expect(!layout.items.contains { $0.id == "row-old" })
    try await render("macSidebarGroupsByEnvironment-collapsed", size: size) {
      ScrollView {
        SidebarList(
          model: model, layout: model.sidebarLayout(filter: nil, collapsed: [ListFixture.b4app]),
          collapsed: .constant([ListFixture.b4app])
        )
        .padding(.horizontal, SidebarRow.sidebarPadding).padding(.top, LLA.Space.s)
      }
    }
    transport.emit(try .viewSettingsChanged(ViewSettings(arrangement: .byEnvironment, showArchived: true)))
    try await waitUntil("archived shown") { model.viewSettings.showArchived }
    // Show archived adds the rows after the last group and leaves what is above them as it was.
    let shown = model.sidebarLayout(filter: nil, collapsed: [])
    #expect(Array(shown.items.dropLast(2)) == layout.items)
    #expect(shown.items.suffix(2).map(\.id) == ["gap-archived", "row-old"])
    try await render(
      "macSidebarGroupsByEnvironment-archived", size: CGSize(width: LLA.Metrics.sidebarWidth, height: 640)
    ) {
      SidebarView(model: model)
    }
  }

  @Test func macSidebarShowsAFailedEnvironmentAction() async throws {
    let model = try await ListFixture.model()
    model.lastError = "That folder already belongs to the environment \u{201C}Marketing site\u{201D}."
    try await render(
      "macSidebarShowsAFailedEnvironmentAction", size: CGSize(width: LLA.Metrics.sidebarWidth, height: 420)
    ) {
      SidebarView(model: model)
    }
  }

  /// The Mac's sidebar with the tiles and the list: everything, then each tile pressed in turn, then
  /// "By environment" with b4app collapsed, and with "Show archived" on.
  @Test func macSidebarTilesAndList() async throws {
    let transport = ScriptedTransport()
    var archived = ListFixture.thread(
      "old", "Old spike", environment: ListFixture.docs, turn: "t10", status: .terminal, outcome: .completed,
      read: "t10", at: 5)
    archived.archived = true
    let model = try await ListFixture.model(transport, extra: [ListFixture.approving, archived])
    model.account = WorkspaceAccount(username: "blove", displayName: "Brian Love")
    let size = CGSize(width: LLA.Metrics.sidebarWidth, height: 640)
    func list(_ filter: SidebarFilter?, collapsed: Set<String> = []) -> some View {
      VStack(spacing: 0) {
        MacSidebarActions(model: model)
        SidebarTiles(
          counts: model.sidebarLayout(filter: filter, collapsed: collapsed).counts, filter: .constant(filter))
        ScrollView {
          SidebarList(
            model: model, layout: model.sidebarLayout(filter: filter, collapsed: collapsed),
            collapsed: .constant(collapsed)
          )
          .padding(.horizontal, SidebarRow.sidebarPadding)
          .padding(.top, SidebarMetrics.mac.tilesGap)
        }
      }
    }
    try await render("macSidebar-all", size: size) { SidebarView(model: model) }
    for filter in SidebarFilter.allCases {
      try await render("macSidebar-\(filter.rawValue)", size: size) { list(filter) }
    }
    transport.emit(try .viewSettingsChanged(ViewSettings(arrangement: .byEnvironment, showArchived: true)))
    try await waitUntil("by environment") { model.viewSettings.arrangement == .byEnvironment }
    try await render("macSidebar-byEnvironment-collapsed", size: size) {
      list(nil, collapsed: [ListFixture.b4app])
    }
  }

  /// The Mac sidebar's shape in three columns of 240 pt, for the records: "Needs you first" with three
  /// cards (an approval, a reply, an unread failure; the first drawn at the hold of its edge, the others
  /// at rest), a dismissed card's row, a finished row, two working rows and four quiet ones; the same
  /// threads "By environment" with b4app collapsed; and the first again with the Working tile pressed.
  /// The cards take fixed edge frames, so the pictures never depend on the clock.
  @Test func theMacSidebarShowsItsShape() async throws {
    let transport = ScriptedTransport()
    var approvalHidden = ListFixture.thread(
      "hidden", "Approve the schema change", environment: ListFixture.b4app, turn: "t12",
      status: .waitingForUser, pending: 1, at: 53)
    approvalHidden.activity?.pendingApprovals = 1
    let quiet = ListFixture.thread(
      "quiet2", "Sync conflict notes", environment: ListFixture.marketing, connection: "c2", turn: "t13",
      status: .terminal, outcome: .completed, read: "t13", at: 15)
    let model = try await ListFixture.model(
      transport, extra: [ListFixture.approving, approvalHidden, quiet])
    model.account = WorkspaceAccount(username: "blove", displayName: "Brian Love")
    model.dismissCard(try #require(model.threads.first { $0.id == "hidden" }))
    let everything = model.sidebarLayout(filter: nil, collapsed: [])
    let working = model.sidebarLayout(filter: .working, collapsed: [])
    #expect(everything.counts == SidebarLayout.Counts(needYou: 4, working: 2, finished: 1))
    transport.emit(try .viewSettingsChanged(ViewSettings(arrangement: .byEnvironment)))
    try await waitUntil("by environment") { model.viewSettings.arrangement == .byEnvironment }
    let grouped = model.sidebarLayout(filter: nil, collapsed: [ListFixture.b4app])
    let size = CGSize(width: 3 * LLA.Metrics.sidebarWidth + 2, height: 760)
    try await render("theMacSidebarShowsItsShape", size: size) {
      HStack(alignment: .top, spacing: 0) {
        ShapeColumn(model: model, layout: everything, filter: nil)
        Rectangle().fill(LLA.Color.subtle.opacity(0.3)).frame(width: 1)
        ShapeColumn(model: model, layout: grouped, filter: nil)
        Rectangle().fill(LLA.Color.subtle.opacity(0.3)).frame(width: 1)
        ShapeColumn(model: model, layout: working, filter: .working)
      }
    }
    await model.disconnect()
  }

  /// The iPhone's list by the phone's numbers, 390 pt wide, for the records: the tiles, two cards (the
  /// first at the hold of its edge), a finished, a working and two quiet rows; under it the same threads
  /// "By environment" with b4app collapsed. The marks are the Mac's 9 pt ones, which the Mac draws.
  @Test func thePhonesListShowsItsShape() async throws {
    let transport = ScriptedTransport()
    let model = try await ListFixture.model(transport, extra: [ListFixture.approving])
    let ids = ["approving", "asks", "unread", "busy", "quiet", "copy"]
    let threads = model.threads.filter { ids.contains($0.id) }
    #expect(threads.count == ids.count)
    func layout(_ arrangement: ViewSettings.Arrangement, collapsed: Set<String> = []) -> SidebarLayout {
      SidebarLayout.build(
        SidebarLayout.Input(
          threads: threads, environments: model.environments, arrangement: arrangement, showArchived: false,
          filter: nil, dismissed: [], heldCard: nil, selection: nil, collapsed: collapsed, metrics: .phone))
    }
    let first = layout(.needsYouFirst)
    #expect(
      first.items.map(\.id) == [
        "card-approving", "card-asks", "gap-cards", "row-unread", "gap-working", "row-busy", "gap-quiet",
        "row-quiet", "row-copy",
      ])
    let grouped = layout(.byEnvironment, collapsed: [ListFixture.b4app])
    try await render(
      "phone-list-shape", size: CGSize(width: 390, height: 1260),
      window: CGSize(width: 1200, height: 1300)
    ) {
      VStack(spacing: 0) {
        ShapeColumn(model: model, layout: first, filter: nil).frame(height: 600)
        Rectangle().fill(LLA.Color.subtle.opacity(0.3)).frame(height: 1)
        ShapeColumn(model: model, layout: grouped, filter: nil)
      }
      .background(LLA.Color.bg)
      .environment(\.sidebarMetrics, .phone)
    }
    await model.disconnect()
  }

  /// The Mac sidebar's cards with their asks, in one 240 pt column, for the records: a short command
  /// with Allow once and Deny; a command too long for the chip's two lines, with Review and Deny; a file
  /// change; a question drawn whole with two choices; a command whose answer was refused, with "and 2
  /// more" and the refusal's words whole; and a failure. Each card is given its content and a fixed
  /// edge frame (the first at the hold, the others at rest), and each request a routing identity, as a
  /// brief's read gives it, so the pictures never depend on a brief read or the clock.
  @Test func theMacSidebarsCardsShowTheirAsks() async throws {
    func approval(_ id: String, _ title: String, at minute: Int) -> ConversationThread {
      var thread = ListFixture.thread(
        id, title, environment: ListFixture.b4app, turn: "t-\(id)", status: .waitingForUser, pending: 1,
        at: minute)
      thread.activity?.pendingApprovals = 1
      return thread
    }
    let threads = [
      approval("build", "Build the release", at: 58),
      approval("lint", "Lint what still says TODO", at: 56),
      approval("edit", "Tidy the sidebar card", at: 52),
      ListFixture.thread(
        "column", "Plan the schema migration", environment: ListFixture.b4app, turn: "t-column",
        status: .waitingForUser, pending: 1, at: 49),
      approval("tests", "Run the sidebar tests", at: 44),
      ListFixture.thread(
        "broke", "Rebuild the mirror index", environment: ListFixture.b4app, turn: "t-broke",
        status: .terminal, outcome: .failed, at: 31),
    ]
    let model = try await ListFixture.model(extra: threads)
    let long = "rg --files-with-matches 'TODO' Sources | xargs swift format lint --strict"
    #expect(CardContent.chipWrap("npm run build") == ["npm run build"])
    #expect(CardContent.chipWrap("swift test --filter Sidebar") == ["swift test --filter", "Sidebar"])
    #expect(CardContent.chipWrap(long) == nil)
    // A question of four lines, which only a card with its choices draws whole, and a refusal with its
    // advice, which takes three lines.
    let question =
      "Should the migration keep the old column for one more release, or drop it now and rebuild the mirror?"
    #expect(question.count <= CardContent.choiceQuestionLimit)
    let refusal =
      "A turn is still reconciling on this thread. Wait for it to finish or stop it first. [protocol_invalid]"
    let cards: [(String, CardContent, ControlState?)] = [
      (
        "build",
        CardContent(
          ask: "Wants to run a command.", chip: "npm run build", directory: "/Users/dev/app",
          buttons: [.allowOnce(requestId: "r1"), .deny(requestId: "r1")], requestId: "r1"), nil
      ),
      (
        "lint",
        CardContent(
          ask: "Lint the files that still mention TODO before the release branch is cut.", chip: long,
          directory: "/Users/dev/app/Sources/WorkspaceUI",
          buttons: [.review, .deny(requestId: "r2")], requestId: "r2"), nil
      ),
      (
        "edit",
        CardContent(
          ask: "Wants to change Sources/WorkspaceUI/Sidebar/SidebarCard.swift",
          buttons: [.review, .deny(requestId: "r3")], requestId: "r3"), nil
      ),
      (
        "column",
        CardContent(
          ask: question, askWhole: true,
          buttons: [
            .choice(requestId: "r4", questionId: "q1", label: "Keep it"),
            .choice(requestId: "r4", questionId: "q1", label: "Drop it"),
          ], requestId: "r4"), nil
      ),
      (
        "tests",
        CardContent(
          ask: "Wants to run a command.", chip: "swift test --filter Sidebar",
          directory: "/Users/dev/app", more: 2,
          buttons: [.allowOnce(requestId: "r5"), .deny(requestId: "r5")], requestId: "r5"),
        .failed(refusal)
      ),
      ("broke", CardContent(ask: "The turn failed.", buttons: [.open]), nil),
    ]
    let shown = try cards.map { id, content, refusal in
      (try #require(model.threads.first { $0.id == id }), content, refusal)
    }
    for (thread, content, _) in shown {
      guard let id = content.requestId else { continue }
      let pending = RuntimeRequest(
        id: id, nativeRequestId: "n-\(id)", threadId: thread.id, adapterGeneration: 1, kind: .commandApproval,
        state: .pending, payload: ["answerable": true], createdAt: ListFixture.stamp(50),
        updatedAt: ListFixture.stamp(50))
      model.recordRequestTargets(of: thread.id, from: [pending])
      #expect(model.canRespond(requestId: id))
    }
    try await render(
      "theMacSidebarsCardsShowTheirAsks", size: CGSize(width: LLA.Metrics.sidebarWidth, height: 900)
    ) {
      CardsColumn(model: model, cards: shown)
    }
    await model.disconnect()
  }

  /// The iPhone's cards with their asks, by the phone's numbers, for the records: 390 pt wide, and at 240,
  /// an iPad's narrowest column, each with the chip columns that width has. A command with "and 2 more"; one
  /// too long for the chip, with Review; a question with two choices; one with three, which stack in the
  /// narrow column; an answer on its way, with its pressed button; and a refused one.
  @Test func thePhonesCardsShowTheirAnswers() async throws {
    struct Shown {
      var title: String
      var ask: String
      var command: String?
      var more = 0
      var choices: [String] = []
      var state: ControlState?
    }
    let shown = [
      Shown(
        title: "Build the release", ask: "Run the login tests.",
        command: "swift test --filter Login", more: 2),
      Shown(
        title: "Lint what still says TODO", ask: "Wants to run a command.",
        command: "rg --files-with-matches 'TODO' Sources | xargs swift format lint --strict"),
      Shown(
        title: "Plan the schema migration",
        ask: "Keep the old column for one more release, or drop it now?", choices: ["Keep it", "Drop it"]),
      Shown(
        title: "Deploy the site", ask: "When should the new pages go out?",
        choices: ["Today", "Later", "Never!"]),
      Shown(
        title: "Fix the login bug", ask: "Wants to run a command.", command: "npm run test -- auth",
        state: .waiting),
      Shown(
        title: "Tidy the sidebar card", ask: "Wants to run a command.", command: "npm test",
        state: .failed("The agent is not running.")),
    ]
    let threads = shown.enumerated().map { index, item in
      var thread = ListFixture.thread(
        "ask\(index)", item.title, environment: ListFixture.b4app, turn: "t-ask\(index)",
        status: .waitingForUser, pending: 1, at: 58 - 3 * index)
      thread.activity?.pendingApprovals = item.command == nil ? 0 : 1
      return thread
    }
    let model = try await ListFixture.model(extra: threads)
    func content(_ index: Int, columns: Int) -> CardContent {
      let (item, id) = (shown[index], "r\(index)")
      let choices = item.choices.map { CardButton.choice(requestId: id, questionId: "q", label: $0) }
      let content = CardContent(
        ask: item.ask, askWhole: !choices.isEmpty, chip: item.command, columns: columns,
        directory: item.command.map { _ in "/Users/dev/app" }, more: item.more, buttons: choices,
        requestId: id)
      guard choices.isEmpty else { return content }
      var command = content
      command.buttons = [
        content.chipLines == nil ? .review : .allowOnce(requestId: id), .deny(requestId: id),
      ]
      return command
    }
    for (index, thread) in threads.enumerated() {
      let pending = RuntimeRequest(
        id: "r\(index)", nativeRequestId: "n-\(index)", threadId: thread.id, adapterGeneration: 1,
        kind: .commandApproval, state: .pending, payload: ["answerable": true],
        createdAt: ListFixture.stamp(50), updatedAt: ListFixture.stamp(50))
      model.recordRequestTargets(of: thread.id, from: [pending])
      model.answerStates["r\(index)"] = shown[index].state
    }
    for (width, height) in [(390, 1160), (240, 1620)] as [(CGFloat, CGFloat)] {
      let columns = SidebarMetrics.phone.chipColumns(rowWidth: width, scale: 1)
      #expect(content(0, columns: columns).chipLines?.count == (width == 390 ? 1 : 2))
      #expect(content(1, columns: columns).buttons.first == .review)
      try await render(
        "phone-card-answers-\(Int(width))", size: CGSize(width: width, height: height),
        window: CGSize(width: 1200, height: 1660)
      ) {
        VStack(spacing: SidebarMetrics.phone.cardGap) {
          ForEach(Array(threads.enumerated()), id: \.offset) { index, thread in
            let content = content(index, columns: columns)
            SidebarCard(
              // The state is given, since only a phone's model says that an answer waits.
              model: model, thread: thread, project: nil, content: content, refusal: shown[index].state,
              pressed: shown[index].state == .waiting ? content.buttons.first : nil, edge: .rest)
          }
          Spacer(minLength: 0)
        }
        .padding(.top, LLA.Space.l)
        .background(LLA.Color.bg)
        .environment(\.sidebarMetrics, .phone)
      }
    }
    await model.disconnect()
  }

  /// The popovers of the Mac sidebar's rows, in one column, for the records: a thread that needs the
  /// owner and whose card was hidden, with its command, directory, Allow once and Deny; a working thread
  /// naming its step, with no button; a failed thread already read; a finished one whose excerpt takes
  /// the four lines; and a quiet one with nothing to quote. The model's own `popoverContent` words them,
  /// from briefs stored as a read would store them, so the pictures never depend on a read or the clock.
  @Test func theMacSidebarsPopoversShowTheirThreads() async throws {
    var release = ListFixture.thread(
      "release", "Build the release", environment: ListFixture.b4app, turn: "t-release",
      status: .waitingForUser, pending: 1, at: 56)
    release.activity?.pendingApprovals = 1
    let threads = [
      release,
      ListFixture.thread(
        "suite", "Run the sidebar tests", environment: ListFixture.b4app, turn: "t-suite", status: .running,
        at: 58),
      ListFixture.thread(
        "index", "Rebuild the mirror index", environment: ListFixture.b4app, turn: "t-index",
        status: .terminal, outcome: .failed, read: "t-index", at: 31),
      ListFixture.thread(
        "schema", "Plan the schema migration and the order its steps run in", environment: ListFixture.b4app,
        turn: "t-schema", status: .terminal, outcome: .completed, at: 45),
      ListFixture.thread("notes", "Draft the release notes", environment: ListFixture.marketing, at: 0),
    ]
    let transport = ScriptedTransport()
    // The blocked thread's own read never answers, so it cannot replace the brief stored below.
    transport.script(.threadBrief, [.hold, .hold])
    let model = try await ListFixture.model(transport, extra: threads)
    model.dismissCard(release)

    func store(
      _ thread: ConversationThread, requests: [RuntimeRequest] = [], turn: Turn? = nil,
      steps: [DisplayItem] = [], excerpt: String? = nil
    ) {
      model.recordRequestTargets(of: thread.id, from: requests)
      model.briefs[thread.id] = StoredBrief(
        requests: requests, key: BriefKey(lastActivityAt: thread.activity?.lastActivityAt, epoch: 0),
        details: BriefDetails(turn: turn, steps: steps, excerpt: excerpt))
    }
    store(
      release,
      requests: [
        RuntimeRequest(
          id: "r1", nativeRequestId: "n-r1", threadId: "release", adapterGeneration: 1,
          kind: .commandApproval, state: .pending,
          payload: ["answerable": true, "request": ["command": "npm run build", "cwd": "/Users/dev/app"]],
          createdAt: ListFixture.stamp(56), updatedAt: ListFixture.stamp(56))
      ])
    store(
      threads[1],
      turn: Turn(
        id: "t-suite", threadId: "suite", operationId: "op-suite", status: .running,
        submission: .acknowledged, createdAt: ListFixture.stamp(54), updatedAt: ListFixture.stamp(58)),
      steps: [
        DisplayItem(
          id: "step", threadId: "suite", turnId: "t-suite", role: .tool, type: "commandExecution",
          payload: ["command": "swift test --filter Sidebar", "status": "inProgress"], sequence: 1,
          provenance: .live)
      ])
    store(threads[2])
    let reply =
      "The migration keeps the old column for one more release. First the hub adds the new one and "
      + "writes both, then the phone reads the new one, and the old one goes once no device that is still "
      + "in use reads it. The mirror is rebuilt only on the phone, the next time it opens."
    store(threads[3], excerpt: reply)
    store(threads[4])

    let bodies = threads.map { model.popoverContent(for: $0).body }
    guard case .ask(let card) = bodies[0] else {
      Issue.record("a hidden card's row does not ask: \(bodies[0])")
      return
    }
    #expect(card.buttons == [.allowOnce(requestId: "r1"), .deny(requestId: "r1")])
    #expect(bodies[1] == .words("swift test --filter Sidebar"))
    #expect(bodies[2] == .words("The turn failed."))
    #expect(bodies[3] == .words(reply))
    #expect(bodies[4] == .words("No messages yet"))
    #expect(
      threads.map { model.popoverContent(for: $0).actions }.dropFirst() == [
        .none, .archive, .archive, .archive,
      ])
    try renderPicture("sidebar-popover", size: CGSize(width: 312, height: 928)) {
      PopoversColumn(model: model, threads: threads)
    }
    await model.disconnect()
  }

  /// What held rows of the iPhone's list show above their menus, for the records, at the width an iPhone and
  /// an iPad's narrowest column give: a hidden approval, a question, a working thread, a reply, one whose
  /// reply is not read yet, with its room kept, and a thread with no messages.
  @Test func thePhonesRowPreviews() async throws {
    var release = ListFixture.thread(
      "release", "Build the release", environment: ListFixture.b4app, turn: "t-release",
      status: .waitingForUser, pending: 1, at: 56)
    release.activity?.pendingApprovals = 1
    let threads = [
      release,
      ListFixture.thread(
        "schema", "Plan the schema migration and the order its steps run in", environment: ListFixture.b4app,
        turn: "t-schema", status: .waitingForUser, pending: 1, at: 55),
      ListFixture.thread(
        "suite", "Run the sidebar tests", environment: ListFixture.b4app, turn: "t-suite", status: .running,
        at: 58),
      ListFixture.thread(
        "reply", "Tidy the settings page", environment: nil, turn: "t-reply", status: .terminal,
        outcome: .completed, at: 45),
      ListFixture.thread(
        "unread", "Check the backups", environment: ListFixture.b4app, turn: "t-unread", status: .terminal,
        outcome: .completed, at: 41),
      ListFixture.thread("notes", "Draft the release notes", environment: ListFixture.marketing, at: 0),
    ]
    let transport = ScriptedTransport()
    // No read answers, so none replaces a brief stored below.
    transport.script(.threadBrief, Array(repeating: .hold, count: 20))
    let model = try await ListFixture.model(transport, extra: threads)
    for thread in threads.prefix(2) { model.dismissCard(thread) }
    func store(
      _ index: Int, request: (RuntimeRequestKind, JSONValue)? = nil, turn: Turn? = nil,
      steps: [DisplayItem] = [],
      excerpt: String? = nil
    ) {
      let thread = threads[index]
      let requests = request.map { kind, payload in
        [
          RuntimeRequest(
            id: "r-\(thread.id)", nativeRequestId: "n-\(thread.id)", threadId: thread.id,
            adapterGeneration: 1, kind: kind, state: .pending, payload: payload,
            createdAt: ListFixture.stamp(55), updatedAt: ListFixture.stamp(55))
        ]
      }
      model.recordRequestTargets(of: thread.id, from: requests ?? [])
      model.briefs[thread.id] = StoredBrief(
        requests: requests ?? [], key: BriefKey(lastActivityAt: thread.activity?.lastActivityAt, epoch: 0),
        details: BriefDetails(turn: turn, steps: steps, excerpt: excerpt))
    }
    func storeAll() {
      store(
        0,
        request: (
          .commandApproval,
          [
            "answerable": true,
            "request": ["command": "npm run build", "cwd": "/Users/dev/app", "reason": "Build it."],
          ]
        ))
      store(
        1,
        request: (
          .userQuestion,
          [
            "kind": "user_question", "method": "request_user_input_async", "answerable": true,
            "request": AsyncQuestions.requestPayload(
              itemId: "n-schema",
              questions: [
                [
                  "title": "Keep the old column for one more release, or drop it now?",
                  "options": ["Keep it", "Drop it"],
                ]
              ]),
          ]
        ))
      store(
        2,
        turn: Turn(
          id: "t-suite", threadId: "suite", operationId: "op-suite", status: .running,
          submission: .acknowledged, createdAt: ListFixture.stamp(54), updatedAt: ListFixture.stamp(58)),
        steps: [
          DisplayItem(
            id: "step", threadId: "suite", turnId: "t-suite", role: .tool, type: "commandExecution",
            payload: ["command": "swift test --filter Sidebar", "status": "inProgress"], sequence: 1,
            provenance: .live)
        ])
      store(
        3,
        excerpt: "The settings are in three groups now, and the old page is gone. Each group keeps what was "
          + "set before, and a setting that no longer does anything is not shown. The search finds them all by "
          + "their old names too, so nobody has to learn where they went.")
      store(5)
    }

    for (list, width, height) in [(402, 370, 1100), (240, 208, 1330)] as [(CGFloat, CGFloat, CGFloat)] {
      // Each time: a preview that closes lets its thread's details go.
      storeAll()
      #expect(SidebarMetrics.phone.previewWidth(listWidth: list) == width)
      let columns = SidebarMetrics.phone.previewColumns(listWidth: list, scale: 1)
      let held = threads.map { HeldRow(model: model, thread: $0, columns: columns) }
      #expect(held.map(\.reserves) == [false, false, false, false, true, false])
      #expect(held.map { $0.answers?.buttons.count } == [2, 2, nil, nil, nil, nil])
      #expect(held[5].content.body == .words("No messages yet"))
      try renderPicture("phone-row-preview-\(Int(width))", size: CGSize(width: list, height: height)) {
        VStack(spacing: LLA.Space.l) {
          ForEach(Array(threads.enumerated()), id: \.offset) { index, thread in
            SidebarPreview(
              model: model, thread: thread, held: held[index], width: width, columns: columns
            )
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
          }
          Spacer(minLength: 0)
        }
        .padding(.top, LLA.Space.l)
        .frame(maxWidth: .infinity)
        .background(LLA.Color.surfaceRaised)
      }
    }
    await model.disconnect()
  }

  /// The iPhone list (new-thread composer spec, "The iPhone"; mockup screen 1): the header's avatar,
  /// view options, and search, the list, and the "New thread" field at the bottom; then the same with a
  /// notice above the field. The header is the iOS navigation bar, which macOS cannot draw, so a row of
  /// the same pieces stands in for it.
  @Test func iosListHeaderAndDock() async throws {
    let model = try await ListFixture.model()
    model.account = WorkspaceAccount(username: "blove", displayName: "Brian Love")
    #expect(model.newThreadEntryReason == nil)
    let layout = SidebarLayout.build(
      SidebarLayout.Input(
        threads: model.threads, environments: model.environments, arrangement: .needsYouFirst,
        showArchived: false, filter: nil, dismissed: [], heldCard: nil, selection: nil, collapsed: [],
        metrics: .phone))
    let list = VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: LLA.Space.m) {
        ProfileAvatar(model: model, size: 32)
        Spacer()
        Image(systemName: "line.3.horizontal.decrease.circle")
        Image(systemName: "magnifyingglass")
      }
      .font(.system(size: 17))
      .foregroundStyle(LLA.Color.ink)
      .padding(.horizontal, LLA.Space.l)
      .frame(height: 44)
      ScrollView { ShapeColumn(model: model, layout: layout, filter: nil) }
        .safeAreaInset(edge: .bottom, spacing: 0) { NewThreadDock(model: model) }
    }
    .environment(\.sidebarMetrics, .phone)
    try await render("ios-list-dock", size: CGSize(width: 390, height: 844)) { list }
    model.hostNote = "The background agent is not running. Open Login Items to allow it."
    model.hostActionTitle = "Open Login Items"
    model.hostAction = {}
    try await render("ios-list-dock-notice", size: CGSize(width: 390, height: 844)) { list }
  }

  /// The dock while no environment's Mac can take a thread: the field is off and the reason shows above
  /// it, since a compact width cannot reach the new-thread screen that would say why.
  @Test func iosDockBlocked() async throws {
    let model = WorkspaceModel(transportProvider: { throw WorkspaceError(.endpointUnavailable, "offline") })
    let reason = try #require(model.newThreadEntryReason)
    #expect(reason == "Add a ready Codex connection first")
    try await render("ios-dock-blocked", size: CGSize(width: 390, height: 140)) {
      NewThreadDock(model: model).frame(maxHeight: .infinity, alignment: .bottom)
    }
  }

  /// A row in each of the six states (finished selected), a long title that truncates before the time,
  /// then each mark on its own: approve acknowledged and not, and the working mark still and orbiting
  /// (a still render shows one phase of each); then, still, the tiny thread marks, every step mark but
  /// none, every step glyph, and the connection icon in each of its four states.
  @Test func rowShowsEachStateMark() async throws {
    let long = ListFixture.thread(
      "long", "Approve the hub migration and then rerun the whole retention suite",
      environment: ListFixture.b4app,
      turn: "t10", status: .waitingForUser, pending: 1, at: 54)
    let model = try await ListFixture.model(extra: [ListFixture.approving, long])
    let rows = ["approving", "asks", "failed", "unread", "busy", "quiet", "long"].compactMap { id in
      model.threads.first { $0.id == id }
    }
    #expect(rows.prefix(6).map { model.state(of: $0) } == ThreadState.allCases)
    model.selectedThreadId = "unread"
    try await render("rowShowsEachStateMark", size: CGSize(width: LLA.Metrics.sidebarWidth, height: 640)) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(rows) { SidebarRow(model: model, thread: $0) }
        Hairline().padding(.vertical, LLA.Space.m)
        HStack(spacing: LLA.Space.l) {
          ForEach(ThreadState.allCases, id: \.rawValue) { ThreadMark(state: $0, animated: false) }
          ThreadMark(state: .approve, acknowledged: true)
        }
        HStack(spacing: LLA.Space.l) {
          ForEach(ThreadState.allCases, id: \.rawValue) { ThreadMark(state: $0) }
        }
        .environment(\.dynamicTypeSize, .accessibility2)
        HStack(spacing: LLA.Space.l) {
          ForEach(ThreadState.allCases, id: \.rawValue) { ThreadMark(state: $0, animated: false, tiny: true) }
        }
        .padding(.top, LLA.Space.m)
        HStack(spacing: LLA.Space.l) {
          ForEach(StepMarkDrawing.allCases.filter { $0 != .none }, id: \.self) {
            StepMarkView($0, animated: false)
          }
        }
        .padding(.top, LLA.Space.m)
        HStack(spacing: LLA.Space.l) {
          ForEach(StepGlyph.allCases, id: \.rawValue) { StepGlyphView($0) }
        }
        .padding(.top, LLA.Space.m)
        HStack(spacing: LLA.Space.l) {
          ForEach([LLAStatus.ok, .busy, .attention, .idle], id: \.label) { LLAStatusIcon(status: $0) }
        }
        .padding(.top, LLA.Space.m)
      }
      .padding(10)
    }
  }

  /// The arrival trace frozen at moments of its 10 s, on rows of the Mac's fill geometry (x 4–236,
  /// 28 tall): the slide part-way, the light at several points of its two laps, the hairline alone,
  /// fading, and under Reduce Motion. Stills only; the motion itself is not judged here.
  @Test func arrivalTraceAtItsMoments() async throws {
    let moments: [(String, ArrivalTraceFrame)] = [
      ("0.25 s, sliding", ArrivalTraceFrame(elapsed: 0.25, laps: true, reduceMotion: false)),
      ("0.6 s, lap 1", ArrivalTraceFrame(elapsed: 0.6, laps: true, reduceMotion: false)),
      ("1.2 s, lap 1", ArrivalTraceFrame(elapsed: 1.2, laps: true, reduceMotion: false)),
      ("2.4 s, lap 2", ArrivalTraceFrame(elapsed: 2.4, laps: true, reduceMotion: false)),
      ("1.2 s, no lap", ArrivalTraceFrame(elapsed: 1.2, laps: false, reduceMotion: false)),
      ("5 s, hairline", ArrivalTraceFrame(elapsed: 5, laps: true, reduceMotion: false)),
      ("9.25 s, fading", ArrivalTraceFrame(elapsed: 9.25, laps: true, reduceMotion: false)),
      ("0.25 s, Reduce Motion", ArrivalTraceFrame(elapsed: 0.25, laps: true, reduceMotion: true)),
      ("10 s, over", ArrivalTraceFrame(elapsed: 10, laps: true, reduceMotion: false)),
    ]
    try await render(
      "arrivalTraceAtItsMoments", size: CGSize(width: LLA.Metrics.sidebarWidth, height: 9 * 36)
    ) {
      VStack(spacing: LLA.Space.s) {
        ForEach(moments, id: \.0) { name, frame in
          Text(name).font(LLAFont.row).foregroundStyle(LLA.Color.ink)
            .padding(.horizontal, SidebarRow.contentInset)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .overlay { ArrivalTraceEdge(frame: frame) }
            .offset(y: frame.offset)
        }
      }
      .padding(.horizontal, SidebarRow.sidebarPadding + SidebarMetrics.mac.fillPadding)
    }
  }

  // MARK: a thread

  private func scripted(
    _ id: String, turn: String? = "t1", _ role: DisplayItemRole, _ type: String,
    status: String? = nil, native: String? = nil, _ payload: [String: JSONValue] = [:]
  ) -> DisplayItem {
    var members = payload
    if let status { members["status"] = .string(status) }
    return DisplayItem(
      id: id, threadId: "th", turnId: turn, nativeItemId: native, role: role, type: type,
      payload: .object(members), sequence: 0, provenance: .live)
  }

  private func message(
    _ id: String, _ text: String, turn: String? = "t1", native: String? = nil
  )
    -> DisplayItem
  { scripted(id, turn: turn, .assistant, "agentMessage", native: native, ["text": .string(text)]) }

  private func ask(_ id: String, _ text: String, turn: String? = "t1") -> DisplayItem {
    scripted(id, turn: turn, .user, "userMessage", ["text": .string(text)])
  }

  private func step(
    _ id: String, _ command: String, status: String = "completed", turn: String? = "t1",
    output: String? = nil
  ) -> DisplayItem {
    var payload: [String: JSONValue] = ["command": .string(command)]
    if let output { payload["aggregatedOutput"] = .string(output) }
    return scripted(id, turn: turn, .tool, "commandExecution", status: status, payload)
  }

  private func thought(_ id: String, turn: String? = "t1") -> DisplayItem {
    scripted(
      id, turn: turn, .assistant, "reasoning",
      ["text": .string("The failure is in the second target; check how it links before changing it.")])
  }

  /// A scripted thread and the text its streaming replies show, by native item id.
  private struct Scripted {
    var detail: ThreadDetail
    var live: [String: String]
  }

  private func detail(
    _ items: [DisplayItem], _ status: TurnStatus = .terminal, _ outcome: TurnOutcome? = .completed,
    turns: [Turn]? = nil, live: [String: String] = [:]
  ) -> Scripted {
    let numbered = items.enumerated().map { index, item -> DisplayItem in
      var copy = item
      copy.sequence = index + 1
      return copy
    }
    let result = ThreadDetail(
      thread: ListFixture.threads[0],
      turns: turns ?? [Turn(id: "t1", threadId: "th", operationId: "op", status: status, outcome: outcome)],
      items: numbered, requests: [])
    return Scripted(detail: result, live: live)
  }

  private func transcript(_ scripted: Scripted, open: Set<String> = []) -> some View {
    let streams = MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })
    for (native, text) in scripted.live { streams.append(text, to: native) }
    return TranscriptView(
      detail: scripted.detail, streams: streams, folds: TranscriptFolds(open: open))
  }

  /// A thread from scripted details: closed, open, failed, running, waiting, only working, and a
  /// history.
  @Test func denseThreads() async throws {
    let size = CGSize(width: 720, height: 560)
    let finished = detail([
      ask("u1", "The build fails on the second target. Can you fix it?"), thought("r1"),
      step("c1", "swift build 2>&1 | tail -40", output: "error: undefined symbol _main"),
      step("c2", "git diff --stat"), step("c3", "swift build"),
      message(
        "a1",
        "The second target had no entry point. I added `main.swift` and the build passes now; the tests were not touched."
      ),
    ])
    try await render("dense-thread-closed", size: size) { transcript(finished) }
    try await render("dense-thread-open", size: size) { transcript(finished, open: ["t1"]) }
    // A step opened to its output, and the thought to its text.
    try await render("dense-thread-open-step", size: size) { transcript(finished, open: ["t1", "c1", "r1"]) }

    let failed = detail(
      [
        ask("u1", "Run the migration against staging."),
        step("c1", "migrate up --env staging", status: "failed"),
        scripted("k1", .tool, "commandExecution", status: "declined", ["command": .string("rm -rf data")]),
        step("c2", "migrate status"),
      ], .terminal, .failed)
    try await render("dense-thread-failed", size: size) { transcript(failed) }

    let running = detail(
      [
        ask("u1", "Find out why the sync is slow."),
        message("a1", "I will start with the timings.", native: "n1"),
        step("c1", "swift test --filter SyncTests", status: "inProgress"),
        message("a2", "Two tests dominate the time", native: "n2"),
      ], .running, nil,
      live: ["n2": "Two tests dominate the time, both waiting on the same lock."])
    try await render("dense-thread-running", size: size) { transcript(running) }
    // D-239: the running line before the first item.
    let sent = detail([ask("u1", "Run the tests on both targets.")], .running, nil)
    try await render("dense-thread-sent", size: size) { transcript(sent) }

    // A turn's plan: one row, its marks changing in place; an ended turn settles the open step.
    func plan(_ statuses: [TaskList.Status], explanation: String? = nil) -> DisplayItem {
      let texts = [
        "Read the adapter", "Add the mapping", "Write the tests for the mapping and the history import",
        "Update the docs",
      ]
      let steps = zip(texts, statuses).map { TaskList.Step(text: $0, status: $1) }
      return scripted(
        "p1", .tool, TaskList.itemType,
        TaskList(steps: steps, explanation: explanation).payload.objectValue ?? [:])
    }
    let planning = [
      ask("u1", "Map the plan updates."),
      message("a1", "Here is how I will go about it.", native: "n1"),
      plan([.completed, .completed, .inProgress, .pending], explanation: "The mapping is in; tests next."),
      step("c1", "swift test --filter CodexEventsTests", status: "inProgress"),
    ]
    try await render("dense-thread-plan-running", size: size) { transcript(detail(planning, .running, nil)) }

    let waiting = detail(
      [
        ask("u1", "Clean up the old build products."),
        step("c1", "rm -rf .build/old", status: "inProgress"),
      ], .waitingForUser, nil)
    try await render("dense-thread-waiting", size: size) { transcript(waiting) }

    let working = detail([
      ask("u1", "What does the coordinator do on start?"), thought("r1"),
      message("a1", "It takes the singleton lock, opens the account's database and starts the relay."),
    ])
    try await render("dense-thread-working", size: size) { transcript(working) }

    let history = detail(
      [
        ask("u1", "List the open pull requests.", turn: nil), step("c1", "gh pr list", turn: nil),
        message("a1", "There are three open.", turn: nil),
        ask("u2", "Merge the second.", turn: nil), step("c2", "gh pr merge 2", turn: nil),
        step("c3", "gh pr view 2", turn: nil), message("a2", "Merged.", turn: nil),
        ask("u3", "Thanks.", turn: nil), message("a3", "Any time.", turn: nil),
      ], turns: [])
    try await render("dense-thread-history", size: size) { transcript(history) }

    // A turn the user stopped with a step still open, then a turn that completed.
    let stopped = detail(
      [
        ask("u1", "Run the whole suite."),
        step("c1", "swift build"),
        step("c2", "swift test", status: "inProgress"),
        ask("u2", "Just the sync tests.", turn: "t2"),
        step("c3", "swift test --filter SyncTests", turn: "t2"),
        message("a2", "The sync tests pass.", turn: "t2"),
      ],
      turns: [
        Turn(id: "t1", threadId: "th", operationId: "op1", status: .terminal, outcome: .cancelled),
        Turn(id: "t2", threadId: "th", operationId: "op2", status: .terminal, outcome: .completed),
      ])
    try await render("dense-thread-stopped", size: size) { transcript(stopped, open: ["t1"]) }
  }

  /// A finished reply using every block kind the parser makes, in the Mac's column
  /// and at a phone's width (the macOS view at 390 pt, not the iOS app).
  @Test func markdownReply() async throws {
    let reply = detail([
      ask("u1", "What changed in the release?"),
      step("c1", "git log --oneline v0.4..v0.5"),
      message("a1", MarkdownViewTests.everyKind),
    ])
    let window = CGSize(width: 1200, height: 1000)
    for (place, size) in [
      ("mac", CGSize(width: 720, height: 740)), ("phone", CGSize(width: 390, height: 840)),
    ] {
      try await render("transcript-markdown-\(place)", size: size, window: window) { transcript(reply) }
    }
  }

  // MARK: the activity line

  /// A copy of `item` created at `createdAt`, and, for a step that ended, its `endedAt`.
  private func timed(_ item: DisplayItem, _ createdAt: Date, ended: Date? = nil) -> DisplayItem {
    var copy = item
    copy.createdAt = Timestamp.string(from: createdAt)
    if let ended, var members = copy.payload.objectValue {
      members["endedAt"] = .string(Timestamp.string(from: ended))
      copy.payload = .object(members)
    }
    return copy
  }

  /// A sub-agent's call: a `toolUse` named `Agent`, its description in `input`, an output on the call.
  private func agent(
    _ id: String, _ description: String, status: String, output: String? = nil, turn: String? = "t1"
  ) -> DisplayItem {
    var payload: [String: JSONValue] = [
      "name": "Agent",
      "input": .object(["description": .string(description), "prompt": .string("Find it and report.")]),
    ]
    if let output { payload["output"] = .string(output) }
    return scripted(id, turn: turn, .tool, "toolUse", status: status, native: "n-\(id)", payload)
  }

  /// A step made by the sub-agent whose call is `parent`.
  private func child(
    _ id: String, _ command: String, of parent: String, status: String = "completed", output: String? = nil
  ) -> DisplayItem {
    var payload: [String: JSONValue] = [
      "command": .string(command), "parentNativeItemId": .string("n-\(parent)"),
    ]
    if let output { payload["aggregatedOutput"] = .string(output) }
    return scripted(id, .tool, "commandExecution", status: status, payload)
  }

  /// The turn's line and its opened rows as the design sketches them: `transcript-activity-<case>-
  /// <mac|phone>-<light|dark>.png`. A running turn's clock is the seconds since its fixed start, so the
  /// clock and a running step's clock in an image read the moment of capture (plus about a second).
  @Test func activityLine() async throws {
    let window = CGSize(width: 1200, height: 1000)
    let places = [("mac", CGSize(width: 720, height: 420)), ("phone", CGSize(width: 390, height: 420))]
    /// `height` is the Mac's; the phone's column is narrower, so its text wraps and it is `taller` more.
    func capture(
      _ name: String, height: CGFloat, taller: CGFloat = 0, _ scripted: Scripted, open: Set<String> = []
    ) async throws {
      for (place, size) in places {
        let sized = CGSize(width: size.width, height: height + (place == "phone" ? taller : 0))
        try await render("transcript-activity-\(name)-\(place)", size: sized, window: window) {
          transcript(scripted, open: open)
        }
      }
    }
    let now = Date()
    func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
    func running(_ seconds: TimeInterval, status: TurnStatus = .running) -> [Turn] {
      [
        Turn(
          id: "t1", threadId: "th", operationId: "op", status: status,
          createdAt: Timestamp.string(from: ago(seconds)), updatedAt: Timestamp.string(from: ago(1)))
      ]
    }
    // A fixed run that took 1m 12s, for the ended cases.
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
    func ended(_ outcome: TurnOutcome) -> [Turn] {
      [
        Turn(
          id: "t1", threadId: "th", operationId: "op", status: .terminal, outcome: outcome,
          createdAt: Timestamp.string(from: start), updatedAt: Timestamp.string(from: at(72)))
      ]
    }

    // A running turn, closed: the newest open step is named, the clock counts, Show is at the right.
    let closed = detail(
      [
        ask("u1", "Find out why the sync is slow."),
        timed(step("c1", "git log --oneline -20"), ago(40), ended: ago(39)),
        timed(step("c2", "rg \"hubSeq\" Sources"), ago(38), ended: ago(36)),
        timed(step("c3", "swift test --filter SyncTests", status: "inProgress"), ago(35)),
      ], .running, nil, turns: running(42))
    try await capture("running-closed", height: 160, closed)

    // Just sent: the turn exists and nothing else does yet.
    let sent = detail([ask("u1", "Run the tests on both targets.")], .running, nil, turns: running(3))
    try await capture("sent", height: 130, sent)

    // An opened running turn: a finished step, an open sub-agent with a finished and a running step.
    let nested = detail(
      [
        ask("u1", "Find the slow query."),
        timed(thought("r1"), ago(41)),
        timed(step("c1", "git log --oneline -20"), ago(40), ended: ago(39)),
        timed(agent("g1", "find the slow query", status: "inProgress"), ago(38)),
        timed(child("k1", "rg \"ORDER BY hub_seq\"", of: "g1"), ago(37), ended: ago(36)),
        timed(child("k2", "cargo test changes::pull_pages", of: "g1", status: "inProgress"), ago(24)),
        timed(step("c2", "swift build", status: "completed"), ago(20), ended: ago(8)),
      ], .running, nil, turns: running(42))
    try await capture("open-agent", height: 330, nested, open: ["t1", "g1"])

    // A step opened to its output, in a turn that ended.
    let output = detail(
      [
        ask("u1", "The build fails on the second target. Can you fix it?"),
        timed(
          step(
            "c1", "swift build 2>&1 | tail -4",
            output: "error: undefined symbol _main\nld: symbol(s) not found for architecture arm64\n"
              + "error: linker command failed with exit code 1"), at(2), ended: at(20)),
        timed(step("c2", "git diff --stat"), at(21), ended: at(22)),
        message("a1", "The second target had no entry point; I added `main.swift`."),
      ], turns: ended(.completed))
    try await capture("open-step-output", height: 400, taller: 80, output, open: ["t1", "c1"])

    // An ended turn with a failure: closed, then opened.
    let failed = detail(
      [
        ask("u1", "Run the migration against staging."),
        timed(step("c1", "migrate status"), at(1), ended: at(3)),
        timed(step("c2", "migrate up --env staging", status: "failed"), at(4), ended: at(60)),
        timed(step("c3", "migrate status"), at(61), ended: at(62)),
        message("a1", "The migration failed on the third statement; staging is unchanged."),
      ], .terminal, .failed, turns: ended(.failed))
    try await capture("failed-closed", height: 190, taller: 50, failed)
    try await capture("failed-open", height: 260, taller: 50, failed, open: ["t1"])
    // A turn the user stopped with a step still open: the step is a muted dash, nothing moves.
    let stopped = detail(
      [
        ask("u1", "Run the whole suite."),
        timed(step("c1", "swift build"), at(1), ended: at(30)),
        timed(step("c2", "swift test", status: "inProgress"), at(31)),
      ], turns: ended(.cancelled))
    try await capture("stopped-open", height: 230, stopped, open: ["t1"])

    // A running turn's plan: its row stands after the line, its marks changing in place.
    let steps = zip(
      ["Read the adapter", "Add the mapping", "Write the tests for the mapping", "Update the docs"],
      [TaskList.Status.completed, .completed, .inProgress, .pending]
    ).map { TaskList.Step(text: $0, status: $1) }
    let planning = detail(
      [
        ask("u1", "Map the plan updates."),
        message("a1", "Here is how I will go about it.", native: "n1"),
        scripted(
          "p1", .tool, TaskList.itemType,
          TaskList(steps: steps, explanation: "The mapping is in; tests next.").payload.objectValue ?? [:]),
        timed(step("c1", "swift test --filter CodexEventsTests", status: "inProgress"), ago(20)),
      ], .running, nil, turns: running(31))
    try await capture("plan-running", height: 420, taller: 20, planning)
    // An opened agent's own output: the call's input and its result.
    let done = detail(
      [
        ask("u1", "Find the slow query."),
        timed(
          agent(
            "g1", "find the slow query", status: "completed", output: "The query in changes.rs sorts twice."),
          at(2), ended: at(50)),
        timed(child("k1", "rg \"ORDER BY hub_seq\"", of: "g1"), at(3), ended: at(4)),
      ], turns: ended(.completed))
    try await capture("agent-output", height: 380, taller: 20, done, open: ["t1", "g1"])
  }

  // MARK: the Mac thread's field

  /// The two pickers and the one button in a thread's field, at the widest column and the narrowest: nothing
  /// chosen, chosen, a permission that never asks, a choice for the next turn while one runs, and a draft of
  /// two lines.
  @Test func threadField() async throws {
    let model = try await ListFixture.model(ScriptedTransport())
    let base = try #require(model.threads.first { $0.id == "busy" })
    let running = Turn(id: "turn", threadId: base.id, operationId: "op", nativeTurnId: "n", status: .running)
    let sent = DisplayItem(
      id: "m", threadId: base.id, turnId: "turn", role: .user, type: "userMessage",
      payload: SentWith(model: "opus", permission: "acceptEdits").recorded(in: ["text": "Go"]), sequence: 0,
      provenance: .live)
    func shoot(
      _ name: String, _ chosen: String?, _ permission: String?, draft: String = "", runs: Bool = false
    ) async throws {
      var thread = base
      thread.model = chosen
      thread.permission = permission
      model.composerText = draft
      let detail = ThreadDetail(thread: thread, turns: runs ? [running] : [], items: [sent], requests: [])
      for (size, width) in [("wide", LLA.Metrics.column), ("narrow", WindowColumns.middleFloor)] {
        try await render("thread-field-\(name)-\(size)", size: CGSize(width: width, height: 140)) {
          ComposerView(model: model, detail: detail)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .background(LLA.Color.bg)
        }
      }
      model.composerText = ""
    }
    try await shoot("default", nil, nil)
    try await shoot("chosen", "opus", "acceptEdits", draft: "Now the other one")
    try await shoot("never-asks", "opus", "bypassPermissions")
    try await shoot("next-turn", "sonnet", "acceptEdits", runs: true)
    try await shoot(
      "long", "opus", "acceptEdits",
      draft:
        "Then compare the timings with last week's, and write down what changed in the notes file for the team"
    )
    await model.disconnect()
  }

  // MARK: the composer's choices

  /// The Mac's new-thread screen with its small menus under the field: as it opens, with a long folder at 420 pt and on the narrowest line
  /// (432 pt), with the pointer on the model, starting, failed and blocked.
  @Test func composerChoices() async throws {
    func model(_ transport: ScriptedTransport = ScriptedTransport()) async throws -> WorkspaceModel {
      try await ListFixture.model(transport)
    }
    let composerModel = try await model()
    try await render("composer-choices-new-thread", size: CGSize(width: 720, height: 420)) {
      NewThreadView(model: composerModel, greeting: Greeting(text: "Good morning"), isStarted: true)
    }

    // A long chosen folder, Claude Code with Plan mode, at 420 pt: the folder is cut in the middle.
    let draft = composerModel.newThreadDraft
    draft.chooseFolder(
      "/Users/brian/repos/" + String(repeating: "a-very-long-folder-name-", count: 4) + "end")
    draft.selectRuntime(connectionId: "c2", model: nil)
    draft.selectPermission("plan")
    try await render("composer-choices-new-thread-narrow", size: CGSize(width: 420, height: 420)) {
      NewThreadView(model: composerModel, greeting: Greeting(text: "Good morning"), isStarted: true)
    }

    // The narrowest line the window allows, 432 pt between the composer's margins.
    draft.selectPermission("bypassPermissions")
    try await render(
      "composer-choices-new-thread-narrowest",
      size: CGSize(width: WindowColumns.middleFloor, height: 420)
    ) {
      NewThreadView(model: composerModel, greeting: Greeting(text: "Good morning"), isStarted: true)
    }

    // The pointer on the model: ink words on the raised fill.
    let hovered = HostedScreen(
      NewThreadView(model: composerModel, greeting: Greeting(text: "Good morning"), isStarted: true),
      size: CGSize(width: 720, height: 420))
    defer { hovered.close() }
    try await hovered.until("the row") { hovered.has("picker-model") }
    let place = try #require(hovered.frame("picker-model"))
    hovered.move(to: CGPoint(x: place.midX, y: 420 - place.midY))
    if let directory { try await hovered.capture(to: "\(directory)/composer-choices-hovered") }

    // Starting: "Starting…" takes the row's place.
    let transport = ScriptedTransport()
    let starting = try await model(transport)
    starting.newThreadDraft.text = "Find the flaky test"
    transport.script(.threadStart, [.hold])
    let send = Task { await starting.newThreadDraft.send() }
    try await waitUntil("starting") { transport.heldCount(.threadStart) == 1 }
    try await render("composer-choices-new-thread-starting", size: CGSize(width: 720, height: 420)) {
      NewThreadView(model: starting, greeting: Greeting(text: "Good morning"), isStarted: true)
    }
    transport.release(.threadStart, with: .failure(WorkspaceError(.endpointUnavailable, "Stopped.")))
    await send.value
    // The start failed: the row stays, the failure under it.
    #expect(starting.newThreadDraft.statusIsFailure)
    try await render("composer-choices-new-thread-failed", size: CGSize(width: 720, height: 420)) {
      NewThreadView(model: starting, greeting: Greeting(text: "Good morning"), isStarted: true)
    }
    await starting.disconnect()
    await composerModel.disconnect()

    // An environment with no folder yet: the reason goes under the row.
    let blockedTransport = ScriptedTransport()
    let empty = WorkEnvironment(
      id: "p4", name: "Empty", createdAt: PhoneFixture.at(-700), updatedAt: PhoneFixture.at(-700),
      folders: [], ownerDeviceId: nil)
    let blocked = try await Phone.macModel(
      blockedTransport, environments: Phone.macEnvironments + [empty])
    blocked.newThreadDraft.selectEnvironment("p4")
    #expect(blocked.newThreadDraft.blockedReason == "This environment has no folder yet.")
    try await render("composer-choices-new-thread-blocked", size: CGSize(width: 720, height: 420)) {
      NewThreadView(model: blocked, greeting: Greeting(text: "Good morning"), isStarted: true)
    }
    await blocked.disconnect()
  }

  // MARK: background tasks (the Mac's right panel)

  /// A thread with a task in every state: running with a URL, a running monitor, stopping, then failed
  /// with an exit code, completed, stopped and lost. Times are from the real clock, as the tiles read it.
  private func taskRows() -> [WorkspaceProtocol.BackgroundTask] {
    let now = Date()
    func at(_ seconds: TimeInterval) -> String { Timestamp.string(from: now.addingTimeInterval(-seconds)) }
    func row(
      _ id: String, _ status: String, title: String, details: JSONValue, started: TimeInterval,
      ended: TimeInterval? = nil, endReason: String? = nil
    ) -> WorkspaceProtocol.BackgroundTask {
      BackgroundTaskFixture.task(
        id, thread: "tasks", status: status, endReason: endReason, title: title, details: details,
        startedAt: at(started), endedAt: ended.map(at), updatedAt: at(ended ?? 1))
    }
    let rows: [WorkspaceProtocol.BackgroundTask] = [
      row(
        "dev", "running", title: "npm run dev",
        details: ["v": 1, "command": "npm run dev -- --port 5173", "url": "http://localhost:5173/"],
        started: 125),
      row(
        "watch", "running", title: "Watch CI",
        details: ["v": 1, "command": "gh run watch 1234567 --exit-status", "monitor": true], started: 3_725),
      row(
        "tail", "stopping", title: "tail -f",
        details: ["v": 1, "command": "tail -f /var/log/system.log"], started: 40),
      row(
        "test", "failed", title: "swift test",
        details: ["v": 1, "command": "swift test --filter BackgroundTaskStopTests", "exitCode": 1],
        started: 600, ended: 180, endReason: "exited"),
      row(
        "build", "completed", title: "swift build",
        details: ["v": 1, "command": "swift build -c release", "exitCode": 0], started: 900, ended: 700,
        endReason: "exited"),
      row(
        "serve", "stopped", title: "python -m http.server",
        details: ["v": 1, "command": "python3 -m http.server 8000"], started: 1_500, ended: 1_200,
        endReason: "stopRequested"),
      row(
        "sync", "lost", title: "rsync",
        details: ["v": 1, "command": "rsync -av ./build/ host:/srv/www/"], started: 2_000, ended: 1_900,
        endReason: "vanished"),
    ]
    return rows
  }

  private func taskThread(running: Int, failed: Int) -> ConversationThread {
    var thread = ListFixture.thread(
      "tasks", "Start the dev server", environment: ListFixture.b4app, turn: "t20", status: .terminal,
      outcome: .completed, read: "t20", at: 59)
    thread.activity?.runningTasks = running
    thread.activity?.failedTasks = failed
    return thread
  }

  /// The right panel at its default 300 pt over a thread with tiles in every state (two 134 pt
  /// columns), and the panel with no tasks.
  @Test func inspectorPanelTiles() async throws {
    #if os(macOS)
      let transport = ScriptedTransport()
      let thread = taskThread(running: 3, failed: 1)
      let model = try await ListFixture.model(transport, extra: [thread])
      transport.setRead(
        ThreadRead.Result(thread: thread, turns: [], items: [], requests: [], backgroundTasks: taskRows()))
      await model.openThread(id: "tasks")
      try #require(model.detail?.backgroundTasks.count == 7)
      let state = InspectorState(isOpen: true)
      try await render("inspectorPanel-tiles", size: CGSize(width: state.width, height: 720)) {
        VStack(spacing: 0) {
          InspectorTopRow(model: model, paneId: state.paneId) {}
          InspectorPanel(model: model, state: .constant(state), isOnScreen: false)
        }
      }

      let emptyTransport = ScriptedTransport()
      let quiet = taskThread(running: 0, failed: 0)
      let empty = try await ListFixture.model(emptyTransport, extra: [quiet])
      emptyTransport.setRead(ThreadRead.Result(thread: quiet, turns: [], items: [], requests: []))
      await empty.openThread(id: "tasks")
      try await render("inspectorPanel-empty", size: CGSize(width: state.width, height: 320)) {
        VStack(spacing: 0) {
          InspectorTopRow(model: empty, paneId: state.paneId) {}
          InspectorPanel(model: empty, state: .constant(state), isOnScreen: false)
        }
      }
      await model.disconnect()
      await empty.disconnect()
    #endif
  }

  /// The whole Mac window at each width, with every pair of wanted sides that draws differently there: under
  /// 960 pt both do not fit, and wanting both is wanting the left. Each with a thread open and with the
  /// new-thread screen. The traffic lights are the system's and are not drawn.
  @Test(arguments: [740.0, 900, 960, 1200, 1800])
  func macWindowAtEachWidth(_ width: Double) async throws {
    #if os(macOS)
      let transport = ScriptedTransport()
      let thread = taskThread(running: 3, failed: 1)
      let model = try await ListFixture.model(transport, extra: [thread])
      model.account = WorkspaceAccount(username: "blove", displayName: "Brian Love")
      let scripted = detail([
        ask("u1", "Start the dev server and tell me the URL."), step("c1", "npm install"),
        message("a1", "The dev server is running at http://localhost:5173/."),
      ])
      transport.setRead(
        ThreadRead.Result(
          thread: thread, turns: scripted.detail.turns, items: scripted.detail.items, requests: [],
          backgroundTasks: taskRows()))
      await model.openThread(id: "tasks")
      try #require(model.detail?.backgroundTasks.count == 7)
      let size = CGSize(width: width, height: 760)
      func pictures(_ name: String) async throws {
        for (left, right) in [(true, true), (true, false), (false, true), (false, false)] {
          if left, right, !WindowColumns.fitsBoth(width) { continue }
          SidebarState(isOpen: left).save(to: model.preferences)
          InspectorState(isOpen: right).save(to: model.preferences)
          let sides = left ? (right ? "both" : "left") : (right ? "right" : "none")
          try await render(
            "\(name)-\(Int(width))-\(sides)", size: size, window: CGSize(width: width, height: 900)
          ) { MacShell(model: model) }
        }
      }
      try await pictures("macWindow")
      // The new-thread screen, whose composer has all four menus: a long folder, and the longest permission.
      await model.openNewThread()
      let draft = model.newThreadDraft
      draft.chooseFolder("/Users/brian/repos/a-long-folder-name-for-the-marketing-site")
      draft.selectRuntime(connectionId: "c2", model: nil)
      draft.selectPermission("bypassPermissions")
      try await pictures("macWindowNew")
      await model.disconnect()
    #endif
  }

  /// A thread as the Mac's window shows it, at its smallest and at an ordinary size: at work, asking, stopped,
  /// and ended.
  @Test(arguments: [CGSize(width: 740, height: 600), CGSize(width: 1200, height: 800)])
  func macThreadInItsWindow(_ size: CGSize) async throws {
    #if os(macOS)
      typealias F = CardFixture
      let states: [(String, [Turn], [DisplayItem], [RuntimeRequest])] = [
        ("working", [F.turn()], F.working, []),
        (
          "asking", [F.turn("t1", .waitingForUser)], F.working,
          [F.request(kind: .commandApproval, ["command": "swift test --filter SyncTests", "cwd": "/work"])]
        ),
        ("question", [F.turn("t1", .waitingForUser)], F.working, [F.question()]),
        ("lost", [F.turn("t1", .reconciling)], F.working, []),
        ("ended", [F.ended()], F.finished, []),
      ]
      for (name, turns, items, requests) in states {
        let transport = ScriptedTransport()
        let thread = PhoneFixture.thread("t1", owner: nil)
        let model = try await ListFixture.model(transport, extra: [thread])
        transport.setRead(
          ThreadRead.Result(thread: thread, turns: turns, items: F.numbered(items), requests: requests))
        await model.openThread(id: "t1")
        try #require(model.detail?.thread.id == "t1")
        SidebarState(isOpen: true).save(to: model.preferences)
        try await render("macThread-\(name)-\(Int(size.width))", size: size) { MacShell(model: model) }
        await model.disconnect()
      }
    #endif
  }

  /// The right column's toggle's three faces: the working ring and a count, the glyph with a red dot (a
  /// failure first, beside a running task), and the glyph alone; closed, then open.
  @Test func inspectorButtonFaces() async throws {
    #if os(macOS)
      var plain = taskThread(running: 0, failed: 0)
      plain.id = "plain"
      var both = taskThread(running: 2, failed: 1)
      both.id = "both"
      let running = taskThread(running: 2, failed: 0)
      let model = try await ListFixture.model(extra: [running, both, plain])
      #expect(TaskBadge.of(runningTasks: 2, failedTasks: 1) == .failed)
      for (id, face) in [("tasks", "running"), ("both", "failed"), ("plain", "plain")] {
        model.selectedThreadId = id
        for open in [false, true] {
          let name = "inspectorButton-\(face)\(open ? "-open" : "")"
          try await render(name, size: CGSize(width: 64, height: 40)) {
            InspectorButton(model: model, isOpen: open) {}
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      }
      await model.disconnect()
    #endif
  }

  /// The Mac's sidebar with a quiet thread carrying two running tasks and another with a failed one: the
  /// glyph in lime with "2", and the glyph alone in danger, at each row's right.
  @Test func rowsWithTaskAccessories() async throws {
    var failedOne = taskThread(running: 1, failed: 1)
    failedOne.id = "tasks-failed"
    failedOne.title = "Run the test suite"
    let model = try await ListFixture.model(extra: [taskThread(running: 2, failed: 0), failedOne])
    model.account = WorkspaceAccount(username: "blove", displayName: "Brian Love")
    let size = CGSize(width: LLA.Metrics.sidebarWidth, height: 720)
    try await render("taskRows-shown", size: size) { SidebarView(model: model) }
    await model.disconnect()
  }

  /// A step that launched a task still running: "Running in the background" after its command.
  @Test func stepRunningInTheBackground() async throws {
    var launched = step("c2", "npm run dev", status: "completed")
    if var members = launched.payload.objectValue {
      members["backgroundTaskId"] = "dev"
      launched.payload = .object(members)
    }
    var scripted = detail([
      ask("u1", "Start the dev server and tell me the URL."),
      step("c1", "npm install"), launched,
      message("a1", "The dev server is running at http://localhost:5173/."),
    ])
    scripted.detail.backgroundTasks = [
      BackgroundTaskFixture.task("dev", thread: "th", details: ["v": 1, "command": "npm run dev"])
    ]
    try await render("transcript-step-background", size: CGSize(width: 720, height: 300)) {
      transcript(scripted, open: ["t1"])
    }
  }

}

/// A fixed set of threads in every state but approve (`approving`, added with `extra`), across two environments, "Other", and one empty manual environment.
@MainActor enum ListFixture {
  static let b4app = "p-b4app"
  static let marketing = "p-marketing"
  static let docs = "p-docs"
  static let base = 1_793_000_000.0

  static func stamp(_ minute: Int) -> String {
    Timestamp.string(from: Date(timeIntervalSince1970: base + Double(minute) * 60))
  }

  static func thread(
    _ id: String, _ title: String, environment: String?, pinned: Bool = false, connection: String = "c1",
    turn: String? = nil, status: TurnStatus? = nil, outcome: TurnOutcome? = nil, read: String? = nil,
    pending: Int = 0, at: Int
  ) -> ConversationThread {
    ConversationThread(
      id: id, connectionId: connection, nativeThreadId: "n-\(id)", title: title, pinned: pinned,
      createdAt: stamp(0), updatedAt: stamp(0), environmentId: environment, readTurnId: read,
      activity: ThreadActivity(
        latestTurnId: turn, latestTurnStatus: status, latestTurnOutcome: outcome, pendingRequests: pending,
        lastActivityAt: stamp(at)))
  }

  static let threads: [ConversationThread] = [
    thread(
      "pinned", "Release checklist", environment: b4app, pinned: true, turn: "t1", status: .running, at: 58),
    thread(
      "asks", "Approve the migration run", environment: b4app, turn: "t2", status: .waitingForUser,
      pending: 1,
      at: 55),
    thread(
      "unread", "Hub retention question", environment: b4app, turn: "t3", status: .terminal,
      outcome: .completed,
      at: 57),
    thread(
      "failed", "Flaky test triage", environment: b4app, turn: "t4", status: .terminal, outcome: .failed,
      at: 40),
    thread(
      "quiet", "Mirror outbox review", environment: b4app, turn: "t5", status: .terminal, outcome: .completed,
      read: "t5", at: 30),
    thread(
      "busy", "Pricing page research", environment: marketing, connection: "c2", turn: "t6", status: .running,
      at: 50),
    thread(
      "copy", "Landing copy pass", environment: marketing, connection: "c2", turn: "t7", status: .terminal,
      outcome: .completed, read: "t7", at: 20),
    thread(
      "loose", "Scratch: regex help", environment: nil, turn: "t8", status: .terminal, outcome: .completed,
      read: "t8", at: 10),
  ]

  /// A thread waiting on an approval; not in `threads`, whose counts other tests rely on.
  static let approving: ConversationThread = {
    var approving = thread(
      "approving", "Approve the deploy", environment: b4app, turn: "t9", status: .waitingForUser, pending: 1,
      at: 56)
    approving.activity?.pendingApprovals = 1
    return approving
  }()

  static let environments: [WorkEnvironment] = [
    WorkEnvironment(
      id: b4app, name: "",
      folders: [EnvironmentFolder(id: "f1", environmentId: b4app, path: "/Users/brian/repos/b4app")]),
    WorkEnvironment(id: marketing, name: "Marketing site", manual: true),
    WorkEnvironment(id: docs, name: "Docs", manual: true),
  ]

  /// The fixture's model; `extra` threads join the fixture's own.
  static func model(
    _ transport: ScriptedTransport = ScriptedTransport(), extra: [ConversationThread] = []
  ) async throws -> WorkspaceModel {
    transport.set(
      connections: [
        Connection(id: "c1", kind: .codex, label: "Codex", target: "codex", status: .ready),
        Connection(id: "c2", kind: .claude, label: "Claude Code", target: "claude", status: .ready),
      ], threads: threads + extra, environments: environments)
    let model = WorkspaceModel(transportProvider: { transport })
    let now = Date(timeIntervalSince1970: base + 60 * 60)
    model.now = { now }
    model.connect()
    // Environments load with the snapshot, before the link turns ready.
    let link = await model.settledLink()
    try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
    try #require(model.environments.count == 3)
    return model
  }
}

/// A column of cards, each given its content and refusal, the first at the hold of its edge and the
/// others at rest, with the list's spacing between cards.
private struct CardsColumn: View {
  let model: WorkspaceModel
  let cards: [(ConversationThread, CardContent, ControlState?)]
  @Environment(\.colorScheme) private var colorScheme

  private var hold: CalloutEdgeFrame {
    CalloutEdgeFrame(offset: 0, lit: 1, spread: 1, light: 0, head: 0)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: SidebarMetrics.mac.cardGap) {
      ForEach(Array(cards.enumerated()), id: \.offset) { index, card in
        SidebarCard(
          model: model, thread: card.0, project: nil, content: card.1, refusal: card.2,
          edge: index == 0 || Attention.state(of: card.0) == .failed ? hold : .rest
        )
        .zIndex(SidebarList.order(index))
      }
      Spacer(minLength: 0)
    }
    .padding(.top, LLA.Space.s)
    .padding(.horizontal, SidebarRow.sidebarPadding)
    .frame(width: LLA.Metrics.sidebarWidth, alignment: .leading)
  }
}

/// A column of popovers on the detail's background, each with its arrow where a row's centre puts it.
private struct PopoversColumn: View {
  let model: WorkspaceModel
  let threads: [ConversationThread]

  var body: some View {
    VStack(alignment: .leading, spacing: 28) {
      ForEach(threads) { thread in
        SidebarPopover(model: model, thread: thread, answersHeld: false, holdInterval: 0, close: {})
          .overlay(alignment: .topLeading) {
            PopoverArrow().offset(
              x: -PopoverChrome.arrowSide / 2,
              y: PopoverPlacement.rise + (SidebarRow.height - PopoverChrome.arrowSide) / 2)
          }
      }
    }
    .padding(28)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(LLA.Color.bg)
  }
}

/// New thread and view options with the space under them, as the Mac's sidebar has them over its tiles.
private struct MacSidebarActions: View {
  let model: WorkspaceModel

  var body: some View {
    #if os(macOS)
      SidebarActions(model: model).padding(.bottom, SidebarMetrics.mac.actionsGap)
    #endif
  }
}

/// One column of the thread list as the capture draws it, at the environment's `sidebarMetrics`: on the
/// Mac New thread and view options, then the tiles, then the layout's items with the spacing the list gives
/// them, each card with the model's content for its thread, the first at the hold of its edge and the
/// others at rest. The Mac's is as wide as its sidebar, the phone's as an iPhone.
private struct ShapeColumn: View {
  let model: WorkspaceModel
  let layout: SidebarLayout
  let filter: SidebarFilter?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.sidebarMetrics) private var metrics

  private var hold: CalloutEdgeFrame {
    CalloutEdgeFrame(offset: 0, lit: 1, spread: 1, light: 0, head: 0)
  }

  var body: some View {
    let items = layout.items
    let isMac = metrics == .mac
    let firstCard = items.first { if case .card = $0 { true } else { false } }?.id
    VStack(alignment: .leading, spacing: 0) {
      if isMac { MacSidebarActions(model: model) }
      SidebarTiles(counts: layout.counts, filter: .constant(filter))
        .padding(.top, isMac ? 0 : LLA.Space.s)
        .padding(.bottom, metrics.tilesGap)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(items.enumerated()), id: \.element.identity) { index, item in
          view(item, holds: item.id == firstCard)
            .padding(
              .top,
              SidebarList.space(above: item, after: index > 0 ? items[index - 1] : nil, metrics: metrics)
            )
            .zIndex(SidebarList.order(index))
        }
      }
      .padding(.horizontal, isMac ? SidebarRow.sidebarPadding : 0)
      Spacer(minLength: 0)
    }
    .frame(width: isMac ? LLA.Metrics.sidebarWidth : 390, alignment: .leading)
  }

  @ViewBuilder private func view(_ item: SidebarLayout.Item, holds: Bool) -> some View {
    switch item {
    case .card(let thread, let project):
      SidebarCard(
        model: model, thread: thread, project: project, content: model.cardContent(for: thread),
        edge: holds || Attention.state(of: thread) == .failed ? hold : .rest)
    case .row(let thread, _):
      SidebarRow(model: model, thread: thread)
    case .gap(_, let height):
      Color.clear.frame(height: height)
    case .heading(let group, let isCollapsed, let rollup):
      EnvironmentHeading(model: model, group: group, isCollapsed: isCollapsed, rollup: rollup) {}
    case .empty(let text):
      Text(text).font(LLAFont.sans(12, relativeTo: .caption)).foregroundStyle(LLA.Color.subtle)
    }
  }
}
