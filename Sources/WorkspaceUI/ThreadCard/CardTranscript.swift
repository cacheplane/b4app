import Foundation
import WorkspaceProtocol

/// Whether the Mac's thread draws its card: in local builds, until it is whole. `B4APP_THREAD_CARD` says
/// otherwise, either way.
public enum ThreadCardSwitch {
  public static let variable = "B4APP_THREAD_CARD"

  public static func isOn(isLocal: Bool, environment: [String: String]) -> Bool {
    switch environment[variable]?.lowercased() {
    case "1", "true", "yes", "on": return true
    case "0", "false", "no", "off": return false
    default: return isLocal
    }
  }
}

/// What the transcript's lines need to know beyond their turns, in a thread whose work the card holds.
struct CardTranscript: Equatable {
  /// The connection's name.
  var agent: String
  /// The thread's last turn: only its usage limit can be the one the connection reports now.
  var latestTurn: String?
  /// When that limit ends: "4:30 PM", "Thu 9:00 AM".
  var resets: String?
  /// An ended turn the card keeps for now (`CardProblem.heldTurn`).
  var holds: String? = nil
  /// The turn whose work the card has now.
  var turn: String? = nil

  func resets(for line: TurnLine) -> String? { line.group == latestTurn ? resets : nil }

  /// When the allowance that ran out is there again; nil when that is not known, or has passed.
  static func resets(_ reading: UsageReading?, now: Date, calendar: Calendar = .current) -> String? {
    guard let reading, reading.blocked else { return nil }
    let windows = [reading.fiveHour, reading.weekly].compactMap { $0 }
    let capped = windows.filter { $0.usedPercent >= 100 }
    let dates = (capped.isEmpty ? windows : capped)
      .compactMap { $0.resetsAt.flatMap(Timestamp.date(from:)) }.filter { $0 > now }
    // Every window that ran out has to come back; with none at its cap, the first to reset is the likely one.
    guard let date = capped.isEmpty ? dates.min() : dates.max() else { return nil }
    var style = Date.FormatStyle(
      date: .omitted, time: .omitted, locale: calendar.locale ?? .current, calendar: calendar)
    style.timeZone = calendar.timeZone
    let time = date.formatted(style.hour().minute())
    if calendar.isDate(date, inSameDayAs: now) { return time }
    return "\(date.formatted(style.weekday(.abbreviated))) \(time)"
  }
}

extension CardTranscript {
  @MainActor init(_ detail: ThreadDetail, in model: WorkspaceModel) {
    let connection = detail.thread.connectionId
    let holds = CardProblem.heldTurn(in: detail, facts: model.cardFacts(detail.thread))
    self.init(
      agent: model.connection(id: connection)?.label ?? "The agent", latestTurn: detail.turns.last?.id,
      resets: Self.resets(model.usage[connection]?.reading, now: Date()),
      holds: holds, turn: WorkCard.turn(in: detail.turns, holding: holds)?.id)
  }
}

extension CardTranscript? {
  var form: DenseTranscript.Form { self == nil ? .line : .card }
}
