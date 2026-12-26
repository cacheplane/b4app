#if os(macOS)
  import Foundation
  import Testing

  @testable import WorkspaceUI

  /// One Mac window's side state: what is stored for the sidebar and the panel, and which side gives way
  /// in a window too narrow for both.
  @Suite @MainActor struct ChromeStateTests {
    private func stored(sidebar: String? = nil, inspector: String? = nil) -> InMemoryPreferences {
      let preferences = InMemoryPreferences()
      preferences.set(sidebar.map { Data($0.utf8) }, forKey: SidebarState.key)
      preferences.set(inspector.map { Data($0.utf8) }, forKey: InspectorState.key)
      return preferences
    }

    private func shown(_ chrome: ChromeState, at width: CGFloat) -> [Bool] {
      let columns = WindowColumns.resolve(chrome.input(width: width))
      return [columns.left != nil, columns.right != nil]
    }

    @Test func aNewWindowStartsWithTheSidebarOpenAt240AndThePanelAsStored() {
      let fresh = ChromeState(preferences: InMemoryPreferences())
      #expect(fresh.sidebar == SidebarState(isOpen: true, width: 240))
      #expect(fresh.inspector == InspectorState())
      #expect(fresh.narrowPick == .left)

      let preferences = stored(inspector: #"{"isOpen":true,"paneId":"tasks","width":380}"#)
      let chrome = ChromeState(preferences: preferences)
      #expect(chrome.sidebar == SidebarState(isOpen: true, width: 240))
      #expect(chrome.inspector == InspectorState(isOpen: true, paneId: "tasks", width: 380))
      #expect(
        chrome.input(width: 1_300)
          == WindowColumns.Input(
            width: 1_300, wantsLeft: true, wantsRight: true, leftWidth: 240, rightWidth: 380,
            narrowPick: .left))
    }

    @Test func storedWidthsOutOfRangeOrNotANumberAreClamped() {
      let wide = ChromeState(
        preferences: stored(
          sidebar: #"{"isOpen":true,"width":900}"#,
          inspector: #"{"isOpen":true,"paneId":"tasks","width":100}"#))
      #expect(wide.sidebar.width == 400)
      #expect(wide.inspector.width == 260)
      let narrow = stored(sidebar: #"{"isOpen":false,"width":10}"#)
      #expect(SidebarState.load(from: narrow) == SidebarState(isOpen: false, width: 220))
      // JSON has no NaN, so a stored one is unreadable; a dragged one is the default width.
      let notANumber = stored(sidebar: #"{"isOpen":true,"width":NaN}"#)
      #expect(SidebarState.load(from: notANumber).width == 240)
      wide.setWidth(.nan, of: .left)
      wide.setWidth(.nan, of: .right)
      #expect(wide.sidebar.width == 240)
      #expect(wide.inspector.width == 300)
    }

    @Test func unreadableStoredStateFallsBackToTheDefault() {
      let chrome = ChromeState(preferences: stored(sidebar: "x", inspector: "x"))
      #expect(chrome.sidebar == SidebarState())
      #expect(chrome.inspector == InspectorState())
    }

    @Test func openingTheRightInANarrowWindowDisplacesTheLeft() {
      let chrome = ChromeState(preferences: InMemoryPreferences())
      chrome.toggle(.right, windowWidth: 800)
      #expect(shown(chrome, at: 800) == [false, true])
      #expect(chrome.sidebar.isOpen)
      #expect(chrome.inspector.isOpen)
      #expect(chrome.narrowPick == .right)
    }

    @Test func closingTheRightThenBringsTheLeftBack() {
      let chrome = ChromeState(preferences: InMemoryPreferences())
      chrome.toggle(.right, windowWidth: 800)
      chrome.toggle(.right, windowWidth: 800)
      #expect(!chrome.inspector.isOpen)
      #expect(shown(chrome, at: 800) == [true, false])
    }

    @Test func wideningPutsThePickBackToTheLeft() {
      let chrome = ChromeState(preferences: InMemoryPreferences())
      chrome.toggle(.right, windowWidth: 800)
      // One side shown keeps the pick.
      chrome.resolved(WindowColumns.resolve(chrome.input(width: 800)))
      #expect(chrome.narrowPick == .right)
      chrome.resolved(WindowColumns.resolve(chrome.input(width: 1_300)))
      #expect(chrome.narrowPick == .left)
      #expect(shown(chrome, at: 800) == [true, false])
    }

    @Test func togglingASideThatGaveWayOpensIt() {
      let preferences = stored(inspector: #"{"isOpen":true,"paneId":"tasks","width":300}"#)
      let chrome = ChromeState(preferences: preferences)
      #expect(shown(chrome, at: 800) == [true, false])
      chrome.toggle(.right, windowWidth: 800)
      #expect(chrome.inspector.isOpen)
      #expect(shown(chrome, at: 800) == [false, true])
      // And back: the sidebar gave way, so its toggle shows it.
      chrome.toggle(.left, windowWidth: 800)
      #expect(chrome.sidebar.isOpen)
      #expect(shown(chrome, at: 800) == [true, false])
    }

    @Test func openShowsASideAndNeverCloses() {
      let chrome = ChromeState(preferences: InMemoryPreferences())
      chrome.open(.right, windowWidth: 800)
      #expect(shown(chrome, at: 800) == [false, true])
      chrome.open(.right, windowWidth: 800)
      #expect(shown(chrome, at: 800) == [false, true])
      chrome.open(.left, windowWidth: 800)
      #expect(shown(chrome, at: 800) == [true, false])
    }

    @Test func everyChangeIsStoredAndANewStateReadsIt() {
      let preferences = InMemoryPreferences()
      let chrome = ChromeState(preferences: preferences)
      chrome.toggle(.right, windowWidth: 800)
      chrome.setWidth(900, of: .left)
      chrome.setWidth(350, of: .right)

      let next = ChromeState(preferences: preferences)
      #expect(next.sidebar == SidebarState(isOpen: true, width: 400))
      #expect(next.inspector == InspectorState(isOpen: true, paneId: "tasks", width: 350))
      #expect(next.narrowPick == .left)

      chrome.resetWidth(of: .left)
      chrome.resetWidth(of: .right)
      chrome.toggle(.left, windowWidth: 1_300)
      #expect(SidebarState.load(from: preferences) == SidebarState(isOpen: false, width: 240))
      #expect(InspectorState.load(from: preferences).width == 300)
    }
  }
#endif
