import ArgumentParser
import Testing
import WorkspaceProtocol

@testable import AgentWorkspaceCLI

struct HostedMacCommandsTests {
  @Test func refusesURLsAndCodesInArgumentsAndRequiresSyncConsent() throws {
    let consent = "--confirm-conversation-sync"
    for invalid in [[], [consent, "BCDF2345"], ["--code", "BCDF2345"], [consent, "https://hub.b4.run"]] {
      #expect(throws: (any Error).self) { try HubCommand.HostedJoin.parse(invalid) }
    }
    #expect(try HubCommand.HostedJoin.parse([consent]).confirmConversationSync)
    #expect(HubURL.hostedInvite(" bcdf2345\n") == "BCDF2345")
    for invalid in ["", "ABCDEFGH", "BCDF-2345", "b4s_1234", "BCDF2345\nBCDF6789"] {
      #expect(HubURL.hostedInvite(invalid) == nil)
    }
  }
}
