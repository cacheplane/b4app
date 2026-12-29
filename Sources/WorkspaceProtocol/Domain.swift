import Foundation

// Status enums from spec section 5.3. Availability, authentication, transport, turn lifecycle,
// and outcome certainty are separate facts and stay separate types.

public enum ConnectionStatus: String, Codable, Sendable, CaseIterable {
  case unconfigured, connecting, ready, offline, incompatible, error
}

public enum AuthStatus: String, Codable, Sendable, CaseIterable {
  case notRequired = "not_required"
  case unknown, required, authenticating, authenticated, error
}

public enum TransportStatus: String, Codable, Sendable, CaseIterable {
  case disconnected, connecting, connected, reconnecting
}

public enum TurnStatus: String, Codable, Sendable, CaseIterable {
  case submitting, running
  case waitingForUser = "waiting_for_user"
  case stopping, reconciling, terminal
}

public enum TurnOutcome: String, Codable, Sendable, CaseIterable {
  case completed, cancelled, failed
}

public enum SubmissionState: String, Codable, Sendable, CaseIterable {
  case prepared, acknowledged, unknown
}

public enum ConnectionKind: String, Codable, Sendable, CaseIterable {
  case codex, claude, b4, agentProtocol
}

/// The immutable protocol selected for a new Agent Protocol connection.
public enum ProtocolPeerProfile: String, Codable, Sendable, CaseIterable {
  case b4, agentProtocol
}

/// Explicit endpoint authentication. Values remain in the credential store.
public enum ConnectionAuthMode: String, Codable, Sendable, CaseIterable {
  case none, bearer, header
}

public enum ProtocolRetiredReason: String, Codable, Sendable {
  case agentProtocolCutover = "agent_protocol_cutover"
}

/// B4 connections are managed (coordinator owns the process) or attached (local or remote).
public enum B4Mode: String, Codable, Sendable, CaseIterable {
  case managedLocal = "managed_local"
  case attachedLocal = "attached_local"
  case remote
}

public enum CapabilityKey: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
  case streaming
  case nativeResume = "native_resume"
  case historyRetrieval = "history_retrieval"
  case explicitInterruption = "explicit_interruption"
  case reconnect
  case permissionDecisions = "permission_decisions"
  case userQuestions = "user_questions"
  case modelSelection = "model_selection"
}

public enum CapabilityState: String, Codable, Sendable, CaseIterable {
  case supported, unsupported, unverified
}

public typealias Capabilities = [CapabilityKey: CapabilityState]

extension Capabilities {
  public static var unverified: Capabilities {
    Dictionary(uniqueKeysWithValues: CapabilityKey.allCases.map { ($0, CapabilityState.unverified) })
  }
}

/// Connection profile. Secrets are referenced by id and never stored here.
public struct Connection: Codable, Sendable, Equatable, Identifiable {
  public var id: String
  public var kind: ConnectionKind
  public var label: String
  public var enabled: Bool
  public var profileRevision: Int
  /// Executable path for codex and claude; deployment base URL for protocol connections.
  public var target: String
  /// Historical B4 route key such as "/research#agent"; never a new protocol admission alias.
  public var routeKey: String?
  /// The selected protocol and exact canonical catalog Agent ID. Absent on historical profiles.
  public var peerProfile: ProtocolPeerProfile?
  public var agentId: String?
  public var b4Mode: B4Mode?
  public var localServerId: String?
  public var authReference: String?
  /// Owner-local endpoint authentication settings; no credential value is stored here.
  public var authMode: ConnectionAuthMode?
  public var authHeaderName: String?
  /// Mirrored retirement facts, written only after verified sync protocol activation.
  public var protocolRetiredAt: String?
  public var protocolRetiredReason: ProtocolRetiredReason?
  /// The native identity the connection last presented (account email, endpoint origin). Threads
  /// carry the scope they were created under; a different scope means another account or server
  /// and old threads are never retargeted (spec 5.1).
  public var nativeScope: String?
  /// The environment a local B4 connection serves: the environment of its managed server's folder. Nil for
  /// every other connection, and absent in payloads older than M8c.
  public var environmentId: String?
  /// The device id of the Mac that owns the connection, from the phone's mirror; nil on the Mac. The
  /// phone offers an environment only the connections of the Mac that owns that environment (M8c).
  public var ownerDeviceId: String?
  public var capabilities: Capabilities
  /// The models the runtime offers for a new thread, read when the connection is inspected; nil for
  /// B4 and until the first inspection.
  public var models: [RuntimeModel]?
  /// The commands the runtime runs from a message that starts with `/name`, as it last reported
  /// them on the Mac that owns the connection; nil for B4 and until the runtime has reported.
  public var commands: [RuntimeCommand]?
  public var status: ConnectionStatus
  public var authStatus: AuthStatus
  public var createdAt: String
  public var updatedAt: String

  /// Historical B4 profiles are read-only immediately, independently of delayed mirrored facts.
  public var isProtocolReadOnly: Bool { kind == .b4 }

  /// Managed connections leave with their project.
  public var canRemoveIndividually: Bool { enabled && localServerId == nil && b4Mode != .managedLocal }

  public init(
    id: String, kind: ConnectionKind, label: String, enabled: Bool = true, profileRevision: Int = 0,
    target: String, routeKey: String? = nil, b4Mode: B4Mode? = nil, localServerId: String? = nil,
    authReference: String? = nil, nativeScope: String? = nil, environmentId: String? = nil,
    peerProfile: ProtocolPeerProfile? = nil, agentId: String? = nil,
    authMode: ConnectionAuthMode? = nil, authHeaderName: String? = nil,
    protocolRetiredAt: String? = nil, protocolRetiredReason: ProtocolRetiredReason? = nil,
    ownerDeviceId: String? = nil, capabilities: Capabilities = .unverified, models: [RuntimeModel]? = nil,
    commands: [RuntimeCommand]? = nil,
    status: ConnectionStatus = .unconfigured, authStatus: AuthStatus = .unknown,
    createdAt: String = Timestamp.now(), updatedAt: String = Timestamp.now()
  ) {
    self.id = id
    self.kind = kind
    self.label = label
    self.enabled = enabled
    self.profileRevision = profileRevision
    self.target = target
    self.routeKey = routeKey
    self.peerProfile = peerProfile
    self.agentId = agentId
    self.b4Mode = b4Mode
    self.localServerId = localServerId
    self.authReference = authReference
    self.authMode = authMode
    self.authHeaderName = authHeaderName
    self.protocolRetiredAt = protocolRetiredAt
    self.protocolRetiredReason = protocolRetiredReason
    self.nativeScope = nativeScope
    self.environmentId = environmentId
    self.ownerDeviceId = ownerDeviceId
    self.capabilities = capabilities
    self.models = models
    self.commands = commands
    self.status = status
    self.authStatus = authStatus
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

public enum LocalServerLaunchMode: String, Codable, Sendable, CaseIterable {
  case development, source
}

public enum LocalServerHealth: String, Codable, Sendable, CaseIterable {
  case stopped, starting, ready, unhealthy, unknown
}

/// One route of an inspected project, from `b4 routes --json`. The protocol route key is `id#kind`.
public struct LocalServerRoute: Codable, Sendable, Equatable, Hashable {
  public var id: String
  public var kind: String
  public var entryFile: String

  public init(id: String, kind: String, entryFile: String) {
    self.id = id
    self.kind = kind
    self.entryFile = entryFile
  }

  public var key: String { "\(id)#\(kind)" }
}

/// A registered local B4 project and its launch profile (spec 9.4). `pid` and `processStartedAt`
/// together with the argv are the verified child identity; a pid alone never establishes ownership.
public struct LocalServer: Codable, Sendable, Equatable, Identifiable {
  public var id: String
  /// CLI handle; unique. Defaults to the project directory name.
  public var name: String
  public var projectPath: String
  public var nodePath: String
  public var cliPath: String
  public var cliVersion: String?
  public var launchMode: LocalServerLaunchMode
  public var envFilePath: String?
  public var requestedPort: Int?
  public var actualPort: Int?
  public var generation: Int
  public var pid: Int32?
  /// Seconds since the epoch at which the owned process started, read from the kernel.
  public var processStartedAt: Double?
  public var ownershipVerified: Bool
  public var health: LocalServerHealth
  public var statusMessage: String?
  public var routes: [LocalServerRoute]
  public var logPath: String?
  public var createdAt: String
  public var updatedAt: String

  public init(
    id: String, name: String, projectPath: String, nodePath: String, cliPath: String,
    cliVersion: String? = nil, launchMode: LocalServerLaunchMode, envFilePath: String? = nil,
    requestedPort: Int? = nil, actualPort: Int? = nil, generation: Int = 0, pid: Int32? = nil,
    processStartedAt: Double? = nil, ownershipVerified: Bool = false, health: LocalServerHealth = .stopped,
    statusMessage: String? = nil, routes: [LocalServerRoute] = [], logPath: String? = nil,
    createdAt: String = Timestamp.now(), updatedAt: String = Timestamp.now()
  ) {
    self.id = id
    self.name = name
    self.projectPath = projectPath
    self.nodePath = nodePath
    self.cliPath = cliPath
    self.cliVersion = cliVersion
    self.launchMode = launchMode
    self.envFilePath = envFilePath
    self.requestedPort = requestedPort
    self.actualPort = actualPort
    self.generation = generation
    self.pid = pid
    self.processStartedAt = processStartedAt
    self.ownershipVerified = ownershipVerified
    self.health = health
    self.statusMessage = statusMessage
    self.routes = routes
    self.logPath = logPath
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

/// Whether the native session behind a thread can still be continued (spec 3.3, 5.1). The cached
/// transcript stays readable in every state; only `available` threads accept a new turn.
public enum ThreadContinuity: String, Codable, Sendable, CaseIterable {
  case available
  /// The runtime no longer has the native session (thread, transcript, or checkpoint).
  case missing
  /// The connection now presents another native identity (account or server) than the thread's.
  case identityChanged = "identity_changed"
}

public struct ConversationThread: Codable, Sendable, Equatable, Identifiable {
  public var id: String
  public var connectionId: String
  public var nativeThreadId: String
  /// Namespace for native ids (account profile, server origin) so identical ids never collide.
  public var nativeScope: String
  public var title: String
  /// Working directory for harness threads, route key for B4 threads.
  public var context: String?
  public var pinned: Bool
  public var archived: Bool
  public var continuity: ThreadContinuity
  public var createdAt: String
  public var updatedAt: String
  /// The environment this thread belongs to; nil until it is assigned one.
  public var environmentId: String?
  /// The latest turn the owner has read; a terminal latest turn with another id is unread.
  public var readTurnId: String?
  /// Computed on read from turns and runtime requests; never a database column.
  public var activity: ThreadActivity?
  /// The name of the Mac that owns the thread; only the phone's mirror fills it, never a column.
  public var ownerDeviceName: String?
  /// The device id of the Mac that owns the thread, from the phone's mirror; nil on the Mac. The phone
  /// matches it against `host.presence` (M8c), so a thread's controls follow its own Mac.
  public var ownerDeviceId: String?
  /// When the owner deleted the thread (settings: deleting threads). A deleted thread is kept, never
  /// shown, and never used for personal memory; nil while it is not deleted.
  public var userDeletedAt: String?
  /// The model chosen for the thread, a `RuntimeModel.id`; nil when none was chosen and the runtime
  /// picks its default.
  public var model: String?
  /// The permission mode chosen for the thread, a `PermissionOption.id`; nil when none was chosen and
  /// the runtime's own configuration applies.
  public var permission: String?
  /// When the owner last looked at the thread's background tasks; a failure that ended after it is unseen.
  public var tasksSeenAt: String?

  public init(
    id: String, connectionId: String, nativeThreadId: String, nativeScope: String = "", title: String = "",
    context: String? = nil, pinned: Bool = false, archived: Bool = false,
    continuity: ThreadContinuity = .available,
    createdAt: String = Timestamp.now(), updatedAt: String = Timestamp.now(),
    environmentId: String? = nil, readTurnId: String? = nil, activity: ThreadActivity? = nil,
    ownerDeviceName: String? = nil, ownerDeviceId: String? = nil, userDeletedAt: String? = nil,
    model: String? = nil, permission: String? = nil, tasksSeenAt: String? = nil
  ) {
    self.id = id
    self.connectionId = connectionId
    self.nativeThreadId = nativeThreadId
    self.userDeletedAt = userDeletedAt
    self.nativeScope = nativeScope
    self.title = title
    self.context = context
    self.pinned = pinned
    self.archived = archived
    self.continuity = continuity
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.environmentId = environmentId
    self.readTurnId = readTurnId
    self.activity = activity
    self.ownerDeviceName = ownerDeviceName
    self.ownerDeviceId = ownerDeviceId
    self.model = model
    self.permission = permission
    self.tasksSeenAt = tasksSeenAt
  }
}

extension ConversationThread {
  /// True when `connection` now presents a different native identity than this thread was created
  /// under; such a thread never continues there (spec 5.1), and its runtime copy is not deleted.
  public func identityChanged(on connection: Connection) -> Bool {
    guard !nativeScope.isEmpty, let scope = connection.nativeScope, !scope.isEmpty else { return false }
    return scope != nativeScope
  }
}

public struct Turn: Codable, Sendable, Equatable, Identifiable {
  public var id: String
  public var threadId: String
  public var operationId: String
  public var nativeTurnId: String?
  public var inputRef: String?
  public var status: TurnStatus
  public var submission: SubmissionState
  public var outcome: TurnOutcome?
  /// How many agents the turn started are still running. Absent or null on the wire reads as 0.
  public var openWork: Int
  /// Null for a turn the owner sent; the runtime's word for a turn it started itself.
  public var origin: String?
  public var createdAt: String
  public var updatedAt: String

  public init(
    id: String, threadId: String, operationId: String, nativeTurnId: String? = nil, inputRef: String? = nil,
    status: TurnStatus = .submitting, submission: SubmissionState = .prepared, outcome: TurnOutcome? = nil,
    openWork: Int = 0, origin: String? = nil,
    createdAt: String = Timestamp.now(), updatedAt: String = Timestamp.now()
  ) {
    self.id = id
    self.threadId = threadId
    self.operationId = operationId
    self.nativeTurnId = nativeTurnId
    self.inputRef = inputRef
    self.status = status
    self.submission = submission
    self.outcome = outcome
    self.openWork = openWork
    self.origin = origin
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  private enum CodingKeys: String, CodingKey {
    case id, threadId, operationId, nativeTurnId, inputRef, status, submission, outcome, openWork, origin
    case createdAt, updatedAt
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    threadId = try c.decode(String.self, forKey: .threadId)
    operationId = try c.decode(String.self, forKey: .operationId)
    nativeTurnId = try c.decodeIfPresent(String.self, forKey: .nativeTurnId)
    inputRef = try c.decodeIfPresent(String.self, forKey: .inputRef)
    status = try c.decode(TurnStatus.self, forKey: .status)
    submission = try c.decode(SubmissionState.self, forKey: .submission)
    outcome = try c.decodeIfPresent(TurnOutcome.self, forKey: .outcome)
    openWork = try c.decodeIfPresent(Int.self, forKey: .openWork) ?? 0
    origin = try c.decodeIfPresent(String.self, forKey: .origin)
    createdAt = try c.decode(String.self, forKey: .createdAt)
    updatedAt = try c.decode(String.self, forKey: .updatedAt)
  }
}

public enum DisplayItemRole: String, Codable, Sendable, CaseIterable {
  case user, assistant, tool, system
}

public enum DisplayProvenance: String, Codable, Sendable, CaseIterable {
  case live, snapshot, cache
}

public struct DisplayItem: Codable, Sendable, Equatable, Identifiable {
  public var id: String
  public var threadId: String
  public var turnId: String?
  public var nativeItemId: String?
  public var role: DisplayItemRole
  public var type: String
  public var payload: JSONValue
  public var sequence: Int
  public var provenance: DisplayProvenance
  public var createdAt: String

  public init(
    id: String, threadId: String, turnId: String? = nil, nativeItemId: String? = nil, role: DisplayItemRole,
    type: String, payload: JSONValue, sequence: Int, provenance: DisplayProvenance,
    createdAt: String = Timestamp.now()
  ) {
    self.id = id
    self.threadId = threadId
    self.turnId = turnId
    self.nativeItemId = nativeItemId
    self.role = role
    self.type = type
    self.payload = payload
    self.sequence = sequence
    self.provenance = provenance
    self.createdAt = createdAt
  }
}

public enum RuntimeRequestKind: String, Codable, Sendable, CaseIterable {
  case commandApproval = "command_approval"
  case fileChangeApproval = "file_change_approval"
  case toolPermission = "tool_permission"
  case userQuestion = "user_question"
  case elicitation
  case unknown
}

public enum RuntimeRequestState: String, Codable, Sendable, CaseIterable {
  case pending, resolved, expired
}

public struct RuntimeRequest: Codable, Sendable, Equatable, Identifiable {
  public var id: String
  public var nativeRequestId: String
  public var threadId: String
  public var turnId: String?
  public var adapterGeneration: Int
  public var kind: RuntimeRequestKind
  public var state: RuntimeRequestState
  public var payload: JSONValue
  public var createdAt: String
  public var updatedAt: String

  public init(
    id: String, nativeRequestId: String, threadId: String, turnId: String? = nil, adapterGeneration: Int,
    kind: RuntimeRequestKind, state: RuntimeRequestState = .pending, payload: JSONValue,
    createdAt: String = Timestamp.now(), updatedAt: String = Timestamp.now()
  ) {
    self.id = id
    self.nativeRequestId = nativeRequestId
    self.threadId = threadId
    self.turnId = turnId
    self.adapterGeneration = adapterGeneration
    self.kind = kind
    self.state = state
    self.payload = payload
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  /// The payload's key for `isAnswerKept`.
  public static let answerKeptKey = "answerKept"

  /// The coordinator holds an answer to this Agent Protocol prompt and takes no other. A turn's answers go
  /// to the agent together, once every prompt has one, so until then, and until the agent confirms them,
  /// the request stays pending.
  public var isAnswerKept: Bool { payload[Self.answerKeptKey]?.boolValue == true }
}

/// Unsent user text. Never treated as a dispatched request.
public struct Draft: Codable, Sendable, Equatable {
  public var threadId: String
  public var text: String
  public var updatedAt: String

  public init(threadId: String, text: String, updatedAt: String = Timestamp.now()) {
    self.threadId = threadId
    self.text = text
    self.updatedAt = updatedAt
  }
}

public enum RuntimeKind: String, Codable, Sendable, CaseIterable {
  case node, codex, claude, b4
}

public enum ExecutableSource: String, Codable, Sendable, CaseIterable {
  case explicit, path, fallback, missing
}

public struct RuntimeDiagnostic: Codable, Sendable, Equatable {
  public var kind: RuntimeKind
  public var executablePath: String?
  public var source: ExecutableSource
  public var version: String?
  public var status: ConnectionStatus
  public var authStatus: AuthStatus
  public var message: String?

  public init(
    kind: RuntimeKind, executablePath: String?, source: ExecutableSource, version: String?,
    status: ConnectionStatus, authStatus: AuthStatus, message: String?
  ) {
    self.kind = kind
    self.executablePath = executablePath
    self.source = source
    self.version = version
    self.status = status
    self.authStatus = authStatus
    self.message = message
  }
}

public struct CoordinatorInfo: Codable, Sendable, Equatable {
  public var version: String
  public var pid: Int32
  public var startedAt: String
  public var epoch: String
  public var sequence: Int
  public var runtimeDir: String
  public var dataDir: String
  public var socketPath: String
  public var databasePath: String
  public var host: String
  /// Where the coordinator keeps secrets (D-051), e.g. "data-protection keychain (<group>)"; older
  /// coordinators omit it.
  public var secretStore: String?

  public init(
    version: String, pid: Int32, startedAt: String, epoch: String, sequence: Int, runtimeDir: String,
    dataDir: String, socketPath: String, databasePath: String, host: String, secretStore: String? = nil
  ) {
    self.version = version
    self.pid = pid
    self.startedAt = startedAt
    self.epoch = epoch
    self.sequence = sequence
    self.runtimeDir = runtimeDir
    self.dataDir = dataDir
    self.socketPath = socketPath
    self.databasePath = databasePath
    self.host = host
    self.secretStore = secretStore
  }
}

public struct HostInfo: Codable, Sendable, Equatable {
  public var platform: String
  public var arch: String
  public var release: String

  public init(platform: String, arch: String, release: String) {
    self.platform = platform
    self.arch = arch
    self.release = release
  }
}

public struct RecentError: Codable, Sendable, Equatable {
  public var at: String
  public var scope: String
  public var code: String
  public var message: String

  public init(at: String = Timestamp.now(), scope: String, code: String, message: String) {
    self.at = at
    self.scope = scope
    self.code = code
    self.message = message
  }
}

/// A device's link to the hub as its diagnostics show it (M8a). The token is never part of it.
public struct SyncDiagnostic: Codable, Sendable, Equatable {
  public var hubURL: String
  public var deviceName: String
  /// The hub sequence this device has applied through.
  public var cursor: Int
  public var lastSyncAt: String?
  public var lastError: String?
  /// Mirrored rows this build cannot decode (written by a newer Mac): kept, but not shown.
  public var undecodableRows: Int
  /// Local edits not yet accepted by the hub.
  public var pendingUploads: Int
  /// Edits the hub refused over this device's lifetime (a column the device may not write, or a value
  /// too large); they are dropped from the queue and counted here.
  public var refusedUploads: Int

  public init(
    hubURL: String, deviceName: String, cursor: Int, lastSyncAt: String?, lastError: String?,
    undecodableRows: Int = 0, pendingUploads: Int = 0, refusedUploads: Int = 0
  ) {
    self.hubURL = hubURL
    self.deviceName = deviceName
    self.cursor = cursor
    self.lastSyncAt = lastSyncAt
    self.lastError = lastError
    self.undecodableRows = undecodableRows
    self.pendingUploads = pendingUploads
    self.refusedUploads = refusedUploads
  }

  private enum CodingKeys: String, CodingKey {
    case hubURL, deviceName, cursor, lastSyncAt, lastError, undecodableRows, pendingUploads, refusedUploads
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    hubURL = try container.decode(String.self, forKey: .hubURL)
    deviceName = try container.decode(String.self, forKey: .deviceName)
    cursor = try container.decode(Int.self, forKey: .cursor)
    lastSyncAt = try container.decodeIfPresent(String.self, forKey: .lastSyncAt)
    lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
    undecodableRows = try container.decodeIfPresent(Int.self, forKey: .undecodableRows) ?? 0
    pendingUploads = try container.decodeIfPresent(Int.self, forKey: .pendingUploads) ?? 0
    refusedUploads = try container.decodeIfPresent(Int.self, forKey: .refusedUploads) ?? 0
  }
}

public struct DiagnosticsReport: Codable, Sendable, Equatable {
  public var coordinator: CoordinatorInfo
  public var host: HostInfo
  public var runtimes: [RuntimeDiagnostic]
  public var recentErrors: [RecentError]
  /// The hub link of a mirroring device; nil from the coordinator and absent in older reports.
  public var sync: SyncDiagnostic?
  /// The Mac's relay link to the hub (M8c), while joined; nil otherwise, from the phone, and absent in
  /// older reports.
  public var relay: HubLinkStatus?
  /// Whether the "keep the Mac awake" power assertion is held (M8c); nil from the phone and absent in
  /// older reports.
  public var keepAwakeHeld: Bool?
  /// Runtime deletes of deleted threads still waiting or not supported, by runtime; nil from the phone
  /// and absent in older reports.
  public var threadDeletes: [ThreadDeleteSummary]?

  public init(
    coordinator: CoordinatorInfo, host: HostInfo, runtimes: [RuntimeDiagnostic], recentErrors: [RecentError],
    sync: SyncDiagnostic? = nil, relay: HubLinkStatus? = nil, keepAwakeHeld: Bool? = nil,
    threadDeletes: [ThreadDeleteSummary]? = nil
  ) {
    self.coordinator = coordinator
    self.host = host
    self.runtimes = runtimes
    self.recentErrors = recentErrors
    self.sync = sync
    self.relay = relay
    self.keepAwakeHeld = keepAwakeHeld
    self.threadDeletes = threadDeletes
  }
}

/// ISO 8601 timestamps with fractional seconds; strings on the wire, never Date.
public enum Timestamp {
  private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

  public static func now() -> String { string(from: Date()) }
  public static func string(from date: Date) -> String { date.formatted(style) }
  public static func date(from string: String) -> Date? { try? style.parse(string) }

  /// `string` in the one shape `now()` writes (milliseconds and `Z`), so stored times compare
  /// bytewise; nil when it is not an ISO 8601 time. A string already in that shape is returned as it
  /// is: a round trip through `Date` can come back a millisecond low, because formatting truncates.
  public static func normalized(_ string: String) -> String? {
    if isNormalized(string) { return string }
    guard let date = date(from: string) else { return nil }
    // Round to the millisecond, then nudge inside it, so the formatter's truncation keeps it.
    let ms = (date.timeIntervalSince1970 * 1000).rounded()
    return self.string(from: Date(timeIntervalSince1970: ms / 1000 + 0.0001))
  }

  private static func isNormalized(_ s: String) -> Bool {
    let u = Array(s.utf8)
    guard u.count == 24, date(from: s) != nil else { return false }
    let digits = [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18, 20, 21, 22]
    let marks: [Int: UInt8] = [4: 45, 7: 45, 10: 84, 13: 58, 16: 58, 19: 46, 23: 90]
    return digits.allSatisfy { (48...57).contains(u[$0]) } && marks.allSatisfy { u[$0.key] == $0.value }
  }
}

extension DisplayItem {
  /// Whether an item's payload is work that can outlive its turn: an agent (`agent`). In progress, it is
  /// the turn's open work. A background shell is not: it is a task row (the background tasks decision,
  /// which amends D-295), and a stored item that still carries `background` is read as any other step.
  public static func isBackgroundWork(_ payload: JSONValue) -> Bool {
    payload["agent"]?.boolValue == true
  }
}
