import AppKit
import Foundation
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite(.serialized) @MainActor struct ThreadListTests {
  @Test func collapsedEnvironmentsRoundTripThroughACommaJoinedString() {
    #expect(CollapsedEnvironments.parse("") == [])
    #expect(CollapsedEnvironments.parse("b,a,,b") == ["a", "b"])
    #expect(CollapsedEnvironments.encode(["b", "a"]) == "a,b")
    #expect(CollapsedEnvironments.encode([]) == "")
    #expect(CollapsedEnvironments.parse(CollapsedEnvironments.encode(["x", "other"])) == ["x", "other"])
  }

  @Test func environmentsAreListedByLatestActivity() async throws {
    let model = try await ListFixture.model()
    // b4app's newest thread is at minute 58, Marketing site's at 50, and Docs has no threads.
    #expect(
      model.filterEnvironments.map(\.id) == [ListFixture.b4app, ListFixture.marketing, ListFixture.docs])
  }

  @Test func newThreadFromAHeadingPreselectsItsEnvironment() async throws {
    let transport = ScriptedTransport()
    let model = try await ListFixture.model(transport)
    transport.emit(try .viewSettingsChanged(ViewSettings(arrangement: .byEnvironment)))
    try await waitUntil("by environment") { model.viewSettings.arrangement == .byEnvironment }
    guard case .byEnvironment(let groups) = model.listLayout.body else {
      Issue.record("By environment: \(model.listLayout.body)")
      return
    }
    // Docs has no live threads, so no heading; "No folder" is last.
    #expect(groups.map(\.title) == ["b4app", "Marketing site", "No folder"])
    model.selectedThreadId = "asks"
    await model.openNewThread(in: groups[1])
    #expect(model.selectedThreadId == nil)
    #expect(model.newThreadDraft.environmentId == ListFixture.marketing)
    // "No folder" preselects no folder, replacing the choice before it.
    await model.openNewThread(in: groups[2])
    #expect(model.newThreadDraft.isNoFolder)
    await model.openNewThread(in: groups[0])
    #expect(model.newThreadDraft.environmentId == ListFixture.b4app)
  }

  @Test func theHeadingSpeaksExpandedOrCollapsedAndTheMostUrgentState() {
    #expect(EnvironmentHeading.accessibilityValue(isCollapsed: false, mostUrgent: .approve) == "expanded")
    #expect(
      EnvironmentHeading.accessibilityValue(isCollapsed: true, mostUrgent: .approve)
        == "collapsed, Needs your approval")
    #expect(EnvironmentHeading.accessibilityValue(isCollapsed: true, mostUrgent: nil) == "collapsed")
    // An all-quiet group draws no mark (the quiet mark is hidden from VoiceOver), so nothing is spoken.
    #expect(EnvironmentHeading.accessibilityValue(isCollapsed: true, mostUrgent: .quiet) == "collapsed")
    // Hovering hides the mark only when an enabled button takes its column: the edit button of an
    // environment, or "No folder"'s new-thread button while new thread is allowed.
    #expect(EnvironmentHeading.hoverTakesMarkColumn(hasEditButton: true, newThreadEnabled: false))
    #expect(EnvironmentHeading.hoverTakesMarkColumn(hasEditButton: false, newThreadEnabled: true))
    #expect(!EnvironmentHeading.hoverTakesMarkColumn(hasEditButton: false, newThreadEnabled: false))
    let group = ListLayout.Group(id: "p", title: "Docs", environmentId: "p", threads: [])
    #expect(EnvironmentHeading.newThreadTitle(group) == "New thread in Docs")
    #expect(EnvironmentHeading.groupGap == 8)
    #if os(macOS)
      #expect(EnvironmentHeading.height == 28)
    #endif
  }

  @Test func theListIsNeedsYouFirstByDefaultWithoutAPinnedGroup() async throws {
    let model = try await ListFixture.model()
    guard case .needsYouFirst(let top, let lower) = model.listLayout.body else {
      Issue.record("the default arrangement: \(model.listLayout.body)")
      return
    }
    #expect(top.map(\.id) == ["asks", "failed", "unread"])
    // The pinned working thread leads the working threads; it is not lifted above the top list.
    guard case .rows(let rows) = lower else {
      Issue.record("Shown: \(lower)")
      return
    }
    #expect(rows.map(\.id) == ["pinned", "busy", "quiet", "copy", "loose"])
    #expect(model.listLayout.archived.isEmpty)

    // The connection filter narrows both lists.
    model.connectionFilter = "c2"
    #expect(
      model.listLayout.body
        == .needsYouFirst(top: [], lower: .rows(rows.filter { $0.connectionId == "c2" })))
  }

  @Test func theStowedRowSpeaksItsTextAndWhatItDoes() {
    #expect(
      StowedThreadsRow.accessibilityLabel(ListLayout.collapsedLabel(count: 9, working: 2))
        == "9 more, 2 working, Show threads that don't need you")
    #expect(
      StowedThreadsRow.accessibilityLabel("2 working") == "2 working, Show threads that don't need you")
  }

  /// A tiny row's mark is drawn in an 8 pt box, a regular one in 12, in every state (quiet keeps its
  /// empty box). Measured on the drawn mark; the tiny row's 20 pt height is measured on the drawn list
  /// by `ThreadListHeightTests`.
  @Test func tinyRowsDrawEightPointMarks() {
    for state in ThreadState.allCases {
      let tiny = NSHostingView(rootView: ThreadMark(state: state, animated: false, tiny: true)).fittingSize
      #expect(tiny == CGSize(width: 8, height: 8), "\(state)")
      let regular = NSHostingView(rootView: ThreadMark(state: state, animated: false)).fittingSize
      #expect(regular == CGSize(width: 12, height: 12), "\(state)")
    }
    #expect(ThreadListView.gap == 24)
  }

  /// C5: 1 pt of space between consecutive rows in every list of the sidebar; a section gap (24 pt, 8 pt,
  /// or none after a heading) replaces it above a list's first row, never adds to it.
  @Test func rowsHaveAHairlineGapThatASectionGapReplaces() {
    #expect(LLA.Metrics.rowGap == 1)
    #expect(ThreadRows.spacing == LLA.Metrics.rowGap)
    #expect(ThreadListView.gapAbove(isFirst: false, sectionGap: 0) == 1)
    #expect(ThreadListView.gapAbove(isFirst: false, sectionGap: 24) == 1)
    #expect(ThreadListView.gapAbove(isFirst: true, sectionGap: 24) == 24)
    #expect(ThreadListView.gapAbove(isFirst: true, sectionGap: 0) == 0)
    // The one-line row heights are unchanged.
    #if os(macOS)
      #expect(LLA.Metrics.threadRow == 28)
    #else
      #expect(LLA.Metrics.threadRow == 44)
    #endif
    #expect(LLA.Metrics.threadRowTiny == 20)
  }

  @Test func environmentNameIsTheDisplayNameAndNilForOther() async throws {
    let model = try await ListFixture.model()
    let thread = try #require(model.threads.first { $0.id == "asks" })
    #expect(model.environmentName(for: thread) == "b4app")
    let loose = try #require(model.threads.first { $0.id == "loose" })
    #expect(model.environmentName(for: loose) == nil)
  }

  @Test func markAsUnreadIsOfferedOnlyForAReadReply() async throws {
    let model = try await ListFixture.model()
    func offered(_ id: String) -> Bool { model.canMarkUnread(model.threads.first { $0.id == id }!) }
    #expect(offered("quiet"))
    #expect(!offered("unread"))
    #expect(!offered("asks"))
    #expect(!offered("busy"))
    #expect(!offered("failed"))
    // A failure stays failed once read, but un-reading it is still offered (it returns to the badge).
    var readFailure = try #require(model.threads.first { $0.id == "failed" })
    readFailure.readTurnId = "t4"
    #expect(model.canMarkUnread(readFailure))
  }

  @Test func rowSpeaksItsReasonAndConnection() async throws {
    // The row shows only the title and the state's mark; the state, why it sits there, and where it
    // runs are spoken in its label (not a hint, which VoiceOver users can turn off), and a pinned row
    // says so.
    let model = try await ListFixture.model()
    let asks = try #require(model.threads.first { $0.id == "asks" })
    let label = try #require(model.connection(id: asks.connectionId)?.label)
    #expect(model.state(of: asks) == .reply)
    #expect(
      ThreadRow.accessibilityLabel(model: model, thread: asks)
        == "\(asks.title), Needs your reply, \(model.reasonLine(for: asks)), \(label)")
    var pinned = asks
    pinned.pinned = true
    #expect(ThreadRow.accessibilityLabel(model: model, thread: pinned).hasPrefix("Pinned, \(asks.title), "))
    var untitled = asks
    untitled.title = ""
    #expect(ThreadRow.accessibilityLabel(model: model, thread: untitled).hasPrefix("Untitled, "))
  }

  @Test func diagnosticsWordsTheUploadCounts() {
    #expect(DiagnosticsView.uploads(0, "refused") == "None")
    #expect(DiagnosticsView.uploads(1, "waiting to upload") == "1 change waiting to upload")
    #expect(DiagnosticsView.uploads(2, "refused") == "2 changes refused")
  }

  @Test func aListFailureShowsInTheSidebarUnlessTheDetailAlreadyShowsIt() async throws {
    let model = try await ListFixture.model()
    #expect(model.sidebarError() == nil)  // no error, no banner
    model.lastError = "That folder already belongs to another environment."

    model.selectedThreadId = nil
    #expect(model.sidebarError() == "That folder already belongs to another environment.")

    // An open thread shows it in the composer, so the list does not repeat it...
    model.selectedThreadId = "asks"
    #expect(model.sidebarError() == nil)
    // ...unless the detail is not on screen (the iPhone's single column).
    #expect(model.sidebarError(detailVisible: false) != nil)
    // A selection that no longer exists shows nothing in the detail.
    model.selectedThreadId = "gone"
    #expect(model.sidebarError() != nil)

    model.lastError = nil
    #expect(model.sidebarError(detailVisible: false) == nil)
  }
}
