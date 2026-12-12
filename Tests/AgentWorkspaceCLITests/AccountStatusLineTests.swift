import Testing
import WorkspaceProtocol

@testable import AgentWorkspaceCLI

/// `account status` says why the Mac is signed out, as the sign-in screen does (D-280).
@Suite struct AccountStatusLineTests {
  @Test func eachReasonHasItsLine() {
    func describe(_ kind: SignOutReason.Kind) -> String {
      AccountCommand.describe(
        AccountStatus.Result(state: .signedOut, reason: SignOutReason(kind: kind, orgName: "Ann's Org")))
    }
    #expect(describe(.rejectedByHub) == "signed out\nThis Mac was signed out of Ann's Org.")
    #expect(
      describe(.storeTooNew).contains(
        "A newer version of Agent Workspace updated this Mac's data for Ann's Org."))
    #expect(describe(.storeUnavailable).contains("This Mac couldn't open its data for Ann's Org."))
    #expect(AccountCommand.describe(AccountStatus.Result(state: .signedOut)) == "signed out")
  }
}
