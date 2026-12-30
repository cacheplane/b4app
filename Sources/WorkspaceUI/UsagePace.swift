import Foundation
import WorkspaceProtocol

/// A usage window against its clock: how much of it had gone when it was read and, where the allowance would run
/// out well before the reset at the speed so far, when. The one rule for the meters and the line by the name.
struct UsagePace: Equatable, Sendable {
  /// The share of the window that had gone when the reading was taken, 0…1.
  var gone: Double
  /// Nil unless there is something to warn of.
  var runsOutAt: Date?

  /// Before this share of the window has gone, a burst of work would read as a trend.
  static let settled = 0.2
  /// How long before the reset it has to run out, and how old the reading may be, as shares of the window.
  static let margin = 0.1
  /// How far apart the clock that took the reading and this one may be, in seconds.
  static let drift = 300.0

  /// Nil where the window's place in time is not known: no reset or length, a reset that has passed, or a
  /// reading from outside the window or from the future.
  static func of(_ window: UsageWindow, observedAt: String, blocked: Bool, now: Date) -> UsagePace? {
    guard let reset = window.resetsAt.flatMap(Timestamp.date(from:)), let minutes = window.windowMinutes,
      minutes > 0, let observed = Timestamp.date(from: observedAt)
    else { return nil }
    let length = Double(minutes) * 60
    let opened = reset.addingTimeInterval(-length)
    guard now < reset, observed >= opened, observed < reset, observed.timeIntervalSince(now) <= drift
    else { return nil }
    let elapsed = observed.timeIntervalSince(opened)
    var pace = UsagePace(gone: elapsed / length)
    let used = window.usedPercent
    guard !blocked, used > 0, used < 100, pace.gone >= settled,
      now.timeIntervalSince(observed) <= margin * length
    else { return pace }
    let runsOut = observed.addingTimeInterval(elapsed * (100 - used) / used)
    if runsOut > now, reset.timeIntervalSince(runsOut) >= margin * length { pace.runsOutAt = runsOut }
    return pace
  }

  /// "in about 50m", "in about 1h 40m", "about Wed", "about Jan 5": to 5 minutes under an hour and 10 under a day, by what it
  /// rounds to, so that 59 minutes is an hour.
  static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let minutes = date.timeIntervalSince(now) / 60
    let fives = max(Int((minutes / 5).rounded()) * 5, 5)
    if fives < 60 { return "in about \(fives)m" }
    let tens = Int((minutes / 10).rounded()) * 10
    if tens < 24 * 60 {
      return tens % 60 == 0 ? "in about \(tens / 60)h" : "in about \(tens / 60)h \(tens % 60)m"
    }
    var style = Date.FormatStyle(
      date: .omitted, time: .omitted, locale: calendar.locale ?? .current, calendar: calendar)
    style.timeZone = calendar.timeZone
    let days = calendar.dateComponents(
      [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)
    ).day
    // From a week on, a day's name is also a nearer day's, today's to begin with.
    style = (days ?? 0) < 7 ? style.weekday(.abbreviated) : style.month(.abbreviated).day()
    return "about \(date.formatted(style))"
  }

  /// What the line by the owner's name says of the connection that runs out first.
  struct Warning: Equatable, Sendable {
    var name: String
    var when: String
    var date: Date

    var full: String { "\(name) runs out \(when)" }
    /// For a sidebar too narrow for `full`.
    var short: String { name + rest }
    /// `short` after the name, which is what gives way when even that is too long.
    var rest: String { ": \(left)" }
    var left: String { when.hasPrefix("in ") ? "\(when.dropFirst(3)) left" : "until \(when)" }
  }

  static func soonest(
    _ connections: [Connection], usage: [String: ConnectionUsage], now: Date, calendar: Calendar = .current
  ) -> Warning? {
    connections.compactMap { connection -> Warning? in
      guard connection.kind == .codex || connection.kind == .claude,
        let reading = usage[connection.id]?.reading
      else { return nil }
      // Its own trouble, a refusal included, is what there is to say of it.
      let blocked = ConnectionSummary.isBlocked(reading, now: now)
      guard ConnectionSummary.reason(connection, blocked: blocked) == nil else { return nil }
      let date = [reading.fiveHour, reading.weekly].compactMap { window in
        window.flatMap { of($0, observedAt: reading.observedAt, blocked: false, now: now)?.runsOutAt }
      }.min()
      return date.map {
        Warning(name: connection.label, when: when($0, now: now, calendar: calendar), date: $0)
      }
    }
    .min { $0.date < $1.date }
  }
}
