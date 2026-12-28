import Testing
import WorkspaceProtocol

/// Which step of a plan work belongs to, from the plan alone and the answer before it.
@Suite struct PlanStepTests {
  private func list(_ steps: (String, TaskList.Status)...) -> TaskList {
    TaskList(steps: steps.map { .init(text: $0.0, status: $0.1) })
  }

  @Test func theStepInProgressIsTheOne() {
    let plan = list(("Read", .completed), ("Write", .inProgress), ("Check", .pending))
    #expect(plan.currentStep(after: nil) == PlanStep(index: 1, text: "Write"))
    // An agent that begins the next before closing the last has moved on.
    let both = list(("Read", .inProgress), ("Write", .inProgress))
    #expect(both.currentStep(after: PlanStep(index: 0, text: "Read")) == PlanStep(index: 1, text: "Write"))
  }

  @Test func betweenStepsItIsTheLastOneThatWas() {
    let read = PlanStep(index: 0, text: "Read")
    #expect(list(("Read", .completed), ("Write", .pending)).currentStep(after: read) == read)
    // Without what came before, the last finished step stands for it.
    #expect(list(("Read", .completed), ("Write", .pending)).currentStep(after: nil) == read)
    #expect(list(("Read", .pending), ("Write", .pending)).currentStep(after: nil) == nil)
    #expect(list().currentStep(after: read) == nil)
  }

  @Test func aStepTheListMovedIsFollowedByItsText() {
    let plan = list(("Plan", .completed), ("Read", .completed), ("Write", .pending))
    #expect(plan.currentStep(after: PlanStep(index: 0, text: "Read")) == PlanStep(index: 1, text: "Read"))
    // One that was taken out leaves the last finished step.
    #expect(plan.currentStep(after: PlanStep(index: 0, text: "Gone")) == PlanStep(index: 1, text: "Read"))
  }

  @Test func itReadsBackFromAPayload() {
    let step = PlanStep(index: 2, text: "Check")
    #expect(PlanStep(json: step.json) == step)
    #expect(PlanStep(json: nil) == nil)
    #expect(PlanStep(json: ["index": -1, "text": "No"]) == nil)
    #expect(PlanStep(json: ["index": 0]) == nil)
  }
}
