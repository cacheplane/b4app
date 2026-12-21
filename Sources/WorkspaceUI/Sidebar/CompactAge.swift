import Foundation
import WorkspaceProtocol

/// A time as a sidebar row says it: "now", then whole minutes, hours, days and weeks, each rounded down.
enum CompactAge {
  /// How long ago `since` was at `now`. A `since` a little ahead of `now` (a clock that disagrees)
  /// reads as "now".
  static func text(since: Date, now: Date) -> String {
    let seconds = Int(now.timeIntervalSince(since).rounded(.down))
    if seconds < 60 { return "now" }
    let minutes = seconds / 60
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours)h" }
    let days = hours / 24
    if days < 7 { return "\(days)d" }
    return "\(days / 7)w"
  }
}

/// The time a sidebar row shows for a thread.
enum SidebarTime {
  /// The age of the thread's last activity (its creation when it has none), or nil for a working thread,
  /// which shows no time, or when the stored time cannot be read.
  static func text(for thread: ConversationThread, now: Date) -> String? {
    if Attention.state(of: thread) == .working { return nil }
    guard let date = Timestamp.date(from: thread.activity?.lastActivityAt ?? thread.createdAt) else {
      return nil
    }
    return CompactAge.text(since: date, now: now)
  }
}
