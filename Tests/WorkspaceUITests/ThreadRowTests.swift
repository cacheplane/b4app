import Foundation
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite @MainActor struct ThreadRowTests {
  /// The Mac's hover fill is the selection's shape at 60%; selection stays full.
  @Test func hoverFillsAtSixtyPercentAndSelectionStaysFull() {
    #expect(SidebarRow.fillOpacity(selected: false, hovering: false) == 0)
    #expect(SidebarRow.fillOpacity(selected: false, hovering: true) == 0.6)
    #expect(SidebarRow.fillOpacity(selected: true, hovering: false) == 1)
    #expect(SidebarRow.fillOpacity(selected: true, hovering: true) == 1)
  }

  @Test func theRowSpeaksWhatItNoLongerShows() async throws {
    // The pin glyph, the runtime mark, and the reason are gone from the row; its label still says them,
    // with the state the mark draws.
    let model = try await ListFixture.model(extra: [ListFixture.approving])
    for thread in model.threads {
      var pinned = thread
      pinned.pinned = true
      let label = SidebarRow.accessibilityLabel(model: model, thread: pinned)
      let connection = try #require(model.connection(id: thread.connectionId)?.label)
      #expect(label.hasPrefix("Pinned, "), "\(thread.id)")
      #expect(label.contains(connection), "\(thread.id)")
      #expect(label.contains(model.state(of: thread).spokenLabel), "\(thread.id): \(label)")
      var unpinned = thread
      unpinned.pinned = false
      let unpinnedLabel = SidebarRow.accessibilityLabel(model: model, thread: unpinned)
      #expect(!unpinnedLabel.hasPrefix("Pinned"), "\(thread.id)")
    }
  }

  #if os(macOS)
    /// The fill spans x 4–236 of the 240 pt column, and what is in it x 12–228, on the sidebar's margins.
    @Test func macRowInsetsAreOnTheGrid() {
      #expect(LLA.Metrics.sidebarWidth == 240)
      #expect(LLA.Metrics.mark == 12)
      #expect(SidebarRow.sidebarPadding == 12)
      #expect(SidebarMetrics.mac.fillPadding == -8)
      #expect(SidebarMetrics.mac.cardInset == 0)
      #expect(SidebarRow.contentInset == 8)
    }
  #endif

  /// The accessories: a 9 pt glyph and 10.5 pt mono on the Mac, 10 and 12 on the phone, 3 pt between the
  /// two and 8 pt between accessories.
  @Test func theAccessoriesNumbers() {
    let mac = ThreadAccessoryMetrics.mac
    let phone = ThreadAccessoryMetrics.phone
    #expect(mac.glyph == 9 && mac.text == 10.5 && mac.innerGap == 3 && mac.spacing == 8)
    #expect(phone.glyph == 10 && phone.text == 12 && phone.innerGap == 3 && phone.spacing == 8)
    #expect(mac.style == .caption2 && phone.style == .caption)
    // Apple's 11 pt floor holds on the phone.
    #expect(phone.text >= 11)
    #expect(ThreadAccessoryMetrics.current == .mac)  // this target runs on the Mac
  }

  @Test func theRowSpeaksItsAccessoriesAfterTheReason() async throws {
    let model = try await ListFixture.model()
    let asks = try #require(model.threads.first { $0.id == "asks" })
    let connection = try #require(model.connection(id: asks.connectionId)?.label)
    let marks = [
      ThreadAccessory(
        id: "low", priority: 1, symbol: .backgroundTasksAccessory, text: "1", tint: .muted,
        spokenLabel: "1 queued message"),
      ThreadAccessory(
        id: "high", priority: 9, symbol: .backgroundTasksAccessory, text: "2", tint: .running,
        spokenLabel: "2 background tasks running"),
    ]
    #expect(
      SidebarRow.accessibilityLabel(model: model, thread: asks, accessories: marks)
        == "\(asks.title), Needs your reply, \(model.reasonLine(for: asks)), "
        + "2 background tasks running, 1 queued message, \(connection)")
    // None: the label is what it was.
    #expect(
      SidebarRow.accessibilityLabel(model: model, thread: asks, accessories: [])
        == SidebarRow.accessibilityLabel(model: model, thread: asks))
  }
}

/// The row's task marker: one accessory by `TaskBadge`, and what VoiceOver says.
@Suite @MainActor struct ThreadRowTaskTests {
  private func thread(running: Int = 0, failed: Int = 0, quiet: Bool = true) -> ConversationThread {
    ConversationThread(
      id: "t", connectionId: "c1", nativeThreadId: "n", title: "T", createdAt: "2026-12-01T00:00:00Z",
      updatedAt: "2026-12-01T00:00:00Z", readTurnId: quiet ? "u" : nil,
      activity: ThreadActivity(
        latestTurnId: "u", latestTurnStatus: .terminal, latestTurnOutcome: .completed,
        runningTasks: running, failedTasks: failed, lastActivityAt: "2026-12-01T00:00:00Z"))
  }

  private func model() async throws -> WorkspaceModel { try await ListFixture.model() }

  @Test func runningTasksAreOneAccessoryWithTheCount() async throws {
    let marks = try await model().accessories(for: thread(running: 2))
    #expect(
      marks == [
        ThreadAccessory(
          id: "tasks", priority: 100, symbol: .backgroundTasksAccessory, text: "2", tint: .running,
          spokenLabel: "2 background tasks running")
      ])
  }

  @Test func oneRunningTaskIsSingular() async throws {
    let marks = try await model().accessories(for: thread(running: 1))
    #expect(marks.first?.spokenLabel == "1 background task running")
  }

  /// The glyph alone, in danger: no word is drawn, and VoiceOver still says it.
  @Test func aFailedTaskReplacesTheCount() async throws {
    let marks = try await model().accessories(for: thread(running: 2, failed: 1))
    #expect(marks.count == 1)
    #expect(marks.first?.id == "tasks")
    #expect(marks.first?.symbol == .backgroundTasksAccessory)
    #expect(marks.first?.text == "")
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

  @Test func theRowSpeaksItsTasks() async throws {
    let model = try await model()
    let running = SidebarRow.accessibilityLabel(model: model, thread: thread(running: 2))
    #expect(running.components(separatedBy: "2 background tasks running").count == 2)
    let failed = SidebarRow.accessibilityLabel(model: model, thread: thread(running: 2, failed: 1))
    #expect(failed.contains("a background task failed"))
    #expect(!failed.contains("running"))
  }
}
