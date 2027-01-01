import Foundation
import Synchronization
import WorkspaceProtocol
import WorkspaceStorage

/// A viewer's place in the event stream: where it stood, and everything published after that.
public struct EventSubscription: Sendable {
  /// The last event published before `events` began.
  public let sequence: Int
  /// Begins at `sequence + 1`.
  public let events: AsyncStream<EventEnvelope>
}

/// In-memory event stream with a new epoch per coordinator start and a bounded replay buffer.
public actor EventLog {
  public let epoch: String
  public private(set) var sequence = 0
  private let published = Mutex(0)
  /// Where the stream is, without waiting for the actor, whose `publish` can wait for the hub's pull.
  public nonisolated var position: EventPosition {
    EventPosition(epoch: epoch, sequence: published.withLock { $0 })
  }
  private let bufferSize: Int
  private var buffer: [EventEnvelope] = []
  private var subscribers: [UUID: AsyncStream<EventEnvelope>.Continuation] = [:]

  public init(epoch: String = UUID().uuidString.lowercased(), bufferSize: Int = 1_000) {
    self.epoch = epoch
    self.bufferSize = bufferSize
  }

  @discardableResult
  public func publish(_ event: AdapterEvent) -> EventEnvelope {
    sequence += 1
    published.withLock { $0 = sequence }
    let envelope = EventEnvelope(epoch: epoch, sequence: sequence, event: event)
    buffer.append(envelope)
    if buffer.count > bufferSize { buffer.removeFirst(buffer.count - bufferSize) }
    for continuation in subscribers.values { continuation.yield(envelope) }
    return envelope
  }

  /// Only the committed, public thread view crosses the viewer boundary.
  func publishProtocolProjection(
    database: WorkspaceDatabase, state: ProtocolProjectionPrecondition,
    admission: ProtocolProjectionAdmission
  ) throws {
    try database.withVisibleProtocolProjection(state, admission: admission) { thread in
      let event = try AdapterEvent.threadUpdated(thread)
      try admission.requireAccount()
      publish(event)
    }
  }

  /// The sequence and the stream are read in one actor turn, so no event falls between them. This
  /// must never suspend.
  public func subscribe() -> EventSubscription {
    let id = UUID()
    let events = AsyncStream<EventEnvelope> { continuation in
      subscribers[id] = continuation
      continuation.onTermination = { _ in Task { await self.unsubscribe(id) } }
    }
    return EventSubscription(sequence: sequence, events: events)
  }

  private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

  /// Events after `afterSequence` in `epoch`, or nil when a fresh snapshot is required.
  public func replay(epoch requested: String, afterSequence: Int) -> [EventEnvelope]? {
    guard requested == epoch, afterSequence <= sequence else { return nil }
    let oldest = buffer.first?.sequence ?? (sequence + 1)
    if afterSequence + 1 < oldest, afterSequence < sequence { return nil }
    return buffer.filter { $0.sequence > afterSequence }
  }

  public func finish() {
    for continuation in subscribers.values { continuation.finish() }
    subscribers = [:]
  }
}
