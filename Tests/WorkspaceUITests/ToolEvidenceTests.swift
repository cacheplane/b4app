import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// What an opened step row shows for each runtime's payload shape (F05, F18).
@Suite struct ToolEvidenceTests {
  private func tool(_ type: String, _ payload: [String: JSONValue]) -> DisplayItem {
    DisplayItem(
      id: "k1", threadId: "th", turnId: "t1", role: .tool, type: type, payload: .object(payload),
      sequence: 1, provenance: .live)
  }

  /// A B4 call's arguments and result, and no dump of the payload beside them.
  @Test func aB4CallShowsItsInputAndOutputOnly() {
    let detail = ToolEvidence.detail(
      of: tool(
        "toolCall",
        [
          "name": "search", "status": "completed", "input": ["q": "b4", "limit": 2], "output": "{\"hits\":2}",
        ]))
    #expect(detail.input == "{\n  \"limit\" : 2,\n  \"q\" : \"b4\"\n}")
    #expect(detail.output == .text("{\"hits\":2}"))
    #expect(detail.raw == nil)
  }

  /// The step of the plan an item was filed under is ours: the raw payload is the runtime's.
  @Test func theRecordedStepIsNotShown() {
    let step = PlanStep(index: 0, text: "Read")
    let detail = ToolEvidence.detail(of: tool("webSearch", ["query": "b4", PlanStep.payloadKey: step.json]))
    #expect(detail.raw == "{\n  \"query\" : \"b4\"\n}")
  }

  /// Missing output and an empty result are different.
  @Test func anEmptyResultIsNotAMissingOne() {
    let open = ToolEvidence.detail(
      of: tool("toolUse", ["name": "Bash", "status": "inProgress", "input": .null]))
    #expect(open.output == .none)
    let empty = ToolEvidence.detail(
      of: tool(
        "toolUse", ["name": "Bash", "status": "completed", "input": ["command": "true"], "output": ""]))
    #expect(empty.output == .empty)
    #expect(ToolEvidence.detail(of: tool("toolCall", ["name": "t", "output": .null])).output == .empty)
  }

  /// `false`, `0` and an empty list are results, shown as they are.
  @Test func falsyResultsAreShown() {
    func output(_ value: JSONValue) -> ToolEvidence.Output {
      ToolEvidence.detail(of: tool("toolCall", ["name": "t", "status": "completed", "output": value])).output
    }
    #expect(output(false) == .text("false"))
    #expect(output(0) == .text("0"))
    #expect(output([]) == .text("[\n\n]"))
  }

  @Test func aCommandShowsItsDirectoryOutputAndExitCode() {
    let done = ToolEvidence.detail(
      of: tool(
        "commandExecution",
        [
          "command": "swift build", "cwd": "/repo", "status": "failed",
          "aggregatedOutput": "error: no such module",
          "exitCode": 1,
        ]))
    #expect(done.cwd == "/repo")
    #expect(done.output == .text("error: no such module"))
    #expect(done.exitCode == 1)
    #expect(done.raw == nil)
    // Still running, nothing printed yet: the directory, and no dump of the payload.
    let running = ToolEvidence.detail(
      of: tool("commandExecution", ["command": "swift build", "cwd": "/repo", "status": "inProgress"]))
    #expect(running.output == .none)
    #expect(running.exitCode == nil)
    #expect(running.raw == nil)
  }

  @Test func aFileChangeShowsEachPathAndDiff() {
    let detail = ToolEvidence.detail(
      of: tool(
        "fileChange",
        [
          "status": "completed",
          "changes": [["path": "a.swift", "diff": "+let a = 1"], ["path": "b.swift"]],
        ]))
    #expect(
      detail.changes == [
        ToolEvidence.Change(path: "a.swift", diff: "+let a = 1"),
        ToolEvidence.Change(path: "b.swift", diff: nil),
      ])
    #expect(detail.raw == nil)
  }

  /// An item type the row does not know is still inspectable, and bounded.
  @Test func anUnknownShapeFallsBackToItsPayload() {
    let detail = ToolEvidence.detail(
      of: tool(
        "plan_update", ["event": "plan_update", "zdata": .string(String(repeating: "x", count: 5_000))]))
    #expect(detail.raw?.hasPrefix("{\n  \"event\" : \"plan_update\"") == true)
    #expect(detail.raw?.count == ToolEvidence.rawLimit)
    #expect(detail.rawCut)
    #expect(!ToolEvidence.detail(of: tool("plan_update", ["event": "plan_update"])).rawCut)
  }

  /// What `DenseTranscript` asked of a detail before `hasDetail`: the oracle.
  static func shows(_ detail: ToolEvidence.Detail) -> Bool {
    detail.input != nil || detail.output != .none || detail.exitCode != nil || !detail.changes.isEmpty
      || detail.raw != nil
  }

  @Test func hasDetailIsWhatTheDetailShows() {
    let keys = ["input", "arguments", "aggregatedOutput", "output", "exitCode", "changes"]
    let values: [JSONValue?] = [nil, .null, "", " \n", ["k": 1], [], [["path": "a"]], 7, true]
    let directories: [JSONValue?] = [nil, "/repo", "", .null, 7]
    // Gathered, since a wrong rule would be wrong for hundreds of them.
    var wrong: [JSONValue] = []
    func check(_ payload: JSONValue) {
      var item = tool("toolCall", [:])
      item.payload = payload
      let shown = Self.shows(ToolEvidence.detail(of: item))
      if ToolEvidence.hasDetail(of: item) != shown { wrong.append(payload) }
    }
    // Every key alone, and every two together: one hides the other where both name the same thing.
    for (index, first) in keys.enumerated() {
      for second in keys[(index + 1)...] {
        for a in values {
          for b in values {
            for cwd in directories {
              var payload: [String: JSONValue] = [:]
              payload[first] = a
              payload[second] = b
              payload["cwd"] = cwd
              check(.object(payload))
            }
          }
        }
      }
    }
    let others: [JSONValue] = [.null, "text", [], 7]
    for payload in others { check(payload) }
    #expect(wrong.isEmpty, "\(wrong.count) payloads, the first: \(Array(wrong.prefix(5)))")
  }

  @Test func aDirectoryAloneOpensNothingAndANullInputHidesTheArguments() {
    func has(_ payload: [String: JSONValue]) -> Bool {
      ToolEvidence.hasDetail(of: tool("toolCall", payload))
    }
    #expect(!has(["cwd": "/repo", "status": "inProgress"]))
    #expect(!has(["cwd": "/repo", "input": .null, "arguments": ["q": 1]]))
    #expect(has(["cwd": "/repo", "output": .null]))
    #expect(has(["name": "t"]))
  }
}
