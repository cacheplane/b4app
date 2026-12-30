import Foundation
import WorkspaceProtocol

/// When one step of an ended turn's plan ran, and for how long: from its first work to the next step's, so the
/// steps add up to the turn, thinking and all. The first begins with the turn and the last ends with it.
struct StepTimes: Equatable, Sendable {
  /// Shares of the turn, 0…1.
  struct Stretch: Equatable, Sendable {
    var from: Double
    var to: Double
  }

  var seconds: Int
  /// One for each time the agent worked on it.
  var stretches: [Stretch]
  /// Longer than every other step.
  var isLongest = false
  /// As wide as the widest clock of the turn's steps, so that all of them take one width.
  var widest = "0:00"

  /// By `TurnPlan.Step.id`; a step with no work of its own has none, and its time is with the step before it.
  /// `said`: the turn's messages drawn outside its plan, whose writing is their step's work too. Empty where a
  /// time would be a guess (`DenseTranscript.duration`), while agents still work or where one outlived the
  /// turn, where nobody knows how it ended (its line has no total either), and unless at least two steps have one.
  static func of(_ plan: TurnPlan, said: [DisplayItem] = [], turn: Turn?) -> [String: StepTimes] {
    guard let turn, turn.outcome != nil, !DenseTranscript.hasOpenWork(turn),
      let whole = DenseTranscript.duration(of: turn),
      whole > 0,
      let start = Timestamp.date(from: turn.createdAt), let end = Timestamp.date(from: turn.updatedAt)
    else { return [:] }
    let length = end.timeIntervalSince(start)
    let filed = plan.steps.flatMap { step in step.items.map { (step: step.id, item: $0) } }
    guard !filed.isEmpty, !agentOutlived(filed.map(\.item) + said) else { return [:] }
    let work = (filed + said.compactMap { item in plan.step(of: item).map { (step: $0.id, item: item) } })
      .sorted { $0.item.sequence < $1.item.sequence }
    // Where each stretch begins, in seconds from the turn's start; one stamped out of order is held in place.
    var began: [(step: String, at: Double)] = []
    for (step, item) in work where step != began.last?.step {
      guard let date = Timestamp.date(from: item.createdAt) else { return [:] }
      let at = min(max(date.timeIntervalSince(start), began.last?.at ?? 0), length)
      began.append((step, began.isEmpty ? 0 : at))
    }
    var times: [String: StepTimes] = [:]
    for (index, stretch) in began.enumerated() {
      let to = index + 1 < began.count ? began[index + 1].at : length
      // Of boundaries rounded down, as the turn's own seconds are, so that they add up to it.
      times[stretch.step, default: StepTimes(seconds: 0, stretches: [])].seconds += Int(to) - Int(stretch.at)
      times[stretch.step]?.stretches.append(Stretch(from: stretch.at / length, to: to / length))
    }
    guard times.count > 1 else { return [:] }
    let clocks = times.values.map {
      ActivityTime.clock($0.seconds).map { $0.isNumber ? "0" : String($0) }.joined()
    }
    let widest = clocks.max { $0.count < $1.count } ?? ""
    for id in times.keys { times[id]?.widest = widest }
    let most = times.values.map(\.seconds).max()
    let longest = times.filter { $0.value.seconds == most }
    if longest.count == 1, let id = longest.first?.key { times[id]?.isLongest = true }
    return times
  }

  /// Whether an agent ended after the last thing the turn began. The turn's end is moved to the last agent's
  /// and its own is not kept, so how long the last step took is not known.
  private static func agentOutlived(_ items: [DisplayItem]) -> Bool {
    guard let last = items.compactMap({ Timestamp.date(from: $0.createdAt) }).max() else { return false }
    return items.contains { item in
      DisplayItem.isBackgroundWork(item.payload)
        && (item.payload["endedAt"]?.stringValue).flatMap(Timestamp.date(from:)).map { $0 > last } == true
    }
  }
}
