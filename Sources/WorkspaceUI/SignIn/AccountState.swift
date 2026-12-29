import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// Who this device is signed in as, as the root view needs it (sign-in plan, Task 11). The Mac's
/// model reads `account.status` when it connects and follows `account.changed`; the phone's host
/// supplies the account itself (`AccountSource.host`).
public enum AccountState: Sendable, Equatable {
  /// Not asked yet, or not answered: the root shows neither the sign-in screen nor the workspace, so a
  /// restart never flashes one of them.
  case unknown
  /// Nobody is signed in. `reason` is the line the sign-in screen shows, when the hub signed this Mac
  /// out ("This Mac was signed out of <org name>.") or its account's data could not be opened.
  case signedOut(reason: String?)
  /// Signed up, not named yet. `prefillName` is Apple's name when Apple gave one.
  case needsOnboarding(prefillName: String?)
  case signedIn

  /// `device` names this device in the signed-out line: "Mac", or "iPhone" for the phone's host.
  init(_ status: AccountStatus.Result, device: String = "Mac") {
    switch status.state {
    case .signedOut:
      self = .signedOut(reason: status.reason.map { SignInCopy.signedOut($0, device: device) })
    case .needsOnboarding:
      let name = status.account?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      self = .needsOnboarding(prefillName: name.isEmpty ? nil : name)
    case .signedIn:
      self = .signedIn
    }
  }
}

/// What the root view shows.
public enum RootScreen: Sendable, Equatable {
  /// A blank themed window while the account is not known yet.
  case loading
  case signIn
  case onboarding
  case workspace
}

/// What the sign-in screen needs from the app's flavour (`Flavor` in `WorkspacePlatform`, which
/// `WorkspaceUI` does not link). The app sets it on the model; the default is the local flavour's.
public struct SignInConfiguration: Sendable, Equatable {
  /// `b4.run`, `test.b4.run`, or `local.b4.run`: the relying party, and the site the links open.
  public var siteDomain: String
  /// False on the local flavour, which hides Continue with Apple.
  public var appleSignIn: Bool
  /// "Test hub" or "Local hub"; nil for prod.
  public var badge: String?

  /// Only a private Mac with a pinned HTTPS destination accepts an invite in-app.
  /// The operator's SSH rehearsal retains its CLI-only enrollment.
  public var enrollmentOnly: Bool
  public let hostedOrigin: URL?

  public init(
    siteDomain: String, appleSignIn: Bool, badge: String?, enrollmentOnly: Bool = false,
    hostedOrigin: URL? = nil
  ) {
    self.enrollmentOnly = enrollmentOnly
    self.hostedOrigin = enrollmentOnly ? hostedOrigin.flatMap { HubURL.hostedOrigin($0.absoluteString) } : nil
    self.siteDomain = siteDomain
    self.appleSignIn = appleSignIn
    self.badge = badge
  }

  public static let local = SignInConfiguration(
    siteDomain: "local.b4.run", appleSignIn: false, badge: "Local hub")

  public var termsURL: URL { URL(string: "https://\(siteDomain)/app/terms")! }
  public var privacyURL: URL { URL(string: "https://\(siteDomain)/app/privacy")! }
  /// Where the Mac app is downloaded, which "Connect your Mac" copies.
  public var downloadURL: URL { URL(string: "https://\(siteDomain)/app/download")! }
  /// The iPhone's help page, which "Connect your Mac" opens in a Safari sheet.
  public var iPhoneHelpURL: URL { URL(string: "https://\(siteDomain)/app/help/iphone")! }
}

public enum SignInMethod: Sendable, Equatable {
  case apple, passkey, invite
}

/// Where a sign-in stands on the screen: which button is busy, the one failure line, and the
/// "Create a new account?" question. It never holds a credential, a handoff, or a hub message.
public struct SignInProgress: Sendable, Equatable {
  public var inFlight: SignInMethod?
  public var failure: String?
  public var confirmation: String?

  public init(inFlight: SignInMethod? = nil, failure: String? = nil, confirmation: String? = nil) {
    self.inFlight = inFlight
    self.failure = failure
    self.confirmation = confirmation
  }
}

/// How `logOut(stopWork:)` ended.
public enum LogOutOutcome: Sendable, Equatable {
  case loggedOut
  /// Refused: work is running and `stopWork` was false. Nothing changed.
  case workRunning(WorkspaceActiveWork.Result)
  /// Refused for another reason, in a line the view can show.
  case failed(String)
}

/// Onboarding's rule for the full name: 1 to 200 characters once trimmed (the coordinator checks the
/// same before calling the hub).
public enum FullName {
  public static let maximumLength = 200

  public static func trimmed(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public static func isValid(_ name: String) -> Bool {
    let count = trimmed(name).count
    return count >= 1 && count <= maximumLength
  }
}

/// The sign-in and onboarding copy, verbatim from the plan's global constraints.
public enum SignInCopy {
  public static let title = "Agent Workspace"
  public static let intro = "Your Codex, Claude, and B4 threads, on your Mac and your phone."
  public static let apple = "Continue with Apple"
  public static let passkey = "Continue with a passkey"
  public static let signingIn = "Signing in…"
  public static let newHere = "New here? Either one creates your account."
  /// The local flavour offers no Apple, so there is one way to make an account.
  public static let newHerePasskeyOnly = "New here? A passkey creates your account."

  /// The "New here?" line for the methods the screen shows.
  public static func newHere(appleSignIn: Bool) -> String {
    appleSignIn ? newHere : newHerePasskeyOnly
  }
  public static let terms = "By continuing you agree to the terms and privacy policy."
  public static let createAccount = "Create account"
  public static let cancel = "Cancel"
  public static let welcome = "Welcome"
  public static let askName = "What should we call you?"
  public static let fullName = "Full name"
  public static let `continue` = "Continue"
  public static let notYou = "Not you? Log out"

  public static func noPasskey(siteDomain: String) -> String {
    "No passkey for \(siteDomain) on this device. Create a new account?"
  }

  public static func signedOut(of orgName: String, device: String = "Mac") -> String {
    "This \(device) was signed out of \(orgName)."
  }

  /// The sign-in screen's line for `reason`.
  public static func signedOut(_ reason: SignOutReason, device: String = "Mac") -> String {
    switch reason.kind {
    case .rejectedByHub: return signedOut(of: reason.orgName, device: device)
    case .storeTooNew: return storeTooNew(reason.orgName, device: device)
    case .storeUnavailable: return storeUnavailable(reason.orgName, device: device)
    }
  }

  public static func storeTooNew(_ orgName: String, device: String = "Mac") -> String {
    "A newer version of Agent Workspace updated this \(device)'s data for \(orgName). Install that version to sign back in."
  }

  public static func storeUnavailable(_ orgName: String, device: String = "Mac") -> String {
    "This \(device) couldn't open its data for \(orgName). Sign in to try again."
  }

  /// The banner for the coordinator's left-open notice, in the UI's own words whatever its text.
  public static let sessionLeftOpen =
    "The last sign-out could not reach the hub; that session was left open there."

  /// One short line for a failed sign-in. Never the code or the hub's own text, which can carry
  /// detail meant for logs.
  public static func failure(for error: WorkspaceError) -> String {
    switch error.code {
    case .signupClosed: return "This hub isn't taking new accounts. Sign in with an account you already have."
    case .credentialRejected: return "That sign-in wasn't accepted. Try again."
    case .rateLimited: return "Too many tries. Wait a minute and try again."
    case .ceremonyExpired: return "That took too long. Try again."
    case .endpointUnavailable: return "Can't reach the hub. Check your connection and try again."
    default: return "Couldn't sign in. Try again."
    }
  }

  /// The device has nowhere to keep a passkey (Passwords or iCloud Keychain is off).
  public static let passkeysNotSetUp =
    "This device can't save passkeys yet. Turn on Passwords in iCloud settings, then try again."

  /// The device already has a passkey for this account (`.matchedExcludedCredential`).
  public static let passkeyAlreadyOnDevice =
    "This device already has a passkey for this account."

  /// The system's passkey sheet failed before showing anything (`ASAuthorizationError.failed`): most
  /// often another passkey request of this app is still open, else the app isn't associated with the
  /// passkey domain yet. The code is the same for both, so the line names the one the person can fix.
  public static let passkeySheetFailed =
    "The passkey sheet couldn't open. If another passkey request is still on screen, close it, then try again."

  /// The Mac has the app's bundle id registered from other copies, so the association check can fail
  /// (`AppRegisteredElsewhere`, D-173): the one line that names the fix, since the screen otherwise
  /// shows nothing at all.
  public static func appRegisteredElsewhere(count: Int) -> String {
    let copies = count == 1 ? "1 other copy" : "\(count) other copies"
    return
      "Sign-in couldn't open: macOS has \(copies) of this app registered. Run Scripts/fix-app-registrations.sh --apply, then open the app again."
  }

  /// The coordinator could not be reached for a log-out; nothing changed.
  static let coordinatorUnreachable = "Can't reach the coordinator. Try again in a moment."

  /// A failed onboarding or log-out, in the same style.
  static func accountFailure(for error: WorkspaceError) -> String {
    switch error.code {
    case .endpointUnavailable: return "Can't reach the hub. Check your connection and try again."
    case .rateLimited: return "Too many tries. Wait a minute and try again."
    default: return "That didn't work. Try again."
    }
  }
}

/// Raised by a ceremony when the person closes the sheet; the model shows nothing for it.
public struct SignInCanceled: Error, Sendable, Equatable {
  public init() {}
}

/// Raised by a ceremony when the device cannot make a passkey at all.
public struct PasskeysNotSetUp: Error, Sendable, Equatable {
  public init() {}
}

/// Raised by a ceremony when the device already holds a passkey for this account (the hub's
/// `excludeCredentials` matched): nothing was made, so nothing is reported as an orphan.
public struct PasskeyAlreadyOnDevice: Error, Sendable, Equatable {
  public init() {}
}

/// Raised by a ceremony when the system's passkey sheet failed to run at all (`.failed`, 1004).
public struct PasskeySheetFailed: Error, Sendable, Equatable {
  public init() {}
}

/// A passkey this device just made at sign-up, to be renamed with the person's name once onboarding
/// gives one. Ids only: the relying party and the user handle the hub's options named.
struct PendingPasskeyRename {
  var relyingParty: String
  var userHandle: Data
  var ceremony: any PasskeyCeremony
}

/// A registration offered after "No passkey for … Create a new account?", kept until the answer.
/// It holds the hub's options (no secret) and the ceremony that asked, never a credential.
struct PendingRegistration {
  var ceremonyId: String
  var registration: JSONValue
  var begunAt: Date
  var ceremony: any PasskeyCeremony
}

// MARK: - The model

extension WorkspaceModel {
  /// A hub ceremony lives 5 minutes; a registration begun longer ago than this begins again first.
  static let ceremonyLifetime: TimeInterval = 5 * 60 - 15

  /// What the root view shows. A coordinator that cannot be reached shows the existing
  /// coordinator-unavailable state (the workspace and its notice), not the sign-in screen.
  public var rootScreen: RootScreen {
    // A host that owns no sign-in (the phone over a mirror it cannot read) shows the workspace, as
    // before sign-in existed.
    if accountSource == .host && accountHost == nil { return .workspace }
    switch accountState {
    case .signedIn:
      return .workspace
    case .unknown:
      return link == .unavailable ? .workspace : .loading
    case .signedOut:
      return link == .unavailable ? .workspace : .signIn
    case .needsOnboarding:
      return link == .unavailable ? .workspace : .onboarding
    }
  }

  /// Ask the coordinator who is signed in. A transport without accounts (the phone's mirror, an older
  /// coordinator) answers unsupported: its workspace shows as before. Other failures throw.
  func readAccountState(_ client: WorkspaceClient) async throws {
    if accountSource == .host {
      if let accountHost { applyAccountRead(accountHost.accountStatus) }
      return
    }
    let generation = accountGeneration
    let revision = accountStatusRevision
    do {
      let status = try await client.request(AccountStatus.self, EmptyParams())
      guard !Task.isCancelled, self.client === client, generation == accountGeneration,
        revision == accountStatusRevision
      else { return }
      applyAccountRead(status)
    } catch let error as WorkspaceError
      where error.code == .unsupportedCapability || error.code == .methodUnknown
    {
      guard !Task.isCancelled, self.client === client, generation == accountGeneration,
        revision == accountStatusRevision
      else { return }
      accountState = .signedIn
    }
  }

  /// A reconnect's unchanged status does not interrupt a sign-in started since the read began.
  private func applyAccountRead(_ status: AccountStatus.Result) {
    let state = AccountState(status, device: accountSource == .host ? "iPhone" : "Mac")
    guard accountStatus != status || accountState != state else { return }
    applyAccountStatus(status, loadStore: false)
  }

  /// Take a status from `account.status`, `account.changed`, or a sign-in command's answer. Signing in
  /// (or switching accounts) reads the new store; signing out forgets the old one's rows on screen.
  func applyAccountStatus(_ status: AccountStatus.Result, loadStore: Bool = true) {
    accountStatusRevision += 1
    let wasSignedIn = accountState == .signedIn
    let previousId = accountStatus?.account?.id
    accountStatus = status
    accountState = AccountState(status, device: accountSource == .host ? "iPhone" : "Mac")
    accountNotice = status.state == .signedOut || status.notice == nil ? nil : SignInCopy.sessionLeftOpen
    if status.state != .signedOut {
      // Signed in elsewhere (the CLI, another window) while the screen was asking: nothing is pending.
      pendingRegistration = nil
      signInProgress = SignInProgress()
    }
    if status.state == .signedOut { pendingRename = nil }
    if status.state != .signedIn {
      if wasSignedIn || status.state == .signedOut { forgetWorkspace() }
      if wasSignedIn { forgetNewThreadText() }
      if wasSignedIn { closeAccountWindows() }
      // The phone's transport carries the relay of the link it was made with: a new one follows.
      if wasSignedIn, loadStore, hostOwnsAccount { reconnect() }
      return
    }
    // Another account, with no sign-out between (a switch publishes only the new account): nothing of
    // the old one may stay on screen or be written to the new store, and what Settings had open for
    // it (Add your iPhone's code, Delete account…) closes exactly as at a sign-out.
    let switched = wasSignedIn && previousId != status.account?.id
    if switched {
      forgetWorkspace()
      forgetNewThreadText()
      closeAccountWindows()
    }
    // The phone's profile button names the account its host signed in to; the Mac's takes the
    // account's display name as soon as onboarding or Settings changes it.
    if hostOwnsAccount {
      account = Self.hostProfile(status)
    } else if accountSource == .coordinator {
      account?.rename(from: status.account)
    }
    if loadStore, !wasSignedIn || switched {
      if hostOwnsAccount {
        // A fresh transport, over the new link's relay, reads the mirror the new sync fills.
        reconnect()
      } else {
        Task {
          try? await refreshSnapshot()
          await refreshAccount()
        }
      }
    }
  }

  /// A change the host made on its own (sign-in on the phone, the hub refusing the token, `/v1/me`
  /// renaming the account), applied as `account.changed` is on the Mac.
  public func applyHostAccount(_ status: AccountStatus.Result) {
    guard hostOwnsAccount else { return }
    applyAccountStatus(status)
  }

  /// The phone's host owns its sign-in (rather than leaving the workspace always shown).
  var hostOwnsAccount: Bool { accountSource == .host && accountHost != nil }

  /// The profile button's name for a host's account: its display name, else its org's.
  static func hostProfile(_ status: AccountStatus.Result) -> WorkspaceAccount? {
    guard let account = status.account else { return nil }
    let name = account.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    let shown = name.isEmpty ? account.orgName : name
    return shown.isEmpty ? nil : WorkspaceAccount(username: shown, displayName: shown)
  }

  /// Whatever needs an account closes: the Settings window and its sheets, and the phone's Settings
  /// sheet (`forgetWorkspace` already closed the workspace's own sheets and menus).
  private func closeAccountWindows() {
    showSettingsSheet = false
    settingsCloseRequest += 1
  }

  func signInClient() throws -> WorkspaceClient {
    guard let client else { throw WorkspaceError(.endpointUnavailable, "Coordinator is not connected.") }
    return client
  }

  #if os(macOS)
    /// Only the confirmation button sends an invite. The account.changed event usually arrives
    /// before the join reply. Read account.status if the event didn't arrive on this connection.
    func enrollHostedMac(invite: String) async {
      guard let origin = signInConfiguration.hostedOrigin, signInConfiguration.enrollmentOnly,
        case .signedOut = accountState, link == .ready, let client, accountSource == .coordinator,
        !relaysThroughHub, signInProgress.inFlight == nil, !Task.isCancelled
      else { return }
      guard let code = HubURL.hostedInvite(invite) else {
        signInProgress = SignInProgress(failure: "Check the eight characters in your invite.")
        return
      }
      let revision = accountStatusRevision
      signInProgress = SignInProgress(inFlight: .invite)
      defer {
        if signInProgress.inFlight == .invite { signInProgress.inFlight = nil }
      }
      do {
        let joined = try await client.request(
          HubJoin.self,
          .init(url: origin.absoluteString, code: code, deviceName: HubURL.hostedMacLabel()),
          options: Self.mutation(timeout: .seconds(300)))
        guard self.client === client, revision == accountStatusRevision else { return }
        guard joined.joined, joined.url == origin.absoluteString else {
          throw WorkspaceError(.protocolInvalid, "Could not confirm enrollment.")
        }
        let status = try await client.request(AccountStatus.self, EmptyParams())
        guard self.client === client, revision == accountStatusRevision else { return }
        guard status.state != .signedOut, status.account?.hubURL == origin.absoluteString else {
          throw WorkspaceError(.protocolInvalid, "Could not confirm the signed-in account.")
        }
        applyAccountStatus(status)
      } catch {
        guard self.client === client, revision == accountStatusRevision else { return }
        switch WorkspaceError.from(error).code {
        case .authRequired, .credentialRejected:
          signInProgress.failure = "This invite is invalid, expired or already used. Request a new one."
        case .rateLimited:
          signInProgress.failure = "Too many tries. Wait a minute before trying again."
        default:
          signInProgress.failure = "Couldn't confirm enrollment. Check your connection and reopen the app."
        }
      }
    }
  #endif

  /// Where this model's account calls go: the host that owns the account, or the coordinator.
  func accountCalls() throws -> AccountCalls {
    if accountSource == .host {
      guard let accountHost else {
        throw WorkspaceError(.unsupportedCapability, "This device's account is not managed here.")
      }
      return .host(accountHost)
    }
    return .coordinator(try signInClient())
  }

  /// The hub's answer can take a while (the coordinator signs in and opens the account's store).
  static let signInCall = RequestOptions(timeout: .seconds(60))

  private static func signInMutation() -> RequestOptions {
    RequestOptions(operationId: UUID().uuidString.lowercased(), timeout: .seconds(60))
  }

  private func signInFailed(_ error: any Error) {
    if error is SignInCanceled || error is CancellationError {
      signInProgress = SignInProgress()
      return
    }
    if error is PasskeysNotSetUp {
      signInProgress = SignInProgress(failure: SignInCopy.passkeysNotSetUp)
      return
    }
    if error is PasskeyAlreadyOnDevice {
      signInProgress = SignInProgress(failure: SignInCopy.passkeyAlreadyOnDevice)
      return
    }
    if error is PasskeySheetFailed {
      signInProgress = SignInProgress(failure: SignInCopy.passkeySheetFailed)
      return
    }
    if let elsewhere = error as? AppRegisteredElsewhere {
      signInProgress = SignInProgress(failure: SignInCopy.appRegisteredElsewhere(count: elsewhere.count))
      return
    }
    signInProgress = SignInProgress(failure: SignInCopy.failure(for: WorkspaceError.from(error)))
  }

  /// The phone's host publishes its own successful status before its sign-in call returns.
  /// A changed revision is still that call only while the host confirms the exact returned status.
  private func acceptsSignInReply(
    _ status: AccountStatus.Result, generation: Int, revision: Int
  ) -> Bool {
    guard generation == accountGeneration else { return false }
    return revision == accountStatusRevision
      || (accountSource == .host && accountHost?.accountStatus == status)
  }

  // MARK: Passkeys

  /// Continue with a passkey: one button signs in or, after asking, signs up. The assertion and the
  /// attestation go to the coordinator once and are not kept.
  public func signInWithPasskey(using ceremony: any PasskeyCeremony) async {
    guard signInProgress.inFlight == nil else { return }
    let generation = accountGeneration
    let revision = accountStatusRevision
    pendingRegistration = nil
    signInProgress = SignInProgress(inFlight: .passkey)
    do {
      let calls = try accountCalls()
      let begun = try await calls.passkeyBegin()
      guard generation == accountGeneration, revision == accountStatusRevision else { return }
      guard let assertion = try await ceremony.assert(begun.authentication) else {
        guard generation == accountGeneration, revision == accountStatusRevision else { return }
        // No passkey for this site on this device. Ask before making a second, empty account.
        guard let registration = begun.registration else {
          throw WorkspaceError(.signupClosed, "Sign-up is closed.")
        }
        pendingRegistration = PendingRegistration(
          ceremonyId: begun.ceremonyId, registration: registration, begunAt: now(), ceremony: ceremony)
        signInProgress = SignInProgress(
          confirmation: SignInCopy.noPasskey(siteDomain: signInConfiguration.siteDomain))
        return
      }
      guard generation == accountGeneration, revision == accountStatusRevision else { return }
      let status: AccountStatus.Result
      do {
        status = try await calls.passkeyFinish(
          AccountPasskeyFinish.Params(ceremonyId: begun.ceremonyId, assertion: assertion))
      } catch {
        await reportRejected(assertion, options: begun.authentication, ceremony: ceremony, after: error)
        throw error
      }
      guard acceptsSignInReply(status, generation: generation, revision: revision) else { return }
      signInProgress = SignInProgress()
      pendingRename = nil
      if accountStatus != status { applyAccountStatus(status) }
    } catch {
      guard generation == accountGeneration, revision == accountStatusRevision else { return }
      signInFailed(error)
    }
  }

  /// "Create account": register a new passkey with the ceremony that found none, beginning again
  /// when the first ceremony has expired.
  public func confirmCreateAccount() async {
    guard let pending = pendingRegistration, signInProgress.inFlight == nil else { return }
    let generation = accountGeneration
    let revision = accountStatusRevision
    pendingRegistration = nil
    signInProgress = SignInProgress(inFlight: .passkey)
    do {
      let calls = try accountCalls()
      var ceremonyId = pending.ceremonyId
      var registration = pending.registration
      if now().timeIntervalSince(pending.begunAt) >= Self.ceremonyLifetime {
        let begun = try await calls.passkeyBegin()
        guard generation == accountGeneration, revision == accountStatusRevision else { return }
        guard let fresh = begun.registration else {
          throw WorkspaceError(.signupClosed, "Sign-up is closed.")
        }
        ceremonyId = begun.ceremonyId
        registration = fresh
      }
      let attestation = try await pending.ceremony.register(registration)
      guard generation == accountGeneration, revision == accountStatusRevision else { return }
      let status: AccountStatus.Result
      do {
        status = try await calls.passkeyFinish(
          AccountPasskeyFinish.Params(ceremonyId: ceremonyId, attestation: attestation))
      } catch {
        await reportOrphan(attestation, options: registration, ceremony: pending.ceremony, after: error)
        throw error
      }
      guard generation == accountGeneration else { return }
      if revision != accountStatusRevision {
        // The matching account.changed arrived first; keep its newer status on screen.
        guard let id = status.account?.id, id == accountStatus?.account?.id else { return }
      }
      signInProgress = SignInProgress()
      // A new account: its passkey takes the person's name once onboarding gives one.
      pendingRename = (try? WebAuthnJSON.registrationRequest(from: registration)).map {
        PendingPasskeyRename(relyingParty: $0.relyingParty, userHandle: $0.userID, ceremony: pending.ceremony)
      }
      if revision == accountStatusRevision { applyAccountStatus(status) }
    } catch {
      guard generation == accountGeneration, revision == accountStatusRevision else { return }
      signInFailed(error)
    }
  }

  /// The refusals that prove the hub kept nothing of a registration: it refused the passkey, the
  /// ceremony, or the sign-up before storing anything. Any other failure is ambiguous (a lost answer, a
  /// hub error after it committed, or the coordinator failing to open the new account's store, keep
  /// its token, or write its registry row after the hub made the account), so it is never reported.
  static let orphanProvingCodes: Set<ErrorCode> = [
    .credentialRejected, .ceremonyExpired, .signupClosed, .rateLimited,
  ]

  /// The OS made a passkey the hub then refused: tell the password manager it is unknown, so the next
  /// tap finds no passkey and asks to create an account again instead of offering one the hub will
  /// always reject. Only on a refusal that proves the hub kept nothing: reporting a passkey the hub did
  /// keep would delete the only way into that account. The relying party is the registration's own.
  func reportOrphan(
    _ attestation: JSONValue, options: JSONValue, ceremony: any PasskeyCeremony, after error: any Error
  ) async {
    guard let failure = error as? WorkspaceError, Self.orphanProvingCodes.contains(failure.code),
      let relyingParty = try? WebAuthnJSON.registrationRequest(from: options).relyingParty,
      let id = (attestation["rawId"] ?? attestation["id"])?.stringValue,
      let credentialID = WebAuthnJSON.data(base64URL: id)
    else { return }
    await ceremony.reportUnknownCredential(relyingParty: relyingParty, credentialID: credentialID)
  }

  /// The hub refused a passkey this device offered because no account holds it (`credential_rejected`
  /// with `details.reason` `unknown_credential`): most often its account was deleted, here or on
  /// another device. Tell the password manager it is unknown, so the next "Continue with a passkey"
  /// finds none and asks to create an account instead of offering, every time, one the hub will always
  /// refuse. The relying party is the assertion options' own `rpId`, the credential the assertion's
  /// id. A `credential_rejected` without that reason (a bad signature, a wrong origin or relying party,
  /// as a misconfigured hub would answer for every passkey) and any other failure say nothing about
  /// whether the passkey is still an account's, and are never reported: forgetting one cannot be
  /// undone.
  func reportRejected(
    _ assertion: JSONValue, options: JSONValue, ceremony: any PasskeyCeremony, after error: any Error
  ) async {
    guard let failure = error as? WorkspaceError, failure.code == .credentialRejected,
      failure.details?["reason"]?.stringValue == Self.unknownCredentialReason,
      let relyingParty = try? WebAuthnJSON.assertionRequest(from: options).relyingParty,
      let id = (assertion["rawId"] ?? assertion["id"])?.stringValue,
      let credentialID = WebAuthnJSON.data(base64URL: id)
    else { return }
    await ceremony.reportUnknownCredential(relyingParty: relyingParty, credentialID: credentialID)
  }

  /// The hub's `details.reason` for a passkey no account holds, as the coordinator and the phone pass
  /// it on.
  static let unknownCredentialReason = "unknown_credential"

  /// "Cancel" on the question: back to the two buttons.
  public func cancelCreateAccount() {
    pendingRegistration = nil
    signInProgress = SignInProgress()
  }

  // MARK: Continue with Apple

  /// Continue with Apple. On the Mac, Apple's web flow: the coordinator starts the ceremony, the
  /// session shows Apple's page, and the redirect's one-time handoff goes back to the coordinator, which
  /// keeps the verifier. On the phone, Apple's native sheet against the hub's ceremony, through the
  /// host. A cancelled sheet shows nothing; the next tap starts a new ceremony.
  public func signInWithApple(using ceremony: any AppleCeremony) async {
    guard signInProgress.inFlight == nil else { return }
    let generation = accountGeneration
    let revision = accountStatusRevision
    pendingRegistration = nil
    signInProgress = SignInProgress(inFlight: .apple)
    do {
      let status: AccountStatus.Result
      switch try accountCalls() {
      case .host(let host):
        let begun = try await host.appleBegin()
        guard generation == accountGeneration, revision == accountStatusRevision else { return }
        guard let credential = try await ceremony.nativeSignIn(nonce: begun.nonce) else {
          throw SignInCanceled()
        }
        guard generation == accountGeneration, revision == accountStatusRevision else { return }
        status = try await host.signIn(apple: credential, ceremonyId: begun.ceremonyId)
      case .coordinator(let client):
        let start = try await client.request(AccountAppleStart.self, EmptyParams(), options: Self.signInCall)
        guard generation == accountGeneration, revision == accountStatusRevision else { return }
        let handoff = try await Self.webHandoff(ceremony, url: start.url, callback: start.callback)
        guard generation == accountGeneration, revision == accountStatusRevision else { return }
        status = try await client.request(
          AccountAppleFinish.self, AccountAppleFinish.Params(handoff: handoff), options: Self.signInMutation()
        )
      }
      guard acceptsSignInReply(status, generation: generation, revision: revision) else { return }
      signInProgress = SignInProgress()
      pendingRename = nil
      if accountStatus != status { applyAccountStatus(status) }
    } catch {
      guard generation == accountGeneration, revision == accountStatusRevision else { return }
      signInFailed(error)
    }
  }

  /// Run Apple's web flow for a start URL and answer the redirect's one-time handoff, and nothing else
  /// of it. A closed session or `?error=cancelled` (Cancel on Apple's page) is `SignInCanceled`; any
  /// other `?error=` is that code.
  static func webHandoff(
    _ ceremony: any AppleCeremony, url text: String, callback back: String
  ) async throws -> String {
    guard let url = URL(string: text), let back = AppleWebCallback(back) else {
      throw WorkspaceError(.protocolInvalid, "The sign-in address is not a URL.")
    }
    guard let callback = try await ceremony.webSignIn(url: url, callback: back) else {
      throw SignInCanceled()
    }
    let query = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
    guard let handoff = query.first(where: { $0.name == "handoff" })?.value, !handoff.isEmpty else {
      let error = query.first { $0.name == "error" }?.value
      // The hub sends `error=cancelled` when the person pressed Cancel on Apple's page.
      if error == "cancelled" { throw SignInCanceled() }
      let code = error.flatMap(ErrorCode.init(rawValue:))
      throw WorkspaceError(code ?? .credentialRejected, "Apple's sign-in did not finish.")
    }
    return handoff
  }

  // MARK: Links the app is handed

  /// A URL the app was opened with. A `b4app*://auth?handoff=` or `?error=` callback is dropped unread
  /// (true): a ceremony takes its callback from its own session, so one that arrives this way belongs
  /// to no ceremony, sign-in or link, and is never redeemed. Anything else is not the model's (false).
  @discardableResult
  public func openURL(_ url: URL) -> Bool {
    AuthCallback.isAuthCallback(url)
  }

  // MARK: Onboarding

  /// Continue on onboarding: names the account (1 to 200 characters once trimmed). A name outside
  /// that is never sent.
  public func completeProfile(fullName: String) async {
    guard FullName.isValid(fullName), !onboardingBusy else { return }
    let generation = accountGeneration
    let revision = accountStatusRevision
    let accountId = accountStatus?.account?.id
    onboardingBusy = true
    defer { if generation == accountGeneration { onboardingBusy = false } }
    onboardingFailure = nil
    let onboarding: Bool
    if case .needsOnboarding = accountState { onboarding = true } else { onboarding = false }
    do {
      let name = FullName.trimmed(fullName)
      let status = try await accountCalls().completeProfile(name)
      guard generation == accountGeneration, accountId == accountStatus?.account?.id,
        status.account?.id == accountId
      else { return }
      let replyIsCurrent = revision == accountStatusRevision
      let rename = onboarding ? pendingRename : nil
      pendingRename = nil
      if replyIsCurrent { applyAccountStatus(status) }
      // A new account on the Mac is offered "Add your iPhone" once, right after naming itself.
      if onboarding, !signInConfiguration.enrollmentOnly, accountState == .signedIn,
        accountSource == .coordinator,
        WorkspaceDevice.managesWorkspace
      {
        showAddPhone = true
      }
      // The passkey it signed up with takes the name, in place of the placeholder.
      if let rename, accountState == .signedIn {
        let currentName = accountStatus?.account?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let renameName = replyIsCurrent ? name : (currentName.flatMap { $0.isEmpty ? nil : $0 } ?? name)
        await rename.ceremony.renamePasskey(
          relyingParty: rename.relyingParty, userHandle: rename.userHandle, name: renameName)
      }
    } catch {
      guard generation == accountGeneration, revision == accountStatusRevision,
        accountId == accountStatus?.account?.id
      else { return }
      onboardingFailure = SignInCopy.accountFailure(for: WorkspaceError.from(error))
    }
  }

  // MARK: Log out

  /// Log out of the signed-in account. The pending draft is saved first (the coordinator buffers none).
  /// With a side connection (`sideTransportProvider`), both the draft save and the log-out go on it,
  /// in that order: one connection's commands are answered in order, so neither waits behind a slow
  /// `server.start` on the main one. The provider never starts a coordinator; with none running there
  /// is nothing to log out of, and the outcome says it could not be reached. The state follows the
  /// answer, or `account.changed`.
  public func logOut(stopWork: Bool) async -> LogOutOutcome {
    let generation = accountGeneration
    if accountSource == .host {
      // The phone runs no work of its own to stop: its host ends the session and empties the mirror.
      if let accountHost {
        let status = await accountHost.logOut()
        if generation == accountGeneration { applyAccountStatus(status) }
      } else {
        await hostLogOut?()
      }
      return .loggedOut
    }
    let params = AccountLogout.Params(stopWork: stopWork)
    // The coordinator bounds a log-out at 21 s; this waits a little longer for its answer.
    let options = RequestOptions(operationId: UUID().uuidString.lowercased(), timeout: .seconds(40))
    do {
      let status: AccountStatus.Result
      if let side = sideTransportProvider {
        let sideClient: WorkspaceClient
        do {
          sideClient = WorkspaceClient(transport: try await side())
          try await Self.ready(sideClient, within: sideReadyTimeout)
        } catch {
          return .failed(SignInCopy.coordinatorUnreachable)
        }
        defer { Task { await sideClient.close() } }
        await persistDrafts(using: sideClient, timeout: .seconds(10))
        status = try await sideClient.request(AccountLogout.self, params, options: options)
      } else {
        await persistDraftNow()
        status = try await signInClient().request(AccountLogout.self, params, options: options)
      }
      if generation == accountGeneration { applyAccountStatus(status) }
      return .loggedOut
    } catch {
      let failure = WorkspaceError.from(error)
      if failure.code == .workRunning,
        let work = try? failure.details?["work"]?.decode(WorkspaceActiveWork.Result.self)
      {
        return .workRunning(work)
      }
      return .failed(SignInCopy.accountFailure(for: failure))
    }
  }

  /// The client's hello, or a throw after `timeout` (with the client closed).
  private static func ready(_ client: WorkspaceClient, within timeout: Duration) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { _ = try await client.ready() }
      group.addTask {
        try await Task.sleep(for: timeout)
        // Closing ends the hello wait too, so the group can finish.
        await client.close()
        throw WorkspaceError(.endpointUnavailable, "The coordinator did not answer.")
      }
      defer { group.cancelAll() }
      try await group.next()
    }
  }

  // MARK: The left-open notice

  /// Dismiss "The last sign-out could not reach the hub; …". Only this clears it.
  public func dismissAccountNotice() async {
    guard let client else { return }
    let generation = accountGeneration
    let revision = accountStatusRevision
    guard
      let status = try? await client.request(
        AccountDismissNotice.self, EmptyParams(), options: Self.signInMutation())
    else { return }
    guard self.client === client, generation == accountGeneration, revision == accountStatusRevision else {
      return
    }
    accountNotice = nil
    applyAccountStatus(status, loadStore: false)
  }
}

// MARK: - Where the account calls go

/// The coordinator's `account.*` commands, or the same calls on a host that owns its account (the
/// phone). Only the flows both share go through here; Apple and log-out differ and branch themselves.
enum AccountCalls {
  case coordinator(WorkspaceClient)
  case host(any AccountHost)

  /// The hub's answer can take a while (the coordinator signs in and opens the account's store).
  private static func call() -> RequestOptions { RequestOptions(timeout: .seconds(60)) }
  private static func mutation() -> RequestOptions {
    RequestOptions(operationId: UUID().uuidString.lowercased(), timeout: .seconds(60))
  }

  func passkeyBegin() async throws -> AccountPasskeyBegin.Result {
    switch self {
    case .coordinator(let client):
      return try await client.request(AccountPasskeyBegin.self, EmptyParams(), options: Self.call())
    case .host(let host): return try await host.passkeyBegin()
    }
  }

  func passkeyFinish(_ params: AccountPasskeyFinish.Params) async throws -> AccountStatus.Result {
    switch self {
    case .coordinator(let client):
      return try await client.request(AccountPasskeyFinish.self, params, options: Self.mutation())
    case .host(let host): return try await host.signIn(passkey: params)
    }
  }

  func completeProfile(_ fullName: String) async throws -> AccountStatus.Result {
    switch self {
    case .coordinator(let client):
      return try await client.request(
        AccountCompleteProfile.self, AccountCompleteProfile.Params(fullName: fullName),
        options: Self.mutation())
    case .host(let host): return try await host.completeProfile(fullName: fullName)
    }
  }

  func devices() async throws -> [AccountDevice] {
    switch self {
    case .coordinator(let client):
      return try await client.request(AccountDevices.self, EmptyParams(), options: Self.call()).devices
    case .host(let host): return try await host.accountDevices()
    }
  }
  func revokeDevice(_ params: AccountRevokeDevice.Params) async throws {
    switch self {
    case .coordinator(let client):
      _ = try await client.request(AccountRevokeDevice.self, params, options: Self.mutation())
    case .host(let host): try await host.revokeDevice(params)
    }
  }

  func identities() async throws -> [AccountIdentity] {
    switch self {
    case .coordinator(let client):
      return try await client.request(AccountIdentities.self, EmptyParams(), options: Self.call()).identities
    case .host(let host): return try await host.identities()
    }
  }

  func stepUpBegin() async throws -> AccountStepUpBegin.Result {
    switch self {
    case .coordinator(let client):
      return try await client.request(AccountStepUpBegin.self, EmptyParams(), options: Self.call())
    case .host(let host): return try await host.stepUpPasskeyBegin()
    }
  }

  func addPasskeyBegin(stepUp: AccountStepUp?) async throws -> AccountAddPasskeyBegin.Result {
    switch self {
    case .coordinator(let client):
      return try await client.request(
        AccountAddPasskeyBegin.self, AccountStepUpParams(stepUp: stepUp), options: Self.call())
    case .host(let host): return try await host.addPasskeyBegin(stepUp: stepUp)
    }
  }

  func addPasskeyFinish(_ params: AccountAddPasskeyFinish.Params) async throws -> AccountIdentity {
    switch self {
    case .coordinator(let client):
      return try await client.request(AccountAddPasskeyFinish.self, params, options: Self.mutation()).identity
    case .host(let host): return try await host.addPasskeyFinish(params)
    }
  }

  func removeIdentity(_ id: String, stepUp: AccountStepUp?) async throws -> [AccountIdentity] {
    switch self {
    case .coordinator(let client):
      return try await client.request(
        AccountRemoveIdentity.self, AccountRemoveIdentity.Params(identityId: id, stepUp: stepUp),
        options: Self.mutation()
      ).identities
    case .host(let host): return try await host.removeIdentity(id: id, stepUp: stepUp)
    }
  }

  func deleteAccount(stepUp: AccountStepUp?) async throws -> AccountStatus.Result {
    switch self {
    case .coordinator(let client):
      return try await client.request(
        AccountDelete.self, AccountStepUpParams(stepUp: stepUp), options: Self.mutation())
    case .host(let host): return try await host.deleteAccount(stepUp: stepUp)
    }
  }
}
