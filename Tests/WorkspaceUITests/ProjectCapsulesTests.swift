import CoreGraphics
import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// Which projects have a capsule on the new-thread page, in what order, and what each says.
@Suite @MainActor struct ProjectCapsulesTests {
  private static func of(
    _ threads: [ConversationThread], dismissed: Set<String> = [], offline: Set<String> = []
  ) -> [ProjectCapsule] {
    ProjectCapsules.of(threads, environments: ListFixture.environments, dismissed: dismissed) {
      offline.contains($0.id)
    }
  }

  private static func working(
    _ id: String, _ environment: String? = ListFixture.b4app, plan: PlanProgress? = nil, at: Int = 1
  ) -> ConversationThread {
    var thread = ListFixture.thread(
      id, id, environment: environment, turn: "t-\(id)", status: .running, at: at)
    thread.activity?.planProgress = plan
    return thread
  }

  private static func asking(_ id: String, _ environment: String?) -> ConversationThread {
    ListFixture.thread(
      id, id, environment: environment, turn: "t-\(id)", status: .waitingForUser, pending: 1, at: 1)
  }

  @Test func oneForEachProjectWithWork() {
    let all = Self.of(ListFixture.threads)
    #expect(all.map(\.title) == ["b4app", "Marketing site"])
    #expect(all[0].agents.map(\.id) == ["asks", "failed", "pinned"])
    #expect(all[1].agents.map(\.id) == ["busy"])
  }

  @Test func aQuietOrFinishedThreadHasNone() {
    #expect(Self.of(ListFixture.threads.filter { ["unread", "read", "loose"].contains($0.id) }).isEmpty)
    var archived = Self.working("a")
    archived.archived = true
    var deleted = Self.working("d")
    deleted.userDeletedAt = ListFixture.stamp(1)
    #expect(Self.of([archived, deleted]).isEmpty)
    #expect(Self.of([Self.working("o")], offline: ["o"]).isEmpty)
  }

  @Test func whoNeedsTheOwnerComesFirst() {
    let all = Self.of([
      Self.working("a"), Self.working("d", ListFixture.docs), Self.asking("m", ListFixture.marketing),
    ])
    #expect(all.map(\.title) == ["Marketing site", "b4app", "Docs"])
    #expect(all.map(\.needs) == [.reply, nil, nil])
  }

  @Test func noFolderIsLastAmongItsKind() {
    let working = Self.of([Self.working("l", nil), Self.working("m", ListFixture.marketing)])
    #expect(working.map(\.title) == ["Marketing site", "No folder"])
    let asking = Self.of([Self.asking("l", nil), Self.working("m", ListFixture.marketing)])
    #expect(asking.map(\.title) == ["No folder", "Marketing site"])
  }

  @Test func aHiddenCardDoesNotNeedTheOwner() {
    let threads = [Self.asking("q", ListFixture.b4app), Self.working("w")]
    let all = Self.of(threads, dismissed: ["q"])
    #expect(all.map(\.needs) == [nil])
    #expect(all[0].agents.map(\.id) == ["w"])
    #expect(Self.of([threads[0]], dismissed: ["q"]).isEmpty)
  }

  @Test func aReadFailureHasNone() {
    let read = ListFixture.thread(
      "f", "f", environment: ListFixture.b4app, turn: "t", status: .terminal, outcome: .failed, read: "t",
      at: 1)
    #expect(Self.of([read]).isEmpty)
  }

  @Test func theCountIsForTwoOrMore() {
    let one = Self.of([Self.working("a")])[0]
    #expect(one.label == "b4app" && one.spoken == "b4app, 1 agent")
    let two = Self.of([Self.working("a"), Self.asking("q", ListFixture.b4app)])[0]
    #expect(two.label == "b4app 2" && two.spoken == "b4app, 2 agents, one needs you")
    let three = Self.of([
      Self.working("a"), Self.asking("q", ListFixture.b4app), Self.asking("r", ListFixture.b4app),
    ])[0]
    #expect(three.spoken == "b4app, 3 agents, 2 need you")
  }

  @Test func aLongNameIsCutInTheMiddleAndSpokenWhole() {
    let name = "a-very-long-repository-name-that-nobody-would-want-to-see-whole"
    let environment = WorkEnvironment(id: "long", name: name, manual: true)
    let all = ProjectCapsules.of(
      [Self.working("a", "long"), Self.working("b", "long")], environments: [environment], dismissed: []
    ) { _ in false }
    #expect(all[0].label == "a-very-long-…o-see-whole 2")
    #expect(all[0].spoken == name + ", 2 agents")
  }

  @Test func progressIsOfThePlansThereAre() {
    let (most, little) = (PlanProgress(done: 3, total: 4), PlanProgress(done: 1, total: 4))
    #expect(Self.of([Self.working("a", plan: most), Self.working("b", plan: little)])[0].progress == 0.5)
    #expect(
      Self.of([Self.working("a", plan: most), Self.working("b", plan: little), Self.working("c")])[0].progress
        == 0.5)
    #expect(Self.of([Self.working("a")])[0].progress == nil)
  }

  @Test(arguments: [(316.0, 3), (315, 2), (150, 1), (100, 0)])
  func asManyAsFitAndThenTheRest(_ room: Double, _ count: Int) {
    #expect(ProjectCapsules.fitting([90, 110, 100], more: 44, gap: 8, room: room) == count)
  }

  @Test func whatEachIsDoing() {
    func doing(_ state: ThreadState, _ kind: RuntimeRequestKind? = nil, _ step: String? = nil) -> String {
      ProjectCapsules.doing(ProjectCapsule.Agent(id: "a", title: "A", state: state), kind: kind, step: step)
    }
    #expect(doing(.approve, .commandApproval) == "Wants to run a command")
    #expect(doing(.reply, .userQuestion) == "Has a question for you")
    #expect(doing(.approve) == "Needs your approval")
    #expect(doing(.failed) == "Failed")
    #expect(doing(.working, nil, "Running the tests") == "Running the tests")
    #expect(doing(.working) == "Working")
  }

  /// A step's own name can be its command or its path, so it is told by its kind.
  @Test func itNeverSaysACommand() {
    func item(
      _ id: String, _ type: String, _ payload: [String: JSONValue], status: String = "inProgress"
    )
      -> DisplayItem
    {
      var payload = payload
      payload["status"] = .string(status)
      return DisplayItem(
        id: id, threadId: "t", turnId: "u", role: .tool, type: type, payload: .object(payload), sequence: 1,
        provenance: .live)
    }
    func step(_ type: String, _ payload: [String: JSONValue]) -> String? {
      ProjectCapsules.step([item("a", type, payload)])
    }
    let input: JSONValue = ["description": "rm -rf /tmp/x", "command": "rm -rf /tmp/x"]
    #expect(step("commandExecution", ["command": "rm -rf /tmp/x"]) == "Running a command")
    #expect(
      step("toolUse", ["name": "Bash", "command": "rm -rf /tmp/x", "input": input]) == "Running a command")
    #expect(step("toolUse", ["name": "Edit", "path": "/etc/hosts"]) == "Changing files")
    #expect(step("fileChange", [:]) == "Changing files")
    #expect(step("toolUse", ["name": "Read", "path": "/etc/hosts"]) == "Reading files")
    #expect(step("webSearch", ["query": "secret"]) == "Searching the web")
    #expect(
      step("toolUse", ["name": "Agent", "agent": true, "title": "cat /etc/hosts"]) == "Working with an agent")
    #expect(
      step("toolCall", ["name": "lookup", "input": "/etc/hosts", "label": "/etc/hosts"]) == "Using a tool")
    #expect(ProjectCapsules.step([]) == nil)
    // The newest that has not ended.
    let all = [
      item("a", "webSearch", [:]), item("b", "fileChange", [:]),
      item("c", "commandExecution", [:], status: "completed"),
    ]
    #expect(ProjectCapsules.step(all) == "Changing files")
  }

  @Test func anUntitledThreadSaysSo() {
    var thread = Self.working("a")
    thread.title = "  "
    #expect(Self.of([thread])[0].agents[0].title == "Untitled")
  }

  // MARK: The box

  @Test func itOpensDownAndMovesUpWhereItMust() {
    func frame(_ content: CGFloat, _ contentBottom: CGFloat) -> CGRect {
      CapsuleBox.frame(
        content: content, top: 600, page: CGSize(width: 900, height: 800), contentBottom: contentBottom)
    }
    #expect(frame(150, 400).minY == 585 && frame(150, 400).height == 150)
    #expect(frame(300, 400).minY == 484 && frame(300, 400).height == 300)
    #expect(frame(400, 520).minY == 536 && frame(400, 520).height == 248)
    #expect(frame(150, 400).midX == 450 && frame(150, 400).width == 350)
    let narrow = CapsuleBox.frame(
      content: 150, top: 600, page: CGSize(width: 360, height: 800), contentBottom: 400)
    #expect(narrow.width == 312)
  }

  @Test func anAgentThatIsDoneSaysSo() {
    func doing(_ state: ThreadState) -> String {
      ProjectCapsules.doing(.init(id: "1", title: "1", state: state), kind: nil, step: "Changing files")
    }
    #expect(doing(.finished) == "Finished")
    #expect(doing(.quiet) == "")
  }
}
