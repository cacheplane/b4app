import Foundation

// Where the time of a thread's opening goes (`OpenRecord`): `WorkspaceModel` says when each stage is
// reached. Only a press starts an open, never a refresh of the open thread, which `loadDetail` also is.

extension InUseRecorder {
  /// Which open a stage belongs to. One that has ended, or that is nil, does nothing.
  struct OpenMark: Equatable {
    fileprivate let number: Int
  }

  /// An open as it stands, with no outcome while it runs.
  struct RunningOpen {
    fileprivate let mark: OpenMark
    fileprivate let threadId: String
    fileprivate let pressed: Duration
    /// How often the main loop has waited since the detail was published.
    fileprivate var waits = 0
    fileprivate(set) var record: OpenRecord
  }

  var isOpening: Bool { runningOpen != nil }

  /// One open runs at a time: a press ends the one before it.
  func openPressed(threadId: String) -> OpenMark {
    endOpen(.superseded)
    opensPressed += 1
    let mark = OpenMark(number: opensPressed)
    runningOpen = RunningOpen(
      mark: mark, threadId: threadId, pressed: elapsed(),
      record: OpenRecord(first: !threadsShown.contains(threadId), interrupted: !isSeen))
    return mark
  }

  func openReached(_ stage: OpenRecord.Stage, _ mark: OpenMark?) {
    guard var running = runningOpen, running.mark == mark else { return }
    running.record.reach(stage, at: sincePress(of: running))
    runningOpen = running
  }

  /// The thread's detail is on the model. What is left is to draw it.
  func openPublished(_ mark: OpenMark?, items: Int, prepared: Bool) {
    guard let running = runningOpen, running.mark == mark else { return }
    threadsShown.insert(running.threadId)
    runningOpen?.record.size = SizeBand.of(items)
    runningOpen?.record.prepared = prepared
    openReached(.published, mark)
  }

  /// The open returned. One that published ends when it settles, so only one that never did ends here.
  func openLeft(_ mark: OpenMark, superseded: Bool) {
    guard let running = runningOpen, running.mark == mark, running.record.published == nil else { return }
    endOpen(superseded ? .superseded : .failed)
  }

  /// The main loop is about to wait. True asks for one more turn of it: the first wait after the detail
  /// was published ends the turn that published, and the second says that what it led to is drawn.
  func loopWaited() -> Bool {
    guard var running = runningOpen, running.record.published != nil else { return false }
    running.waits += 1
    guard running.waits > 1 else {
      runningOpen = running
      return true
    }
    openReached(.settled, running.mark)
    endOpen(.settled)
    return false
  }

  /// What runs now has lost time that was no wait of the owner's, or may never end.
  func interrupt() {
    runningOpen?.record.interrupted = true
  }

  private func endOpen(_ outcome: OpenRecord.Outcome) {
    guard var record = runningOpen?.record else { return }
    runningOpen = nil
    record.outcome = outcome
    gather { $0.opens.append(record) }
  }

  private func sincePress(of running: RunningOpen) -> Int {
    Self.microseconds(elapsed() - running.pressed)
  }

  static func microseconds(_ duration: Duration) -> Int {
    let parts = duration.components
    return Int(parts.seconds) * 1_000_000 + Int(parts.attoseconds / 1_000_000_000_000)
  }
}

nonisolated extension OpenRecord {
  fileprivate mutating func reach(_ stage: Stage, at time: Int) {
    switch stage {
    case .draftSaved: draftSaved = time
    case .read: read = time
    case .draftRead: draftRead = time
    case .published: published = time
    case .settled: settled = time
    }
  }
}
