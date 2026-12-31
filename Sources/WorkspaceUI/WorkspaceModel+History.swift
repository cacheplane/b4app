import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// Reading an older thread's history from its Mac (the phone). The hub leaves the transcripts of threads
/// outside an account's window out of what it serves, and `thread.read` says so (`ThreadHistoryState`).
/// The model then reads the open thread's pages through the relay, the newest first. They are held here
/// and in `detail.items`, never stored, and are let go when another thread is selected.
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

  /// Reads the next older page of the open thread, or the newest when none is read yet. Returns when the
  /// read has ended; a read already out is waited for, not repeated.
  public func loadOlderHistory() async {
    startHistory()
    await historyTask?.value
  }

  /// A read's items with the pages held for the open thread. A live item is newer than a page's.
  func transcriptItems(of read: ThreadRead.Result) -> [DisplayItem] {
    guard read.history != .local, read.thread.id == selectedThreadId, let loadedHistory else {
      return read.items
    }
    return Self.merged(loadedHistory.items, under: read.items)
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
    if remoteHistory != .none { remoteHistory = .none }
  }

  /// Presence changed: history that could not be read is read once its Mac comes online.
  func readHistoryIfMacReturned() {
    guard let detail, detail.thread.id == selectedThreadId, detail.history == .onMac else { return }
    let online = hostPhase(for: detail.thread) == .connected
    let returned = online && !historyMacOnline
    historyMacOnline = online
    if returned, case .unavailable = remoteHistory { startHistory() }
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

  private func startHistory() {
    guard historyTask == nil, let client, let detail, detail.thread.id == selectedThreadId,
      detail.history == .onMac
    else { return }
    let before = loadedHistory?.next
    guard loadedHistory == nil || before != nil else { return }
    remoteHistory = .loading
    let thread = detail.thread
    let online = hostPhase(for: thread) == .connected
    historyMacOnline = online
    historyTask = Task { [weak self] in
      let result: Result<ThreadHistoryPage, any Error>
      do {
        result = .success(
          try await client.request(
            ThreadHistory.self, ThreadHistory.Params(threadId: thread.id, before: before),
            options: RequestOptions(timeout: Self.relayTimeout(for: .threadHistory))))
      } catch {
        result = .failure(error)
      }
      // Cancelled: `forgetRemoteHistory` has let go of this read, and another may be out by now.
      guard let self, !Task.isCancelled else { return }
      self.historyTask = nil
      switch result {
      case .success(let page):
        self.loadedHistory = LoadedHistory(
          items: Self.merged(page.items, under: self.loadedHistory?.items ?? []), next: page.next)
        self.patchItems(of: thread.id) { Self.merged(page.items, under: $0) }
        self.remoteHistory = .loaded(more: page.next != nil)
      case .failure(let error):
        self.remoteHistory = .unavailable(
          Self.historyFailure(WorkspaceError.from(error), name: self.macName(of: thread)))
        // The connection was replaced, or the Mac came online, while this read was out: it says nothing
        // about them, and whatever they start was held back by it.
        let replaced = self.client != nil && self.client !== client
        if replaced || (!online && self.hostPhase(for: thread) == .connected) { self.startHistory() }
      }
    }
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
