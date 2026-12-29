import Foundation
import Testing
import WorkspaceProtocol

/// `Tests/Fixtures/sidebar/plan-progress.json`, which both stores' thread queries are held to as well
/// (`ActivityQueryTests`, `MirrorActivityTests`).
private struct PlanCases: Decodable {
  struct Case: Decodable {
    var name: String
    var expected: PlanProgress?
    var list: [[String]]?
    var earlier: [[String]]?
  }
  var cases: [Case]

  static func load(file: StaticString = #filePath) throws -> [Case] {
    let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sidebar/plan-progress.json")
    return try JSONCoding.decoder.decode(PlanCases.self, from: Data(contentsOf: url)).cases
  }
}

private func list(_ steps: [[String]]?) -> TaskList? {
  steps.map { TaskList(steps: $0.map { .init(text: $0[0], status: TaskList.status($0[1])) }) }
}

@Suite struct PlanProgressTests {
  @Test func theRuleFollowsTheFixture() throws {
    // Only a query can tell that a turn has ended, or that a plan is a sub-agent's.
    let cases = try PlanCases.load().filter { !["sub-agent-only", "ended-turn"].contains($0.name) }
    #expect(cases.count == 10)
    for one in cases {
      #expect(PlanProgress.of(list(one.list), after: list(one.earlier)) == one.expected, "\(one.name)")
    }
  }

  private func activity(_ more: [String: JSONValue]) throws -> ThreadActivity {
    let base: [String: JSONValue] = ["pendingRequests": 0, "lastActivityAt": "2026-12-29T09:00:00Z"]
    return try JSONValue.object(base.merging(more) { $1 }).decode(ThreadActivity.self)
  }

  private static let rows: JSONValue = [
    "list": TaskList(steps: [
      .init(text: "Find it", status: .completed), .init(text: "Fix it", status: .inProgress),
    ]).payload, "earlier": .null,
  ]

  @Test func activityDecodesEither() throws {
    #expect(try activity(["planProgress": ["done": 3, "total": 5]]).planProgress == .init(done: 3, total: 5))
    #expect(try activity(["planRows": Self.rows]).planProgress == .init(done: 1, total: 2))
    #expect(try activity(["planRows": .null]).planProgress == nil)
    #expect(try activity([:]).planProgress == nil)
  }

  @Test func activityEncodesNoPlanText() throws {
    let encoded = try JSONValue(encoding: activity(["planRows": Self.rows]))
    #expect(encoded["planProgress"] == ["done": 1, "total": 2])
    #expect(encoded["planRows"] == nil)
    #expect(!"\(encoded)".contains("Fix it"))
  }
}
