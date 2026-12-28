import WorkspaceProtocol

/// What the Mac's card says of the thread's latest turn while it is at work: the turn's plan, a step a line,
/// and under the current one what it is doing now. No SwiftUI: `ThreadCardView` only draws it.
struct WorkCard: Equatable, Sendable {
  enum Mark: Equatable, Sendable {
    /// A step to come.
    case todo
    case step(StepMarkDrawing)
    /// The work waits for the owner here: `.approve` or `.reply`.
    case asks(ThreadState)

    init(_ mark: TaskStepMark) { self = mark == .pending ? .todo : .step(StepMarkDrawing(mark)) }

    var spoken: String {
      switch self {
      case .todo: return "not started"
      case .asks(.approve): return "needs your approval"
      case .asks: return "needs your reply"
      case .step(.check): return "done"
      case .step(.working): return "running"
      case .step(.bar): return "unfinished"
      case .step: return "unknown"
      }
    }
  }

  struct Step: Equatable, Sendable, Identifiable {
    enum Weight: Equatable, Sendable { case muted, ink, current }
    var id: String
    var text: String
    var mark: Mark
    var weight: Weight
    /// Work that already ran in it can be shown beneath.
    var canOpen = false
    /// "Step 3 of 4", for a step of a plan.
    var place: String? = nil

    var spoken: String { [place, text, mark.spoken].compactMap { $0 }.joined(separator: ", ") }
  }

  /// The row under a step at work: the command in progress, or a word for what it is doing.
  struct Doing: Equatable, Sendable, Identifiable {
    /// By the row it is under, so it stays one row while what it says changes.
    var id: String
    var text: String
    var isMono = false
    /// Its clock counts from here.
    var startedAt: String? = nil
    /// How long it took: a command that is over, where nothing else is known to run.
    var seconds: Int? = nil
  }

  enum Row: Equatable, Sendable, Identifiable {
    case step(Step)
    case earlier(DenseTranscript.Earlier)
    /// Work that ran, under an opened step.
    case work(DenseTranscript.Entry)
    case doing(Doing)

    var id: String {
      switch self {
      case .step(let step): return step.id
      case .earlier(let earlier): return earlier.id
      case .work(let entry): return entry.id
      case .doing(let doing): return doing.id
      }
    }
  }

  /// Nil while a message is on its way and has no turn yet.
  var turnId: String?
  var rows: [Row]
  /// The row to keep first in view: the step before the current one, or the current one when it is the first.
  var top: String?
  /// "Step 3 of 4, Run the sync tests, running".
  var spoken: String
  /// The ids that are open, of this card's.
  var opened: Set<String> = []

  func isOpen(_ id: String) -> Bool { opened.contains(id) }
  var isOpened: Bool { !opened.isEmpty }

  /// The one line of a turn without a plan.
  static let soleId = "card-work"

  /// The turn whose work the card holds, if any does: the latest one the runtime took, while it runs, while
  /// agents it started still work, or while nobody knows whether it is over.
  static func turn(in turns: [Turn]) -> Turn? {
    guard let latest = turns.last(where: { !DenseTranscript.isNeverSent($0) }) else { return nil }
    return latest.status != .terminal || DenseTranscript.hasOpenWork(latest) ? latest : nil
  }

  /// `isSending`: the owner's message is on its way and nobody has answered for it. `open`: the ids of the
  /// steps, agents and commands that are open.
  static func of(_ detail: ThreadDetail, isSending: Bool = false, open: Set<String> = []) -> WorkCard? {
    guard let turn = turn(in: detail.turns) else { return isSending ? sole(nil, "Sending") : nil }
    if turn.status == .submitting { return sole(turn.id, "Sending") }

    let ordered = DenseTranscript.drawn(detail.items).enumerated().sorted {
      ($0.element.sequence, $0.offset) < ($1.element.sequence, $1.offset)
    }.map(\.element)
    let tree = DenseTranscript.Tree(ordered)
    let topLevel = ordered.filter { !tree.isChild($0) }
    let keys = DenseTranscript.groupKeys(topLevel)
    let start = keys.firstIndex(of: turn.id) ?? topLevel.count
    let items = zip(topLevel, keys).filter { $0.1 == turn.id && $0.0.role != .user && $0.0.role != .system }
      .map { DenseTranscript.settled($0.0, in: turn) }
    let plan = TurnPlan.of(
      group: turn.id, items: items, earlier: DenseTranscript.plan(of: Array(topLevel[..<start])))
    return Builder(
      turn: turn, tree: tree, items: items, plan: plan, asks: asks(detail.requests, turn: turn), open: open,
      rows: DenseTranscript.Rows(tree: tree, open: open, tasks: detail.backgroundTasks)
    ).card()
  }

  /// What must be open for the card to draw the row of `itemId`, which has run; nil when it is not the card's
  /// to show.
  static func holders(of itemId: String, in detail: ThreadDetail) -> Set<String>? {
    let ordered = DenseTranscript.drawn(detail.items).sorted { $0.sequence < $1.sequence }
    let tree = DenseTranscript.Tree(ordered)
    let agents = Set(DenseTranscript.ancestors(of: itemId, in: ordered, tree: tree).map(\.id))
    for case .step(let step) in of(detail)?.rows ?? [] {
      let open = agents.union([step.id, DenseTranscript.earlierId(step.id)])
      let rows = of(detail, open: open)?.rows ?? []
      if rows.contains(where: { if case .work(let entry) = $0 { entry.id == itemId } else { false } }) {
        return open
      }
    }
    return nil
  }

  private static func sole(_ turnId: String?, _ text: String) -> WorkCard {
    let step = Step(id: soleId, text: text, mark: .step(.working), weight: .current)
    return WorkCard(turnId: turnId, rows: [.step(step)], top: soleId, spoken: text)
  }

  /// What the turn waits on the owner for: its oldest open request, or the turn's own word for it.
  private static func asks(_ requests: [RuntimeRequest], turn: Turn) -> ThreadState? {
    let open = requests.filter { $0.state == .pending && !AsyncQuestions.isAsync($0.payload) }
    guard let first = open.min(by: { $0.createdAt < $1.createdAt }) else {
      return turn.status == .waitingForUser ? .reply : nil
    }
    return [.userQuestion, .elicitation].contains(first.kind) ? .reply : .approve
  }
}

/// Makes the rows of one turn's card.
private struct Builder {
  let turn: Turn
  let tree: DenseTranscript.Tree
  let items: [DisplayItem]
  let plan: TurnPlan?
  let asks: ThreadState?
  let open: Set<String>
  let rows: DenseTranscript.Rows

  /// The turn itself goes on: not only agents it started, and its state is known.
  private var runs: Bool { DenseTranscript.runningStatuses.contains(turn.status) }

  private static func isInProgress(_ item: DisplayItem) -> Bool {
    item.payload["status"]?.stringValue == "inProgress"
  }

  private func isAgent(_ item: DisplayItem) -> Bool {
    DenseTranscript.isAgent(item, children: tree.children(of: item))
  }

  /// The agents at work, wherever they stand; one inside another that works is part of that one.
  private var agents: [DisplayItem] {
    func working(_ items: [DisplayItem]) -> [DisplayItem] {
      items.flatMap { item in
        isAgent(item) && Self.isInProgress(item) ? [item] : working(tree.children(of: item))
      }
    }
    return working(items)
  }

  /// The newest command in progress among `items`, agents aside.
  private func command(in items: [DisplayItem]) -> DisplayItem? {
    items.last { Self.isInProgress($0) && DenseTranscript.isCountedStep($0) && !isAgent($0) }
  }

  func card() -> WorkCard {
    var result: [WorkCard.Row] = []
    var top: String?
    var spoken: [String] = []
    if let plan {
      let at = place(in: plan)
      for (index, step) in plan.steps.enumerated() {
        let isCurrent = index == at
        var row = WorkCard.Step(
          id: step.id, text: step.text, mark: mark(step.mark, isCurrent: isCurrent),
          weight: isCurrent && step.mark != .done ? .current : .muted,
          place: "Step \(index + 1) of \(plan.steps.count)")
        // Work from before any step began shows with the first.
        let work = finished(index == 0 ? plan.loose + step.items : step.items)
        row.canOpen = !work.isEmpty
        result.append(.step(row))
        if row.canOpen, open.contains(step.id) { result += opened(work) }
        guard isCurrent else { continue }
        top = plan.steps[max(0, index - 1)].id
        spoken.append(row.spoken)
        if let doing = doing(under: step.id) { result.append(.doing(doing)) }
      }
    } else if turn.status != .terminal || agents.isEmpty {
      let work = finished(items)
      let isKnown = turn.status != .reconciling
      let step = WorkCard.Step(
        id: WorkCard.soleId, text: isKnown ? "Working" : "Outcome unknown",
        mark: isKnown ? asks.map(WorkCard.Mark.asks) ?? .step(.working) : .step(.unknownRing),
        weight: .current, canOpen: !work.isEmpty)
      result.append(.step(step))
      top = step.id
      spoken.append(isKnown && asks == nil ? step.text : step.spoken)
      if step.canOpen, open.contains(step.id) { result += latest(of: work, in: step.id) }
      if let doing = doing(under: step.id) { result.append(.doing(doing)) }
    } else if let step = ran {
      result.append(.step(step))
      if open.contains(step.id) { result += latest(of: finished(items), in: step.id) }
    }
    for agent in agents {
      let work = finished(tree.children(of: agent))
      let step = WorkCard.Step(
        id: agent.id, text: DenseTranscript.agentTitle(of: agent), mark: .step(.working), weight: .ink,
        canOpen: !work.isEmpty)
      result.append(.step(step))
      if step.canOpen, open.contains(step.id) { result += opened(work) }
      let command = command(in: tree.children(of: agent))
      result.append(.doing(command.map { doing($0, under: agent.id) } ?? word("Working", under: agent.id)))
      spoken.append(step.spoken)
      top = top ?? agent.id
    }
    return WorkCard(
      turnId: turn.id, rows: result, top: top,
      spoken: spoken.isEmpty ? "Working" : spoken.joined(separator: ". "), opened: open)
  }

  /// What a turn with no plan ran, once only its agents still work: the transcript leaves that to the card
  /// until they end, and then the turn's line says it in the same words. Nil when it ran nothing.
  private var ran: WorkCard.Step? {
    let work = finished(items)
    guard work.contains(where: { $0.role == .tool }) else { return nil }
    let count = work.count(where: DenseTranscript.isCountedStep)
    let mark: StepMarkDrawing =
      switch turn.outcome {
      case .completed: .check
      case .cancelled: .bar
      case .failed: .bang
      default: .unknownRing
      }
    return WorkCard.Step(
      id: WorkCard.soleId, text: count == 0 ? "Worked" : count == 1 ? "1 step" : "\(count) steps",
      mark: .step(mark), weight: .muted, canOpen: true)
  }

  /// The latest work of a row that holds a whole turn's, under how much came before it.
  private func latest(of work: [DisplayItem], in id: String) -> [WorkCard.Row] {
    let list = DenseTranscript.latest(of: work, id: DenseTranscript.earlierId(id), open: open)
    return (list.earlier.map { [.earlier($0)] } ?? []) + opened(list.items)
  }

  /// The step the work is in now: the one in progress (the last, as `TaskList.currentStep` has it), else the
  /// last one that is done, else the first. None once only agents still work.
  private func place(in plan: TurnPlan) -> Int? {
    if turn.status == .reconciling { return plan.steps.lastIndex { $0.mark == .unknown } }
    guard runs else { return nil }
    return plan.steps.lastIndex { $0.mark == .running } ?? plan.steps.lastIndex { $0.mark == .done } ?? 0
  }

  private func mark(_ mark: TaskStepMark, isCurrent: Bool) -> WorkCard.Mark {
    if isCurrent, let asks { return .asks(asks) }
    return WorkCard.Mark(mark)
  }

  /// Work that has already run.
  private func finished(_ items: [DisplayItem]) -> [DisplayItem] {
    items.filter { DenseTranscript.isWork($0) && $0.type != TaskList.itemType && !Self.isInProgress($0) }
  }

  private func opened(_ work: [DisplayItem]) -> [WorkCard.Row] {
    work.flatMap { rows.entries(for: $0, turn: turn) }.map(WorkCard.Row.work)
  }

  private func word(_ text: String, under id: String) -> WorkCard.Doing {
    WorkCard.Doing(id: "doing-\(id)", text: text)
  }

  /// The row under the current step.
  private func doing(under id: String) -> WorkCard.Doing? {
    if turn.status == .stopping { return word("Stopping", under: id) }
    guard runs else { return nil }
    if let command = command(in: items) {
      var doing = doing(command, under: id)
      if asks != nil { doing.startedAt = nil }
      return doing
    }
    if asks != nil { return word("Waiting for you", under: id) }
    if plan != nil { return word("Working", under: id) }
    // "Working" is already said: the last command stays, with the time it took.
    guard let last = items.last(where: { DenseTranscript.isCountedStep($0) && !isAgent($0) }) else {
      return nil
    }
    var doing = doing(last, under: id)
    doing.startedAt = nil
    doing.seconds = DenseTranscript.stepRow(last, in: turn.status).duration
    return doing
  }

  private func doing(_ item: DisplayItem, under id: String) -> WorkCard.Doing {
    let (text, isMono) = Self.words(for: item)
    return WorkCard.Doing(id: "doing-\(id)", text: text, isMono: isMono, startedAt: item.createdAt)
  }

  /// What a command in progress is called: its first line, a file by its name.
  private static func words(for item: DisplayItem) -> (String, Bool) {
    func line(_ text: String) -> String {
      text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }
        .first { !$0.isEmpty } ?? ""
    }
    func file(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }
    let payload = item.payload
    if let label = payload["label"]?.stringValue.map(line), !label.isEmpty { return (label, false) }
    if let command = payload["command"]?.stringValue.map(line), !command.isEmpty { return (command, true) }
    if item.type == "fileChange" {
      let paths = Set((payload["changes"]?.arrayValue ?? []).compactMap { $0["path"]?.stringValue })
      if let only = paths.first, paths.count == 1 { return ("Editing \(file(only))", false) }
      return (paths.isEmpty ? "Editing files" : "Editing \(paths.count) files", false)
    }
    if item.type == "toolUse", let path = payload["path"]?.stringValue {
      switch payload["name"]?.stringValue {
      case "Edit", "MultiEdit", "Write", "NotebookEdit": return ("Editing \(file(path))", false)
      case "Read": return ("Reading \(file(path))", false)
      default: break
      }
    }
    // An input that is not words is its call's name alone.
    if item.type == "toolCall", payload["input"]?.stringValue == nil {
      return (payload["name"]?.stringValue ?? "Tool", false)
    }
    let title = line(DenseTranscript.title(of: item))
    return (title.isEmpty ? "Working" : title, false)
  }
}
