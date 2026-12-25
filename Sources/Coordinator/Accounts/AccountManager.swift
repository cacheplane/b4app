import Foundation
import Synchronization
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

// Internal, nil-default, passive test observation. No identity, SQL, errors or scheduling control.
enum AccountMigrationPhase: Sendable {
  case actorSignInEntered, transitionAcquired, preflightEntered, preflightReturned
  case scopeDrainEntered, scopeDrainReturned, scopeCloseAwaitEntered
  case scopeCloseWorkEntered, scopeCloseWorkReturned, scopeCloseAwaitReturned
  case poolDrainEntered, poolDrainReturned, targetOpenEntered, targetOpenReturned
}
typealias AccountMigrationObserver = @Sendable (AccountMigrationPhase, Bool?) -> Void

/// Which account this Mac is signed in as, and the only owner of its `AccountScope` (sign-in plan,
/// Task 9). One account is signed in at a time; nobody may be.
///
/// - **Start** restores the registry's active account: its database is opened and its `HubSync`
///   started. With an empty registry, a `workspace` database that has joined a hub is adopted as an
///   account from its link (device and token reference), with no network call, so a joined Mac never
///   shows the sign-in screen because the hub is down; until the first successful `/v1/me` names the
///   user, the row's hub user is the placeholder `device:<deviceId>` and its names are empty. While
///   starting, the status is the account being restored (or, with none, signed out), so nothing ever
///   says "signed out" for an account that comes back.
/// - **Sign-in** finds or creates the registry row by `(hub URL, hub user id)`, claiming a placeholder
///   row whose device is the one the hub answered with, opens and migrates its
///   database before auth changes. A pending migration of the active store first quiesces its scope:
///   a refusal before close leaves the same scope open; a failure after close leaves it temporarily
///   unavailable with its registry and credentials intact. Other failed opens leave the previous
///   account active and open.
///   It then stores the token, writes the database's hub link,
///   activates the row, then closes the previous account and starts the new one. The first account
///   gets `workspace` unless it has joined a hub of its own; later ones get `workspace_<id>`.
/// - **Sign-out** closes the scope, forgets the token (secret store and registry), and publishes
///   `account.changed`. A 401 from the hub (push, pull, relay link, or `/v1/me`) to the current scope
///   signs out with `rejectedByHub`, after which nothing sends another request for that account.
/// - **`hub join`** (an enrollment code) works only while signed out, and signs in as a sign-in does;
///   **`hub leave`** revokes this device and signs out (even when the revoke or the cleanup fails).
/// - **The `account.*` commands** (`AccountCommands.swift`, Task 10) run the sign-in ceremonies' hub
///   calls against the flavour's hub, offering the hub every device this Mac has there; onboarding;
///   the sign-in methods; log-out in four bounded steps; and deletion. The onboarding state is kept in
///   the registry so a restart restores it before `/v1/me` answers.
///
/// An account's hub user is the hub's `users.id`, which never changes and is never reused.
///
/// Transitions run one at a time. A token never appears in a log line, an error, an event, or a status.
public actor AccountManager {
  struct OperationState: Sendable {
    let epoch: UUID
    let serial: UInt64
    let accountId: String?
    let deviceId: String?
  }

  public static let signedOutMessage = "Nobody is signed in. Sign in from the Agent Workspace app."
  /// What a sign-out reason names when the account's org name was never learned (an adopted account
  /// whose first hub call was refused): never the org slug, which is not for showing.
  public static let unnamedOrg = "your account"

  public struct Context: Sendable {
    public var cluster: StoreCluster
    public var registry: AccountRegistry
    public var scope: AccountScope.Context
    /// Which hub a sign-in goes to (`Flavor.hubURL`), the Apple callback's scheme, and whether Sign in
    /// with Apple is offered at all.
    public var flavor: Flavor
    /// The prod keychain group the local flavour copies the adopted `workspace`'s secrets from, once
    /// (D-094; `LegacyAdoption.Plan.legacySecretStore`). Nil, the default and every other flavour's,
    /// reads nothing.
    public var legacySecretStore: (any SecretStore)?
    var migrationObserver: AccountMigrationObserver? = nil
    var migrationCloseTaskExecutor: (any TaskExecutor)? = nil

    public init(
      cluster: StoreCluster, registry: AccountRegistry, scope: AccountScope.Context,
      flavor: Flavor = .current,
      legacySecretStore: (any SecretStore)? = nil
    ) {
      self.cluster = cluster
      self.registry = registry
      self.scope = scope
      self.flavor = flavor
      self.legacySecretStore = legacySecretStore
    }
  }

  /// The current scope, readable without waiting for the actor (the router, diagnostics, and the sleep
  /// watcher read it on every call).
  final class Slot: Sendable {
    /// Keys contain only scalar identity. Their constructors are sealed to this file.
    struct ClosedOwnerKey: Sendable, Hashable {
      let manager: ObjectIdentifier
      let slot: ObjectIdentifier
      let scope: ObjectIdentifier
      let hub: ObjectIdentifier
      let database: ObjectIdentifier
      let scopeInstance: UUID
      let origin: UUID

      fileprivate init(
        manager: AccountManager, slot: Slot, scope: AccountScope,
        origin: HubSync.ConfiguredClientOrigin
      ) {
        self.manager = ObjectIdentifier(manager)
        self.slot = ObjectIdentifier(slot)
        self.scope = ObjectIdentifier(scope)
        hub = ObjectIdentifier(scope.hub)
        database = ObjectIdentifier(scope.database)
        scopeInstance = scope.instance
        self.origin = origin.identity
      }
    }

    struct OwnerKey: Sendable, Hashable {
      let closed: ClosedOwnerKey
      let revision: UInt64
      fileprivate init(closed: ClosedOwnerKey, revision: UInt64) {
        self.closed = closed
        self.revision = revision
      }
    }

    struct OrdinaryKey: Sendable, Hashable {
      let owner: OwnerKey
      let producer: UUID
      fileprivate init(owner: OwnerKey, producer: UUID) {
        self.owner = owner
        self.producer = producer
      }
    }

    enum CleanupPhase: Sendable, Hashable { case finalPush, sessionDisposal }
    struct CleanupKey: Sendable, Hashable {
      let owner: OwnerKey
      let transition: UUID
      let phase: CleanupPhase
      let operation: UUID
      fileprivate init(owner: OwnerKey, transition: UUID, phase: CleanupPhase, operation: UUID) {
        self.owner = owner
        self.transition = transition
        self.phase = phase
        self.operation = operation
      }
    }

    /// A checked weak value: no unchecked conformance and no owning fallback.
    struct WeakOwner<T: AnyObject & Sendable>: Sendable {
      private(set) weak var value: T?
      fileprivate init(_ value: T) { self.value = value }
    }

    struct RootRegistration: Sendable {
      let key: OrdinaryKey
      let manager: WeakOwner<AccountManager>
      let scope: WeakOwner<AccountScope>
      let slot: WeakOwner<Slot>
      fileprivate init(key: OrdinaryKey, manager: AccountManager, scope: AccountScope, slot: Slot) {
        self.key = key
        self.manager = WeakOwner(manager)
        self.scope = WeakOwner(scope)
        self.slot = WeakOwner(slot)
      }
    }

    struct ChildRegistration: Sendable {
      let key: OrdinaryKey
      let manager: WeakOwner<AccountManager>
      let scope: WeakOwner<AccountScope>
      let slot: WeakOwner<Slot>
      fileprivate init(key: OrdinaryKey, manager: AccountManager, scope: AccountScope, slot: Slot) {
        self.key = key
        self.manager = WeakOwner(manager)
        self.scope = WeakOwner(scope)
        self.slot = WeakOwner(slot)
      }
    }

    struct FinalPushRegistration: Sendable {
      let key: CleanupKey
      let manager: WeakOwner<AccountManager>
      let scope: WeakOwner<AccountScope>
      let slot: WeakOwner<Slot>
      fileprivate init(key: CleanupKey, manager: AccountManager, scope: AccountScope, slot: Slot) {
        self.key = key
        self.manager = WeakOwner(manager)
        self.scope = WeakOwner(scope)
        self.slot = WeakOwner(slot)
      }
    }

    struct SessionDisposalRegistration: Sendable {
      let key: CleanupKey
      let manager: WeakOwner<AccountManager>
      let scope: WeakOwner<AccountScope>
      let slot: WeakOwner<Slot>
      fileprivate init(key: CleanupKey, manager: AccountManager, scope: AccountScope, slot: Slot) {
        self.key = key
        self.manager = WeakOwner(manager)
        self.scope = WeakOwner(scope)
        self.slot = WeakOwner(slot)
      }
    }

    struct ClosedScopeKey: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible,
      CustomReflectable
    {
      let manager: ObjectIdentifier
      let slot: ObjectIdentifier
      let scope: ObjectIdentifier
      let hub: ObjectIdentifier
      let database: ObjectIdentifier
      let scopeInstance: UUID
      fileprivate init(manager: AccountManager, slot: Slot, scope: AccountScope) {
        self.manager = ObjectIdentifier(manager)
        self.slot = ObjectIdentifier(slot)
        self.scope = ObjectIdentifier(scope)
        hub = ObjectIdentifier(scope.hub)
        database = ObjectIdentifier(scope.database)
        scopeInstance = scope.instance
      }
      var description: String { "ClosedScopeKey(redacted)" }
      var debugDescription: String { description }
      var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
    }

    struct ScopeOwnerKey: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible,
      CustomReflectable
    {
      let closed: ClosedScopeKey
      let revision: UInt64
      fileprivate init(closed: ClosedScopeKey, revision: UInt64) {
        self.closed = closed
        self.revision = revision
      }
      var description: String { "ScopeOwnerKey(redacted)" }
      var debugDescription: String { description }
      var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
    }

    struct ScopePreparation: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
      CustomReflectable
    {
      let manager: WeakOwner<AccountManager>
      let slot: WeakOwner<Slot>
      let currentIdentity: ObjectIdentifier?
      let lifecycleSerial: UInt64
      fileprivate init(
        manager: AccountManager, slot: Slot, currentIdentity: ObjectIdentifier?, lifecycleSerial: UInt64
      ) {
        self.manager = WeakOwner(manager)
        self.slot = WeakOwner(slot)
        self.currentIdentity = currentIdentity
        self.lifecycleSerial = lifecycleSerial
      }
      var description: String { "ScopePreparation(redacted)" }
      var debugDescription: String { description }
      var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
    }

    struct ScopeOwnerReservation: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
      CustomReflectable
    {
      let key: ScopeOwnerKey
      let preparation: ScopePreparation
      let manager: WeakOwner<AccountManager>
      let scope: WeakOwner<AccountScope>
      let slot: WeakOwner<Slot>
      fileprivate init(
        key: ScopeOwnerKey, preparation: ScopePreparation, manager: AccountManager,
        scope: AccountScope, slot: Slot
      ) {
        self.key = key
        self.preparation = preparation
        self.manager = WeakOwner(manager)
        self.scope = WeakOwner(scope)
        self.slot = WeakOwner(slot)
      }
      var description: String { "ScopeOwnerReservation(redacted)" }
      var debugDescription: String { description }
      var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
    }

    struct ScopePublication: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
      CustomReflectable
    {
      let key: ScopeOwnerKey
      let displacedScope: AccountScope?
      fileprivate init(key: ScopeOwnerKey, displacedScope: AccountScope?) {
        self.key = key
        self.displacedScope = displacedScope
      }
      var description: String { "ScopePublication(redacted)" }
      var debugDescription: String { description }
      var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
    }

    private struct PendingScopeOwner {
      let key: ScopeOwnerKey
      let currentIdentity: ObjectIdentifier?
      let lifecycleSerial: UInt64
    }
    private struct InstalledScopeOwner {
      let key: ScopeOwnerKey
      let attachment: HubSync.ScopeAttachmentIdentity
    }

    private struct CleanupRecord {
      let key: CleanupKey
      var active: Bool
    }
    private struct State {
      var current: AccountScope?
      var currentIdentity: ObjectIdentifier?
      var operationEpoch = UUID()
      var operationSerial: UInt64 = 0
      var revision: UInt64 = 0
      var owner: OwnerKey?
      var producers: Set<UUID> = []
      var cleanup: CleanupRecord?
      var pendingScopeOwner: PendingScopeOwner?
      var installedScopeOwner: InstalledScopeOwner?
      var lifecycleSerial: UInt64 = 0
      var scopePreparationsDisabled = false
      var scopeCounterSeedUsed = false
      var scopeHistoryStarted = false
    }
    private let value = Mutex(State())

    func get() -> AccountScope? { value.withLock { $0.current } }

    func operationState() -> OperationState {
      value.withLock { state in
        OperationState(
          epoch: state.operationEpoch, serial: state.operationSerial,
          accountId: state.current?.account.id, deviceId: state.current?.account.deviceId)
      }
    }

    private static func advanceOperationState(_ state: inout State) {
      state.operationEpoch = UUID()
      if state.operationSerial < UInt64.max { state.operationSerial += 1 }
    }

    func set(_ scope: AccountScope?) {
      let identity = scope.map(ObjectIdentifier.init)
      // Transfer the old strong current out before it can run a destructor. The input also remains
      // strongly held outside the cell while its scalar identity and ownership are exchanged.
      let displaced = value.withLock { state -> AccountScope? in
        Self.invalidateScopePreparations(&state)
        guard state.currentIdentity != identity else { return nil }
        let previous = state.current
        state.current = scope
        state.currentIdentity = identity
        Self.advanceOperationState(&state)
        state.installedScopeOwner = nil
        state.owner = nil
        state.producers.removeAll()
        if identity != nil { state.cleanup = nil }
        return previous
      }
      withExtendedLifetime(scope) {}
      withExtendedLifetime(displaced) {}
    }

    /// Scalar-only invalidation; accepted lifecycle mutations never reset or wrap this serial.
    private static func invalidateScopePreparations(_ state: inout State) {
      state.scopeHistoryStarted = true
      state.pendingScopeOwner = nil
      if state.lifecycleSerial < UInt64.max { state.lifecycleSerial += 1 }
      if state.lifecycleSerial == UInt64.max { state.scopePreparationsDisabled = true }
    }

    private func preparationManager(_ preparation: ScopePreparation) -> AccountManager? {
      guard let manager = preparation.manager.value, let slot = preparation.slot.value,
        slot === self, manager.slot === self
      else { return nil }
      return manager
    }

    /// Full original-object checks and all weak upgrades run outside the Slot cell.
    private func reservationOwners(
      _ reservation: ScopeOwnerReservation
    ) -> (
      manager: AccountManager, scope: AccountScope, slot: Slot
    )? {
      guard let manager = reservation.manager.value, let scope = reservation.scope.value,
        let slot = reservation.slot.value, slot === self, manager.slot === self,
        let preparationManager = preparationManager(reservation.preparation),
        preparationManager === manager
      else { return nil }
      let closed = reservation.key.closed
      guard closed.manager == ObjectIdentifier(manager), closed.slot == ObjectIdentifier(self),
        closed.scope == ObjectIdentifier(scope), closed.hub == ObjectIdentifier(scope.hub),
        closed.database == ObjectIdentifier(scope.database), closed.scopeInstance == scope.instance
      else { return nil }
      return (manager, scope, slot)
    }

    private static func matchesPending(
      _ state: State, key: ScopeOwnerKey, currentIdentity: ObjectIdentifier?, lifecycleSerial: UInt64
    ) -> Bool {
      !state.scopePreparationsDisabled && state.pendingScopeOwner?.key == key
        && state.pendingScopeOwner?.currentIdentity == currentIdentity
        && state.pendingScopeOwner?.lifecycleSerial == lifecycleSerial
        && state.lifecycleSerial == lifecycleSerial && state.currentIdentity == currentIdentity
    }

    func beginScopePreparation(manager: AccountManager) throws -> ScopePreparation {
      guard manager.slot === self else { throw HubOwnerCarrier.comparisonFailure }
      defer { withExtendedLifetime(manager) {} }
      let baseline = value.withLock { state -> (ObjectIdentifier?, UInt64)? in
        guard !state.scopePreparationsDisabled, state.lifecycleSerial < UInt64.max else { return nil }
        state.scopeHistoryStarted = true
        return (state.currentIdentity, state.lifecycleSerial)
      }
      guard let baseline else { throw HubOwnerCarrier.comparisonFailure }
      return ScopePreparation(
        manager: manager, slot: self, currentIdentity: baseline.0, lifecycleSerial: baseline.1)
    }

    func reserveScopeOwner(
      preparation: ScopePreparation, manager: AccountManager, scope: AccountScope
    ) throws -> ScopeOwnerReservation {
      guard let originalManager = preparationManager(preparation), originalManager === manager else {
        throw HubOwnerCarrier.comparisonFailure
      }
      defer { withExtendedLifetime((originalManager, manager, scope)) {} }
      let closed = ClosedScopeKey(manager: manager, slot: self, scope: scope)
      let currentIdentity = preparation.currentIdentity
      let lifecycleSerial = preparation.lifecycleSerial
      let key = value.withLock { state -> ScopeOwnerKey? in
        guard !state.scopePreparationsDisabled, state.lifecycleSerial == lifecycleSerial,
          state.currentIdentity == currentIdentity
        else { return nil }
        state.scopeHistoryStarted = true
        state.pendingScopeOwner = nil
        guard state.revision < UInt64.max else { return nil }
        state.revision += 1
        let key = ScopeOwnerKey(closed: closed, revision: state.revision)
        state.pendingScopeOwner = PendingScopeOwner(
          key: key, currentIdentity: currentIdentity,
          lifecycleSerial: lifecycleSerial)
        return key
      }
      guard let key else { throw HubOwnerCarrier.comparisonFailure }
      return ScopeOwnerReservation(
        key: key, preparation: preparation, manager: manager, scope: scope, slot: self)
    }

    func requireReservedScopeOwner(_ reservation: ScopeOwnerReservation) throws {
      guard let owners = reservationOwners(reservation) else { throw HubOwnerCarrier.comparisonFailure }
      defer { withExtendedLifetime(owners) {} }
      let key = reservation.key
      let currentIdentity = reservation.preparation.currentIdentity
      let lifecycleSerial = reservation.preparation.lifecycleSerial
      let admitted = value.withLock {
        Self.matchesPending($0, key: key, currentIdentity: currentIdentity, lifecycleSerial: lifecycleSerial)
      }
      guard admitted else { throw HubOwnerCarrier.comparisonFailure }
    }

    @discardableResult
    func cancelScopeOwnerReservation(_ reservation: ScopeOwnerReservation) -> Bool {
      guard let owners = reservationOwners(reservation) else { return false }
      defer { withExtendedLifetime(owners) {} }
      let key = reservation.key
      return value.withLock { state in
        guard state.pendingScopeOwner?.key == key else { return false }
        state.pendingScopeOwner = nil
        return true
      }
    }

    func publishReservedScope(
      _ scope: AccountScope, reservation: ScopeOwnerReservation,
      attachment: HubSync.ScopeOwnerAttachment, manager: AccountManager
    ) throws -> ScopePublication {
      guard let owners = reservationOwners(reservation), owners.manager === manager,
        owners.scope === scope
      else { throw HubOwnerCarrier.comparisonFailure }
      defer { withExtendedLifetime((owners, scope, manager)) {} }
      let identity = attachment.identity
      let key = reservation.key
      let scopeIdentity = ObjectIdentifier(scope)
      let currentIdentity = reservation.preparation.currentIdentity
      let lifecycleSerial = reservation.preparation.lifecycleSerial
      guard identity.owner == key, identity.hub == ObjectIdentifier(scope.hub),
        identity.database == ObjectIdentifier(scope.database), identity.hub == key.closed.hub,
        identity.database == key.closed.database
      else { throw HubOwnerCarrier.comparisonFailure }
      let published = value.withLock { state -> (ScopeOwnerKey, AccountScope?)? in
        guard
          Self.matchesPending(
            state, key: key, currentIdentity: currentIdentity, lifecycleSerial: lifecycleSerial)
        else { return nil }
        let displaced = state.current
        state.current = scope
        state.currentIdentity = scopeIdentity
        Self.advanceOperationState(&state)
        state.installedScopeOwner = InstalledScopeOwner(key: key, attachment: identity)
        state.pendingScopeOwner = nil
        state.owner = nil
        state.producers.removeAll()
        state.cleanup = nil
        Self.invalidateScopePreparations(&state)
        return (key, displaced)
      }
      guard let published else { throw HubOwnerCarrier.comparisonFailure }
      return ScopePublication(key: published.0, displacedScope: published.1)
    }

    func requireInstalledScopeOwner(_ key: ScopeOwnerKey) throws {
      let admitted = value.withLock { state in
        state.currentIdentity == key.closed.scope && state.installedScopeOwner?.key == key
      }
      guard admitted else { throw HubOwnerCarrier.comparisonFailure }
    }

    func acceptScopeTransition(expectedPreparation: ScopePreparation) -> Bool {
      guard let manager = preparationManager(expectedPreparation) else { return false }
      defer { withExtendedLifetime(manager) {} }
      let currentIdentity = expectedPreparation.currentIdentity
      let lifecycleSerial = expectedPreparation.lifecycleSerial
      return value.withLock { state in
        guard !state.scopePreparationsDisabled, state.lifecycleSerial == lifecycleSerial,
          state.currentIdentity == currentIdentity
        else { return false }
        Self.invalidateScopePreparations(&state)
        state.installedScopeOwner = nil
        state.owner = nil
        state.producers.removeAll()
        return true
      }
    }

    func scopeOwnershipObservation() -> (scope: AccountScope?, owner: ScopeOwnerKey?) {
      value.withLock { ($0.current, $0.installedScopeOwner?.key) }
    }

    func seedScopeOwnerCountersForTesting(ownerRevision: UInt64, lifecycleSerial: UInt64) throws {
      let seeded = value.withLock { state in
        guard !state.scopeCounterSeedUsed, !state.scopeHistoryStarted, state.current == nil,
          state.currentIdentity == nil, state.owner == nil, state.pendingScopeOwner == nil,
          state.installedScopeOwner == nil, state.cleanup == nil, state.producers.isEmpty,
          state.revision == 0, state.lifecycleSerial == 0, !state.scopePreparationsDisabled
        else { return false }
        state.revision = ownerRevision
        state.lifecycleSerial = lifecycleSerial
        state.scopePreparationsDisabled = lifecycleSerial == UInt64.max
        state.scopeCounterSeedUsed = true
        return true
      }
      guard seeded else { throw HubOwnerCarrier.comparisonFailure }
    }

    private func matches(_ closed: ClosedOwnerKey, manager: AccountManager, scope: AccountScope) -> Bool {
      closed.manager == ObjectIdentifier(manager) && closed.slot == ObjectIdentifier(self)
        && manager.slot === self && closed.scope == ObjectIdentifier(scope)
        && closed.hub == ObjectIdentifier(scope.hub)
        && closed.database == ObjectIdentifier(scope.database) && closed.scopeInstance == scope.instance
    }

    private static func admitsOrdinary(_ state: State, _ key: OrdinaryKey) -> Bool {
      state.currentIdentity == key.owner.closed.scope && state.owner == key.owner
        && state.producers.contains(key.producer)
    }

    private static func matchesCleanup(_ state: State, _ key: CleanupKey) -> Bool {
      (state.currentIdentity == nil || state.currentIdentity == key.owner.closed.scope)
        && state.cleanup?.key == key
    }

    fileprivate func registerOwner(
      _ original: ClosedOwnerKey, manager: AccountManager, scope: AccountScope
    ) throws -> RootRegistration {
      guard matches(original, manager: manager, scope: scope) else {
        throw HubOwnerCarrier.comparisonFailure
      }
      let producer = UUID()
      let key = value.withLock { state -> OrdinaryKey? in
        guard state.currentIdentity == original.scope else { return nil }
        Self.invalidateScopePreparations(&state)
        state.installedScopeOwner = nil
        // Fresh registration revokes every older owner and cleanup, including the same objects.
        state.owner = nil
        state.producers.removeAll()
        state.cleanup = nil
        guard state.revision < UInt64.max else { return nil }
        state.revision += 1
        let owner = OwnerKey(closed: original, revision: state.revision)
        let key = OrdinaryKey(owner: owner, producer: producer)
        state.owner = owner
        state.producers.insert(producer)
        return key
      }
      guard let key else { throw HubOwnerCarrier.comparisonFailure }
      let registration = RootRegistration(key: key, manager: manager, scope: scope, slot: self)
      withExtendedLifetime((manager, scope)) {}
      return registration
    }

    func registerChild(
      parent: OrdinaryKey, manager: AccountManager, scope: AccountScope
    ) throws -> ChildRegistration {
      guard matches(parent.owner.closed, manager: manager, scope: scope) else {
        throw HubOwnerCarrier.comparisonFailure
      }
      let producer = UUID()
      let key = value.withLock { state -> OrdinaryKey? in
        guard Self.admitsOrdinary(state, parent), !state.producers.contains(producer) else { return nil }
        let key = OrdinaryKey(owner: parent.owner, producer: producer)
        state.producers.insert(producer)
        return key
      }
      guard let key else { throw HubOwnerCarrier.comparisonFailure }
      let registration = ChildRegistration(key: key, manager: manager, scope: scope, slot: self)
      withExtendedLifetime((manager, scope)) {}
      return registration
    }

    func requireOrdinary(_ key: OrdinaryKey) throws {
      let admitted = value.withLock { Self.admitsOrdinary($0, key) }
      guard admitted else { throw HubOwnerCarrier.comparisonFailure }
    }

    @discardableResult
    func retireOrdinary(_ owner: OwnerKey) -> Bool {
      value.withLock { state in
        guard state.owner == owner else { return false }
        Self.invalidateScopePreparations(&state)
        state.owner = nil
        state.producers.removeAll()
        return true
      }
    }

    @discardableResult
    func unregisterProducer(_ key: OrdinaryKey) -> Bool {
      value.withLock { state in
        guard state.owner == key.owner, state.producers.contains(key.producer) else { return false }
        state.producers.remove(key.producer)
        return true
      }
    }

    func acceptCleanup(
      _ owner: OwnerKey, manager: AccountManager, scope: AccountScope
    ) throws -> FinalPushRegistration {
      guard matches(owner.closed, manager: manager, scope: scope) else {
        throw HubOwnerCarrier.comparisonFailure
      }
      let transition = UUID()
      let operation = UUID()
      let key = value.withLock { state -> CleanupKey? in
        guard state.currentIdentity == owner.closed.scope, state.owner == owner,
          !state.producers.isEmpty, state.cleanup == nil
        else { return nil }
        Self.invalidateScopePreparations(&state)
        // Accepted cleanup permanently retires ordinary producers before any later comparison.
        state.owner = nil
        state.producers.removeAll()
        let key = CleanupKey(owner: owner, transition: transition, phase: .finalPush, operation: operation)
        state.cleanup = CleanupRecord(key: key, active: true)
        return key
      }
      guard let key else { throw HubOwnerCarrier.comparisonFailure }
      let registration = FinalPushRegistration(key: key, manager: manager, scope: scope, slot: self)
      withExtendedLifetime((manager, scope)) {}
      return registration
    }

    func requireFinalPush(_ key: CleanupKey) throws {
      let admitted = value.withLock { state in
        key.phase == .finalPush && Self.matchesCleanup(state, key) && state.cleanup?.active == true
      }
      guard admitted else { throw HubOwnerCarrier.comparisonFailure }
    }

    @discardableResult
    func revokeFinalPush(_ key: CleanupKey) -> Bool {
      value.withLock { state in
        guard key.phase == .finalPush, Self.matchesCleanup(state, key), state.cleanup?.active == true
        else { return false }
        state.cleanup?.active = false
        return true
      }
    }

    func beginSessionDisposal(
      _ finalPush: CleanupKey, manager: AccountManager, scope: AccountScope
    ) throws -> SessionDisposalRegistration {
      guard matches(finalPush.owner.closed, manager: manager, scope: scope) else {
        throw HubOwnerCarrier.comparisonFailure
      }
      let operation = UUID()
      let key = value.withLock { state -> CleanupKey? in
        guard finalPush.phase == .finalPush, operation != finalPush.operation,
          Self.matchesCleanup(state, finalPush), state.cleanup?.active == false
        else { return nil }
        let key = CleanupKey(
          owner: finalPush.owner, transition: finalPush.transition, phase: .sessionDisposal,
          operation: operation)
        state.cleanup = CleanupRecord(key: key, active: true)
        return key
      }
      guard let key else { throw HubOwnerCarrier.comparisonFailure }
      let registration = SessionDisposalRegistration(key: key, manager: manager, scope: scope, slot: self)
      withExtendedLifetime((manager, scope)) {}
      return registration
    }

    func requireSessionDisposal(_ key: CleanupKey) throws {
      let admitted = value.withLock { state in
        key.phase == .sessionDisposal && Self.matchesCleanup(state, key) && state.cleanup?.active == true
      }
      guard admitted else { throw HubOwnerCarrier.comparisonFailure }
    }

    @discardableResult
    func revokeSessionDisposal(_ key: CleanupKey) -> Bool {
      value.withLock { state in
        guard key.phase == .sessionDisposal, Self.matchesCleanup(state, key), state.cleanup?.active == true
        else { return false }
        state.cleanup?.active = false
        return true
      }
    }

    @discardableResult
    func finishCleanup(_ key: CleanupKey) -> Bool {
      value.withLock { state in
        guard key.phase == .sessionDisposal, Self.matchesCleanup(state, key), state.cleanup?.active == false
        else { return false }
        state.cleanup = nil
        return true
      }
    }
  }

  let registry: AccountRegistry
  let cluster: StoreCluster
  let scopeContext: AccountScope.Context
  let flavor: Flavor
  let legacySecretStore: (any SecretStore)?
  let migrationObserver: AccountMigrationObserver?
  let migrationCloseTaskExecutor: (any TaskExecutor)?
  let slot = Slot()
  let logger = Log.logger("accounts")

  /// The manager's cluster is fixed; the registry uniquely owns each exact database name.
  private struct RetainedDatabaseIdentity: Hashable {
    let accountId: String
    let database: String
  }

  /// Closed pools only, never scopes/services/tasks or extra credential references. A failed
  /// migration admission keeps its exact pool for the NEXT explicit open, including current schema.
  private var migrationDatabases: [RetainedDatabaseIdentity: WorkspaceDatabase] = [:]

  /// The active account, set before its scope is open so the status during a restore is that account.
  var active: AccountRow?
  var needsOnboarding = false
  /// Why the last sign-out happened without being asked for; cleared by a sign-in.
  var reason: SignOutReason?
  /// The `/v1/me` refresh of the active account's names.
  var refresh: Task<Void, Never>?
  /// The Sign in with Apple web ceremony in flight, with the verifier only this coordinator knows.
  var appleCeremony: AppleCeremony?
  /// The Connect Apple ID web ceremony in flight (Task 14), for the account that began it.
  var appleLinkCeremony: AppleLinkCeremony?
  /// The Apple web step-up in flight (D-150), for the account that began it.
  var stepUpAppleCeremony: AppleLinkCeremony?
  /// Log-out's bounds; tests shorten them.
  var logoutTimeouts = LogoutTimeouts.standard
  /// One transition at a time (`acquire`/`release`).
  private let transitions = AsyncLock()
  /// One `account.appleStart` at a time, so the verifier kept is always the last answer's.
  let appleStarts = AsyncLock()

  public init(context: Context) {
    registry = context.registry
    cluster = context.cluster
    var scope = context.scope
    scope.flavor = context.flavor
    scopeContext = scope
    flavor = context.flavor
    legacySecretStore = context.legacySecretStore
    migrationObserver = context.migrationObserver
    migrationCloseTaskExecutor = context.migrationCloseTaskExecutor
  }

  /// The registry's database on the cluster whose default database is `endpoint.database`: `registry`
  /// beside `workspace`, `<name>_registry` beside any other (a test's, or `B4APP_POSTGRES_DATABASE`'s).
  public static func registryDatabaseName(for endpoint: PostgresEndpoint) -> String {
    endpoint.database == "workspace" ? "registry" : endpoint.database + "_registry"
  }

  /// The hub user of a row whose user id is not known yet: an adopted `workspace`, or a hub too old to
  /// say. The first `/v1/me` that names the user replaces it, and a sign-in that the hub answers with
  /// the same device claims the row.
  static func placeholderUserId(deviceId: String) -> String { "device:" + deviceId }

  static func isPlaceholder(_ hubUserId: String) -> Bool { hubUserId.hasPrefix("device:") }

  // MARK: - Reading

  /// Dormant only: no lifecycle caller installs or launches a producer through this surface.
  func prepareDormantHubOwner(
    expectedScope: AccountScope, originalSnapshot: ProtocolVerificationSnapshot
  ) async throws -> HubOwnerCarrier {
    do {
      let beforeHop = expectedScope.account
      try requireDormantCurrent(expectedScope, account: beforeHop)
      let origin = try await expectedScope.hub.captureConfiguredClientOrigin()
      let account = expectedScope.account
      try requireDormantCurrent(expectedScope, account: account)
      guard ObjectIdentifier(expectedScope.hub) == origin.hubIdentity,
        expectedScope.database === origin.database
      else { throw HubOwnerCarrier.comparisonFailure }
      try origin.requireInstalledMemory()
      try requireDormantCurrent(expectedScope, account: account)
      try origin.requireInstalledMemory()
      try expectedScope.database.compareOriginalLinkedCaptureOwner(
        expectedSnapshot: originalSnapshot, accountID: account.id,
        databaseName: account.database, hubBase: account.hubURL)
      try expectedScope.database.compareOriginalLinkedCaptureOwner(
        expectedSnapshot: originalSnapshot, accountID: account.id,
        databaseName: account.database, hubBase: origin.baseURL.absoluteString)
      let raw = origin.rawReference
      guard raw.hasPrefix("secret:"), raw.count > 7, !raw.utf8.contains(0),
        let reference = SecretRef(rawValue: raw), reference.rawValue.utf8.elementsEqual(raw.utf8)
      else { throw HubOwnerCarrier.comparisonFailure }
      // The first of two literal native comparisons on positive ordinary construction. A Slot
      // retirement while this SELECT waits must refuse before any fresh owner is registered.
      try expectedScope.database.compareOriginalLinkedSyncCredentialReference(
        expectedSnapshot: originalSnapshot, expectedTokenRef: raw)
      let afterNative = expectedScope.account
      try requireDormantCurrent(expectedScope, account: afterNative)
      guard account.id.utf8.elementsEqual(afterNative.id.utf8),
        account.database.utf8.elementsEqual(afterNative.database.utf8),
        account.hubURL.utf8.elementsEqual(afterNative.hubURL.utf8)
      else { throw HubOwnerCarrier.comparisonFailure }
      try origin.requireInstalledMemory()
      let closed = Slot.ClosedOwnerKey(manager: self, slot: slot, scope: expectedScope, origin: origin)
      let registration = try slot.registerOwner(closed, manager: self, scope: expectedScope)
      do {
        let carrier = try HubOwnerCarrier.makeOrdinary(
          registration: registration, manager: self, scope: expectedScope, origin: origin,
          originalSnapshot: originalSnapshot)
        try carrier.requireOrdinaryMemory()
        return carrier
      } catch {
        slot.retireOrdinary(registration.key.owner)
        throw HubOwnerCarrier.comparisonFailure
      }
    } catch { throw HubOwnerCarrier.comparisonFailure }
  }

  struct PreparedScopeOwner: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
  {
    let reservation: Slot.ScopeOwnerReservation
    let carrier: HubOwnerCarrier
    fileprivate init(reservation: Slot.ScopeOwnerReservation, carrier: HubOwnerCarrier) {
      self.reservation = reservation
      self.carrier = carrier
    }
    var description: String { "PreparedScopeOwner(redacted)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
  }

  /// Dormant handoffs only: Accounts remains responsible for any later resource lifecycle work.
  func beginDormantScopePreparation() throws -> Slot.ScopePreparation {
    try slot.beginScopePreparation(manager: self)
  }

  func reserveDormantScopeOwner(
    preparation: Slot.ScopePreparation, expectedScope: AccountScope
  ) throws -> PreparedScopeOwner {
    let reservation = try slot.reserveScopeOwner(
      preparation: preparation, manager: self, scope: expectedScope)
    do {
      let carrier = try HubOwnerCarrier.makeScopeOwner(
        reservation: reservation, manager: self, scope: expectedScope)
      return PreparedScopeOwner(reservation: reservation, carrier: carrier)
    } catch {
      slot.cancelScopeOwnerReservation(reservation)
      throw HubOwnerCarrier.comparisonFailure
    }
  }

  func publishDormantReservedScope(
    expectedScope: AccountScope, prepared: PreparedScopeOwner,
    attachment: HubSync.ScopeOwnerAttachment
  ) throws -> Slot.ScopePublication {
    try slot.publishReservedScope(
      expectedScope, reservation: prepared.reservation, attachment: attachment, manager: self)
  }

  private func requireDormantCurrent(_ scope: AccountScope, account: AccountRow) throws {
    guard slot.get() === scope, !scope.isClosing, let active,
      active.id.utf8.elementsEqual(account.id.utf8),
      active.database.utf8.elementsEqual(account.database.utf8),
      active.hubURL.utf8.elementsEqual(account.hubURL.utf8)
    else { throw HubOwnerCarrier.comparisonFailure }
  }

  func beginDormantHubCleanup(original: HubOwnerCarrier) async throws -> HubOwnerCarrier {
    do {
      let scope = try original.originalScope(for: self)
      let owner = try original.originalOwnerKey(for: self)
      let phase = try slot.acceptCleanup(owner, manager: self, scope: scope)
      do {
        return try HubOwnerCarrier.makeFinalPush(phase: phase, original: original)
      } catch {
        slot.revokeFinalPush(phase.key)
        throw HubOwnerCarrier.comparisonFailure
      }
    } catch { throw HubOwnerCarrier.comparisonFailure }
  }

  func advanceDormantHubCleanupToSessionDisposal(
    original: HubOwnerCarrier, finalPush: HubOwnerCarrier
  ) async throws -> HubOwnerCarrier {
    do {
      let scope = try original.originalScope(for: self)
      let owner = try original.originalOwnerKey(for: self)
      let previous = try finalPush.cleanupKey(for: self)
      guard previous.owner == owner, previous.phase == .finalPush,
        slot.revokeFinalPush(previous)
      else { throw HubOwnerCarrier.comparisonFailure }
      let phase = try slot.beginSessionDisposal(previous, manager: self, scope: scope)
      do {
        return try HubOwnerCarrier.makeSessionDisposal(phase: phase, original: original)
      } catch {
        slot.revokeSessionDisposal(phase.key)
        throw HubOwnerCarrier.comparisonFailure
      }
    } catch { throw HubOwnerCarrier.comparisonFailure }
  }

  func revokeDormantHubCleanupPhase(_ carrier: HubOwnerCarrier) async -> Bool {
    guard let key = try? carrier.cleanupKey(for: self) else { return false }
    switch key.phase {
    case .finalPush: return slot.revokeFinalPush(key)
    case .sessionDisposal: return slot.revokeSessionDisposal(key)
    }
  }

  func finishDormantHubCleanup(_ carrier: HubOwnerCarrier) async -> Bool {
    guard let key = try? carrier.cleanupKey(for: self) else { return false }
    return slot.finishCleanup(key)
  }

  /// The signed-in account's scope, or nil while nobody is signed in.
  public nonisolated var current: AccountScope? { slot.get() }

  /// Changes whenever the signed-in scope changes, including a return to signed out.
  nonisolated var operationState: OperationState { slot.operationState() }

  /// The signed-in account's scope; throws `signed_out` while nobody is signed in.
  public nonisolated func scope() throws -> AccountScope {
    guard let scope = slot.get() else { throw WorkspaceError(.signedOut, Self.signedOutMessage) }
    return scope
  }

  public func status() -> AccountStatus.Result {
    let known = ((try? registry.all()) ?? [])
      .sorted { ($0.lastSignedInAt ?? "") > ($1.lastSignedInAt ?? "") }
      .map {
        AccountStatus.Known(
          id: $0.id, displayName: $0.displayName, orgName: $0.orgName, lastSignedInAt: $0.lastSignedInAt)
      }
    guard let active else { return AccountStatus.Result(state: .signedOut, known: known, reason: reason) }
    return AccountStatus.Result(
      state: needsOnboarding ? .needsOnboarding : .signedIn,
      account: AccountStatus.Account(
        id: active.id, displayName: active.displayName, orgName: active.orgName, hubURL: active.hubURL),
      known: known, notice: active.hubSessionLeftOpen ? Self.sessionLeftOpenNotice : nil)
  }

  // MARK: - Lifecycle

  /// Restore the active account, or adopt a joined `workspace` database when the registry is empty.
  public func start() async {
    await acquire()
    defer { release() }
    do {
      if let row = try registry.active() {
        await restore(row)
      } else if try registry.all().isEmpty {
        try await adoptJoinedWorkspace()
      }
    } catch {
      logger.error("could not restore an account: \(WorkspaceError.from(error).message, privacy: .public)")
      active = nil
    }
    // Nothing is published: no client is connected before the socket opens, and the first one asks.
  }

  /// Close the scope as the coordinator stops. The account stays signed in, and the managed servers
  /// keep running for the next start to adopt.
  public func shutdown() async {
    await acquire()
    defer { release() }
    refresh?.cancel()
    refresh = nil
    if let scope = slot.get() {
      slot.set(nil)
      await scope.close(stoppingServers: false)
    }
    registry.close()
  }

  private func restore(_ row: AccountRow) async {
    active = row
    reason = nil
    // The last word on onboarding until `/v1/me` answers (the refresh below asks).
    needsOnboarding = row.needsOnboarding
    do {
      let database = try AccountScope.openDatabase(
        row: row, cluster: cluster, paths: scopeContext.paths, createIfMissing: false)
      await copyLegacySecrets(row: row, database: database)
      await install(row: row, database: database)
    } catch {
      let failure = WorkspaceError.from(error)
      logger.error("could not open account \(row.id, privacy: .public): \(failure.message, privacy: .public)")
      active = nil
      // The registry row stays active, so the next start tries again; until then the sign-in screen
      // says why this Mac is signed out, rather than nothing.
      reason = .storeFailure(failure.code, orgName: row.orgName.isEmpty ? Self.unnamedOrg : row.orgName)
    }
  }

  /// A build before sign-in kept one database, `workspace`; when it has joined a hub, it becomes the
  /// first account. Everything needed is in its link, so this asks the hub nothing.
  private func adoptJoinedWorkspace() async throws {
    guard try WorkspaceDatabase.linkedHubURL(endpoint: cluster.endpoint, binDir: cluster.binDir) != nil
    else { return }
    let database = try WorkspaceDatabase(
      endpoint: cluster.endpoint, binDir: cluster.binDir, createIfMissing: false,
      backupDirectory: AccountScope.backupDirectory(
        paths: scopeContext.paths, database: cluster.endpoint.database))
    let row: AccountRow
    do {
      guard let link = try database.hubLink() else {
        try? database.close()
        return
      }
      // The names stay empty until `/v1/me` answers: the link holds only the org slug and the username,
      // which are not for showing.
      let adopted = AccountRow(
        id: AccountRegistry.newId(), hubURL: link.url,
        hubUserId: Self.placeholderUserId(deviceId: link.deviceId), deviceId: link.deviceId,
        database: cluster.endpoint.database, displayName: "", orgName: "")
      try registry.insert(adopted)
      try registry.activate(id: adopted.id, tokenRef: link.tokenRef)
      row = try registry.active() ?? adopted
    } catch {
      try? database.close()
      throw error
    }
    logger.notice("adopted the joined workspace database as account \(row.id, privacy: .public)")
    active = row
    await copyLegacySecrets(row: row, database: database)
    await install(row: row, database: database)
  }

  /// The local flavour's one read of the prod keychain group (D-063, D-094): before the first hub call
  /// of the account whose database is the adopted `workspace` (at a start, or at a sign-in that claims
  /// that row), copy the secrets it references (its
  /// hub token, its connections' keys) into this flavour's store where they are missing. Only with a
  /// legacy store, which only an explicitly local coordinator has; an account database this build made
  /// (`workspace_<id>`) never held the prod build's secrets. A failure is logged and recorded nowhere,
  /// so the next start tries again; the account is restored all the same.
  private func copyLegacySecrets(row: AccountRow, database: WorkspaceDatabase) async {
    guard let legacySecretStore, row.database == cluster.endpoint.database else { return }
    do {
      guard
        let summary = try await LegacyAdoption.copySecretsOnce(
          database: database, from: legacySecretStore, to: scopeContext.secretStore)
      else { return }
      logger.notice(
        "copied \(summary.copied, privacy: .public) secrets from the prod keychain group (\(summary.alreadyThere, privacy: .public) already here, \(summary.missing, privacy: .public) missing)"
      )
    } catch {
      logger.error(
        "could not copy the secrets from the prod keychain group: \(WorkspaceError.from(error).message, privacy: .public)"
      )
    }
  }

  // MARK: - Signing in and out

  /// Sign in as `session`'s account on `hubURL` (the hub call has already run). `deviceName` names this
  /// Mac in the account's hub link; nil keeps the link's name or uses the Mac's.
  public func signIn(
    session: AuthSession, hubURL: String, deviceName: String? = nil
  ) async throws -> AccountStatus.Result {
    migrationObserver?(.actorSignInEntered, nil)
    await acquire()
    defer { release() }
    migrationObserver?(.transitionAcquired, nil)
    let base = try HubURL.canonical(hubURL)
    let placeholder = Self.placeholderUserId(deviceId: session.deviceId)
    let hubUserId = session.userId ?? placeholder
    // A row registered before its user id was known is this account's when the hub answered with its
    // device: claim it.
    let existing =
      try findRow(hubURL: base, hubUserId: hubUserId)
      ?? (hubUserId == placeholder ? nil : try findRow(hubURL: base, hubUserId: placeholder))
    var row: AccountRow
    if let existing {
      row = existing
      row.hubUserId = hubUserId
    } else {
      let id = AccountRegistry.newId()
      row = AccountRow(
        id: id, hubURL: base, hubUserId: hubUserId, deviceId: session.deviceId,
        database: try newDatabaseName(id: id), displayName: session.user.displayName,
        orgName: session.org.name)
    }
    let identity = RetainedDatabaseIdentity(accountId: row.id, database: row.database)
    let previous = slot.get()
    let reopening = previous?.account.id == row.id
    migrationObserver?(.preflightEntered, nil)
    let migration = try WorkspaceDatabase.preflightMigration(
      endpoint: cluster.endpoint(database: row.database), binDir: cluster.binDir)
    migrationObserver?(.preflightReturned, migration == .pending)
    // A slot-nil retry (or an external upgrade to current schema) still owes this exact old drain.
    // Refuse before touching any currently live B/C scope, refresh, token, registry or target open.
    if let retained = migrationDatabases[identity],
      !retained.closeForMigration(timeout: AccountScope.drainTimeout)
    {
      throw WorkspaceError(
        .endpointUnavailable,
        "Account migration could not drain its retained store. The existing account state is unchanged.")
    }
    var migrationQuiesced = false
    if migration == .pending, reopening, let previous,
      previous.account.database == row.database
    {
      // Only a genuinely pending open of this active physical store needs early quiescence.
      // Refuse/drain before changing the live scope, its refresh, registry or credential refs.
      previous.refuseNewWork()
      migrationObserver?(.scopeDrainEntered, nil)
      let scopeDrained = await previous.drain(timeout: AccountScope.drainTimeout)
      migrationObserver?(.scopeDrainReturned, scopeDrained)
      guard scopeDrained else {
        previous.admitWorkAgain()
        throw WorkspaceError(
          .endpointUnavailable, "Account migration could not drain active work. The account remains open.")
      }
      guard slot.get()?.instance == previous.instance else {
        previous.admitWorkAgain()
        throw WorkspaceError(.endpointUnavailable, "The account changed before migration could begin.")
      }
      refresh?.cancel()
      refresh = nil
      slot.set(nil)
      // Adapter disposal can stall. Reuse the existing close bound without claiming its canceled
      // tasks joined; the already-drained gate needs no second wait. Preserve managed servers.
      migrationObserver?(.scopeCloseAwaitEntered, nil)
      await Self.close(
        previous, stoppingServers: false, drainTimeout: .zero, within: Self.switchCloseBudget,
        migrationObserver: migrationObserver, taskExecutor: migrationCloseTaskExecutor)
      // Closing admission and draining ALL old leases is the local database write fence, even if
      // service close is still finishing. This synchronous bridge returns with admission closed.
      migrationObserver?(.poolDrainEntered, nil)
      let drained = previous.database.closeForMigration(timeout: AccountScope.drainTimeout)
      migrationObserver?(.poolDrainReturned, drained)
      // The local previous owns the DB throughout the nonthrowing call. Retain ONLY that closed
      // DB before a refusal can release the scope, with no suspension or ownership gap between.
      migrationDatabases[identity] = previous.database
      guard drained else {
        throw WorkspaceError(
          .endpointUnavailable,
          "Account migration could not drain its store. The account is temporarily unavailable.")
      }
      migrationQuiesced = true
    }
    // Storage admission precedes new auth writes. Registered accounts must already exist. A failed
    // pending open stays unavailable without restore/retry; it is outside the auth rollback below.
    migrationObserver?(.targetOpenEntered, nil)
    let database = try AccountScope.openDatabase(
      row: row, cluster: cluster, paths: scopeContext.paths, createIfMissing: existing == nil)
    migrationObserver?(.targetOpenReturned, nil)

    let link: WorkspaceDatabase.HubLink?
    let original: ProtocolVerificationSnapshot?
    do {
      link = try database.hubLink()
      if try database.protocolSyncRequirement() == .protocolTwo {
        let membership = try link.map {
          try ProtocolNativeMembership(
            canonicalHubBase: $0.url, deviceID: $0.deviceId, linkJoinedAt: $0.joinedAt)
        }
        original = try database.captureProtocolVerification(accountID: row.id, expectedMembership: membership)
        let token = session.token
        let (_, org) = try await ProtocolSyncAdmission.verify(
          api: scopeContext.makeAPI(try HubURL.validate(base), { token }), userID: hubUserId,
          deviceID: session.deviceId)
        if let originalOrg = original?.observation?.binding.hubOrgID,
          !originalOrg.utf8.elementsEqual(org.utf8)
        {
          throw HubOwnerCarrier.comparisonFailure
        }
      } else {
        original = nil
      }
    } catch {
      try? database.close()
      throw error
    }

    // Signing in again as the active account replaces its scope: it is closed now, so its `HubSync`
    // cannot write the link below, and its servers stay running for the new scope to adopt.
    if reopening, let previous, !migrationQuiesced {
      refresh?.cancel()
      slot.set(nil)
      await previous.close(stoppingServers: false)
    }

    let ref = SecretRef.make()
    var inserted = false
    var wroteLink = false
    do {
      try await scopeContext.secretStore.put(ref, value: session.token)
      let name = deviceName ?? link?.deviceName ?? HubSync.defaultDeviceName()
      let nextLink = WorkspaceDatabase.HubLink(
        url: base, deviceId: session.deviceId, deviceName: name, tokenRef: ref.rawValue,
        orgSlug: session.org.slug, username: session.user.username, lastPushAt: link?.lastPushAt,
        joinedAt: link?.joinedAt ?? Timestamp.now())
      if let original {
        _ = try database.saveHubLink(
          nextLink, membershipChange: .replace, expectedProtocolSnapshot: original,
          expectedPreviousTokenRef: link?.tokenRef)
      } else {
        try database.saveLegacyHubLink(nextLink, membershipChange: .replace)
      }
      wroteLink = true
      try database.saveDevice(id: session.deviceId, name: name)
      if existing == nil {
        try registry.insert(row)
        inserted = true
      }
      try registry.updateProfile(
        id: row.id, hubUserId: hubUserId, deviceId: session.deviceId,
        displayName: session.user.displayName, orgName: session.org.name)
      try registry.setNeedsOnboarding(id: row.id, session.needsOnboarding)
      try registry.activate(id: row.id, tokenRef: ref.rawValue)
      row = try findRow(hubURL: base, hubUserId: hubUserId) ?? row
    } catch {
      // Put back what this sign-in wrote; the previous account (when it was another) is still open.
      if inserted {
        try? registry.remove(id: row.id)
      } else if let existing {
        try? registry.updateProfile(
          id: existing.id, hubUserId: existing.hubUserId, deviceId: existing.deviceId,
          displayName: existing.displayName, orgName: existing.orgName)
        try? registry.setNeedsOnboarding(id: existing.id, existing.needsOnboarding)
      }
      if wroteLink {
        if let link { try? database.saveHubLink(link) } else { try? database.clearHubLink() }
      }
      _ = try? await scopeContext.secretStore.remove(ref)
      try? database.close()
      if reopening {
        // The account's old scope is already closed: open it again from its unchanged row.
        active = nil
        if let restored = try? registry.active(), restored.id == row.id { await restore(restored) }
        await publish()
      }
      throw error
    }

    // Committed. The previous account, if it was another, is signed out: its hub session is ended
    // (briefly; a hub that does not answer leaves it open, which its next sign-in reports), its scope
    // closes (servers included), and its token is forgotten.
    if let previous, !reopening {
      refresh?.cancel()
      slot.set(nil)
      let ended = await Self.endHubSession(of: previous, within: .seconds(3))
      await forgetToken(of: previous.account, deactivate: true, hubSessionLeftOpen: !ended)
      await Self.close(previous, within: Self.switchCloseBudget)
    }
    // The secret the link named before (an earlier session's) is no longer anyone's.
    if let old = link?.tokenRef, old != ref.rawValue, let oldRef = SecretRef(rawValue: old) {
      _ = try? await scopeContext.secretStore.remove(oldRef)
    }
    active = row
    needsOnboarding = session.needsOnboarding
    reason = nil
    // Signing in to the adopted `workspace` row (after a 401 signed it out, say) copies the prod
    // build's secrets its connections name, if no start has done it yet.
    await copyLegacySecrets(row: row, database: database)
    // A hub that did not say who the user is gets asked, so the placeholder is replaced.
    let scope = await install(row: row, database: database, refreshNames: Self.isPlaceholder(hubUserId))
    // Auth/registry committed and this exact target's fresh scope installed. Other retained
    // identities remain untouched; releasing old work alone never schedules an open.
    migrationDatabases.removeValue(forKey: identity)
    logger.info("signed in as account \(row.id, privacy: .public)")
    // Upload whatever the database holds now (a backlog from before sign-in, or from the last session).
    Task { await scope.hub.backgroundPush(reason: "sign-in") }
    await publish()
    return status()
  }

  /// `hub join` with an enrollment code, the operator path for a hub with sign-up closed: it enrolls
  /// and signs in as that account, exactly as a sign-in would, asking `/v1/me` for the user's id (a
  /// `/v1/me` that fails leaves the placeholder, which the next one replaces). Like a sign-in it offers
  /// the devices this Mac has at that hub, so a Mac that logged out and rejoins keeps its device and
  /// the rows it synced keep their owner. Refused while signed in: joining would bind the signed-in
  /// account's threads to another hub user.
  public func join(url: String, code: String, deviceName: String) async throws -> HubStatus.Result {
    if let scope = slot.get() {
      let org = scope.account.orgName.isEmpty ? "an account" : scope.account.orgName
      throw WorkspaceError(
        .protocolInvalid,
        "This Mac is signed in to \(org). Log out first, then join a hub with an enrollment code.")
    }
    let base = try HubURL.validate(url)
    let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw WorkspaceError(.protocolInvalid, "The device name is empty.") }
    let enrolled: EnrollResponse
    do {
      let device = try deviceSpec(hubURL: base, deviceName: name)
      enrolled = try await scopeContext.makeAPI(base, { nil }).enroll(
        EnrollRequest(code: code, device: device))
    } catch let error as HubError {
      throw HubSync.workspaceError(error, doing: "join the hub")
    }
    let token = enrolled.token
    let me = try? await scopeContext.makeAPI(base, { token }).me()
    _ = try await signIn(
      session: AuthSession(
        deviceId: enrolled.deviceId, token: enrolled.token, org: enrolled.org, user: enrolled.user,
        needsOnboarding: !(me?.onboarded ?? true), userId: me?.userId),
      hubURL: base.absoluteString, deviceName: name)
    let joined = try self.scope()
    _ = try? await joined.hub.pushNow()
    return try await joined.hub.status()
  }

  /// Sign out of the current account: close its scope, forget its token, and publish `account.changed`
  /// with `reason` (nil when the person asked). Nothing happens while nobody is signed in.
  ///
  /// Logging out (`logout(stopWork:)`) adds its own steps before this one: interrupt the running turns
  /// and stop the servers, push once, and end the hub session.
  public func signOut(reason: SignOutReason?) async {
    await acquire()
    defer { release() }
    await performSignOut(reason: reason)
  }

  /// `hub leave`: revoke this device at the hub (best effort), forget its token and the database's
  /// link, and sign out.
  public func leave() async throws -> HubStatus.Result {
    await acquire()
    defer { release() }
    guard let scope = slot.get() else { throw WorkspaceError(.signedOut, Self.signedOutMessage) }
    // Signed out whatever the leave did: once it has begun, the pull and the link are stopped and the
    // client may be gone, so staying signed in would leave the account without sync.
    var failure: (any Error)?
    do {
      try await scope.hub.leave()
    } catch {
      failure = error
      logger.warning(
        "hub leave failed; signing out anyway: \(WorkspaceError.from(error).message, privacy: .public)")
    }
    let unsynced = (try? scope.database.unsyncedChangeCount()) ?? 0
    await performSignOut(reason: nil)
    if let failure { throw failure }
    return HubStatus.Result(joined: false, unsyncedChanges: unsynced, keepAwakeHeld: false)
  }

  /// The hub refused the token of the scope `instance`. Ignored unless that scope is still the current
  /// one: a late report from a scope that has since closed must not sign out a newer session, even of
  /// the same account.
  func hubRejected(instance: UUID) async {
    await acquire()
    defer { release() }
    guard let scope = slot.get(), scope.instance == instance else { return }
    let account = scope.account
    logger.warning("the hub refused account \(account.id, privacy: .public)'s token; signing out")
    await performSignOut(reason: .rejectedByHub(account.orgName.isEmpty ? Self.unnamedOrg : account.orgName))
  }

  /// `hubSessionLeftOpen` records that the hub still holds the token (a log-out that could not reach
  /// it). `drainTimeout` and `serverBudget` bound parts of the scope's close (log-out has already waited
  /// for both), and `closeBudget` the whole of it: what has not finished by then goes on in the
  /// background. `publishing` false leaves the event to the caller (deletion publishes once, after it
  /// drops the account).
  ///
  /// The token is forgotten and the registry row written first, so a close that never ends still
  /// leaves the account signed out.
  func performSignOut(
    reason: SignOutReason?, hubSessionLeftOpen: Bool = false,
    drainTimeout: Duration = AccountScope.drainTimeout, serverBudget: Duration = .seconds(10),
    stoppingServers: Bool = true, closeBudget: Duration? = nil, publishing: Bool = true
  ) async {
    guard let scope = slot.get() else { return }
    refresh?.cancel()
    refresh = nil
    // Commands see "signed out" from here on, not a closing store; the status says so once the scope
    // is closed and the token forgotten.
    slot.set(nil)
    await forgetToken(of: scope.account, deactivate: true, hubSessionLeftOpen: hubSessionLeftOpen)
    await Self.close(
      scope, stoppingServers: stoppingServers, drainTimeout: drainTimeout, serverBudget: serverBudget,
      within: closeBudget)
    active = nil
    needsOnboarding = false
    self.reason = reason
    await scopeContext.diagnostics.invalidate()
    logger.info("signed out of account \(scope.account.id, privacy: .public)")
    if publishing { await publish() }
  }

  // MARK: - Helpers

  /// The row of `hubUserId` on the hub `hubURL` (canonical), however the row spells that hub: one made
  /// by `hub join http://localhost:8080/` is the same hub as the local flavour's.
  func findRow(hubURL: String, hubUserId: String) throws -> AccountRow? {
    try registry.all().first { $0.hubUserId == hubUserId && Self.sameHub($0.hubURL, hubURL) }
  }

  /// Whether two hub URLs name the same hub once canonical.
  static func sameHub(_ a: String, _ b: String) -> Bool {
    (try? HubURL.canonical(a)) == (try? HubURL.canonical(b)) && (try? HubURL.canonical(a)) != nil
  }

  /// How long an account switch waits for the previous account's scope to close.
  static let switchCloseBudget: Duration = .seconds(12)

  /// Close `scope`, waiting at most `budget` (nil: as long as it takes); the rest of the close goes on
  /// in the background.
  static func close(
    _ scope: AccountScope, stoppingServers: Bool = true, drainTimeout: Duration = AccountScope.drainTimeout,
    serverBudget: Duration = .seconds(10), within budget: Duration?,
    migrationObserver: AccountMigrationObserver? = nil, taskExecutor: (any TaskExecutor)? = nil
  ) async {
    let close: @Sendable () async -> Void = {
      migrationObserver?(.scopeCloseWorkEntered, nil)
      await scope.close(
        stoppingServers: stoppingServers, drainTimeout: drainTimeout, serverBudget: serverBudget)
      migrationObserver?(.scopeCloseWorkReturned, nil)
    }
    guard let budget else { return await close() }
    let completed = await Bounded.run(within: budget, executorPreference: taskExecutor, close)
    migrationObserver?(.scopeCloseAwaitReturned, completed)
    if !completed {
      Log.logger("accounts").warning(
        "account \(scope.account.id, privacy: .public)'s scope was still closing when its time ran out")
    }
  }

  /// Start `row`'s scope on its opened database and make it current.
  @discardableResult
  private func install(
    row: AccountRow, database: WorkspaceDatabase, refreshNames: Bool = true
  ) async -> AccountScope {
    let instance = UUID()
    let scope = await AccountScope.open(
      row: row, database: database, context: scopeContext, instance: instance,
      currentAccount: { [weak slot] finalPush in
        guard let scope = slot?.get(), scope.instance == instance, scope.isClosing == finalPush
        else { return nil }
        return scope.account
      },
      onUnauthorized: { [weak self] in await self?.hubRejected(instance: instance) })
    slot.set(scope)
    await scope.hub.start()
    await scopeContext.diagnostics.invalidate()
    if refreshNames { refreshProfile(scope) }
    return scope
  }

  /// Ask `/v1/me` for the account's user id (replacing a placeholder), current names, and whether it
  /// has onboarded, retrying with a backoff while the hub is unreachable. A 401 signs out. An account
  /// that has not joined a hub has nobody to ask.
  private func refreshProfile(_ scope: AccountScope) {
    refresh?.cancel()
    let id = scope.instance
    refresh = Task { [weak self] in
      var backoff: Duration = .seconds(2)
      while !Task.isCancelled {
        do {
          let me = try await scope.hub.me()
          await self?.profileArrived(me, instance: id)
          return
        } catch let error as HubError where error.code == "unauthorized" {
          await self?.hubRejected(instance: id)
          return
        } catch is HubError {
          try? await Task.sleep(for: backoff)
          backoff = min(backoff * 2, .seconds(60))
        } catch {
          return
        }
      }
    }
  }

  func profileArrived(_ me: MeResponse, instance: UUID) async {
    guard let scope = slot.get(), scope.instance == instance, var row = active, row.id == scope.account.id
    else { return }
    let onboarding = !me.onboarded
    let hubUserId = Self.isPlaceholder(row.hubUserId) ? (me.userId ?? row.hubUserId) : row.hubUserId
    guard
      row.displayName != me.user.displayName || row.orgName != me.org.name || row.deviceId != me.deviceId
        || row.hubUserId != hubUserId || needsOnboarding != onboarding
    else { return }
    var updated = row
    updated.displayName = me.user.displayName
    updated.orgName = me.org.name
    updated.deviceId = me.deviceId
    updated.hubUserId = hubUserId
    do {
      try registry.updateProfile(
        id: updated.id, hubUserId: updated.hubUserId, deviceId: updated.deviceId,
        displayName: updated.displayName, orgName: updated.orgName)
      if needsOnboarding != onboarding { try registry.setNeedsOnboarding(id: updated.id, onboarding) }
      row = updated
    } catch {
      // Another row already names this user (it signed in on its own since): keep the placeholder.
      logger.warning(
        "could not record the account's names: \(WorkspaceError.from(error).message, privacy: .public)")
      return
    }
    active = row
    needsOnboarding = onboarding
    scope.update(account: row)
    await publish()
  }

  /// `workspace` for the first account when it is nobody's yet and has not joined a hub (its threads
  /// from before sign-in go to that account); `workspace_<id>` otherwise.
  private func newDatabaseName(id: String) throws -> String {
    let shared = cluster.endpoint.database
    let taken =
      try registry.all().contains { $0.database == shared }
      || slot.get()?.account.database == shared
      || WorkspaceDatabase.linkedHubURL(endpoint: cluster.endpoint, binDir: cluster.binDir) != nil
    return taken ? AccountRegistry.databaseName(id: id) : shared
  }

  /// Remove the account's token from the secret store and its reference from the registry (which also
  /// deactivates the row when `deactivate`, recording `hubSessionLeftOpen`).
  private func forgetToken(of row: AccountRow, deactivate: Bool, hubSessionLeftOpen: Bool = false) async {
    if let ref = row.tokenRef.flatMap(SecretRef.init(rawValue:)) {
      do {
        _ = try await scopeContext.secretStore.remove(ref)
      } catch {
        logger.warning("could not remove account \(row.id, privacy: .public)'s token from the secret store")
      }
    }
    guard deactivate else { return }
    do {
      try registry.signOut(id: row.id, hubSessionLeftOpen: hubSessionLeftOpen)
    } catch {
      logger.warning(
        "could not record account \(row.id, privacy: .public)'s sign-out: \(WorkspaceError.from(error).message, privacy: .public)"
      )
    }
  }

  func publish() async {
    guard let event = try? AdapterEvent.accountChanged(status()) else { return }
    await scopeContext.eventLog.publish(event)
  }

  // MARK: - One transition at a time

  /// The actor is reentrant across each `await`; transitions (start, sign-in, sign-out, a 401) must not
  /// interleave, so each holds this until it ends. Waiters are resumed in order, the lock passing
  /// straight to the next.
  func acquire() async { await transitions.lock() }

  /// `acquire()`, waiting at most `timeout`: a log-out or a deletion that finds another transition
  /// running (an account switch, a sign-in) answers instead of waiting it out.
  func acquire(within timeout: Duration) async throws {
    guard await transitions.lock(within: timeout) else {
      throw WorkspaceError(
        .endpointUnavailable, "This Mac is still signing in or out of an account. Try again in a moment.")
    }
  }

  func release() { transitions.unlock() }
}
