import Foundation

/// Result of inspecting a connection without issuing inference (spec sections 3.2 and 6).
public struct ConnectionInspection: Codable, Sendable, Equatable {
  public var status: ConnectionStatus
  public var authStatus: AuthStatus
  public var executablePath: String?
  public var version: String?
  /// Native identity used to namespace thread ids, e.g. account email or endpoint origin.
  public var nativeScope: String?
  public var capabilities: Capabilities
  /// The models the runtime offers for a new thread; nil when the adapter did not read them.
  public var models: [RuntimeModel]?
  /// The commands the runtime runs from a message; nil when the adapter did not read them here.
  public var commands: [RuntimeCommand]?
  public var message: String?
  public var error: WorkspaceError?

  public init(
    status: ConnectionStatus = .unconfigured, authStatus: AuthStatus = .unknown,
    executablePath: String? = nil,
    version: String? = nil, nativeScope: String? = nil, capabilities: Capabilities = .unverified,
    models: [RuntimeModel]? = nil, commands: [RuntimeCommand]? = nil, message: String? = nil,
    error: WorkspaceError? = nil
  ) {
    self.status = status
    self.authStatus = authStatus
    self.executablePath = executablePath
    self.version = version
    self.nativeScope = nativeScope
    self.capabilities = capabilities
    self.models = models
    self.commands = commands
    self.message = message
    self.error = error
  }
}

public struct NewSessionInput: Sendable, Equatable {
  public var workingDirectory: String?
  public var routeKey: String?
  public var model: String?
  /// A permission mode id from the runtime's catalog (`RuntimeOptions`); nil leaves the runtime's default.
  public var permission: String?
  public var additionalDirectories: [String]
  public init(
    workingDirectory: String? = nil, routeKey: String? = nil, model: String? = nil,
    permission: String? = nil, additionalDirectories: [String] = []
  ) {
    self.workingDirectory = workingDirectory
    self.routeKey = routeKey
    self.model = model
    self.permission = permission
    self.additionalDirectories = additionalDirectories
  }
}

public struct NativeSessionRef: Codable, Sendable, Equatable {
  public var nativeSessionId: String
  public var nativeScope: String
  /// The canonical project an imported session must still belong to. Nil for app-created sessions.
  public var importDirectory: String?
  public init(nativeSessionId: String, nativeScope: String, importDirectory: String? = nil) {
    self.nativeSessionId = nativeSessionId
    self.nativeScope = nativeScope
    self.importDirectory = importDirectory
  }

  /// Even a warm adapter must compare against fresh runtime evidence.
  package func checkImportScope(_ current: String?) throws {
    guard let current, !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !nativeScope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw WorkspaceError(.authRequired, "Sign in to verify the account for this session.") }
    guard nativeScope == current else {
      throw WorkspaceError(
        .identityChanged, "The signed-in account has changed since this connection was checked.")
    }
  }

  /// The binding is already canonical. Resolving it again could silently follow a replaced symlink.
  package func checkImportDirectory(_ path: String?) throws {
    guard let importDirectory else { return }
    guard let path, path.hasPrefix("/"), !path.utf8.contains(0),
      URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path == importDirectory
    else {
      throw WorkspaceError(
        .protocolInvalid, "The session's original project does not match this folder.",
        details: ["reason": "native_project_mismatch"])
    }
  }
}

public struct SnapshotItem: Codable, Sendable, Equatable {
  public var nativeItemId: String?
  /// Optional native turn identity for matching a checkpoint message to its completed live row.
  public var nativeTurnId: String?
  public var role: String
  public var type: String
  public var payload: JSONValue
  public init(
    nativeItemId: String?, role: String, type: String, payload: JSONValue, nativeTurnId: String? = nil
  ) {
    self.nativeItemId = nativeItemId
    self.nativeTurnId = nativeTurnId
    self.role = role
    self.type = type
    self.payload = payload
  }
}

public struct ActiveTurnRef: Codable, Sendable, Equatable {
  public var nativeTurnId: String
  public init(nativeTurnId: String) { self.nativeTurnId = nativeTurnId }
}

public struct RuntimeRequestRef: Codable, Sendable, Equatable {
  public var nativeRequestId: String
  public var kind: RuntimeRequestKind
  public var adapterGeneration: Int
  public init(nativeRequestId: String, kind: RuntimeRequestKind, adapterGeneration: Int) {
    self.nativeRequestId = nativeRequestId
    self.kind = kind
    self.adapterGeneration = adapterGeneration
  }
}

public struct SessionSnapshot: Codable, Sendable, Equatable {
  public var ref: NativeSessionRef
  public var title: String?
  public var items: [SnapshotItem]
  public var activeTurn: ActiveTurnRef?
  public var pendingRequests: [RuntimeRequestRef]
  public var truncated: Bool
  public init(
    ref: NativeSessionRef, title: String?, items: [SnapshotItem], activeTurn: ActiveTurnRef?,
    pendingRequests: [RuntimeRequestRef], truncated: Bool
  ) {
    self.ref = ref
    self.title = title
    self.items = items
    self.activeTurn = activeTurn
    self.pendingRequests = pendingRequests
    self.truncated = truncated
  }
}

public struct TurnInput: Sendable, Equatable {
  public var operationId: String
  public var text: String
  public var workingDirectory: String?
  /// The thread's model and permission mode ids; nil leaves the runtime's default.
  public var model: String?
  public var permission: String?
  public var additionalDirectories: [String]
  /// The owner's consent to a restart, when only a restart can apply the send's settings.
  public var allowRestart: Bool
  public init(
    operationId: String, text: String, workingDirectory: String? = nil, model: String? = nil,
    permission: String? = nil, additionalDirectories: [String] = [], allowRestart: Bool = false
  ) {
    self.operationId = operationId
    self.text = text
    self.workingDirectory = workingDirectory
    self.model = model
    self.permission = permission
    self.additionalDirectories = additionalDirectories
    self.allowRestart = allowRestart
  }
}

public struct SubmissionReceipt: Sendable, Equatable {
  public var nativeTurnId: String?
  public var acknowledged: Bool
  public init(nativeTurnId: String?, acknowledged: Bool) {
    self.nativeTurnId = nativeTurnId
    self.acknowledged = acknowledged
  }
}

public struct StopReceipt: Sendable, Equatable {
  public var confirmed: Bool
  public var outcome: TurnOutcome?
  public init(confirmed: Bool, outcome: TurnOutcome?) {
    self.confirmed = confirmed
    self.outcome = outcome
  }
}

public enum RuntimeDecision: String, Codable, Sendable, Equatable, CaseIterable {
  case allowOnce = "allow_once"
  case allowAlways = "allow_always"
  case deny
}

public enum RuntimeResponse: Sendable, Equatable {
  case decision(RuntimeDecision)
  case answers([String: [String]])
  case decline(reason: String)
}

public enum ActiveTurnOutcome: Sendable, Equatable {
  case known(TurnOutcome)
  case unknown
  /// The runtime is waiting on a durable prompt the adapter has re-opened as runtime requests.
  case parked
}

public struct ReconcileResult: Sendable, Equatable {
  public var snapshot: SessionSnapshot?
  public var activeTurnOutcome: ActiveTurnOutcome?
  public init(snapshot: SessionSnapshot?, activeTurnOutcome: ActiveTurnOutcome?) {
    self.snapshot = snapshot
    self.activeTurnOutcome = activeTurnOutcome
  }
}

/// The normalized adapter surface (spec section 6). Native details stay inside each adapter.
/// Authentication and server supervision are separate services, not adapter methods.
public protocol AgentAdapter: Sendable {
  var kind: ConnectionKind { get }
  func inspectConnection() async throws -> ConnectionInspection
  func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef
  func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot
  func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt
  func interrupt(_ ref: NativeSessionRef, turn: ActiveTurnRef) async throws -> StopReceipt
  func respond(_ ref: RuntimeRequestRef, response: RuntimeResponse) async throws
  /// Ask the runtime what became of `turn` (nil: just refresh). Never assumes success.
  func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult
  func events() -> AsyncStream<AdapterEvent>
  /// Closes adapter resources. Never an implicit remote cancel.
  func dispose() async
  /// Delete the runtime's copy of a thread the owner deleted (settings: deleting threads).
  func deleteSession(_ ref: NativeSessionRef) async throws -> SessionDeletion
  /// Stop every background agent the session still runs. The agents' ends arrive as ordinary item events.
  /// An implementation must be safe to call when nothing is open, and right after `interrupt` (the
  /// coordinator asks again after an interrupt, from its own count, which may lag the runtime's).
  func stopOpenWork(_ ref: NativeSessionRef) async throws
  /// Throws a refusal when this send cannot be taken now. Called before the turn row is made. An adapter
  /// may apply the send's settings here (what it applied stays applied); a refusal still leaves no trace
  /// in the thread: no turn, no item.
  func admitSend(_ ref: NativeSessionRef, input: TurnInput) async throws
  /// Whether a send during a running turn can be handed to `steer` instead of refused.
  var canSteer: Bool { get }
  /// Hand a message the owner sent during `turn` to the runtime. The coordinator has already stored it as
  /// the user item `itemId` of that turn; the adapter names it by that id so its echo links to the item.
  /// Only the event stream makes a new turn row for it (if the turn ended first), never this return.
  func steer(_ ref: NativeSessionRef, turn: ActiveTurnRef, text: String, itemId: String) async throws
  /// Stop one background task of the session. Its end arrives as a `backgroundTaskReported` event; the
  /// coordinator never marks it ended on this return alone.
  func stopBackgroundTask(_ ref: NativeSessionRef, nativeId: String, stopHandle: String?) async throws
}

extension AgentAdapter {
  /// By default every send is taken.
  public func admitSend(_ ref: NativeSessionRef, input: TurnInput) async throws {}

  /// An adapter without its own delete leaves the runtime's copy alone.
  public func deleteSession(_ ref: NativeSessionRef) async throws -> SessionDeletion { .unsupported }

  /// An adapter that cannot stop background agents says so; it never reports a stop that did not happen.
  public func stopOpenWork(_ ref: NativeSessionRef) async throws {
    throw WorkspaceError(
      .unsupportedCapability,
      "Stopping background agents arrives with the Claude Code and Codex adapter changes of the runtime turns design."
    )
  }

  /// By default a send during a running turn is refused, as before.
  public var canSteer: Bool { false }

  /// An adapter that cannot steer says so; it never reports a steer that did not happen.
  public func steer(_ ref: NativeSessionRef, turn: ActiveTurnRef, text: String, itemId: String) async throws {
    throw WorkspaceError(
      .unsupportedCapability,
      "Sending during a running turn arrives with the Claude Code and Codex adapter changes of the send-during-a-turn plan."
    )
  }

  /// An adapter that cannot stop a background task says so; it never reports a stop that did not happen.
  public func stopBackgroundTask(_ ref: NativeSessionRef, nativeId: String, stopHandle: String?) async throws
  {
    throw WorkspaceError(
      .unsupportedCapability,
      "Stopping a background task arrives with the background tasks work for this runtime.")
  }
}

/// Result of starting a runtime's official sign-in. The caller opens `authUrl`; completion arrives as
/// a `connection.changed` event. Never carries tokens.
public struct LoginStart: Codable, Sendable, Equatable {
  public var authUrl: String
  public var loginId: String
  public init(authUrl: String, loginId: String) {
    self.authUrl = authUrl
    self.loginId = loginId
  }
}

/// What became of a runtime's copy of a deleted thread. A thrown error means the runtime could not be
/// reached, and the delete is tried again later.
public enum SessionDeletion: String, Codable, Sendable {
  /// The runtime deleted it.
  case deleted
  /// The runtime has no such thread (already deleted, or never kept).
  case alreadyGone
  /// The runtime cannot delete a thread (an older Codex, a B4 server without the route).
  case unsupported
}

/// Adapters whose runtime answers a plan-usage question on demand (Codex). Nil: nothing reported.
public protocol UsageReporting: Sendable {
  func readUsage() async throws -> UsageReading?
}

/// Adapters whose runtime reports its commands only from a running session (Claude Code). The
/// coordinator asks once, when a connection has no list yet; after that the adapter's
/// `commands.changed` events keep the list. Never issues inference.
public protocol CommandListing: Sendable {
  func readCommands() async throws -> [RuntimeCommand]
}

/// Adapters whose runtime offers an official browser sign-in the app can start.
public protocol LoginCapable: Sendable {
  func startLogin() async throws -> LoginStart
}
