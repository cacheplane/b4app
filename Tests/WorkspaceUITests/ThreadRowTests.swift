import Foundation
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

#if os(macOS)
  import AppKit
#endif

@Suite @MainActor struct ThreadRowTests {
  @Test func quietFadesInFiveSteps() {
    #expect(QuietFade.opacity(ageInDays: 0) == 1.0)
    #expect(QuietFade.opacity(ageInDays: 0.5) == 1.0)
    #expect(QuietFade.opacity(ageInDays: 2) == 0.9)
    #expect(QuietFade.opacity(ageInDays: 5) == 0.82)
    #expect(QuietFade.opacity(ageInDays: 10) == 0.76)
    #expect(QuietFade.opacity(ageInDays: 30) == 0.72)
    // The steps change at 1, 3, 7, and 14 days.
    #expect(QuietFade.opacity(ageInDays: 1) == 0.9)
    #expect(QuietFade.opacity(ageInDays: 3) == 0.82)
    #expect(QuietFade.opacity(ageInDays: 7) == 0.76)
    #expect(QuietFade.opacity(ageInDays: 14) == 0.72)
    // A clock running behind the Mac's gives a negative age: full strength.
    #expect(QuietFade.opacity(ageInDays: -1) == 1.0)
    for days in stride(from: 0.0, through: 3650, by: 0.25) {
      #expect(QuietFade.opacity(ageInDays: days) >= 0.72)
    }
  }

  /// The Mac's hover fill is the selection's shape at 60%; selection stays full.
  @Test func hoverFillsAtSixtyPercentAndSelectionStaysFull() {
    #expect(ThreadRow.fillOpacity(selected: false, hovering: false) == 0)
    #expect(ThreadRow.fillOpacity(selected: false, hovering: true) == 0.6)
    #expect(ThreadRow.fillOpacity(selected: true, hovering: false) == 1)
    #expect(ThreadRow.fillOpacity(selected: true, hovering: true) == 1)
  }

  @Test func actLevelTitlesAreMedium() {
    for state in [ThreadState.approve, .reply, .failed] {
      #expect(ThreadRow.titleWeight(for: state) == .medium, "\(state)")
    }
    for state in [ThreadState.finished, .working, .quiet] {
      #expect(ThreadRow.titleWeight(for: state) == .regular, "\(state)")
    }
  }

  @Test func theRowSpeaksWhatItNoLongerShows() async throws {
    // The pin glyph, the runtime mark, and the reason are gone from the row; its label still says them,
    // with the state the mark draws.
    let model = try await ListFixture.model(extra: [ListFixture.approving])
    for thread in model.threads {
      var pinned = thread
      pinned.pinned = true
      let label = ThreadRow.accessibilityLabel(model: model, thread: pinned)
      let connection = try #require(model.connection(id: thread.connectionId)?.label)
      #expect(label.hasPrefix("Pinned, "), "\(thread.id)")
      #expect(label.contains(connection), "\(thread.id)")
      #expect(label.contains(model.state(of: thread).spokenLabel), "\(thread.id): \(label)")
      var unpinned = thread
      unpinned.pinned = false
      let unpinnedLabel = ThreadRow.accessibilityLabel(model: model, thread: unpinned)
      #expect(!unpinnedLabel.hasPrefix("Pinned"), "\(thread.id)")
    }
  }

  @Test func macRowMetricsAreOnTheGrid() {
    #if os(macOS)
      #expect(LLA.Metrics.threadRow == 28)
      #expect(LLA.Metrics.sidebarWidth == 240)
      #expect(LLA.Metrics.mark == 12)
      // Fill 8–232, title from 16, the mark's box 212–224: every edge on the 4 pt grid.
      for edge in [ThreadRow.fillInset, ThreadRow.contentInset, LLA.Metrics.mark] {
        #expect(edge.truncatingRemainder(dividingBy: 4) == 0)
      }
      #expect(ThreadRow.fillInset == 8)
      #expect(ThreadRow.fillInset + ThreadRow.contentInset == 16)
      #expect(LLA.Metrics.sidebarWidth - ThreadRow.fillInset - ThreadRow.contentInset == 224)
      #expect(ThreadRowMetrics.mac.height.truncatingRemainder(dividingBy: 4) == 0)
      #expect(LLA.Metrics.sidebarWidth - 2 * (ThreadRow.fillInset + ThreadRow.contentInset) == 208)
    #endif
  }

  @Test func theFullRowsLinesAddUpOnBothPlatforms() {
    let mac = ThreadRowMetrics.mac
    #expect([mac.verticalPadding, mac.titleLine, mac.lineGap, mac.statusLine] == [6, 16, 2, 14])
    #expect(mac.verticalPadding * 2 + mac.titleLine + mac.lineGap + mac.statusLine == 44)
    #expect(mac.height == 44 && mac.columnGap == 8 && mac.statusSize == 11)
    let phone = ThreadRowMetrics.phone
    #expect([phone.verticalPadding, phone.titleLine, phone.lineGap, phone.statusLine] == [9, 22, 2, 18])
    #expect(phone.verticalPadding * 2 + phone.titleLine + phone.lineGap + phone.statusLine == 60)
    #expect(phone.height == 60 && phone.columnGap == 10 && phone.statusSize == 13)
    // The accessories: a 9 pt glyph and 10.5 pt mono on the Mac, 10 and 12 on the phone, 8 pt apart.
    #expect(mac.accessoryGlyph == 9 && mac.accessoryText == 10.5 && mac.accessorySpacing == 8)
    #expect(phone.accessoryGlyph == 10 && phone.accessoryText == 12 && phone.accessorySpacing == 8)
    #expect(mac.accessoryInnerGap == 3 && phone.accessoryInnerGap == 3)
    #expect(mac.lineGap == 2 && phone.lineGap == 2)
    // Apple's 11 pt floor holds on the phone; the Mac's row is on the 2 pt grid.
    #expect(phone.statusSize >= 11 && phone.accessoryText >= 11)
    #expect(ThreadRowMetrics.current == .mac)  // this target runs on the Mac
    // The quiet rows are unchanged.
    #expect(LLA.Metrics.threadRowTiny == 20 && LLA.Metrics.threadRow == 28)
  }

  private static func thread(in state: ThreadState) -> ConversationThread {
    let id = "row-\(state)"
    switch state {
    case .approve:
      var thread = ListFixture.thread(
        id, "Approve", environment: nil, turn: "t-\(id)", status: .waitingForUser, pending: 1, at: 50)
      thread.activity?.pendingApprovals = 1
      return thread
    case .reply:
      return ListFixture.thread(
        id, "Reply", environment: nil, turn: "t-\(id)", status: .waitingForUser, pending: 1, at: 50)
    case .failed:
      return ListFixture.thread(
        id, "Failed", environment: nil, turn: "t-\(id)", status: .terminal, outcome: .failed, at: 50)
    case .finished:
      return ListFixture.thread(
        id, "Finished", environment: nil, turn: "t-\(id)", status: .terminal, outcome: .completed, at: 50)
    case .working:
      return ListFixture.thread(id, "Working", environment: nil, turn: "t-\(id)", status: .running, at: 50)
    case .quiet:
      return ListFixture.thread(
        id, "Quiet", environment: nil, turn: "t-\(id)", status: .terminal, outcome: .completed,
        read: "t-\(id)", at: 50)
    }
  }

  @Test func everyStateButQuietIsFullSize() {
    for state in ThreadState.allCases {
      let thread = Self.thread(in: state)
      #expect(Attention.state(of: thread) == state)
      #expect(ThreadRowSize.of(thread, selection: nil) == (state == .quiet ? .quiet : .full), "\(state)")
    }
  }

  @Test func aHeldSelectedThreadKeepsItsSize() {
    let read = Self.thread(in: .quiet)
    let held = ListLayout.Selection(threadId: read.id, held: .finished)
    #expect(ThreadRowSize.of(read, selection: held) == .full)
    // Selected with no hold, or another thread selected: quiet.
    #expect(ThreadRowSize.of(read, selection: ListLayout.Selection(threadId: read.id, held: nil)) == .quiet)
    #expect(
      ThreadRowSize.of(read, selection: ListLayout.Selection(threadId: "other", held: .approve)) == .quiet)
  }

  @Test func theModelSizesARowByItsSelection() async throws {
    let model = try await ListFixture.model()
    let quiet = try #require(model.threads.first { $0.id == "quiet" })
    let unread = try #require(model.threads.first { $0.id == "unread" })
    #expect(model.rowSize(for: quiet) == .quiet)
    #expect(model.rowSize(for: unread) == .full)
  }

  #if os(macOS)
    /// The content's fitting height at the Mac's line width, x 16 to 224.
    private static func height(_ content: ThreadRowContent) -> CGFloat {
      let host = NSHostingView(rootView: content.frame(width: 208))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height
    }

    @Test func aFullRowIsFortyFourPointsWhateverItHolds() {
      let long = String(repeating: "Approve the hub migration and rerun the retention suite ", count: 4)
      let marks = [
        ThreadAccessory(
          id: "a", priority: 2, symbol: "play.fill", text: "2", tint: .running, spokenLabel: "a"),
        ThreadAccessory(
          id: "b", priority: 1, symbol: "play.fill", text: "failed", tint: .danger, spokenLabel: "b"),
      ]
      for state in ThreadState.allCases {
        #expect(
          Self.height(ThreadRowContent(title: "Short", state: state, size: .full, status: "Read")) == 44)
      }
      #expect(
        Self.height(
          ThreadRowContent(title: long, state: .reply, size: .full, status: RelayCopy.offlineTurn + long))
          == 44)
      #expect(
        Self.height(
          ThreadRowContent(title: long, state: .working, size: .full, status: long, accessories: marks)) == 44
      )
      #expect(Self.height(ThreadRowContent(title: "Short", state: .finished, size: .full, status: "")) == 44)
    }

    @Test func aQuietRowIsOneLine() {
      #expect(Self.height(ThreadRowContent(title: "Quiet", state: .quiet, size: .quiet, tiny: true)) == 20)
      #expect(Self.height(ThreadRowContent(title: "Quiet", state: .quiet, size: .quiet)) == 28)
    }

    @Test func theRowSpeaksItsAccessoriesAfterTheReason() async throws {
      let model = try await ListFixture.model()
      let asks = try #require(model.threads.first { $0.id == "asks" })
      let connection = try #require(model.connection(id: asks.connectionId)?.label)
      let marks = [
        ThreadAccessory(
          id: "low", priority: 1, symbol: "play.fill", text: "1", tint: .muted,
          spokenLabel: "1 queued message"),
        ThreadAccessory(
          id: "high", priority: 9, symbol: "play.fill", text: "2", tint: .running,
          spokenLabel: "2 background tasks running"),
      ]
      #expect(
        ThreadRow.accessibilityLabel(model: model, thread: asks, accessories: marks)
          == "\(asks.title), Needs your reply, \(model.reasonLine(for: asks)), "
          + "2 background tasks running, 1 queued message, \(connection)")
      // None: the label is what it was.
      #expect(
        ThreadRow.accessibilityLabel(model: model, thread: asks, accessories: [])
          == ThreadRow.accessibilityLabel(model: model, thread: asks))
    }
  #endif
}

/// The row's task marker: one accessory by `TaskBadge`, a full-size row, and what VoiceOver says.
@Suite @MainActor struct ThreadRowTaskTests {
  private func thread(running: Int = 0, failed: Int = 0, quiet: Bool = true) -> ConversationThread {
    var thread = ConversationThread(
      id: "t", connectionId: "c1", nativeThreadId: "n", title: "T", createdAt: "2026-12-01T00:00:00Z",
      updatedAt: "2026-12-01T00:00:00Z", readTurnId: quiet ? "u" : nil,
      activity: ThreadActivity(
        latestTurnId: "u", latestTurnStatus: .terminal, latestTurnOutcome: .completed,
        runningTasks: running, failedTasks: failed, lastActivityAt: "2026-12-01T00:00:00Z"))
    thread.activity?.runningTasks = running
    return thread
  }

  private func model() async throws -> WorkspaceModel { try await ListFixture.model() }

  @Test func runningTasksAreOneAccessoryWithTheCount() async throws {
    let marks = try await model().accessories(for: thread(running: 2))
    #expect(
      marks == [
        ThreadAccessory(
          id: "tasks", priority: 100, symbol: "play.fill", text: "2", tint: .running,
          spokenLabel: "2 background tasks running")
      ])
  }

  @Test func oneRunningTaskIsSingular() async throws {
    let marks = try await model().accessories(for: thread(running: 1))
    #expect(marks.first?.spokenLabel == "1 background task running")
  }

  @Test func aFailedTaskReplacesTheCount() async throws {
    let marks = try await model().accessories(for: thread(running: 2, failed: 1))
    #expect(marks.count == 1)
    #expect(marks.first?.id == "tasks")
    #expect(marks.first?.text == "failed")
    #expect(marks.first?.tint == .danger)
    #expect(marks.first?.spokenLabel == "a background task failed")
  }

  @Test func noTasksNoAccessory() async throws {
    let model = try await model()
    #expect(model.accessories(for: thread()).isEmpty)
    var bare = thread()
    bare.activity = nil
    #expect(model.accessories(for: bare).isEmpty)
  }

  @Test func aQuietThreadWithATaskIsFullSize() {
    #expect(ThreadRowSize.of(thread(), selection: nil) == .quiet)
    #expect(ThreadRowSize.of(thread(running: 1), selection: nil) == .full)
    #expect(ThreadRowSize.of(thread(failed: 1), selection: nil) == .full)
  }

  @Test func theRowSpeaksItsTasks() async throws {
    let model = try await model()
    let running = ThreadRow.accessibilityLabel(model: model, thread: thread(running: 2))
    #expect(running.components(separatedBy: "2 background tasks running").count == 2)
    let failed = ThreadRow.accessibilityLabel(model: model, thread: thread(running: 2, failed: 1))
    #expect(failed.contains("a background task failed"))
    #expect(!failed.contains("running"))
  }
}
