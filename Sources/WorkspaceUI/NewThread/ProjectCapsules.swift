import CoreGraphics
import WorkspaceProtocol

/// A project with agents at work or waiting for the owner, as the new-thread page shows it. An agent is a thread; its own
/// sub-agents are not counted.
struct ProjectCapsule: Equatable, Identifiable {
  struct Agent: Equatable, Identifiable {
    var id: String
    var title: String
    var state: ThreadState
    var progress: PlanProgress?

    var needsOwner: Bool { [.approve, .reply, .failed].contains(state) }
    /// One that has ended is here only until its capsule may change (`CapsuleShelf`).
    var isAtWork: Bool { state == .working || needsOwner }
  }

  var id: String
  var title: String
  /// Whoever needs the owner first (`Attention.ordered`).
  var agents: [Agent]

  /// The most pressing state that needs the owner.
  var needs: ThreadState? { agents.lazy.filter(\.needsOwner).map(\.state).min() }

  var isAtWork: Bool { agents.contains(where: \.isAtWork) }

  /// How far the plans there are have got; nil with none.
  var progress: Double? {
    let plans = agents.compactMap(\.progress)
    let total = plans.reduce(0) { $0 + $1.total }
    return total > 0 ? Double(plans.reduce(0) { $0 + $1.done }) / Double(total) : nil
  }

  /// "hub", "b4app 2".
  var label: String {
    let name = title.count > 24 ? "\(title.prefix(12))…\(title.suffix(11))" : title
    return agents.count > 1 ? "\(name) \(agents.count)" : name
  }

  /// "hub, 2 agents, one needs you".
  var spoken: String {
    let count = agents.count(where: \.isAtWork)
    guard count > 0 else { return title }
    let waiting = agents.count(where: \.needsOwner)
    return "\(title), \(count) \(count == 1 ? "agent" : "agents")"
      + ProjectCapsules.needing(waiting)
  }
}

/// Which projects have a capsule, by the thread list's own rules.
enum ProjectCapsules {
  /// Those that need the owner come first, then by name, with "No folder" last among each.
  static func of(
    _ threads: [ConversationThread], environments: [WorkEnvironment], dismissed: Set<String>,
    isOffline: (ConversationThread) -> Bool
  ) -> [ProjectCapsule] {
    let here = threads.filter {
      WorkNow.isWorking($0, isOffline: isOffline)
        || ($0.userDeletedAt == nil && SidebarLayout.isCard($0, dismissed: dismissed, heldCard: nil))
    }
    let all = ListLayout.groups(Attention.ordered(here), environments: environments).map { group in
      ProjectCapsule(
        id: group.id, title: group.title,
        agents: group.threads.map {
          ProjectCapsule.Agent(
            id: $0.id, title: $0.title.allSatisfy(\.isWhitespace) ? "Untitled" : $0.title,
            state: Attention.state(of: $0), progress: $0.activity?.planProgress)
        })
    }
    return all.filter { $0.needs != nil } + all.filter { $0.needs == nil }
  }

  /// How many capsules stand in `room` before the "+3" one; all of them when they fit.
  static func fitting(_ widths: [CGFloat], more: CGFloat, gap: CGFloat, room: CGFloat) -> Int {
    guard widths.reduce(0, +) + gap * CGFloat(max(widths.count - 1, 0)) > room else { return widths.count }
    var used = more
    for (count, width) in widths.enumerated() {
      used += width + gap
      if used > room { return count }
    }
    return widths.count
  }

  /// What an agent is doing or wants. Never a command or a path.
  static func doing(_ agent: ProjectCapsule.Agent, kind: RuntimeRequestKind?, step: String?) -> String {
    switch agent.state {
    case .working: return step ?? "Working"
    case .finished: return "Finished"
    case .quiet: return ""
    case .approve, .reply, .failed: break
    }
    let wants = WaitingThreads.wants(agent.state, kind: kind)
    return wants.prefix(1).uppercased() + wants.dropFirst()
  }

  /// The kind of work the newest step under way is. Not its name: that can be its command or its path.
  static func step(_ steps: [DisplayItem]) -> String? {
    let underWay = steps.last {
      $0.payload["status"]?.stringValue == "inProgress" && DenseTranscript.isCountedStep($0)
    }
    switch underWay.map(StepGlyph.of) {
    case .command: return "Running a command"
    case .edit: return "Changing files"
    case .read: return "Reading files"
    case .web: return "Searching the web"
    case .agents: return "Working with an agent"
    case .tool: return "Using a tool"
    case .plan, .think, nil: return nil
    }
  }

  /// ", one needs you".
  static func needing(_ count: Int) -> String {
    switch count {
    case 0: ""
    case 1: ", one needs you"
    default: ", \(count) need you"
    }
  }
}
