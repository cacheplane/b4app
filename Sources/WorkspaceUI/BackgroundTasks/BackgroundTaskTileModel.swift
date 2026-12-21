import Foundation
import WorkspaceProtocol

/// What one background task's tile says: its mark, Stop control, words and clock. A pure value; the tile
/// view draws it.
struct BackgroundTaskTileModel: Equatable {
  enum Mark: Equatable { case running, stopping, danger, finished, stopped }
  enum StopControl: Equatable { case button, spinner, hidden }

  let mark: Mark
  let stop: StopControl
  let command: String
  let caption: String?
  let url: URL?
  let urlText: String?
  let outcome: String?
  let outcomeIsDanger: Bool

  private let startedAt: String
  private let endedAt: String?
  private let exitCode: Int?
  private let isOpen: Bool
  private let isStopping: Bool

  init(task: BackgroundTask) {
    switch task.state {
    case .running: (mark, stop, outcome) = (.running, .button, nil)
    case .stopping: (mark, stop, outcome) = (.stopping, .spinner, nil)
    case .failed: (mark, stop, outcome) = (.danger, .hidden, "Failed")
    case .lost: (mark, stop, outcome) = (.danger, .hidden, "Lost")
    case .completed: (mark, stop, outcome) = (.finished, .hidden, "Completed")
    case .stopped: (mark, stop, outcome) = (.stopped, .hidden, "Stopped")
    }
    outcomeIsDanger = mark == .danger
    isOpen = task.isOpen
    isStopping = task.state == .stopping
    // The protocol's accessors read only version-1 details, so another version draws the title only.
    let command = task.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.command = !command.isEmpty ? command : (title.isEmpty ? "Background task" : title)
    caption = task.isMonitor ? "Monitor" : nil
    let web = Self.webURL(task.url)
    url = web?.url
    urlText = web?.text
    startedAt = task.startedAt
    endedAt = task.endedAt
    exitCode = task.exitCode
  }

  /// `m:ss` under an hour, `h:mm:ss` after; nil once the task has ended.
  func time(now: Date) -> String? {
    isOpen ? ActivityTime.clock(ActivityTime.seconds(since: startedAt, now: now)) : nil
  }

  /// "exit 1 · 3 min. ago", or "3 min. ago" without an exit code; nil while the task is open.
  func endedLine(now: Date) -> String? {
    let parts = endedParts(now: now)
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// The ended line's parts, the exit code then the time; none while the task is open. A tile too
  /// narrow for the line draws each part on its own line, so the time is never cut.
  func endedParts(now: Date) -> [String] {
    guard !isOpen else { return [] }
    return [exitCode.map { "exit \($0)" }, Self.relative(endedAt, now: now)]
      .compactMap { $0 }.filter { !$0.isEmpty }
  }

  /// The most of the command a spoken label reads; a longer one ends in "…".
  static let spokenCommandLimit = 200

  func spokenLabel(now: Date) -> String {
    let spoken =
      command.count > Self.spokenCommandLimit
      ? String(command.prefix(Self.spokenCommandLimit)) + "\u{2026}" : command
    var parts = [spoken]
    if isStopping {
      parts.append("stopping")
    } else if isOpen {
      let seconds = ActivityTime.seconds(since: startedAt, now: now)
      parts.append("running for " + ActivityTime.words(seconds >= 60 ? seconds / 60 * 60 : seconds))
    } else if let outcome {
      parts.append(outcome.lowercased())
      if let exitCode { parts.append("exit code \(exitCode)") }
      let when = Self.relative(endedAt, now: now)
      if !when.isEmpty { parts.append("ended \(when)") }
    }
    if isOpen, let url, let host = url.host() {
      parts.append(url.port.map { "\(host) \($0)" } ?? host)
    }
    return parts.joined(separator: ", ")
  }

  /// "3 min. ago", or "just now" inside the last minute. The reply's time comes from the Mac's clock,
  /// which can run a little ahead of the phone's, and the formatter then said "in 0 sec.".
  static func relative(_ timestamp: String?, now: Date) -> String {
    guard let timestamp, let date = Self.date(from: timestamp) else { return "" }
    if now.timeIntervalSince(date) < 60 { return "just now" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    return formatter.localizedString(for: date, relativeTo: now)
  }

  private static func date(from timestamp: String) -> Date? {
    if let date = Timestamp.date(from: timestamp) { return date }
    return ISO8601DateFormatter().date(from: timestamp)
  }

  /// Only http and https, by its own test rather than `LinkPolicy.opens`: the policy also allows
  /// `mailto`, and a tile's URL is a page the task serves, never an address to write to.
  private static func webURL(_ text: String?) -> (url: URL, text: String)? {
    guard let text, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty
    else { return nil }
    var shown = url.port.map { "\(host):\($0)" } ?? host
    let path = url.path(percentEncoded: false)
    if !path.isEmpty, path != "/" { shown += path }
    return (url, shown)
  }
}
