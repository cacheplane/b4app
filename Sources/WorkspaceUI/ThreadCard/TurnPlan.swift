import WorkspaceProtocol

/// A turn's plan as that turn worked on it: its steps, each with the work done in it (`PlanStep`). The Mac's
/// card and the line it becomes both read a turn this way.
struct TurnPlan: Equatable, Sendable {
  struct Step: Equatable, Sendable, Identifiable {
    /// By its text, so a step keeps its row when the agent moves it.
    var id: String
    /// Its place in the agent's own list, from 0.
    var index: Int
    var text: String
    var mark: TaskStepMark
    /// The work and the messages of this step, in the order they came.
    var items: [DisplayItem]
  }

  var steps: [Step]
  /// The work, when nothing files any of it under a step: a turn from before the step was recorded, or one
  /// whose work came before any step began. It is then a plain list under the plan.
  var loose: [DisplayItem]

  var done: Int { steps.count { $0.mark == .done } }

  /// `items`: the turn's own (no sub-agent's), settled, in order; whatever is drawn elsewhere left out.
  /// `earlier`: the list an earlier turn left. Claude Code keeps one list for a session, so a step that was
  /// already done there, with nothing of this turn filed under it, is not this turn's. Nil without a plan.
  static func of(group: String, items: [DisplayItem], earlier: TaskList?) -> TurnPlan? {
    guard
      let row = items.last(where: {
        $0.type == TaskList.itemType && $0.payload["parentNativeItemId"]?.stringValue == nil
      }), let list = TaskListDisplay(item: row)
    else { return nil }
    let work = items.filter { $0.type != TaskList.itemType }
    let places = work.map { $0.planStep.map { place(of: $0, in: list.steps) } }
    let used = Set(places.compactMap { $0 })
    let before = Set((earlier?.steps ?? []).filter { $0.status == .completed }.map(\.text))
    var seen: [String: Int] = [:]
    var steps: [Step] = []
    for (index, step) in list.steps.enumerated() {
      seen[step.text, default: 0] += 1
      if step.mark == .done, before.contains(step.text), !used.contains(index) { continue }
      let id = "plan-\(group)-\(step.text)#\(seen[step.text] ?? 1)"
      steps.append(Step(id: id, index: index, text: step.text, mark: step.mark, items: []))
    }
    guard !steps.isEmpty else { return nil }
    guard !used.isEmpty else { return TurnPlan(steps: steps, loose: work) }
    // Work from before the first step began counts with it; what comes between without a step of its own (it
    // was never recorded) stays with what came before it.
    var current = 0
    for (item, place) in zip(work, places) {
      if let place, let at = steps.firstIndex(where: { $0.index == place }) { current = at }
      steps[current].items.append(item)
    }
    return TurnPlan(steps: steps, loose: [])
  }

  /// The step an item drawn elsewhere (the reply) was written in, by the rule that files the work; nil when none
  /// was recorded, or the step is not this turn's.
  func step(of item: DisplayItem) -> Step? {
    guard let recorded = item.planStep else { return nil }
    return steps.first { $0.index == recorded.index && $0.text == recorded.text }
      ?? steps.first { $0.text == recorded.text } ?? steps.first { $0.index == recorded.index }
  }

  /// Where a recorded step is in the list now: by its text, then, when the agent has reworded it, by its place.
  private static func place(of step: PlanStep, in steps: [TaskListDisplay.Step]) -> Int {
    if steps.indices.contains(step.index), steps[step.index].text == step.text { return step.index }
    return steps.firstIndex { $0.text == step.text } ?? min(step.index, steps.count - 1)
  }
}

extension DenseTranscript {
  /// How many commands a list with no steps draws before "18 earlier".
  static let latest = 8

  /// The row that stands for the earlier work of a list with no steps, and draws it.
  struct Earlier: Equatable, Sendable {
    var id: String
    var count: Int
    var text: String { "\(count) earlier" }
  }

  /// The latest `latest` commands of a list with no steps and what came among them, and what they leave out.
  /// `isOpen`: the ids that are open, this list's `id` among them once its earlier work is.
  static func latest(
    of items: [DisplayItem], id: String, open: Set<String>
  ) -> (
    earlier: Earlier?, items: [DisplayItem]
  ) {
    let counted = items.indices.filter { isCountedStep(items[$0]) }
    guard counted.count > latest else { return (nil, items) }
    let earlier = Earlier(id: id, count: counted.count - latest)
    return (earlier, open.contains(id) ? items : Array(items[counted[counted.count - latest]...]))
  }
}
