import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The one thing the Mac's card says is wrong with a thread, and where it says it.
@Suite struct CardProblemTests {
  typealias F = CardFixture
  typealias Facts = CardProblem.Facts

  private func refused(_ reason: String, _ more: [String: JSONValue] = [:]) -> WorkspaceError {
    WorkspaceError(
      .protocolInvalid, "Refused. For a reason.",
      details: .object(["reason": .string(reason)].merging(more) { $1 }))
  }

  private func facts(_ error: WorkspaceError? = nil, _ change: (inout Facts) -> Void = { _ in }) -> Facts {
    var facts = Facts(connectionId: "codex-1", label: "Work Codex")
    facts.error = error?.message
    facts.failure = error
    facts.remedy = error.map { Remediation.for($0, connection: nil) }
    change(&facts)
    return facts
  }

  private func card(
    _ turns: [Turn], _ items: [DisplayItem], _ facts: Facts, requests: [RuntimeRequest] = [],
    retrying: String? = nil, open: Set<String> = []
  ) -> WorkCard? {
    WorkCard.of(
      F.detail(turns, items, requests: requests), open: open,
      asking: .init(facts: facts, retrying: retrying))
  }

  private static let signedOutTurn = [F.ended(.failed)]
  private static var signedOutItems: [DisplayItem] {
    [F.user(failure: .signedOut)] + F.working.dropFirst()
  }

  private func steps(_ card: WorkCard?) -> [WorkCard.Step] {
    (card?.rows ?? []).compactMap { if case .step(let step) = $0 { step } else { nil } }
  }

  /// The card's edge is lit exactly when the owner has to act: red where something failed, blue where the thread
  /// only asks.
  @Test func theEdgesToneFollowsWhatIsWrong() throws {
    var card = try #require(self.card([F.turn()], F.working, facts()))
    #expect(card.tone == nil)
    let kinds: [CardProblem.Kind] = [
      .lostContact, .signedOut, .folder, .session, .connection, .readOnly, .restart, .other,
    ]
    for kind in kinds {
      card.problem = CardProblem(kind: kind, title: "")
      #expect(card.tone == nil && !card.needsOwner, "\(kind)")
      card.problem?.needsOwner = true
      #expect(card.tone == (kind == .restart ? .asks : .failed), "\(kind)")
    }
    // What it asks comes first: that is what the owner can answer.
    var asking = try #require(
      self.card(
        [F.turn("t1", .waitingForUser)], F.working, facts(),
        requests: [F.request(kind: .commandApproval, ["command": "ls"])]))
    #expect(asking.tone == .asks)
    asking.problem = CardProblem(kind: .signedOut, title: "", needsOwner: true)
    #expect(asking.tone == .asks)
    asking.problem = nil
    asking.asked?.isBlocking = false
    #expect(asking.tone == nil)
  }

  @Test func lostContactIsSaidWhereItWasLost() throws {
    let lost = try #require(card([F.turn("t1", .reconciling)], F.working, facts()))
    #expect(lost.problem?.kind == .lostContact && lost.needsOwner)
    #expect(steps(lost).map(\.text) == F.steps)
    #expect(steps(lost)[2].mark == .step(.unknownRing) && steps(lost)[2].weight == .current)
    // Right under that step.
    let at = try #require(lost.rows.firstIndex { $0.id == "problem-lostContact" })
    #expect(lost.rows[at - 1].id == F.stepId(2))
    #expect(lost.problem?.title == "Lost contact with Codex")
    #expect(
      lost.problem?.text
        == "It may have finished this step, or still be running. Move on to send a new message.")
    #expect(lost.problem?.buttons.map(\.label) == ["Check again", "Move on"])
    #expect(
      lost.spoken
        == "Step 3 of 4, Run the sync tests, unknown. Lost contact with Codex. \(lost.problem?.text ?? "")")

    // Without a plan it takes the place of "Working".
    let alone = card([F.turn("t1", .reconciling)], [F.user()], facts())
    #expect(steps(alone).map(\.text) == ["Lost contact with Codex"])
    #expect(alone?.problem?.text?.hasPrefix("It may have finished, or") == true)
    // Nothing else is said, and nothing can be answered.
    let asked = card(
      [F.turn("t1", .reconciling)], F.working, facts(refused("folder_gone")),
      requests: [F.request(kind: .commandApproval, ["command": "ls"])])
    #expect(asked?.problem?.kind == .lostContact && asked?.asked == nil)
  }

  @Test func aSignedOutTurnKeepsItsCardUntilSignedIn() throws {
    let out = facts { $0.authStatus = .required }
    let held = try #require(card(Self.signedOutTurn, Self.signedOutItems, out))
    #expect(held.problem?.title == "Codex is signed out" && held.needsOwner)
    #expect(held.problem?.buttons.map(\.action) == [.signIn(connectionId: "codex-1")])
    #expect(steps(held)[2].mark == .problem && steps(held)[1].mark == .step(.check))
    #expect(held.rows.map(\.id).contains("problem-signedOut") && held.turnId == "t1")
    // The transcript leaves its work to the card meanwhile, and then draws its line.
    let detail = F.detail(Self.signedOutTurn, Self.signedOutItems)
    let holds = CardProblem.heldTurn(in: detail, facts: out)
    #expect(holds == "t1")
    func lines(_ holds: String?) -> Int {
      DenseTranscript.entries(
        items: detail.items, turns: detail.turns, open: [], form: .card, holds: holds
      ).count { if case .turnLine = $0 { true } else { false } }
    }
    #expect(lines(holds) == 0 && lines(nil) == 1)
    // While the browser is open it waits.
    #expect(card(Self.signedOutTurn, Self.signedOutItems, facts { $0.authStatus = .authenticating }) != nil)
    // Without a plan, and with an agent of its still at work, it is said and what ran can be opened.
    let alone = [F.user(failure: .signedOut), F.runs("c1"), F.agent("a1")]
    let both = steps(card([F.ended(.failed, openWork: 1)], alone, out))
    #expect(both.map(\.id) == [WorkCard.soleId, "a1"])
    #expect(both[0].text == "Codex is signed out" && both[0].mark == .problem && both[0].canOpen)
    #expect(card(Self.signedOutTurn, Self.signedOutItems, facts()) == nil)
    // Another message was sent.
    let later = card([Self.signedOutTurn[0], F.ended(.completed, "t2")], Self.signedOutItems, out)
    #expect(later == nil)
    // A failure with nothing to press is the line's at once.
    let limit = [F.user(failure: .usageLimit)] + F.working.dropFirst()
    #expect(card(Self.signedOutTurn, limit, out) == nil)
    // Refused before there was a turn.
    let refusal = WorkspaceError(.authRequired, "Signed out.")
    let early = card([], [], facts(refusal) { $0.authStatus = .required })
    #expect(early?.rows.map(\.id) == ["problem", "problem-signedOut"])
  }

  @Test func aGoneFolderIsShown() {
    let folder = NSHomeDirectory() + "/repos/sync-lab"
    let gone = card([F.ended()], F.finished, facts(refused("folder_gone", ["folder": .string(folder)])))
    #expect(steps(gone).map(\.text) == ["This thread's folder is gone"])
    #expect(gone?.problem?.path == "~/repos/sync-lab" && gone?.needsOwner == true)
    #expect(gone?.problem?.buttons.map(\.action) == [.newThread])
  }

  @Test func aRestartSaysWhatItEnds() {
    func text(_ items: [DisplayItem], _ agents: Int, _ commands: Int, _ tasks: [JSONValue] = []) -> String? {
      let error = refused(
        "restart_required",
        [
          "agents": .number(Double(agents)), "commands": .number(Double(commands)),
          "backgroundTasks": .array(tasks),
        ])
      let made = card([F.ended(openWork: agents)], items, facts(error) { $0.kind = .claude })
      #expect(made?.problem?.title == "Claude has to restart to use the new settings")
      #expect(made?.problem?.needsOwner == true)
      return made?.problem?.text
    }
    #expect(
      text(F.finished, 0, 0)
        == "The conversation carries on. Anything allowed for the session is asked again.")
    let working = F.finished + [F.agent("a1")]
    #expect(text(working, 1, 0) == "This ends what is still running: check the hub's query.")
    #expect(
      text(working, 1, 1, ["npm run dev"])
        == "This ends what is still running: check the hub's query, npm run dev.")
    // One it cannot name.
    #expect(
      text(working, 2, 1, ["npm run dev"]) == "This ends 2 agents and 1 background command still running.")
  }

  @Test func whatStopsAMessageIsSaidQuietly() {
    let session = card([F.ended()], F.finished, facts { $0.continuity = "It is gone." })
    #expect(session?.problem?.title == "Continuation is unavailable" && session?.needsOwner == false)
    #expect(session?.problem?.buttons.map(\.label) == ["New thread", "Check again"])
    let off = card([F.ended()], F.finished, facts { $0.unavailable = "Connection inactive." })
    #expect(steps(off).map(\.text) == ["Connection inactive"])
    #expect(off?.problem?.buttons.map(\.action) == [.openConnections])
    let old = card(
      [F.ended()], F.finished,
      facts {
        $0.kind = .b4
        $0.unavailable = "This historical conversation is read-only."
      })
    #expect(old?.rows.count == 1 && old?.problem?.buttons.isEmpty == true && old?.needsOwner == false)
  }

  /// Whatever its last turn left open, there is nothing there to answer or to find out.
  @Test(arguments: [TurnStatus.reconciling, .waitingForUser])
  func aConversationThatCanOnlyBeReadOffersNothing(_ status: TurnStatus) {
    let asked = F.request(kind: .commandApproval, ["command": "ls"])
    let old = card(
      [F.turn("t1", status)], F.working,
      facts {
        $0.kind = .b4
        $0.unavailable = "This historical conversation is read-only."
      }, requests: [asked])
    #expect(old?.problem?.kind == .readOnly && old?.problem?.buttons.isEmpty == true)
    #expect(old?.asked == nil && old?.needsOwner == false)
    #expect(steps(old).map(\.text) == F.steps + ["This historical conversation is read-only"])
  }

  @Test func oneIsSaidAtATime() {
    let folder = facts(refused("folder_gone")) { $0.continuity = "It is gone." }
    #expect(card([F.ended()], F.finished, folder)?.problem?.kind == .folder)
    let session = facts(WorkspaceError(.internalError, "Oops.")) {
      $0.continuity = "It is gone."
      $0.authStatus = .required
    }
    #expect(card(Self.signedOutTurn, Self.signedOutItems, session)?.problem?.kind == .session)
    let out = facts(WorkspaceError(.internalError, "Oops.")) { $0.authStatus = .required }
    #expect(card(Self.signedOutTurn, Self.signedOutItems, out)?.problem?.kind == .signedOut)
    // What the owner can answer goes first.
    let asked = F.request(kind: .commandApproval, ["command": "ls"])
    let waiting = [F.turn("t1", .waitingForUser)]
    let off = facts { $0.unavailable = "Connection inactive." }
    #expect(card(waiting, F.working, off, requests: [asked])?.problem == nil)
    // What the owner just did, and came to nothing, is said beside it. The request stays the one in view.
    let both = card(waiting, F.working, folder, requests: [asked])
    #expect(both?.problem?.kind == .folder && both?.asked?.id == asked.id)
    #expect(both?.top == F.stepId(2))
    // A question the agent does not wait on leaves room for it.
    let aside = card([F.ended()], F.finished, folder, requests: [F.aside()])
    #expect(aside?.problem?.kind == .folder && aside?.aside != nil)
  }

  @Test func anotherErrorHasDetailsAndCanBeDismissed() {
    let error = WorkspaceError(
      .endpointUnavailable, "Codex did not answer.", details: ["nativeMessage": "socket closed"])
    let said = card([F.ended()], F.finished, facts(error))
    #expect(steps(said).map(\.text) == ["Codex did not answer"])
    #expect(steps(said).first?.isWhole == true)
    #expect(
      said?.problem?.text
        == "Check that the server or runtime is running, then try again; nothing was re-sent.")
    #expect(said?.problem?.buttons.map(\.id) == ["remediation", "recovery-dismiss"])
    #expect(said?.problem?.details == .init(code: "endpoint_unavailable", text: "socket closed"))
    #expect(said?.needsOwner == false)
    // Under the steps of a turn that goes on.
    let running = card([F.turn()], F.working, facts(error))
    #expect(steps(running).count == 5 && running?.top == F.stepId(1))
  }

  @Test func aTurnsFailureIsItsLines() {
    let error = WorkspaceError(.allowanceExceeded, "Out of allowance.")
    let ofTurn = facts(error) { $0.failedTurn = "t1" }
    let known = [F.user(failure: .usageLimit)] + F.working.dropFirst()
    #expect(card([F.ended(.failed)], known, ofTurn) == nil)
    // A message that never left has no line to say it: the reason and its fix are the card's.
    let missing = facts(WorkspaceError(.missingExecutable, "Codex was not found.")) {
      $0.failedTurn = "t1"
    }
    let unsent = card(
      [F.ended(.failed, submission: .prepared)], [F.user(failure: .runtimeMissing)], missing)
    #expect(unsent?.problem?.kind == .other && unsent?.problem?.buttons.isEmpty == false)
    // Its end is on its way.
    #expect(card([F.turn()], F.working, ofTurn)?.problem == nil)
    // The line can only say "Failed": the words are not lost.
    #expect(card([F.ended(.failed)], F.working, ofTurn)?.problem?.kind == .other)
  }

  /// It has no line until its agents end, so its card says why, also after a relaunch, when no error is known.
  @Test func aTurnThatFailedWhileItsAgentsWorkSaysWhy() {
    let items = [F.user(failure: .usageLimit), F.agent("a1")]
    let turns = [F.ended(.failed, openWork: 1)]
    let error = facts(WorkspaceError(.allowanceExceeded, "Out of allowance.")) { $0.failedTurn = "t1" }
    for known in [facts(), error] {
      let problem = card(turns, items, known)?.problem
      #expect(problem?.title == "Usage limit reached" && problem?.needsOwner == false)
      #expect(problem?.text == "Codex has used up its plan's allowance for now.")
      #expect(problem?.buttons == [])
    }
    // An error of its own is said first, and one that ended well has nothing to say.
    #expect(card(turns, items, facts(WorkspaceError(.internalError, "Oops.")))?.problem?.title == "Oops.")
    #expect(card([F.ended(.completed, openWork: 1)], [F.user(), F.agent("a1")], facts())?.problem == nil)
  }

  /// Its card is not kept for a sign-in that would not let a message go: the turn has its line, not "Working".
  @Test func aSignedOutTurnIsNotHeldUnderAnotherProblem() {
    let both = facts {
      $0.authStatus = .required
      $0.continuity = "It is gone."
    }
    let detail = F.detail(Self.signedOutTurn, Self.signedOutItems)
    #expect(CardProblem.heldTurn(in: detail, facts: both) == nil)
    let said = card(Self.signedOutTurn, Self.signedOutItems, both)
    #expect(steps(said).map(\.text) == ["Continuation is unavailable"] && said?.turnId == nil)
  }

  /// One thing is said at a time, so the list says an error the card has no room for.
  @Test func anErrorTheCardLeavesOutIsSaidElsewhere() {
    let error = WorkspaceError(.internalError, "Oops.")
    let ended = F.detail([F.ended()], F.finished)
    func said(
      _ facts: Facts, _ detail: ThreadDetail, asked: Bool = false
    ) -> Bool {
      CardProblem.isErrorSaid(
        CardProblem.of(detail, facts: facts, isAsked: asked), isAsked: asked, in: detail, facts: facts)
    }
    #expect(said(facts(error), ended))
    #expect(said(facts(refused("folder_gone")), ended) && said(facts(refused("restart_required")), ended))
    #expect(!said(facts(error) { $0.continuity = "It is gone." }, ended))
    #expect(!said(facts(error) { $0.unavailable = "Connection inactive." }, ended))
    #expect(!said(facts(error), F.detail([F.turn("t1", .reconciling)], F.working)))
    let out = F.detail(Self.signedOutTurn, Self.signedOutItems)
    #expect(!said(facts(error) { $0.authStatus = .required }, out))
    // The words of the problem in view are not said twice.
    let refusal = facts(WorkspaceError(.authRequired, "Signed out.")) { $0.authStatus = .required }
    #expect(said(refusal, out))
    var gone = ended
    gone.thread.continuity = .missing
    #expect(
      said(facts(WorkspaceError(.nativeSessionMissing, "Gone.")) { $0.continuity = "It is gone." }, gone))
    // Nor is a turn's own, which is its line's.
    let failed = facts(error) {
      $0.failedTurn = "t1"
      $0.unavailable = "Connection inactive."
    }
    #expect(said(failed, F.detail([F.ended(.failed)], [F.user(failure: .usageLimit)])))
    // Which it has not while its agents work: its card says it, unless there is something else to say.
    let agents = F.detail([F.ended(.failed, openWork: 1)], [F.user(failure: .usageLimit), F.agent("a1")])
    let own = facts(error) { $0.failedTurn = "t1" }
    #expect(said(own, agents) && said(own, agents, asked: true) && !said(failed, agents))
  }

  @Test func tryingAgainIsTheCommandsRow() {
    let words = TurnFailure?.some(.connection).retrying
    let again = card([F.turn()], F.working, facts(), retrying: words)
    #expect(again?.problem == nil && again?.needsOwner == false)
    let doing = again?.rows.compactMap { if case .doing(let doing) = $0 { doing } else { nil } }
    #expect(doing?.map(\.text) == ["Connection problem. Trying again."])
    #expect(doing?.first?.startedAt == nil && doing?.first?.isMono == false)
    #expect(TurnFailure?.none.retrying == "Something went wrong. Trying again.")
  }
}
