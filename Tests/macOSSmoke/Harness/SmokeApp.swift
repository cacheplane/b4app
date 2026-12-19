import AppKit
import NIOTransport
import SwiftUI
import WorkspaceProtocol
import WorkspaceUI

@main struct SmokeApp: App {
  @NSApplicationDelegateAdaptor private var delegate: SmokeDelegate
  @State private var model: WorkspaceModel
  private let size: CGSize
  private let dark: Bool

  init() {
    let env = ProcessInfo.processInfo.environment
    let socket = env["SMOKE_SOCKET"] ?? ""
    let asked = CGSize(
      width: Double(env["SMOKE_WIDTH"] ?? "") ?? 900,
      height: Double(env["SMOKE_HEIGHT"] ?? "") ?? 600)
    // Never smaller than the shipped app's window can be: SwiftUI holds the window at the minimum,
    // and `WindowSetup` setting it back to a smaller size on every layout loops until AppKit throws
    // ("needing another Update Constraints in Window pass").
    let minimum = LLA.Metrics.minimumWindow
    size = CGSize(width: max(asked.width, minimum.width), height: max(asked.height, minimum.height))
    if size != asked {
      FileHandle.standardError.write(
        Data(
          "SMOKE_WIDTH/SMOKE_HEIGHT \(Int(asked.width))×\(Int(asked.height)) is below the app's minimum window; using \(Int(size.width))×\(Int(size.height)).\n"
            .utf8))
    }
    dark = env["SMOKE_DARK"] == "1"
    let transport: WorkspaceModel.TransportProvider = {
      guard socket.hasPrefix("/tmp/b4smk-"), socket.hasSuffix("/rt/coordinator.sock") else {
        throw WorkspaceError(.protocolInvalid, "Missing explicit smoke fixture socket.")
      }
      return try await UnixSocketTransport.connect(path: socket)
    }
    let model = WorkspaceModel(transportProvider: transport)
    model.sideTransportProvider = transport
    model.preferences = InMemoryPreferences()
    SmokeDelegate.model = model
    _model = State(initialValue: model)
  }

  var body: some Scene {
    WindowGroup {
      // The root view sets the window's minimum itself (900 by 600, wider while the right panel is
      // open), as in the shipped app; an outer frame here held it at 900 and hid the panel's minimum.
      WorkspaceRootView(model: model)
        .preferredColorScheme(dark ? .dark : .light)
        .background(
          WindowSetup(
            size: size, socket: ProcessInfo.processInfo.environment["SMOKE_SOCKET"] ?? "",
            holdsSize: ProcessInfo.processInfo.environment["SMOKE_HOLD_SIZE"] != "0"
          )
          .allowsHitTesting(false))
    }
    .defaultSize(width: size.width, height: size.height)
    .restorationBehavior(.disabled)
    .defaultLaunchBehavior(.presented)
    .commands {
      // The shipped app's File menu (`B4AppMac`) declares Find and Commands from the catalog, with
      // its shortcuts. New Window stays: the journeys open one when macOS restores none.
      CommandGroup(after: .newItem) {
        ForEach([CommandID.find, .commands, .importSession], id: \.self) { id in
          let command = CommandCatalog.definition(id)
          Button("\(command.title)\u{2026}") {
            Task { _ = await model.run(id, target: .workspace) }
          }
          .keyboardShortcut(command.shortcut)
        }
      }
      CommandMenu("Fixture") {
        Button("Show read observer") { ReadObserver.show(model) }
          .keyboardShortcut("o", modifiers: [.command, .option])
        Button("Render recovery reference") {
          RecoveryReference.show(socket: ProcessInfo.processInfo.environment["SMOKE_SOCKET"] ?? "")
        }
        .keyboardShortcut("r", modifiers: [.command, .option])
      }
    }
  }
}

/// Take the key window without switching threads. The observer reads the real root view's
/// visibility and synced row. It never sets either of them.
private struct ReadObserver: View {
  private static var window: NSWindow?
  let model: WorkspaceModel

  static func show(_ model: WorkspaceModel) {
    let panel = NSWindow(contentViewController: NSHostingController(rootView: ReadObserver(model: model)))
    panel.isReleasedWhenClosed = false
    panel.title = "Read observer"
    panel.center()
    panel.makeKeyAndOrderFront(nil)
    window = panel
  }

  var body: some View {
    let thread = model.detail?.thread
    let inactive = !model.isDetailOnScreen && thread?.id == "smoke-reading"
    let state = thread?.readTurnId == nil ? "unread" : "read"
    Text(inactive ? "Inactive: " + state : "Waiting for inactive detail")
      .accessibilityIdentifier(inactive ? "fixture.inactive." + state : "fixture.waiting")
      .frame(width: 300, height: 100)
  }
}

final class SmokeDelegate: NSObject, NSApplicationDelegate {
  static var model: WorkspaceModel?
  private var quitting = false
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !quitting else { return .terminateNow }
    quitting = true
    Task { @MainActor in
      await Self.model?.persistDraftNow()
      await Self.model?.disconnect()
      NSApp.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
}

/// Set content size explicitly: macOS window restoration must not weaken the compact journey.
private struct WindowSetup: NSViewRepresentable {
  let size: CGSize
  let socket: String
  /// Whether the window is put back to `size` after every layout. `SMOKE_HOLD_SIZE=0` sets it once,
  /// for a journey that watches the app widen its own window (the right panel's minimum).
  let holdsSize: Bool
  func makeNSView(context: Context) -> NSView { SetupView(size: size, socket: socket, holdsSize: holdsSize) }
  func updateNSView(_ nsView: NSView, context: Context) {}

  final class SetupView: NSView {
    let size: CGSize
    let socket: String
    let holdsSize: Bool
    private var adjustingSize = false
    /// Whether the window has been brought to `size` once.
    private var sized = false
    init(size: CGSize, socket: String, holdsSize: Bool) {
      self.size = size
      self.socket = socket
      self.holdsSize = holdsSize
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.setContentSize(size)
      window?.center()
      if let window {
        NotificationCenter.default.addObserver(
          self, selector: #selector(reportGeometry), name: NSWindow.didResizeNotification, object: window)
      }
      reportGeometry()
    }

    override func layout() {
      super.layout()
      reportGeometry()
    }

    @objc private func reportGeometry() {
      if let window, let screen = window.screen, socket.hasPrefix("/tmp/b4smk-"), !adjustingSize {
        let content = window.contentLayoutRect.size
        if holdsSize || !sized, abs(content.width - size.width) > 1 || abs(content.height - size.height) > 1 {
          // Full-size content windows count the toolbar in setContentSize; reserve it explicitly.
          adjustingSize = true
          var frame = window.frame
          frame.size.width += size.width - content.width
          frame.size.height += size.height - content.height
          window.setFrame(frame, display: true)
          adjustingSize = false
        }
        sized = true
        let actual = window.contentLayoutRect.size
        let geometry = [
          "contentWidth": actual.width, "contentHeight": actual.height,
          "frameWidth": window.frame.width, "frameHeight": window.frame.height,
          "screenWidth": screen.visibleFrame.width, "screenHeight": screen.visibleFrame.height,
          "windowFitsScreen": screen.visibleFrame.insetBy(dx: -1, dy: -1).contains(window.frame) ? 1 : 0,
        ]
        let url = URL(fileURLWithPath: socket).deletingLastPathComponent()
          .deletingLastPathComponent().appendingPathComponent("window.json")
        try? JSONEncoder().encode(geometry).write(to: url, options: .atomic)
      }
    }
  }
}
