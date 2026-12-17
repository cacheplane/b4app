/// Metadata from one explicit local scan. Only the coordinator attaches ownership.
public struct SessionCandidate: Codable, Sendable, Equatable {
  public enum State: String, Codable, Sendable, CaseIterable {
    case candidate, busy, ambiguous, missingFolder, owned, archivedOwner, deletedOwner
  }

  public let nativeSessionId: String
  public let workingDirectory: String?
  public let name: String?
  public let updatedAt: String?
  public let state: State
  public let ownerThreadId: String?

  public init(
    nativeSessionId: String, workingDirectory: String?, name: String?, updatedAt: String?,
    state: State, ownerThreadId: String?
  ) {
    self.nativeSessionId = nativeSessionId
    self.workingDirectory = workingDirectory
    self.name = name
    self.updatedAt = updatedAt
    self.state = state
    self.ownerThreadId = ownerThreadId
  }
}

public enum ThreadDiscover: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let connectionId: String
    public init(connectionId: String) { self.connectionId = connectionId }
  }

  public struct Result: Codable, Sendable, Equatable {
    public let connectionId: String
    public let profileRevision: Int
    public let items: [SessionCandidate]
    public let limited: Bool
    public let skipped: Int
    public init(
      connectionId: String, profileRevision: Int, items: [SessionCandidate], limited: Bool, skipped: Int
    ) {
      self.connectionId = connectionId
      self.profileRevision = profileRevision
      self.items = items
      self.limited = limited
      self.skipped = skipped
    }
  }
  public static let method = Method.threadDiscover
}

// Adapter-only types. Neither raw provider records nor pagination cursors cross the socket.
public protocol SessionDiscovering: Sendable {
  func discoverSessions(expectedScope: String) async throws -> NativeSessionPage
}

public enum SessionDiscoveryBudget {
  public static let maxItems = 100
  public static let timeout: Duration = .seconds(10)
}

public struct NativeSessionPage: Sendable, Equatable {
  public var items: [NativeSessionSummary]
  public var limited: Bool
  public var skipped: Int

  public init(items: [NativeSessionSummary] = [], limited: Bool = false, skipped: Int = 0) {
    self.items = items
    self.limited = limited
    self.skipped = skipped
  }
}

public struct NativeSessionSummary: Sendable, Equatable {
  public var nativeSessionId: String
  public var workingDirectory: String?
  public var name: String?
  public var updatedAt: String?
  public var busy: Bool
  public var ambiguous: Bool

  public init(
    nativeSessionId: String, workingDirectory: String?, name: String? = nil, updatedAt: String? = nil,
    busy: Bool = false, ambiguous: Bool = false
  ) {
    self.nativeSessionId = nativeSessionId
    self.workingDirectory = workingDirectory
    self.name = name
    self.updatedAt = updatedAt
    self.busy = busy
    self.ambiguous = ambiguous
  }
}
