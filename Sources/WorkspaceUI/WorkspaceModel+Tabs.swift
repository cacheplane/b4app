import Foundation
import WorkspaceProtocol

/// The iPhone's open threads as tabs (`ThreadTabs`): kept on this device in `preferences`, never
/// synced, and only while `tabsEnabled`; with it off every path here does nothing.
extension WorkspaceModel {
  /// How a thread was opened: by the owner choosing it (the list, search, a notification, a new
  /// thread), which makes it the owner's tab, or by moving between tabs, which keeps its origin.
  public enum OpenSource: Sendable { case explicit, tab }

  /// Tapping moves the pager over the same read-only pages as a swipe. Don't
  /// replace the live transcript or write a read mark until the pager lands.
  public func requestTab(_ id: String) {
    guard tabsEnabled, tabs.onScreen, tabs.ids.contains(id) else { return }
    stopThreadOpen()
    if id != tabs.current { tabDestination = id }
  }

  /// A newer tap or notification can supersede a programmatic scroll before
  /// SwiftUI reports idle. A finger drag may instead settle on another page.
  func settleTab(_ id: String, dragged: Bool) async {
    guard tabsEnabled, tabs.onScreen, tabs.ids.contains(id), pendingThreadOpen == nil,
      dragged || tabDestination == id
    else { return }
    guard id != tabs.current else {
      tabDestination = nil
      return
    }
    await openThread(id: id, from: .tab)
  }

  /// Closes a tab. The one on screen gives way to its neighbour, or to the list when it was the last.
  /// A closed tab whose thread still needs the owner stays closed until it stops needing them.
  func closeTab(_ id: String) async {
    guard tabsEnabled else { return }
    let wasShown = tabs.onScreen && tabs.current == id
    if let landing = tabs.close(id) {
      await openThread(id: landing, from: .tab)
    } else {
      syncTabs()
      if wasShown { sidebarRequest += 1 }
    }
  }

  /// A swipe between tabs (the pager's, or the message capsule's): the tab on `side` of the one on
  /// screen takes the screen, keeping its origin. A swipe right on the first tab goes back to the list,
  /// as the thread's own swipe there is the system's Back; otherwise, with no tab there, nothing happens.
  func moveTab(_ side: ThreadTabs.Side) async {
    guard tabsEnabled, tabs.onScreen, let current = tabs.current else { return }
    guard let next = tabs.neighbour(of: current, side) else {
      if side == .left, tabs.isFirst(current) { sidebarRequest += 1 }
      return
    }
    await openThread(id: next, from: .tab)
  }

  /// The thread view came on screen for `id`: opens it unless it is open or already being opened (a
  /// swipe's or the strip's landing selects it and reads it first). A tab that a move put on screen
  /// keeps its origin; any other open is the owner's.
  func openShownThread(id: String) async {
    guard detail?.thread.id != id, !(selectedThreadId == id && detailLoading) else { return }
    let landed = tabsEnabled && tabs.onScreen && tabs.current == id
    await openThread(id: id, from: landed ? .tab : .explicit)
  }

  /// Keeps only `id`'s tab, on screen.
  func closeOtherTabs(keeping id: String) async {
    guard tabsEnabled else { return }
    let isTab = tabs.ids.contains(id)
    tabs.closeOthers(keeping: id)
    await openThread(id: id, from: isTab ? .tab : .explicit)
  }

  /// The iPhone went back to the list: the current tab stays as the anchor, and a tab kept only because
  /// it was on screen may go.
  func threadLeftScreen() {
    guard tabsEnabled else { return }
    tabs.leaveToList()
    syncTabs()
  }

  /// Reads the stored tabs and brings them up to the threads, when a snapshot has been read. With a
  /// thread loaded in the detail column (a regular width that turned compact: an iPad's split view, a
  /// Plus or Max rotated) that thread is the owner's tab, on screen; otherwise the tabs start as from
  /// the list (the stored ones may say a thread was on screen).
  func startTabs() {
    var stored = ThreadTabs.load(from: preferences)
    if isDetailColumnShown, let id = selectedThreadId, detail?.thread.id == id {
      stored.open(id)
    } else {
      stored.leaveToList()
    }
    tabs = stored
    syncTabs()
  }

  /// Follows the threads: adds a tab for each thread that needs the owner, drops the ones that no
  /// longer exist, no longer need the owner (popped in), or were archived. A thread on screen that went
  /// away is closed first, so its neighbour takes the screen (`tabLanding(afterLosing:)`). A thread whose
  /// start or notification open is still settling counts as existing: it may not be listed yet.
  func syncTabs() {
    guard tabsEnabled, tabsHaveThreads else { return }
    var existing = Set(threads.map(\.id)).union(pendingSends.keys)
    if let pendingThreadOpen { existing.insert(pendingThreadOpen) }
    var next = tabs
    if next.onScreen, let current = next.current, !existing.contains(current) {
      next.close(current)
      tabLostOnScreen = current
    }
    let alerts = threads.filter { !$0.archived && [.approve, .reply].contains(Attention.state(of: $0)) }
    let needingYou = Attention.ordered(alerts).map(\.id)
    next.sync(
      needingYou: needingYou, existing: existing, archived: Set(threads.filter(\.archived).map(\.id)))
    if next != tabs { tabs = next }
  }

  /// Before loading a thread: an explicit open makes it the owner's tab, a move between tabs keeps it.
  func openTab(_ id: String, from source: OpenSource) {
    guard tabsEnabled else { return }
    switch source {
    case .explicit: tabs.open(id)
    case .tab: tabs.land(on: id)
    }
    syncTabs()
  }

  /// Nothing is selected (the new-thread composer, or the thread went): the current tab is the anchor,
  /// and a tab kept only because it was on screen may go.
  func leaveTabsToList() {
    guard tabsEnabled else { return }
    tabs.leaveToList()
    syncTabs()
  }

  /// The tab that took the screen when the selected thread went away while it was the tab on screen.
  func tabLanding(afterLosing threadId: String) -> String? {
    guard tabLostOnScreen == threadId else { return nil }
    tabLostOnScreen = nil
    guard tabsEnabled, tabs.onScreen, let landing = tabs.current, landing != threadId,
      threads.contains(where: { $0.id == landing })
    else { return nil }
    return landing
  }

  /// The account ended: no tab of it stays, on screen or in the store.
  func forgetTabs() {
    tabsHaveThreads = false
    tabLostOnScreen = nil
    tabs = ThreadTabs()
    forgetNeighbours()
    preferences.set(nil, forKey: ThreadTabs.key)
  }
}
