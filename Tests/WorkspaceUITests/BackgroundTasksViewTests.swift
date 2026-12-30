import Foundation
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

private typealias F = BackgroundTaskFixture

@Suite struct BackgroundTasksContentTests {
  @Test func runningComesFirstThenEndedNewestFirst() {
    let failed = F.task(
      "failed", status: "failed", startedAt: PhoneFixture.at(1), endedAt: PhoneFixture.at(30))
    let running = F.task("running", startedAt: PhoneFixture.at(10))
    let stopping = F.task("stopping", status: "stopping", startedAt: PhoneFixture.at(5))
    let completed = F.task(
      "completed", status: "completed", startedAt: PhoneFixture.at(2), endedAt: PhoneFixture.at(60))
    let sections = BackgroundTasksContent.sections([failed, running, stopping, completed])
    #expect(sections.running.map(\.id) == ["stopping", "running"])
    #expect(sections.ended.map(\.id) == ["completed", "failed"])
  }

  @Test func theHeaderCountsOpenRows() {
    #expect(BackgroundTasksContent.header(running: 2) == "Background · 2 running")
    #expect(BackgroundTasksContent.header(running: 0) == "Background")
    #expect(BackgroundTasksContent.detail(running: 0) == nil)
    #expect(BackgroundTasksContent.detail(running: 2) == "2 running")
  }

  @Test func theStopAllQuestionAgrees() {
    #expect(BackgroundTasksContent.stopAllTitle(count: 2) == "Stop 2 background tasks?")
    #expect(BackgroundTasksContent.stopAllTitle(count: 1) == "Stop 1 background task?")
  }

  @Test func theSubtitleNamesTheThread() {
    #expect(
      BackgroundTasksContent.subtitle(threadTitle: "Fix the login redirect", running: 2)
        == "Fix the login redirect · 2 running")
    #expect(BackgroundTasksContent.subtitle(threadTitle: "", running: 0) == "Untitled")
  }

  @Test func aFailureWinsTheBadge() {
    #expect(TaskBadge.of(runningTasks: 2, failedTasks: 1) == .failed)
    #expect(TaskBadge.of(runningTasks: 2, failedTasks: 0) == .running(2))
    #expect(TaskBadge.of(runningTasks: 0, failedTasks: 0) == .plain)
  }
}

@Suite struct BackgroundPageLayoutTests {
  @Test func thePageIsTwoColumnsUntilAccessibilitySizes() {
    #expect(BackgroundPageLayout.columns(for: .large) == 2)
    #expect(BackgroundPageLayout.columns(for: .xxxLarge) == 2)
    #expect(BackgroundPageLayout.columns(for: .accessibility1) == 1)
    #expect(BackgroundPageLayout.columns(for: .accessibility5) == 1)
  }
}

#if os(macOS)
  import AppKit
  import SwiftUI

  @Suite(.serialized) @MainActor struct BackgroundTasksViewTests {
    private func failing(_ count: Int) -> ConversationThread {
      var thread = PhoneFixture.thread()
      thread.activity?.failedTasks = count
      return thread
    }

    private func open(
      tasks: [WorkspaceProtocol.BackgroundTask], failed: Int = 0
    ) async throws -> (
      WorkspaceModel, ScriptedTransport
    ) {
      let thread = failing(failed)
      let transport = PhoneFixture.transport(threads: [thread])
      transport.setRead(
        ThreadRead.Result(thread: thread, turns: [], items: [], requests: [], backgroundTasks: tasks))
      let model = try await PhoneFixture.model(transport, clock: TestClock())
      return (model, transport)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView { return scroll }
      for subview in view.subviews { if let found = scrollView(in: subview) { return found } }
      return nil
    }

    /// The scrolled document's height for `tasks` at the default panel width, with the grid's columns
    /// adaptive (nil) or forced. Two rows of square tiles are as tall as the content is wide, so a scroll
    /// bar that takes 17 pt of the width takes 17 pt of the height. AppKit can change the style it prefers
    /// for the whole process between two measurements (when a pointing device comes or goes), so each
    /// one sets its own, and lays out and reads with no `await` between.
    private func documentHeight(
      tasks: [WorkspaceProtocol.BackgroundTask], columns: Int?, scrollers: NSScroller.Style
    ) async throws
      -> CGFloat
    {
      let (model, _) = try await open(tasks: tasks)
      let window = SnapshotWindow(
        rootView: BackgroundTasksView(
          model: model, thread: model.detail?.thread, isOnScreen: false, columns: columns
        )
        .frame(width: 300, height: 200),
        size: CGSize(width: 300, height: 200))
      defer { window.window.close() }
      window.host.layoutSubtreeIfNeeded()
      let scroll = try #require(Self.scrollView(in: window.host))
      // Legacy is what a Mac set to always show scroll bars draws: the scroller takes width.
      scroll.scrollerStyle = scrollers
      scroll.autohidesScrollers = scrollers == .overlay
      scroll.hasVerticalScroller = true
      scroll.tile()
      window.host.layoutSubtreeIfNeeded()
      let width = scroll.contentView.bounds.width
      #expect(scrollers == .legacy ? width < 300 : width == 300)
      let height = scroll.documentView?.frame.height ?? 0
      await model.disconnect()
      return height
    }

    @Test func theGridIsTwoColumnsAtTheDefaultPanelWidth() async throws {
      // 300 - 2 * 12 = 276 holds two 128 pt minimum tiles and an 8 pt gap, not three. Measured against
      // the same view with its columns forced, under the same scroll bars, so the scroll metrics cancel out.
      let tasks = (1...3).map { F.task("r\($0)", startedAt: PhoneFixture.at(Double($0))) }
      for scrollers in [NSScroller.Style.overlay, .legacy] {
        let adaptive = try await documentHeight(tasks: tasks, columns: nil, scrollers: scrollers)
        let two = try await documentHeight(tasks: tasks, columns: 2, scrollers: scrollers)
        let one = try await documentHeight(tasks: tasks, columns: 1, scrollers: scrollers)
        #expect(abs(adaptive - two) <= 1)
        #expect(one > two + 50)
      }
    }

    @Test func theColumnsAreHowMany128PointTilesTheWidthHolds() {
      #expect(BackgroundTasksContent.columns(width: 276) == 2)  // the 300 pt panel inside 12 pt margins
      #expect(BackgroundTasksContent.columns(width: 236) == 1)  // the 260 pt panel
      #expect(BackgroundTasksContent.columns(width: 264) == 2)
      #expect(BackgroundTasksContent.columns(width: 263) == 1)
      #expect(BackgroundTasksContent.columns(width: 396) == 2)  // the 420 pt panel
      #expect(BackgroundTasksContent.columns(width: 400) == 3)
      #expect(BackgroundTasksContent.columns(width: 0) == 1)
    }

    @Test func twoFixedColumnsInside16ptMargins() async throws {
      let tasks = (1...4).map { F.task("r\($0)", startedAt: PhoneFixture.at(Double($0))) }
      let (model, _) = try await open(tasks: tasks)
      let window = SnapshotWindow(
        rootView: BackgroundTasksView(
          model: model, thread: model.detail?.thread, isOnScreen: false, columns: 2, margin: 16
        )
        .frame(width: 402, height: 300),
        size: CGSize(width: 402, height: 300))
      defer { window.window.close() }
      window.host.layoutSubtreeIfNeeded()
      let scroll = try #require(Self.scrollView(in: window.host))
      let height = scroll.documentView?.frame.height ?? 0
      // The host (300) is shorter than the content, so the document is its content: two rows of two square
      // tiles 8 pt apart between 16 pt margins, (402 - 32 - 8) / 2 = 181 a side with overlay scroll bars. A Mac
      // set to always show scroll bars (CI's runner) gives the bar some of the 402, so the side is measured
      // from the width the content gets. (A scroll view's own `sizeThatFits` is its least height, so the
      // document's height is the measure.)
      let width = scroll.contentView.bounds.width
      #expect(width > 402 - 20 && width <= 402)
      let side = (width - 32 - 8) / 2
      #expect(abs(height - (2 * side + 8 + 32)) <= 1)
      await model.disconnect()
    }

    @Test func theEmptyStateFitsTheNarrowestPanel() async throws {
      let (model, _) = try await open(tasks: [])
      let controller = NSHostingController(
        rootView: BackgroundTasksView(model: model, thread: nil, isOnScreen: false))
      let height = controller.sizeThatFits(in: CGSize(width: 260, height: 0)).height
      #expect(height <= 600 - 52)
      await model.disconnect()
    }

    @Test func appearingOnScreenWithAFailureMarksItSeen() async throws {
      let (model, transport) = try await open(tasks: [], failed: 1)
      transport.script(
        .threadUpdate, [.result(try JSONValue(encoding: ThreadCreate.Result(thread: failing(1))))])
      let window = SnapshotWindow(
        rootView: BackgroundTasksView(model: model, thread: model.detail?.thread, isOnScreen: true)
          .frame(width: 300, height: 400),
        size: CGSize(width: 300, height: 400))
      defer { window.window.close() }
      try await waitUntil("seen") { transport.recorded(.threadUpdate).count == 1 }
      #expect(transport.recorded(.threadUpdate).first?.params["tasksSeenAt"] != nil)
      await model.disconnect()
    }

    @Test func aThreadThatIsNotTheOpenDetailMarksNothing() async throws {
      var other = PhoneFixture.thread("t2")
      other.activity?.failedTasks = 1
      let transport = PhoneFixture.transport(threads: [failing(0), other])
      transport.setRead(
        ThreadRead.Result(thread: failing(0), turns: [], items: [], requests: [], backgroundTasks: []))
      let model = try await PhoneFixture.model(transport, clock: TestClock())
      #expect(model.detail?.thread.id == "t1")
      let window = SnapshotWindow(
        rootView: BackgroundTasksView(model: model, thread: other, isOnScreen: true)
          .frame(width: 300, height: 400),
        size: CGSize(width: 300, height: 400))
      defer { window.window.close() }
      try await Task.sleep(for: .milliseconds(300))
      #expect(transport.recorded(.threadUpdate).isEmpty)
      await model.disconnect()
    }

    @Test func offScreenMarksNothing() async throws {
      let (model, transport) = try await open(tasks: [], failed: 1)
      let window = SnapshotWindow(
        rootView: BackgroundTasksView(model: model, thread: model.detail?.thread, isOnScreen: false)
          .frame(width: 300, height: 400),
        size: CGSize(width: 300, height: 400))
      defer { window.window.close() }
      try await Task.sleep(for: .milliseconds(300))
      #expect(transport.recorded(.threadUpdate).isEmpty)
      await model.disconnect()
    }
  }
#endif
