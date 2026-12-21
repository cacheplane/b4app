import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite struct StepGlyphTests {
  /// The glyph of a row made from an item of `type` with payload `name`, as `kind` when given.
  private func glyph(
    type: String, name: String? = nil, kind: DenseTranscript.StepRow.Kind? = nil
  ) -> StepGlyph? {
    var payload: [String: JSONValue] = [:]
    if let name { payload["name"] = .string(name) }
    let item = DisplayItem(
      id: "i1", threadId: "th", turnId: "t1", role: .tool, type: type, payload: .object(payload),
      sequence: 1, provenance: .live)
    var row = DenseTranscript.stepRow(item, in: .terminal)
    if let kind { row.kind = kind }
    return StepGlyph.of(row)
  }

  @Test func eachItemTypeTakesItsGlyph() {
    #expect(glyph(type: "commandExecution") == .command)
    #expect(glyph(type: "fileChange") == .edit)
    #expect(glyph(type: "imageView") == .read)
    #expect(glyph(type: "webSearch") == .web)
    #expect(glyph(type: "subAgent", kind: .agent(steps: 2)) == .agents)
    #expect(glyph(type: "collabAgentToolCall") == .agents)
    #expect(glyph(type: "reasoning", kind: .thought) == .think)
  }

  @Test(arguments: [
    ("Bash", StepGlyph.command), ("Edit", .edit), ("Write", .edit), ("MultiEdit", .edit),
    ("NotebookEdit", .edit), ("Read", .read), ("Grep", .read), ("Glob", .read), ("LS", .read),
    ("WebSearch", .web), ("WebFetch", .web), ("Task", .agents), ("Agent", .agents),
    ("TodoWrite", .plan), ("ExitPlanMode", .plan), ("AskUserQuestion", .plan),
  ])
  func aNamedToolTakesItsGlyph(name: String, expected: StepGlyph) {
    #expect(glyph(type: "toolUse", name: name, kind: .other) == expected)
  }

  @Test func anUnlistedToolTakesTheToolGlyph() {
    for type in ["mcpToolCall", "dynamicToolCall", "toolCall", "imageGeneration", "somethingNew"] {
      #expect(glyph(type: type) == .tool, "\(type)")
    }
    #expect(glyph(type: "toolUse", name: "mcp__server__thing") == .tool)
    #expect(glyph(type: "toolUse", name: nil) == .tool)
  }

  @Test func aStepOfTheCollabAgentTypeTakesTheAgentsGlyph() {
    // A row of kind `.step` (not `.agent`) reaches the type-based branch of `StepGlyph.of`.
    let item = DisplayItem(
      id: "i1", threadId: "th", turnId: "t1", role: .tool, type: "collabAgentToolCall",
      payload: .object(["tool": .string("wait")]), sequence: 1, provenance: .live)
    let row = DenseTranscript.stepRow(item, in: .terminal)
    #expect(row.kind == .step)
    #expect(StepGlyph.of(row) == .agents)
  }

  @Test func theAgentsDotsJoinTheirLinesWithoutANotch() {
    // Each dot overlaps the end cap of the line it sits on; the overlap must be solid, not a hole.
    let view = StepGlyphView(.agents, color: .black)
    for point in [CGPoint(x: 3.4, y: 3.8), CGPoint(x: 3.4, y: 8.2), CGPoint(x: 8.6, y: 3.8)] {
      #expect(MarkPixels.alpha(of: view, at: point) > 0.9, "\(point)")
    }
  }

  @Test func aMessageAndAPlanRowTakeNone() {
    #expect(glyph(type: "agentMessage", kind: .message) == nil)
    #expect(glyph(type: TaskList.itemType, kind: .plan) == nil)
  }

  @Test func everyGlyphFitsItsBox() {
    let box = CGRect(x: 0, y: 0, width: 12, height: 12)
    for glyph in StepGlyph.allCases {
      let bounds = glyph.path(in: box, line: 1.0).boundingRect
      #expect(box.contains(bounds), "\(glyph)")
      #expect(bounds.width > 6 && bounds.height > 5, "\(glyph)")
    }
  }

  @Test func theAgentsBranchBendsDownThenUp() {
    let path = StepGlyph.agents.path(in: CGRect(x: 0, y: 0, width: 12, height: 12), line: 1.0)
    // The quarter arc's midpoint, and a point inside its curve that the stroke must not cover.
    #expect(path.contains(CGPoint(x: 6.6 + 2 * 0.7071, y: 4.2 + 2 * 0.7071)))
    #expect(!path.contains(CGPoint(x: 6.6 + 0.5, y: 4.2 + 0.5)))
  }
}
