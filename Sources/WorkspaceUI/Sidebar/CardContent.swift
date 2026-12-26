import Foundation
import WorkspaceProtocol

/// What a card says and offers: a pure function of the thread's state and its brief, the requests it
/// waits on.
struct CardContent: Hashable {
  /// What the thread asks of the owner, in up to three lines unless `askWhole`.
  var ask: String
  /// The ask is drawn whole, with no line limit: a question whose choices are on the card.
  var askWhole = false
  /// The command a command approval would run, in a chip under the ask.
  var chip: String?
  /// The columns the chip wraps the command at.
  var columns: Int
  /// The command as the chip's own lines, when the chip can draw all of it (`chipWrap`): the card draws
  /// exactly these. Nil for a command the chip cuts, which is never offered Allow once.
  var chipLines: [String]? { chip.flatMap { Self.chipWrap($0, columns: columns) } }
  /// The directory the command would run in, under the chip.
  var directory: String?
  /// How many more requests wait after this one ("and N more").
  var more: Int
  var buttons: [CardButton]
  /// The request the card shows, whose progress and refusal it draws.
  var requestId: String?

  init(
    ask: String, askWhole: Bool = false, chip: String? = nil, columns: Int = chipColumns,
    directory: String? = nil, more: Int = 0, buttons: [CardButton], requestId: String? = nil
  ) {
    self.ask = ask
    self.askWhole = askWhole
    self.chip = chip
    self.columns = columns
    self.directory = directory
    self.more = more
    self.buttons = buttons
    self.requestId = requestId
  }

  /// The status phrase the list already has for the thread, with a single Open.
  static func fallback(reason: String) -> CardContent {
    CardContent(ask: reason, buttons: [.open])
  }

  /// What a failed thread's card says, whatever its brief holds.
  static let turnFailed = CardContent(ask: "The turn failed.", buttons: [.open])
}

/// A button on a card.
enum CardButton: Hashable {
  /// Each of these selects and opens the thread, as clicking the card does.
  case open, review, answer
  case allowOnce(requestId: String)
  case deny(requestId: String)
  case choice(requestId: String, questionId: String, label: String)

  /// Whether it answers its request; the others only open the thread.
  var answers: Bool {
    switch self {
    case .open, .review, .answer: false
    case .allowOnce, .deny, .choice: true
    }
  }

  /// The request it answers; nil for one that only opens the thread.
  var requestId: String? {
    switch self {
    case .open, .review, .answer: nil
    case .allowOnce(let id), .deny(let id), .choice(let id, _, _): id
    }
  }

  var title: String {
    switch self {
    case .open: "Open"
    case .review: "Review"
    case .answer: "Answer"
    case .allowOnce: "Allow once"
    case .deny: "Deny"
    case .choice(_, _, let label): label
    }
  }

  /// Drawn in ink with the card's own fill as its text.
  var isPrimary: Bool {
    switch self {
    case .open, .review, .answer, .allowOnce: true
    case .deny, .choice: false
    }
  }
}

/// How the request's connection takes an answer.
enum CardRuntime: Equatable {
  /// Codex and Claude.
  case harness
  /// An agent-protocol prompt; `supported` is a B4 peer's `protocol.prompt.` request.
  case prompt(supported: Bool)
  /// B4: read-only.
  case historical
}

extension CardContent {
  /// The longest question, in characters, whose choices are offered on the card.
  static let choiceQuestionLimit = 120

  /// The chip's width in characters in the Mac's popover, the most it has on a card, where the list's
  /// width decides on both platforms (`SidebarMetrics.chipColumns`), and its most lines.
  static let chipColumns = 24
  static let phoneChipColumns = 32
  static let chipLineLimit = 2

  /// The command as the lines the chip draws it in, or nil when the chip cannot show all of it. Every
  /// character must be printable ASCII, so each takes one column of the mono face and none is invisible
  /// or reorders the line, with single spaces between words and none at either end, so no space is lost
  /// where a line ends. Words are wrapped greedily at `columns` and never broken: every line break
  /// stands for exactly one space, so the command is its lines joined by one space and no other command
  /// draws the same. A word longer than `columns`, or more than `chipLineLimit` lines, is nil.
  static func chipWrap(_ command: String, columns: Int = chipColumns) -> [String]? {
    guard !command.isEmpty, command.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }),
      !command.hasPrefix(" "), !command.hasSuffix(" "), !command.contains("  ")
    else { return nil }
    var lines: [String] = []
    var line = ""
    for word in command.split(separator: " ") {
      guard word.count <= columns else { return nil }
      if line.isEmpty {
        line = String(word)
      } else if line.count + 1 + word.count <= columns {
        line += " " + word
      } else {
        lines.append(line)
        line = String(word)
      }
    }
    lines.append(line)
    return lines.count <= chipLineLimit ? lines : nil
  }

  /// The request a card shows: the oldest that is not an async question, else the oldest async question.
  static func shown(in requests: [RuntimeRequest]) -> RuntimeRequest? {
    requests.first { !AsyncQuestions.isAsync($0.payload) } ?? requests.first
  }

  /// `columns` is what the chip has room for where the card is drawn.
  static func of(
    state: ThreadState, reason: String, requests: [RuntimeRequest]?, runtime: CardRuntime,
    canAnswer: Bool, now: Date, columns: Int = chipColumns
  ) -> CardContent {
    if state == .failed { return .turnFailed }
    guard let requests else { return .fallback(reason: reason) }
    guard let request = shown(in: requests) else {
      return CardContent(ask: "Waiting for your reply.", buttons: [.open])
    }
    var content = CardContent(
      ask: attention(request), more: requests.count - 1, buttons: [.open], requestId: request.id)
    let details = request.payload["request"]
    let deniable = request.payload["answerable"]?.boolValue == true && canAnswer
    let id = request.id

    if case .prompt(let supported) = runtime {
      content.ask = nonEmpty(request.payload["detail"]?.stringValue) ?? "Needs your attention."
      if supported && canAnswer {
        let choices = RequestChoices.protocolChoices(request, now: now)
        if choices.contains(where: { $0.decision == .deny && $0.label == "Deny" }) {
          content.buttons = [.review, .deny(requestId: id)]
        } else if !choices.isEmpty {
          content.buttons = [.review]
        }
      }
      return content
    }

    switch request.kind {
    case .commandApproval:
      let command = nonEmpty(details?["command"]?.stringValue)
      content.ask = nonEmpty(details?["reason"]?.stringValue) ?? "Wants to run a command."
      content.chip = command
      content.columns = columns
      content.directory = nonEmpty(details?["cwd"]?.stringValue)
      if runtime == .harness && deniable {
        // Allow once only for a command the chip draws whole.
        content.buttons =
          content.chipLines != nil
          ? [.allowOnce(requestId: id), .deny(requestId: id)] : [.review, .deny(requestId: id)]
      }
    case .fileChangeApproval:
      if let path = nonEmpty(details?["path"]?.stringValue) {
        content.ask = "Wants to change " + path
      } else if let count = details?["fileChanges"]?.objectValue?.count, count > 0 {
        content.ask = "Wants to change \(count) file" + (count == 1 ? "" : "s")
      } else {
        content.ask = "Wants to change files."
      }
      if runtime == .harness && deniable { content.buttons = [.review, .deny(requestId: id)] }
    case .toolPermission:
      content.ask =
        nonEmpty(details?["toolName"]?.stringValue).map { "Wants to use " + $0 } ?? "Wants to use a tool."
      if runtime == .harness && deniable { content.buttons = [.review, .deny(requestId: id)] }
    case .userQuestion:
      let questions = AsyncQuestions.isAsync(request.payload) ? asyncQuestions(request) : questions(request)
      content.ask = nonEmpty(questions.first?.text) ?? "Has a question for you."
      if runtime == .harness && deniable {
        if questions.count == 1, let only = questions.first, let labels = only.cardChoices {
          content.buttons = labels.map { .choice(requestId: id, questionId: only.id, label: $0) }
          // A choice answers the question, so the card shows all of it.
          content.askWhole = true
        } else {
          content.buttons = [.answer]
        }
      }
    case .elicitation, .unknown:
      break
    }
    return content
  }

  private static func attention(_ request: RuntimeRequest) -> String {
    nonEmpty(request.payload["detail"]?.stringValue) ?? "Needs your attention."
  }

  private static func nonEmpty(_ text: String?) -> String? {
    guard let text, !text.isEmpty else { return nil }
    return text
  }

  /// One question, the same for a harness question and an async one.
  private struct Question {
    var id: String
    var text: String
    var options: [String]
    var plain: Bool
    /// An option says more than its label, which is all a button draws.
    var described = false

    /// The option labels, when a press on one answers a decision the card shows in full: a plain pick
    /// of two or three short labels with nothing more to them, for a question of one line's worth of
    /// words (no line break, at most `choiceQuestionLimit` characters), which the card draws whole.
    var cardChoices: [String]? {
      guard plain, !described, (2...3).contains(options.count),
        !options.contains(where: { $0.isEmpty || $0.contains(where: \.isNewline) }),
        !text.isEmpty, !text.contains(where: \.isNewline), text.count <= CardContent.choiceQuestionLimit
      else { return nil }
      let characters = options.reduce(0) { $0 + $1.count }
      return characters <= (options.count == 2 ? 20 : 16) ? options : nil
    }
  }

  private static func asyncQuestions(_ request: RuntimeRequest) -> [Question] {
    AsyncQuestions.questions(request.payload).map {
      Question(id: $0.id, text: $0.title, options: $0.options, plain: true)
    }
  }

  private static func questions(_ request: RuntimeRequest) -> [Question] {
    (request.payload["request"]?["questions"]?.arrayValue ?? []).map { question in
      let options = (question["options"]?.arrayValue ?? []).map { $0["label"]?.stringValue ?? "" }
      let plain =
        !RequestChoices.isMultiSelect(question) && question["isOther"]?.boolValue != true
        && question["isSecret"]?.boolValue != true
      let described = (question["options"]?.arrayValue ?? []).contains {
        !($0["description"]?.stringValue ?? "").isEmpty
      }
      return Question(
        id: question["id"]?.stringValue ?? "", text: question["question"]?.stringValue ?? "",
        options: options, plain: plain, described: described)
    }
  }
}
