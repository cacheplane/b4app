import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The buttons of the Mac window's top rows: view options and new thread are icon buttons over the
/// sidebar, not rows in it. Where they go while the sidebar is hidden is `MacShellTests`'.
@Suite @MainActor struct MacTopBarTests {
  @Test func sidebarBarIsViewOptionsThenNewThread() {
    let bar = TopBarButton.sidebar
    #expect(bar == [.viewOptions, .newThread])
    #expect(bar.map(\.systemImage) == ["line.3.horizontal.decrease", "square.and.pencil"])
    #expect(bar.map(\.identifier) == ["view-options", "new-thread-toolbar"])
    // New thread in ink; view options muted.
    #expect(bar.map(\.isInk) == [false, true])
  }

  /// ⌘K and ⌘N are the app's File menu commands (one declaration each, reachable with the sidebar
  /// hidden and over the palette or the composer); new thread names its own in its help.
  @Test func shortcutsAreCommandKAndCommandN() {
    #expect(CommandCatalog.definition(.find).shortcut == KeyboardShortcut("k"))
    #expect(TopBarButton.newThread.shortcut == KeyboardShortcut("n"))
    #expect(TopBarButton.viewOptions.shortcut == nil)
    #expect(TopBarButton.newThread.help(entryReason: nil) == "New thread (\u{2318}N)")
  }

  /// An active filter (a connection, or archived threads shown) fills the view-options symbol and draws
  /// it in ink; without one it is the plain symbol, muted. New thread does not change.
  @Test func viewOptionsShowsAnActiveFilter() {
    let plain = TopBarButton.viewOptions.face(filtered: false)
    #expect(plain.systemImage == "line.3.horizontal.decrease")
    #expect(!plain.isInk)
    let filtered = TopBarButton.viewOptions.face(filtered: true)
    #expect(filtered.systemImage == "line.3.horizontal.decrease.circle.fill")
    #expect(filtered.isInk)
    for on in [false, true] {
      let button = TopBarButton.newThread
      #expect(button.face(filtered: on).systemImage == button.systemImage)
      #expect(button.face(filtered: on).isInk == button.isInk)
    }
    #expect(TopBarButton.side == 28)
  }

  /// C1: the buttons speak their titles, never their symbols' own descriptions. The view-options
  /// symbol's is "filter" (both the plain and the filled one), which VoiceOver read once a thread was
  /// open; the label is now chosen here and set on the symbol itself.
  @Test func viewOptionsAlwaysSpeaksViewOptions() {
    #expect(TopBarButton.viewOptions.accessibilityLabel == "View options")
    #expect(TopBarButton.newThread.accessibilityLabel == "New thread")
    // Whichever face view options shows, the label is the same; the faces' symbols differ.
    #expect(
      TopBarButton.viewOptions.face(filtered: true).systemImage
        != TopBarButton.viewOptions.face(filtered: false).systemImage)
  }

  /// C4: the Mac's view options list every environment by name, ignoring case, then id; none, no submenu.
  @Test func theEnvironmentsSubmenuListsEveryEnvironmentByName() {
    let environments = [
      WorkEnvironment(id: "pz", name: "zulu"),
      WorkEnvironment(id: "pb", name: "alpha"),
      WorkEnvironment(id: "pa", name: "Alpha"),
      WorkEnvironment(id: "pm", name: "Mike"),
    ]
    #expect(ViewOptions.environments(environments).map(\.id) == ["pa", "pb", "pm", "pz"])
    #expect(ViewOptions.environments([]).isEmpty)
  }

  @Test func theModelSaysWhenViewOptionsFilter() async throws {
    let model = try await ListFixture.model()
    #expect(!model.viewOptionsFiltered)
    model.connectionFilter = try #require(model.connections.first?.id)
    #expect(model.viewOptionsFiltered)
    model.connectionFilter = nil
    #expect(!model.viewOptionsFiltered)
  }

  @Test func newThreadIsOffWithTheEntryReasonAsItsHelp() async throws {
    let blocked = WorkspaceModel(transportProvider: { throw WorkspaceError(.endpointUnavailable, "offline") })
    let reason = try #require(blocked.newThreadEntryReason)
    #expect(!TopBarButton.newThread.isEnabled(entryReason: reason))
    #expect(TopBarButton.newThread.help(entryReason: reason) == reason)

    let ready = try await ListFixture.model()
    #expect(ready.newThreadEntryReason == nil)
    #expect(TopBarButton.newThread.isEnabled(entryReason: ready.newThreadEntryReason))
    // View options stays on: every thread is still browsable.
    #expect(TopBarButton.viewOptions.isEnabled(entryReason: reason))
  }
}
