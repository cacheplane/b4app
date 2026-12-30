import WorkspaceProtocol

/// What is left of a turn's work once it ends, on the Mac: one line under the reply that says how it ended,
/// what it did and how long it took, and opens to the work itself.
struct TurnLine: Equatable, Sendable {
  enum Ending: Equatable, Sendable {
    case finished
    /// Finished, with steps of its own plan left open.
    case incomplete
    case stopped
    case failed(TurnFailure?)
    /// Nobody knows how it ended.
    case unknown
    /// Agents it started still work, and a newer message has the card.
    case agents(Int)
  }

  /// The turn id, or "h-<user item id>" for a history group.
  var group: String
  var ending: Ending
  /// "4 steps", "3 of 4 steps"; nil when the turn did nothing that counts.
  var steps: String?
  var messages: String?
  /// How long the turn took, when that is known.
  var seconds: Int?
  var canOpen: Bool

  var duration: String? { seconds.map(ActivityTime.duration) }

  /// How it ended, in words, when that is not plain from the rest.
  var lead: String? {
    switch ending {
    case .finished, .incomplete: return steps == nil && messages == nil ? "Worked" : nil
    case .stopped: return "Stopped"
    case .failed(let cause): return cause?.phrase ?? "Failed"
    case .unknown: return "Outcome unknown"
    case .agents(let count): return count == 1 ? "1 agent still working" : "\(count) agents still working"
    }
  }

  var isFailure: Bool { if case .failed = ending { true } else { false } }

  /// The words after `lead`, each after " · ". `resets` is when a usage limit ends, where that is known.
  func words(resets: String? = nil) -> (lead: String?, rest: [String]) {
    if case .agents = ending { return (lead, []) }
    var lead = lead
    if ending == .failed(.usageLimit), let resets { lead = "\(lead ?? ""), resets \(resets)" }
    return (lead, [steps, messages, duration].compactMap { $0 })
  }

  var drawing: StepMarkDrawing {
    switch ending {
    case .finished: return .check
    case .incomplete, .stopped: return .bar
    case .failed: return .bang
    case .unknown: return .unknownRing
    case .agents: return .working
    }
  }

  /// "Finished. 4 steps, 2 messages, 2 minutes 10 seconds."
  func spoken(resets: String? = nil) -> String {
    let words = words(resets: resets)
    var state: String
    switch ending {
    case .finished: state = "Finished"
    case .incomplete: state = "Finished with steps left open"
    default: state = words.lead ?? "Ended"
    }
    if case .agents = ending { return state + "." }
    let rest = [steps, messages, seconds.map(ActivityTime.words)].compactMap { $0 }
    state += "."
    return rest.isEmpty ? state : "\(state) \(rest.joined(separator: ", "))."
  }
}

extension TurnFailure {
  /// What an ended turn's line says of it.
  var phrase: String {
    switch self {
    case .usageLimit: return "Usage limit reached"
    case .rateLimit: return "Too many requests"
    case .billing: return "Billing problem"
    case .signedOut: return "Signed out"
    case .accountRefused: return "Account refused"
    case .modelUnavailable: return "Model unavailable"
    case .providerBusy: return "Service busy"
    case .connection: return "Connection lost"
    case .tooLong: return "Conversation too long"
    case .policyRefused: return "Refused by policy"
    case .tooManyDenials: return "Too many refusals"
    case .runtimeLimit: return "Turn limit reached"
    case .runtimeExited: return "Agent stopped working"
    case .runtimeMissing: return "Agent not installed"
    case .runtimeOutdated: return "Agent needs updating"
    case .sessionMissing: return "Session gone"
    case .accountChanged: return "Account changed"
    }
  }

  /// The sentence under the line, once it is opened. `agent` is the connection's name.
  func sentence(agent: String) -> String {
    switch self {
    case .usageLimit: return "\(agent) has used up its plan's allowance for now."
    case .rateLimit: return "\(agent) sent too many requests in a short time. Wait a moment, then send again."
    case .billing: return "\(agent)'s account needs credits, a payment or a higher spending limit."
    case .signedOut: return "\(agent) was signed out. Sign in, then send a message to continue."
    case .accountRefused: return "\(agent)'s account is on hold, or its organization does not allow this."
    case .modelUnavailable: return "The model does not exist, or this account cannot use it. Choose another."
    case .providerBusy: return "\(agent)'s service is at capacity or had an error. Try again later."
    case .connection: return "\(agent) could not reach its service, or the connection was lost."
    case .tooLong: return "The conversation or the reply is longer than the model takes. Start a new thread."
    case .policyRefused: return "A policy of \(agent)'s service or of your workspace refused this."
    case .tooManyDenials: return "\(agent) gave up after several actions were refused."
    case .runtimeLimit: return "\(agent) reached the limit on turns or spending it was given."
    case .runtimeExited: return "\(agent)'s process ended before the turn did."
    case .runtimeMissing: return "\(agent) was not found on this Mac."
    case .runtimeOutdated: return "This version of \(agent) does not work with the app."
    case .sessionMissing: return "\(agent) no longer has this conversation."
    case .accountChanged: return "\(agent) is now signed in to a different account."
    }
  }
}

extension DenseTranscript {
  /// How an ended turn's work is drawn.
  enum Form: Sendable {
    /// One activity line over the reply, the running turn's too: the iPhone, the iPad and the previews.
    case line
    /// The Mac's: the thread's latest turn at work is the card's (`WorkCard`), and an ended one is its reply
    /// and then its line.
    case card
  }

  /// A step of an opened turn's plan.
  struct PlanRow: Equatable, Sendable {
    var id: String
    var text: String
    var mark: TaskStepMark
    var canOpen: Bool
    /// Nil where it is not known.
    var time: StepTimes? = nil

    /// "Run the sync tests, done, 1 minute 5 seconds, longest step".
    var spoken: String {
      [
        text, mark.spoken, time.map { ActivityTime.words($0.seconds) },
        time?.isLongest == true ? "longest step" : nil,
      ].compactMap { $0 }.joined(separator: ", ")
    }
  }

  /// The coordinator's note on a turn the owner gave up on, whose outcome nobody knows.
  static let abandonedType = "turnAbandoned"

  /// The work of an ended group: the messages it leaves in view, what folds, and its plan.
  private static func work(
    of shown: [DisplayItem], key: String, turn: Turn?, earlier: TaskList?
  ) -> (visible: [DisplayItem], folded: [DisplayItem], plan: TurnPlan?) {
    let rest = shown.filter { $0.role != .user && $0.role != .system }
    // When work ends early, the last thing it wrote is all there is to read.
    let visible = replies(in: rest, orLast: turn.map { $0.outcome != .completed } ?? false)
    let visibleIds = Set(visible.map(\.id))
    let folded = rest.filter { !visibleIds.contains($0.id) }
    return (visible, folded, TurnPlan.of(group: key, items: folded, earlier: earlier))
  }

  /// One group in the card's form. `earlier`: the plan an earlier turn left.
  static func cardLayout(
    key: String, items: [DisplayItem], turn: Turn?, inCard: Bool, open: Set<String>, rows: Rows,
    earlier: TaskList?
  ) -> [Entry] {
    let shown = items.map { settled($0, in: turn) }
    let systems = shown.filter { $0.role == .system }
    // The card holds the work and the plan: here are the messages, in the order they came.
    if inCard { return (shown.filter { $0.role == .user || isReply($0) } + systems).map(Entry.item) }
    let work = work(of: shown, key: key, turn: turn, earlier: earlier)
    let users = shown.filter { $0.role == .user }
    var entries = (users + work.visible).map(Entry.item)
    if let turn, isNeverSent(turn) { return entries + systems.map(Entry.item) + [.note(turn)] }
    if let line = turnLine(
      key: key, turn: turn, folded: work.folded, plan: work.plan,
      failure: users.lazy.compactMap(\.turnFailure).first,
      abandoned: systems.contains { $0.type == abandonedType })
    {
      entries.append(.turnLine(line))
      if line.canOpen, open.contains(key) {
        if case .failed(let cause?) = line.ending { entries.append(.cause(group: key, cause)) }
        entries += opened(
          key: key, folded: work.folded, said: work.visible, plan: work.plan, turn: turn,
          timed: line.seconds != nil,
          open: open, rows: rows)
      }
    }
    return entries + systems.map(Entry.item)
  }

  /// The line of an ended group; nil when there is nothing to say (it only replied, or thought and replied).
  static func turnLine(
    key: String, turn: Turn?, folded: [DisplayItem], plan: TurnPlan?, failure: TurnFailure? = nil,
    abandoned: Bool = false
  ) -> TurnLine? {
    let counted = folded.count(where: isCountedStep)
    let messages = folded.count(where: isOwnMessage)
    let leftOpen = plan.map { $0.done < $0.steps.count } ?? false
    let ending: TurnLine.Ending
    if let turn, hasOpenWork(turn) {
      ending = .agents(turn.openWork)
    } else if let turn, turn.status != .terminal || turn.outcome == nil || abandoned {
      ending = .unknown
    } else if turn?.outcome == .cancelled {
      ending = .stopped
    } else if turn?.outcome == .failed {
      ending = .failed(failure)
    } else {
      ending = leftOpen ? .incomplete : .finished
    }
    // Work that is neither counted nor said, and is not a thought, is still there to be opened.
    let other = folded.contains { $0.role == .tool && $0.type != TaskList.itemType && !isCountedStep($0) }
    if ending == .finished || ending == .incomplete {
      guard plan != nil || counted > 0 || messages > 0 || other else { return nil }
    }
    func steps(_ count: Int) -> String { count == 1 ? "1 step" : "\(count) steps" }
    var did: String?
    if let plan {
      did = ending == .finished ? steps(plan.steps.count) : "\(plan.done) of \(steps(plan.steps.count))"
    } else if counted > 0 {
      did = steps(counted)
    }
    let hasCause = if case .failed(.some) = ending { true } else { false }
    return TurnLine(
      group: key, ending: ending, steps: did,
      messages: messages == 0 ? nil : messages == 1 ? "1 message" : "\(messages) messages",
      seconds: ending == .unknown ? nil : duration(of: turn),
      canOpen: hasCause || plan != nil || folded.contains { isWork($0) || isOwnMessage($0) })
  }

  /// The id that is open when a group's earlier work is drawn.
  static func earlierId(_ key: String) -> String { "earlier-\(key)" }

  /// The opened line's rows: the steps, each with its messages under it and, once it is open, its work among
  /// them; or, with no steps to file it under, the latest work.
  private static func opened(
    key: String, folded: [DisplayItem], said: [DisplayItem], plan: TurnPlan?, turn: Turn?, timed: Bool,
    open: Set<String>, rows: Rows
  ) -> [Entry] {
    var entries: [Entry] = []
    let times = timed ? plan.map { StepTimes.of($0, said: said, turn: turn) } ?? [:] : [:]
    for step in plan?.steps ?? [] {
      let canOpen = step.items.contains(where: isWork)
      entries.append(
        .planStep(
          PlanRow(id: step.id, text: step.text, mark: step.mark, canOpen: canOpen, time: times[step.id])))
      for item in step.items where open.contains(step.id) || !isWork(item) {
        entries += rows.entries(for: item, turn: turn, depth: 2)
      }
    }
    let rest = plan?.loose ?? folded.filter { $0.type != TaskList.itemType }
    let list = latest(of: rest, id: earlierId(key), open: open)
    if let earlier = list.earlier { entries.append(.earlier(earlier)) }
    return entries + list.items.flatMap { rows.entries(for: $0, turn: turn) }
  }

  /// What else must be open to draw the item `root` of an ended group: the step it is filed under, or the
  /// list's earlier work.
  static func holders(
    of root: String, key: String, items: [DisplayItem], turn: Turn?, earlier: TaskList?
  ) -> Set<String> {
    let work = work(of: items.map { settled($0, in: turn) }, key: key, turn: turn, earlier: earlier)
    if let step = work.plan?.steps.first(where: { $0.items.contains { $0.id == root } }) { return [step.id] }
    let rest = work.plan?.loose ?? work.folded.filter { $0.type != TaskList.itemType }
    let shown = latest(of: rest, id: earlierId(key), open: []).items
    return shown.contains { $0.id == root } ? [] : [earlierId(key)]
  }
}
