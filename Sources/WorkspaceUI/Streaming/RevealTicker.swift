import Foundation

/// The clock of a paced reveal: while started it calls `onTick` once per frame with the time since
/// the last call, or since the start. Injected so a test drives the reveal by hand.
@MainActor protocol RevealTicker: AnyObject {
  var onTick: (@MainActor (Duration) -> Void)? { get set }
  /// Idempotent.
  func start()
  /// Idempotent.
  func stop()
}

/// At most sixty ticks a second on the main actor while started. The loop holds the ticker weakly, so a
/// ticker nothing else holds ends its loop, and `stop()` ends it at once.
@MainActor final class DisplayTicker: RevealTicker {
  /// Waits one frame; throws when the loop's task is cancelled. Injected so a test releases frames
  /// by hand instead of waiting on the clock.
  typealias Frame = @Sendable () async throws -> Void
  /// Reads the clock. Injected so a test moves the time by hand.
  typealias Now = @MainActor () -> ContinuousClock.Instant

  var onTick: (@MainActor (Duration) -> Void)?
  /// The running loop; open to the module so a test can await its end.
  private(set) var task: Task<Void, Never>?
  /// Names the live loop: a loop that is not the current generation ends without ticking.
  private var generation = 0
  private let frame: Frame
  private let now: Now

  init(
    frame: @escaping Frame = { try await Task.sleep(for: .seconds(1.0 / 60.0)) },
    now: @escaping Now = { ContinuousClock.now }
  ) {
    self.frame = frame
    self.now = now
  }

  func start() {
    guard task == nil else { return }
    generation += 1
    let mine = generation
    let frame = frame
    let began = now()
    task = Task { [weak self] in
      // The loop's own, so a `start()` made inside `onTick` measures from its own reading.
      var last = began
      while !Task.isCancelled {
        do { try await frame() } catch { return }
        guard !Task.isCancelled, let self, self.generation == mine, self.task != nil else { return }
        // Read before the tick, so the time its work takes belongs to the next one.
        let time = self.now()
        let elapsed = last.duration(to: time)
        last = time
        self.onTick?(elapsed)
      }
    }
  }

  func stop() {
    task?.cancel()
    task = nil
  }
}

/// A ticker a test fires by hand.
@MainActor final class ManualTicker: RevealTicker {
  var onTick: (@MainActor (Duration) -> Void)?
  private(set) var running = false

  func start() { running = true }
  func stop() { running = false }

  /// Calls `onTick` `count` times, or until the ticker stops, each time `beats` beats after the last.
  func fire(_ count: Int = 1, beats: Int = 1) {
    for _ in 0..<count {
      guard running else { return }
      onTick?(RevealPace.beat * beats)
    }
  }
}
