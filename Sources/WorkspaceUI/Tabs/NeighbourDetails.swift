import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// The iPhone's neighbour transcripts: read-only `ThreadDetail`s of the tabs on each side of the current
/// one, so a swipe between tabs shows the next thread at once. Only the selected thread is live (its
/// detail, composer, draft, read marks, streams and relay watch); a neighbour is a snapshot, read when it
/// becomes a neighbour and again when its thread changes (`refetch`) or a snapshot is read, and nothing
/// here touches the selected thread's state. Every neighbour read is a peek (`ThreadRead.Params.peek`),
/// so on the phone the relay watch stays on the selected thread. `neighbourDetails` never holds a thread
/// that is not a neighbour: every change to the tabs prunes it at once (`neighboursChanged`).
extension WorkspaceModel {
  // Allow for work items folded into one activity line per turn.
  static var previewItemLimit: Int { DenseTranscript.tabPage * 4 }

  /// The current tab's neighbours, left then right; none while tabs are off.
  var neighbourIds: [String] {
    guard tabsEnabled, tabs.onScreen, let current = tabs.current else { return [] }
    return [ThreadTabs.Side.left, .right].compactMap { tabs.neighbour(of: current, $0) }
  }

  /// Reads every neighbour again and waits for the answers.
  func refreshNeighbours() async {
    guard tabsEnabled else { return }
    pruneNeighbours()
    readNeighbours(neighbourIds)
    await neighbourRefresh?.value
  }

  /// The tabs, the current tab or `tabsEnabled` changed: drops what is no longer a neighbour now, and
  /// reads, without waiting, any neighbour that has no detail yet.
  func neighboursChanged() {
    guard tabsEnabled else {
      forgetNeighbours()
      return
    }
    pruneNeighbours()
    let missing = neighbourIds.filter { neighbourDetails[$0] == nil }
    // Keep the departing page mounted until its fresh peek arrives.
    if let detail, missing.contains(detail.thread.id) {
      neighbourDetails[detail.thread.id] = detail
    }
    if !missing.isEmpty { readNeighbours(missing) }
  }

  /// Reads `ids` (with any still being read) at once, in one task that replaces the previous one. A
  /// read that fails leaves no entry and no error: the neighbour is only a preview.
  func readNeighbours(_ ids: [String]) {
    neighbourRefresh?.cancel()
    neighbourRefresh = nil
    let wanted = Set(ids).union(neighbourReadsInFlight)
    let pending = neighbourIds.filter { wanted.contains($0) }
    neighbourReadsInFlight = Set(pending)
    guard !pending.isEmpty, let client else {
      neighbourReadsInFlight = []
      return
    }
    let generation = accountGeneration
    let starts = pending.map {
      (id: $0, serial: beginNeighbourRead(), revision: requestTargetRevision(of: $0))
    }
    let previewLimit = Self.previewItemLimit
    neighbourRefresh = Task { [weak self] in
      await withTaskGroup(of: (Int, ThreadRead.Result?).self) { group in
        for (index, start) in starts.enumerated() {
          group.addTask {
            let read = try? await client.peekThread(id: start.id, scope: ThreadPeek(itemLimit: previewLimit))
            return (index, read)
          }
        }
        for await (index, read) in group {
          guard let self, !Task.isCancelled, generation == self.accountGeneration else { continue }
          let start = starts[index]
          self.neighbourReadsInFlight.remove(start.id)
          guard let read, read.thread.id == start.id, read.thread.userDeletedAt == nil else {
            self.showNeighbour(nil, for: start.id, serial: start.serial)
            continue
          }
          let detail = ThreadDetail(
            thread: read.thread, turns: read.turns, items: read.items,
            requests: self.neighbourRequests(read, revision: start.revision),
            backgroundTasks: ThreadDetail.ordered(read.backgroundTasks), history: read.history)
          self.showNeighbour(detail, for: start.id, serial: start.serial)
        }
      }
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

  private func pruneNeighbours() {
    let wanted = Set(neighbourIds)
    if neighbourDetails.keys.contains(where: { !wanted.contains($0) }) {
      neighbourDetails = neighbourDetails.filter { wanted.contains($0.key) }
    }
  }

  /// No neighbour stays (the account ended, or tabs were turned off), and no read of one is out.
  func forgetNeighbours() {
    neighbourRefresh?.cancel()
    neighbourRefresh = nil
    neighbourReadsInFlight = []
    if !neighbourDetails.isEmpty { neighbourDetails = [:] }
    neighbourReadApplied = [:]
  }
}
