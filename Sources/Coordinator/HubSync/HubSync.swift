import Foundation
import Synchronization
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

/// Pushes this Mac's change log to the hub it joined (M8a), and runs `HubPull`, which merges other
/// devices' edits back (M8b). The only owner of the `hubLink` row (the pull moves only its `cursor`) and
/// of the device token in the secret store.
///
/// Pushes run one at a time: after local writes (every published event is a nudge, coalesced over
/// 250 ms), every 30 s, on wake, and once at join. Each push sends the unsynced log in batches of at
/// most 500 rows or 8 MiB of body through `SyncFilter`, and marks rows synced only once the hub's
/// `acceptedThrough` covers them. A failure is recorded as `lastError` and never escapes a background
/// push; a 401 also stops the write- and timer-driven pushes until the next `join`. A change the hub
/// refuses (`rejected`) is covered by `acceptedThrough`, so it is marked synced like the rest and counted
/// in `lastError` ("2 changes refused by the hub: column_not_writable"); it never stalls the queue.
/// A push refused with `storage_ceiling` keeps its rows unsynced and holds the background pushes for as
/// long as the hub asks (an hour when it does not say); the pull and the relay link go on.
///
/// The pull starts with `start()` (when joined) or with a `join` after it, and stops with `leave()`,
/// `stop()`, or its own 401 (which also suspends background pushes until the next `join`).
///
/// The relay link (`HubLink`, M8c) starts and stops with the pull: on `start()` when joined, on `join`,
/// and it stops on `leave()`, `stop()`, and a 401 from a push or the pull. It uses the same `HubToken`,
/// so the Keychain is still asked once per run. `reconnectLink()` (the wake signal) reopens it at once.
///
/// Pairing a phone (`pair`, `pairStatus`) is `Pairing`'s; the "keep the Mac awake" preference and its
/// power assertion (`settings`, `updateSettings`) are `KeepAwake`'s. The assertion is held exactly while
/// the preference is on and this Mac is joined: it follows `start`, `join`, `leave`, and `stop`.
///
/// A 401 from a push, the pull, or the relay link (which reports it through its own `onUnauthorized`)
/// also calls `onUnauthorized` once, in a task of its own: the coordinator's `AccountManager` signs the
/// account out, which stops this actor, its pull, and its link, so the callback must never be awaited
/// from inside any of them. `close()` is that stop: after it nothing here sends another request.
///
/// The enrollment code, the pairing code (it appears only in `pair`'s result), the token, and the token's
/// `SecretRef` never appear in a log line, a status, or an error message.
public actor HubSync {
  public typealias APIFactory = @Sendable (URL, @escaping @Sendable () async throws -> String?) -> any HubAPI
  /// Builds the relay link for a hub URL and the device token's reader.
  public typealias LinkFactory = @Sendable (URL, @escaping @Sendable () async throws -> String?) -> HubLink

  /// Created only by this actor's real start/join factory paths. The marker owns no payload.
  final class ConfiguredClientOrigin: Sendable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable
  {
    private enum Installation: Equatable { case pending, installed, retired }
    private let installation = Mutex(Installation.pending)
    let identity = UUID()
    let hubIdentity: ObjectIdentifier
    let database: WorkspaceDatabase
    let baseURL: URL
    let rawReference: String
    let token: HubToken
    let api: any HubAPI
    private let credentials: HubCredentialSource
    private let configured: ConfiguredHubClient
    private let isFixture: Bool

    fileprivate init(
      hub: HubSync, database: WorkspaceDatabase, baseURL: URL, reference: SecretRef,
      store: any SecretStore, makeAPI: APIFactory?, hostedOrigin: URL?
    ) {
      hubIdentity = ObjectIdentifier(hub)
      self.database = database
      self.baseURL = baseURL
      rawReference = reference.rawValue
      let token = HubToken(store: store, ref: reference)
      self.token = token
      let credentials = HubCredentialSource { try await token.value() }
      self.credentials = credentials
      if let makeAPI {
        configured = .fixtureAPI(
          makeAPI(baseURL, { try await credentials.value() }), baseURL: baseURL, credentials: credentials)
        isFixture = true
      } else {
        configured = .liveHTTP(baseURL: baseURL, credentials: credentials, hostedOrigin: hostedOrigin)
        isFixture = false
      }
      api = configured.api
    }

    func verificationAPI() throws -> any HubAPI {
      if isFixture {
        try configured.requireBinding(baseURL: baseURL, credentials: credentials)
      } else {
        _ = try configured.requireHTTPProofSource(baseURL: baseURL, credentials: credentials)
      }
      return api
    }

    var description: String { "ConfiguredClientOrigin(redacted)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }

    func requireInstalledMemory() throws {
      let installed = installation.withLock { $0 == .installed }
      guard installed else { throw ProtocolSyncAdmission.comparisonFailure }
    }

    fileprivate func installMemory() throws {
      let installed = installation.withLock { state -> Bool in
        guard state == .pending else { return false }
        state = .installed
        return true
      }
      guard installed else { throw ProtocolSyncAdmission.comparisonFailure }
    }

    fileprivate func retireMemory() {
      installation.withLock { $0 = .retired }
    }
  }

  static let batchRows = 500
  static let batchBytes = 8 * 1024 * 1024

  private let database: WorkspaceDatabase
  private let secretStore: any SecretStore
  private let eventLog: EventLog
  private let makeAPI: APIFactory?
  private let makeLink: LinkFactory?
  private let onUnauthorized: (@Sendable () async -> Void)?
  private let currentAccount: (@Sendable (Bool) -> AccountRow?)?
  private var protocolAdmission: ProtocolSyncAdmission?
  private var claimedOrigin: UUID?
  private let logger = Log.logger("hub")

  private var configuredClient: ConfiguredClientOrigin?
  private var api: (any HubAPI)? { configuredClient?.api }
  /// The joined hub's base URL, for the relay link.
  private var baseURL: URL? { configuredClient?.baseURL }
  /// Whose site a pairing link names, and whose hub that site implies.
  private let flavor: Flavor
  /// The relay link while joined (kept after a 401 stops it, so `status` says why); nil when not joined
  /// or when no `makeLink` was given.
  private var link: HubLink?
  /// The link's token, kept in memory once read (`HubToken`); nil when not joined.
  private var token: HubToken? { configuredClient?.token }
  /// Set by a 401; cleared by `join`. Background pushes skip while it is set.
  private var suspended = false
  /// Set by a `storage_ceiling` refusal; cleared by a push the hub accepts, `join`, and `leave`.
  /// Background pushes skip until it passes.
  private var pushHeldUntil: Date?
  /// Set once a 401 has been reported through `onUnauthorized`, so it is reported once.
  private var reportedUnauthorized = false
  /// Set by `close()`: the account is gone, and nothing here talks to the hub again.
  private var closed = false
  private var joining = false
  private var inFlight: Task<Int, any Error>?
  private var nudgeTask: Task<Void, Never>?
  private var timerTask: Task<Void, Never>?
  private var pendingNudge: Task<Void, Never>?
  private var started = false
  private var pull: HubPull?
  /// Identifies the running pull, so a callback from one that has since been replaced is ignored.
  private var pullGeneration = UUID()
  /// The hub user's display name: from the enrollment, or `/v1/me` once a start finds a link. Kept in
  /// memory only, so the link table needs no migration.
  private var displayName: String?
  private var fetchingName = false
  private let pairing: Pairing
  private let keepAwake: KeepAwake

  /// `lastError` while the hub refuses pushes with `storage_ceiling`.
  static let storageCeilingNotice =
    "The hub is not accepting more history from this account. Work on this Mac is unaffected, and history not yet at the hub stays on this Mac."
  /// How long a `storage_ceiling` refusal without `retryAfterMs` holds the background pushes.
  private static let defaultPushHoldMs = 3_600_000

  /// The local setting that holds the "keep the Mac awake" preference.
  static let keepAwakeKey = "keepAwake"

  /// `pairing` and `powerAssertions` are for tests: a manual poll clock and a fake power assertion.
  /// `onUnauthorized` is called (once, unawaited) when the hub refuses the token.
  init(
    database: WorkspaceDatabase, secretStore: any SecretStore, eventLog: EventLog,
    makeAPI: APIFactory? = nil, makeLink: LinkFactory? = nil,
    pairing: Pairing = Pairing(), powerAssertions: any PowerAssertions = IOKitPowerAssertions(),
    flavor: Flavor = .current, currentAccount: (@Sendable (Bool) -> AccountRow?)? = nil,
    onUnauthorized: (@Sendable () async -> Void)? = nil
  ) {
    self.flavor = flavor
    self.database = database
    self.secretStore = secretStore
    self.eventLog = eventLog
    self.makeAPI = makeAPI
    self.makeLink = flavor == .hosted ? nil : makeLink
    self.onUnauthorized = onUnauthorized
    self.currentAccount = currentAccount
    self.pairing = pairing
    self.keepAwake = KeepAwake(assertions: powerAssertions)
  }

  private func makeConfiguredClient(baseURL: URL, reference: SecretRef) -> ConfiguredClientOrigin {
    ConfiguredClientOrigin(
      hub: self, database: database, baseURL: baseURL, reference: reference,
      store: secretStore, makeAPI: makeAPI, hostedOrigin: flavor == .hosted ? flavor.hubURL : nil)
  }

  private func installConfiguredClient(_ origin: ConfiguredClientOrigin) throws {
    guard origin.hubIdentity == ObjectIdentifier(self), origin.database === database else {
      throw ProtocolSyncAdmission.comparisonFailure
    }
    let displaced = configuredClient
    displaced?.retireMemory()
    try origin.installMemory()
    configuredClient = origin
    protocolAdmission = nil
    claimedOrigin = nil
    withExtendedLifetime(displaced) {}
  }

  @discardableResult
  private func clearConfiguredClient() -> ConfiguredClientOrigin? {
    let displaced = configuredClient
    displaced?.retireMemory()
    configuredClient = nil
    protocolAdmission = nil
    claimedOrigin = nil
    return displaced
  }

  /// A v2 store needs a proof from this exact configured client and current account. A cached
  /// proof remains usable across a temporary outage while its owner and native facts still match.
  private func admitSync(
    _ origin: ConfiguredClientOrigin, finalPush: Bool = false
  ) async throws -> ProtocolSyncAdmission? {
    try origin.requireInstalledMemory()
    if !finalPush, let cached = protocolAdmission, cached.origin === origin,
      (try? cached.requireCurrent()) != nil
    {
      return cached
    }
    guard let link = try database.hubLink(), link.tokenRef.utf8.elementsEqual(origin.rawReference.utf8)
    else { throw ProtocolSyncAdmission.comparisonFailure }
    guard let currentAccount else {
      guard try database.protocolSyncRequirement() == .legacyOnly else {
        throw ProtocolSyncAdmission.requiresProtocolTwo
      }
      return nil
    }
    let base = try HubURL.canonical(origin.baseURL.absoluteString)
    guard let account = currentAccount(finalPush), account.database == database.endpoint.database,
      account.tokenRef?.utf8.elementsEqual(origin.rawReference.utf8) == true,
      account.deviceId.utf8.elementsEqual(link.deviceId.utf8),
      try HubURL.canonical(account.hubURL).utf8.elementsEqual(base.utf8),
      try HubURL.canonical(link.url).utf8.elementsEqual(base.utf8)
    else { throw ProtocolSyncAdmission.comparisonFailure }
    let checkOwner: @Sendable () throws -> Void = {
      try origin.requireInstalledMemory()
      guard let active = currentAccount(finalPush), active.id.utf8.elementsEqual(account.id.utf8),
        active.database.utf8.elementsEqual(account.database.utf8),
        active.hubURL.utf8.elementsEqual(account.hubURL.utf8),
        active.hubUserId.utf8.elementsEqual(account.hubUserId.utf8),
        active.deviceId.utf8.elementsEqual(account.deviceId.utf8),
        active.tokenRef?.utf8.elementsEqual(origin.rawReference.utf8) == true
      else { throw ProtocolSyncAdmission.comparisonFailure }
    }
    if finalPush, let cached = protocolAdmission, cached.origin === origin {
      let observedUser = cached.snapshot.observation?.binding.hubUserID
      if observedUser == nil || observedUser?.utf8.elementsEqual(account.hubUserId.utf8) == true {
        let admitted = ProtocolSyncAdmission(
          snapshot: cached.snapshot, origin: origin, checkOwner: checkOwner)
        if (try? admitted.requireCurrent()) != nil { return admitted }
      }
    }
    try checkOwner()
    let requirement = try database.protocolSyncRequirement()
    let membership = try ProtocolNativeMembership(
      canonicalHubBase: link.url, deviceID: link.deviceId, linkJoinedAt: link.joinedAt)
    let anchor = try database.captureProtocolVerification(
      accountID: account.id, expectedMembership: membership)
    try database.compareOriginalLinkedCredentialReference(
      expectedSnapshot: anchor, expectedTokenRef: origin.rawReference)
    let snapshot: ProtocolVerificationSnapshot
    if requirement == .protocolTwo || !finalPush {
      let readiness: HubReadiness
      let org: String
      let memory = ProtocolProofMemoryAdmission(checkOwner)
      do {
        (readiness, org) = try await ProtocolSyncAdmission.verify(
          api: try origin.verificationAPI(), userID: account.hubUserId, deviceID: link.deviceId,
          requireCurrent: {
            try checkOwner()
            guard let current = try origin.database.hubLink(),
              current.tokenRef.utf8.elementsEqual(origin.rawReference.utf8),
              current.url.utf8.elementsEqual(link.url.utf8),
              current.deviceId.utf8.elementsEqual(link.deviceId.utf8),
              current.joinedAt.utf8.elementsEqual(link.joinedAt.utf8)
            else { throw ProtocolSyncAdmission.comparisonFailure }
          })
      } catch {
        try checkOwner()
        let unavailable = ProtocolSyncAdmission.isUnavailable(error)
        let retained: ProtocolVerificationSnapshot
        if !unavailable, let binding = anchor.observation?.binding {
          let receipt = database.fenceProtocolVerification(
            expectedSnapshot: anchor, expectedBinding: binding, expectedTokenRef: origin.rawReference,
            memoryAdmission: memory)
          retained = try receipt.currentSuccessor(
            expectedSnapshot: anchor, expectedTokenRef: origin.rawReference, memoryAdmission: memory)
        } else {
          retained = anchor
        }
        let observedUser = retained.observation?.binding.hubUserID
        let sameUser = observedUser?.utf8.elementsEqual(account.hubUserId.utf8) == true
        let offlineProof = unavailable && sameUser && retained.wasObservedWithCredential(origin.rawReference)
        guard requirement == .legacyOnly || offlineProof else { throw error }
        let admitted = ProtocolSyncAdmission(snapshot: retained, origin: origin, checkOwner: checkOwner)
        try admitted.requireCurrent()
        if !finalPush { protocolAdmission = admitted }
        return admitted
      }
      try checkOwner()
      if let cached = protocolAdmission, cached.origin === origin,
        !finalPush, cached.snapshot.wasObservedWithCredential(origin.rawReference),
        (try? cached.requireCurrent()) != nil
      {
        return cached
      }
      let binding = try ProtocolMembershipBinding(
        accountID: account.id, canonicalHubBase: origin.baseURL.absoluteString,
        hubUserID: account.hubUserId, hubOrgID: org, deviceID: link.deviceId,
        databaseName: account.database, linkJoinedAt: link.joinedAt)
      let observation = try ProtocolVerificationObservation(
        binding: binding, reportedMinimum: readiness.minClientProtocol,
        reportedVersion: readiness.supportedClientProtocol ?? 0, healthy: readiness.reportsActiveProtocolTwo)
      let bound = database.prepareProtocolVerification(
        expectedSnapshot: anchor, expectedBinding: binding, expectedTokenRef: origin.rawReference,
        memoryAdmission: memory)
      let predecessor = try bound.currentSuccessor(
        expectedSnapshot: anchor, expectedTokenRef: origin.rawReference, memoryAdmission: memory)
      let committed = database.commitObservedProtocolFact(
        expectedSnapshot: predecessor, expectedBindingReceipt: bound, observation: observation,
        expectedTokenRef: origin.rawReference, memoryAdmission: memory)
      snapshot = try committed.currentSuccessor(
        expectedSnapshot: predecessor, expectedTokenRef: origin.rawReference, memoryAdmission: memory)
    } else {
      snapshot = anchor
    }
    let admitted = ProtocolSyncAdmission(snapshot: snapshot, origin: origin, checkOwner: checkOwner)
    try admitted.requireCurrent()
    if !finalPush { protocolAdmission = admitted }
    return admitted
  }

  // MARK: - Lifecycle

  /// Load the link (if this Mac has joined), tag local writes with its device id, re-announce this
  /// Mac's rows if its device changed since it last did (D-184), and start the write nudge and the
  /// 30 s timer.
  public func start() async {
    guard !closed, !started else { return }
    started = true
    do {
      if let link = try database.hubLink() {
        if let url = try? flavor.checkedHub(link.url), let ref = SecretRef(rawValue: link.tokenRef) {
          database.deviceId = link.deviceId
          let origin = makeConfiguredClient(baseURL: url, reference: ref)
          try installConfiguredClient(origin)
        } else {
          logger.error("the stored hub link is unreadable; not pushing")
        }
      }
    } catch {
      logger.error("could not load the hub link: \(String(describing: error), privacy: .public)")
    }
    refreshKeepAwake()
    if let link = try? database.hubLink(), api != nil {
      startPull(deviceId: link.deviceId)
      await startLink()
      fetchDisplayNameIfMissing()
    }
    let events = await eventLog.subscribe().events
    guard started, !closed else { return }
    if api != nil { nudge() }
    nudgeTask = Task { [weak self] in
      for await _ in events {
        guard let self else { return }
        await self.nudge()
      }
    }
    timerTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(30))
        guard let self, !Task.isCancelled else { return }
        await self.backgroundPush(reason: "timer")
      }
    }
  }

  /// Stop the nudge, the timer, and the pull, waiting for the pull to end.
  public func stop() async {
    started = false
    nudgeTask?.cancel()
    timerTask?.cancel()
    pendingNudge?.cancel()
    nudgeTask = nil
    timerTask = nil
    pendingNudge = nil
    await stopPull()
    await link?.stop()
    await pairing.reset()
    keepAwake.release()
  }

  /// Stop for good, as the account's scope closes: `stop()`, then forget the client and the token, so
  /// no push, pull, link, pairing, or name lookup sends another request. A push already in flight
  /// ends at its current request.
  public func close() async {
    closed = true
    configuredClient?.retireMemory()
    // A push the hub never answers is not waited for: its request is cancelled.
    inFlight?.cancel()
    await stop()
    clearConfiguredClient()
  }

  /// `GET /v1/me` with this Mac's token (the account manager refreshes the account's names with it).
  public func me() async throws -> MeResponse {
    try await client().me()
  }

  /// The hub client with this Mac's token, for the account commands (`account.identities` and the
  /// rest); `protocol_invalid` when this account has joined no hub, `signed_out` once closed.
  func client() throws -> any HubAPI {
    guard !closed else { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
    guard let api else { throw WorkspaceError(.protocolInvalid, "Join a hub first") }
    return api
  }

  /// Reuse the installed Hub client only after admission for this account, Hub and
  /// writer device. Check again for each request, including between plan and commit.
  func projectClient(
    accountID: String, userID: String, deviceID: String, hubURL: String
  ) async throws -> any ProjectSyncAPI {
    guard !closed, !suspended, let origin = configuredClient,
      let account = currentAccount?(false), account.id.utf8.elementsEqual(accountID.utf8),
      account.hubUserId.utf8.elementsEqual(userID.utf8), account.deviceId.utf8.elementsEqual(deviceID.utf8),
      account.hubURL.utf8.elementsEqual(hubURL.utf8),
      let client = origin.api as? any ProjectSyncAPI,
      let proof = try await admitSync(origin), !closed, !suspended, configuredClient === origin
    else { throw WorkspaceError(.authRequired, "Sign in to the original Hub on this Mac.") }
    try proof.requireCurrent()
    // The normal change feed can admit legacy stores without a v2 identity
    // observation. Transferring source additionally requires the exact owner.
    if !proof.snapshot.wasObservedWithCredential(origin.rawReference)
      || proof.snapshot.observation?.binding.hubUserID.utf8.elementsEqual(userID.utf8) != true
    {
      let identity = try await origin.api.me()
      guard identity.userId?.utf8.elementsEqual(userID.utf8) == true,
        identity.deviceId.utf8.elementsEqual(deviceID.utf8),
        !closed, !suspended, configuredClient === origin
      else { throw ProtocolSyncAdmission.comparisonFailure }
      try proof.requireCurrent()
    }
    return client
  }

  /// Whether this account has a hub to talk to.
  var isJoined: Bool { api != nil && !closed }

  /// `DELETE /v1/sessions/self`: log out at the hub (the device stays enrolled). Nothing to end when
  /// this account has joined no hub. A 401 means the session is already gone.
  func endSession() async throws {
    guard let api, !closed else { return }
    do {
      try await api.endSession()
    } catch let error as HubError where error.code == "unauthorized" {
      return
    }
  }

  // MARK: - Commands

  public func join(url: String, code: String, deviceName: String) async throws -> HubStatus.Result {
    guard !closed else { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
    let base = try flavor.checkedHub(url)
    let linked = try database.hubLink() != nil
    if joining || linked {
      throw WorkspaceError(
        .protocolInvalid, "This Mac has already joined a hub; run `agent-workspace hub leave` first.")
    }
    // The actor is reentrant across the enroll call; a second join must not enroll a second device.
    joining = true
    defer { joining = false }
    guard try database.protocolSyncRequirement() == .legacyOnly else {
      throw ProtocolSyncAdmission.requiresProtocolTwo
    }
    let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw WorkspaceError(.protocolInvalid, "The device name is empty.") }
    let ref = SecretRef.make()
    let origin = makeConfiguredClient(baseURL: base, reference: ref)
    let api = origin.api
    let enrolled: EnrollResponse
    do {
      enrolled = try await api.enroll(EnrollRequest(code: code, deviceName: name, platform: "macos"))
    } catch let error as HubError {
      throw Self.workspaceError(error, doing: "join the hub")
    }
    // A close while the enroll was out owns this actor now: store nothing, hold no assertion, push nothing.
    guard !closed else { throw WorkspaceError(.signedOut, AccountManager.signedOutMessage) }
    try await secretStore.put(ref, value: enrolled.token)
    do {
      try database.saveLegacyHubLink(
        WorkspaceDatabase.HubLink(
          url: base.absoluteString, deviceId: enrolled.deviceId, deviceName: name, tokenRef: ref.rawValue,
          orgSlug: enrolled.org.slug, username: enrolled.user.username, joinedAt: Timestamp.now()),
        membershipChange: .preserveIfUnchanged)
      try database.saveDevice(id: enrolled.deviceId, name: name)
    } catch {
      _ = try? await secretStore.remove(ref)
      throw error
    }
    guard !closed else {
      _ = try? await secretStore.remove(ref)
      throw WorkspaceError(.signedOut, AccountManager.signedOutMessage)
    }
    database.deviceId = enrolled.deviceId
    // The token was just stored, so it is known without asking the Keychain.
    origin.token.remember(enrolled.token)
    try installConfiguredClient(origin)
    displayName = enrolled.user.displayName
    suspended = false
    pushHeldUntil = nil
    reportedUnauthorized = false
    refreshKeepAwake()
    logger.info(
      "joined \(base.host ?? "hub", privacy: .public) as device \(enrolled.deviceId, privacy: .public)")
    do {
      _ = try await pushNow()
    } catch {
      // Recorded as lastError; the join itself succeeded.
    }
    startPull(deviceId: enrolled.deviceId)
    await startLink()
    return try await status()
  }

  public func status() async throws -> HubStatus.Result {
    let unsynced = try database.unsyncedChangeCount()
    guard let link = try database.hubLink() else {
      return HubStatus.Result(joined: false, unsyncedChanges: unsynced, keepAwakeHeld: keepAwake.isHeld)
    }
    var lastError = link.lastError
    if let since = token?.waitingSince {
      lastError =
        "Waiting since \(since) for Keychain access to the hub token; answer the Keychain prompt on this Mac."
    }
    let relay = await self.link?.status()
    return HubStatus.Result(
      joined: true, url: link.url, deviceId: link.deviceId, deviceName: link.deviceName,
      orgSlug: link.orgSlug, username: link.username, displayName: displayName, unsyncedChanges: unsynced,
      lastPushAt: link.lastPushAt, lastError: lastError, link: relay,
      keepAwakeHeld: keepAwake.isHeld,
      refusal: Self.refusal(lastError: link.lastError, relay: relay, pushesHeld: pushesHeld))
  }

  /// What the hub is refusing this account, from what the last push or pull recorded. A suspension is
  /// over once the relay link is up again, which the hub allows only for an account in good standing;
  /// the recorded error can outlive it by a pull's backoff.
  static func refusal(lastError: String?, relay: HubLinkStatus?, pushesHeld: Bool) -> HubRefusal? {
    if relay?.state != .connected, let lastError,
      lastError.contains(" \(HubError.accountSuspended): ")
    {
      return .accountSuspended
    }
    return pushesHeld ? .storageCeiling : nil
  }

  // MARK: - Pairing and settings

  /// Mint a code that pairs a phone and start watching for it to be used. The code is in the result and
  /// nowhere else. The result carries the site's pairing link only when this Mac is joined to its
  /// flavour's hub: the link names no hub, so on any other it would send the phone to the wrong one.
  public func pair() async throws -> HubPair.Result {
    guard flavor != .hosted else {
      throw WorkspaceError(.unsupportedCapability, "Phone pairing is unavailable in the private Mac beta.")
    }
    guard let api, let baseURL, try database.hubLink() != nil else {
      throw WorkspaceError(.protocolInvalid, "Join a hub first")
    }
    var minted: HubPair.Result
    do {
      minted = try await pairing.mint(api: api, fallbackURL: baseURL)
    } catch let error as HubError {
      throw Self.workspaceError(error, doing: "pair a phone")
    }
    if Self.isFlavorHub(baseURL, flavor) {
      minted.link = PairLink.make(siteDomain: flavor.siteDomain, code: minted.code).absoluteString
    }
    return minted
  }

  /// `joined` and the flavour's hub are one hub, compared canonically (scheme and host case, a
  /// trailing `/`).
  static func isFlavorHub(_ joined: URL, _ flavor: Flavor) -> Bool {
    guard let joined = try? HubURL.canonical(joined.absoluteString),
      let own = try? HubURL.canonical(flavor.hubURL.absoluteString)
    else { return false }
    return joined == own
  }

  public func pairStatus() async -> HubPairStatus.Result {
    await pairing.status()
  }

  /// This Mac's preferences; "keep the Mac awake" is on until set off.
  public func settings() throws -> SettingsRead.Result {
    SettingsRead.Result(keepAwake: try keepAwakeEnabled())
  }

  public func updateSettings(_ params: SettingsUpdate.Params) throws -> SettingsRead.Result {
    if let keepAwake = params.keepAwake {
      try database.setSetting(key: Self.keepAwakeKey, value: .bool(keepAwake))
      refreshKeepAwake()
    }
    return try settings()
  }

  /// Whether the "keep the Mac awake" power assertion is held right now.
  public func keepAwakeHeld() -> Bool { keepAwake.isHeld }

  private func keepAwakeEnabled() throws -> Bool {
    if flavor == .hosted { return false }
    return try database.settings(key: Self.keepAwakeKey)?.boolValue ?? true
  }

  /// Holds the assertion exactly while the preference is on and this Mac is joined. A preference that
  /// cannot be read counts as the default, on.
  private func refreshKeepAwake() {
    keepAwake.apply(enabled: (try? keepAwakeEnabled()) ?? true, joined: api != nil)
  }

  /// Ask `/v1/me` while the name is unknown: at start, and again after each successful push or pull,
  /// so a start before the network was up still gets the name.
  private func fetchDisplayNameIfMissing() {
    guard displayName == nil, !fetchingName, let api else { return }
    fetchingName = true
    Task { await fetchDisplayName(api) }
  }

  private func fetchDisplayName(_ api: any HubAPI) async {
    defer { fetchingName = false }
    do {
      let me = try await api.me()
      // A leave or a new join while the request was out owns the name now.
      guard self.api != nil, displayName == nil else { return }
      displayName = me.user.displayName
    } catch {
      logger.debug("could not read the hub user's name: \(Self.describe(error), privacy: .public)")
    }
  }

  /// Revoke this device at the hub (best effort), forget the token, clear the link, and record later
  /// writes as `local` again.
  public func leave() async throws {
    guard let link = try database.hubLink() else { return }
    await stopPull()
    await self.link?.stop()
    self.link = nil
    let originalClient = clearConfiguredClient()
    defer { withExtendedLifetime(originalClient) {} }
    let api = originalClient?.api
    displayName = nil
    suspended = false
    pushHeldUntil = nil
    refreshKeepAwake()
    await pairing.reset()
    await waitForPush()
    if let api {
      do {
        try await api.revokeSelf()
      } catch {
        logger.warning("could not revoke this device at the hub: \(Self.describe(error), privacy: .public)")
      }
    }
    if let ref = SecretRef(rawValue: link.tokenRef) { _ = try await secretStore.remove(ref) }
    try database.clearHubLink()
    database.deviceId = "local"
    logger.info("left the hub")
  }

  /// Push every unsynced change now. Returns the number of rows the hub accepted (0 when this Mac has
  /// not joined). Throws the push failure after recording it as `lastError`.
  @discardableResult
  public func pushNow() async throws -> Int {
    try await push(finalPush: false)
  }

  /// The logout path has closed ordinary work admission and still owns this account's link.
  func pushBeforeLogout() async throws -> Int {
    try await push(finalPush: true)
  }

  private func push(finalPush: Bool) async throws -> Int {
    // Observe idleness and install the next push in the same turn of this actor.
    while let running = inFlight {
      _ = try? await running.value
      if inFlight == running { inFlight = nil }
    }
    let task = Task { try await self.drain(finalPush: finalPush) }
    inFlight = task
    defer { if inFlight == task { inFlight = nil } }
    return try await task.value
  }

  /// Wait until no push is running (one that starts while waiting is waited for too).
  private func waitForPush() async {
    while let running = inFlight {
      _ = try? await running.value
      if inFlight == running { inFlight = nil }
    }
  }

  // MARK: - Pushing

  /// Whether a `storage_ceiling` refusal still holds the background pushes.
  private var pushesHeld: Bool { pushHeldUntil.map { $0 > Date() } ?? false }

  /// Coalesce local writes, including those with no workspace event, into the next push.
  func nudge() {
    guard pendingNudge == nil, api != nil, !suspended, !pushesHeld else { return }
    pendingNudge = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard let self, !Task.isCancelled else { return }
      await self.firePendingNudge()
    }
  }

  private func firePendingNudge() async {
    pendingNudge = nil
    await backgroundPush(reason: "write")
  }

  /// A push nobody waits for: the wake handler, the timer, and the write nudge.
  func backgroundPush(reason: String) async {
    // The push running now may be refused, which holds this one too.
    await waitForPush()
    guard api != nil, !suspended, !pushesHeld else { return }
    do {
      _ = try await pushNow()
    } catch {
      logger.warning("\(reason, privacy: .public) push failed: \(Self.describe(error), privacy: .public)")
    }
  }

  private func drain(finalPush: Bool) async throws -> Int {
    guard let origin = configuredClient else { return 0 }
    let api = origin.api
    var accepted = 0
    var pushed = false
    var refused: [RejectedChange] = []
    do {
      while !closed {
        let admission = try await admitSync(origin, finalPush: finalPush)
        if claimedOrigin != origin.identity {
          if let admission {
            try database.claimOwnedRows(
              expectedProtocolSnapshot: admission.snapshot, expectedTokenRef: origin.rawReference,
              requireOwner: admission.checkOwner)
          } else {
            try database.claimOwnedRows()
          }
          claimedOrigin = origin.identity
        }
        let records = try database.unsyncedChanges(limit: Self.batchRows)
        guard !records.isEmpty else { break }
        let (batch, through) = Self.batch(records)
        guard let last = batch.last else {
          // Nothing in this window may leave the Mac.
          try markSynced(through: through, admission: admission, origin: origin)
          continue
        }
        try admission?.requireCurrent()
        let response = try await api.push(batch)
        pushed = true
        // `through` also covers filtered rows after the last one sent; they never travel.
        let covered = response.acceptedThrough >= last.deviceSeq ? through : response.acceptedThrough
        guard covered >= records[0].seq else {
          throw HubError(
            kind: "execution_error", code: "not_accepted",
            message: "The hub accepted through \(response.acceptedThrough), before this batch.",
            status: 200)
        }
        // A refused change is final and covered by `acceptedThrough`: it leaves the queue with the rest.
        try markSynced(through: covered, admission: admission, origin: origin)
        accepted += batch.filter { $0.deviceSeq <= covered }.count
        refused += response.rejected
      }
      if pushed {
        let message = Self.refusalMessage(refused)
        if let message { logger.warning("\(message, privacy: .public)") }
        pushHeldUntil = nil
        try record(error: message, pushed: true, origin: origin)
      }
      return accepted
    } catch {
      if configuredClient === origin, (error as? HubError)?.code == "unauthorized" {
        suspended = true
        await link?.stop()
        reportUnauthorized()
      }
      var message = Self.describe(error)
      if configuredClient === origin, let refusal = error as? HubError,
        refusal.code == HubError.storageCeiling
      {
        let hold = Double(refusal.retryAfterMs ?? Self.defaultPushHoldMs) / 1000
        pushHeldUntil = Date().addingTimeInterval(hold)
        message = Self.storageCeilingNotice
      }
      try? record(error: message, pushed: false, origin: origin)
      throw error
    }
  }

  private func markSynced(
    through: Int, admission: ProtocolSyncAdmission?, origin: ConfiguredClientOrigin
  ) throws {
    try origin.requireInstalledMemory()
    if let admission {
      try database.markSynced(
        through: through, expectedProtocolSnapshot: admission.snapshot, expectedTokenRef: origin.rawReference,
        requireOwner: admission.checkOwner)
    } else {
      try database.markSynced(through: through)
    }
  }

  /// The longest prefix of `records` that fits one push (at most `batchRows` changes and
  /// `batchBytes` of body, but always at least one change), and the last `seq` it covers, filtered
  /// rows included.
  static func batch(_ records: [ChangeRecord]) -> (changes: [SyncChange], through: Int) {
    var changes: [SyncChange] = []
    var bytes = 16  // {"changes":[]}
    var through = records.first.map { $0.seq - 1 } ?? 0
    for record in records {
      guard let change = SyncFilter.outbound(record) else {
        through = record.seq
        continue
      }
      let size = ((try? JSONCoding.encoder.encode(change).count) ?? 0) + 1
      if !changes.isEmpty, changes.count >= batchRows || bytes + size > batchBytes { break }
      changes.append(change)
      bytes += size
      through = record.seq
    }
    return (changes, through)
  }

  /// "2 changes refused by the hub: column_not_writable", or nil when nothing was refused.
  static func refusalMessage(_ rejected: [RejectedChange]) -> String? {
    guard !rejected.isEmpty else { return nil }
    let codes = Set(rejected.map(\.code)).sorted().joined(separator: ", ")
    let noun = rejected.count == 1 ? "change" : "changes"
    return "\(rejected.count) \(noun) refused by the hub: \(codes)"
  }

  // MARK: - Pulling

  /// Start the pull loop for this device, when `start()` has run and none is running.
  private func startPull(deviceId: String) {
    guard started, pull == nil, let origin = configuredClient else { return }
    let generation = UUID()
    let pull = HubPull(
      database: database, api: origin.api, eventLog: eventLog, ownDeviceId: deviceId,
      onError: { [weak self] message in await self?.recordPull(error: message, generation: generation) },
      onUnauthorized: { [weak self] message in await self?.pullUnauthorized(message, generation: generation) }
    )
    self.pull = pull
    pullGeneration = generation
    let admit: @Sendable () async throws -> ProtocolSyncAdmission? = { [weak self] in
      guard let self else { throw ProtocolSyncAdmission.comparisonFailure }
      return try await self.admitSync(origin)
    }
    Task { await pull.launch(admission: admit) }
  }

  private func stopPull() async {
    guard let pull else { return }
    self.pull = nil
    await pull.stop()
  }

  private static let pullErrorPrefix = "Pull: "

  /// A pull failure is shown as `lastError` until a pull succeeds again (or a push records its own).
  /// While pushes are held none will, so the ceiling's notice is put back here.
  private func recordPull(error: String?, generation: UUID) {
    guard generation == pullGeneration, pull != nil, let origin = configuredClient,
      let link = try? database.hubLink()
    else { return }
    if error == nil { fetchDisplayNameIfMissing() }
    if error != nil || link.lastError?.hasPrefix(Self.pullErrorPrefix) == true {
      try? database.recordHubSyncStatus(
        expectedTokenRef: origin.rawReference,
        error: error.map { Self.pullErrorPrefix + $0 } ?? (pushesHeld ? Self.storageCeilingNotice : nil))
    }
  }

  /// The pull loop has ended on a 401; it must not be awaited here (it is waiting for this call).
  private func pullUnauthorized(_ message: String, generation: UUID) async {
    guard generation == pullGeneration, pull != nil else { return }
    recordPull(error: message, generation: generation)
    pull = nil
    suspended = true
    await link?.stop()
    reportUnauthorized()
  }

  /// Tell the owner, once and without waiting, that the hub refused the token: the owner stops this
  /// actor (and the pull loop that may be the caller), so awaiting it here would deadlock.
  private func reportUnauthorized() {
    guard !reportedUnauthorized, !closed, let onUnauthorized else { return }
    reportedUnauthorized = true
    Task { await onUnauthorized() }
  }

  // MARK: - Relay link

  /// Start the relay link for the joined hub, when `start()` has run, a link factory was given, and no
  /// 401 has suspended this Mac. A join replaces an earlier link (it carries the old token).
  private func startLink() async {
    guard started, !suspended, let makeLink, let origin = configuredClient else { return }
    if let link { await link.stop() }
    guard configuredClient === origin, started, !suspended else { return }
    let link = makeLink(origin.baseURL) { [weak self] in
      guard let self else { throw ProtocolSyncAdmission.comparisonFailure }
      let admission = try await self.admitSync(origin)
      let token = try await origin.token.value()
      try admission?.requireCurrent()
      try origin.requireInstalledMemory()
      return token
    }
    self.link = link
    await link.start { [weak self] in
      guard let self else { throw ProtocolSyncAdmission.comparisonFailure }
      let admission = try await self.admitSync(origin)
      try admission?.requireCurrent()
      try origin.requireInstalledMemory()
    }
  }

  /// The relay link's status while joined; nil when not joined.
  public func linkStatus() async -> HubLinkStatus? {
    await link?.status()
  }

  /// Reopen the relay link at once (the Mac woke up), skipping its backoff.
  public func reconnectLink() async {
    protocolAdmission = nil
    await link?.reconnectNow()
  }

  private func record(error: String?, pushed: Bool, origin: ConfiguredClientOrigin) throws {
    try origin.requireInstalledMemory()
    if error == nil, pushed { fetchDisplayNameIfMissing() }
    try database.recordHubSyncStatus(
      expectedTokenRef: origin.rawReference, error: error, pushedAt: pushed ? Timestamp.now() : nil)
  }

  // MARK: - Helpers

  /// The Mac's name as System Settings shows it, for a join without `--name`.
  public static func defaultDeviceName() -> String {
    Host.current().localizedName ?? ProcessInfo.processInfo.hostName
  }

  private static func describe(_ error: any Error) -> String {
    if let hub = error as? HubError { return hub.description }
    return WorkspaceError.from(error).message
  }

  static func workspaceError(_ error: HubError, doing action: String) -> WorkspaceError {
    let code: ErrorCode =
      switch error.status {
      case 401, 403: .authRequired
      case 429: .rateLimited
      case 0, 500...: .endpointUnavailable
      default: .protocolInvalid
      }
    var details: [String: JSONValue] = ["hubCode": .string(error.code)]
    if let wait = error.retryAfterMs { details["retryAfterMs"] = .number(Double(wait)) }
    return WorkspaceError(code, "Could not \(action): \(error.description)", details: .object(details))
  }
}
