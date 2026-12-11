import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The line above the composer while a turn holds the draft speaks in words, never a status's raw
/// value: the phone showed "A turn is waiting_for_user." during a live approval (2026-11-09).
@Suite struct ComposerTurnNoteTests {
  @Test(arguments: TurnStatus.allCases)
  func everyStatusReadsAsWords(_ status: TurnStatus) {
    let note = ComposerView.turnNote(for: status, steers: false)
    #expect(!note.contains("_"), "\(status): \(note)")
    #expect(note.hasSuffix("Your draft stays here until it finishes."))
  }

  /// A turn that can take a message no longer holds the draft; the statuses that still refuse do.
  @Test(arguments: TurnStatus.allCases)
  func aSteerableTurnSaysTheMessageJoinsIt(_ status: TurnStatus) {
    let note = ComposerView.turnNote(for: status, steers: true)
    #expect(!note.contains("_"), "\(status): \(note)")
    if status == .running || status == .waitingForUser {
      #expect(note.hasSuffix("What you send joins it."), "\(status): \(note)")
    } else {
      #expect(note.hasSuffix("Your draft stays here until it finishes."), "\(status): \(note)")
    }
  }

  @Test func waitingSaysItIsWaitingForYou() {
    #expect(
      ComposerView.turnNote(for: .waitingForUser, steers: false)
        == "The turn is waiting for you. Your draft stays here until it finishes.")
    #expect(
      ComposerView.turnNote(for: .running, steers: false)
        == "A turn is running. Your draft stays here until it finishes.")
    #expect(
      ComposerView.turnNote(for: .running, steers: true) == "A turn is running. What you send joins it.")
    #expect(
      ComposerView.turnNote(for: .waitingForUser, steers: true)
        == "The turn is waiting for you. What you send joins it.")
  }

  /// A running turn the runtime has not named yet takes no message (Send is not offered), so its note
  /// must not say the message joins it.
  @Test func aTurnWithoutItsNativeIdKeepsTheDraft() {
    for status in [TurnStatus.running, .waitingForUser] {
      func turn(_ nativeTurnId: String?) -> Turn {
        Turn(
          id: "t", threadId: "th", operationId: "op", nativeTurnId: nativeTurnId, status: status,
          submission: .acknowledged, outcome: nil, openWork: 0,
          createdAt: "2026-11-01T10:00:00Z", updatedAt: "2026-11-01T10:00:00Z")
      }
      #expect(
        ComposerView.turnNote(for: turn(nil), steers: true).hasSuffix(
          "Your draft stays here until it finishes."))
      #expect(ComposerView.turnNote(for: turn("n-t"), steers: true).hasSuffix("What you send joins it."))
      #expect(
        ComposerView.turnNote(for: turn("n-t"), steers: false).hasSuffix(
          "Your draft stays here until it finishes."))
    }
  }
}

/// Stop stands beside Send while a thread's agents work after its turn ended.
@Suite struct ComposerControlsTests {
  private func turn(_ status: TurnStatus, openWork: Int = 0, nativeTurnId: String? = "n-t") -> Turn {
    Turn(
      id: "t", threadId: "th", operationId: "op", nativeTurnId: nativeTurnId, status: status,
      submission: .acknowledged,
      outcome: status == .terminal ? .completed : nil, openWork: openWork,
      createdAt: "2026-11-01T10:00:00Z", updatedAt: "2026-11-01T10:00:00Z")
  }

  @Test func theControlsFollowTheTurnAndItsOpenWork() {
    #expect(ComposerView.controls(activeTurn: nil, openWork: 0, steers: false) == .send)
    #expect(ComposerView.controls(activeTurn: nil, openWork: 2, steers: false) == .sendAndStop)
    #expect(ComposerView.controls(activeTurn: turn(.running), openWork: 0, steers: false) == .stop)
    #expect(ComposerView.controls(activeTurn: turn(.running), openWork: 1, steers: false) == .stop)
  }

  /// Send stands beside Stop while a turn runs or waits on a runtime that takes a message mid-turn;
  /// while the turn is being sent, stopping or unknown, Stop alone, as before.
  @Test(arguments: TurnStatus.allCases)
  func aSteerableTurnOffersSendBesideStop(_ status: TurnStatus) {
    let controls = ComposerView.controls(activeTurn: turn(status), openWork: 0, steers: true)
    switch status {
    case .running, .waitingForUser: #expect(controls == .sendAndStop)
    case .submitting, .stopping, .reconciling: #expect(controls == .stop)
    case .terminal: #expect(controls == .stop)
    }
    #expect(ComposerView.controls(activeTurn: nil, openWork: 0, steers: true) == .send)
  }

  /// The coordinator steers only a turn the runtime has named: before its native id arrives a running
  /// turn keeps Stop alone, as Stop's own check does.
  @Test func aTurnWithoutItsNativeIdKeepsStop() {
    for status in [TurnStatus.running, .waitingForUser] {
      #expect(
        ComposerView.controls(activeTurn: turn(status, nativeTurnId: nil), openWork: 0, steers: true) == .stop
      )
      #expect(!ComposerView.joins(turn(status, nativeTurnId: nil)))
      #expect(ComposerView.joins(turn(status)))
    }
  }

  /// Only Codex and Claude Code take a message during a turn; B4 never does, so its turn keeps Stop.
  @Test func onlyCodexAndClaudeSteer() {
    #expect(ComposerView.steers(.codex))
    #expect(ComposerView.steers(.claude))
    #expect(!ComposerView.steers(.b4))
    #expect(!ComposerView.steers(.agentProtocol))
    #expect(!ComposerView.steers(nil))
    #expect(
      ComposerView.controls(activeTurn: turn(.running), openWork: 0, steers: ComposerView.steers(.b4))
        == .stop)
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
