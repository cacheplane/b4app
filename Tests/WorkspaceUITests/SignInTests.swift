import AuthenticationServices
import Foundation
import SwiftUI
import Synchronization
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

// MARK: - Fixtures

private let theAccount = AccountStatus.Account(
  id: "a1b2c3d4e5f60718", displayName: "Brian Love", orgName: "Brian's Org",
  hubURL: "https://hub.test.b4.run")
private let signedIn = AccountStatus.Result(state: .signedIn, account: theAccount)
private let signedOut = AccountStatus.Result(state: .signedOut)

private func onboarding(name: String) -> AccountStatus.Result {
  var account = theAccount
  account.displayName = name
  account.orgName = "My Org"
  return AccountStatus.Result(state: .needsOnboarding, account: account)
}

private let beta = SignInConfiguration(siteDomain: "test.b4.run", appleSignIn: true, badge: "Test hub")
private let prod = SignInConfiguration(siteDomain: "b4.run", appleSignIn: true, badge: nil)
private let local = SignInConfiguration(siteDomain: "local.b4.run", appleSignIn: false, badge: "Local hub")

private let assertionOptions: JSONValue = [
  "publicKey": ["challenge": "RRV2OiwiBN1y1E_3XWanjdAsGI1ZRVftjhQ7nNxaM5U", "rpId": "test.b4.run"]
]
private let registrationOptions: JSONValue = [
  "publicKey": [
    "challenge": "SaCNwlH3QwCt591RUpzizyufYVups0FttxAuD4EuN98",
    "rp": ["id": "test.b4.run", "name": "b4.run"],
    "user": ["id": "x1DZeP_JTHG6OCuGv4E2CQ", "name": "Agent Workspace account"],
  ]
]

private func begin(_ ceremonyId: String = "c1") throws -> ScriptedTransport.Reply {
  .result(
    try JSONValue(
      encoding: AccountPasskeyBegin.Result(
        ceremonyId: ceremonyId, authentication: assertionOptions, registration: registrationOptions)))
}

private func status(_ result: AccountStatus.Result) throws -> ScriptedTransport.Reply {
  .result(try JSONValue(encoding: result))
}

/// A connected model whose coordinator first answers `account.status` with `initial`.
@MainActor
private func connected(
  _ initial: AccountStatus.Result, transport: ScriptedTransport = ScriptedTransport(),
  configuration: SignInConfiguration = beta
) async throws -> WorkspaceModel {
  transport.script(.accountStatus, [try status(initial)])
  let model = WorkspaceModel(transportProvider: { transport })
  model.signInConfiguration = configuration
  model.connect()
  let link = await model.settledLink()
  try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
  return model
}

/// Stands in for the system passkey sheet: answers what the test sets and counts the calls.
@MainActor
private final class FakeCeremony: PasskeyCeremony {
  enum Outcome {
    case credential(JSONValue)
    case noCredential
    case cancel
    case failure(any Error)
  }

  var assertOutcome: Outcome = .credential(["id": "cred", "type": "public-key"])
  var registerOutcome: Outcome = .credential(["id": "new-cred", "type": "public-key"])
  private(set) var asserted: [JSONValue] = []
  private(set) var registered: [JSONValue] = []
  private(set) var reportedUnknown: [(relyingParty: String, credentialID: Data)] = []

  func reportUnknownCredential(relyingParty: String, credentialID: Data) async {
    reportedUnknown.append((relyingParty, credentialID))
  }

  func assert(_ options: JSONValue) async throws -> JSONValue? {
    asserted.append(options)
    return try Self.resolve(assertOutcome)
  }

  func register(_ options: JSONValue) async throws -> JSONValue {
    registered.append(options)
    guard let value = try Self.resolve(registerOutcome) else { throw SignInCanceled() }
    return value
  }

  private static func resolve(_ outcome: Outcome) throws -> JSONValue? {
    switch outcome {
    case .credential(let value): return value
    case .noCredential: return nil
    case .cancel: throw SignInCanceled()
    case .failure(let error): throw error
    }
  }
}

/// A coordinator that accepts the connection and never says hello.
private final class SilentTransport: WorkspaceTransport {
  let incoming = AsyncStream<Data> { _ in }
  func send(_ line: Data) async throws {}
  func close() async {}
}

private func thread(_ id: String, environment: String? = nil) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: id, pinned: false, archived: false,
    createdAt: "2026-11-01T10:00:00Z", updatedAt: "2026-11-01T10:00:00Z", environmentId: environment)
}

/// A model signed in as `theAccount` with thread `t1` open and text in its composer.
@MainActor
private func withOpenThread(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
  let open = thread("t1", environment: "p1")
  transport.set(threads: [open], environments: [WorkEnvironment(id: "p1", name: "Site")])
  transport.setRead(ThreadRead.Result(thread: open, turns: [], items: [], requests: []))
  let model = try await connected(signedIn, transport: transport)
  model.draftSaveDelay = .seconds(600)
  await model.openThread(id: "t1")
  try #require(model.detail?.thread.id == "t1")
  model.composerText = "half a thought"
  return model
}

/// Stands in for `ASWebAuthenticationSession`: returns the callback URL the test sets.
@MainActor
private final class FakeAppleSession: AppleCeremony {
  var callback: Result<URL, any Error> = .success(URL(string: "b4app-beta://auth?handoff=H-one-time")!)
  private(set) var opened: [(url: URL, callback: AppleWebCallback)] = []

  func webSignIn(url: URL, callback waitingFor: AppleWebCallback) async throws -> URL? {
    opened.append((url, waitingFor))
    return try callback.get()
  }

  func nativeSignIn(nonce: String) async throws -> AppleCredential? {
    Issue.record("The Mac never runs Apple's native sheet.")
    return nil
  }
}

// MARK: - Reading a screen

/// The sign-in and onboarding views draw from `SignInContent` and `OnboardingContent`, which give
/// every element the accessibility identifier the view sets; the tests read the screens through them.
extension Array where Element == ScreenElement {
  fileprivate func text(of id: String) -> String? { first { $0.id == id }?.text }
  fileprivate func has(_ id: String) -> Bool { contains { $0.id == id } }
  fileprivate func shows(_ text: String) -> Bool { contains { $0.text.contains(text) } }
}

@MainActor private func signInScreen(_ model: WorkspaceModel) -> [ScreenElement] {
  SignInContent(model: model).elements
}

@MainActor private func onboardingScreen(_ model: WorkspaceModel) -> [ScreenElement] {
  OnboardingContent(model: model).elements
}

// MARK: - Tests

@MainActor
@Suite(.serialized) struct SignInTests {
  // MARK: The root

  @Test func rootShowsSignInWhenSignedOut() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    #expect(model.accountState == .signedOut(reason: nil))
    #expect(model.rootScreen == .signIn)
    // Nothing from a store is read while nobody is signed in.
    #expect(transport.calls(.eventsSnapshot).isEmpty)
  }

  @Test func rejectedByHubNamesTheOrg() async throws {
    let rejected = AccountStatus.Result(state: .signedOut, reason: .rejectedByHub("Brian's Org"))
    let model = try await connected(rejected)
    #expect(model.accountState == .signedOut(reason: "This Mac was signed out of Brian's Org."))
    let tree = signInScreen(model)
    #expect(tree.shows("This Mac was signed out of Brian's Org."))
  }

  /// A start that could not open the account's data (D-280): the line names the fix.
  @Test func aStoreThatWouldNotOpenSaysWhatToDo() async throws {
    let tooNew = AccountStatus.Result(
      state: .signedOut, reason: SignOutReason(kind: .storeTooNew, orgName: "Brian's Org"))
    let newer = try await connected(tooNew)
    let newerLine =
      "A newer version of Agent Workspace updated this Mac's data for Brian's Org. Install that version to sign back in."
    #expect(newer.accountState == .signedOut(reason: newerLine))
    #expect(signInScreen(newer).shows(newerLine))

    let unavailable = AccountStatus.Result(
      state: .signedOut, reason: SignOutReason(kind: .storeUnavailable, orgName: "Brian's Org"))
    let model = try await connected(unavailable)
    let line = "This Mac couldn't open its data for Brian's Org. Sign in to try again."
    #expect(model.accountState == .signedOut(reason: line))
    #expect(signInScreen(model).shows(line))
  }

  @Test func rootShowsOnboardingWhenNeeded() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(onboarding(name: "Brian Love"), transport: transport)
    #expect(model.accountState == .needsOnboarding(prefillName: "Brian Love"))
    #expect(model.rootScreen == .onboarding)
    #expect(transport.calls(.eventsSnapshot).isEmpty)
    // A passkey sign-up has no name to offer: the field starts empty.
    let blank = try await connected(onboarding(name: ""))
    #expect(blank.accountState == .needsOnboarding(prefillName: nil))
  }

  @Test func rootShowsWorkspaceWhenSignedIn() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedIn, transport: transport)
    #expect(model.accountState == .signedIn)
    #expect(model.rootScreen == .workspace)
    #expect(transport.calls(.eventsSnapshot).count == 1)
  }

  @Test func unknownShowsNeither() async throws {
    // A coordinator that has not answered `account.status` yet, as at a launch or a restart.
    let transport = ScriptedTransport()
    transport.script(.accountStatus, [.hold])
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try await waitUntil("account.status sent") { transport.heldCount(.accountStatus) == 1 }
    #expect(model.accountState == .unknown)
    #expect(model.rootScreen == .loading)
    // Signed in all along: straight to the workspace, never through the sign-in screen.
    #expect(transport.release(.accountStatus, with: try status(signedIn)))
    #expect(await model.settledLink() == .ready)
    #expect(model.rootScreen == .workspace)
  }

  @Test func oldAccountStatusReadCannotReplaceANewerAccountEvent() async throws {
    let transport = ScriptedTransport()
    transport.script(.accountStatus, [.hold])
    let client = WorkspaceClient(transport: transport)
    defer { Task { await client.close() } }
    let model = WorkspaceModel(transportProvider: { transport })
    model.client = client
    let reading = Task { try await model.readAccountState(client) }
    try await waitUntil("old account status read") { transport.heldCount(.accountStatus) == 1 }

    var other = signedIn
    other.account?.id = "ffffffffffffffff"
    model.applyAccountStatus(other, loadStore: false)
    transport.release(.accountStatus, with: try status(signedIn))
    try await reading.value
    #expect(model.accountStatus?.account?.id == other.account?.id)
  }

  @Test func oldAccountStatusReadCannotReplaceANewerConnection() async throws {
    let old = ScriptedTransport()
    old.script(.accountStatus, [.hold])
    let oldClient = WorkspaceClient(transport: old)
    defer { Task { await oldClient.close() } }
    let model = WorkspaceModel(transportProvider: { old })
    model.client = oldClient
    let reading = Task { try await model.readAccountState(oldClient) }
    try await waitUntil("old connection status read") { old.heldCount(.accountStatus) == 1 }

    let fresh = ScriptedTransport()
    let freshClient = WorkspaceClient(transport: fresh)
    defer { Task { await freshClient.close() } }
    model.client = freshClient
    old.release(.accountStatus, with: try status(signedIn))
    try await reading.value
    #expect(model.accountStatus == nil)
    #expect(model.accountState == .unknown)
  }

  @Test func accountChangedMovesTheRoot() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    transport.emit(try .accountChanged(onboarding(name: "")))
    try await waitUntil("onboarding") { model.rootScreen == .onboarding }
    transport.emit(try .accountChanged(signedIn))
    try await waitUntil("workspace") { model.rootScreen == .workspace }
    // Signing in reads the new account's store.
    try await waitUntil("snapshot") { !transport.calls(.eventsSnapshot).isEmpty }
    transport.emit(try .accountChanged(signedOut))
    try await waitUntil("sign-in") { model.rootScreen == .signIn }
    #expect(model.threads.isEmpty && model.account == nil)
  }

  @Test func switchingAccountsForgetsTheOldOne() async throws {
    // Signing in as B while A is signed in publishes only `signedIn(B)`.
    let transport = ScriptedTransport()
    let model = try await withOpenThread(transport)
    transport.script(.draftSave, [.hold])
    let snapshots = transport.calls(.eventsSnapshot).count
    var other = signedIn
    other.account?.id = "b1b2b3b4b5b6b7b8"
    other.account?.orgName = "Other Org"
    transport.set(threads: [], environments: [])
    transport.emit(try .accountChanged(other))
    try await waitUntil("B's store read") { transport.calls(.eventsSnapshot).count > snapshots }
    #expect(model.detail == nil && model.selectedThreadId == nil)
    #expect(model.composerText.isEmpty)
    #expect(model.threads.isEmpty)
    // A's thread is not re-read or written into B's store.
    try await Task.sleep(for: .milliseconds(100))
    #expect(transport.calls(.threadRead).count == 1)
    #expect(transport.calls(.draftSave).isEmpty)
  }

  @Test func readsSentForTheOldAccountAreDropped() async throws {
    let transport = ScriptedTransport()
    let model = try await withOpenThread(transport)
    // A snapshot and a thread read are out for account A when it signs out.
    transport.script(.eventsSnapshot, [.hold])
    transport.script(.threadRead, [.hold])
    let snapshot = Task { try? await model.refreshSnapshot() }
    let reopen = Task { await model.openThread(id: "t1") }
    try await waitUntil("both reads sent") {
      transport.heldCount(.eventsSnapshot) == 1 && transport.heldCount(.threadRead) == 1
    }
    transport.emit(try .accountChanged(signedOut))
    try await waitUntil("sign-in") { model.rootScreen == .signIn }
    // A's answers arrive after the forget: none of them is stored.
    let old = thread("t1", environment: "p1")
    #expect(
      transport.release(
        .eventsSnapshot,
        with: .result(
          try JSONValue(
            encoding: EventsSnapshot.Result(
              epoch: "scripted-epoch", sequence: 0, connections: [], threads: [old])))))
    #expect(
      transport.release(
        .threadRead,
        with: .result(
          try JSONValue(encoding: ThreadRead.Result(thread: old, turns: [], items: [], requests: [])))))
    await snapshot.value
    await reopen.value
    #expect(model.threads.isEmpty)
    #expect(model.environments.isEmpty)
    #expect(model.detail == nil)
    #expect(model.composerText.isEmpty)
  }

  @Test func signingOutDuringAHeldRepairLeavesNoThreads() async throws {
    let transport = ScriptedTransport()
    let old = thread("t1", environment: "p1")
    transport.set(threads: [old])
    let model = try await connected(signedIn, transport: transport)
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(old))
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.emit(try .accountChanged(signedOut))
    #expect(
      transport.release(
        .eventsSnapshot,
        with: .result(
          try JSONValue(
            encoding: EventsSnapshot.Result(
              epoch: "scripted-epoch", sequence: 2, connections: [], threads: [old])))))
    try await waitUntil("sign-in") { model.rootScreen == .signIn }
    #expect(model.threads.isEmpty)
    #expect(transport.calls(.eventsSnapshot).count == 2)
  }

  @Test func signingOutForgetsFiltersSendsAndTimers() async throws {
    let transport = ScriptedTransport()
    let model = try await withOpenThread(transport)
    model.connectionFilter = "c1"
    model.pendingForceStop = ("s1", false, ["t1"])
    model.pendingSends["t1"] = PendingSend(
      id: "send-1", threadId: "t1", text: "a secret plan", tappedAt: Date())
    model.stopStates["t1"] = .waiting
    model.sendTimer = Task {}
    transport.emit(try .accountChanged(signedOut))
    try await waitUntil("sign-in") { model.rootScreen == .signIn }
    #expect(model.connectionFilter == nil)
    #expect(model.pendingForceStop == nil)
    #expect(model.pendingSends.isEmpty && model.stopStates.isEmpty)
    #expect(model.sendTimer == nil)
    #expect(model.detail == nil && model.composerText.isEmpty)
  }

  @Test func aSignedOutAnswerWhileSignedInIsNotASignOut() async throws {
    // A refused log-out answers `signed_out` to other commands for a moment; only `account.changed`
    // moves the account.
    let transport = ScriptedTransport()
    let model = try await connected(signedIn, transport: transport)
    transport.script(.environmentRename, [.failure(WorkspaceError(.signedOut, "Nobody is signed in."))])
    _ = await model.editEnvironment(WorkEnvironment(id: "x"), name: "x")
    #expect(model.accountState == .signedIn)
    #expect(model.rootScreen == .workspace)
  }

  @Test func aTransportWithoutAccountsShowsTheWorkspace() async throws {
    // The phone's mirror and an older coordinator answer `account.status` as unsupported.
    let transport = ScriptedTransport()
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    #expect(await model.settledLink() == .ready)
    #expect(model.rootScreen == .workspace)
    let host = WorkspaceModel(transportProvider: { transport }, accountSource: .host)
    #expect(host.rootScreen == .workspace)
  }

  // MARK: Passkeys

  @Test func passkeySignInSendsTheAssertionOnce() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    transport.script(.accountPasskeyBegin, [try begin()])
    transport.script(.accountPasskeyFinish, [try status(signedIn)])
    let ceremony = FakeCeremony()
    await model.signInWithPasskey(using: ceremony)
    #expect(ceremony.asserted == [assertionOptions])
    #expect(ceremony.registered.isEmpty)
    let finish = try #require(transport.calls(.accountPasskeyFinish).first)
    #expect(finish["ceremonyId"] == "c1")
    #expect(finish["assertion"] == ["id": "cred", "type": "public-key"])
    #expect(finish["attestation"] == nil)
    #expect(model.accountState == .signedIn)
    #expect(model.signInProgress == SignInProgress())
  }

  @Test func oldPasskeyFinishCannotReplaceANewerAccount() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    transport.script(.accountPasskeyBegin, [try begin()])
    transport.script(.accountPasskeyFinish, [.hold])
    let signingIn = Task { await model.signInWithPasskey(using: FakeCeremony()) }
    try await waitUntil("old passkey finish") { transport.heldCount(.accountPasskeyFinish) == 1 }

    var other = signedIn
    other.account?.id = "ffffffffffffffff"
    model.applyAccountStatus(other, loadStore: false)
    transport.release(.accountPasskeyFinish, with: try status(signedIn))
    await signingIn.value
    #expect(model.accountStatus?.account?.id == other.account?.id)
  }

  @Test func repeatedSignedOutStatusDoesNotCancelPasskeySignIn() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    let client = try #require(model.client)
    transport.script(.accountStatus, [.hold])
    let reading = Task { try await model.readAccountState(client) }
    try await waitUntil("reconnect account status") { transport.heldCount(.accountStatus) == 1 }
    transport.script(.accountPasskeyBegin, [.hold])
    transport.script(.accountPasskeyFinish, [try status(signedIn)])
    let signingIn = Task { await model.signInWithPasskey(using: FakeCeremony()) }
    try await waitUntil("passkey begin") { transport.heldCount(.accountPasskeyBegin) == 1 }
    transport.release(.accountStatus, with: try status(signedOut))
    try await reading.value
    transport.release(.accountPasskeyBegin, with: try begin())
    await signingIn.value
    #expect(model.accountState == .signedIn)
    #expect(model.signInProgress == SignInProgress())
  }

  @Test func noCredentialAsksBeforeRegistering() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    transport.script(.accountPasskeyBegin, [try begin()])
    transport.script(.accountPasskeyFinish, [try status(onboarding(name: ""))])
    let ceremony = FakeCeremony()
    ceremony.assertOutcome = .noCredential
    await model.signInWithPasskey(using: ceremony)
    #expect(
      model.signInProgress.confirmation == "No passkey for test.b4.run on this device. Create a new account?")
    #expect(model.signInProgress.inFlight == nil)
    #expect(ceremony.registered.isEmpty)
    #expect(transport.calls(.accountPasskeyFinish).isEmpty)
    let tree = signInScreen(model)
    #expect(tree.shows("No passkey for test.b4.run on this device. Create a new account?"))
    #expect(tree.text(of: "signIn.createAccount") == "Create account")
    #expect(tree.text(of: "signIn.cancelCreate") == "Cancel")

    await model.confirmCreateAccount()
    #expect(ceremony.registered == [registrationOptions])
    let finish = try #require(transport.calls(.accountPasskeyFinish).first)
    #expect(finish["ceremonyId"] == "c1")
    #expect(finish["attestation"] == ["id": "new-cred", "type": "public-key"])
    #expect(finish["assertion"] == nil)
    #expect(model.signInProgress.confirmation == nil)
    #expect(model.accountState == .needsOnboarding(prefillName: nil))
  }

  @Test func cancellingTheConfirmationRegistersNothing() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    transport.script(.accountPasskeyBegin, [try begin()])
    let ceremony = FakeCeremony()
    ceremony.assertOutcome = .noCredential
    await model.signInWithPasskey(using: ceremony)
    model.cancelCreateAccount()
    #expect(model.signInProgress == SignInProgress())
    await model.confirmCreateAccount()
    #expect(ceremony.registered.isEmpty)
    #expect(transport.calls(.accountPasskeyFinish).isEmpty)
  }

  @Test func anExpiredCeremonyBeginsAgainBeforeRegistering() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    let clock = Mutex(Date(timeIntervalSince1970: 1_793_000_000))
    model.now = { clock.withLock { $0 } }
    transport.script(.accountPasskeyBegin, [try begin("c1"), try begin("c2")])
    transport.script(.accountPasskeyFinish, [try status(onboarding(name: ""))])
    let ceremony = FakeCeremony()
    ceremony.assertOutcome = .noCredential
    await model.signInWithPasskey(using: ceremony)
    // The person reads the question for longer than the ceremony lives.
    clock.withLock { $0 = $0.addingTimeInterval(6 * 60) }
    await model.confirmCreateAccount()
    #expect(transport.calls(.accountPasskeyBegin).count == 2)
    #expect(transport.calls(.accountPasskeyFinish).first?["ceremonyId"] == "c2")
  }

  @Test func cancelShowsNoError() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    // Closing the sheet that would make the passkey shows nothing.
    transport.script(.accountPasskeyBegin, [try begin()])
    let ceremony = FakeCeremony()
    ceremony.assertOutcome = .noCredential
    ceremony.registerOutcome = .cancel
    await model.signInWithPasskey(using: ceremony)
    await model.confirmCreateAccount()
    #expect(ceremony.registered.count == 1)
    #expect(model.signInProgress == SignInProgress())
    #expect(transport.calls(.accountPasskeyFinish).isEmpty)
    #expect(model.lastError == nil)

    // A closed Apple sheet is silent too.
    transport.script(
      .accountAppleStart,
      [
        .result([
          "url": "https://hub.test.b4.run/v1/auth/apple/start?ceremony=x", "callback": "b4app-beta://auth",
        ])
      ])
    let apple = FakeAppleSession()
    apple.callback = .failure(SignInCanceled())
    await model.signInWithApple(using: apple)
    #expect(model.signInProgress == SignInProgress())
    #expect(transport.calls(.accountAppleFinish).isEmpty)
    let tree = signInScreen(model)
    #expect(!tree.has("signIn.failure"))

    // Cancel on Apple's own page comes back from the hub as `?error=cancelled`: silent as well.
    transport.script(
      .accountAppleStart,
      [
        .result([
          "url": "https://hub.test.b4.run/v1/auth/apple/start?ceremony=y", "callback": "b4app-beta://auth",
        ])
      ])
    apple.callback = .success(URL(string: "b4app-beta://auth?error=cancelled")!)
    await model.signInWithApple(using: apple)
    #expect(apple.opened.count == 2)
    #expect(model.signInProgress == SignInProgress())
    #expect(transport.calls(.accountAppleFinish).isEmpty)
  }

  @Test func everySystemCancelOfAnAssertionMeansNoPasskey() async throws {
    // Apple reports "no passkey for this site" as `.canceled`, like a closed sheet, on purpose; both
    // lead to the question, which has its own Cancel.
    #expect(SystemPasskeyCeremony.meansNoCredential(ASAuthorizationError(.canceled)))
    #expect(SystemPasskeyCeremony.meansNoCredential(ASAuthorizationError(.notInteractive)))
    #expect(!SystemPasskeyCeremony.meansNoCredential(ASAuthorizationError(.failed)))
    #expect(!SystemPasskeyCeremony.meansNoCredential(SignInCanceled()))
    #expect(SystemPasskeyCeremony.registrationError(ASAuthorizationError(.canceled)) is SignInCanceled)
    #expect(
      SystemPasskeyCeremony.registrationError(ASAuthorizationError(.deviceNotConfiguredForPasskeyCreation))
        is PasskeysNotSetUp)
    // A sheet that failed to run at all has its own line (the live gate's stuck request).
    #expect(SystemPasskeyCeremony.registrationError(ASAuthorizationError(.failed)) is PasskeySheetFailed)
    #expect(SystemPasskeyCeremony.registrationError(ASAuthorizationError(.unknown)) is ASAuthorizationError)

    // A device with nowhere to keep a passkey gets its own line, not "try again".
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    transport.script(.accountPasskeyBegin, [try begin()])
    let ceremony = FakeCeremony()
    ceremony.assertOutcome = .noCredential
    ceremony.registerOutcome = .failure(PasskeysNotSetUp())
    await model.signInWithPasskey(using: ceremony)
    #expect(model.signInProgress.confirmation != nil)
    await model.confirmCreateAccount()
    #expect(model.signInProgress.failure == SignInCopy.passkeysNotSetUp)
    #expect(transport.calls(.accountPasskeyFinish).isEmpty)
  }

  @Test func aRefusedRegistrationReportsTheNewPasskeyAsUnknown() async throws {
    let transport = ScriptedTransport()
    // The relying party comes from the registration's own options (`rp.id`), not the flavour.
    let model = try await connected(signedOut, transport: transport, configuration: prod)
    let ceremony = FakeCeremony()
    ceremony.assertOutcome = .noCredential
    ceremony.registerOutcome = .credential(["id": "-_8B", "rawId": "-_8B", "type": "public-key"])
    func register(failingWith code: ErrorCode) async {
      transport.script(.accountPasskeyBegin, [try! begin()])
      transport.script(.accountPasskeyFinish, [.failure(WorkspaceError(code, "refused"))])
      await model.signInWithPasskey(using: ceremony)
      await model.confirmCreateAccount()
    }

    // Refusals that prove the hub kept nothing: the password manager is told, then the line shows.
    await register(failingWith: .credentialRejected)
    #expect(ceremony.reportedUnknown.map(\.relyingParty) == ["test.b4.run"])
    #expect(ceremony.reportedUnknown.map(\.credentialID) == [Data([0xfb, 0xff, 0x01])])
    #expect(model.signInProgress.failure == SignInCopy.failure(for: WorkspaceError(.credentialRejected, "")))
    for code in [ErrorCode.ceremonyExpired, .signupClosed, .rateLimited] {
      await register(failingWith: code)
    }
    #expect(ceremony.reportedUnknown.count == 4)

    // Anything else may come after the hub stored the passkey (a lost answer, the new account's store
    // failing to open or migrate, a hub error after it committed): never reported.
    for code in [ErrorCode.internalError, .incompatibleVersion, .endpointUnavailable, .notFound] {
      await register(failingWith: code)
      #expect(model.signInProgress.failure != nil)
    }
    #expect(ceremony.reportedUnknown.count == 4)
  }

  /// Final review M11: after the account was deleted the device still offers its passkey, and the hub
  /// refuses it every time, saying the passkey is unknown. Only that refusal reports the asserted
  /// credential as unknown, under the assertion options' relying party.
  @Test func aRefusedPasskeySignInReportsThePasskeyAsUnknownOnlyWithTheReason() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport, configuration: prod)
    let ceremony = FakeCeremony()
    ceremony.assertOutcome = .credential(["id": "-_8B", "rawId": "-_8B", "type": "public-key"])
    func signIn(failingWith error: WorkspaceError) async {
      transport.script(.accountPasskeyBegin, [try! begin()])
      transport.script(.accountPasskeyFinish, [.failure(error)])
      await model.signInWithPasskey(using: ceremony)
    }
    func rejected(reason: String?) -> WorkspaceError {
      var details: [String: JSONValue] = ["hubCode": "credential_rejected"]
      if let reason { details["reason"] = .string(reason) }
      return WorkspaceError(.credentialRejected, "refused", details: .object(details))
    }

    // `credential_rejected` with no reason (a bad signature, a wrong origin or relying party, as a
    // misconfigured hub answers for every passkey): nothing is reported.
    await signIn(failingWith: rejected(reason: nil))
    await signIn(failingWith: rejected(reason: "something_else"))
    #expect(ceremony.reportedUnknown.isEmpty)
    #expect(model.signInProgress.failure == SignInCopy.failure(for: WorkspaceError(.credentialRejected, "")))

    // The hub says no account holds it: the password manager is told.
    await signIn(failingWith: rejected(reason: "unknown_credential"))
    #expect(ceremony.reportedUnknown.map(\.relyingParty) == ["test.b4.run"])
    #expect(ceremony.reportedUnknown.map(\.credentialID) == [Data([0xfb, 0xff, 0x01])])
    #expect(model.signInProgress.failure == SignInCopy.failure(for: WorkspaceError(.credentialRejected, "")))

    // Nothing else says the passkey is unknown, whatever its details say.
    for code in [
      ErrorCode.ceremonyExpired, .rateLimited, .internalError, .endpointUnavailable, .authRequired,
    ] {
      await signIn(
        failingWith: WorkspaceError(code, "refused", details: ["reason": "unknown_credential"]))
      #expect(model.signInProgress.failure != nil)
    }
    #expect(ceremony.reportedUnknown.count == 1)
  }

  @Test func failureShowsOneLine() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    let ceremony = FakeCeremony()

    // While the call is out, the pressed button says so and both are off.
    transport.script(.accountPasskeyBegin, [try begin()])
    transport.script(.accountPasskeyFinish, [.hold])
    let signingIn = Task { await model.signInWithPasskey(using: ceremony) }
    try await waitUntil("finish sent") { transport.heldCount(.accountPasskeyFinish) == 1 }
    #expect(model.signInProgress.inFlight == .passkey)
    let busy = signInScreen(model)
    #expect(busy.text(of: "signIn.passkey") == "Signing in…")
    #expect(busy.text(of: "signIn.apple") == "Continue with Apple")
    let server = WorkspaceError(.credentialRejected, "webauthn: Signature verification failed (abc123)")
    #expect(transport.release(.accountPasskeyFinish, with: .failure(server)))
    await signingIn.value

    let line = try #require(model.signInProgress.failure)
    #expect(!line.contains("credential_rejected") && !line.contains("webauthn") && !line.contains("abc123"))
    #expect(model.signInProgress.inFlight == nil)
    let tree = signInScreen(model)
    #expect(tree.text(of: "signIn.failure") == line)

    // Each refusal has its own short line; none shows the code or the server's text.
    var lines: Set<String> = [line]
    for code in [
      ErrorCode.signupClosed, .rateLimited, .endpointUnavailable, .ceremonyExpired, .internalError,
    ] {
      transport.script(.accountPasskeyBegin, [.failure(WorkspaceError(code, "raw server text \(code)"))])
      await model.signInWithPasskey(using: ceremony)
      let next = try #require(model.signInProgress.failure)
      #expect(!next.contains(code.rawValue) && !next.contains("raw server text"))
      lines.insert(next)
    }
    #expect(lines.count == 6)
  }

  /// Live, 2026-11-02: a sign-in while another passkey request of the app was still open failed with
  /// `ASAuthorizationError.failed` and read "Couldn't sign in. Try again." Now it says what to do.
  @Test func aPasskeySheetThatCannotOpenSaysWhy() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    let ceremony = FakeCeremony()
    ceremony.assertOutcome = .failure(PasskeySheetFailed())
    transport.script(.accountPasskeyBegin, [try begin()])
    await model.signInWithPasskey(using: ceremony)
    #expect(
      model.signInProgress.failure
        == "The passkey sheet couldn't open. If another passkey request is still on screen, close it, then try again."
    )
    #expect(transport.calls(.accountPasskeyFinish).isEmpty)
    #expect(model.signInProgress.inFlight == nil)
  }

  // MARK: Apple on the Mac

  @Test func appleWebFlowHandsTheCodeToTheCoordinator() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedOut, transport: transport)
    transport.script(
      .accountAppleStart,
      [
        .result([
          "url": "https://hub.test.b4.run/v1/auth/apple/start?ceremony=x", "callback": "b4app-beta://auth",
        ])
      ])
    transport.script(.accountAppleFinish, [try status(onboarding(name: "Brian Love"))])
    let apple = FakeAppleSession()
    await model.signInWithApple(using: apple)
    #expect(
      apple.opened.map(\.url.absoluteString) == ["https://hub.test.b4.run/v1/auth/apple/start?ceremony=x"])
    #expect(apple.opened.map(\.callback) == [.scheme("b4app-beta")])
    #expect(transport.calls(.accountAppleFinish) == [["handoff": "H-one-time"]])
    #expect(model.accountState == .needsOnboarding(prefillName: "Brian Love"))

    // The hub's refusal comes back in the callback as a code, shown as its line.
    transport.script(
      .accountAppleStart,
      [
        .result([
          "url": "https://hub.test.b4.run/v1/auth/apple/start?ceremony=y", "callback": "b4app-beta://auth",
        ])
      ])
    apple.callback = .success(URL(string: "b4app-beta://auth?error=signup_closed")!)
    await model.signInWithApple(using: apple)
    #expect(transport.calls(.accountAppleFinish).count == 1)
    #expect(model.signInProgress.failure == SignInCopy.failure(for: WorkspaceError(.signupClosed, "")))
  }

  // MARK: The flavour

  @Test func localFlavourHidesApple() async throws {
    let model = try await connected(signedOut, configuration: local)
    let tree = signInScreen(model)
    #expect(!tree.has("signIn.apple"))
    #expect(tree.has("signIn.passkey"))
    #expect(tree.text(of: "signIn.badge") == "Local hub")

    model.signInConfiguration = prod
    let shipped = signInScreen(model)
    #expect(shipped.has("signIn.apple"))
    // The App Store build has no badge.
    #expect(!shipped.has("signIn.badge"))
  }

  // MARK: Onboarding

  @Test func onboardingValidatesName() async throws {
    #expect(!FullName.isValid(""))
    #expect(!FullName.isValid("   \n "))
    #expect(!FullName.isValid(String(repeating: "x", count: 201)))
    #expect(FullName.isValid(String(repeating: "x", count: 200)))
    #expect(FullName.isValid("  " + String(repeating: "x", count: 200) + "  "))
    #expect(FullName.isValid("Brian Love"))

    let transport = ScriptedTransport()
    let model = try await connected(onboarding(name: ""), transport: transport)
    await model.completeProfile(fullName: "   ")
    await model.completeProfile(fullName: String(repeating: "x", count: 201))
    #expect(transport.calls(.accountCompleteProfile).isEmpty)

    let tree = onboardingScreen(model)
    #expect(tree.has("onboarding.continue"))

    transport.script(.accountCompleteProfile, [try status(signedIn)])
    await model.completeProfile(fullName: "  Brian Love ")
    #expect(transport.calls(.accountCompleteProfile) == [["fullName": "Brian Love"]])
    #expect(model.accountState == .signedIn)
  }

  /// Live gate, step 4: a new account's hub link was joined before onboarding named it, so `hub.status`
  /// still has no display name; the profile button shows the name onboarding gave, not the username,
  /// and follows a later rename in Settings.
  @Test func theProfileButtonShowsTheNameOnboardingGave() async throws {
    let transport = ScriptedTransport()
    let hub = HubStatus.Result(
      joined: true, url: "http://localhost:8080", deviceId: "d", deviceName: "Mac", orgSlug: "o",
      username: "u-not33mk7", displayName: "", unsyncedChanges: 0)
    transport.setHub(hub)
    let model = try await connected(onboarding(name: ""), transport: transport)
    transport.script(.accountCompleteProfile, [try status(signedIn)])
    await model.completeProfile(fullName: "Brian Love")
    try await waitUntil("the profile") { model.account != nil }
    #expect(model.account?.name == "Brian Love")
    #expect(model.account?.initials == "BL")

    var renamed = signedIn
    renamed.account?.displayName = "Brian de Love"
    transport.script(.accountCompleteProfile, [try status(renamed)])
    await model.updateFullName("Brian de Love")
    #expect(model.account?.name == "Brian de Love")

    // Without a name anywhere, the username.
    #expect(WorkspaceAccount(status: hub, profile: nil)?.name == "u-not33mk7")
  }

  @Test func onboardingLogOutNeverStopsWork() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(onboarding(name: ""), transport: transport)
    transport.script(.accountLogout, [try status(signedOut)])
    let outcome = await model.logOut(stopWork: false)
    #expect(outcome == .loggedOut)
    #expect(transport.calls(.accountLogout) == [["stopWork": false]])
    #expect(model.accountState == .signedOut(reason: nil))
  }

  // MARK: Log out

  @Test func logOutUsesAConnectionOfItsOwn() async throws {
    // On one connection the coordinator answers in order, so a log-out behind a slow `server.start`
    // would wait for it; a side connection does not.
    let transport = ScriptedTransport()
    let model = try await connected(signedIn, transport: transport)
    let side = ScriptedTransport()
    side.script(.accountLogout, [try status(signedOut)])
    model.sideTransportProvider = { side }
    let outcome = await model.logOut(stopWork: false)
    #expect(outcome == .loggedOut)
    #expect(side.calls(.accountLogout).count == 1)
    #expect(transport.calls(.accountLogout).isEmpty)
    #expect(model.accountState == .signedOut(reason: nil))
  }

  @Test func logOutSavesTheDraftThenLogsOutOnTheSideConnection() async throws {
    // The main connection is stuck behind a slow command: neither the draft nor the log-out waits.
    let transport = ScriptedTransport()
    let model = try await withOpenThread(transport)
    transport.script(.draftSave, [.hold])
    let side = ScriptedTransport()
    let saved = Draft(threadId: "t1", text: "half a thought", updatedAt: "2026-11-01T10:00:00Z")
    side.script(.draftSave, [.result(try JSONValue(encoding: DraftSave.Result(draft: saved)))])
    side.script(.accountLogout, [try status(signedOut)])
    model.sideTransportProvider = { side }
    #expect(await model.logOut(stopWork: false) == .loggedOut)
    #expect(side.methods() == ["draft.save", "account.logout"])
    #expect(side.calls(.draftSave) == [["threadId": "t1", "text": "half a thought"]])
    #expect(transport.calls(.draftSave).isEmpty)
    #expect(transport.calls(.accountLogout).isEmpty)
    #expect(model.accountState == .signedOut(reason: nil))
  }

  @Test func logOutNeverWaitsLongForTheSideConnection() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedIn, transport: transport)
    // A coordinator that never says hello: given up after the short timeout.
    model.sideReadyTimeout = .milliseconds(200)
    model.sideTransportProvider = { SilentTransport() }
    let started = ContinuousClock.now
    #expect(await model.logOut(stopWork: false) == .failed(SignInCopy.coordinatorUnreachable))
    #expect(ContinuousClock.now - started < .seconds(5))
    // None running: nothing is started, and nothing goes on the main connection instead.
    model.sideTransportProvider = { throw WorkspaceError(.endpointUnavailable, "no socket") }
    #expect(await model.logOut(stopWork: false) == .failed(SignInCopy.coordinatorUnreachable))
    #expect(transport.calls(.accountLogout).isEmpty)
    #expect(model.accountState == .signedIn)
  }

  @Test func logOutRefusedListsTheWork() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(signedIn, transport: transport)
    let work = WorkspaceActiveWork.Result(turns: [], servers: [])
    transport.script(
      .accountLogout,
      [
        .failure(
          WorkspaceError(.workRunning, "Work is running.", details: ["work": try JSONValue(encoding: work)]))
      ])
    #expect(await model.logOut(stopWork: false) == .workRunning(work))
    #expect(model.accountState == .signedIn)
  }

  // MARK: The left-open notice

  @Test func leftOpenNoticeShowsUntilDismissed() async throws {
    let text = "The last sign-out could not reach the hub; that session was left open there."
    let transport = ScriptedTransport()
    var withNotice = signedIn
    // The banner shows the UI's own copy, whatever the coordinator's wording.
    withNotice.notice = "left open (coordinator wording)"
    transport.setHub(
      HubStatus.Result(
        joined: true, url: "https://hub.test.b4.run", deviceId: "d", deviceName: "Mac", orgSlug: "o",
        username: "u", displayName: "Brian Love", unsyncedChanges: 0))
    let model = try await connected(withNotice, transport: transport)
    #expect(model.accountNotice == text)
    // Routine `hub.status` reads, which here carry no notice, never clear it or dismiss it.
    await model.refreshAccount()
    await model.refreshAccount()
    #expect(model.accountNotice == text)
    #expect(transport.calls(.accountDismissNotice).isEmpty)

    transport.script(.accountDismissNotice, [try status(signedIn)])
    await model.dismissAccountNotice()
    #expect(transport.calls(.accountDismissNotice).count == 1)
    #expect(model.accountNotice == nil)
  }

  @Test func oldNoticeDismissalCannotReplaceANewerAccount() async throws {
    let transport = ScriptedTransport()
    var withNotice = signedIn
    withNotice.notice = "left open"
    let model = try await connected(withNotice, transport: transport)
    transport.script(.accountDismissNotice, [.hold])
    let dismissing = Task { await model.dismissAccountNotice() }
    try await waitUntil("old notice dismissal") { transport.heldCount(.accountDismissNotice) == 1 }

    var other = signedIn
    other.account?.id = "ffffffffffffffff"
    model.applyAccountStatus(other, loadStore: false)
    transport.release(.accountDismissNotice, with: try status(signedIn))
    await dismissing.value
    #expect(model.accountStatus?.account?.id == other.account?.id)
  }

  // MARK: The copy

  @Test func signInViewCopy() async throws {
    let model = try await connected(signedOut)
    let tree = signInScreen(model)
    #expect(tree.text(of: "signIn.apple") == "Continue with Apple")
    #expect(tree.text(of: "signIn.passkey") == "Continue with a passkey")
    #expect(tree.text(of: "signIn.badge") == "Test hub")
    #expect(tree.shows("Agent Workspace"))
    #expect(tree.shows("Your Codex, Claude, and B4 threads, on your Mac and your phone."))
    #expect(tree.shows("New here? Either one creates your account."))
    #expect(tree.shows("By continuing you agree to the terms and privacy policy."))
    // Live gate: the local flavour offers no Apple, so the line names the one way it has.
    let passkeyOnly = signInScreen(try await connected(signedOut, configuration: local))
    #expect(!passkeyOnly.has("signIn.apple"))
    #expect(passkeyOnly.text(of: "signIn.newHere") == "New here? A passkey creates your account.")
    #expect(!passkeyOnly.shows("New here? Either one creates your account."))
    // The line as drawn, with its two links, reads the same.
    let terms = SignInView.termsLine(beta)
    #expect(String(terms.characters) == "By continuing you agree to the terms and privacy policy.")
    #expect(terms.runs.compactMap(\.link) == [beta.termsURL, beta.privacyURL])
    #expect(beta.termsURL.absoluteString == "https://test.b4.run/app/terms")
    #expect(tree.shows("b4.run"))

    let welcome = try await connected(onboarding(name: "Brian Love"))
    let form = onboardingScreen(welcome)
    #expect(form.shows("Welcome"))
    #expect(form.shows("What should we call you?"))
    #expect(form.shows("Full name"))
    #expect(form.text(of: "onboarding.name")?.contains("Brian Love") == true)
    #expect(form.text(of: "onboarding.continue") == "Continue")
    #expect(form.shows("Not you? Log out"))
  }

  // MARK: WebAuthn JSON

  @Test func webAuthnOptionsAndResponsesUseBase64URL() throws {
    let request = try WebAuthnJSON.assertionRequest(from: assertionOptions)
    #expect(request.relyingParty == "test.b4.run")
    #expect(WebAuthnJSON.base64URL(request.challenge) == "RRV2OiwiBN1y1E_3XWanjdAsGI1ZRVftjhQ7nNxaM5U")
    let registration = try WebAuthnJSON.registrationRequest(from: registrationOptions)
    #expect(registration.relyingParty == "test.b4.run")
    #expect(registration.name == "Agent Workspace account")
    #expect(WebAuthnJSON.base64URL(registration.userID) == "x1DZeP_JTHG6OCuGv4E2CQ")
    #expect(throws: (any Error).self) { try WebAuthnJSON.assertionRequest(from: ["publicKey": [:]]) }

    let bytes = Data([0xfb, 0xff, 0x01])
    let assertion = WebAuthnJSON.assertion(
      credentialID: bytes, authenticatorData: bytes, clientDataJSON: bytes, signature: bytes, userID: bytes)
    #expect(assertion["id"] == "-_8B")
    #expect(assertion["rawId"] == "-_8B")
    #expect(assertion["type"] == "public-key")
    #expect(assertion["response"]?["userHandle"] == "-_8B")
    #expect(assertion["response"]?["signature"] == "-_8B")
    let attestation = WebAuthnJSON.attestation(
      credentialID: bytes, attestationObject: bytes, clientDataJSON: bytes)
    #expect(attestation["response"]?["attestationObject"] == "-_8B")
    #expect(attestation["response"]?["clientDataJSON"] == "-_8B")
  }
}
