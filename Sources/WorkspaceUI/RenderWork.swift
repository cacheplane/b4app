/// How much work drawing a thread took, for the tests that hold it: counts by thread id, so threads drawn
/// beside one another do not move each other's. They only grow: a test reads them before and after.
/// A Release build counts nothing.
enum RenderWork {
  enum Kind {
    /// Calls of `DenseTranscript.entries`.
    case projections
    /// Groups and turns without items that those calls went through.
    case turnsLaidOut
    /// Orders of a thread's items made (`ThreadOrder`).
    case orders
    /// Calls of `WorkCard.of`, those that make no card included.
    case cards
    /// Payloads read for what a step shows.
    case evidence
    /// Blocks of a reply drawn.
    case blockBodies
    /// Settled texts parsed.
    case parses
    /// Files whose change a request's card split into lines.
    case diffSplits
    /// Entries handed to the transcript's column.
    case rowsDrawn
  }

  #if DEBUG
    private static var byThread: [String: [Kind: Int]] = [:]

    static func counts(of thread: String) -> [Kind: Int] { byThread[thread] ?? [:] }
  #endif

  /// Work with no thread, or none of it, leaves no entry.
  static func note(_ kind: Kind, _ amount: Int = 1, in thread: String?) {
    #if DEBUG
      guard let thread, !thread.isEmpty, amount != 0 else { return }
      byThread[thread, default: [:]][kind, default: 0] += amount
    #endif
  }
}
