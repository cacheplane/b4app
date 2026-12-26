import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite @MainActor struct PopoverContentTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func ago(minutes: Double) -> String {
    Timestamp.string(from: now.addingTimeInterval(-minutes * 60))
  }

  /// Created an hour before `now`, last active four minutes before it.
  private func thread(title: String = "Fix the index", archived: Bool = false) -> ConversationThread {
    ConversationThread(
      id: "t", connectionId: "c", nativeThreadId: "n", title: title, archived: archived,
      createdAt: ago(minutes: 60), activity: ThreadActivity(lastActivityAt: ago(minutes: 4)))
  }

  private func turn(_ status: TurnStatus = .running, createdAt: String? = nil) -> Turn {
    Turn(
      id: "t1", threadId: "t", operationId: "op", status: status,
      outcome: status == .terminal ? .completed : nil, createdAt: createdAt ?? ago(minutes: 6))
  }

  private func command(_ command: String) -> DisplayItem {
    DisplayItem(
      id: "i1", threadId: "t", turnId: "t1", role: .tool, type: "commandExecution",
      payload: ["command": .string(command), "status": "inProgress"], sequence: 1, provenance: .live,
      createdAt: ago(minutes: 5))
  }

  private func details(
    turn: Turn? = nil, steps: [DisplayItem] = [], excerpt: String? = nil
  ) -> BriefDetails {
    BriefDetails(turn: turn, steps: steps, excerpt: excerpt)
  }

  private let card = CardContent(
    ask: "Wants to run a command.", chip: "swift test", directory: "/work/hub", more: 1,
    buttons: [.allowOnce(requestId: "r"), .deny(requestId: "r")], requestId: "r")

  private func content(
    _ state: ThreadState, thread: ConversationThread? = nil, needsOwner: Bool = false,
    card: CardContent? = nil, details: BriefDetails? = nil, project: String? = "hub",
    agent: String? = "Codex"
  ) -> PopoverContent {
    PopoverContent.of(
      PopoverContent.Input(
        thread: thread ?? self.thread(), state: state, needsOwner: needsOwner, card: card,
        details: details, project: project, agent: agent, now: now))
  }

  // MARK: ages

  private static let minute: TimeInterval = 60
  private static let hour: TimeInterval = 3_600
  private static let day: TimeInterval = 86_400

  @Test func eachUnitIsRoundedDown() {
    let cases: [(TimeInterval, String)] = [
      (0, "under a minute"), (59, "under a minute"), (-300, "under a minute"),
      (60, "1 min"), (119, "1 min"), (59 * Self.minute, "59 min"), (Self.hour - 1, "59 min"),
      (Self.hour, "1 hr"), (23 * Self.hour, "23 hr"), (Self.day - 1, "23 hr"),
      (Self.day, "1 day"), (2 * Self.day - 1, "1 day"), (6 * Self.day, "6 days"),
      (7 * Self.day, "1 week"), (14 * Self.day - 1, "1 week"), (35 * Self.day, "5 weeks"),
    ]
    for (seconds, words) in cases {
      #expect(LongAge.text(since: now.addingTimeInterval(-seconds), now: now) == words, "\(seconds)")
    }
  }

  @Test func agoIsJustNowUnderAMinute() {
    let cases: [(TimeInterval, String)] = [
      (0, "just now"), (59, "just now"), (-300, "just now"), (60, "1 min ago"),
      (3 * Self.day, "3 days ago"),
    ]
    for (seconds, words) in cases {
      #expect(LongAge.ago(since: now.addingTimeInterval(-seconds), now: now) == words, "\(seconds)")
    }
  }

  // MARK: status line

  @Test func theStatusLineSaysTheStateAndItsAge() {
    let cases: [(ThreadState, String)] = [
      (.approve, "Waiting 4 min"), (.reply, "Waiting 4 min"), (.failed, "Failed 4 min ago"),
      (.finished, "Replied 4 min ago"), (.quiet, "Last active 4 min ago"),
    ]
    for (state, words) in cases {
      let content = content(state)
      #expect(content.statusLine == words, "\(state)")
      #expect(content.state == state)
    }
  }

  @Test func aThreadWithNoActivityCountsFromItsCreation() {
    var bare = thread()
    bare.activity = nil
    #expect(content(.quiet, thread: bare).statusLine == "Last active 1 hr ago")
  }

  @Test func aWorkingThreadCountsFromItsTurn() {
    #expect(content(.working, details: details(turn: turn())).statusLine == "Working for 6 min")
    #expect(content(.working).statusLine == "Working")
    #expect(content(.working, details: details()).statusLine == "Working")
  }

  @Test func aTimeThatCannotBeReadLeavesTheWord() {
    var unread = thread()
    unread.activity?.lastActivityAt = "soon"
    let cases: [(ThreadState, String)] = [
      (.approve, "Waiting"), (.reply, "Waiting"), (.failed, "Failed"), (.finished, "Replied"),
      (.quiet, "Last active"),
    ]
    for (state, words) in cases {
      #expect(content(state, thread: unread).statusLine == words, "\(state)")
    }
    let working = details(turn: turn(createdAt: "soon"))
    #expect(content(.working, details: working).statusLine == "Working")
  }

  // MARK: title

  @Test func theTitleIsTheThreadsOrUntitled() {
    #expect(content(.quiet).title == "Fix the index")
    #expect(content(.quiet, thread: thread(title: "")).title == "Untitled")
  }

  // MARK: body

  @Test func aThreadThatNeedsTheOwnerShowsItsCard() {
    for state in [ThreadState.approve, .reply, .failed] {
      let shown = content(state, needsOwner: true, card: card, details: details(excerpt: "Done."))
      #expect(shown.body == .ask(card), "\(state)")
      #expect(shown.actions == .card(card.buttons), "\(state)")
    }
  }

  @Test func aThreadThatNeedsTheOwnerWithNoCardSaysAndOffersNothing() {
    for state in [ThreadState.approve, .reply, .failed] {
      let shown = content(state, needsOwner: true, details: details(excerpt: "Done."))
      #expect(shown.body == .none, "\(state)")
      #expect(shown.actions == .none, "\(state)")
    }
  }

  @Test func aWorkingThreadSaysWhatItsTurnIsDoing() {
    let running = details(turn: turn(), steps: [command("swift test")])
    #expect(content(.working, details: running).body == .words("swift test"))
    #expect(content(.working, details: details(turn: turn())).body == .words("Working"))
    // The brief's turn has ended, or it has none, while the list still says working.
    #expect(content(.working, details: details(turn: turn(.terminal))).body == .words("Working"))
    #expect(content(.working, details: details()).body == .words("Working"))
    #expect(content(.working).body == .none)
  }

  @Test func aFailedThreadTheOwnerHasReadSaysSo() {
    #expect(content(.failed).body == .words("The turn failed."))
    #expect(content(.failed, details: details(excerpt: "Done.")).body == .words("The turn failed."))
  }

  @Test func aThreadAtRestShowsItsLastReply() {
    for state in [ThreadState.finished, .quiet] {
      #expect(content(state, details: details(excerpt: "Done.")).body == .words("Done."), "\(state)")
      #expect(content(state).body == .none, "\(state)")
    }
  }

  /// "No messages yet" is only for a thread with no turn and no messages: a reply that is not quoted (it
  /// failed the excerpt's screen) is still a reply, so nothing is said of it.
  @Test func aThreadAtRestWithNoExcerptSaysSoOnlyWhenItHasNoMessages() {
    var imported = thread()
    imported.activity?.hasMessagesWithoutTurn = true
    var bare = thread()
    bare.activity = nil
    for state in [ThreadState.finished, .quiet] {
      #expect(content(state, details: details()).body == .words("No messages yet"), "\(state)")
      #expect(content(state, thread: bare, details: details()).body == .words("No messages yet"), "\(state)")
      #expect(content(state, details: details(turn: turn(.terminal))).body == .none, "\(state)")
      #expect(content(state, thread: imported, details: details()).body == .none, "\(state)")
      #expect(
        content(state, thread: imported, details: details(excerpt: "Done.")).body == .words("Done."),
        "\(state)")
    }
  }

  /// The row can name a thread's first turn before its details are read again: it has messages by then.
  @Test func aFirstTurnNotReadYetIsNotNoMessages() {
    var started = thread()
    started.activity?.latestTurnId = "t2"
    for state in [ThreadState.finished, .quiet] {
      #expect(content(state, thread: started, details: details()).body == .none, "\(state)")
      #expect(content(state, details: details()).body == .words("No messages yet"), "\(state)")
    }
  }

  /// Details read before the thread's latest turn say nothing of it: neither its start nor its words.
  /// With either turn not known they stand.
  @Test func detailsOfAnEarlierTurnAreIgnored() {
    var moved = thread()
    moved.activity?.latestTurnId = "t2"
    let old = details(turn: turn(), steps: [command("swift test")], excerpt: "Done.")
    #expect(content(.working, thread: moved, details: old).statusLine == "Working")
    #expect(content(.working, thread: moved, details: old).body == .none)
    #expect(content(.finished, thread: moved, details: old).body == .none)

    var same = thread()
    same.activity?.latestTurnId = "t1"
    for thread in [same, thread()] {
      #expect(content(.working, thread: thread, details: old).statusLine == "Working for 6 min")
      #expect(content(.working, thread: thread, details: old).body == .words("swift test"))
    }
    #expect(content(.quiet, thread: moved, details: details(excerpt: "Done.")).body == .words("Done."))
  }

  // MARK: footer

  @Test func theFooterLeavesOutWhatIsMissing() {
    #expect(content(.quiet).footer == "hub · Codex")
    #expect(content(.quiet, project: nil).footer == "Codex")
    #expect(content(.quiet, agent: nil).footer == "hub")
    #expect(content(.quiet, project: nil, agent: nil).footer == nil)
  }

  // MARK: actions

  @Test func everyOtherThreadIsArchivedOrUnarchived() {
    #expect(content(.working).actions == .none)
    for state in [ThreadState.failed, .finished, .quiet] {
      #expect(content(state).actions == .archive, "\(state)")
      #expect(content(state, thread: thread(archived: true)).actions == .unarchive, "\(state)")
    }
    // Archived changes nothing while the thread works or needs the owner.
    #expect(content(.working, thread: thread(archived: true)).actions == .none)
    for state in [ThreadState.approve, .reply, .failed] {
      let asks = content(state, thread: thread(archived: true), needsOwner: true, card: card)
      #expect(asks.actions == .card(card.buttons), "\(state)")
    }
  }
}
