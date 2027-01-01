import Foundation
import WorkspaceProtocol

/// One request as the Mac's card says it: what it asks, in full, and what answers it. No SwiftUI.
struct CardRequest: Equatable, Sendable, Identifiable {
  enum Ask: Equatable, Sendable {
    case command(String)
    case files([FileChange])
    /// The plan's own text, which is Markdown.
    case plan(String)
    /// An address, or what the tool is given.
    case tool(String?)
    case question(CardQuestion)
    /// Nothing here answers it, and why.
    case note(String)
  }

  struct Button: Equatable, Sendable, Identifiable {
    enum Weight: Equatable, Sendable { case primary, quiet, words }
    var decision: RuntimeDecision
    var label: String
    /// The accessibility identifier.
    var id: String
    var weight: Weight
  }

  var id: String
  /// "Change 2 files": the row's own words where it has a line to itself.
  var title: String
  /// Said over the ask inside a step. A command says itself.
  var saysTitle = true
  var ask: Ask
  /// Why the runtime asks, over the ask.
  var reason: String? = nil
  /// What else a yes lets it do, under the ask.
  var notes: [String] = []
  var buttons: [Button] = []
  /// What the wider yes covers, when that is more than what is asked here.
  var reach: String? = nil
  /// The work cannot go on until the owner acts.
  var isBlocking = true
  /// Codex went on without an answer: it can be dismissed.
  var canDismiss = false

  var state: ThreadState {
    if case .question = ask { return .reply }
    return .approve
  }

  var question: CardQuestion? {
    if case .question(let question) = ask { return question }
    return nil
  }
}

/// The question of a request that is in view: one at a time, though a request may ask several.
struct CardQuestion: Equatable, Sendable {
  struct Option: Equatable, Sendable {
    var label: String
    var detail: String? = nil
  }

  var id: String
  var text: String
  var options: [Option] = []
  /// Several may be picked: they are ticked, then sent.
  var isMulti = false
  /// What is typed is hidden, so it has a field of its own in the card.
  var isSecret = false
  var ticked: Set<Int> = []
  var place = 1
  var count = 1

  var isLast: Bool { place == count }
  var hasBack: Bool { place > 1 }
  /// What sends the ticks, or the secret.
  var sendTitle: String { isLast ? "Send answers" : "Next" }

  static let shortLabel = 24
  static let shortCount = 4

  /// Its choices are rows, not buttons in a line: they say more than a few words.
  var hasRows: Bool {
    isMulti || options.count > Self.shortCount
      || options.contains { $0.detail != nil || $0.label.count > Self.shortLabel }
  }
}

/// How far the owner has come through a request's questions, kept by the model until they are sent.
struct QuestionProgress: Equatable, Sendable {
  var at = 0
  var answers: [String: [String]] = [:]
  var ticked: [String: Set<Int>] = [:]

  /// Answers `questionId`, of `count`, and goes on to the next. All the answers after the last one, which stays
  /// in view until they have arrived.
  mutating func give(_ answer: [String], to questionId: String, of count: Int) -> [String: [String]]? {
    answers[questionId] = answer
    if at + 1 < count {
      at += 1
      return nil
    }
    return answers
  }

  mutating func back() { at = max(0, at - 1) }
}

/// One file a request would change: its difference and how much of it there is.
struct FileChange: Equatable, Sendable {
  var path: String
  /// Where a file that is moved goes.
  var movedTo: String? = nil
  var isDeleted = false
  var diff: String?
  var added = 0
  var removed = 0

  init(path: String, diff: String?, isWhole: Bool = false, isRemoval: Bool = false) {
    self.path = path
    self.diff = diff
    var lines = (diff ?? "").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    if lines.last?.isEmpty == true { lines.removeLast() }
    if isWhole {
      // A new or removed file's difference is what it holds, with no signs before its lines.
      if isRemoval { removed = lines.count } else { added = lines.count }
    } else {
      // Up to a difference's first `@@` are its headers.
      let from = lines.firstIndex { $0.hasPrefix("@@") } ?? 0
      added = lines[from...].count { $0.hasPrefix("+") }
      removed = lines[from...].count { $0.hasPrefix("-") }
    }
  }

  var counts: String {
    [added > 0 ? "+\(added)" : nil, removed > 0 ? "−\(removed)" : nil].compactMap { $0 }
      .joined(separator: " ")
  }

  /// Codex's list of an item's changes: `[{ path, kind: { type }, diff }]`.
  static func of(changes: JSONValue?) -> [FileChange] {
    (changes?.arrayValue ?? []).compactMap { change in
      guard let path = change["path"]?.stringValue else { return nil }
      let kind = change["kind"]?["type"]?.stringValue ?? change["kind"]?.stringValue
      var file = FileChange(
        path: path, diff: change["diff"]?.stringValue, isWhole: kind == "add" || kind == "delete",
        isRemoval: kind == "delete")
      file.isDeleted = kind == "delete"
      file.movedTo = change["kind"]?["move_path"]?.stringValue
      return file
    }
  }

  /// An older Codex's, on the request itself: `{ path: { type, content | unified_diff } }`.
  static func of(files: JSONValue?) -> [FileChange] {
    (files?.objectValue ?? [:]).sorted { $0.key < $1.key }.map { path, change in
      let kind = change["type"]?.stringValue
      var file = FileChange(
        path: path, diff: (change["unified_diff"] ?? change["content"])?.stringValue,
        isWhole: kind == "add" || kind == "delete", isRemoval: kind == "delete")
      file.isDeleted = kind == "delete"
      file.movedTo = change["move_path"]?.stringValue
      return file
    }
  }

  /// Claude's edits, from what the tool is given.
  static func of(tool: String, input: JSONValue?) -> FileChange? {
    func text(_ key: String, in value: JSONValue?) -> String { value?[key]?.stringValue ?? "" }
    func signed(_ sign: String, _ text: String) -> [String] {
      guard !text.isEmpty else { return [] }
      var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      if lines.last?.isEmpty == true { lines.removeLast() }
      return lines.map { sign + $0 }
    }
    func edit(_ value: JSONValue?) -> [String] {
      signed("-", text("old_string", in: value)) + signed("+", text("new_string", in: value))
    }
    switch tool {
    case "Edit":
      return FileChange(path: text("file_path", in: input), diff: edit(input).joined(separator: "\n"))
    case "MultiEdit":
      let edits = (input?["edits"]?.arrayValue ?? []).map { edit($0).joined(separator: "\n") }
      return FileChange(path: text("file_path", in: input), diff: edits.joined(separator: "\n"))
    case "Write":
      return FileChange(
        path: text("file_path", in: input), diff: text("content", in: input), isWhole: true)
    case "NotebookEdit":
      return FileChange(
        path: text("notebook_path", in: input), diff: text("new_source", in: input), isWhole: true)
    default: return nil
    }
  }

  /// What one of Claude's edits does that its difference does not show.
  static func note(tool: String, input: JSONValue?) -> String? {
    func replacesAll(_ value: JSONValue?) -> Bool { value?["replace_all"]?.boolValue == true }
    switch tool {
    case "Edit": return replacesAll(input) ? "Replaces every occurrence in the file." : nil
    case "MultiEdit":
      return input?["edits"]?.arrayValue?.contains(where: replacesAll) == true
        ? "Some of it replaces every occurrence in the file." : nil
    case "Write": return "Replaces the whole file if there already is one."
    case "NotebookEdit":
      let cell = input?["cell_id"]?.stringValue.map { " \($0)" }
      switch input?["edit_mode"]?.stringValue {
      case "delete": return "Deletes \(cell.map { "cell\($0)" } ?? "a cell")."
      case "insert": return "Adds a cell\(cell.map { " after\($0)" } ?? " at the start")."
      default: return "Replaces \(cell.map { "cell\($0)" } ?? "a cell")."
      }
    default: return nil
    }
  }
}

extension CardRequest {
  /// What the rule needs beyond the request itself.
  struct Context: Equatable, Sendable {
    var runtime: CardRuntime = .harness
    /// The thread's folder: a file inside it is named from there, and a command that runs in it does not say so.
    var folder: String? = nil
    var progress = QuestionProgress()
    var now = Date.now
  }

  /// The item the request names, by the key its runtime uses.
  static func nativeItemId(of request: RuntimeRequest) -> String? {
    let details = request.payload["request"]
    return ["toolUseId", "itemId", "callId"].lazy.compactMap { details?[$0]?.stringValue }.first {
      !$0.isEmpty
    }
  }

  static func of(_ request: RuntimeRequest, item: DisplayItem?, asking: WorkCard.Asking) -> CardRequest {
    of(
      request, item: item,
      in: Context(
        runtime: asking.runtime(request), folder: asking.folder,
        progress: asking.progress[request.id] ?? QuestionProgress(), now: asking.now))
  }

  /// `item`: the one the request names, when the thread has it.
  static func of(_ request: RuntimeRequest, item: DisplayItem?, in context: Context) -> CardRequest {
    var card = card(of: request, item: item, in: context)
    if context.runtime == .historical {
      card.ask = .note("Historical request. No response will be sent.")
      card.buttons = []
      card.isBlocking = false
    }
    return card
  }

  /// What Claude Code gives as its reason when it has none.
  private static let plainAsk = "This command requires approval"

  private static func card(of request: RuntimeRequest, item: DisplayItem?, in context: Context) -> CardRequest
  {
    if case .prompt(let isSupported) = context.runtime {
      return prompt(request, isSupported: isSupported, now: context.now)
    }
    let details = request.payload["request"]
    if AsyncQuestions.isAsync(request.payload) {
      let questions = AsyncQuestions.questions(request.payload).map {
        CardQuestion(id: $0.id, text: $0.title, options: $0.options.map { .init(label: $0) })
      }
      var card = asking(questions, id: request.id, progress: context.progress)
      card.isBlocking = false
      card.canDismiss = true
      return card
    }
    if request.kind == .userQuestion {
      return asking(questions(details?["questions"]), id: request.id, progress: context.progress)
    }
    guard request.payload["answerable"]?.boolValue ?? false else {
      var card = CardRequest(
        id: request.id, title: "Needs something this app can't answer",
        ask: .note(
          text(details?["message"]) ?? "This request can't be answered here and was declined automatically."))
      card.isBlocking = false
      return card
    }

    let choices = RequestChoices(payload: request.payload)
    var card = CardRequest(id: request.id, title: "", ask: .tool(nil))
    card.buttons = choices.choices.map(Button.init)
    // Claude's own words for a command, and why it has to ask: both.
    let why = text(details?["decisionReason"]).flatMap { $0 == Self.plainAsk ? nil : $0 }
    card.reason = text(details?["reason"]) ?? why
    if let why, why != card.reason { card.notes.append(why) }
    let tool = text(details?["toolName"]) ?? ""
    if tool == "ExitPlanMode" {
      card.title = "Go ahead with this plan?"
      card.ask = text(details?["input"]?["plan"]).map(Ask.plan) ?? .tool(nil)
      card.reason = nil
      card.notes = []
      card.buttons = [
        Button(decision: .allowOnce, label: "Go ahead", id: "allow-once", weight: .primary),
        Button(decision: .deny, label: "Keep planning", id: "deny", weight: .words),
      ]
      return card
    }
    // Codex's input for a command that is already running.
    let isTyped = details?["kind"]?.stringValue == "writeStdin"
    let host = text(details?["networkApprovalContext"]?["host"])
    // Any tool may take a "command": only the shell's is what will run here.
    if let command = text(details?["command"]), tool.isEmpty || tool == "Bash" {
      card.title = isTyped ? "Type into a running terminal" : "Run a command"
      card.saysTitle = isTyped
      card.ask = .command(command)
      if details?["input"]?["dangerouslyDisableSandbox"]?.boolValue == true {
        card.notes.append("Runs outside the sandbox.")
      }
      if let folder = text(details?["cwd"]), !isSame(folder, context.folder) {
        // Input goes to a terminal that may have changed its folder since.
        card.notes.append(isTyped ? "The terminal was started in \(folder)" : "Runs in \(folder)")
      }
      if let host { card.notes.append("It wants to reach \(host).") }
    } else if request.kind == .commandApproval, let host {
      card.title = "Connect to \(host)"
    } else if isTyped {
      card.title = "Type into a running terminal"
    } else if request.kind == .fileChangeApproval {
      var files = FileChange.of(changes: item?.payload["changes"])
      if files.isEmpty { files = FileChange.of(files: details?["fileChanges"]) }
      RenderWork.note(.diffSplits, files.count, in: request.threadId)
      card.title =
        files.isEmpty ? "Change files" : "Change \(files.count) \(files.count == 1 ? "file" : "files")"
      card.ask = .files(files.map { named($0, in: context.folder) })
      if let root = text(details?["grantRoot"]) {
        card.notes.append("It may then change anything in \(root) until this session ends.")
      }
    } else if let change = FileChange.of(tool: tool, input: details?["input"]) {
      RenderWork.note(.diffSplits, in: request.threadId)
      card.title = "Change 1 file"
      card.ask = .files([named(change, in: context.folder)])
      if let note = FileChange.note(tool: tool, input: details?["input"]) { card.notes.append(note) }
    } else {
      (card.title, card.ask) = using(tool, input: details?["input"], path: text(details?["path"]))
    }
    if let rule = AllowScope.rule(requestPayload: request.payload), !says(card.ask, rule: rule) {
      card.reach = choices.reach
    }
    return card
  }

  /// A question at a time, of those the request asks.
  private static func asking(
    _ questions: [CardQuestion], id: String, progress: QuestionProgress
  ) -> CardRequest {
    guard !questions.isEmpty else {
      return CardRequest(id: id, title: "Has a question", ask: .note("The question came without any words."))
    }
    let at = min(max(0, progress.at), questions.count - 1)
    var question = questions[at]
    question.ticked = progress.ticked[question.id] ?? []
    question.place = at + 1
    question.count = questions.count
    return CardRequest(id: id, title: question.text, ask: .question(question))
  }

  private static func questions(_ value: JSONValue?) -> [CardQuestion] {
    (value?.arrayValue ?? []).map { question in
      CardQuestion(
        id: question["id"]?.stringValue ?? "",
        text: text(question["question"]) ?? text(question["header"]) ?? "",
        options: (question["options"]?.arrayValue ?? []).map {
          .init(label: $0["label"]?.stringValue ?? "", detail: text($0["description"]))
        },
        isMulti: RequestChoices.isMultiSelect(question),
        isSecret: question["isSecret"]?.boolValue == true)
    }
  }

  /// An Agent Protocol prompt: the choices it allows, for as long as it stands (D-352).
  private static func prompt(_ request: RuntimeRequest, isSupported: Bool, now: Date) -> CardRequest {
    let choices = isSupported ? RequestChoices.protocolChoices(request, now: now) : []
    var card = CardRequest(
      id: request.id, title: text(request.payload["kind"]) ?? "Needs your approval",
      ask: .tool(text(request.payload["detail"])))
    card.buttons = choices.map(Button.init)
    if request.isAnswerKept {
      card.buttons = []
      card.isBlocking = false
    } else if choices.isEmpty {
      card.notes = ["This request cannot be answered here. No response was sent."]
      card.isBlocking = false
    }
    return card
  }

  /// What a tool is asked for, in words, and what it is given.
  private static func using(_ tool: String, input: JSONValue?, path: String?) -> (String, Ask) {
    func value(_ key: String) -> String? { text(input?[key]) }
    switch tool {
    case "WebFetch": return ("Read a page", .tool(value("url") ?? words(input)))
    case "WebSearch": return ("Search the web", .tool(value("query") ?? words(input)))
    case "Read", "NotebookRead": return ("Read a file", .tool(path ?? words(input)))
    case "Glob", "Grep": return ("Search files", .tool(words(input)))
    default: break
    }
    if tool.hasPrefix("mcp__") {
      let parts = tool.dropFirst(5).components(separatedBy: "__")
      if parts.count > 1 {
        return ("Use \(parts.dropFirst().joined(separator: " ")) from \(parts[0])", .tool(words(input)))
      }
    }
    return (tool.isEmpty ? "Use a tool" : "Use \(tool)", .tool(words(input)))
  }

  /// A tool's input: text as it is, anything else as JSON. Nothing of it is left out.
  private static func words(_ value: JSONValue?) -> String? {
    guard let value, !value.isNull else { return nil }
    if let string = value.stringValue { return text(.string(string)) }
    if value.objectValue?.isEmpty == true { return nil }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) }
  }

  private static func text(_ value: JSONValue?) -> String? {
    guard let text = value?.stringValue, !text.allSatisfy(\.isWhitespace) else { return nil }
    return text
  }

  private static func isSame(_ folder: String, _ other: String?) -> Bool {
    guard let other else { return false }
    func plain(_ path: String) -> String { (path as NSString).standardizingPath }
    return plain(folder) == plain(other)
  }

  private static func named(_ change: FileChange, in folder: String?) -> FileChange {
    guard let folder, !folder.isEmpty else { return change }
    let root = folder.hasSuffix("/") ? folder : folder + "/"
    func short(_ path: String) -> String { path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path }
    var change = change
    change.path = short(change.path)
    change.movedTo = change.movedTo.map(short)
    return change
  }

  /// The wider yes covers just what is asked: "Bash(git status)" for `git status`.
  private static func says(_ ask: Ask, rule: String) -> Bool {
    guard case .command(let command) = ask else { return false }
    return rule == command || rule == "Bash(\(command))"
  }
}

extension CardRequest.Button {
  init(_ choice: RequestChoices.Choice) {
    let weight: Weight
    switch choice.decision {
    case .allowOnce: weight = .primary
    case .allowAlways: weight = .quiet
    case .deny: weight = .words
    }
    self.init(decision: choice.decision, label: choice.label, id: choice.identifier, weight: weight)
  }
}

/// The part the Mac's field plays while the card asks something: what it says when it is empty, and whether what is
/// typed answers.
struct FieldAsk: Equatable, Sendable {
  /// The question what is typed answers.
  struct Target: Hashable, Sendable {
    var requestId: String
    var questionId: String
  }

  var target: Target? = nil
  var placeholder = "Message"

  /// `asked`: the request in view, which the agent waits on. `aside`: the question in view that it does not wait on.
  /// `asides`: how many requests like it are open. `takesMessages`: the agent takes a message during its turn.
  static func of(
    asked: CardRequest?, aside: CardRequest?, asides: Int = 1, takesMessages: Bool
  ) -> FieldAsk {
    let besides = aside.flatMap { aside in
      aside.question.map { question in
        // A message ends every request of this kind, so one question of several is answered only as the card does.
        FieldAsk(
          target: (question.count > 1 || asides > 1) && !question.isSecret
            ? Target(requestId: aside.id, questionId: question.id) : nil,
          placeholder: question.options.isEmpty ? "Type your answer" : "Or type your answer")
      }
    }
    if let asked, asked.isBlocking {
      if let question = asked.question, !question.isSecret {
        return FieldAsk(
          target: Target(requestId: asked.id, questionId: question.id),
          placeholder: question.options.isEmpty ? "Type your answer" : "Or type your answer")
      }
      // An approval that comes meanwhile does not make a message of an answer begun, which would end the request
      // without the answers given before it.
      if asked.question == nil, let besides, besides.target != nil { return besides }
      // A message would also answer the question under it.
      return FieldAsk(placeholder: takesMessages && aside == nil ? "Message without answering" : "Message")
    }
    return besides ?? FieldAsk()
  }
}
