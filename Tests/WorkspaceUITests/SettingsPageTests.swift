import Foundation
import Testing

@testable import WorkspaceUI

@Suite @MainActor struct SettingsPageTests {
  @Test func settingsHasNoDisplayPage() {
    #if os(macOS)
      #expect(SettingsPage.allCases == [.account, .connections, .servers, .remoteAccess, .diagnostics])
    #else
      #expect(SettingsPage.allCases == [.account, .connections, .servers, .diagnostics])
    #endif
    #expect(SettingsPage(rawValue: "display") == nil)
  }
}
