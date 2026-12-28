import Foundation
import WorkspaceProtocol

@testable import WorkspaceUI

/// Turns and their items for the Mac's card and line, numbered in the order they are written.
enum CardFixture {
  static let began = "2026-12-27T10:00:00.000Z"
  static let steps = ["Find the slow query", "Add an index", "Run the sync tests", "Compare the timings"]

  static func time(_ seconds: Int) -> String {
    Timestamp.string(from: Timestamp.date(from: began)!.addingTimeInterval(Double(seconds)))
  }

  static func item(
    _ id: String, turn: String? = "t1", role: DisplayItemRole = .tool, type: String,
    payload: [String: JSONValue] = [:], step: Int? = nil, parent: String? = nil, at: Int = 0
  ) -> DisplayItem {
    var payload = payload
    if let step { payload[PlanStep.payloadKey] = PlanStep(index: step, text: steps[step]).json }
    if let parent { payload["parentNativeItemId"] = .string("n-\(parent)") }
    return DisplayItem(
      id: id, threadId: "t1", turnId: turn, nativeItemId: "n-\(id)", role: role, type: type,
      payload: .object(payload), sequence: 0, provenance: .live, createdAt: time(at))
  }

  static func user(
    _ id: String = "u", turn: String? = "t1", _ text: String = "Sync feels slow. Fix it.",
    failure: TurnFailure? = nil
  ) -> DisplayItem {
    var payload: [String: JSONValue] = ["text": .string(text)]
    if let failure { payload[TurnFailure.payloadKey] = .string(failure.rawValue) }
    return item(id, turn: turn, role: .user, type: "userMessage", payload: payload)
  }

  static func says(_ id: String, turn: String? = "t1", _ text: String? = nil, step: Int? = nil) -> DisplayItem
  {
    item(
      id, turn: turn, role: .assistant, type: "agentMessage",
      payload: ["text": .string(text ?? "Says \(id).")],
      step: step)
  }

  static func thought(_ id: String, step: Int? = nil) -> DisplayItem {
    item(id, role: .assistant, type: "reasoning", payload: ["text": "Thinking."], step: step)
  }

  static func runs(
    _ id: String, turn: String? = "t1", _ command: String? = nil, status: String = "completed",
    step: Int? = nil, parent: String? = nil, at: Int = 0, took: Int = 4
  ) -> DisplayItem {
    var payload: [String: JSONValue] = [
      "command": .string(command ?? "run \(id)"), "status": .string(status), "output": "ok",
    ]
    if status != "inProgress" { payload["endedAt"] = .string(time(at + took)) }
    return item(
      id, turn: turn, type: "commandExecution", payload: payload, step: step, parent: parent, at: at)
  }

  static func agent(
    _ id: String, turn: String? = "t1", _ title: String = "check the hub's query",
    status: String = "inProgress", step: Int? = nil
  ) -> DisplayItem {
    item(
      id, turn: turn, type: "subAgent",
      payload: ["agent": true, "title": .string(title), "status": .string(status)], step: step)
  }

  /// `done` steps are, then `running` ones are under way, then the rest are to come.
  static func plan(
    _ id: String = "plan", turn: String? = "t1", done: Int, running: Int = 0, _ steps: [String] = steps
  ) -> DisplayItem {
    let list = TaskList(
      steps: steps.enumerated().map { index, text in
        .init(text: text, status: index < done ? .completed : index < done + running ? .inProgress : .pending)
      })
    var item = item(id, turn: turn, type: TaskList.itemType)
    item.payload = list.payload
    return item
  }

  static func gaveUp(turn: String = "t1") -> DisplayItem {
    item(
      "gave-up", turn: turn, role: .system, type: DenseTranscript.abandonedType,
      payload: ["text": "Nobody knows how this turn ended."])
  }

  static func turn(
    _ id: String = "t1", _ status: TurnStatus = .running, _ outcome: TurnOutcome? = nil, openWork: Int = 0,
    took: Int = 130, submission: SubmissionState = .acknowledged
  ) -> Turn {
    Turn(
      id: id, threadId: "t1", operationId: "op-\(id)", nativeTurnId: "n-\(id)", status: status,
      submission: submission, outcome: outcome, openWork: openWork, createdAt: began, updatedAt: time(took))
  }

  static func ended(
    _ outcome: TurnOutcome? = .completed, _ id: String = "t1", openWork: Int = 0, took: Int = 130,
    submission: SubmissionState = .acknowledged
  ) -> Turn {
    turn(id, .terminal, outcome, openWork: openWork, took: took, submission: submission)
  }

  static func numbered(_ items: [DisplayItem]) -> [DisplayItem] {
    items.enumerated().map { index, item in
      var item = item
      item.sequence = index + 1
      return item
    }
  }

  static func detail(
    _ turns: [Turn], _ items: [DisplayItem], requests: [RuntimeRequest] = []
  ) -> ThreadDetail {
    ThreadDetail(
      thread: PhoneFixture.thread("t1", owner: nil), turns: turns, items: numbered(items), requests: requests)
  }

  static func entries(
    _ turns: [Turn], _ items: [DisplayItem], open: Set<String> = []
  ) -> [DenseTranscript.Entry] {
    DenseTranscript.entries(items: numbered(items), turns: turns, open: open, form: .card)
  }

  static func request(
    _ id: String = "r1", kind: RuntimeRequestKind, turn: String? = "t1",
    state: RuntimeRequestState = .pending,
    _ details: [String: JSONValue], at: Int = 0
  ) -> RuntimeRequest {
    RuntimeRequest(
      id: id, nativeRequestId: "n-\(id)", threadId: "t1", turnId: turn, adapterGeneration: 1, kind: kind,
      state: state, payload: ["answerable": true, "request": .object(details)], createdAt: time(at))
  }

  /// A question the agent waits on, with two choices.
  static func question(
    _ id: String = "r1", multi: Bool = false, more: [JSONValue] = [], item: String? = nil
  ) -> RuntimeRequest {
    let first: JSONValue = [
      "id": "q0", "question": "Keep the old index?", "multiSelect": .bool(multi),
      "options": [
        ["label": "Remove it", "description": "The new index covers every query that used it."],
        [
          "label": "Keep it for one release",
          "description": "Safer to roll back. Writes stay a little slower.",
        ],
      ],
    ]
    var details: [String: JSONValue] = ["questions": .array([first] + more)]
    if let item { details["toolUseId"] = .string("n-\(item)") }
    return request(id, kind: .userQuestion, details)
  }

  /// One of Codex's that it does not wait on.
  static func aside(_ id: String = "r9", turn: String = "t1") -> RuntimeRequest {
    request(
      id, kind: .userQuestion, turn: turn,
      [
        "async": true, "itemId": "n-m1",
        "questions": [["id": "q0", "title": "Keep the old index?", "options": ["Remove it", "Keep it"]]],
      ])
  }

  static func payload(_ payload: JSONValue, with more: [String: JSONValue]) -> JSONValue {
    .object((payload.objectValue ?? [:]).merging(more) { $1 })
  }

  static func ids(_ entries: [DenseTranscript.Entry]) -> [String] { entries.map(\.id) }
  static func stepId(_ index: Int, turn: String = "t1") -> String { "plan-\(turn)-\(steps[index])#1" }

  /// A finished turn: four steps, two messages on the way, a reply.
  static let finished: [DisplayItem] = [
    user(), thought("think"), plan(done: 4), runs("c1", "rg -n \"changes\" Sources/Sync", step: 0),
    says("m1", "Found it. Each push reads the whole change table.", step: 0),
    runs("c2", "swift build", step: 1, took: 31), says("m2", "Now the tests.", step: 1),
    runs("c3", "swift test --filter SyncTests", step: 2, took: 43),
    runs("c4", "swift run sync-bench --rounds 20", step: 3),
    says("reply", "Sync is fast again: 40 ms, down from 2.1 s.", step: 3),
  ]

  /// The same turn at its third step.
  static let working: [DisplayItem] = [
    user(), thought("think"), plan(done: 2, running: 1),
    runs("c1", "rg -n \"changes\" Sources/Sync", step: 0),
    says("m1", "Found it. Each push reads the whole change table.", step: 0),
    runs("c2", "swift build", step: 1, took: 31), says("m2", "Now the tests.", step: 1),
    runs("c3", "swift test --filter SyncTests", status: "inProgress", step: 2, at: 60),
  ]
}
