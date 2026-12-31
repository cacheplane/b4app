import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// Reading an older thread's history from its Mac (the phone). The hub leaves the transcripts of threads
/// outside an account's window out of what it serves, and `thread.read` says so (`ThreadHistoryState`).
/// The model then reads the open thread's pages through the relay, the newest first. They are held here
/// and in `detail.items`, never stored, and are let go when another thread is selected.
///
/// What ends on the Mac while the phone does not hear it is in neither the mirror nor the live events, so
/// the newest page is read again when the Mac can be reached after it could not, and when a turn ends.
extension WorkspaceModel {
  /// The open thread's history as read from its Mac.
  public enum RemoteHistory: Equatable, Sendable {
    /// Nothing is read from the Mac: the transcript is this device's own, or is on its way from the hub.
    case none
    case loading
    /// At least the newest page is shown; `more` while older ones remain.
    case loaded(more: Bool)
    /// Why it cannot be shown now, in words. Pages read before stay.
    case unavailable(String)
  }

  /// The pages read so far.
  struct LoadedHistory {
    var items: [DisplayItem]
    /// The `before` of the next older page; nil at the start of the thread.
    var next: Int?
  }

  /// Reads the next older page of the open thread, or the newest when none is read yet or it is owed
  /// again. Returns when the read has ended; a read already out is waited for, not repeated, except that an
  /// older page comes after a read again of the newest, which shows no sign that it is out.
  public func loadOlderHistory() async {
    let id = selectedThreadId
    var waited = false
    while case .loaded = remoteHistory, let reread = historyTask {
      waited = true
      await reread.value
      guard selectedThreadId == id else { return }
    }
    if waited, case .unavailable = remoteHistory { return }
    startHistory()
    await historyTask?.value
  }

  /// A read's items with the pages held for the open thread. A live item is newer than a page's.
  func transcriptItems(of read: ThreadRead.Result) -> [DisplayItem] {
    guard read.history != .local, read.thread.id == selectedThreadId, let loadedHistory else {
      return read.items
    }
    return shown(loadedHistory.items, under: read.items)
  }

  /// The pages with the live items over them. An item heard only to begin may have gone on unheard, so the
  /// Mac's copy of it is the newer one.
  private func shown(_ pages: [DisplayItem], under live: [DisplayItem]) -> [DisplayItem] {
    let read = Set(pages.map(\.id))
    return Self.merged(
      pages, under: live.filter { !unfinishedItems.contains($0.id) || !read.contains($0.id) })
  }

  /// Follows whether the end of a live item was heard.
  func noteUnfinished(_ item: DisplayItem, _ event: AdapterEvent) {
    guard item.threadId == selectedThreadId else { return }
    let ended = event.kind == .messageCompleted || event.kind == .toolCompleted
    if ended, event.payload["unfinished"]?.boolValue != true {
      unfinishedItems.remove(item.id)
    } else {
      unfinishedItems.insert(item.id)
    }
  }

  /// Follows what a read of the open thread, already shown, says about its history. `retrying` also reads
  /// again after a failure: the owner opened the thread, or the connection is new.
  func followHistory(_ history: ThreadHistoryState, retrying: Bool) {
    switch history {
    case .local: forgetRemoteHistory()
    // Pages already read stay until the hub's transcript has landed.
    case .loading: break
    case .onMac:
      switch remoteHistory {
      case .none: startHistory()
      case .unavailable where retrying: startHistory()
      case .unavailable, .loading, .loaded: break
      }
    }
  }

  func forgetRemoteHistory() {
    historyTask?.cancel()
    historyTask = nil
    loadedHistory = nil
    newestHistoryOwed = false
    if remoteHistory != .none { remoteHistory = .none }
  }

  /// Presence changed: once the open thread's Mac can be reached again, by its own return or that of the
  /// phone's link, history that could not be read is read, and history that was is brought up to date.
  func readHistoryIfMacReturned() {
    guard let detail, detail.thread.id == selectedThreadId, detail.history == .onMac else { return }
    let online = hostPhase(for: detail.thread) == .connected
    let returned = online && !historyMacOnline
    historyMacOnline = online
    if returned { readNewestHistory() }
  }

  /// The open thread's turns changed from `before`: when one ended, some of what it did may not have been
  /// heard.
  func readHistoryIfATurnEnded(since before: [Turn]) {
    guard let detail, detail.history == .onMac else { return }
    let ended = Set(before.lazy.filter { $0.status == .terminal }.map(\.id))
    if detail.turns.contains(where: { $0.status == .terminal && !ended.contains($0.id) }) {
      readNewestHistory()
    }
  }

  /// Reads the newest page again: now, after the read that is out, or once the Mac can be reached.
  private func readNewestHistory() {
    guard let detail, remoteHistory != .none else { return }
    newestHistoryOwed = true
    if hostPhase(for: detail.thread) == .connected { startHistory() }
  }

  /// Whether the open thread's Mac was read to the start of the thread and held no messages.
  var historyIsEmpty: Bool {
    detail?.history == .onMac && remoteHistory == .loaded(more: false) && loadedHistory?.items.isEmpty == true
  }

  /// What the top of the open thread says about its history; nil when there is nothing to say.
  func historyNotice(for thread: ConversationThread) -> HostNoticeMessage? {
    guard let detail, detail.thread.id == thread.id, detail.history != .local else { return nil }
    // Pages already read stand in for the hub's transcript until it lands; an empty one cannot.
    if case .loaded = remoteHistory, detail.history == .onMac || !detail.items.isEmpty { return nil }
    if detail.history == .loading {
      return HostNoticeMessage(kind: .reconnecting, text: RelayCopy.loadingHistory)
    }
    if case .unavailable(let reason) = remoteHistory {
      return HostNoticeMessage(kind: .offline, text: reason)
    }
    return HostNoticeMessage(
      kind: .reconnecting, text: RelayCopy.loadingHistory(from: macName(of: thread)))
  }

  /// The older pages the open thread's transcript can still ask for; nil when there are none.
  var olderHistory: OlderHistory? {
    let isLoading: Bool
    switch remoteHistory {
    case .loaded(more: true): isLoading = false
    case .loading: isLoading = true
    default: return nil
    }
    guard detail?.history == .onMac, loadedHistory?.next != nil else { return nil }
    return OlderHistory(isLoading: isLoading) { [weak self] in
      guard let self else { return false }
      let before = self.loadedHistory?.next
      await self.loadOlderHistory()
      return self.loadedHistory != nil && self.loadedHistory?.next != before
    }
  }

  /// Starts a read of the newest page when none is held or it is owed again, else of the next older one.
  /// One read is out at a time.
  private func startHistory() {
    guard historyTask == nil, let client, let detail, detail.thread.id == selectedThreadId,
      detail.history == .onMac
    else { return }
    let again = loadedHistory != nil && newestHistoryOwed
    let before = again ? nil : loadedHistory?.next
    guard loadedHistory == nil || again || before != nil else { return }
    newestHistoryOwed = false
    // Pages that are shown stay as they are while the newest is read again.
    if case .loaded = remoteHistory, again {} else { remoteHistory = .loading }
    let thread = detail.thread
    let newestHeld = again ? loadedHistory?.items.map(\.sequence).max() : nil
    historyMacOnline = hostPhase(for: thread) == .connected
    historyTask = Task { [weak self] in
      let result: Result<ThreadHistoryPage, any Error>
      do {
        result = .success(
          try await Self.readPages(of: thread.id, before: before, downTo: newestHeld, from: client))
      } catch {
        result = .failure(error)
      }
      // Cancelled: `forgetRemoteHistory` has let go of this read, and another may be out by now.
      guard let self, !Task.isCancelled else { return }
      self.historyTask = nil
      let owedMeanwhile = self.newestHistoryOwed && self.hostPhase(for: thread) == .connected
      switch result {
      case .success(let page):
        self.hold(page, asNewest: before == nil, of: thread.id)
        self.remoteHistory = .loaded(more: self.loadedHistory?.next != nil)
        if owedMeanwhile { self.startHistory() }
      case .failure(let error):
        if again { self.newestHistoryOwed = true }
        self.remoteHistory = .unavailable(
          Self.historyFailure(WorkspaceError.from(error), name: self.macName(of: thread)))
        // The connection was replaced, or the Mac came online, while this read was out: it says nothing
        // about them, and whatever they start was held back by it.
        let replaced = self.client != nil && self.client !== client
        if replaced || owedMeanwhile { self.startHistory() }
      }
    }
  }

  /// One page, or with `held`, the newest sequence held, as many as it takes to reach it, as one: pages
  /// that left a gap would hide that messages are missing.
  private static func readPages(
    of threadId: String, before: Int?, downTo held: Int?, from client: WorkspaceClient
  ) async throws -> ThreadHistoryPage {
    var whole = ThreadHistoryPage(items: [], next: before)
    while true {
      let page = try await client.request(
        ThreadHistory.self, ThreadHistory.Params(threadId: threadId, before: whole.next),
        options: RequestOptions(timeout: relayTimeout(for: .threadHistory)))
      try Task.checkCancellation()
      if let next = page.next, let last = whole.next, next >= last {
        throw WorkspaceError(.protocolInvalid, "The Mac's pages do not go back.")
      }
      whole = ThreadHistoryPage(items: page.items + whole.items, next: page.next)
      guard let held, let next = page.next, next > held + 1 else { return whole }
    }
  }

  /// Takes a page in and shows it. The newest one says all there is from its first item on; what is held
  /// before that stays.
  private func hold(_ page: ThreadHistoryPage, asNewest: Bool, of threadId: String) {
    let held = loadedHistory?.items ?? []
    var items = Self.merged(page.items, under: held)
    var next = page.next
    if asNewest, !held.isEmpty {
      let older = page.next.map { first in held.filter { $0.sequence < first } } ?? []
      items = Self.merged(older, under: page.items)
      if !older.isEmpty { next = loadedHistory?.next }
    }
    loadedHistory = LoadedHistory(items: items, next: next)
    // What is shown and is not a page's own copy was heard live.
    let copies = Dictionary(held.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
    patchItems(of: threadId) { shown(items, under: $0.filter { copies[$0.id] != $0 }) }
  }

  /// Only a Mac that was not reached is waited for. One that refused, or whose answer could not be read,
  /// may be online already.
  private static func historyFailure(_ error: WorkspaceError, name: String) -> String {
    switch error.code {
    case .unsupportedCapability: RelayCopy.historyNeedsUpdate(name)
    case .deviceOffline, .endpointUnavailable, .relayTimeout: RelayCopy.historyOnMac(name)
    default: RelayCopy.historyFailed
    }
  }

  private func macName(of thread: ConversationThread) -> String {
    hostName(deviceId: thread.ownerDeviceId ?? primaryHostId, fallbackName: thread.ownerDeviceName)
  }

  /// `older` and `newer` in the thread's order; `newer`'s row wins where both hold an item.
  private static func merged(_ older: [DisplayItem], under newer: [DisplayItem]) -> [DisplayItem] {
    let held = Set(newer.map(\.id))
    return (older.filter { !held.contains($0.id) } + newer)
      .sorted { ($0.sequence, $0.id) < ($1.sequence, $1.id) }
  }
}
