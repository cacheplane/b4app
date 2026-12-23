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
    let groups = model.sidebarLayout(filter: nil, collapsed: []).groups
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
    #if os(macOS)
      #expect(EnvironmentHeading.height == 28)
    #endif
  }

  @Test func theListIsNeedsYouFirstByDefaultWithoutAPinnedGroup() async throws {
    let model = try await ListFixture.model()
    func ids() -> [String] { model.sidebarLayout(filter: nil, collapsed: []).items.map(\.id) }
    // The pinned working thread leads the working threads; it is not lifted above the threads that need
    // the owner or have finished.
    #expect(
      ids() == [
        "card-asks", "card-failed", "gap-cards", "row-unread", "gap-working", "row-pinned", "row-busy",
        "gap-quiet", "row-quiet", "row-copy", "row-loose",
      ])

    // The connection filter narrows every section.
    model.connectionFilter = "c2"
    #expect(ids() == ["row-busy", "gap-quiet", "row-copy"])
  }

  /// A tiny mark (the tab strip's) is drawn in an 8 pt box, a regular one in 12, in every state (quiet
  /// keeps its empty box). Measured on the drawn mark.
  @Test func tinyRowsDrawEightPointMarks() {
    for state in ThreadState.allCases {
      let tiny = NSHostingView(rootView: ThreadMark(state: state, animated: false, tiny: true)).fittingSize
      #expect(tiny == CGSize(width: 8, height: 8), "\(state)")
      let regular = NSHostingView(rootView: ThreadMark(state: state, animated: false)).fittingSize
      #expect(regular == CGSize(width: 12, height: 12), "\(state)")
    }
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
      SidebarRow.accessibilityLabel(model: model, thread: asks)
        == "\(asks.title), Needs your reply, \(model.reasonLine(for: asks)), \(label)")
    var pinned = asks
    pinned.pinned = true
    #expect(SidebarRow.accessibilityLabel(model: model, thread: pinned).hasPrefix("Pinned, \(asks.title), "))
    var untitled = asks
    untitled.title = ""
    #expect(SidebarRow.accessibilityLabel(model: model, thread: untitled).hasPrefix("Untitled, "))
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
