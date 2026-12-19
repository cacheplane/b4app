import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The Mac's right panel: its stored per-window state, the window minimum it asks for, its one pane,
/// and the palette command that opens it.
@Suite struct InspectorStateTests {
  private func stored(_ json: String) -> InMemoryPreferences {
    let preferences = InMemoryPreferences()
    preferences.set(Data(json.utf8), forKey: InspectorState.key)
    return preferences
  }

  @Test func theStateDefaultsClosedOnTasksAt300() {
    #expect(
      InspectorState.load(from: InMemoryPreferences())
        == InspectorState(isOpen: false, paneId: "tasks", width: 300))
  }

  @Test func theStateRoundTrips() {
    let preferences = InMemoryPreferences()
    let state = InspectorState(isOpen: true, paneId: "tasks", width: 380)
    state.save(to: preferences)
    #expect(InspectorState.load(from: preferences) == state)
  }

  @Test func aStoredWidthOutsideTheRangeIsClamped() {
    let wide = stored(#"{"isOpen":true,"paneId":"tasks","width":9000}"#)
    #expect(InspectorState.load(from: wide).width == 420)
    let narrow = stored(#"{"isOpen":true,"paneId":"tasks","width":10}"#)
    #expect(InspectorState.load(from: narrow).width == 260)
    #expect(InspectorState.clamp(.nan) == 300)
  }

  @Test func anUnknownStoredPaneFallsBackToTasks() {
    let browser = stored(#"{"isOpen":true,"paneId":"browser","width":300}"#)
    let state = InspectorState.load(from: browser)
    #expect(state.paneId == "tasks")
    #expect(state.isOpen)
  }

  @Test func unreadableStoredDataIsTheDefault() {
    #expect(InspectorState.load(from: stored("x")) == InspectorState())
  }

  @Test func theWindowMinimumGrowsOnlyWhileOpen() {
    #expect(InspectorState.minimumWindowWidth(isOpen: false, width: 420) == 900)
    // 240 + 8 + 480 + the panel + 1: the split view's 8 pt gap after the sidebar counts, or the
    // content is wider than the window and the toolbar drops the sidebar's buttons.
    #expect(InspectorState.minimumWindowWidth(isOpen: true, width: 300) == 1_029)
    #expect(InspectorState.minimumWindowWidth(isOpen: true, width: 260) == 989)
    #expect(InspectorState.minimumWindowWidth(isOpen: true, width: 420) == 1_149)
  }
}

@Suite(.serialized) @MainActor struct InspectorTests {
  @Test func oneRegisteredPaneNamedTasks() {
    #expect(InspectorPanes.all.map(\.id) == ["tasks"])
    #expect(InspectorPanes.all.first?.title == "Background")
    #expect(InspectorPanes.all.first?.systemImage == "play.circle")
  }

  @Test func theTasksPanesDetailIsTheRunningCount() async throws {
    var thread = PhoneFixture.thread()
    thread.activity?.runningTasks = 2
    let transport = PhoneFixture.transport(threads: [thread])
    let model = try await PhoneFixture.model(transport, clock: TestClock())
    let pane = TasksPane()
    #expect(pane.isAvailable(model: model, thread: nil))
    #expect(pane.detail(model: model, thread: thread) == "2 running")
    thread.activity?.runningTasks = 0
    #expect(pane.detail(model: model, thread: thread) == nil)
    #expect(pane.detail(model: model, thread: nil) == nil)
    await model.disconnect()
  }

  @Test func showBackgroundCountsEachRequest() {
    let model = WorkspaceModel(transportProvider: { throw WorkspaceError(.endpointUnavailable, "offline") })
    #expect(model.backgroundRequest == nil)
    model.showBackground(threadId: "t1")
    #expect(model.backgroundRequest == BackgroundRequest(threadId: "t1", serial: 1))
    model.showBackground(threadId: "t1")
    #expect(model.backgroundRequest == BackgroundRequest(threadId: "t1", serial: 2))
  }

  @Test func thePaletteCommandAsksForThePanel() async throws {
    let transport = PhoneFixture.transport()
    let model = try await PhoneFixture.model(transport, clock: TestClock())
    let definition = CommandCatalog.definition(.threadBackground)
    #expect(definition.title == "Show Background Tasks")
    #expect(definition.symbol == "sidebar.trailing")
    #expect(definition.aliases == ["background", "tasks", "dev server", "terminals", "inspector"])
    #expect(model.commands(for: .thread("t1")).contains(.threadBackground))
    #expect(model.availability(of: .threadBackground, target: .thread("t1")) == .available)
    let outcome = await model.run(.threadBackground, target: .thread("t1"))
    #expect(outcome == .completed("Background shown"))
    #expect(model.backgroundRequest?.threadId == "t1")
    #expect(model.availability(of: .threadBackground, target: .thread("gone")).reason != nil)
    await model.disconnect()
  }

  /// The panel follows the selection, so the command on a thread that is not selected (a search
  /// result) opens that thread first, as "Open thread" does, and asks for its panel.
  @Test func thePaletteCommandOpensAThreadThatIsNotSelected() async throws {
    let transport = PhoneFixture.transport(threads: [PhoneFixture.thread("t1"), PhoneFixture.thread("t2")])
    let model = try await PhoneFixture.model(transport, clock: TestClock())
    try #require(model.selectedThreadId == "t1")
    let column = model.detailRequest
    #expect(await model.run(.threadBackground, target: .thread("t1")) == .completed("Background shown"))
    #expect(model.selectedThreadId == "t1" && model.detailRequest == column)
    #expect(await model.run(.threadBackground, target: .thread("t2")) == .completed("Background shown"))
    #expect(model.selectedThreadId == "t2")
    #expect(model.detailRequest == column + 1)
    #expect(model.backgroundRequest == BackgroundRequest(threadId: "t2", serial: 2))
    try await waitUntil("t2 open") { model.detail?.thread.id == "t2" }
    await model.disconnect()
  }
}

#if os(macOS)
  @Suite @MainActor struct InspectorButtonTests {
    @Test func theButtonSpeaksTheBadgeAndItsHelpFollowsThePanel() {
      #expect(InspectorButton.glyph == "sidebar.trailing")
      #expect(TaskBadge.running(2).accessibilityValue == "2 running")
      #expect(TaskBadge.failed.accessibilityValue == "A task failed")
      #expect(TaskBadge.plain.accessibilityValue == nil)
      #expect(InspectorButton.help(isOpen: false) == "Show Background")
      #expect(InspectorButton.help(isOpen: true) == "Hide Background")
    }
  }
#endif

#if os(macOS)
  import AppKit

  /// The palette's "Show Background Tasks" opens the panel in the window it was run over: the key
  /// window, or the window the key palette panel hangs from; never another window.
  @Suite @MainActor struct BackgroundRequestWindowTests {
    private func window() -> NSWindow {
      NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered,
        defer: true)
    }

    @Test func theKeyWindowTakesIt() {
      let front = window()
      #expect(BackgroundRequestWindow.takes(front, keyWindow: front))
    }

    @Test func theWindowUnderTheKeyPaletteTakesIt() {
      let front = window()
      let other = window()
      let palette = PalettePanel(
        contentRect: CGRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.borderless],
        backing: .buffered, defer: true)
      front.addChildWindow(palette, ordered: .above)
      defer { front.removeChildWindow(palette) }
      #expect(BackgroundRequestWindow.takes(front, keyWindow: palette))
      #expect(!BackgroundRequestWindow.takes(other, keyWindow: palette))
    }

    @Test func noWindowOrNoKeyWindowTakesNothing() {
      let front = window()
      #expect(!BackgroundRequestWindow.takes(front, keyWindow: window()))
      #expect(!BackgroundRequestWindow.takes(front, keyWindow: nil))
      #expect(!BackgroundRequestWindow.takes(nil, keyWindow: front))
    }
  }
#endif
