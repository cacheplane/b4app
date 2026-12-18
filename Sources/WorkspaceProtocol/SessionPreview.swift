import Foundation

/// This read is local and transient. A preview is never an import snapshot.
public enum ThreadPreview: WorkspaceCommand {
  public static let method = Method.threadPreview

  public struct Params: Codable, Sendable, Equatable, CustomStringConvertible {
    public let connectionId: String
    public let nativeSessionId: String
    public let workingDirectory: String
    public let expectedAccountId: String
    public let expectedProfileRevision: Int
    public let expectedNativeScope: String
    public var description: String { "Selected session" }

    public init(
      connectionId: String, nativeSessionId: String, workingDirectory: String, expectedAccountId: String,
      expectedProfileRevision: Int, expectedNativeScope: String
    ) {
      self.connectionId = connectionId
      self.nativeSessionId = nativeSessionId
      self.workingDirectory = workingDirectory
      self.expectedAccountId = expectedAccountId
      self.expectedProfileRevision = expectedProfileRevision
      self.expectedNativeScope = expectedNativeScope
    }
  }

  public struct Excerpt: Codable, Sendable, Equatable, CustomStringConvertible {
    public let text: String
    public let truncated: Bool
    public var description: String { "Local excerpt" }
    public init(text: String, truncated: Bool) { self.text = text; self.truncated = truncated }
  }

  public enum Result: Codable, Sendable, Equatable, CustomStringConvertible {
    case available(user: Excerpt, assistant: Excerpt?)
    case unavailable
    public var description: String { "Local session preview" }
    private enum Key: String, CodingKey { case status, user, assistant }
    public init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: Key.self)
      switch try c.decode(String.self, forKey: .status) {
      case "unavailable" where !c.contains(.user) && !c.contains(.assistant): self = .unavailable
      case "available":
        let user = try c.decode(Excerpt.self, forKey: .user)
        let reply = try c.decodeIfPresent(Excerpt.self, forKey: .assistant)
        for excerpt in [user, reply].compactMap({ $0 }) {
          guard PreviewText.excerpt(excerpt.text)?.text == excerpt.text else { throw PreviewText.invalid }
        }
        self = .available(user: user, assistant: reply)
      default: throw PreviewText.invalid
      }
    }
    public func encode(to encoder: any Encoder) throws {
      var c = encoder.container(keyedBy: Key.self)
      switch self {
      case .unavailable: try c.encode("unavailable", forKey: .status)
      case .available(let user, let reply):
        try c.encode("available", forKey: .status)
        try c.encode(user, forKey: .user)
        try c.encodeIfPresent(reply, forKey: .assistant)
      }
    }
  }
}

public protocol SessionPreviewing: Sendable {
  func previewSession(_ ref: NativeSessionRef) async throws -> ThreadPreview.Result
}

public enum SessionPreviewBudget {
  /// Claude verifies account scope twice around its file read, just as in discovery.
  public static func timeout(for kind: ConnectionKind) -> Duration {
    kind == .claude ? SessionDiscoveryBudget.timeout : .seconds(3)
  }

  /// Leave room for the local socket handshake and the final account check.
  public static func clientTimeout(for kind: ConnectionKind) -> Duration {
    timeout(for: kind) + .seconds(1)
  }

  public static let maximumBytes = 4096
  public static let busy = WorkspaceError(
    .protocolInvalid, "Close the original session first.", details: ["reason": "native_session_busy"])
  public static let changed = WorkspaceError(
    .identityChanged, "The original session changed. Refresh the list.")
  public static func validID(_ id: String) -> Bool {
    id.utf8.count <= 256 && id.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil
  }
}
