import Foundation
import WorkspaceProtocol

/// What the Mac's card says of the thread's latest turn while it is at work: the turn's plan, a step a line,
/// and under the current one what it is doing now. No SwiftUI: `ThreadCardView` only draws it.
struct WorkCard: Equatable, Sendable, Identifiable {
  /// A thread has one, whatever it shows.
  var id: String { "card" }

  enum Mark: Equatable, Sendable {
    /// A step to come.
    case todo
    case step(StepMarkDrawing)
    /// The work waits for the owner here: `.approve` or `.reply`.
    case asks(ThreadState)
    /// It cannot go on from here, or not by itself.
    case problem

    init(_ mark: TaskStepMark) { self = mark == .pending ? .todo : .step(StepMarkDrawing(mark)) }

    var spoken: String {
      switch self {
      case .todo: return "not started"
      case .asks(.approve): return "needs your approval"
      case .asks: return "needs your reply"
      case .problem: return "stopped"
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
    /// "1 of 2", at its right: which of the requests that wait is in view.
    var note: String? = nil
    /// Every line of it is drawn: what a request asks, and what is wrong, is never cut.
    var isWhole = false
    /// A word about the thread, not work: its mark says nothing of its own.
    var isNotice = false

    var spoken: String {
      [place, text, isNotice ? nil : mark.spoken].compactMap { $0 }.joined(separator: ", ")
    }
  }

  /// The row under a step at work: the command in progress, or a word for what it is doing.
  struct Doing: Equatable, Sendable, Identifiable {
    /// By its owner. A plan moves one command row between its steps, even when the last
    /// update both advances the plan and ends the turn.
    var id: String
    /// A new step starts its own command display interval.
    var planStepId: String? = nil
    var text: String
    var isMono = false
    /// Its clock counts from here.
    var startedAt: String? = nil
    /// How long it took: a command that is over, where nothing else is known to run.
    var seconds: Int? = nil

    /// It waits until what is up has been up for a moment (`CardMotion.commandStays`): the next of several quick
    /// commands. A word about the turn itself does not wait.
    func waits(for shown: Doing) -> Bool {
      shown.startedAt != nil && text != shown.text && (startedAt != nil || text == Self.working)
    }

    static let working = "Working"
  }

  enum Row: Equatable, Sendable, Identifiable {
    case step(Step)
    case earlier(DenseTranscript.Earlier)
    /// Work that ran, under an opened step.
    case work(DenseTranscript.Entry)
    case doing(Doing)
    /// What the row over it needs the owner for.
    case request(CardRequest)
    /// What is wrong, under the step it stopped in or a line of its own.
    case problem(CardProblem)

    var id: String {
      switch self {
      case .step(let step): return step.id
      case .earlier(let earlier): return earlier.id
      case .work(let entry): return entry.id
      case .doing(let doing): return doing.id
      case .request(let request): return "request-\(request.id)"
      case .problem(let problem): return "problem-\(problem.kind.rawValue)"
      }
    }

    var isDoing: Bool { if case .doing = self { true } else { false } }

    /// "" for a row that asks nothing.
    var requestId: String { if case .request(let request) = self { request.id } else { "" } }
  }

  /// Nil while a message is on its way and has no turn yet.
  var turnId: String?
  var rows: [Row]
  /// The row to keep first in view: the one whose request waits, else the step before the current one, or the
  /// current one when it is the first.
  var top: String?
  /// "Step 3 of 4, Run the sync tests, running".
  var spoken: String
  /// The ids that are open, of this card's.
  var opened: Set<String> = []
  /// The request in view of those the agent waits on.
  var asked: CardRequest?
  /// The question in view of those the agent does not wait on (D-317).
  var aside: CardRequest?
  var problem: CardProblem?

  /// The work, or a message, cannot go on until the owner acts: what the card's lit edge says.
  var needsOwner: Bool { asked?.isBlocking == true || problem?.needsOwner == true }
  /// The lit edge's colour, nil where it is at rest: blue where the thread asks, red where something went wrong.
  /// A restart is only asked for: nothing has failed.
  var tone: CalloutEdge.Tone? {
    guard needsOwner else { return nil }
    return asked?.isBlocking == true || problem?.kind == .restart ? .asks : .failed
  }
  /// There is something in it to read or answer, not only work to follow.
  var asksOwner: Bool { needsOwner || problem != nil || aside != nil && turnId == nil }

  func isOpen(_ id: String) -> Bool { opened.contains(id) }
  var isOpened: Bool { !opened.isEmpty }

  /// What moves the card's buttons: its rows by who they are and how long their words are, and what is asked. A
  /// tick, and what a command in progress is called, move nothing.
  struct Motion: Equatable, Sendable {
    var rows: [String]
    var asked: CardRequest?
    var aside: CardRequest?
    var problem: CardProblem?
  }

  var motion: Motion {
    func still(_ request: CardRequest?) -> CardRequest? {
      guard var request, var question = request.question else { return request }
      question.ticked = []
      request.ask = .question(question)
      return request
    }
    return Motion(
      rows: rows.map { row in
        if case .step(let step) = row { "\(step.id) \(step.text)" } else { row.id }
      }, asked: still(asked), aside: still(aside), problem: problem)
  }

  /// The one line of a turn without a plan.
  static let soleId = "card-work"
  /// The row a request has to itself.
  static func askId(_ requestId: String) -> String { "asks-\(requestId)" }

  /// The turn whose work the card holds, if any does: the latest one the runtime took, while it runs, while
  /// agents it started still work, or while nobody knows whether it is over. `holding`: an ended one it keeps.
  static func turn(in turns: [Turn], holding: String? = nil) -> Turn? {
    guard let latest = turns.last(where: { !DenseTranscript.isNeverSent($0) }) else { return nil }
    return latest.status != .terminal || DenseTranscript.hasOpenWork(latest) || latest.id == holding
      ? latest : nil
  }

  /// The thread's open requests, oldest first: those the agent waits on, and the questions it does not.
  struct Pending: Equatable, Sendable {
    var waits: [RuntimeRequest]
    var asides: [RuntimeRequest]

    /// `isReadOnly`: nothing asked there can be answered any more.
    init(_ detail: ThreadDetail, isReadOnly: Bool = false) {
      let open =
        isReadOnly
        ? []
        : detail.requests.filter { $0.state == .pending }
          .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
      // With contact lost, nothing can be answered.
      let isLost = WorkCard.turn(in: detail.turns)?.status == .reconciling
      waits = isLost ? [] : open.filter { !AsyncQuestions.isAsync($0.payload) }
      asides = open.filter { AsyncQuestions.isAsync($0.payload) }
    }

    /// The one in view. An answer that is kept waits for the others, so the next one is.
    var asked: RuntimeRequest? { waits.first { !$0.isAnswerKept } ?? waits.first }
    var aside: RuntimeRequest? { asides.first }
  }

  /// What the card needs to say what the thread's requests ask.
  struct Asking {
    var runtime: (RuntimeRequest) -> CardRuntime = { _ in .harness }
    var folder: String? = nil
    /// How far the owner has come through each request's questions, by request id.
    var progress: [String: QuestionProgress] = [:]
    var now = Date.now
    var facts = CardProblem.Facts()
    /// The runtime is trying again by itself: what it says of that.
    var retrying: String? = nil
  }

  /// `isSending`: the owner's message is on its way and nobody has answered for it. `open`: the ids of the
  /// steps, agents and commands that are open.
  static func of(
    _ detail: ThreadDetail, isSending: Bool = false, open: Set<String> = [], asking: Asking = Asking()
  ) -> WorkCard? {
    let held = CardProblem.heldTurn(in: detail, facts: asking.facts)
    let turn = turn(in: detail.turns, holding: held)
    let pending = Pending(detail, isReadOnly: asking.facts.isReadOnly)
    let asks = pending.asked.map { CardRequest.of($0, item: nil, asking: asking).isBlocking } ?? false
    let problem = CardProblem.of(detail, facts: asking.facts, isAsked: asks)
    guard turn != nil || isSending || pending.asked != nil || pending.aside != nil || problem != nil
    else { return nil }

    let ordered = DenseTranscript.drawn(detail.items).enumerated().sorted {
      ($0.element.sequence, $0.offset) < ($1.element.sequence, $1.offset)
    }.map(\.element)
    let tree = DenseTranscript.Tree(ordered)
    func asked(_ request: RuntimeRequest, of all: [RuntimeRequest]) -> Asked {
      let native = CardRequest.nativeItemId(of: request)
      let item = native.flatMap { id in ordered.first { $0.nativeItemId == id } }
      let at = (all.firstIndex { $0.id == request.id } ?? 0) + 1
      return Asked(
        request: CardRequest.of(request, item: item, asking: asking),
        turnId: request.turnId, item: item,
        within: item.map { DenseTranscript.ancestors(of: $0.id, in: ordered, tree: tree) + [$0] } ?? [],
        note: all.count > 1 ? "\(at) of \(all.count)" : nil)
    }

    let first = pending.asked.map { asked($0, of: pending.waits) }
    var card: WorkCard
    var isPlaced = false
    if let turn, turn.status != .submitting {
      let topLevel = ordered.filter { !tree.isChild($0) }
      let keys = DenseTranscript.groupKeys(topLevel)
      let start = keys.firstIndex(of: turn.id) ?? topLevel.count
      let items = zip(topLevel, keys).filter { $0.1 == turn.id && $0.0.role != .user && $0.0.role != .system }
        .map { DenseTranscript.settled($0.0, in: turn) }
      let plan = TurnPlan.of(
        group: turn.id, items: items, earlier: DenseTranscript.plan(of: Array(topLevel[..<start])))
      let builder = Builder(
        turn: turn, tree: tree, items: items, plan: plan, asked: first,
        problem: problem?.isOfTurn == true ? problem : nil,
        retrying: asking.retrying, open: open,
        rows: DenseTranscript.Rows(tree: tree, open: open, tasks: detail.backgroundTasks))
      card = builder.card()
      isPlaced = builder.place != nil
    } else if turn != nil || isSending {
      card = sole(turn?.id, "Sending")
    } else {
      card = WorkCard(turnId: nil, rows: [], top: nil, spoken: "")
    }

    if let first {
      card.asked = first.request
      if !isPlaced { card.append(first, text: first.agentTitle) }
    }
    card.problem = problem
    if let problem, !problem.isOfTurn || turn == nil { card.append(problem) }
    if let aside = pending.aside.map({ asked($0, of: pending.asides) }) {
      card.aside = aside.request
      card.append(aside, text: nil)
    }
    return card
  }

  /// What must be open for the card to draw the row of `itemId`, which has run; nil when it is not the card's
  /// to show.
  static func holders(
    of itemId: String, in detail: ThreadDetail, asking: Asking = Asking()
  ) -> Set<String>? {
    let ordered = DenseTranscript.drawn(detail.items).sorted { $0.sequence < $1.sequence }
    let tree = DenseTranscript.Tree(ordered)
    let agents = Set(DenseTranscript.ancestors(of: itemId, in: ordered, tree: tree).map(\.id))
    for case .step(let step) in of(detail, asking: asking)?.rows ?? [] {
      let open = agents.union([step.id, DenseTranscript.earlierId(step.id)])
      let rows = of(detail, open: open, asking: asking)?.rows ?? []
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

  /// A request with a line to itself: by its agent's name, else in its own words.
  private mutating func append(_ asked: Asked, text: String?) {
    let row = asked.row(id: Self.askId(asked.request.id), text: text ?? asked.request.title, weight: .current)
    rows += [.step(row), .request(asked.under(row))]
    let words = asked.spoken(in: row)
    spoken = spoken.isEmpty ? words : "\(spoken). \(words)"
    if asked.request.isBlocking || top == nil { top = row.id }
  }
}

extension WorkCard {
  /// Something wrong that is not about the turn: a line of its own.
  fileprivate mutating func append(_ problem: CardProblem) {
    let mark: Mark =
      switch problem.kind {
      case .restart: .asks(.approve)
      case .readOnly, .connection: .step(.bar)
      default: .problem
      }
    let row = Step(
      id: "problem", text: problem.title, mark: mark, weight: .current, isWhole: true,
      isNotice: mark == .step(.bar))
    rows.append(.step(row))
    if problem.hasMore { rows.append(.problem(problem)) }
    spoken = [spoken, problem.spoken].filter { !$0.isEmpty }.joined(separator: ". ")
    if problem.needsOwner && asked?.isBlocking != true || top == nil { top = row.id }
  }
}

/// A request in view, and what the card knows of where it came from.
private struct Asked {
  var request: CardRequest
  var turnId: String?
  /// The item it names.
  var item: DisplayItem?
  /// That item under the agents it runs in, from the innermost.
  var within: [DisplayItem]
  var note: String?

  var mark: WorkCard.Mark { request.isBlocking || request.canDismiss ? .asks(request.state) : .step(.bar) }

  /// The outermost agent it came from.
  var agentTitle: String? {
    guard within.count > 1, let agent = within.dropLast().last ?? within.first else { return nil }
    return DenseTranscript.agentTitle(of: agent)
  }

  func row(id: String, text: String, weight: WorkCard.Step.Weight) -> WorkCard.Step {
    WorkCard.Step(id: id, text: text, mark: mark, weight: weight, note: note, isWhole: text == request.title)
  }

  /// As it is said under `row`, whose words need not be said twice.
  func under(_ row: WorkCard.Step) -> CardRequest {
    var request = request
    if row.text == request.title { request.saysTitle = false }
    return request
  }

  func spoken(in row: WorkCard.Step) -> String {
    row.text == request.title ? row.spoken : "\(row.spoken). \(request.title)"
  }
}

/// Makes the rows of one turn's card.
private struct Builder {
  let turn: Turn
  let tree: DenseTranscript.Tree
  let items: [DisplayItem]
  let plan: TurnPlan?
  let asked: Asked?
  /// What stopped this turn.
  let problem: CardProblem?
  let retrying: String?
  let open: Set<String>
  let rows: DenseTranscript.Rows

  /// The turn itself goes on: not only agents it started, and its state is known.
  private var runs: Bool { DenseTranscript.runningStatuses.contains(turn.status) }
  /// It has just ended, and its card stands still for a moment.
  private var settles: Bool {
    turn.status == .terminal && !DenseTranscript.hasOpenWork(turn) && problem == nil
  }
  /// How it ended, where that is more than its plan says.
  private var ending: WorkCard.Mark? {
    switch turn.outcome {
    case .failed?: return .problem
    case .cancelled?: return .step(.bar)
    default: return nil
    }
  }

  /// Without a plan, the turn itself has a row to say how it is, or what stopped it: not once only its agents
  /// go on.
  private var isSaid: Bool { turn.status != .terminal || agents.isEmpty || problem != nil }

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

  /// The row its request opens in: the agent's or the step's that it came from, where it names one, else the
  /// current one. Nil when it is none of this turn's.
  var place: String? {
    guard let asked else { return nil }
    let within = Set(asked.within.map(\.id))
    if let agent = agents.first(where: { within.contains($0.id) }) { return agent.id }
    // An agent of an earlier turn, or one that has ended.
    if asked.within.count > 1 { return nil }
    if let turnId = asked.turnId, turnId != turn.id { return nil }
    guard let plan else { return isSaid ? WorkCard.soleId : nil }
    if let item = asked.item, let step = plan.steps.first(where: { $0.items.contains { $0.id == item.id } }) {
      return step.id
    }
    return current(in: plan).map { plan.steps[$0].id }
  }

  func card() -> WorkCard {
    let place = place
    /// It waits for the owner without saying what for.
    let waits = asked == nil && turn.status == .waitingForUser
    /// What stands under the row `id`: its request, or what it is doing.
    func under(_ row: WorkCard.Step, _ doing: WorkCard.Doing?) -> WorkCard.Row? {
      if row.id == place, let asked { return .request(asked.under(row)) }
      if row.weight == .current, let problem { return .problem(problem) }
      return doing.map(WorkCard.Row.doing)
    }
    func say(_ row: WorkCard.Step) -> String {
      if row.id == place, let asked { return asked.spoken(in: row) }
      if row.weight == .current, let problem {
        return row.text == problem.title ? problem.spoken : "\(row.spoken). \(problem.spoken)"
      }
      return row.spoken
    }
    var result: [WorkCard.Row] = []
    var top: String?
    var spoken: [String] = []
    if let plan {
      let at = current(in: plan)
      for (index, step) in plan.steps.enumerated() {
        let isCurrent = index == at
        var row = WorkCard.Step(
          id: step.id, text: step.text, mark: isCurrent && waits ? .asks(.reply) : WorkCard.Mark(step.mark),
          weight: isCurrent && step.mark != .done ? .current : .muted,
          place: "Step \(index + 1) of \(plan.steps.count)")
        let isAsked = step.id == place
        if isAsked, let asked { (row.mark, row.weight, row.note) = (asked.mark, .current, asked.note) }
        if isCurrent, settles, let ending { row.mark = ending }
        if isCurrent, let problem {
          (row.weight, row.mark) = (.current, problem.kind == .lostContact ? row.mark : .problem)
        }
        // Work from before any step began shows with the first.
        let work = finished(index == 0 ? plan.loose + step.items : step.items)
        row.canOpen = !work.isEmpty
        result.append(.step(row))
        if row.canOpen, open.contains(step.id) { result += opened(work) }
        guard isCurrent || isAsked else { continue }
        top = isAsked ? step.id : top ?? plan.steps[max(0, index - 1)].id
        spoken.append(say(row))
        var command = isCurrent ? doing(under: "plan-\(turn.id)", waits: waits) : nil
        command?.planStepId = step.id
        if let under = under(row, command) { result.append(under) }
      }
    } else if isSaid {
      let work = finished(items)
      let isKnown = turn.status != .reconciling
      var step = WorkCard.Step(
        id: WorkCard.soleId, text: isKnown ? "Working" : "Outcome unknown",
        mark: isKnown
          ? waits ? .asks(.reply) : settles ? ending ?? .step(.check) : .step(.working) : .step(.unknownRing),
        weight: .current,
        canOpen: !work.isEmpty)
      if let asked, step.id == place {
        // Its request says more than "Working".
        (step.text, step.mark, step.note) = (asked.request.title, asked.mark, asked.note)
        step.isWhole = true
      } else if let problem {
        (step.text, step.isWhole) = (problem.title, true)
        if problem.kind != .lostContact { step.mark = .problem }
      }
      result.append(.step(step))
      top = step.id
      spoken.append(step.mark == .step(.working) ? step.text : say(step))
      if step.canOpen, open.contains(step.id) { result += latest(of: work, in: step.id) }
      if let under = under(step, doing(under: step.id, waits: waits)) { result.append(under) }
    } else if let step = ran {
      result.append(.step(step))
      if open.contains(step.id) { result += latest(of: finished(items), in: step.id) }
    }
    for agent in agents {
      let work = finished(tree.children(of: agent))
      var step = WorkCard.Step(
        id: agent.id, text: DenseTranscript.agentTitle(of: agent), mark: .step(.working), weight: .ink,
        canOpen: !work.isEmpty)
      let isAsked = agent.id == place
      if isAsked, let asked { (step.mark, step.weight, step.note) = (asked.mark, .current, asked.note) }
      result.append(.step(step))
      if step.canOpen, open.contains(step.id) { result += opened(work) }
      let command = command(in: tree.children(of: agent))
      let now = command.map { doing($0, under: agent.id) } ?? word("Working", under: agent.id)
      if let under = under(step, now) { result.append(under) }
      spoken.append(say(step))
      top = isAsked ? agent.id : top ?? agent.id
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
  private func current(in plan: TurnPlan) -> Int? {
    if turn.status == .reconciling || turn.status == .terminal && problem != nil || settles {
      return plan.steps.lastIndex { $0.mark == .unknown || $0.mark == .unfinished }
        ?? plan.steps.lastIndex { $0.mark == .done } ?? 0
    }
    guard runs else { return nil }
    return plan.steps.lastIndex { $0.mark == .running } ?? plan.steps.lastIndex { $0.mark == .done } ?? 0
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
  private func doing(under id: String, waits: Bool) -> WorkCard.Doing? {
    if turn.status == .stopping { return word("Stopping", under: id) }
    // Its words go and their line stays, so nothing moves.
    if settles {
      return plan != nil || items.contains(where: DenseTranscript.isCountedStep) ? word("", under: id) : nil
    }
    guard runs else { return nil }
    if let retrying { return word(retrying, under: id) }
    if let command = command(in: items) {
      var doing = doing(command, under: id)
      if waits { doing.startedAt = nil }
      return doing
    }
    if waits { return word("Waiting for you", under: id) }
    if plan != nil { return word(WorkCard.Doing.working, under: id) }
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
