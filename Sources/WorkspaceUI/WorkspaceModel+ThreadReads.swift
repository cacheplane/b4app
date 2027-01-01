import WorkspaceProtocol

/// Reads of a thread that are out. An answer and the live events reach the model by separate tasks, and two
/// reads can be out at once, so an answer can land after something newer was shown. Each read therefore keeps
/// what is said of its thread while it is out, and where that is newer than its answer it stands: a turn that
/// ended does not run again, and a message that completed does not go, until the next read. A turn says itself
/// how new it is (`updatedAt`); a message does not, so the answer says where the event stream was when it was
/// taken (`ThreadRead.Result.position`), and what came after that is newer. A snapshot is held to the same.
extension WorkspaceModel {
  struct ThreadReadOut {
    let threadId: String
    /// The newest word on each turn since the read was asked for, by the turn's id.
    var turns: [String: Turn] = [:]
    /// The last word on each item since then, by the item's id, and where the event stream was at it.
    var items: [String: (item: DisplayItem, sequence: Int)] = [:]
    /// Of the answers of other reads shown since then, the one taken last.
    var shown: ThreadRead.Result?
  }

  /// What was said, while a snapshot was out, of a connection, or of a thread that need not be the open one.
  enum HeardWord {
    case turn(Turn, threadId: String)
    case row(ConversationThread)
    /// A `connection.changed` event about the connection itself.
    case connection(AdapterEvent)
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

  /// An event began, changed or completed an item of its thread, which need not be the open one yet.
  func noteItem(of event: AdapterEvent, at sequence: Int) {
    switch event.kind {
    case .messageStarted, .messageCompleted, .toolStarted, .toolCompleted: break
    default: return
    }
    let tickets = threadReadsOut.filter { $0.value.threadId == event.threadId }.keys
    guard !tickets.isEmpty, let item = try? event.payload["displayItem"]?.decode(DisplayItem.self) else {
      return
    }
    for ticket in tickets { threadReadsOut[ticket]?.items[item.id] = (item, sequence) }
  }

  /// What an event says of a turn, or the turn as the open thread shows it where that is newer: on the phone
  /// the rows come by sync and the events by the relay, so an event can come after the row that overtook it.
  func newest(_ turn: Turn, of threadId: String) -> Turn {
    guard let detail, detail.thread.id == threadId,
      let shown = detail.turns.first(where: { $0.id == turn.id }), shown.updatedAt > turn.updatedAt
    else { return turn }
    return shown
  }

  /// The answer as it is to be shown: its items and turns, and what its row says of them, with what was said
  /// while it was out, unless the answer is newer. An answer taken before one that was shown since gives way
  /// to that one. Called as the answer is shown, with no wait between, since an event
  /// could come in it.
  func upToDate(_ answer: ThreadRead.Result, asked ticket: Int) -> ThreadRead.Result {
    let out = threadReadsOut[ticket]
    var read = answer
    if let taken = answer.position?.sequence, let shown = out?.shown,
      let later = shown.position?.sequence, later > taken
    {
      read = shown
    }
    if let taken = read.position?.sequence {
      for heard in (out?.items ?? [:]).values where heard.sequence > taken {
        if let index = read.items.firstIndex(where: { $0.id == heard.item.id }) {
          read.items[index] = heard.item
        } else {
          read.items.append(heard.item)
        }
      }
      read.items.sort { $0.sequence < $1.sequence }
    }
    for heard in (out?.turns ?? [:]).values {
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
      if latest?.id == heard.id { read.thread.activity?.follow(latest: heard) }
    }
    endThreadRead(ticket)
    noteTurns(read.turns, of: read.thread.id, answering: ticket)
    if let taken = read.position?.sequence {
      for (other, out) in threadReadsOut
      where out.threadId == read.thread.id && (out.shown?.position?.sequence ?? -1) < taken {
        threadReadsOut[other]?.shown = read
      }
    }
    return read
  }

  // MARK: - Snapshots

  /// A snapshot is asked for. `endSnapshot` must follow, whatever becomes of it.
  func beginSnapshot() { snapshotsOut += 1 }

  func endSnapshot() {
    snapshotsOut -= 1
    if snapshotsOut == 0 { heardForSnapshots = [] }
  }

  /// Whether the shown snapshot already counts this event, so that its lists (the rows, the connections with
  /// their checks, the running turns) are at least as new as what the event says of them. Such an event can
  /// come after the snapshot: a repair held it, or the answer overtook it. It must not write over them, since
  /// the newer event that put them right may have been lost. Never on the phone, whose snapshot lists no
  /// running turn and holds nothing of what the relay brought.
  func isInSnapshot(_ envelope: EventEnvelope) -> Bool {
    guard !relaysThroughHub, let shown = snapshotPosition, shown.epoch == envelope.epoch else { return false }
    return envelope.sequence <= shown.sequence
  }

  /// An event said this, or a read taken at `sequence` (one that does not say where it was taken
  /// is no word).
  func note(_ word: HeardWord, at sequence: Int?) {
    guard snapshotsOut > 0, let sequence else { return }
    heardForSnapshots.append((word, sequence))
  }

  /// The snapshot as it is to be shown: its connections, turns and rows with what was said since it was taken,
  /// and without the threads deleted here. Like the reads', called as it is shown. `checks` starts afresh with
  /// it: one from before it may never see its closing event, and a check is only announced, never stored.
  func upToDate(_ answer: EventsSnapshot.Result) -> EventsSnapshot.Result {
    var snapshot = answer
    // What each row's `openWork` counts of its turns, as far as that is known.
    var counted = Dictionary(answer.activeTurns.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
    let since = heardForSnapshots.filter { $0.sequence > answer.sequence }
    checks = [:]
    for (word, _) in since.sorted(by: { $0.sequence < $1.sequence }) {
      switch word {
      case .row(let heard):
        if heard.activity != nil { counted = counted.filter { $0.value.threadId != heard.id } }
        if let index = snapshot.threads.firstIndex(where: { $0.id == heard.id }) {
          snapshot.threads[index] = heard.filled(from: snapshot.threads[index])
        } else {
          snapshot.threads.append(heard)
        }
      case .turn(let heard, let threadId):
        let known = counted[heard.id]
        if let known, known.updatedAt > heard.updatedAt { continue }
        counted[heard.id] = heard
        // A turn the row does not know as its latest is left to the read that its event asked for.
        if let index = snapshot.threads.firstIndex(where: { $0.id == threadId }),
          snapshot.threads[index].activity?.latestTurnId == heard.id
        {
          if let known { snapshot.threads[index].activity?.openWork += heard.openWork - known.openWork }
          snapshot.threads[index].activity?.follow(latest: heard)
        }
        snapshot.activeTurns.removeAll { $0.id == heard.id }
        if heard.status != .terminal { snapshot.activeTurns.append(heard) }
      case .connection(let event):
        noteCheck(event)
        if let heard = try? event.payload["connection"]?.decode(Connection.self) {
          if let index = snapshot.connections.firstIndex(where: { $0.id == heard.id }) {
            // The snapshot's row can be the newer one: it was read after the snapshot's position was. So it
            // is at the same `updatedAt` too, which a change of the row's environment does not move.
            if heard.updatedAt > snapshot.connections[index].updatedAt { snapshot.connections[index] = heard }
          } else {
            snapshot.connections.append(heard)
          }
        }
        // Without `updatedAt`, since a check's "connecting" is never stored: every change of a status is
        // announced, so the last one said is the one that stands.
        if let index = snapshot.connections.firstIndex(where: { $0.id == event.connectionId }) {
          snapshot.connections[index].follow(event)
        }
      }
    }
    snapshot.threads.removeAll { $0.userDeletedAt != nil || deletedThreadIds.contains($0.id) }
    snapshot.activeTurns.removeAll { deletedThreadIds.contains($0.threadId) }
    return snapshot
  }
}

extension Connection {
  /// The status and sign-in as a `connection.changed` event says them.
  mutating func follow(_ event: AdapterEvent) {
    if let said = event.payload["status"]?.stringValue.flatMap(ConnectionStatus.init(rawValue:)) {
      status = said
    }
    if let said = event.payload["authStatus"]?.stringValue.flatMap(AuthStatus.init(rawValue:)) {
      authStatus = said
    }
  }
}

extension ConversationThread {
  /// This row with what an event's payload may lack, from the row known before.
  func filled(from known: ConversationThread) -> ConversationThread {
    var row = self
    row.activity = activity ?? known.activity
    row.ownerDeviceName = ownerDeviceName ?? known.ownerDeviceName
    row.ownerDeviceId = ownerDeviceId ?? known.ownerDeviceId
    return row
  }
}

extension ThreadActivity {
  /// What the row says of its latest turn, by the row's own rule.
  fileprivate mutating func follow(latest turn: Turn) {
    latestTurnId = turn.id
    latestTurnStatus = turn.status
    latestTurnOutcome = turn.outcome
    lastActivityAt = max(lastActivityAt, turn.updatedAt)
    if turn.status == .terminal { planProgress = nil }
  }
}
