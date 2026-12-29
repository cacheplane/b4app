/// How far a running turn is through its plan: a count of steps, and nothing of their words.
public struct PlanProgress: Codable, Sendable, Equatable {
  /// Always fewer than `total`: the next one is under way.
  public var done: Int
  public var total: Int

  public init(done: Int, total: Int) {
    self.done = done
    self.total = total
  }

  /// `list` is the turn's own, `earlier` the last one another turn left: Claude Code keeps one list for a
  /// session, so a step that was already done there is not this turn's. Nil unless there are two steps, one of
  /// them begun and not all of them done.
  public static func of(_ list: TaskList?, after earlier: TaskList?) -> PlanProgress? {
    guard let list else { return nil }
    let before = Set((earlier?.steps ?? []).filter { $0.status == .completed }.map(\.text))
    let steps = list.steps.filter { $0.status != .completed || !before.contains($0.text) }
    let done = steps.count { $0.status == .completed }
    guard steps.count > 1, done < steps.count, steps.contains(where: { $0.status != .pending }) else {
      return nil
    }
    return PlanProgress(done: done, total: steps.count)
  }
}
