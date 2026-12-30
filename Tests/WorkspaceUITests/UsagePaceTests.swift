import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// A usage window against its clock: the mark on a meter, and the warning that it runs out before the reset.
@Suite struct UsagePaceTests {
  /// A Sunday.
  private static let now = Timestamp.date(from: "2026-11-01T18:00:00.000Z")!
  private let now = Self.now

  private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.locale = Locale(identifier: "en_US")
    return calendar
  }

  private func iso(_ minutes: Double) -> String {
    Timestamp.string(from: now.addingTimeInterval(minutes * 60))
  }

  private func window(_ used: Double, minutes: Int? = 300, resetsIn: Double?) -> UsageWindow {
    UsageWindow(usedPercent: used, windowMinutes: minutes, resetsAt: resetsIn.map(iso))
  }

  private func pace(_ window: UsageWindow, read: Double = 0, blocked: Bool = false) -> UsagePace? {
    UsagePace.of(window, observedAt: iso(read), blocked: blocked, now: now)
  }

  @Test func theDesignsExample() throws {
    let pace = try #require(self.pace(window(62, resetsIn: 134)))
    #expect(abs(pace.gone - 166.0 / 300) < 0.001)
    #expect(UsagePace.when(try #require(pace.runsOutAt), now: now, calendar: utc) == "in about 1h 40m")
  }

  @Test(arguments: [
    (59.0, "in about 1h"), (52, "in about 50m"), (3, "in about 5m"), (102, "in about 1h 40m"),
    (120, "in about 2h"), (1436, "about Mon"),
    // Now is a Sunday evening: next Saturday has a name of its own, and next Sunday does not.
    (8640, "about Sat"), (9072, "about Nov 8"), (9936, "about Nov 8"),
  ])
  func whenIsRounded(minutes: Double, words: String) {
    #expect(UsagePace.when(now.addingTimeInterval(minutes * 60), now: now, calendar: utc) == words)
  }

  /// Each limit, just inside it and just outside, for a 5-hour window and a weekly one.
  @Test(arguments: [300, 10080]) func atEachLimit(minutes: Int) {
    let length = Double(minutes)
    func warns(used: Double, gone: Double, age: Double = 0) -> Bool {
      // The reading was `age` ago, when `gone` of the window had passed.
      let window = self.window(used, minutes: minutes, resetsIn: length * (1 - gone - age))
      return pace(window, read: -length * age)?.runsOutAt != nil
    }
    // A fifth of the window has gone.
    #expect(warns(used: 60, gone: 0.21) && !warns(used: 60, gone: 0.19))
    // It runs out a tenth of the window before the reset: half gone, 0.5 / used is where it ends.
    #expect(warns(used: 56, gone: 0.5) && !warns(used: 55, gone: 0.5))
    // The reading is a tenth of the window old at most.
    #expect(warns(used: 60, gone: 0.5, age: 0.09) && !warns(used: 60, gone: 0.5, age: 0.11))
  }

  @Test func aMarkWithoutWords() throws {
    for used in [0, 40, 100, 120] as [Double] {
      let pace = try #require(self.pace(window(used, resetsIn: 134)), "\(used)")
      #expect(pace.runsOutAt == nil && pace.gone > 0.5, "\(used)")
    }
    let refused = try #require(self.pace(window(80, resetsIn: 134), blocked: true))
    #expect(refused.runsOutAt == nil)
    // What was to come has passed: 97% used, which left five minutes, read 20 minutes ago.
    let past = try #require(self.pace(window(97, resetsIn: 114), read: -20))
    #expect(past.runsOutAt == nil && abs(past.gone - 166.0 / 300) < 0.001)
  }

  @Test func nothingWithoutAPlaceInTime() {
    #expect(pace(window(62, resetsIn: nil)) == nil)
    #expect(pace(window(62, minutes: nil, resetsIn: 134)) == nil)
    #expect(pace(window(62, minutes: 0, resetsIn: 134)) == nil)
    // It has reset since.
    #expect(pace(window(62, resetsIn: -1), read: -30) == nil)
    #expect(pace(window(62, resetsIn: 0), read: -30) == nil)
    // A clock that is wrong: read before the window opened, and after it closed.
    #expect(pace(window(62, resetsIn: 134), read: -170) == nil)
    #expect(pace(window(62, resetsIn: 134), read: 140) == nil)
    #expect(UsagePace.of(window(62, resetsIn: 134), observedAt: "soon", blocked: false, now: now) == nil)
    #expect(
      UsagePace.of(
        UsageWindow(usedPercent: 62, windowMinutes: 300, resetsAt: "later"), observedAt: iso(0),
        blocked: false,
        now: now) == nil)
  }

  /// A clock an hour behind the Mac that took the reading would put the end an hour late.
  @Test func aReadingFromTheFutureSaysNothing() {
    #expect(pace(window(90, resetsIn: 134), read: 60) == nil)
    #expect(pace(window(90, resetsIn: 134), read: 6) == nil)
  }

  /// Its own trouble is what the owner needs to hear of, and it hides no other connection's warning.
  @Test(arguments: [
    (ConnectionStatus.offline, AuthStatus.authenticated), (.error, .authenticated),
    (.incompatible, .authenticated), (.ready, .required), (.ready, .error),
  ])
  func aConnectionInTroubleWarnsOfNothing(status: ConnectionStatus, auth: AuthStatus) {
    var codex = connection("codex", .codex, "Codex")
    codex.status = status
    codex.authStatus = auth
    let claude = connection("claude", .claude, "Claude Code")
    func usage(_ id: String, _ used: Double) -> ConnectionUsage {
      ConnectionUsage(
        connectionId: id, reading: UsageReading(fiveHour: window(used, resetsIn: 134), observedAt: iso(0)))
    }
    let all = ["codex": usage("codex", 80), "claude": usage("claude", 62)]
    #expect(UsagePace.soonest([codex], usage: all, now: now, calendar: utc) == nil)
    #expect(UsagePace.soonest([codex, claude], usage: all, now: now, calendar: utc)?.name == "Claude Code")
  }

  @Test func aClockAMinuteBehindIsFresh() {
    #expect(pace(window(62, resetsIn: 134), read: 1)?.runsOutAt != nil)
  }

  private func connection(_ id: String, _ kind: ConnectionKind, _ label: String) -> Connection {
    Connection(
      id: id, kind: kind, label: label, target: "", nativeScope: "owner@example.com", status: .ready,
      authStatus: .authenticated)
  }

  @Test func theSoonestConnectionWarns() throws {
    func usage(_ id: String, _ window: UsageWindow) -> ConnectionUsage {
      ConnectionUsage(connectionId: id, reading: UsageReading(fiveHour: window, observedAt: iso(0)))
    }
    let connections = [
      connection("codex", .codex, "Codex"), connection("claude", .claude, "Work Claude"),
      connection("b4", .b4, "B4"),
    ]
    let all = Dictionary(
      uniqueKeysWithValues: [
        usage("codex", window(62, resetsIn: 134)), usage("claude", window(75, resetsIn: 134)),
        usage("b4", window(90, resetsIn: 134)), usage("gone", window(95, resetsIn: 134)),
      ].map { ($0.connectionId, $0) })
    let soonest = try #require(UsagePace.soonest(connections, usage: all, now: now, calendar: utc))
    #expect(soonest.full == "Work Claude runs out in about 55m")
    #expect(soonest.short == "Work Claude: about 55m left")
    let codex = try #require(UsagePace.soonest([connections[0]], usage: all, now: now, calendar: utc))
    #expect(codex.full == "Codex runs out in about 1h 40m" && codex.short == "Codex: about 1h 40m left")
    #expect(UsagePace.soonest([connections[2]], usage: all, now: now, calendar: utc) == nil)
    #expect(UsagePace.soonest(connections, usage: [:], now: now, calendar: utc) == nil)
    // A weekly window is named by its day.
    let weekly = [
      "codex": ConnectionUsage(
        connectionId: "codex",
        reading: UsageReading(weekly: window(50, minutes: 10080, resetsIn: 10080 * 0.7), observedAt: iso(0)))
    ]
    let week = try #require(UsagePace.soonest(connections, usage: weekly, now: now, calendar: utc))
    #expect(week.full == "Codex runs out about Tue" && week.short == "Codex: until about Tue")
  }
}
