import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The line above the composer while a turn holds the draft speaks in words, never a status's raw
/// value: the phone showed "A turn is waiting_for_user." during a live approval (2026-11-09).
@Suite struct ComposerTurnNoteTests {
  @Test(arguments: TurnStatus.allCases)
  func everyStatusReadsAsWords(_ status: TurnStatus) {
    let note = ComposerView.turnNote(for: status)
    #expect(!note.contains("_"), "\(status): \(note)")
    #expect(note.hasSuffix("Your draft stays here until it finishes."))
  }

  @Test func waitingSaysItIsWaitingForYou() {
    #expect(
      ComposerView.turnNote(for: .waitingForUser)
        == "The turn is waiting for you. Your draft stays here until it finishes.")
    #expect(
      ComposerView.turnNote(for: .running) == "A turn is running. Your draft stays here until it finishes.")
  }
}

/// Stop stands beside Send while a thread's agents work after its turn ended.
@Suite struct ComposerControlsTests {
  private func turn(_ status: TurnStatus, openWork: Int = 0) -> Turn {
    Turn(
      id: "t", threadId: "th", operationId: "op", status: status, submission: .acknowledged,
      outcome: status == .terminal ? .completed : nil, openWork: openWork,
      createdAt: "2026-11-01T10:00:00Z", updatedAt: "2026-11-01T10:00:00Z")
  }

  @Test func theControlsFollowTheTurnAndItsOpenWork() {
    #expect(ComposerView.controls(activeTurn: nil, openWork: 0) == .send)
    #expect(ComposerView.controls(activeTurn: nil, openWork: 2) == .sendAndStop)
    #expect(ComposerView.controls(activeTurn: turn(.running), openWork: 0) == .stop)
    #expect(ComposerView.controls(activeTurn: turn(.running), openWork: 1) == .stop)
  }

  @Test func aThreadsOpenWorkIsTheSumOverItsTurns() {
    let thread = ConversationThread(
      id: "th", connectionId: "c", nativeThreadId: "n", title: "T",
      createdAt: "2026-11-01T10:00:00Z", updatedAt: "2026-11-01T10:00:00Z")
    let detail = ThreadDetail(
      thread: thread, turns: [turn(.terminal, openWork: 1), turn(.terminal, openWork: 2)], items: [],
      requests: [])
    #expect(detail.openWork == 3)
    #expect(detail.activeTurn == nil)
  }
}
