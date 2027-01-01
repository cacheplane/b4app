import Foundation
import NIOTransport
import Testing
import WorkspaceProtocol

@testable import Coordinator

/// What a viewer hears first over a real socket. The fault this guards against is a race, so a pass
/// alone proves little: `EventLog.subscribe()` is the guarantee, and this holds `serve` to using it.
@Suite(.serialized, .timeLimit(.minutes(2))) struct SocketServerHelloTests {
  @Test func theFirstEventFollowsTheHello() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let log = EventLog()
    let server = try await SocketServer.start(
      socketPath: root.appendingPathComponent("s").path, eventLog: log,
      plainDispatch: { _ in ResponseEnvelope.success("unexpected", result: .object([:])) },
      lifecycleObserver: nil)
    let event = AdapterEvent(kind: .sessionCreated, connectionId: "c", payload: ["nativeSessionId": "s"])
    let publishing = Task {
      while !Task.isCancelled {
        await log.publish(event)
        await Task.yield()
      }
    }
    defer { publishing.cancel() }  // also when a connect throws, or it would spin for the rest of the run
    var failure: (any Error)?
    do {
      for _ in 0..<50 {
        let peer = try await UnixSocketTransport.connect(path: server.socketPath)
        var lines = peer.incoming.makeAsyncIterator()
        let first = await lines.next().flatMap(ServerEnvelope.decode)
        let second = await lines.next().flatMap(ServerEnvelope.decode)
        if case .hello(let hello)? = first, case .event(let next)? = second {
          #expect(next.sequence == hello.sequence + 1)
        } else {
          Issue.record("expected a hello and then an event")
        }
        await peer.close()
      }
    } catch { failure = error }
    await server.close()
    if let failure { throw failure }
  }

  /// A short path, since a socket's is limited to 104 bytes.
  private func directory() throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
      .appendingPathComponent("ss-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return root
  }
}
