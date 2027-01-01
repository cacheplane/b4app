import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The line an ended turn's card becomes: its words for each way a turn ends, and what it opens to.
@Suite struct TurnLineTests {
  typealias F = CardFixture

  private func ending(_ turn: Turn, _ items: [DisplayItem]) -> TurnLine? {
    F.entries([turn], items).lazy.compactMap { if case .turnLine(let line) = $0 { line } else { nil } }.first
  }

  /// As it is read: "4 steps · 2 messages · 2m 10s".
  private func words(_ line: TurnLine?, resets: String? = nil) -> String? {
    guard let words = line?.words(resets: resets) else { return nil }
    return ([words.lead].compactMap { $0 } + words.rest).joined(separator: " · ")
  }

  private static let oneStep = [
    F.user(), F.plan(done: 1, running: 1), F.runs("c1", step: 0), F.says("m1", step: 0),
    F.runs("c2", status: "inProgress", step: 1),
  ]

  // MARK: The steps' times

  /// 0:38, 0:12, 1:05 and 0:15 of a turn of 2m 10s.
  static let timed = [
    F.user(), F.plan(done: 4), F.runs("c1", step: 0, at: 2), F.runs("c2", step: 1, at: 38),
    F.runs("c3", step: 2, at: 50), F.runs("c4", step: 3, at: 115), F.says("reply", step: 3),
  ]

  private func planRows(_ turn: Turn, _ items: [DisplayItem]) -> [DenseTranscript.PlanRow] {
    F.entries([turn], items, open: ["t1"]).compactMap { if case .planStep(let row) = $0 { row } else { nil } }
  }

  @Test func anOpenedLinesStepsSayHowLongTheyTook() {
    let rows = planRows(F.ended(), Self.timed)
    #expect(rows.map { $0.time?.seconds } == [38, 12, 65, 15])
    #expect(rows[2].spoken == "Run the sync tests, done, 1 minute 5 seconds, longest step")
    #expect(rows[1].spoken == "Add an index, done, 12 seconds")
    // Not known: as it was.
    let unknown = planRows(F.ended(submission: .unknown), Self.timed)
    #expect(unknown.map(\.spoken).first == "Find the slow query, done")
    #expect(unknown.allSatisfy { $0.time == nil })
  }

  private func at(_ seconds: Int, _ item: DisplayItem) -> DisplayItem {
    var item = item
    item.createdAt = F.runs("at", at: seconds).createdAt
    return item
  }

  /// The reply is drawn over the line and not under its step, and is that step's work all the same.
  @Test func writingTheReplyIsTheLastStepsTime() {
    let items = [
      F.user(), F.plan(done: 3, ["Find the cause", "Fix it", "Write it up"]),
      F.runs("c1", step: 0, at: 0), F.runs("c2", step: 1, at: 30),
    ]
    var reply = at(50, F.says("reply"))
    reply.payload = F.payload(
      reply.payload, with: [PlanStep.payloadKey: PlanStep(index: 2, text: "Write it up").json])
    let rows = planRows(F.ended(), items + [reply])
    #expect(rows.map { $0.time?.seconds } == [30, 20, 80])
    #expect(rows.map { $0.time?.isLongest } == [false, false, true])
    #expect(rows.map(\.canOpen) == [true, true, false])
  }

  /// The turn's end moves to the last agent's, so what follows the reply is no step's time.
  @Test func anAgentThatOutlivedTheTurnLeavesNoTimes() {
    func agent(endedAt seconds: Int) -> DisplayItem {
      var agent = F.agent("a1", status: "completed", step: 0)
      agent.payload = F.payload(
        agent.payload, with: ["endedAt": .string(F.runs("at", at: seconds).createdAt)])
      return agent
    }
    let work = [F.runs("c2", step: 1, at: 30), at(50, F.says("reply", step: 1))]
    func seconds(_ agent: DisplayItem) -> [Int?] {
      planRows(F.ended(), [F.user(), F.plan(done: 4), agent] + work).map { $0.time?.seconds }
    }
    #expect(seconds(agent(endedAt: 20)) == [30, 100, nil, nil])
    #expect(seconds(agent(endedAt: 130)) == [nil, nil, nil, nil])
  }

  /// The iPhone's and iPad's form has no rows of a plan's steps to say it on.
  @Test func theOtherFormIsUnchanged() {
    let entries = DenseTranscript.entries(
      items: F.numbered(Self.timed), turns: [F.ended()], open: ["t1"], form: .line)
    #expect(!entries.contains { if case .planStep = $0 { true } else { false } })
  }

  // MARK: The table

  @Test func aFinishedTurnCountsItsStepsAndMessages() throws {
    let line = try #require(ending(F.ended(), F.finished))
    #expect(words(line) == "4 steps · 2 messages · 2m 10s")
    #expect(line.drawing == .check)
    #expect(line.spoken() == "Finished. 4 steps, 2 messages, 2 minutes 10 seconds.")
    #expect(line.canOpen)
  }

  @Test func aFinishedTurnWithStepsLeftOpenSaysHowMany() throws {
    var items = F.finished
    items[2] = F.plan(done: 3)
    let line = try #require(ending(F.ended(took: 98), items))
    #expect(words(line) == "3 of 4 steps · 2 messages · 1m 38s")
    #expect(line.drawing == .bar)
    #expect(line.spoken().hasPrefix("Finished with steps left open. 3 of 4 steps"))
  }

  @Test func aStoppedTurnSaysSoAndKeepsItsLastWords() throws {
    let turn = F.ended(.cancelled, took: 48)
    let items = Self.oneStep + [F.says("m2", step: 1)]
    #expect(words(ending(turn, items)) == "Stopped · 1 of 4 steps · 1 message · 48s")
    #expect(ending(turn, items)?.drawing == .bar)
    #expect(F.ids(F.entries([turn], items)) == ["u", "m2", "steps-t1"])
    // The last thing it wrote stays in view with work after it, too, where a finished turn would fold it.
    #expect(F.ids(F.entries([turn], Self.oneStep)) == ["u", "m1", "steps-t1"])
    #expect(F.ids(F.entries([F.ended()], Self.oneStep)) == ["u", "steps-t1"])
  }

  @Test func aTurnStoppedBeforeItBeganSaysOnlyThat() throws {
    let line = try #require(ending(F.ended(.cancelled, took: 3), [F.user()]))
    #expect(words(line) == "Stopped · 3s")
    #expect(!line.canOpen)
    // Its message may not have come here yet.
    #expect(F.ids(F.entries([F.ended(.cancelled, took: 3)], [])) == ["steps-t1"])
  }

  @Test func aFailedTurnSaysWhyInOurWords() throws {
    var items = Self.oneStep + [F.says("m2", step: 1)]
    let turn = F.ended(.failed, took: 52)
    #expect(words(ending(turn, items)) == "Failed · 1 of 4 steps · 1 message · 52s")
    items[0] = F.user(failure: .usageLimit)
    let line = try #require(ending(turn, items))
    #expect(words(line) == "Usage limit reached · 1 of 4 steps · 1 message · 52s")
    #expect(words(line, resets: "4:30 PM")?.hasPrefix("Usage limit reached, resets 4:30 PM · ") == true)
    #expect(line.drawing == .bang)
    #expect(line.isFailure)
    #expect(F.ids(F.entries([turn], items, open: ["t1"])).prefix(4) == ["u", "m2", "steps-t1", "cause-t1"])
    // Nothing ran: the cause is still there to read.
    #expect(ending(turn, [F.user(failure: .signedOut)])?.canOpen == true)
    #expect(ending(turn, [F.user()])?.canOpen == false)
    // A reset time is a usage limit's alone.
    let signedOut = ending(turn, [F.user(failure: .signedOut)])
    #expect(words(signedOut, resets: "4:30 PM") == "Signed out · 52s")
  }

  @Test func theThreeAllowancesReadDifferently() {
    let phrases = [TurnFailure.usageLimit, .rateLimit, .billing].map(\.phrase)
    #expect(Set(phrases).count == 3)
    #expect(Set(TurnFailure.allCases.map { $0.sentence(agent: "Codex") }).count == TurnFailure.allCases.count)
  }

  @Test func aTurnTheOwnerGaveUpOnHasAnUnknownOutcomeAndNoTime() throws {
    let items = Self.oneStep + [F.says("m2", step: 1), F.gaveUp()]
    let line = try #require(ending(F.ended(.failed, submission: .unknown), items))
    #expect(words(line) == "Outcome unknown · 1 of 4 steps · 1 message")
    #expect(line.drawing == .unknownRing)
    #expect(ending(F.ended(nil), Self.oneStep)?.ending == .unknown)
  }

  @Test func anUnknownOutcomesStepsHaveNoTimes() {
    #expect(planRows(F.ended(.failed), Self.timed).allSatisfy { $0.time != nil })
    #expect(planRows(F.ended(.failed), Self.timed + [F.gaveUp()]).map(\.time) == [nil, nil, nil, nil])
  }

  @Test func anOlderTurnsAgentsStillAtWorkAreItsLine() throws {
    let older = [F.user(), F.runs("c1"), F.agent("a1"), F.says("reply")]
    let turns = [F.ended(openWork: 1), F.turn("t2")]
    let entries = F.entries(turns, older + [F.user("u2", turn: "t2")])
    #expect(F.ids(entries) == ["u", "reply", "steps-t1", "u2"])
    guard case .turnLine(let line) = entries[2] else { throw CancellationError() }
    #expect(words(line) == "1 agent still working")
    #expect(line.drawing == .working)
    var two = line
    two.ending = .agents(2)
    #expect(words(two) == "2 agents still working")
  }

  @Test func aTurnThatOnlyRepliedHasNoLine() {
    #expect(ending(F.ended(), [F.user(), F.says("reply")]) == nil)
    #expect(ending(F.ended(), [F.user(), F.thought("think"), F.says("reply")]) == nil)
    #expect(ending(F.ended(), [F.user(), F.runs("c1")]) != nil)
    #expect(F.ids(F.entries([F.ended()], [F.user(), F.runs("c1")])) == ["u", "steps-t1"])
  }

  @Test func aMessageNeverSentKeepsItsNote() {
    let turn = F.ended(.failed, submission: .prepared)
    #expect(F.ids(F.entries([turn], [F.user()])) == ["u", "note-t1"])
  }

  @Test func withoutAPlanItCountsCommands() {
    let items = [F.user(), F.runs("c1"), F.says("m1"), F.runs("c2", status: "failed"), F.says("reply")]
    #expect(words(ending(F.ended(took: 9), items)) == "2 steps · 1 message · 9s")
  }

  // MARK: Whose steps

  @Test func onlyThisTurnsStepsCount() {
    // Claude keeps one list for the session: two steps were done before this turn, and one of them was
    // worked on again in it.
    let before = [F.user(), F.plan("p1", done: 2), F.runs("c1", step: 0), F.says("r1")]
    let now = [
      F.user("u2", turn: "t2"), F.plan("p2", turn: "t2", done: 4), F.runs("c2", turn: "t2", step: 1),
      F.runs("c3", turn: "t2", step: 2), F.runs("c4", turn: "t2", step: 3), F.says("r2", turn: "t2"),
    ]
    let lines = F.entries([F.ended(), F.ended(.completed, "t2")], before + now).compactMap {
      if case .turnLine(let line) = $0 { line.steps } else { nil }
    }
    #expect(lines == ["2 of 4 steps", "3 steps"])
  }

  // MARK: Opened

  @Test func itOpensBelowToItsStepsWithTheirMessages() {
    let turn = F.ended()
    #expect(F.ids(F.entries([turn], F.finished)) == ["u", "reply", "steps-t1"])
    #expect(
      F.ids(F.entries([turn], F.finished, open: ["t1"])) == [
        "u", "reply", "steps-t1", F.stepId(0), "m1", F.stepId(1), "m2", F.stepId(2), F.stepId(3),
      ])
    // A step opens to its commands, among its messages; what came before the first step is in it.
    #expect(
      F.ids(F.entries([turn], F.finished, open: ["t1", F.stepId(0)])).dropFirst(3).prefix(5) == [
        F.stepId(0), "think", "c1", "m1", F.stepId(1),
      ])
  }

  @Test func withoutAPlanItOpensToTheLatestEight() {
    let commands = (1...26).map { F.runs("c\($0)") }
    let items = [F.user()] + commands + [F.says("reply")]
    let open = F.entries([F.ended()], items, open: ["t1"])
    #expect(F.ids(open) == ["u", "reply", "steps-t1", "earlier-t1"] + (19...26).map { "c\($0)" })
    guard case .earlier(let earlier) = open[3] else { Issue.record("no earlier row"); return }
    #expect(earlier.text == "18 earlier")
    let all = F.entries([F.ended()], items, open: ["t1", "earlier-t1"])
    #expect(F.ids(all).suffix(26) == (1...26).map { "c\($0)" })
  }

  @Test func aTurnFromBeforeRecordingOpensToItsPlanThenAPlainList() {
    let items = [F.user(), F.plan(done: 4), F.runs("c1"), F.says("m1"), F.runs("c2"), F.says("reply")]
    #expect(words(ending(F.ended(), items)) == "4 steps · 1 message · 2m 10s")
    #expect(
      Array(F.ids(F.entries([F.ended()], items, open: ["t1"])).dropFirst(3))
        == (0..<4).map { F.stepId($0) } + ["c1", "m1", "c2"])
  }

  @Test func aRewordedStepKeepsItsWork() {
    let steps = ["Find it", "Add an index", "Run the sync tests", "Compare the timings"]
    let items = [F.user(), F.plan(done: 4, steps), F.runs("c1", step: 0), F.runs("c2", step: 1), F.says("r")]
    let open = F.ids(F.entries([F.ended()], items, open: ["t1", "plan-t1-Find it#1"]))
    #expect(open.dropFirst(3).prefix(3) == ["plan-t1-Find it#1", "c1", F.stepId(1)])
  }

  // MARK: While the card holds the work

  @Test func aTurnAtWorkIsItsMessages() {
    #expect(F.ids(F.entries([F.turn()], F.working)) == ["u", "m1", "m2"])
    #expect(F.ids(F.entries([F.turn("t1", .reconciling)], F.working)) == ["u", "m1", "m2"])
    #expect(F.entries([F.turn()], []).isEmpty)
    // After the reply, with an agent still going: nothing folds yet.
    let items = [F.user(), F.says("m1"), F.agent("a1"), F.says("reply")]
    #expect(F.ids(F.entries([F.ended(openWork: 1)], items)) == ["u", "m1", "reply"])
  }

  @Test func theOtherFormIsUntouched() {
    let line = DenseTranscript.entries(items: F.numbered(F.finished), turns: [F.ended()], open: [])
    #expect(F.ids(line) == ["u", "steps-t1", "reply"])
    guard case .line = line[1] else { Issue.record("not the activity line"); return }
  }

  // MARK: Show in Transcript

  private func reveal(_ id: String, _ items: [DisplayItem], turn: Turn = F.ended()) -> Set<String>? {
    DenseTranscript.reveal(itemId: id, items: F.numbered(items), turns: [turn], form: .card).row?.groups
  }

  @Test func aCommandIsRevealedInItsStep() throws {
    #expect(reveal("c3", F.finished) == ["t1", F.stepId(2)])
    #expect(reveal("reply", F.finished) == [])
    let commands = [F.user()] + (1...12).map { F.runs("c\($0)") } + [F.says("reply")]
    #expect(reveal("c2", commands) == ["t1", "earlier-t1"])
    #expect(reveal("c11", commands) == ["t1"])
    let agents = [
      F.user(), F.plan(done: 4), F.agent("a1", status: "completed", step: 1), F.runs("c1", parent: "a1"),
      F.says("reply"),
    ]
    let open = try #require(reveal("c1", agents))
    #expect(open == ["t1", F.stepId(1), "a1"])
    #expect(F.ids(F.entries([F.ended()], agents, open: open)).contains("c1"))
    // The card shows its own turn's.
    #expect(
      DenseTranscript.reveal(itemId: "c1", items: F.numbered(F.working), turns: [F.turn()], form: .card)
        == .card)
  }

  // MARK: A usage limit's end

  @Test func aLimitsEndIsSaidWhileItIsAhead() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    calendar.locale = Locale(identifier: "en_US")
    let now = try #require(Timestamp.date(from: "2026-12-27T14:00:00.000Z"))
    func resets(_ five: (Double, String?)?, _ week: (Double, String?)? = nil, blocked: Bool = true) -> String?
    {
      func window(_ value: (Double, String?)?) -> UsageWindow? {
        value.map { UsageWindow(usedPercent: $0.0, resetsAt: $0.1) }
      }
      let reading = UsageReading(
        fiveHour: window(five), weekly: window(week), blocked: blocked, observedAt: F.began)
      return CardTranscript.resets(reading, now: now, calendar: calendar)?
        .replacingOccurrences(of: "\u{202F}", with: " ")
    }
    #expect(resets((100, "2026-12-27T16:30:00.000Z")) == "4:30 PM")
    #expect(resets((100, "2026-12-27T16:30:00.000Z"), (100, "2026-12-31T09:00:00.000Z")) == "Thu 9:00 AM")
    #expect(resets((100, "2026-12-27T13:00:00.000Z")) == nil)
    #expect(resets((100, nil)) == nil)
    #expect(resets((100, "2026-12-27T16:30:00.000Z"), blocked: false) == nil)
    #expect(CardTranscript.resets(nil, now: now) == nil)
    // Only the latest turn's line says it.
    let card = CardTranscript(agent: "Codex", latestTurn: "t2", resets: "4:30 PM")
    let line = try #require(ending(F.ended(.failed), [F.user(failure: .usageLimit)]))
    #expect(card.resets(for: line) == nil)
  }
}
