import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// Settings has no Display page; and the view-options menu's three ways of drawing the threads that
/// do not need the owner (the phone's; the Mac's menu leaves them out, `SidebarViewsTests`).
@Suite @MainActor struct QuietRowsTests {
  @Test func settingsHasNoDisplayPage() {
    #if os(macOS)
      #expect(SettingsPage.allCases == [.account, .connections, .servers, .remoteAccess, .diagnostics])
    #else
      #expect(SettingsPage.allCases == [.account, .connections, .servers, .diagnostics])
    #endif
    #expect(SettingsPage(rawValue: "display") == nil)
  }

  @Test func theMenuOffersShownCollapsedHidden() {
    #expect(ViewOptions.quietThreads == [.shown, .collapsed, .hidden])
    #expect(ViewOptions.quietThreads.map(ViewOptions.title) == ["Shown", "Collapsed", "Hidden"])
    #expect(ViewOptions.quietThreadsTitle == "Threads that don\u{2019}t need you")
  }
}
