import B4Adapter
import Foundation
import Synchronization
import WorkspaceProtocol
import WorkspaceStorage

/// One passive stream for the currently running segment. Its completion cannot
/// be lost when the wakeup queue coalesces a burst of updates.
private final class RunReader: Sendable {
  let id: UUID
  private final class Completion: Sendable {
    let result = Mutex<Result<Void, any Error>?>(nil)
  }
  private let state = Completion()
  private let task: Task<Void, Never>

  init(id: UUID, peer: any ProtocolRunTransport, wake: @escaping @Sendable () -> Void) {
    self.id = id
    let state = self.state
    task = Task {
      do {
        try await peer.followRun(id, changed: wake)
        state.result.withLock { $0 = .success(()) }
      } catch {
        state.result.withLock { $0 = .failure(error) }
      }
      if !Task.isCancelled { wake() }
    }
  }
  var completion: Result<Void, any Error>? { state.result.withLock { $0 } }
  deinit { task.cancel() }
}

extension SessionService {
  /// A Run stream ends at a pause or settlement. Only the authorized Thread image
  /// can move the cursor, expose a prompt or select a continuation to follow.
  func observeRuns(
    _ owner: ProtocolConversation, runs: any ProtocolRunTransport,
    initial: RecoveryResult, observer: UUID, reconnects: inout Int, reconcileInitial: Bool
  ) async throws {
    let state = initial.thread.projection.precondition
    let key = Data(state.owner.threadId.utf8)
    let wake: @Sendable () -> Void = { owner.runChanges.continuation.yield(()) }
    // No Run exists to subscribe to while idle. Detect another client's start or
    // permission answer even in the absence of a local submission.
    let clock = Task {
      while !Task.isCancelled {
        try await Task.sleep(for: .seconds(30))
        wake()
      }
    }
    defer { clock.cancel() }
    var image = initial
    var checkReceipts = reconcileInitial
    var reader: RunReader?
    var changes = owner.runChanges.stream.makeAsyncIterator()
    while !Task.isCancelled {
      guard !closing, protocolObservers[key] == observer, let recovery = image.recovery,
        image.thread.replay.generation == initial.thread.replay.generation
      else { throw Self.recoveryRefusal }
      let active = recovery.turn?.state == .running ? recovery.run?.runID.rawValue : nil
      if reader?.id != active {
        reader = active.map { RunReader(id: $0, peer: runs, wake: wake) }
      } else if let completion = reader?.completion {
        try completion.get()
        // A clean end with a still-running snapshot also needs a bounded resync.
        throw AgentProtocolTransportError.unavailable(code: nil)
      }
      owner.update(image)
      if checkReceipts && recovery.run?.phase == .settled {
        try? await reconcileProtocolReceipts(image, via: owner)
      }
      checkReceipts = true
      repeat {
        guard await changes.next() != nil else { return }
        // The answering path refreshes the complete pause and wakes us on exit.
      } while protocolAnswersInFlight.contains(key)
      if case .failure(let error) = reader?.completion { throw error }
      try Task.checkCancellation()
      let prior = owner.image ?? image
      image = try await recoverProtocolImage(
        connectionId: state.owner.connectionId, threadId: state.owner.threadId,
        coverage: state.coverage, via: owner.link, minimum: prior.thread.replay.through,
        expected: prior.thread.projection.precondition, observer: observer, quietImage: prior)
      if image.thread.replay.through > prior.thread.replay.through { reconnects = 0 }
    }
  }
}
