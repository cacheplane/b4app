/// Keeps one reader of an event stream waiting; the events stay where they are. One per `observe`, whose loop
/// waits here before it applies an event, while a repair's snapshot is out (`repairAfterGap`).
@MainActor final class EventHold {
  /// A stream that says nothing and ends with the hold. Reading it ends with the reading task too, so no
  /// continuation is kept by hand.
  private var held: (ending: AsyncStream<Void>, end: AsyncStream<Void>.Continuation)?

  var isHeld: Bool { held != nil }

  /// Does nothing when already held.
  func hold() {
    guard held == nil else { return }
    let (ending, end) = AsyncStream.makeStream(of: Void.self)
    held = (ending, end)
  }

  /// Does nothing when not held.
  func release() {
    held?.end.finish()
    held = nil
  }

  /// Returns when nothing is held, or when the waiting task is cancelled. For one reader at a time, whose
  /// cancelled wait is its last: it ends the stream that a later wait would read.
  func wait() async {
    while let held, !Task.isCancelled {
      for await _ in held.ending {}
    }
  }
}
