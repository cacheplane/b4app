/// Which capsules stand on the new-thread page, which one is open, and what just finished in them. While the pointer is
/// on them or one is open, none comes, goes or changes place or width, nor does an agent in one; how each is doing is
/// still kept up.
struct CapsuleShelf: Equatable {
  /// The id of the "+3" capsule, which holds the projects that do not fit.
  static let more = "more"
  static let noteLasts: Duration = .milliseconds(2500)

  private(set) var capsules: [ProjectCapsule] = []
  private(set) var open: String?
  /// As they are now, whatever is held.
  private var latest: [ProjectCapsule] = []
  private var finished: Set<String> = []
  /// The titles of what finished in each, until that has been said.
  private var finishes: [String: [String]] = [:]
  /// What was being said as the pointer came or one opened; nil with neither.
  private var held: [String: [String]]?
  /// Whose time is up while they are held.
  private var over: Set<String> = []
  private var turns: [String: Int] = [:]
  private var isUnderPointer = false

  private var isHeld: Bool { isUnderPointer || open != nil }

  /// What a capsule says for a moment in place of its project: "Fix the login bug finished", or "2 finished".
  var notes: [String: String] {
    (held ?? finishes).mapValues { titles in
      titles.count > 1 ? "\(titles.count) finished" : "\(Self.cut(titles[0])) finished"
    }
  }

  /// Which of the notes a capsule has had this is: two in the same words each have a time of their own.
  func turn(of id: String) -> Int { turns[id] ?? 0 }

  private static func cut(_ title: String) -> String {
    title.count > 32 ? title.prefix(31) + "…" : title
  }

  /// `finished` are the threads whose latest turn completed. Only one that was in a capsule here is news.
  mutating func update(_ now: [ProjectCapsule], finished: Set<String>) {
    let there = Set(now.flatMap(\.agents).map(\.id))
    for capsule in capsules {
      let done = capsule.agents.filter {
        $0.isAtWork && !there.contains($0.id) && finished.contains($0.id)
      }
      if !done.isEmpty { finishes[capsule.id, default: []] += done.map(\.title) }
    }
    latest = now
    self.finished = finished
    arrange()
  }

  mutating func hover(_ isOver: Bool) {
    isUnderPointer = isOver
    arrange()
  }

  mutating func press(_ id: String) {
    if open == id { return close() }
    guard id == Self.more || capsules.contains(where: { $0.id == id && $0.isAtWork }) else { return }
    open = id
    arrange()
  }

  mutating func close() {
    open = nil
    arrange()
  }

  mutating func endNote(_ id: String) {
    guard !over.contains(id) else { return }
    let said = held?[id]?.count ?? finishes[id]?.count ?? 0
    let left = Array((finishes[id] ?? []).dropFirst(said))
    finishes[id] = left.isEmpty ? nil : left
    if held == nil { turns[id, default: 0] += 1 } else { over.insert(id) }
    arrange()
  }

  private mutating func arrange() {
    if isHeld {
      if held == nil { held = finishes }
      capsules = capsules.map(inPlace)
      if capsules.contains(where: { $0.id == open && !$0.isAtWork }) { close() }
      return
    }
    held = nil
    for id in over { turns[id, default: 0] += 1 }
    over = []
    var now = latest
    // One whose last agent finished stays where it was until that has been said.
    for (place, was) in capsules.enumerated()
    where finishes[was.id] != nil && !latest.contains(where: { $0.id == was.id }) {
      now.insert(was.emptied, at: min(place, now.count))
    }
    capsules = now
  }

  /// Its agents where they were, as they are now; those that have come are last in an open one, and wait
  /// where they would widen a capsule or move the rows of the next project behind "+3".
  private func inPlace(_ was: ProjectCapsule) -> ProjectCapsule {
    let now = latest.first { $0.id == was.id }?.agents ?? []
    var capsule = was
    capsule.agents = was.agents.map { agent in
      if let same = now.first(where: { $0.id == agent.id }) { return same }
      var over = agent
      if agent.isAtWork { over.state = finished.contains(agent.id) ? .finished : .quiet }
      return over
    }
    if open == was.id {
      let there = Set(was.agents.map(\.id))
      capsule.agents += now.filter { !there.contains($0.id) }
    }
    return capsule
  }
}

extension ProjectCapsule {
  fileprivate var emptied: ProjectCapsule { ProjectCapsule(id: id, title: title, agents: []) }
}
