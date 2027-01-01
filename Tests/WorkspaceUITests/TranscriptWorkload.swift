import Foundation
import WorkspaceProtocol

/// The SplitMix64 generator: one seed gives the same numbers on every machine and toolchain.
struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var mixed = state
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }
}

/// A thread made from a seed, for the tests that count and time the transcript: its rows as a read gives
/// them, what is open in it, and the events that end its last turn. Equal arguments give equal content.
struct TranscriptWorkload {
  /// What the turns hold beside a message, tools and a reply.
  enum Mix: String, CaseIterable {
    case prose, markdown, tools, plan, agents, noisyCommand, fileApproval
  }

  let detail: ThreadRead.Result
  /// The last ended turn's line, and in `agents` its two agents.
  let opened: Set<String>
  /// The last turn's reply as it streams, a new command as it runs, and the turn's end.
  let events: [AdapterEvent]

  init(
    seed: UInt64, turns: Int, toolsPerTurn: Int, textLength: Int, mix: Mix,
    thread: String = "workload-\(UUID().uuidString)"
  ) {
    precondition(turns >= 1 && toolsPerTurn >= 3)
    var maker = Maker(
      words: SplitMix64(seed: seed), thread: thread, toolsPerTurn: toolsPerTurn, textLength: textLength,
      mix: mix)
    for number in 1...turns { maker.addTurn(number, isLast: number == turns) }
    // Before the events, which move the clock on.
    detail = ThreadRead.Result(
      thread: ConversationThread(
        id: thread, connectionId: Maker.connection, nativeThreadId: "n-\(thread)", title: "Workload",
        createdAt: Maker.began, updatedAt: maker.time, model: "opus", permission: "acceptEdits"),
      turns: maker.turns, items: maker.items, requests: maker.requests)
    let ended = turns - 1
    opened =
      ended == 0 ? [] : mix == .agents ? ["t\(ended)", "g\(ended).1", "g\(ended).2"] : ["t\(ended)"]
    events = maker.events(ofTurn: turns)
  }

  /// Every block kind the parser makes: headings, a paragraph with inline markup, a nested ordered
  /// list, a task list, a quote, a table, fenced code and a break.
  static let everyKind = """
    # Release notes

    The build **passes** on both targets, `swift test` is green, and [the docs](https://example.com) \
    say why.

    ## What changed

    1. The parser
       - reads nested lists
         - three levels deep
    2. The views

    - [x] Headings
    - [ ] Tables

    > A quote with *emphasis*
    > over two lines.

    | Target | Time | Result |
    | :----- | ---: | :----: |
    | macOS | 12 s | pass |
    | iOS | 31 s | pass |

    ```swift
    let package = Package(name: "b4app")
    ```

    ---

    Done.
    """
}

/// Builds a workload's rows in the order they are written, a second apart.
private struct Maker {
  static let connection = "claude-1"
  static let began = "2026-12-27T10:00:00.000Z"
  private static let start = Timestamp.date(from: began)!
  private static let generation = 1
  private static let deltas = 24
  private static let vocabulary = [
    "index", "query", "table", "reads", "every", "stored", "row", "before", "the", "next", "write", "lands",
    "and", "keeps", "its", "order", "while", "another", "device", "asks", "for", "changes", "since", "last",
    "sync", "so", "nothing", "waits", "on", "a", "slow", "server",
  ]

  var words: SplitMix64
  let thread: String
  let toolsPerTurn: Int
  let textLength: Int
  let mix: TranscriptWorkload.Mix
  var turns: [Turn] = []
  var items: [DisplayItem] = []
  var requests: [RuntimeRequest] = []
  private var seconds = 0

  init(words: SplitMix64, thread: String, toolsPerTurn: Int, textLength: Int, mix: TranscriptWorkload.Mix) {
    self.words = words
    self.thread = thread
    self.toolsPerTurn = toolsPerTurn
    self.textLength = textLength
    self.mix = mix
  }

  var time: String { Timestamp.string(from: Self.start.addingTimeInterval(Double(seconds))) }

  private mutating func tick() -> String {
    seconds += 1
    return time
  }

  // MARK: text

  private mutating func word() -> String {
    Self.vocabulary[Int(words.next() % UInt64(Self.vocabulary.count))]
  }

  /// Plain words of exactly `count` characters.
  private mutating func text(_ count: Int) -> String {
    var text = word()
    // Kept as it grows: counting the whole text for each word would be quadratic.
    var length = text.count
    while length < count {
      let next = word()
      text += " " + next
      length += 1 + next.count
    }
    text = String(text.prefix(count))
    // Cut at a space, it would end in one.
    if text.last == " " { text = text.dropLast() + "s" }
    return text
  }

  /// `count` characters, newlines included, in lines of 80.
  private mutating func lines(_ count: Int) -> String {
    var characters = Array(text(count))
    for index in stride(from: 80, to: count, by: 81) { characters[index] = "\n" }
    return String(characters)
  }

  private mutating func reply() -> String {
    guard mix == .markdown else { return text(textLength) }
    var reply = TranscriptWorkload.everyKind
    while reply.count < textLength { reply += "\n\n" + TranscriptWorkload.everyKind }
    return reply
  }

  // MARK: rows

  private mutating func item(
    _ id: String, turn: String, native: String? = nil, role: DisplayItemRole = .tool, type: String,
    payload: [String: JSONValue]
  ) -> DisplayItem {
    DisplayItem(
      id: id, threadId: thread, turnId: turn, nativeItemId: native ?? "n-\(id)", role: role, type: type,
      payload: .object(payload), sequence: items.count + 1, provenance: .live, createdAt: tick())
  }

  mutating func addTurn(_ number: Int, isLast: Bool) {
    let id = "t\(number)"
    let created = tick()
    items.append(
      item("u\(number)", turn: id, role: .user, type: "userMessage", payload: ["text": .string(text(40))]))
    var steps: [PlanStep] = []
    if mix == .plan { steps = addPlan(number, turn: id) }
    if mix == .agents { addAgents(number, turn: id) }
    for place in 1...toolsPerTurn {
      let step = steps.isEmpty ? nil : steps[place <= 2 ? 0 : 1]
      addTool(place, of: number, turn: id, step: step)
    }
    let said = isLast ? "" : reply()
    items.append(
      item("a\(number)", turn: id, role: .assistant, type: "agentMessage", payload: ["text": .string(said)]))
    let status: TurnStatus = !isLast ? .terminal : mix == .fileApproval ? .waitingForUser : .running
    if isLast, mix == .fileApproval { addRequest(turn: id) }
    turns.append(
      Turn(
        id: id, threadId: thread, operationId: "op-\(id)", nativeTurnId: "n-\(id)", status: status,
        submission: .acknowledged, outcome: isLast ? nil : .completed, createdAt: created, updatedAt: tick()))
  }

  private mutating func addPlan(_ number: Int, turn: String) -> [PlanStep] {
    let list = TaskList(steps: [
      .init(text: text(24), status: .completed), .init(text: text(24), status: .inProgress),
    ])
    var plan = item(
      "p\(number)", turn: turn, native: TaskList.nativeItemId(turn: "n-\(turn)"), type: TaskList.itemType,
      payload: [:])
    plan.payload = list.payload
    items.append(plan)
    return list.steps.enumerated().map { PlanStep(index: $0.offset, text: $0.element.text) }
  }

  /// An agent, the agent it started, and the one command that ran.
  private mutating func addAgents(_ number: Int, turn: String) {
    for depth in 1...2 {
      var payload: [String: JSONValue] = [
        "agent": true, "title": .string(text(24)), "status": "completed",
      ]
      if depth == 2 { payload["parentNativeItemId"] = .string("n-g\(number).1") }
      items.append(item("g\(number).\(depth)", turn: turn, type: "subAgent", payload: payload))
    }
    let payload: [String: JSONValue] = [
      "command": .string("run \(word())"), "status": "completed",
      "aggregatedOutput": .string(text(textLength)),
      "parentNativeItemId": .string("n-g\(number).2"),
    ]
    items.append(item("g\(number).3", turn: turn, type: "commandExecution", payload: payload))
  }

  private mutating func addTool(_ place: Int, of number: Int, turn: String, step: PlanStep?) {
    let status = place == toolsPerTurn ? "inProgress" : place == 2 ? "failed" : "completed"
    let isClaude = mix == .tools || mix == .fileApproval
    var payload: [String: JSONValue] = ["status": .string(status)]
    if isClaude {
      // Counted back from the running one, which is an edit: what `fileApproval` asks about.
      let name = ["Edit", "Read", "Bash"][(toolsPerTurn - place) % 3]
      payload["name"] = .string(name)
      payload["input"] = input(of: name)
    } else {
      payload["command"] = .string("run \(word())")
    }
    if status != "inProgress" {
      let output = mix == .noisyCommand && place == 1 ? lines(20 * textLength) : text(textLength)
      payload[isClaude ? "output" : "aggregatedOutput"] = .string(output)
    }
    if let step { payload[PlanStep.payloadKey] = step.json }
    items.append(
      item(
        "s\(number).\(place)", turn: turn, type: isClaude ? "toolUse" : "commandExecution", payload: payload))
  }

  private mutating func input(of name: String) -> JSONValue {
    switch name {
    case "Bash": return ["command": .string(text(textLength))]
    case "Read": return ["file_path": .string(text(textLength))]
    default:
      return [
        "file_path": .string(text(textLength)), "old_string": .string(text(textLength)),
        "new_string": .string(text(textLength)),
      ]
    }
  }

  /// Asks for the turn's running edit.
  private mutating func addRequest(turn: String) {
    guard let tool = items.last(where: { $0.type == "toolUse" }), let native = tool.nativeItemId,
      let input = tool.payload["input"]
    else { return }
    let asked = tick()
    requests.append(
      RuntimeRequest(
        id: "r1", nativeRequestId: "n-r1", threadId: thread, turnId: turn,
        adapterGeneration: Self.generation, kind: .toolPermission,
        payload: [
          "answerable": true,
          "request": ["toolName": "Edit", "toolUseId": .string(native), "input": input],
        ], createdAt: asked, updatedAt: asked))
  }

  // MARK: events

  mutating func events(ofTurn number: Int) -> [AdapterEvent] {
    guard var turn = turns.last, var answer = items.last else { return [] }
    var events: [AdapterEvent] = []

    let reply = Array(reply())
    for part in 0..<Self.deltas {
      // Under 24 characters, some of the parts are empty.
      let range = part * reply.count / Self.deltas..<(part + 1) * reply.count / Self.deltas
      events.append(
        event(
          .messageDelta, turn: turn, item: answer.nativeItemId,
          payload: ["delta": .string(String(reply[range]))]))
    }

    let output = text(textLength)
    var payload: [String: JSONValue] = ["command": .string("run \(word())"), "status": "inProgress"]
    payload[PlanStep.payloadKey] = items.last { $0.planStep != nil }?.planStep?.json
    var tool = item("s\(number).new", turn: turn.id, type: "commandExecution", payload: payload)
    events.append(event(.toolStarted, turn: turn, row: tool))
    for part in 1...3 {
      payload["aggregatedOutput"] = .string(String(output.prefix(part * output.count / 4)))
      tool.payload = .object(payload)
      events.append(event(.toolStarted, turn: turn, row: tool))
    }
    payload["aggregatedOutput"] = .string(output)
    payload["status"] = "completed"
    tool.payload = .object(payload)
    events.append(event(.toolCompleted, turn: turn, row: tool))

    answer.payload = ["text": .string(String(reply))]
    events.append(event(.messageCompleted, turn: turn, row: answer))

    turn.status = .terminal
    turn.outcome = .completed
    turn.updatedAt = tick()
    events.append(event(.turnFinished, turn: turn, payload: ["turn": try! JSONValue(encoding: turn)]))
    return events
  }

  private mutating func event(_ kind: EventKind, turn: Turn, row: DisplayItem) -> AdapterEvent {
    event(
      kind, turn: turn, item: row.nativeItemId, payload: ["displayItem": try! JSONValue(encoding: row)])
  }

  private mutating func event(
    _ kind: EventKind, turn: Turn, item: String? = nil, payload: JSONValue
  ) -> AdapterEvent {
    var ids = ["threadId": "n-\(thread)"]
    ids["turnId"] = turn.nativeTurnId
    ids["itemId"] = item
    return AdapterEvent(
      kind: kind, connectionId: Self.connection, threadId: thread, turnId: turn.id, nativeIds: ids,
      adapterGeneration: Self.generation, at: tick(), payload: payload)
  }
}
