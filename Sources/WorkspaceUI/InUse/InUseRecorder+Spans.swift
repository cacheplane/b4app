import Foundation
import WorkspaceProtocol

// Where the time of a thread's opening goes (`OpenRecord`) and of a sent message's turn (`TurnRecord`):
// `WorkspaceModel` says when each stage is reached. Only a press starts an open, never a refresh of the
// open thread, which `loadDetail` also is.

// MARK: - Opens

extension InUseRecorder {
  /// Which open a stage belongs to. One that has ended, or that is nil, does nothing.
  struct OpenMark: Equatable {
    fileprivate let number: Int
  }

  /// An open as it stands, with no outcome while it runs.
  struct RunningOpen {
    fileprivate let mark: OpenMark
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
      mark: mark, pressed: elapsed(),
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
  public func interrupt() {
    runningOpen?.record.interrupted = true
    interruptTurns()
  }

  private func endOpen(_ outcome: OpenRecord.Outcome) {
    guard var record = runningOpen?.record else { return }
    runningOpen = nil
    record.outcome = outcome
    gather { $0.opens.append(record) }
    remember(SlowMoment.Entry(kind: .open, before: 0, open: record))
  }

  private func sincePress(of running: RunningOpen) -> Int {
    Self.microseconds(elapsed() - running.pressed)
  }

  nonisolated static func microseconds(_ duration: Duration) -> Int {
    let parts = duration.components
    return Int(parts.seconds) * 1_000_000 + Int(parts.attoseconds / 1_000_000_000_000)
  }
}

// MARK: - Turns

extension InUseRecorder {
  /// A turn whose end never comes does not stay for ever: past this many the oldest is dropped, unsaved.
  static let maximumRunningTurns = 20

  /// A sent message and its turn as they stand, with no outcome while it runs.
  struct RunningTurn {
    /// The send's own id. The thread's and the turn's are keys too; none is stored.
    fileprivate let key: String
    fileprivate let threadId: String
    fileprivate let pressed: Duration
    /// Nil until the send is accepted.
    fileprivate var turnId: String?
    /// The ends its thread's turns had while the send waited to be accepted, by turn id: a quick runtime
    /// can end the turn before the send is answered.
    fileprivate var ends: [String: TurnEnd] = [:]
    /// The pieces of a reply its thread had since the press, on screen or not.
    fileprivate var deltas = 0
    fileprivate(set) var record: TurnRecord
  }

  fileprivate struct TurnEnd {
    var outcome: TurnRecord.Outcome
    /// Since the press.
    var at: Int
  }

  /// A message was sent under `key`. A retry of it is no press: the time is the owner's wait.
  func sendPressed(_ key: String, threadId: String, kind: ConnectionKind?) {
    var record = TurnRecord(kind: kind.map { TurnRecord.Kind($0) } ?? .unknown, interrupted: !isSeen)
    // B4's text comes by reading the thread again, so no delta will say how it came.
    if record.kind == .b4 || record.kind == .agentProtocol { record.text = .reread }
    runningTurns.append(
      RunningTurn(key: key, threadId: threadId, pressed: elapsed(), record: record))
    runningTurns.removeFirst(max(0, runningTurns.count - Self.maximumRunningTurns))
  }

  /// The send's turn is known. Only the first call for a send counts.
  func sendAccepted(_ key: String, turnId: String, joined: Bool) {
    guard let index = runningTurns.firstIndex(where: { $0.key == key }), runningTurns[index].turnId == nil
    else { return }
    var turn = runningTurns[index]
    turn.turnId = turnId
    turn.record.accepted = Self.microseconds(elapsed() - turn.pressed)
    turn.record.joined = joined
    if let end = turn.ends[turnId] {
      runningTurns.remove(at: index)
      save(turn.record, endedBy: end)
    } else {
      turn.ends = [:]
      runningTurns[index] = turn
    }
  }

  /// No turn was made, so the record goes.
  func sendRefused(_ key: String) {
    runningTurns.removeAll { $0.key == key }
  }

  /// The thread was deleted, or with none the account left: no end of its turns will be heard.
  func turnsForgotten(of threadId: String? = nil) {
    runningTurns.removeAll { threadId == nil || $0.threadId == threadId }
    if let threadId { threadsShown.remove(threadId) } else { threadsShown = [] }
  }

  /// A piece of a reply of the open thread, before it is shown, and after `turnEventHeard` had its event.
  func deltaHeard(threadId: String, paced: Bool) {
    changeTurns(of: threadId) { turn, now in
      turn.record.text = .delta
      turn.record.lastDelta = now
      // The first that is heard here is no first when others came before the thread was on screen.
      if turn.record.firstDelta == nil, turn.deltas <= 1 {
        turn.record.firstDelta = now
        turn.record.paced = paced
      }
    }
  }

  /// More of a reply of this thread is on screen.
  func textShown(threadId: String?) {
    guard let threadId else { return }
    changeTurns(of: threadId) { turn, now in
      if turn.record.firstDelta != nil, turn.record.firstShown == nil { turn.record.firstShown = now }
    }
  }

  /// Notes the first event of the runtime's own, and a turn's end.
  func turnEventHeard(_ event: AdapterEvent) {
    guard !runningTurns.isEmpty, let threadId = event.threadId else { return }
    switch event.kind {
    case .messageStarted, .messageDelta, .messageCompleted, .toolStarted, .toolCompleted,
      .runtimeRequestOpened:
      // The owner's own message comes back as an event too.
      let role = event.payload["displayItem"]?["role"]?.stringValue
      guard role != DisplayItemRole.user.rawValue else { return }
      // What `deltaHeard` is called for, when the thread is open.
      let isText =
        event.kind == .messageDelta && event.nativeIds["itemId"] != nil
        && event.payload["delta"]?.stringValue?.isEmpty == false
      changeTurns(of: threadId) { turn, now in
        if turn.record.firstEvent == nil { turn.record.firstEvent = now }
        if isText { turn.deltas += 1 }
      }
    case .turnFinished:
      guard let turnId = event.turnId else { return }
      let outcome = event.payload["turn"]?["outcome"]?.stringValue.flatMap(TurnOutcome.init(rawValue:))
      endTurns(of: threadId, turnId: turnId, as: outcome.map { TurnRecord.Outcome($0) } ?? .unknown)
    default: break
    }
  }

  /// The running turns' ends may never come, or come late.
  func interruptTurns() {
    for index in runningTurns.indices { runningTurns[index].record.interrupted = true }
  }

  /// Every running record of the thread: a send that joined shares its turn with the one that made it.
  /// `change` is given the time since that record's press.
  private func changeTurns(of threadId: String, _ change: (inout RunningTurn, Int) -> Void) {
    guard !runningTurns.isEmpty else { return }
    let now = elapsed()
    for index in runningTurns.indices where runningTurns[index].threadId == threadId {
      let sincePress = Self.microseconds(now - runningTurns[index].pressed)
      change(&runningTurns[index], sincePress)
    }
  }

  private func endTurns(of threadId: String, turnId: String, as outcome: TurnRecord.Outcome) {
    let now = elapsed()
    var running: [RunningTurn] = []
    for var turn in runningTurns {
      if turn.threadId == threadId {
        let end = TurnEnd(outcome: outcome, at: Self.microseconds(now - turn.pressed))
        if turn.turnId == turnId {
          save(turn.record, endedBy: end)
          continue
        }
        if turn.turnId == nil, turn.ends[turnId] == nil { turn.ends[turnId] = end }
      }
      running.append(turn)
    }
    runningTurns = running
  }

  private func save(_ record: TurnRecord, endedBy end: TurnEnd) {
    var record = record
    record.outcome = end.outcome
    record.ended = end.at
    gather { $0.turns.append(record) }
    remember(SlowMoment.Entry(kind: .turn, before: 0, turn: record))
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
