import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// How the Mac's field fits its two pickers. The widths are round numbers near the drawn ones.
@Suite struct FieldFitTests {
  /// The field in the narrowest column (480 pt) and in the widest.
  private static let narrow: CGFloat = 432
  private static let wide: CGFloat = 672

  private func fit(
    _ width: CGFloat, model: CGFloat = 60, permission: CGFloat = 120, nextTurn: CGFloat = 0,
    neverAsks: Bool = false
  ) -> FieldFit {
    FieldFit.of(
      FieldFit.Input(
        width: width, model: model, permission: permission, shield: 36, nextTurn: nextTurn,
        neverAsks: neverAsks, around: 70))
  }

  @Test func everythingIsInWordsWhereThereIsRoom() {
    #expect(fit(Self.wide) == FieldFit())
    #expect(fit(Self.wide, nextTurn: 60) == FieldFit(saysNextTurn: true))
  }

  @Test func thePermissionIsItsShieldWhenTheTextWouldHaveLessThan200() {
    // 432 less 70 around leaves 362, so the two may take 162.
    #expect(fit(Self.narrow, permission: 102) == FieldFit())
    #expect(fit(Self.narrow, permission: 103) == FieldFit(permissionInWords: false))
  }

  /// "next turn" is the first to go, and never takes the permission's words with it.
  @Test func nextTurnShrinksNothingElse() {
    #expect(fit(Self.narrow, permission: 100, nextTurn: 60) == FieldFit())
    #expect(fit(Self.narrow, nextTurn: 60) == fit(Self.narrow))
  }

  @Test func aPermissionThatNeverAsksKeepsItsWordsAndTheModelIsCut() {
    #expect(fit(Self.narrow, model: 150, neverAsks: true) == FieldFit(modelWidth: 96))
    // A short name has nothing to cut.
    #expect(fit(Self.narrow, model: 90, neverAsks: true) == FieldFit())
    #expect(fit(Self.wide, model: 150, neverAsks: true) == FieldFit())
  }

  /// A model's name of any length leaves room to write.
  @Test func anEndlessModelNameIsCutBesideTheShield() {
    let drawn = fit(Self.narrow, model: 900)
    #expect(drawn == FieldFit(permissionInWords: false, modelWidth: 362 - 36 - FieldFit.textFloor))
    #expect(fit(Self.narrow, model: 200) == FieldFit(permissionInWords: false))
  }

  @Test func aFieldNotLaidOutYetHidesNothing() { #expect(fit(0, model: 900) == FieldFit()) }
}

@Suite struct FieldButtonTests {
  private typealias Input = FieldButton.Input

  @Test func anIdleThreadHasASendThatNeedsText() {
    #expect(FieldButton.of(Input()) == .send(enabled: false))
    #expect(FieldButton.of(Input(hasText: true)) == .send(enabled: true))
  }

  @Test func workIsStoppedUntilThereIsTextToSend() {
    #expect(FieldButton.of(Input(works: true, canStop: true)) == .stop(enabled: true))
    #expect(FieldButton.of(Input(works: true)) == .stop(enabled: false))
    #expect(FieldButton.of(Input(hasText: true, works: true, canStop: true)) == .send(enabled: true))
  }

  /// B4, or a turn being sent, stopping or of unknown outcome: the draft waits.
  @Test func aTurnThatTakesNoMessageKeepsStop() {
    let input = Input(hasText: true, takesMessage: false, works: true, canStop: true)
    #expect(FieldButton.of(input) == .stop(enabled: true))
  }

  @Test func aThreadThatCannotGoOnHasADimmedSend() {
    #expect(FieldButton.of(Input(hasText: true, takesMessage: false)) == .send(enabled: false))
  }

  /// A model chosen mid-turn makes the model busy for a moment: Stop never takes Send's place under a press.
  @Test func beingBusyDimsSendAndNothingElse() {
    #expect(
      FieldButton.of(Input(hasText: true, busy: true, works: true, canStop: true)) == .send(enabled: false))
    #expect(FieldButton.of(Input(busy: true, works: true, canStop: true)) == .stop(enabled: true))
  }

  @Test func aMessageOnItsWayIsAStopThatCannotBePressed() {
    #expect(FieldButton.of(Input(sending: true)) == .stop(enabled: false))
    #expect(FieldButton.of(Input(sending: true, works: true, canStop: true)) == .stop(enabled: false))
    #expect(FieldButton.of(Input(hasText: true, sending: true, works: true)) == .send(enabled: false))
  }
}

@Suite struct StopHoldTests {
  private let start = Date(timeIntervalSinceReferenceDate: 0)
  private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

  @Test func stopWaitsASecondAfterItTookSendsPlace() {
    var hold = StopHold()
    hold.note(.send(enabled: true), threadId: "t", now: start)
    #expect(!hold.holds(now: start))
    hold.note(.stop(enabled: false), threadId: "t", now: at(1))
    #expect(hold.holds(now: at(1.9)))
    // Drawn again, or enabled, is no new turn.
    hold.note(.stop(enabled: true), threadId: "t", now: at(1.5))
    #expect(hold.holds(now: at(1.9)))
    #expect(!hold.holds(now: at(2)))
  }

  @Test func everyTurnFromSendStartsItAgain() {
    var hold = StopHold()
    hold.note(.send(enabled: true), threadId: "t", now: start)
    hold.note(.stop(enabled: true), threadId: "t", now: at(1))
    hold.note(.send(enabled: true), threadId: "t", now: at(5))
    #expect(!hold.holds(now: at(5)))
    hold.note(.stop(enabled: true), threadId: "t", now: at(6))
    #expect(hold.holds(now: at(6.5)))
  }

  /// A thread opened while it works: there was no Send under the pointer.
  @Test func aThreadOpenedAtWorkCanBeStoppedAtOnce() {
    var hold = StopHold()
    hold.note(.stop(enabled: true), threadId: "a", now: start)
    #expect(!hold.holds(now: start))
    hold.note(.send(enabled: false), threadId: "b", now: at(1))
    hold.note(.stop(enabled: true), threadId: "a", now: at(2))
    #expect(!hold.holds(now: at(2)))
  }
}

@Suite struct NextTurnTests {
  private func thread(model: String?, permission: String?) -> ConversationThread {
    var thread = PhoneFixture.thread("t", owner: nil)
    thread.model = model
    thread.permission = permission
    return thread
  }

  private func message(_ id: String, turn: String, _ sent: SentWith?) -> DisplayItem {
    let text: [String: JSONValue] = ["text": "Go"]
    return DisplayItem(
      id: id, threadId: "t", turnId: turn, role: .user, type: "userMessage",
      payload: sent.map { $0.recorded(in: text) } ?? .object(text), sequence: 0, provenance: .live,
      createdAt: PhoneFixture.at(0))
  }

  private let running = Turn(id: "b", threadId: "t", operationId: "op", nativeTurnId: "n", status: .running)

  @Test func itSaysWhichChoiceTheRunningTurnDoesNotHave() {
    let items = [
      message("1", turn: "a", SentWith(model: "opus", permission: "plan")),
      message("2", turn: "b", SentWith(model: "sonnet", permission: "plan")),
    ]
    func next(_ model: String?, _ permission: String?) -> NextTurn {
      NextTurn.of(thread(model: model, permission: permission), items: items, activeTurn: running)
    }
    #expect(next("sonnet", "plan") == NextTurn())
    #expect(next("opus", "plan") == NextTurn(model: true))
    #expect(next("sonnet", "acceptEdits") == NextTurn(permission: true))
    // Back to the runtime's own choice is a change too.
    #expect(next(nil, "plan") == NextTurn(model: true))
  }

  @Test func aMessageThatJoinedIsLookedPast() {
    let items = [
      message("1", turn: "b", SentWith(model: "opus", permission: nil)), message("2", turn: "b", nil),
    ]
    let next = NextTurn.of(thread(model: "sonnet", permission: nil), items: items, activeTurn: running)
    #expect(next == NextTurn(model: true))
  }

  @Test func nothingIsSaidWithNoTurnOrNoRecord() {
    let changed = thread(model: "sonnet", permission: "plan")
    let sent = [message("1", turn: "b", SentWith(model: nil, permission: nil))]
    #expect(NextTurn.of(changed, items: sent, activeTurn: nil) == NextTurn())
    #expect(NextTurn.of(changed, items: [message("1", turn: "b", nil)], activeTurn: running) == NextTurn())
  }
}
