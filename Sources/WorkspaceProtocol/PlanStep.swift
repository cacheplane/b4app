import Foundation

/// The step of its turn's plan an item belongs to, kept with the item: a plan is one row, replaced whole on
/// each update, so which step a command ran in cannot be worked out afterwards.
///
/// An item without one ran before the plan's first step was under way, or in a turn with no plan. A reader
/// counts the first kind with the first step.
public struct PlanStep: Equatable, Sendable {
  /// Its place in the plan, counted from 0.
  public var index: Int
  public var text: String

  public init(index: Int, text: String) {
    self.index = index
    self.text = text
  }

  /// Its place in an item's payload. A view that prints a payload as it is leaves this out.
  public static let payloadKey = "planStep"

  /// On the event that brings a changed list: the native ids of the calls the agent sent in the same message
  /// as the change. They belong to the step it began, though their rows opened before it took effect.
  public static let sentTogetherKey = "sentTogether"

  public var json: JSONValue { ["index": .number(Double(index)), "text": .string(text)] }

  public init?(json: JSONValue?) {
    guard let index = json?["index"]?.numberValue.map({ Int($0) }), index >= 0,
      let text = json?["text"]?.stringValue
    else { return nil }
    self.init(index: index, text: text)
  }
}

extension TaskList {
  /// The step work belongs to: the one in progress (the last of them, when an agent has begun another before
  /// closing one) or, with none in progress, the last one that was. `previous` is the answer for the turn's
  /// list before this change; it is followed by its text when the list has moved it. Nil until a step starts.
  public func currentStep(after previous: PlanStep?) -> PlanStep? {
    func step(_ index: Int) -> PlanStep { PlanStep(index: index, text: steps[index].text) }
    if let running = steps.lastIndex(where: { $0.status == .inProgress }) { return step(running) }
    if let previous {
      if steps.indices.contains(previous.index), steps[previous.index].text == previous.text {
        return previous
      }
      if let moved = steps.firstIndex(where: { $0.text == previous.text }) { return step(moved) }
    }
    return steps.lastIndex { $0.status == .completed }.map(step)
  }
}

extension DisplayItem {
  /// The step of its turn's plan this item belongs to, as it was recorded.
  public var planStep: PlanStep? { PlanStep(json: payload[PlanStep.payloadKey]) }
}
