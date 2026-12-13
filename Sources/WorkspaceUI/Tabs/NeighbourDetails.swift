import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// The iPhone's neighbour transcripts: read-only `ThreadDetail`s of the tabs on each side of the current
/// one, so a swipe between tabs shows the next thread at once. Only the selected thread is live (its
/// detail, composer, draft, read marks, streams and relay watch); a neighbour is a snapshot, read again
/// when its thread changes (`refetch`), and nothing here touches the selected thread's state.
extension WorkspaceModel {
  /// The current tab's neighbours, left then right; none while tabs are off.
  var neighbourIds: [String] {
    guard tabsEnabled, let current = tabs.current else { return [] }
    return [ThreadTabs.Side.left, .right].compactMap { tabs.neighbour(of: current, $0) }
  }

  /// Reads the current tab's neighbours and drops every other entry. A read that fails leaves no
  /// entry and no error: the neighbour is only a preview.
  func refreshNeighbours() async {
    guard tabsEnabled else { return }
    let wanted = neighbourIds
    neighbourDetails = neighbourDetails.filter { wanted.contains($0.key) }
    guard let client else { return }
    let generation = accountGeneration
    for id in wanted {
      let serial = beginNeighbourRead()
      let revision = requestTargetRevision(of: id)
      let read = try? await client.request(
        ThreadRead.self, ThreadRead.Params(threadId: id), options: RequestOptions(timeout: .seconds(60)))
      guard !Task.isCancelled, generation == accountGeneration else { return }
      guard let read, read.thread.id == id, read.thread.userDeletedAt == nil else {
        showNeighbour(nil, for: id, serial: serial)
        continue
      }
      let detail = ThreadDetail(
        thread: read.thread, turns: read.turns, items: read.items,
        requests: neighbourRequests(read, revision: revision))
      showNeighbour(detail, for: id, serial: serial)
    }
  }

  /// Starts a neighbour read: a later-started read's answer wins over an earlier one's.
  func beginNeighbourRead() -> Int {
    neighbourReadsStarted += 1
    return neighbourReadsStarted
  }

  /// Puts a read's answer in `neighbourDetails` (nil removes it), when its thread is still a neighbour,
  /// still exists, and no later-started read has answered.
  func showNeighbour(_ detail: ThreadDetail?, for id: String, serial: Int) {
    guard serial > neighbourReadApplied[id, default: 0] else { return }
    neighbourReadApplied[id] = serial
    guard let detail, neighbourIds.contains(id), !deletedThreadIds.contains(id) else {
      neighbourDetails[id] = nil
      return
    }
    neighbourDetails[id] = detail
  }

  /// No neighbour of this account stays.
  func forgetNeighbours() {
    neighbourDetails = [:]
    neighbourReadApplied = [:]
  }
}
