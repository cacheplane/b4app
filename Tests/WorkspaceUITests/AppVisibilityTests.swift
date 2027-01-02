#if os(macOS)
  import AppKit
  import Testing

  @testable import WorkspaceUI

  /// Which windows make the app seen, and when that is read. The windows are stand-ins that say themselves
  /// what AppKit would of them; what AppKit says of a real one, and when, only the app on a Mac can show.
  @Suite(.serialized) @MainActor struct AppVisibilityTests {
    private final class StandIn: NSWindow {
      var isOnScreen = true
      var isCovered = false
      override var isVisible: Bool { isOnScreen }
      override var occlusionState: NSWindow.OcclusionState { isCovered ? [] : [.visible] }
    }

    private final class App {
      var windows: [NSWindow] = []
      /// How often the windows were looked through.
      var reads = 0
      var reports: [Bool] = []
      let center = NotificationCenter()

      func post(_ name: Notification.Name) { center.post(name: name, object: nil) }

      func visibility() -> AppVisibility {
        AppVisibility(
          windows: {
            self.reads += 1
            ConditionNudge.post()
            return self.windows
          }, center: center,
          report: {
            self.reports.append($0)
            ConditionNudge.post()
          })
      }
    }

    private func window(_ style: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]) -> StandIn {
      let window = StandIn(contentRect: .zero, styleMask: style, backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      return window
    }

    private let occlusion = NSWindow.didChangeOcclusionStateNotification

    /// The menu bar's item is seen whenever the menu bar is, and so `NSApp.occlusionState` is.
    @Test func aStatusItemAloneIsNotTheApp() {
      let app = App()
      app.windows = [window(.borderless)]
      let visibility = app.visibility()
      #expect(app.reports == [false])
      app.post(occlusion)
      #expect(app.reports == [false])

      let workspace = window()
      app.windows.append(workspace)
      app.post(occlusion)
      #expect(app.reports == [false, true])
      workspace.isCovered = true  // by other windows, or on another Space
      app.post(occlusion)
      #expect(app.reports == [false, true, false])
      withExtendedLifetime(visibility) {}
    }

    /// Settings alone is the app too, and one window seen is enough.
    @Test func anyTitledWindowIsTheApp() {
      let app = App()
      let (workspace, settings) = (window(), window([.titled, .resizable]))
      app.windows = [workspace, settings]
      let visibility = app.visibility()
      #expect(app.reports == [true])
      for name in [NSWindow.didMiniaturizeNotification, occlusion] {
        workspace.isOnScreen = false
        app.post(name)
        #expect(app.reports == [true])
      }
      settings.isOnScreen = false
      app.post(NSApplication.didHideNotification)
      #expect(app.reports == [true, false])
      withExtendedLifetime(visibility) {}
    }

    /// A window says that it will close while it is still there.
    @Test func aWindowThatClosedIsNotSeen() async throws {
      let app = App()
      let workspace = window()
      app.windows = [workspace]
      let visibility = app.visibility()
      try await waitUntil("the second look of the launch") { app.reads == 2 }
      app.post(NSWindow.willCloseNotification)
      #expect(app.reports == [true])
      workspace.isOnScreen = false
      try await waitUntil("the window is gone") { app.reports == [true, false] }
      withExtendedLifetime(visibility) {}
    }

    /// At launch there is no window, and the first may come with no change of its occlusion state.
    @Test func aWindowThatCameUnannouncedIsSeenAtTheNextEvent() async throws {
      let app = App()
      let visibility = app.visibility()
      #expect(app.reports == [false])
      try await waitUntil("the second look of the launch") { app.reads == 2 }
      app.windows = [window()]
      app.post(NSApplication.didUpdateNotification)
      #expect(app.reports == [false, true])
      // While one is seen, an event looks through nothing.
      let reads = app.reads
      app.post(NSApplication.didUpdateNotification)
      #expect(app.reads == reads)
      withExtendedLifetime(visibility) {}
    }

    /// The meter's half: what runs when the app is no longer seen is interrupted, and starting the meter
    /// before a window is seen starts it with the first.
    @Test func theRecorderFollowsTheWindows() {
      let app = App()
      let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: TestClock())
      let visibility = AppVisibility(windows: { app.windows }, center: app.center) { recorder.isSeen = $0 }
      #expect(!recorder.isSeen)
      let workspace = window()
      app.windows = [window(.borderless), workspace]
      app.post(occlusion)
      #expect(recorder.isSeen)
      _ = recorder.openPressed(threadId: "t1")
      #expect(recorder.runningOpen?.record.interrupted == false)
      workspace.isOnScreen = false
      app.post(occlusion)
      #expect(!recorder.isSeen && recorder.runningOpen?.record.interrupted == true)
      withExtendedLifetime(visibility) {}
    }
  }
#endif
