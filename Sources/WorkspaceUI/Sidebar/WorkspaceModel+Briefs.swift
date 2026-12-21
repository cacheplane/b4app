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
  func bumpBriefEpoch(_ threadId: String) {
    briefEpochs[threadId, default: 0] += 1
  }

  /// Drops briefs no thread wants and starts a read for each wanted thread whose key changed.
  func refreshBriefs() {
    guard !relaysThroughHub, link == .ready else { return }
    var wanted: [(id: String, key: BriefKey)] = []
    for thread in threads where briefThread(thread.id) != nil {
      wanted.append((thread.id, briefKey(of: thread)))
    }
    let wantedIds = Set(wanted.map(\.id))
    if briefs.keys.contains(where: { !wantedIds.contains($0) }) {
      briefs = briefs.filter { wantedIds.contains($0.key) }
    }
    briefFailures = briefFailures.filter { wantedIds.contains($0.key) }
    for (id, key) in wanted
    where briefs[id]?.key != key && briefReads[id] != key && briefFailures[id] != key {
      // Marked now, so a second refresh before the read starts sends nothing more.
      briefReads[id] = key
      Task { await readBrief(threadId: id) }
    }
  }

  /// Reads the thread's pending requests with `thread.brief`, straight through the client: a brief is
  /// the sidebar's own read, so it never shows as busy or as a failure. A reply is kept only while
  /// nothing about the thread's requests has moved since it was asked for.
  func readBrief(threadId id: String) async {
    guard !relaysThroughHub, let client, let thread = briefThread(id) else { return }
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
    guard self.client === client, let current = briefThread(id) else { return }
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
