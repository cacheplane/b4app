import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// When each step of an ended turn's plan ran, and for how long.
@Suite struct StepTimesTests {
  typealias F = CardFixture

  /// `work`: id, step and seconds from the turn's start, in the order it came.
  private func plan(_ work: [(String, Int?, Double)], _ steps: [String] = F.steps) throws -> TurnPlan {
    let start = try #require(Timestamp.date(from: F.began))
    let items = work.map { id, step, at in
      var item = F.runs(id, step: nil)
      if let step {
        item.payload = F.payload(
          item.payload, with: [PlanStep.payloadKey: PlanStep(index: step, text: steps[step]).json])
      }
      item.createdAt = Timestamp.string(from: start.addingTimeInterval(at))
      return item
    }
    return try #require(
      TurnPlan.of(group: "t1", items: F.numbered([F.plan(done: steps.count, steps)] + items), earlier: nil))
  }

  /// In the plan's order, nil for a step without a time.
  private func each(_ turn: Turn?, _ plan: TurnPlan) -> [StepTimes?] {
    let times = StepTimes.of(plan, turn: turn)
    return plan.steps.map { times[$0.id] }
  }

  private func times(took: Int, _ work: [(String, Int?, Double)]) throws -> [StepTimes] {
    try each(F.ended(took: took), plan(work)).compactMap { $0 }
  }

  @Test func theDesignsTurn() throws {
    let times = try times(took: 130, [("c1", 0, 2), ("c2", 1, 38), ("c3", 2, 50), ("c4", 3, 115)])
    try #require(times.map(\.seconds) == [38, 12, 65, 15])
    #expect(times.map(\.isLongest) == [false, false, true, false])
    #expect(times[0].stretches == [.init(from: 0, to: 38.0 / 130)])
    #expect(times[3].stretches == [.init(from: 115.0 / 130, to: 1)])
  }

  @Test func aStepReturnedToHasTwoStretches() throws {
    let times = try times(took: 100, [("c1", 0, 0), ("c2", 1, 30), ("c3", 0, 60), ("c4", 1, 90)])
    try #require(times.map(\.seconds) == [60, 40])
    #expect(times[0].stretches == [.init(from: 0, to: 0.3), .init(from: 0.6, to: 0.9)])
    #expect(times[1].stretches.count == 2)
  }

  /// Boundaries at fractions of a second, in a turn of 11.2 s, which its line calls 11.
  @Test func itAlwaysAddsUp() throws {
    var turn = F.ended()
    let start = try #require(Timestamp.date(from: F.began))
    turn.updatedAt = Timestamp.string(from: start.addingTimeInterval(11.2))
    let plan = try plan([("c1", 0, 0.4), ("c2", 1, 1.9), ("c3", 2, 7.6), ("c4", 3, 7.9)])
    let seconds = each(turn, plan).compactMap { $0?.seconds }
    #expect(seconds == [1, 6, 0, 4])
    #expect(seconds.reduce(0, +) == DenseTranscript.duration(of: turn))
  }

  @Test func aStepWithoutWorkHasNoTime() throws {
    let times = try each(F.ended(took: 100), plan([("c1", 0, 0), ("c2", 2, 40), ("c3", 3, 90)]))
    #expect(times.map { $0?.seconds } == [40, nil, 50, 10])
  }

  /// Work before any step began, and work never filed, count with the step they are drawn under.
  @Test func workWithoutAStepCountsWhereItIsDrawn() throws {
    let times = try times(took: 100, [("c0", nil, 1), ("c1", 0, 20), ("c2", nil, 30), ("c3", 1, 60)])
    #expect(times.map(\.seconds) == [60, 40])
  }

  @Test func aTieHasNoLongest() throws {
    let times = try times(took: 100, [("c1", 0, 0), ("c2", 1, 40), ("c3", 2, 80)])
    #expect(times.map(\.seconds) == [40, 40, 20])
    #expect(times.allSatisfy { !$0.isLongest })
  }

  @Test func twoStepsWithTheSameWordsKeepTheirOwnTimes() throws {
    let steps = ["Run the tests", "Fix them", "Run the tests"]
    let plan = try plan([("c1", 0, 0), ("c2", 1, 10), ("c3", 2, 40)], steps)
    #expect(each(F.ended(took: 100), plan).map { $0?.seconds } == [10, 30, 60])
  }

  @Test func whereTheTimeIsNotKnownThereIsNone() throws {
    let work: [(String, Int?, Double)] = [("c1", 0, 0), ("c2", 1, 40)]
    let plan = try plan(work)
    #expect(!StepTimes.of(plan, turn: F.ended(took: 100)).isEmpty)
    // One step to compare with nothing, and work that is filed under none.
    let lone = try self.plan([("c1", 1, 0)])
    let loose = try self.plan([("c1", nil, 0), ("c2", nil, 9)])
    #expect(StepTimes.of(lone, turn: F.ended()).isEmpty && StepTimes.of(loose, turn: F.ended()).isEmpty)
    for turn in [
      nil, F.turn(), F.ended(openWork: 1), F.ended(submission: .unknown), F.ended(took: 0),
      // Its line says "Outcome unknown" with no total to hold them against.
      F.ended(nil, took: 100),
    ] {
      #expect(StepTimes.of(plan, turn: turn).isEmpty, "\(String(describing: turn))")
    }
    var broken = plan
    broken.steps[1].items[0].createdAt = "soon"
    #expect(StepTimes.of(broken, turn: F.ended(took: 100)).isEmpty)
  }

  /// Items stamped before the one they follow, before the turn, or after its end.
  @Test func aClockSetBackGivesNoNegativeTime() throws {
    let times = try times(took: 100, [("c1", 0, -5), ("c2", 1, 50), ("c3", 2, 20), ("c4", 3, 80)])
    #expect(times.map(\.seconds) == [50, 0, 30, 20])
    let late = try self.times(took: 100, [("c1", 0, 0), ("c2", 1, 50), ("c3", 2, 140)])
    #expect(late.map(\.seconds) == [50, 50, 0])
    for stretch in (times + late).flatMap(\.stretches) {
      #expect(0 <= stretch.from && stretch.from <= stretch.to && stretch.to <= 1)
    }
  }

  @Test(arguments: [TurnOutcome.cancelled, .failed]) func aTurnCutShortHasTimes(outcome: TurnOutcome) throws {
    let times = try each(F.ended(outcome, took: 100), plan([("c1", 0, 0), ("c2", 1, 40)]))
    #expect(times.map { $0?.seconds } == [40, 60, nil, nil])
  }
}
