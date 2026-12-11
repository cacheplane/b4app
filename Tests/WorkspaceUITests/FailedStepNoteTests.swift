import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

private let fakeClaude =
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("ClaudeAdapterTests/Fixtures/fake-claude.py").path

/// D-261 end to end: a runtime turn that fails after one of its steps failed reaches the transcript as a
/// line reading "1 failed" with no "Turn failed." note under it. The rule's own tests build the items by
/// hand; this one takes them from fake Claude through a real coordinator, as the app receives them.
@Suite(.serialized) @MainActor struct FailedStepNoteTests {
  @Test func aClaudeTurnThatFailsAfterAFailedStepSaysSoOnce() async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    let claude = try #require(
      await model.addConnection(kind: .claude, label: "Claude Code", executablePath: fakeClaude))
    await model.createThread(connectionId: claude.id, directory: h.workDir, title: "Broken step")
    let thread = try #require(model.threads.first { $0.title == "Broken step" })
    await model.openThread(id: thread.id)
    model.composerText = "run the brokenstep"
    await model.send()
    try await waitUntil("the turn failed") {
      model.activeTurns[thread.id] == nil && model.detail?.turns.last?.outcome == .failed
        && (model.detail?.items.contains { $0.payload["status"]?.stringValue == "failed" } ?? false)
    }

    let detail = try #require(model.detail)
    let turn = try #require(detail.turns.last)
    let entries = DenseTranscript.entries(items: detail.items, turns: detail.turns, open: [])
    let line = try #require(
      entries.lazy.compactMap { entry -> DenseTranscript.ActivityLine? in
        if case .line(let line) = entry, line.group == turn.id { return line }
        return nil
      }.first, "no activity line for the turn: \(entries.map(\.id))")
    #expect(line.failedText == "1 failed")
    #expect(!entries.contains { $0.id == "note-\(turn.id)" }, "\(entries.map(\.id))")
    // Opened, the same.
    let open = DenseTranscript.entries(items: detail.items, turns: detail.turns, open: [turn.id])
    #expect(!open.contains { $0.id == "note-\(turn.id)" }, "\(open.map(\.id))")
  }
}
