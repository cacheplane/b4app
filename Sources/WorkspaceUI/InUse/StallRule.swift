import Foundation

/// How long the main thread went from waking to waiting again, from what its run loop says of itself.
///
/// Only waiting ends a span. The loop's exit does not, since AppKit leaves the loop to take a key or a
/// click and waits only afterwards. A nested loop (a menu, a drag, a sheet) waits too, and that ends the
/// span as the outer loop's wait does. One that runs in a mode that is not common is not heard, so all of
/// it is one span: wall time without CPU time.
///
/// A span is not a frame rate. It knows nothing of the render server or the GPU, which can be late while
/// the main thread waits. Wall time well over the CPU time says the thread was blocked or not scheduled.
nonisolated struct StallRule {
  nonisolated enum Activity { case woke, waiting }

  /// The two clocks, each since any fixed start.
  nonisolated struct Reading {
    var wall: Duration
    var cpu: Duration
  }

  nonisolated struct Span: Equatable, Sendable {
    var wall: Duration
    var cpu: Duration
  }

  /// Where the span under way began, nil while the loop waits or was not seen to wake.
  private var woke: Reading?

  /// The span that ends here, if one does.
  mutating func note(_ activity: Activity, at reading: Reading) -> Span? {
    switch activity {
    case .woke:
      // A loop that woke and left without waiting has not ended its span.
      if woke == nil { woke = reading }
      return nil
    case .waiting:
      guard let start = woke else { return nil }
      woke = nil
      return Span(wall: reading.wall - start.wall, cpu: reading.cpu - start.cpu)
    }
  }

  /// The span under way does not count.
  mutating func drop() { woke = nil }
}
