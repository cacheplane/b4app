import Foundation
import WorkspaceProtocol

/// A bidirectional line-oriented channel to the coordinator. Implementations live outside this
/// module (NIO on macOS, a relay on iOS later) so this module stays Foundation-only.
public protocol WorkspaceTransport: Sendable {
  /// Complete inbound lines (one JSON document each), ending when the connection closes.
  var incoming: AsyncStream<Data> { get }
  /// Why this transport cannot deliver, when known up front (nil for live connections).
  var unavailableReason: String? { get }
  /// Write one line (the trailing newline is added by the transport if missing).
  func send(_ line: Data) async throws
  func close() async
}

/// A local transport can read ahead without moving its live subscription.
public protocol LocalThreadTransport: WorkspaceTransport {
  func prepareThread(id: String) async throws -> PreparedThread?
  func peekThread(id: String, scope: ThreadPeek) async throws -> ThreadRead.Result
}

/// A peek can supply a list row and request targets, or a short read-only
/// preview. Neither result is suitable for installing as the live detail.
public struct ThreadPeek: Sendable {
  public let itemLimit: Int
  public let pendingOperationId: String?

  public init(itemLimit: Int = 0, pendingOperationId: String? = nil) {
    self.itemLimit = max(0, itemLimit)
    self.pendingOperationId = pendingOperationId
  }
}

/// A speculative read. The transport must revalidate and move the watch together,
/// without waiting for I/O. A miss uses the ordinary thread and draft requests.
public struct PreparedThread: Sendable {
  public typealias Contents = (read: ThreadRead.Result, draft: Draft?)
  private let threadId: String
  private let activate: @Sendable () -> Contents?

  public init(threadId: String, activate: @escaping @Sendable () -> Contents?) {
    self.threadId = threadId
    self.activate = activate
  }

  public func activate(id: String) -> Contents? {
    guard id == threadId else { return nil }
    return activate()
  }
}

/// A transport that cannot connect, used where no coordinator is reachable (for example iOS until a
/// relay exists). Every send fails with `endpoint_unavailable` and the inbound stream is already finished.
extension WorkspaceTransport {
  public var unavailableReason: String? { nil }
}

public struct UnavailableTransport: WorkspaceTransport {
  public let reason: String
  public let incoming: AsyncStream<Data>
  public var unavailableReason: String? { reason }

  public init(reason: String) {
    self.reason = reason
    self.incoming = AsyncStream { continuation in continuation.finish() }
  }

  public func send(_ line: Data) async throws {
    throw WorkspaceErrorBox.unavailable(reason)
  }

  public func close() async {}
}

/// Keeps this module free of a dependency cycle while surfacing protocol errors.
enum WorkspaceErrorBox {
  static func unavailable(_ reason: String) -> any Error {
    WorkspaceProtocol.WorkspaceError(.endpointUnavailable, reason)
  }
}
