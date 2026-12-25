import Foundation
import NIOCore
import NIOExtras
import NIOPosix
import WorkspaceClient
import WorkspaceProtocol

/// Unix-domain socket transport using SwiftNIO with newline framing. Used by the macOS app and the CLI.
public final class UnixSocketTransport: WorkspaceTransport, Sendable {
  public let incoming: AsyncStream<Data>
  private let channel: NIOAsyncChannel<ByteBuffer, ByteBuffer>
  private let outbound: NIOAsyncChannelOutboundWriter<ByteBuffer>
  private let group: EventLoopGroup
  private let shutdownCallbackQueue: DispatchQueue?
  private let readerTask: Task<Void, Never>
  private let lifecycle = TransportLifecycle()
  private let lifecycleObserver: TransportLifecycleObserver?
  private let sendSettlementObserver: TransportSynchronousObserver?

  private init(
    channel: NIOAsyncChannel<ByteBuffer, ByteBuffer>, group: EventLoopGroup,
    lifecycleObserver: TransportLifecycleObserver?, sendSettlementObserver: TransportSynchronousObserver?,
    shutdownCallbackQueue: DispatchQueue?
  ) async throws {
    self.channel = channel
    self.group = group
    self.shutdownCallbackQueue = shutdownCallbackQueue
    self.lifecycleObserver = lifecycleObserver
    self.sendSettlementObserver = sendSettlementObserver
    let (stream, continuation) = AsyncStream<Data>.makeStream()
    self.incoming = stream
    // executeThenClose must own the channel's lifetime; the outbound writer is handed out through a box.
    let box = WriterBox()
    let task = Task {
      do {
        try await channel.executeThenClose { inbound, outbound in
          await box.set(outbound)
          for try await buffer in inbound {
            continuation.yield(Data(buffer.readableBytesView))
          }
        }
      } catch {
        // Connection errors end the stream; the client reports endpoint_unavailable.
      }
      continuation.finish()
      await box.finish()
      await lifecycleObserver?(.readerFinished)
    }
    self.readerTask = task
    guard let writer = await box.waitForWriter() else {
      throw WorkspaceError(.endpointUnavailable, "Socket closed before it became writable.")
    }
    self.outbound = writer
  }

  /// Connect to the coordinator socket. Fails fast with `endpoint_unavailable` when nothing listens.
  public static func connect(
    path: String, timeout: Duration = .seconds(3)
  ) async throws -> UnixSocketTransport {
    try await connect(
      path: path, timeout: timeout, lifecycleObserver: nil, sendSettlementObserver: nil,
      shutdownCallbackQueue: nil)
  }

  static func connect(
    path: String, timeout: Duration, lifecycleObserver: TransportLifecycleObserver?,
    sendSettlementObserver: TransportSynchronousObserver?, shutdownCallbackQueue: DispatchQueue? = nil
  ) async throws -> UnixSocketTransport {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    do {
      let channel: NIOAsyncChannel<ByteBuffer, ByteBuffer> = try await ClientBootstrap(group: group)
        .connectTimeout(
          TimeAmount.nanoseconds(
            Int64(timeout.components.seconds) * 1_000_000_000
              + Int64(timeout.components.attoseconds / 1_000_000_000))
        )
        .connect(unixDomainSocketPath: path) { channel in
          channel.eventLoop.makeCompletedFuture {
            try channel.pipeline.syncOperations.addHandler(ByteToMessageHandler(LineBasedFrameDecoder()))
            return try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
          }
        }
      return try await UnixSocketTransport(
        channel: channel, group: group, lifecycleObserver: lifecycleObserver,
        sendSettlementObserver: sendSettlementObserver, shutdownCallbackQueue: shutdownCallbackQueue)
    } catch let error as WorkspaceError {
      await shutdownGroup(group, callbackQueue: shutdownCallbackQueue)
      throw error
    } catch {
      await shutdownGroup(group, callbackQueue: shutdownCallbackQueue)
      throw WorkspaceError(.endpointUnavailable, "Could not connect to \(path): \(error)")
    }
  }

  public func send(_ line: Data) async throws {
    guard let activeSends = await lifecycle.admitSend() else {
      await lifecycleObserver?(.sendRejected)
      throw WorkspaceError(.endpointUnavailable, "Coordinator connection closed.")
    }
    await lifecycleObserver?(.sendAdmitted(activeSends: activeSends))
    var bytes = line
    if bytes.last != 0x0A { bytes.append(0x0A) }
    do {
      await lifecycleObserver?(.writeStarted)
      try await outbound.write(ByteBuffer(bytes: bytes))
      await lifecycle.finishSend(observer: sendSettlementObserver)
    } catch {
      await lifecycle.finishSend(observer: sendSettlementObserver)
      throw WorkspaceError(.endpointUnavailable, "Socket write failed: \(error)")
    }
  }

  public func close() async {
    await lifecycle.close(observer: lifecycleObserver) {
      [
        outbound, readerTask, channel, group, lifecycle, lifecycleObserver, sendSettlementObserver,
        shutdownCallbackQueue
      ] in
      await lifecycleObserver?(.cleanupStarted)
      // Interrupt IO before draining writes: a backpressured writer needs the live loop to wake.
      outbound.finish()
      readerTask.cancel()
      try? await channel.channel.close()
      await lifecycleObserver?(.ioInterrupted)
      await lifecycle.drainSends()
      await readerTask.value
      await lifecycleObserver?(.groupShutdownStarted)
      if let shutdownCallbackQueue {
        await Self.shutdownGroup(
          group, callbackQueue: shutdownCallbackQueue, observer: sendSettlementObserver)
      } else if let sendSettlementObserver {
        // Same pinned NIO bridge and default global callback queue; no new shutdown authority.
        try? await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
          sendSettlementObserver(.groupShutdownInvoked)
          group.shutdownGracefully { error in
            sendSettlementObserver(.groupShutdownCallbackEntered)
            if let error = error {
              cont.resume(throwing: error)
            } else {
              cont.resume()
            }
          }
        }
        sendSettlementObserver(.groupShutdownAwaitReturned)
      } else {
        try? await group.shutdownGracefully()
      }
      await lifecycleObserver?(.cleanupFinished)
    }
  }

  // Only internal fixtures select a callback queue; nil keeps NIO's original async bridge.
  private static func shutdownGroup(
    _ group: EventLoopGroup, callbackQueue: DispatchQueue?,
    observer: TransportSynchronousObserver? = nil
  ) async {
    guard let callbackQueue else {
      try? await group.shutdownGracefully()
      return
    }
    try? await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
      observer?(.groupShutdownInvoked)
      group.shutdownGracefully(queue: callbackQueue) { error in
        observer?(.groupShutdownCallbackEntered)
        if let error = error {
          cont.resume(throwing: error)
        } else {
          cont.resume()
        }
      }
    }
    observer?(.groupShutdownAwaitReturned)
  }

}

/// Admission and retained cleanup completion are separate from peer EOF.
private actor TransportLifecycle {
  private var closing: Task<Void, Never>?
  private var activeSends = 0
  private var drained: [CheckedContinuation<Void, Never>] = []

  func admitSend() -> Int? {
    guard closing == nil else { return nil }
    activeSends += 1
    return activeSends
  }

  func finishSend(observer: TransportSynchronousObserver?) {
    activeSends -= 1
    // Publish the counter, report synchronously, then wake drainers: no observer Task/reentrancy gap.
    observer?(.sendSettled(activeSends: activeSends))
    if activeSends == 0 {
      let waiting = drained
      drained = []
      for waiter in waiting { waiter.resume() }
    }
  }

  func drainSends() async {
    guard activeSends != 0 else { return }
    await withCheckedContinuation { drained.append($0) }
  }

  func close(
    observer: TransportLifecycleObserver?, _ cleanup: @escaping @Sendable () async -> Void
  ) async {
    if let closing {
      await observer?(.existingCompletion)
      await closing.value
      return
    }
    let task = Task { await cleanup() }
    closing = task
    await task.value
  }
}

/// Hands the outbound writer from inside `executeThenClose` to the transport.
actor WriterBox {
  private var writer: NIOAsyncChannelOutboundWriter<ByteBuffer>?
  private var waiters: [CheckedContinuation<NIOAsyncChannelOutboundWriter<ByteBuffer>?, Never>] = []
  private var finished = false
  var hasPendingWaiter: Bool { !waiters.isEmpty }

  func set(_ writer: NIOAsyncChannelOutboundWriter<ByteBuffer>) {
    self.writer = writer
    let waiting = waiters
    waiters = []
    for waiter in waiting { waiter.resume(returning: writer) }
  }

  func waitForWriter() async -> NIOAsyncChannelOutboundWriter<ByteBuffer>? {
    if let writer { return writer }
    if finished { return nil }
    return await withCheckedContinuation { waiters.append($0) }
  }

  func finish() {
    finished = true
    let waiting = waiters
    waiters = []
    for waiter in waiting { waiter.resume(returning: writer) }
  }
}

extension UnixSocketTransport {
  /// Convenience: connect and wrap in a client, waiting for the hello.
  public static func client(path: String, timeout: Duration = .seconds(3)) async throws -> WorkspaceClient {
    let transport = try await connect(path: path, timeout: timeout)
    let client = WorkspaceClient(transport: transport)
    let helloTask = Task { try await client.ready() }
    let timer = Task {
      try await Task.sleep(for: timeout)
      helloTask.cancel()
    }
    do {
      _ = try await helloTask.value
      timer.cancel()
      return client
    } catch {
      timer.cancel()
      await client.close()
      throw WorkspaceError(.endpointUnavailable, "No hello from coordinator at \(path).")
    }
  }
}

enum TransportLifecycleEvent: Sendable, Equatable {
  case sendAdmitted(activeSends: Int)
  case sendSettled(activeSends: Int)
  case sendRejected, writeStarted, ioInterrupted, readerFinished, groupShutdownStarted
  case existingCompletion, cleanupStarted, cleanupFinished
  case groupShutdownInvoked, groupShutdownCallbackEntered, groupShutdownAwaitReturned
}
typealias TransportLifecycleObserver = @Sendable (TransportLifecycleEvent) async -> Void
typealias TransportSynchronousObserver = @Sendable (TransportLifecycleEvent) -> Void
