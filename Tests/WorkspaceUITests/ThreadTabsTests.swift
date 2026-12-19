import Foundation
import Testing

@testable import WorkspaceUI

@Suite struct ThreadTabsTests {
  private func tabs(_ ids: [String], current: String? = nil) -> ThreadTabs {
    var tabs = ThreadTabs()
    for id in ids { tabs.open(id) }
    if let current { tabs.land(on: current) }
    return tabs
  }

  private func sync(
    _ tabs: inout ThreadTabs, needingYou: [String] = [], existing: Set<String>,
    archived: Set<String> = []
  ) {
    tabs.sync(needingYou: needingYou, existing: existing, archived: archived)
  }

  @Test func openInsertsRightOfCurrent() {
    var t = tabs(["a", "b"], current: "a")
    t.open("c")
    #expect(t.ids == ["a", "c", "b"])
    #expect(t.current == "c")
  }

  @Test func openExistingTabMovesNothing() {
    var t = tabs(["a", "b"])
    t.open("a")
    #expect(t.ids == ["a", "b"])
    #expect(t.current == "a")
  }

  @Test func openPromotesPopIn() {
    var t = ThreadTabs()
    sync(&t, needingYou: ["p"], existing: ["p"])
    #expect(t.tabs.first?.origin == .poppedIn)
    t.open("p")
    #expect(t.tabs.first?.origin == .opened)
    t.leaveToList()
    sync(&t, existing: ["p"])
    #expect(t.ids == ["p"])
  }

  @Test func landDoesNotPromote() {
    var t = tabs(["a"])
    sync(&t, needingYou: ["p"], existing: ["a", "p"])
    t.land(on: "p")
    sync(&t, existing: ["a", "p"])
    #expect(t.ids == ["p", "a"])
    t.land(on: "a")
    sync(&t, existing: ["a", "p"])
    #expect(t.ids == ["a"])
  }

  @Test func poppedInAnsweredWhileCurrentStaysUntilLeft() {
    var t = tabs(["a"])
    sync(&t, needingYou: ["p"], existing: ["a", "p"])
    t.land(on: "p")
    sync(&t, existing: ["a", "p"])
    #expect(t.ids == ["p", "a"])
    t.leaveToList()
    sync(&t, existing: ["a", "p"])
    #expect(t.ids == ["a"])
  }

  @Test func manyPopInsKeepListOrder() {
    var t = tabs(["a", "z"], current: "a")
    sync(&t, needingYou: ["p1", "p2", "p3"], existing: ["a", "z", "p1", "p2", "p3"])
    #expect(t.ids == ["p1", "p2", "p3", "a", "z"])
  }

  @Test func noCurrentLeavesAlertsUnselected() {
    var t = ThreadTabs()
    sync(&t, needingYou: ["p"], existing: ["p"])
    #expect(t.ids == ["p"])
    #expect(t.current == nil)
  }

  @Test func prunesMissingAndArchived() {
    var t = tabs(["a", "b", "c"], current: "b")
    sync(&t, existing: ["b", "c"], archived: ["b", "c"])
    #expect(t.ids == ["b"])
  }

  @Test func missingCurrentClearsCurrent() {
    var t = tabs(["a", "b"], current: "b")
    sync(&t, existing: ["a"])
    #expect(t.ids == ["a"])
    #expect(t.current == nil)
  }

  @Test func alertsMoveToTheFrontWithoutStealingSelection() {
    var t = tabs(["a", "b", "c"], current: "b")
    sync(&t, needingYou: ["p", "c"], existing: ["a", "b", "c", "p"])
    #expect(t.ids == ["p", "c", "a", "b"])
    #expect(t.current == "b")
    #expect(t.tabs[1].origin == .opened)
    t.land(on: "p")
    #expect(t.isFirst("p"))
    #expect(t.neighbour(of: "p", .right) == "c")
    sync(&t, needingYou: ["c", "p"], existing: ["a", "b", "c", "p"])
    #expect(t.ids == ["c", "p", "a", "b"])
    #expect(t.current == "p")
  }

  @Test func closeCurrentLandsRightElseLeftElseList() {
    var t = tabs(["a", "b", "c"], current: "b")
    #expect(t.close("b") == "c")
    #expect(t.ids == ["a", "c"])
    t.land(on: "c")
    #expect(t.close("c") == "a")
    t.land(on: "a")
    #expect(t.close("a") == nil)
    #expect(t.ids.isEmpty)
    #expect(t.current == nil)
  }

  @Test func closingAnotherTabKeepsCurrent() {
    var t = tabs(["a", "b", "c"], current: "b")
    #expect(t.close("c") == nil)
    #expect(t.ids == ["a", "b"])
    #expect(t.current == "b")
  }

  @Test func closeOthersKeepsPressed() {
    var t = tabs(["a", "b", "c"], current: "a")
    t.closeOthers(keeping: "c")
    #expect(t.ids == ["c"])
    #expect(t.current == "c")
  }

  @Test func neighboursAndFirst() {
    let t = tabs(["a", "b", "c"])
    #expect(t.neighbour(of: "b", .left) == "a")
    #expect(t.neighbour(of: "c", .right) == nil)
    #expect(t.isFirst("a"))
  }

  @Test func swipeDirection() {
    // The finger moving left brings in the tab on the right.
    #expect(ThreadTabs.Side.swiped(CGSize(width: -80, height: 10)) == .right)
    #expect(ThreadTabs.Side.swiped(CGSize(width: 80, height: -10)) == .left)
    // Too short, or not mostly sideways.
    #expect(ThreadTabs.Side.swiped(CGSize(width: -60, height: 0)) == nil)
    #expect(ThreadTabs.Side.swiped(CGSize(width: 100, height: 50)) == nil)
  }

  @Test func aClosedTabThatStillNeedsTheOwnerStaysClosed() {
    var t = tabs(["a"])
    sync(&t, needingYou: ["p", "q"], existing: ["a", "p", "q"])
    t.close("p")
    sync(&t, needingYou: ["p", "q"], existing: ["a", "p", "q"])
    #expect(t.ids == ["q", "a"])
    // Once it stops needing the owner it is forgotten, and pops in when it needs them again.
    sync(&t, needingYou: ["q"], existing: ["a", "p", "q"])
    sync(&t, needingYou: ["p", "q"], existing: ["a", "p", "q"])
    #expect(t.ids == ["p", "q", "a"])
  }

  @Test func closeOthersKeepsTheOthersClosedAndOpeningBringsOneBack() {
    var t = tabs(["a"])
    sync(&t, needingYou: ["p", "q"], existing: ["a", "p", "q"])
    t.closeOthers(keeping: "a")
    sync(&t, needingYou: ["p", "q"], existing: ["a", "p", "q"])
    #expect(t.ids == ["a"])
    t.open("p")
    sync(&t, needingYou: ["p", "q"], existing: ["a", "p", "q"])
    #expect(t.ids == ["p", "a"])
  }

  @Test func storedTabsWithoutClosuresStillLoad() throws {
    let preferences = InMemoryPreferences()
    let old = #"{"tabs":[{"id":"a","origin":"opened"}],"current":"a","onScreen":true}"#
    preferences.set(Data(old.utf8), forKey: ThreadTabs.key)
    #expect(ThreadTabs.load(from: preferences).ids == ["a"])
  }

  @Test func roundTripsThroughPreferences() {
    let preferences = InMemoryPreferences()
    var t = tabs(["a", "b"])
    sync(&t, needingYou: ["p"], existing: ["a", "b", "p"])
    t.save(to: preferences)
    #expect(ThreadTabs.load(from: preferences) == t)
    preferences.set(Data("garbage".utf8), forKey: ThreadTabs.key)
    #expect(ThreadTabs.load(from: preferences).tabs.isEmpty)
  }
}

/// The strip draws the thread on screen as its own filled tab (the Codex async questions design,
/// amending D-288), and leads with the open thread's alerts.
@Suite struct ThreadTabStripEntriesTests {
  private func tabs(_ ids: [String], current: String? = nil) -> ThreadTabs {
    var tabs = ThreadTabs()
    for id in ids { tabs.open(id) }
    if let current { tabs.land(on: current) }
    return tabs
  }

  @Test func stripIncludesTheCurrentTabInOrder() {
    let t = tabs(["a", "b", "c"], current: "b")
    #expect(t.stripEntries == [.tab("a"), .current("b"), .tab("c")])
  }

  @Test func stripShowsWithASingleTab() {
    let t = tabs(["a"], current: "a")
    #expect(t.stripEntries == [.current("a")])
    #expect(ThreadTabs.showsStrip(entries: t.stripEntries, alerts: 0))
  }

  @Test func newThreadComposerKeepsTodaysRule() {
    var t = tabs(["a"], current: "a")
    t.leaveToList()
    #expect(t.stripEntries == [.tab("a")])
    #expect(ThreadTabs.showsStrip(entries: t.stripEntries, alerts: 0))
    #expect(!ThreadTabs.showsStrip(entries: [], alerts: 0))
  }
}
