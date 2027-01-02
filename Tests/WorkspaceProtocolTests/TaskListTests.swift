import Testing

@testable import WorkspaceProtocol

@Suite struct TaskListTests {
  @Test func statusesAreReadLeniently() {
    #expect(TaskList.status("in_progress") == .inProgress)
    #expect(TaskList.status("inProgress") == .inProgress)
    #expect(TaskList.status("completed") == .completed)
    #expect(TaskList.status("pending") == .pending)
    #expect(TaskList.status("done") == .pending)
    #expect(TaskList.status(nil) == .pending)
  }

  @Test(arguments: [false, true]) func thePayloadRoundTrips(explained: Bool) {
    let list = TaskList(
      steps: [.init(text: "Read", status: .completed), .init(text: "Write", status: .inProgress)],
      explanation: explained ? "Why" : nil)
    #expect(TaskList(payload: list.payload) == list)
    #expect(list.payload["status"]?.stringValue == "completed")
    #expect(list.payload["type"]?.stringValue == "taskList")
    #expect(list.completedCount == 1)
    #expect(list.payload["explanation"]?.stringValue == list.explanation)
  }

  @Test func anotherItemIsNotAList() {
    #expect(TaskList(payload: ["type": "toolUse", "steps": []]) == nil)
  }
}
