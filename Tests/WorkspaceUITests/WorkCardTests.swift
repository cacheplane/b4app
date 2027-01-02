import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The rows of the Mac's card for a thread's latest turn.
@Suite struct WorkCardTests {
  typealias F = CardFixture

  private func made(
    _ turns: [Turn], _ items: [DisplayItem], open: Set<String> = [], sending: Bool = false,
    requests: [RuntimeRequest] = []
  ) -> WorkCard? {
    WorkCard.of(F.detail(turns, items, requests: requests), isSending: sending, open: open)
  }

  /// A row a line: "✓ Add an index", "* Run the sync tests", "  swift test".
  private func drawn(_ card: WorkCard?) -> [String] {
    (card?.rows ?? []).map { row in
      switch row {
      case .step(let step):
        let mark: String
        switch step.mark {
        case .todo: mark = "."
        case .asks(.approve): mark = "="
        case .asks: mark = "?"
        case .step(.check): mark = "✓"
        case .step(.working): mark = "*"
        case .step(.bar): mark = "-"
        case .step: mark = "o"
        case .problem: mark = "x"
        }
        return "\(mark) \(step.text)"
      case .earlier(let earlier): return "+ \(earlier.text)"
      case .work(let entry): return "| \(entry.id)"
      case .doing(let doing): return "  \(doing.text)"
      case .request(let request): return "! \(request.title)"
      case .problem(let problem): return "# \(problem.title)"
      }
    }
  }

  private func notes(_ card: WorkCard?) -> [String] {
    (card?.rows ?? []).compactMap { if case .step(let step) = $0 { step.note } else { nil } }
  }

  private func request(
    _ kind: RuntimeRequestKind, state: RuntimeRequestState = .pending, _ details: [String: JSONValue] = [:]
  ) -> RuntimeRequest {
    F.request(kind: kind, state: state, details)
  }

  @Test func everyStepIsALineWithTheCommandUnderTheCurrentOne() throws {
    let card = try #require(made([F.turn()], F.working))
    #expect(
      drawn(card) == [
        "✓ Find the slow query", "✓ Add an index", "* Run the sync tests", "  swift test --filter SyncTests",
        ". Compare the timings",
      ])
    #expect(card.spoken == "Step 3 of 4, Run the sync tests, running")
    #expect(card.top == F.stepId(1))
    guard case .doing(let doing) = card.rows[3], case .step(let done) = card.rows[0],
      case .step(let current) = card.rows[2], case .step(let next) = card.rows[4]
    else { Issue.record("other rows"); return }
    #expect(doing.isMono && doing.startedAt == F.time(60))
    #expect([done.weight, current.weight, next.weight] == [.muted, .current, .muted])
    // Only what has work to show opens.
    #expect([done.canOpen, current.canOpen, next.canOpen] == [true, false, false])
  }

  @Test func betweenCommandsTheRowStays() {
    var items = F.working
    items[7] = F.runs("c3", step: 2)
    #expect(drawn(made([F.turn()], items))[3] == "  Working")
    #expect(drawn(made([F.turn("t1", .stopping)], F.working))[3] == "  Stopping")
    // Every step is done and it goes on: the last one keeps the row.
    items[2] = F.plan(done: 4)
    #expect(drawn(made([F.turn()], items)).suffix(2) == ["✓ Compare the timings", "  Working"])
    // Nothing has begun.
    items = [F.user(), F.plan(done: 0)]
    #expect(drawn(made([F.turn()], items)).prefix(2) == [". Find the slow query", "  Working"])
  }

  @Test func aStepOpensToWhatRanInIt() {
    let open = drawn(made([F.turn()], F.working, open: [F.stepId(0), F.stepId(2)]))
    #expect(open.prefix(4) == ["✓ Find the slow query", "| think", "| c1", "✓ Add an index"])
    // What runs now is said under the step, not among what ran.
    #expect(!open.contains("| c3"))
  }

  @Test func withoutAPlanItIsOneLineAndTheCommand() throws {
    let running = F.runs("c2", "swift build\n  --verbose", status: "inProgress")
    #expect(drawn(made([F.turn()], [F.user()])) == ["* Working"])
    let items = [F.user(), F.runs("c1"), running]
    let one = try #require(made([F.turn()], items))
    #expect(drawn(one) == ["* Working", "  swift build"])
    #expect(one.spoken == "Working")
    // Between commands the last one stays with the time it took, so the card keeps its height.
    let between = try #require(made([F.turn()], [F.user(), F.runs("c1", took: 31)]))
    guard case .doing(let doing) = between.rows[1] else { Issue.record("no row"); return }
    #expect(doing.text == "run c1" && doing.startedAt == nil && doing.seconds == 31)
    let many = [F.user()] + (1...26).map { F.runs("c\($0)") } + [running]
    let open = drawn(made([F.turn()], many, open: [WorkCard.soleId]))
    #expect(open == ["* Working", "+ 18 earlier"] + (19...26).map { "| c\($0)" } + ["  swift build"])
  }

  @Test func aMessageOnItsWaySaysSending() {
    #expect(drawn(made([], [], sending: true)) == ["* Sending"])
    #expect(drawn(made([F.ended()], F.finished, sending: true)) == ["* Sending"])
    #expect(drawn(made([F.turn("t1", .submitting)], [F.user()])) == ["* Sending"])
    // One that joins a turn changes nothing.
    #expect(made([F.turn()], F.working, sending: true) == made([F.turn()], F.working))
  }

  @Test func anAgentHasALineOfItsOwn() {
    var items = F.working
    items[7] = F.agent("a1", step: 2)
    #expect(
      drawn(made([F.turn()], items)).suffix(5) == [
        "* Run the sync tests", "  Working", ". Compare the timings", "* Agent: check the hub's query",
        "  Working",
      ])
    items += [
      F.runs("c8", "ls Hub", parent: "a1"),
      F.runs("c9", "psql -c explain", status: "inProgress", parent: "a1"),
    ]
    #expect(
      drawn(made([F.turn()], items, open: ["a1"])).suffix(3) == [
        "* Agent: check the hub's query", "| c8", "  psql -c explain",
      ])
  }

  @Test func anAgentThatOutlivesTheReplyKeepsTheCard() {
    let turn = F.ended(openWork: 1)
    var items = F.finished
    items.insert(F.agent("a1", step: 3), at: 8)
    #expect(
      drawn(made([turn], items)) == F.steps.map { "✓ \($0)" } + [
        "* Agent: check the hub's query", "  Working",
      ])
    #expect(drawn(made([turn], [F.user(), F.agent("a1"), F.says("reply")])).count == 2)
    // A newer message has the card, and with nothing at work there is none.
    #expect(drawn(made([turn, F.turn("t2")], items + [F.user("u2", turn: "t2")])) == ["* Working"])
    #expect(made([F.ended()], F.finished) == nil)
    #expect(made([], []) == nil)
  }

  /// The transcript leaves the turn's work to the card for as long as the card has the turn.
  @Test func whatRanCanBeOpenedWhileOnlyAgentsWork() throws {
    let turn = F.ended(openWork: 1)
    let items = [F.user(), F.runs("c1"), F.runs("c2"), F.agent("a1"), F.says("reply")]
    let card = try #require(made([turn], items))
    #expect(drawn(card) == ["✓ 2 steps", "* Agent: check the hub's query", "  Working"])
    // The agent is what goes on: it is what is kept in view and spoken.
    #expect(card.top == "a1" && card.spoken == "Agent: check the hub's query, running")
    #expect(
      drawn(made([turn], items, open: [WorkCard.soleId])).prefix(3) == ["✓ 2 steps", "| c1", "| c2"])
    #expect(WorkCard.holders(of: "c1", in: F.detail([turn], items))?.contains(WorkCard.soleId) == true)
    let many = [F.user()] + (1...10).map { F.runs("c\($0)") } + [F.agent("a1")]
    #expect(WorkCard.holders(of: "c1", in: F.detail([turn], many)) != nil)
    #expect(drawn(made([F.ended(.cancelled, openWork: 1)], items)).first == "- 2 steps")

    // A plan's step the turn left open has what ran in it too.
    var planned = F.working
    planned[7] = F.runs("c3", step: 2)
    planned.append(F.agent("a1", step: 2))
    #expect(
      drawn(made([turn], planned, open: [F.stepId(2)])).suffix(5) == [
        "- Run the sync tests", "| c3", ". Compare the timings", "* Agent: check the hub's query",
        "  Working",
      ])
    #expect(WorkCard.holders(of: "c3", in: F.detail([turn], planned)) != nil)
  }

  @Test func aSendThatNeverLeftTakesNothingFromTheTurnBefore() {
    let turns = [F.ended(openWork: 1), F.ended(.failed, "t2", submission: .prepared)]
    let items = [F.user(), F.agent("a1"), F.says("reply"), F.user("u2", turn: "t2")]
    #expect(made(turns, items)?.turnId == "t1")
    #expect(F.ids(F.entries(turns, items)) == ["u", "reply", "u2", "note-t2"])
  }

  /// Two sends that never left: the first is not drawn, so a command after it is the turn's before it.
  @Test func theCardReadsTheTranscriptsOrder() {
    let turns = [
      F.ended(openWork: 1), F.ended(.failed, "t2", submission: .prepared),
      F.ended(.failed, "t3", submission: .prepared),
    ]
    let items = [
      F.user(), F.agent("a1"), F.user("u2", turn: "t2"), F.runs("c1", turn: nil), F.user("u3", turn: "t3"),
    ]
    // The transcript leaves the command to the card.
    #expect(F.ids(F.entries(turns, items)) == ["u", "u3", "note-t3"])
    #expect(drawn(made(turns, items)) == ["✓ 1 step", "* Agent: check the hub's query", "  Working"])
    // So a jump to it goes to the card, which opens what holds it.
    #expect(
      DenseTranscript.reveal(itemId: "c1", items: F.numbered(items), turns: turns, form: .card) == .card)
    #expect(WorkCard.holders(of: "c1", in: F.detail(turns, items))?.contains(WorkCard.soleId) == true)
  }

  @Test func theStepThatNeedsTheOwnerSaysSo() {
    let turn = F.turn("t1", .waitingForUser)
    let approval = made(
      [turn], F.working, requests: [request(.commandApproval, ["itemId": "n-c3", "command": "swift test"])])
    #expect(
      drawn(approval) == [
        "✓ Find the slow query", "✓ Add an index", "= Run the sync tests", "! Run a command",
        ". Compare the timings",
      ])
    #expect(approval?.needsOwner == true && approval?.top == F.stepId(2))
    #expect(
      approval?.spoken == "Step 3 of 4, Run the sync tests, needs your approval. Run a command")
    let asked = made([turn], F.working, requests: [F.question()])
    #expect(drawn(asked)[2] == "? Run the sync tests")
    // Without a plan its own words take the place of "Working".
    let alone = made([turn], [F.user()], requests: [request(.toolPermission, ["toolName": "WebFetch"])])
    #expect(drawn(alone) == ["= Read a page", "! Read a page"])
    #expect(alone?.asked?.saysTitle == true)
    guard case .request(let under)? = alone?.rows.last else { Issue.record("no request"); return }
    #expect(!under.saysTitle)
    let answered = request(.commandApproval, state: .resolved)
    #expect(drawn(made([F.turn()], F.working, requests: [answered]))[2] == "* Run the sync tests")
    // The runtime says that it waits before it says what for.
    #expect(
      drawn(made([turn], F.working)).prefix(4).suffix(2) == [
        "? Run the sync tests", "  swift test --filter SyncTests",
      ])
    // Nothing can be answered with contact lost.
    #expect(
      made([F.turn("t1", .reconciling)], F.working, requests: [request(.commandApproval)])?.asked == nil)
  }

  @Test func aRequestOpensWhereItCameFrom() {
    // Its command ran in the second step, though the third has begun.
    let late = made(
      [F.turn()], F.working, requests: [request(.commandApproval, ["itemId": "n-c2", "command": "ls"])])
    #expect(
      drawn(late).prefix(4) == [
        "✓ Find the slow query", "= Add an index", "! Run a command", "* Run the sync tests",
      ])
    // One that names nothing opens in the current step.
    #expect(
      drawn(made([F.turn()], F.working, requests: [request(.commandApproval, ["command": "ls"])]))[2]
        == "= Run the sync tests")

    // An agent's, by its line, while the turn's own work goes on.
    let items =
      F.working + [
        F.agent("a1", step: 2), F.runs("c9", "psql", status: "inProgress", parent: "a1"),
      ]
    let ask = request(.commandApproval, ["itemId": "n-c9", "command": "psql"])
    #expect(
      drawn(made([F.turn()], items, requests: [ask])).suffix(5) == [
        "* Run the sync tests", "  swift test --filter SyncTests", ". Compare the timings",
        "= Agent: check the hub's query", "! Run a command",
      ])

    // An agent of an earlier turn has a line of its own, by its name.
    let old = [
      F.user(), F.agent("a1"), F.runs("c9", "psql", status: "inProgress", parent: "a1"), F.says("reply"),
      F.user("u2", turn: "t2"),
    ]
    let later = made([F.ended(openWork: 1), F.turn("t2")], old, requests: [ask])
    #expect(drawn(later) == ["* Working", "= Agent: check the hub's query", "! Run a command"])
    #expect(later?.top == "asks-r1")
  }

  @Test func severalComeOneAtATime() {
    let first = F.request("r1", kind: .commandApproval, ["command": "ls"])
    let second = F.request("r2", kind: .commandApproval, ["command": "pwd"], at: 5)
    let card = made([F.turn()], F.working, requests: [second, first])
    #expect(card?.asked?.id == "r1")
    #expect(notes(card) == ["1 of 2"])
    // One whose answer is kept waits for the others (D-352).
    var kept = first
    kept.payload = F.payload(kept.payload, with: [RuntimeRequest.answerKeptKey: true])
    let next = made([F.turn()], F.working, requests: [kept, second])
    #expect(next?.asked?.id == "r2" && notes(next) == ["2 of 2"])
    #expect(notes(made([F.turn()], F.working, requests: [first])) == [])
  }

  @Test func aQuestionTheAgentDoesNotWaitOnHasItsOwnLine() {
    let aside = F.aside()
    let card = made([F.turn()], F.working, requests: [aside])
    #expect(
      drawn(card).suffix(3) == [". Compare the timings", "? Keep the old index?", "! Keep the old index?"])
    // The outline stays light, and the card follows the work.
    #expect(card?.needsOwner == false && card?.top == F.stepId(1))
    // It outlives the turn.
    let alone = made([F.ended()], F.finished, requests: [aside])
    #expect(drawn(alone) == ["? Keep the old index?", "! Keep the old index?"])
    #expect(alone?.turnId == nil && alone?.top == "asks-r9")
    // With an approval open too, both are there and the approval leads.
    let both = made([F.turn()], F.working, requests: [aside, request(.commandApproval, ["command": "ls"])])
    #expect(both?.asked?.id == "r1" && both?.aside?.id == "r9" && both?.top == F.stepId(2))
  }

  /// What a request says in its row is whole; a step's words may be cut.
  @Test func aRequestsOwnWordsAreWhole() {
    func whole(_ card: WorkCard?) -> [Bool] {
      (card?.rows ?? []).compactMap { if case .step(let step) = $0 { step.isWhole } else { nil } }
    }
    let command = [F.user(), F.runs("c1", status: "inProgress")]
    #expect(whole(made([F.turn()], command)) == [false])
    #expect(whole(made([F.turn()], command, requests: [F.question()])) == [true])
    #expect(whole(made([F.turn()], F.working, requests: [F.question()])) == [false, false, false, false])
    #expect(whole(made([F.turn()], F.working, requests: [F.aside()])) == [false, false, false, false, true])
  }

  @Test func anUnknownOutcomeStopsTheMarks() {
    let turn = F.turn("t1", .reconciling)
    #expect(
      drawn(made([turn], F.working)) == [
        "✓ Find the slow query", "✓ Add an index", "o Run the sync tests",
        "# Lost contact with Codex", ". Compare the timings",
      ])
    #expect(
      drawn(made([turn], [F.user(), F.runs("c1", status: "inProgress")])) == [
        "o Lost contact with Codex", "# Lost contact with Codex",
      ])
  }

  @Test func commandsAreNamedPlainly() {
    func named(_ type: String, _ payload: [String: JSONValue]) -> String? {
      var payload = payload
      payload["status"] = "inProgress"
      return drawn(made([F.turn()], [F.user(), F.item("x", type: type, payload: payload)])).last
    }
    #expect(named("fileChange", ["changes": [["path": "/a/b.sql"]]]) == "  Editing b.sql")
    #expect(named("fileChange", ["changes": [["path": "a"], ["path": "b"]]]) == "  Editing 2 files")
    #expect(named("fileChange", [:]) == "  Editing files")
    #expect(named("toolUse", ["name": "Edit", "path": "/a/b.swift"]) == "  Editing b.swift")
    #expect(named("toolUse", ["name": "Read", "path": "/a/b.swift"]) == "  Reading b.swift")
    #expect(named("toolUse", ["name": "Bash", "command": "ls -la"]) == "  ls -la")
    #expect(named("toolCall", ["name": "search", "input": ["q": "x"]]) == "  search")
    #expect(named("webSearch", [:]) == "  Web search")
  }

  @Test func aCommandTheCardHoldsIsRevealedThere() {
    let detail = F.detail([F.turn()], F.working)
    #expect(WorkCard.holders(of: "c1", in: detail)?.contains(F.stepId(0)) == true)
    #expect(WorkCard.holders(of: "c3", in: detail) == nil)
    #expect(WorkCard.holders(of: "c1", in: F.detail([F.ended()], F.finished)) == nil)
  }

  @Test func aTickMovesNothing() throws {
    let request = F.question(multi: true)
    let plain = try #require(made([F.turn()], F.working, requests: [request]))
    var progress = QuestionProgress()
    progress.ticked = ["q0": [1]]
    let ticked = try #require(
      WorkCard.of(
        F.detail([F.turn()], F.working, requests: [request]), asking: .init(progress: ["r1": progress])))
    #expect(ticked != plain && ticked.motion == plain.motion)
    var items = F.working
    items[7] = F.runs("c3", "another command", status: "inProgress", step: 2)
    #expect(made([F.turn()], items)?.motion == made([F.turn()], F.working)?.motion)
    #expect(made([F.turn()], F.working)?.motion != plain.motion)
  }

  @Test func theCardTakesHalfTheRoom() {
    #expect(CardHeight.asking(room: 801) == 681)
    #expect(CardHeight.asking(room: 100) == 76)
    #expect(CardHeight.working(room: 801) == 400)
    #expect(CardHeight.working(room: 60) == 76)
  }
}
