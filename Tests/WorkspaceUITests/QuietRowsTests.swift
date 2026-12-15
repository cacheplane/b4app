import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// Settings has no Display page; and the view-options menu's three ways of drawing the threads that
/// do not need the owner.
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

  /// Where the Mac draws tight rows: the lower list, the rows Collapsed's and Hidden's
  /// rows open, and the selected row kept out of the stow; never the top list or the archived rows ("By
  /// environment" draws its groups apart, at their own size).
  #if os(macOS)
    @Test func onlyTheQuietPlacesAreTight() {
      let tight: [ThreadListView.RowPlace] = [.lower, .collapsedOpened, .hiddenOpened, .selected]
      for place in ThreadListView.RowPlace.allCases {
        #expect(ThreadListView.tiny(place) == tight.contains(place), "\(place)")
      }
    }
  #endif
}
