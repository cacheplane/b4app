/// Which capsules stand on the new-thread page, which one is open, and what just finished in them. While the pointer is
/// on them or one is open, none comes, goes or changes place, and nothing is said that would move one; what each says
/// of its agents is still kept up.
struct CapsuleShelf: Equatable {
  /// The id of the "+3" capsule, which holds the projects that do not fit.
  static let more = "more"
  static let noteLasts: Duration = .milliseconds(2500)

  private(set) var capsules: [ProjectCapsule] = []
  private(set) var open: String?
  /// As they are now, whatever is held.
  private var latest: [ProjectCapsule] = []
  /// The titles of what finished in each, until that has been said.
  private var finishes: [String: [String]] = [:]
  private var isUnderPointer = false

  private var isHeld: Bool { isUnderPointer || open != nil }

  /// What a capsule says for a moment in place of its project: "Fix the login bug finished", or "2 finished".
  var notes: [String: String] {
    isHeld
      ? [:]
      : finishes.mapValues { titles in
        titles.count > 1 ? "\(titles.count) finished" : "\(Self.cut(titles[0])) finished"
      }
  }

  private static func cut(_ title: String) -> String {
    title.count > 32 ? title.prefix(31) + "…" : title
  }

  /// `finished` are the threads whose latest turn completed. Only one that was in a capsule here is news.
  mutating func update(_ now: [ProjectCapsule], finished: Set<String>) {
    let there = Set(now.flatMap(\.agents).map(\.id))
    for capsule in capsules {
      let done = capsule.agents.filter { !there.contains($0.id) && finished.contains($0.id) }
      if !done.isEmpty { finishes[capsule.id, default: []] += done.map(\.title) }
    }
    latest = now
    arrange()
  }

  mutating func hover(_ isOver: Bool) {
    isUnderPointer = isOver
    arrange()
  }

  mutating func press(_ id: String) {
    if open == id { return close() }
    guard id == Self.more || capsules.contains(where: { $0.id == id && !$0.agents.isEmpty }) else { return }
    open = id
  }

  mutating func close() {
    open = nil
    arrange()
  }

  mutating func endNote(_ id: String) {
    finishes[id] = nil
    arrange()
  }

  private mutating func arrange() {
    if isHeld {
      capsules = capsules.map { was in latest.first { $0.id == was.id } ?? was.emptied }
      if capsules.contains(where: { $0.id == open && $0.agents.isEmpty }) { close() }
      return
    }
    var now = latest
    // One whose last agent finished stays where it was until that has been said.
    for (place, was) in capsules.enumerated()
    where finishes[was.id] != nil && !latest.contains(where: { $0.id == was.id }) {
      now.insert(was.emptied, at: min(place, now.count))
    }
    capsules = now
  }
}

extension ProjectCapsule {
  fileprivate var emptied: ProjectCapsule { ProjectCapsule(id: id, title: title, agents: []) }
}
