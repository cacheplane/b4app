import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// What a brief was read at: the thread's last activity and how many of its requests had opened,
/// resolved or expired here. A brief is current while its thread's key is unchanged.
struct BriefKey: Equatable {
  var lastActivityAt: String?
  var epoch: Int
}

/// A blocked thread's pending requests, oldest first, as `thread.brief` returned them.
struct StoredBrief: Equatable {
  var requests: [RuntimeRequest]
  var key: BriefKey
  /// A request of the thread opened, resolved or expired, or an answer retired one, since these were
  /// read: a request here that can no longer be answered was probably answered. Its card keeps its
  /// buttons, disabled, until the thread leaves the blocked state or the next read replaces them.
  var stale = false
}

extension WorkspaceModel {
  /// A thread whose state is approve or reply, not archived and not deleted.
  static func wantsBrief(_ thread: ConversationThread, state: ThreadState) -> Bool {
    (state == .approve || state == .reply) && !thread.archived && thread.userDeletedAt == nil
  }

  func brief(for threadId: String) -> StoredBrief? { briefs[threadId] }

  /// The listed thread that wants a brief now, by id.
  private func briefThread(_ threadId: String) -> ConversationThread? {
    guard !deletedThreadIds.contains(threadId),
      let thread = threads.first(where: { $0.id == threadId }),
      Self.wantsBrief(thread, state: state(of: thread))
    else { return nil }
    return thread
  }

  private func briefKey(of thread: ConversationThread) -> BriefKey {
    BriefKey(lastActivityAt: thread.activity?.lastActivityAt, epoch: briefEpochs[thread.id, default: 0])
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

  /// Drops briefs no thread wants and starts a read for each wanted thread whose key changed.
  func refreshBriefs() {
    guard !relaysThroughHub, link == .ready else { return }
    var wanted: [(thread: ConversationThread, key: BriefKey)] = []
    for thread in threads
    where !deletedThreadIds.contains(thread.id) && Self.wantsBrief(thread, state: state(of: thread)) {
      wanted.append((thread, briefKey(of: thread)))
    }
    let wantedIds = Set(wanted.map(\.thread.id))
    if briefs.keys.contains(where: { !wantedIds.contains($0) }) {
      briefs = briefs.filter { wantedIds.contains($0.key) }
    }
    briefFailures = briefFailures.filter { wantedIds.contains($0.key) }
    for (thread, key) in wanted
    where briefReads[thread.id] != key && briefFailures[thread.id] != key
      && !briefIsCurrent(for: thread, key: key)
    {
      // Marked now, so a second refresh before the read starts sends nothing more.
      briefReads[thread.id] = key
      let id = thread.id
      Task { await readBrief(threadId: id) }
    }
  }

  /// Reads the thread's pending requests with `thread.brief`, straight through the client: a brief is
  /// the sidebar's own read, so it never shows as busy or as a failure. A reply is kept only while
  /// nothing about the thread's requests has moved since it was asked for.
  func readBrief(threadId id: String) async {
    guard !relaysThroughHub, let client, let thread = briefThread(id) else {
      // Nothing is sent, so nothing is in flight: a mark left here would keep the thread from being
      // read when it wants a brief again at the same key.
      briefReads[id] = nil
      return
    }
    let key = briefKey(of: thread)
    let generation = accountGeneration
    let revision = requestTargetRevision(of: id)
    briefReads[id] = key
    let reply: ThreadBrief.Result?
    do {
      reply = try await client.request(ThreadBrief.self, ThreadBrief.Params(threadId: id))
    } catch {
      reply = nil
    }
    // A read of an account that left says nothing about this one, nor may it clear this one's reads.
    guard generation == accountGeneration else { return }
    if briefReads[id] == key { briefReads[id] = nil }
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
    guard let reply, reply.threadId == id else {
      briefFailures[id] = key
      briefs[id] = nil
      return
    }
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
      if briefs[id] != kept { briefs[id] = kept }
      return
    }
    let stored = StoredBrief(requests: pending, key: key)
    if briefs[id] != stored { briefs[id] = stored }
  }

  /// Empties every brief store, with the account they belonged to.
  func forgetBriefs() {
    briefs = [:]
    briefEpochs = [:]
    briefReads = [:]
    briefFailures = [:]
  }
}
