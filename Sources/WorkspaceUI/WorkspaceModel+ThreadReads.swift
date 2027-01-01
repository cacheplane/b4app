import WorkspaceProtocol

/// Reads of a thread that are out. An answer and the live events reach the model by separate tasks, and two
/// reads can be out at once, so an answer can land after something newer was shown. Each read therefore keeps
/// what is said of its thread's turns while it is out, and where that is newer than its answer it stands: a
/// turn that ended does not run again until the next read.
extension WorkspaceModel {
  struct ThreadReadOut {
    let threadId: String
    /// The newest word on each turn since the read was asked for, by the turn's id.
    var turns: [String: Turn] = [:]
  }

  /// A read of the thread is asked for. `endThreadRead` must follow, whatever becomes of it.
  func beginThreadRead(of threadId: String) -> Int {
    threadReadCount += 1
    threadReadsOut[threadReadCount] = ThreadReadOut(threadId: threadId)
    return threadReadCount
  }

  func endThreadRead(_ ticket: Int) { threadReadsOut[ticket] = nil }

  /// An event said this of the thread's turns, or the answer to the read `answering`, which says nothing to
  /// the reads asked for after it.
  func noteTurns(_ turns: [Turn], of threadId: String, answering: Int = .max) {
    for (ticket, out) in threadReadsOut where out.threadId == threadId && ticket < answering {
      for turn in turns where (out.turns[turn.id]?.updatedAt ?? "") <= turn.updatedAt {
        threadReadsOut[ticket]?.turns[turn.id] = turn
      }
    }
  }

  /// What an event says of a turn, or the turn as the open thread shows it where that is newer: on the phone
  /// the rows come by sync and the events by the relay, so an event can come after the row that overtook it.
  func newest(_ turn: Turn, of threadId: String) -> Turn {
    guard let detail, detail.thread.id == threadId,
      let shown = detail.turns.first(where: { $0.id == turn.id }), shown.updatedAt > turn.updatedAt
    else { return turn }
    return shown
  }

  /// The answer as it is to be shown: its turns, and what its row says of them, with what was said while it
  /// was out, unless the answer is newer. Called as the answer is shown, with no wait between, since an event
  /// could come in it.
  func upToDate(_ answer: ThreadRead.Result, asked ticket: Int) -> ThreadRead.Result {
    var read = answer
    for heard in (threadReadsOut[ticket]?.turns ?? [:]).values {
      let index = read.turns.firstIndex { $0.id == heard.id }
      if let index, read.turns[index].updatedAt > heard.updatedAt { continue }
      read.thread.activity?.openWork += heard.openWork - (index.map { read.turns[$0].openWork } ?? 0)
      if let index {
        read.turns[index] = heard
      } else {
        read.turns.append(heard)
        read.turns.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
      }
      // The row's latest turn by the row's own rule (`ThreadActivity`).
      let latest = read.turns.max { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
      guard latest?.id == heard.id, var activity = read.thread.activity else { continue }
      activity.latestTurnId = heard.id
      activity.latestTurnStatus = heard.status
      activity.latestTurnOutcome = heard.outcome
      activity.lastActivityAt = max(activity.lastActivityAt, heard.updatedAt)
      if heard.status == .terminal { activity.planProgress = nil }
      read.thread.activity = activity
    }
    endThreadRead(ticket)
    noteTurns(read.turns, of: read.thread.id, answering: ticket)
    return read
  }
}
