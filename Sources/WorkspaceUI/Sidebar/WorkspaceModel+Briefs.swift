import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// What a brief was read at: the thread's last activity and how many of its requests had opened,
/// resolved or expired here. A brief is current while its thread's key is unchanged.
struct BriefKey: Equatable {
  var lastActivityAt: String?
  var epoch: Int
  /// The row's count of pending requests, on the phone: request events reach it only for the open
  /// thread, so any other thread's requests are known to have changed only by its row. Nil on the Mac,
  /// which hears every request event.
  var pendingRequests: Int?
}

/// A thread's pending requests, oldest first, as `thread.brief` returned them, and its details when they
/// were asked for.
struct StoredBrief: Equatable {
  var requests: [RuntimeRequest]
  var key: BriefKey
  /// A request of the thread opened, resolved or expired, or an answer retired one, since these were
  /// read: a request here that can no longer be answered was probably answered. Its card keeps its
  /// buttons, disabled, until the thread leaves the blocked state or the next read replaces them.
  var stale = false
  /// What a detailed read returned; nil for a brief read without details.
  var details: BriefDetails?
}

extension WorkspaceModel {
  /// A thread whose state is approve or reply, not archived and not deleted.
  static func isBlocked(_ thread: ConversationThread, state: ThreadState) -> Bool {
    (state == .approve || state == .reply) && !thread.archived && thread.userDeletedAt == nil
  }

  /// A blocked thread wants a brief for its card, and one a popover or preview shows wants it in any
  /// state, archived or not. A deleted thread never does.
  private func wantsBrief(_ thread: ConversationThread) -> Bool {
    guard !deletedThreadIds.contains(thread.id), thread.userDeletedAt == nil else { return false }
    return isPeeked(thread.id) || Self.isBlocked(thread, state: state(of: thread))
  }

  /// How long a read ahead of a preview keeps its peek.
  static let readAhead: Duration = .seconds(2)

  /// A popover, or a held row's preview on the phone, began showing the thread: counts it, and reads its
  /// brief with details unless a current detailed one is stored. The phone reads its own mirror.
  func beginPeek(_ threadId: String) {
    peeks[threadId, default: 0] += 1
    briefFailures[threadId] = nil
    refreshBriefs()
  }

  /// The popover or preview stopped showing it. At a count of zero the thread's brief is dropped unless
  /// the thread is blocked.
  func endPeek(_ threadId: String) {
    guard let count = peeks[threadId] else { return }
    peeks[threadId] = count > 1 ? count - 1 : nil
    if briefs[threadId] != nil, briefThread(threadId) == nil { briefs[threadId] = nil }
  }

  /// Peeks for `readAhead`: a finger is on the thread's row, and its preview may follow. One that does
  /// takes a peek of its own. Signing out already cleared the counts, so a read ahead of an account that
  /// left ends nothing.
  func peekAhead(_ threadId: String) {
    beginPeek(threadId)
    let generation = accountGeneration
    let sleep = sleeper(Self.readAhead)
    Task { [weak self] in
      try? await sleep()
      guard let self, generation == accountGeneration else { return }
      endPeek(threadId)
    }
  }

  func isPeeked(_ threadId: String) -> Bool { peeks[threadId] != nil }

  func brief(for threadId: String) -> StoredBrief? { briefs[threadId] }

  /// The listed thread that wants a brief now, by id.
  private func briefThread(_ threadId: String) -> ConversationThread? {
    guard let thread = threads.first(where: { $0.id == threadId }), wantsBrief(thread) else { return nil }
    return thread
  }

  private func briefKey(of thread: ConversationThread) -> BriefKey {
    BriefKey(
      lastActivityAt: thread.activity?.lastActivityAt, epoch: briefEpochs[thread.id, default: 0],
      pendingRequests: relaysThroughHub ? thread.activity?.pendingRequests ?? 0 : nil)
  }

  /// A request of the thread opened, resolved or expired, or an answer retired one: its brief is old.
  /// Marking the stored brief is a write the views see, which the routing table's changes are not, so
  /// the thread's card is drawn again.
  func bumpBriefEpoch(_ threadId: String) {
    briefEpochs[threadId, default: 0] += 1
    if briefs[threadId]?.stale == false { briefs[threadId]?.stale = true }
  }

  /// Whether the stored brief answers for the thread at `key`: read at that key, unless it is a stale
  /// one kept while the row was behind and the row now counts no pending request.
  private func briefIsCurrent(for thread: ConversationThread, key: BriefKey) -> Bool {
    guard let stored = briefs[thread.id], stored.key == key else { return false }
    return !(stored.stale && (thread.activity?.pendingRequests ?? 0) == 0)
  }

  /// Whether the thread's stored brief was read at what its row says now.
  func isBriefCurrent(_ threadId: String) -> Bool {
    guard let thread = threads.first(where: { $0.id == threadId }) else { return false }
    return briefIsCurrent(for: thread, key: briefKey(of: thread))
  }

  /// Whether the thread's details were read at what its row says now.
  func hasCurrentDetails(_ threadId: String) -> Bool {
    brief(for: threadId)?.details != nil && isBriefCurrent(threadId)
  }

  /// Whether a read already out at `key` will bring what the thread wants: a peeked thread wants details,
  /// so a plain read does not do for it.
  private func briefReadIsOut(for threadId: String, key: BriefKey) -> Bool {
    briefReads[threadId] == key && (!isPeeked(threadId) || detailedBriefReads.contains(threadId))
  }

  private func markBriefRead(_ threadId: String, key: BriefKey, detailed: Bool) {
    briefReads[threadId] = key
    if detailed {
      detailedBriefReads.insert(threadId)
    } else {
      detailedBriefReads.remove(threadId)
    }
  }

  private func clearBriefRead(_ threadId: String) {
    briefReads[threadId] = nil
    detailedBriefReads.remove(threadId)
  }

  /// Drops briefs no thread wants and starts a read for each wanted thread whose key changed, or which
  /// is peeked and has no details. While a thread covers the phone's list it only drops them.
  func refreshBriefs() {
    guard link == .ready else { return }
    var wanted: [(thread: ConversationThread, key: BriefKey)] = []
    for thread in threads where wantsBrief(thread) {
      wanted.append((thread, briefKey(of: thread)))
    }
    let wantedIds = Set(wanted.map(\.thread.id))
    if briefs.keys.contains(where: { !wantedIds.contains($0) }) {
      briefs = briefs.filter { wantedIds.contains($0.key) }
    }
    briefFailures = briefFailures.filter { wantedIds.contains($0.key) }
    guard !listCovered else { return }
    for (thread, key) in wanted
    where !briefReadIsOut(for: thread.id, key: key) && briefFailures[thread.id] != key
      && !(briefIsCurrent(for: thread, key: key)
        && (!isPeeked(thread.id) || briefs[thread.id]?.details != nil))
    {
      // Marked now, so a second refresh before the read starts sends nothing more.
      markBriefRead(thread.id, key: key, detailed: isPeeked(thread.id))
      let id = thread.id
      Task { await readBrief(threadId: id) }
    }
  }

  /// Reads the thread's pending requests, and its details while it is peeked, with `thread.brief`,
  /// straight through the client: a brief is the sidebar's own read, so it never shows as busy or as a
  /// failure. A reply is kept only while the thread wants a brief and nothing about its requests has
  /// moved since it was asked for.
  func readBrief(threadId id: String) async {
    guard !listCovered, let client, let thread = briefThread(id) else {
      // Nothing is sent, so nothing is in flight: a mark left here would keep the thread from being
      // read when it wants a brief again at the same key.
      clearBriefRead(id)
      return
    }
    let key = briefKey(of: thread)
    let generation = accountGeneration
    let revision = requestTargetRevision(of: id)
    let detailed = isPeeked(id)
    markBriefRead(id, key: key, detailed: detailed)
    let reply: ThreadBrief.Result?
    do {
      reply = try await client.request(
        ThreadBrief.self, ThreadBrief.Params(threadId: id, details: detailed ? true : nil))
    } catch {
      reply = nil
    }
    // A read of an account that left says nothing about this one, nor may it clear this one's reads.
    guard generation == accountGeneration else { return }
    if briefReads[id] == key, detailedBriefReads.contains(id) == detailed { clearBriefRead(id) }
    guard self.client === client, let current = briefThread(id) else {
      // Another connection took over while this read was out, and its own refresh passed this thread
      // by for the mark the read held: read again through the connection there is now.
      refreshBriefs()
      return
    }
    guard briefKey(of: current) == key, requestTargetRevision(of: id) == revision else {
      refreshBriefs()
      return
    }
    let isCurrent = briefIsCurrent(for: current, key: key)
    // A detailed read sent after this plain one has answered at the same key: this adds nothing to it.
    if !detailed, isCurrent, briefs[id]?.details != nil { return }
    guard let reply, reply.threadId == id else {
      briefFailures[id] = key
      // Only the details of a current brief could not be read: its requests still stand.
      if !isCurrent { briefs[id] = nil }
      return
    }
    let details =
      detailed ? BriefDetails(turn: reply.turn, steps: reply.steps ?? [], excerpt: reply.excerpt) : nil
    let pending = reply.requests.filter { $0.threadId == id && $0.state == .pending }
    recordRequestTargets(of: id, from: pending)
    briefFailures[id] = nil
    // No request is pending while the thread's row still counts one: the row is behind, its own
    // re-read follows the request's event. The card keeps the requests it showed, none of which can be
    // answered now, until the row moves; then the brief is dropped or read again.
    if pending.isEmpty, (current.activity?.pendingRequests ?? 0) > 0, var kept = briefs[id],
      !kept.requests.isEmpty
    {
      kept.key = key
      kept.stale = true
      kept.details = details
      if briefs[id] != kept { briefs[id] = kept }
      return
    }
    let stored = StoredBrief(requests: pending, key: key, details: details)
    if briefs[id] != stored { briefs[id] = stored }
  }

  /// Empties every brief store, with the account they belonged to.
  func forgetBriefs() {
    briefs = [:]
    briefEpochs = [:]
    briefReads = [:]
    detailedBriefReads = []
    briefFailures = [:]
    peeks = [:]
  }
}
