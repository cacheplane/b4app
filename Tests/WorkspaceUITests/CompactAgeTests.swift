import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite struct CompactAgeTests {
  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  private func age(_ seconds: TimeInterval) -> String {
    CompactAge.text(since: t0, now: t0.addingTimeInterval(seconds))
  }

  @Test func underAMinuteIsNow() {
    #expect(age(59) == "now")
    #expect(age(0) == "now")
    #expect(age(-30) == "now")
  }

  @Test func minutesHoursDaysWeeks() {
    let hour: TimeInterval = 3_600
    let day: TimeInterval = 86_400
    let cases: [(TimeInterval, String)] = [
      (60, "1m"), (59 * 60 + 59, "59m"), (hour, "1h"), (23 * hour + 59 * 60, "23h"),
      (day, "1d"), (6 * day + 23 * hour, "6d"), (7 * day, "1w"), (20 * day, "2w"), (400 * day, "57w"),
    ]
    for (seconds, words) in cases { #expect(age(seconds) == words, "\(seconds)") }
  }

  private func thread(
    status: TurnStatus?, outcome: TurnOutcome? = nil, pending: Int = 0, approvals: Int = 0,
    read: Bool = false, activityAt: Date?
  ) -> ConversationThread {
    // Created a day before its activity, so a row shows which of the two times it reads.
    var t = ConversationThread(
      id: "t", connectionId: "c", nativeThreadId: "n",
      createdAt: Timestamp.string(from: t0.addingTimeInterval(-86_400)))
    if let activityAt {
      t.activity = ThreadActivity(
        latestTurnId: status == nil ? nil : "turn", latestTurnStatus: status, latestTurnOutcome: outcome,
        pendingRequests: pending, pendingApprovals: approvals,
        lastActivityAt: Timestamp.string(from: activityAt))
    }
    if read { t.readTurnId = "turn" }
    return t
  }

  @Test func aWorkingRowShowsNoTime() {
    let working = thread(status: .running, activityAt: t0)
    #expect(SidebarTime.text(for: working, now: t0.addingTimeInterval(600)) == nil)
  }

  @Test func everyOtherRowShowsTheAgeOfItsLastActivity() {
    let now = t0.addingTimeInterval(2 * 3_600)
    let threads = [
      thread(status: .running, pending: 1, approvals: 1, activityAt: t0),
      thread(status: .waitingForUser, pending: 1, activityAt: t0),
      thread(status: .terminal, outcome: .failed, activityAt: t0),
      thread(status: .terminal, outcome: .completed, activityAt: t0),
      thread(status: .terminal, outcome: .completed, read: true, activityAt: t0),
    ]
    for thread in threads {
      #expect(SidebarTime.text(for: thread, now: now) == "2h", "\(Attention.state(of: thread))")
    }
  }

  @Test func aThreadWithoutActivityUsesItsCreation() {
    let bare = thread(status: nil, activityAt: nil)
    #expect(SidebarTime.text(for: bare, now: t0.addingTimeInterval(3 * 86_400)) == "4d")
  }
}
