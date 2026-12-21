import Foundation
import WorkspaceProtocol

/// What a card says and offers: a pure function of the thread's state and its brief, the requests it
/// waits on.
struct CardContent: Equatable {
  /// What the thread asks of the owner, up to three lines.
  var ask: String
  /// The command a command approval would run, in a chip under the ask.
  var chip: String?
  /// The directory the command would run in, under the chip.
  var directory: String?
  /// How many more requests wait after this one ("and N more").
  var more: Int
  var buttons: [CardButton]
  /// The request the card shows, whose progress and refusal it draws.
  var requestId: String?

  init(
    ask: String, chip: String? = nil, directory: String? = nil, more: Int = 0, buttons: [CardButton],
    requestId: String? = nil
  ) {
    self.ask = ask
    self.chip = chip
    self.directory = directory
    self.more = more
    self.buttons = buttons
    self.requestId = requestId
  }

  /// The status phrase the list already has for the thread, with a single Open.
  static func fallback(reason: String) -> CardContent {
    CardContent(ask: reason, buttons: [.open])
  }
}

/// A button on a card.
enum CardButton: Equatable {
  /// Each of these selects and opens the thread, as clicking the card does.
  case open, review, answer
  case allowOnce(requestId: String)
  case deny(requestId: String)
  case choice(requestId: String, questionId: String, label: String)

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
  /// The width of the command chip, in characters.
  static let chipColumns = 24

  /// How many lines the chip takes: words wrapped greedily at `chipColumns`, a longer word broken.
  static func chipLines(_ command: String) -> Int {
    var lines = 1
    var used = 0
    for word in command.split(whereSeparator: \.isWhitespace) {
      let length = word.count
      if used > 0 && used + 1 + length <= chipColumns {
        used += 1 + length
      } else {
        if used > 0 { lines += 1 }
        lines += (length - 1) / chipColumns
        used = (length - 1) % chipColumns + 1
      }
    }
    return lines
  }

  /// The request a card shows: the oldest that is not an async question, else the oldest async question.
  static func shown(in requests: [RuntimeRequest]) -> RuntimeRequest? {
    requests.first { !AsyncQuestions.isAsync($0.payload) } ?? requests.first
  }

  static func of(
    state: ThreadState, reason: String, requests: [RuntimeRequest]?, runtime: CardRuntime,
    canAnswer: Bool, now: Date
  ) -> CardContent {
    if state == .failed { return CardContent(ask: "The turn failed.", buttons: [.open]) }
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
      content.directory = nonEmpty(details?["cwd"]?.stringValue)
      if runtime == .harness && deniable {
        let short = command.map { !$0.contains(where: \.isNewline) && chipLines($0) <= 2 } ?? false
        content.buttons =
          short ? [.allowOnce(requestId: id), .deny(requestId: id)] : [.review, .deny(requestId: id)]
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
        if questions.count == 1, let only = questions.first, let labels = only.shortChoices {
          content.buttons = labels.map { .choice(requestId: id, questionId: only.id, label: $0) }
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

    /// The option labels, when the question is a plain pick of two or three short ones.
    var shortChoices: [String]? {
      guard plain, (2...3).contains(options.count), !options.contains(where: \.isEmpty) else { return nil }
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
      return Question(
        id: question["id"]?.stringValue ?? "", text: question["question"]?.stringValue ?? "",
        options: options, plain: plain)
    }
  }
}
