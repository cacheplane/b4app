import Foundation
import WorkspaceProtocol

/// The details of a brief that the popover reads.
struct BriefDetails: Equatable {
  var turn: Turn?
  var steps: [DisplayItem]
  var excerpt: String?
}

/// A time as a popover says it, in words where a row has `CompactAge`.
enum LongAge {
  /// "under a minute", "4 min", "2 hr", "1 day", "3 days", "1 week", "5 weeks"; each rounded down.
  /// A `since` ahead of `now` (a clock that disagrees) reads as under a minute.
  static func text(since: Date, now: Date) -> String {
    let minutes = minutes(since: since, now: now)
    if minutes < 1 { return "under a minute" }
    if minutes < 60 { return "\(minutes) min" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours) hr" }
    let days = hours / 24
    if days < 7 { return days == 1 ? "1 day" : "\(days) days" }
    let weeks = days / 7
    return weeks == 1 ? "1 week" : "\(weeks) weeks"
  }

  /// `text` and " ago", or "just now" under a minute.
  static func ago(since: Date, now: Date) -> String {
    minutes(since: since, now: now) < 1 ? "just now" : text(since: since, now: now) + " ago"
  }

  private static func minutes(since: Date, now: Date) -> Int {
    max(Int(now.timeIntervalSince(since)), 0) / 60
  }
}

/// What a row's popover says and offers: a pure function of the thread, its state and its brief.
struct PopoverContent: Equatable {
  enum Body: Hashable {
    /// A thread that needs the owner: the card's own ask, chip, directory and "and N more".
    case ask(CardContent)
    case words(String)
    /// Not read yet, the read failed, or the last reply is not one to quote: line 3 is not drawn.
    case none
  }

  enum Actions: Equatable {
    case card([CardButton])
    case archive
    case unarchive
    case none
  }

  var state: ThreadState
  var statusLine: String
  var title: String
  var body: Body
  /// "hub · Codex"; a part that is missing is left out, and nil when both are.
  var footer: String?
  var actions: Actions

  struct Input {
    var thread: ConversationThread
    var state: ThreadState
    var needsOwner: Bool
    /// The card's content for a thread that needs the owner.
    var card: CardContent?
    /// Nil until a detailed brief is stored.
    var details: BriefDetails?
    var project: String?
    var agent: String?
    var now: Date
  }

  static func of(_ input: Input) -> PopoverContent {
    var input = input
    // Details read before the thread's latest turn say nothing of it.
    if let read = input.details?.turn?.id, let latest = input.thread.activity?.latestTurnId, read != latest {
      input.details = nil
    }
    let footer = [input.project, input.agent].compactMap { $0 }.joined(separator: " · ")
    return PopoverContent(
      state: input.state, statusLine: statusLine(input),
      title: input.thread.title.isEmpty ? "Untitled" : input.thread.title,
      body: body(input), footer: footer.isEmpty ? nil : footer, actions: actions(input))
  }

  /// The state's word and how long it has been so: a working thread counts from its turn's start, every
  /// other from its last activity (its creation when it has none). The word alone when the time is not
  /// known.
  private static func statusLine(_ input: Input) -> String {
    let thread = input.thread
    let time =
      input.state == .working
      ? input.details?.turn?.createdAt : thread.activity?.lastActivityAt ?? thread.createdAt
    let since = time.flatMap(Timestamp.date(from:))
    func line(_ word: String, _ age: (Date) -> String) -> String {
      since.map { word + " " + age($0) } ?? word
    }
    func ago(_ since: Date) -> String { LongAge.ago(since: since, now: input.now) }
    func length(_ since: Date) -> String { LongAge.text(since: since, now: input.now) }
    switch input.state {
    case .approve, .reply: return line("Waiting", length)
    case .failed: return line("Failed", ago)
    case .finished: return line("Replied", ago)
    case .working: return line("Working") { "for " + length($0) }
    case .quiet: return line("Last active", ago)
    }
  }

  private static func body(_ input: Input) -> Body {
    if input.needsOwner { return input.card.map(Body.ask) ?? .none }
    if input.state == .failed { return .words("The turn failed.") }
    guard let details = input.details else { return .none }
    switch input.state {
    case .working:
      let doing = details.turn.flatMap { DenseTranscript.doing(turn: $0, items: details.steps) }
      return .words(doing ?? "Working")
    case .finished, .quiet:
      if let excerpt = details.excerpt { return .words(excerpt) }
      // A reply the excerpt's screen refused comes as none too, so only a thread with no turn and no
      // messages is said to have none. The row may name the first turn before these details have it.
      let activity = input.thread.activity
      let isEmpty =
        details.turn == nil && activity?.latestTurnId == nil && activity?.hasMessagesWithoutTurn != true
      return isEmpty ? .words("No messages yet") : .none
    // Approve and reply always need the owner, and failed is answered above.
    case .approve, .reply, .failed:
      return .none
    }
  }

  private static func actions(_ input: Input) -> Actions {
    if input.needsOwner { return input.card.map { .card($0.buttons) } ?? .none }
    if input.state == .working { return .none }
    return input.thread.archived ? .unarchive : .archive
  }
}
