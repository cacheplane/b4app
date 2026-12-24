import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite @MainActor struct CardContentTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  func fixture() throws -> [RuntimeRequest] {
    let url = URL(fileURLWithPath: "\(#filePath)")
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sidebar/brief.json")
    return try JSONCoding.decoder.decode(ThreadBrief.Result.self, from: Data(contentsOf: url)).requests
  }

  func make(
    _ requests: [RuntimeRequest]?, state: ThreadState = .approve, runtime: CardRuntime = .harness,
    canAnswer: Bool = true, columns: Int = CardContent.chipColumns
  ) -> CardContent {
    CardContent.of(
      state: state, reason: "Waiting for your approval", requests: requests, runtime: runtime,
      canAnswer: canAnswer, now: now, columns: columns)
  }

  func request(
    _ kind: RuntimeRequestKind, id: String = "r", answerable: Bool = true, details: JSONValue,
    extra: [String: JSONValue] = [:]
  ) -> RuntimeRequest {
    var payload: [String: JSONValue] = ["answerable": .bool(answerable), "request": details]
    for (key, value) in extra { payload[key] = value }
    return RuntimeRequest(
      id: id, nativeRequestId: "n-" + id, threadId: "t", adapterGeneration: 1, kind: kind,
      payload: .object(payload), createdAt: "2026-12-21T09:00:00.000Z", updatedAt: "2026-12-21T09:00:00.000Z")
  }

  func question(_ fields: [String: JSONValue], id: String = "r") -> RuntimeRequest {
    var base: [String: JSONValue] = [
      "id": "q0", "question": "Pick one", "isOther": false,
      "options": [["label": "Yes", "description": ""], ["label": "No", "description": ""]],
    ]
    for (key, value) in fields { base[key] = value }
    return request(.userQuestion, id: id, details: ["questions": [.object(base)]])
  }

  func options(_ labels: [String]) -> JSONValue {
    .array(labels.map { ["label": .string($0), "description": ""] })
  }

  @Test func aFailedThreadSaysSoAndOffersOpen() throws {
    let content = make(try fixture(), state: .failed)
    #expect(content.ask == "The turn failed.")
    #expect(content.buttons == [.open])
  }

  @Test func noBriefIsTheFallback() {
    #expect(make(nil) == .fallback(reason: "Waiting for your approval"))
  }

  @Test func noRequestIsWaitingForYourReply() {
    let content = make([])
    #expect(content.ask == "Waiting for your reply.")
    #expect(content.buttons == [.open])
  }

  @Test func aShortCommandOffersAllowOnceAndDeny() throws {
    let requests = try fixture()
    let id = requests[0].id
    let content = make(requests)
    #expect(content.ask == "Run the unit tests")
    #expect(content.chip == "npm test")
    #expect(content.directory == "/Users/dev/app")
    #expect(content.buttons == [.allowOnce(requestId: id), .deny(requestId: id)])
    #expect(content.requestId == id)
    #expect(make([requests[0]]).more == 0)
  }

  @Test func aCommandWithNoReasonSaysWantsToRunACommand() throws {
    let content = make([try fixture()[1]])
    #expect(content.ask == "Wants to run a command.")
  }

  @Test func aLongCommandOffersReview() throws {
    let requests = try fixture()
    let content = make([requests[1]])
    #expect(content.buttons == [.review, .deny(requestId: requests[1].id)])
    #expect(content.chip == requests[1].payload["request"]?["command"]?.stringValue)
  }

  @Test func aCommandWithALineBreakOffersReview() {
    let command = request(.commandApproval, details: ["command": "ls\npwd", "cwd": "/x"])
    #expect(make([command]).buttons == [.review, .deny(requestId: "r")])
  }

  /// The chip's own lines: words wrapped greedily at 24 columns, so a line ends only at a space; nil
  /// for a word longer than that, for more than two lines and for anything but printable ASCII with
  /// single spaces inside.
  @Test func chipWrapGivesTheChipsOwnLines() {
    let a24 = String(repeating: "a", count: 24)
    let b24 = String(repeating: "b", count: 24)
    #expect(CardContent.chipColumns == 24)
    #expect(CardContent.chipLineLimit == 2)
    #expect(CardContent.chipWrap("") == nil)
    #expect(CardContent.chipWrap("npm test") == ["npm test"])
    #expect(CardContent.chipWrap(a24) == [a24])
    #expect(CardContent.chipWrap(a24 + "a") == nil)
    #expect(CardContent.chipWrap(a24 + " a") == [a24, "a"])
    #expect(CardContent.chipWrap(a24 + b24) == nil)
    #expect(CardContent.chipWrap(a24 + " " + b24) == [a24, b24])
    #expect(CardContent.chipWrap(a24 + b24 + "c") == nil)
    #expect(CardContent.chipWrap(String(a24.dropLast()) + " " + b24) == [String(a24.dropLast()), b24])
    #expect(CardContent.chipWrap("swift test --filter Sidebar") == ["swift test --filter", "Sidebar"])
    #expect(CardContent.chipWrap("/Users/dev/app/node_modules/.bin/eslint --fix") == nil)
    #expect(CardContent.chipWrap("ls " + b24 + "b") == nil)
    #expect(CardContent.chipWrap("a b c d e f g h i j k l m n o p q r s t u v w x y z") == nil)
    for odd in [
      "ls\npwd", "ls\r", "a\tb", "ls\u{00A0}-la", "echo \u{4F60}", "ls  -la", " ls", "ls ", "ls\u{7F}",
    ] {
      #expect(CardContent.chipWrap(odd) == nil, "\(odd.debugDescription)")
    }
  }

  /// A line break in the chip always stands for one space: 24 characters then "b" is offered Allow
  /// once with a space between them, and Review without one, since the two would draw the same.
  @Test func aLineBreakInTheChipIsAlwaysASpace() {
    let word = String(repeating: "a", count: CardContent.chipColumns)
    #expect(CardContent.chipWrap(word + " b") == [word, "b"])
    #expect(CardContent.chipWrap(word + "b") == nil)
    let spaced = make([request(.commandApproval, details: ["command": .string(word + " b")])])
    #expect(spaced.buttons == [.allowOnce(requestId: "r"), .deny(requestId: "r")])
    let joined = make([request(.commandApproval, details: ["command": .string(word + "b")])])
    #expect(joined.buttons == [.review, .deny(requestId: "r")])
    #expect(joined.chip == word + "b")
  }

  /// The width is the caller's, the rule one: the phone's chip is up to 32 columns, a card with no room
  /// for any offers Allow once for nothing, and the Mac's 24 are what is used when none are given.
  @Test func theChipsColumnsAreAParameter() {
    func word(_ letter: String, _ count: Int) -> String { String(repeating: letter, count: count) }
    #expect(CardContent.phoneChipColumns == 32)
    let long = word("a", 25)
    #expect(CardContent.chipWrap(long, columns: 24) == nil)
    #expect(CardContent.chipWrap(long, columns: 32) == [long])
    let two = word("a", 32) + " " + word("b", 32)
    #expect(CardContent.chipWrap(two, columns: 32) == [word("a", 32), word("b", 32)])
    #expect(CardContent.chipWrap(two, columns: 31) == nil)
    #expect(CardContent.chipWrap(two + " c", columns: 32) == nil)
    for command in ["a", "ls", "npm test", long] {
      #expect(CardContent.chipWrap(command, columns: 0) == nil, "\(command)")
    }
    for command in ["npm test", long, "swift test --filter Sidebar"] {
      #expect(CardContent.chipWrap(command) == CardContent.chipWrap(command, columns: 24), "\(command)")
    }
    #expect(CardContent(ask: "", buttons: []).columns == 24)
  }

  /// The same command is offered Allow once where the chip draws all of it and Review where it cannot,
  /// and the lines it is offered with are the ones that width wraps it in.
  @Test func aNarrowChipOffersReview() {
    let command = "/usr/bin/swift-format lint"
    let asked = request(.commandApproval, details: ["command": .string(command)])
    let narrow = make([asked], columns: 20)
    #expect(narrow.buttons == [.review, .deny(requestId: "r")])
    #expect(narrow.chip == command)
    #expect(narrow.chipLines == nil)
    for (columns, lines) in [(24, ["/usr/bin/swift-format", "lint"]), (32, [command])] {
      let content = make([asked], columns: columns)
      #expect(content.buttons == [.allowOnce(requestId: "r"), .deny(requestId: "r")], "\(columns)")
      #expect(content.chipLines == lines, "\(columns)")
      #expect(content.chipLines?.joined(separator: " ") == command, "\(columns)")
    }
    #expect(make([asked]) == make([asked], columns: 24))
  }

  /// Allow once is offered only for a command the chip draws whole: printable ASCII with single
  /// spaces between its words, none longer than 24 characters, in at most two lines of 24 columns.
  /// The command is then its lines joined by one space. Anything else is reviewed in the thread.
  @Test(arguments: [
    ("a\tb", false), ("a\t\t\t\t\t\tb\t\t\t\t\t\tc\t\t\t\t\t\td", false), ("ls\u{00A0}-la", false),
    ("echo \u{4F60}\u{597D}", false), ("caf\u{00E9}", false), ("ls  -la", false), (" ls", false),
    ("ls ", false), ("ls\u{7F}", false), ("ls\u{1B}[2K", false), ("rm -rf build\u{202E}", false),
    ("ls -la", true), ("/Users/dev/app/node_modules/.bin/eslint --fix", false),
    ("./scripts/" + String(repeating: "a", count: 35) + ".sh", false),
    ("aaaa-" + String(repeating: "b", count: 26), false),
    (String(repeating: "a", count: 24), true), (String(repeating: "a", count: 25), false),
    (String(repeating: "a", count: 48), false), (String(repeating: "a", count: 49), false),
    (String(repeating: "a", count: 23) + " " + String(repeating: "b", count: 24), true),
    (String(repeating: "a", count: 24) + " " + String(repeating: "b", count: 24), true),
    (String(repeating: "a", count: 24) + " " + String(repeating: "b", count: 25), false),
    ("ls " + String(repeating: "b", count: 40), false),
  ])
  func allowOnceIsOnlyForACommandTheChipDrawsWhole(_ command: String, _ whole: Bool) {
    let content = make([request(.commandApproval, details: ["command": .string(command)])])
    #expect(content.chip == command)
    let offered: [CardButton] =
      whole ? [.allowOnce(requestId: "r"), .deny(requestId: "r")] : [.review, .deny(requestId: "r")]
    #expect(content.buttons == offered, "\(command.debugDescription)")
    #expect((content.chipLines != nil) == whole, "\(command.debugDescription)")
    if let lines = content.chipLines {
      #expect(lines.joined(separator: " ") == command, "\(command.debugDescription)")
    }
  }

  @Test func aFileChangeNamesThePathOrCountsTheFiles() throws {
    let requests = try fixture()
    let byPath = make([requests[2]])
    #expect(byPath.ask == "Wants to change Sources/App/Main.swift")
    #expect(byPath.buttons == [.review, .deny(requestId: requests[2].id)])
    #expect(make([requests[3]]).ask == "Wants to change 3 files")
    #expect(make([request(.fileChangeApproval, details: [:])]).ask == "Wants to change files.")
  }

  @Test func aToolPermissionNamesTheTool() throws {
    let requests = try fixture()
    let content = make([requests[4]])
    #expect(content.ask == "Wants to use WebFetch")
    #expect(content.buttons == [.review, .deny(requestId: requests[4].id)])
    #expect(make([request(.toolPermission, details: [:])]).ask == "Wants to use a tool.")
  }

  @Test func aQuestionWithTwoShortChoicesOffersThem() throws {
    let requests = try fixture()
    let content = make([requests[5]])
    #expect(content.ask == "Which environment?")
    #expect(
      content.buttons == [
        .choice(requestId: requests[5].id, questionId: "q0", label: "Staging"),
        .choice(requestId: requests[5].id, questionId: "q0", label: "Production"),
      ])
  }

  @Test func anAsyncQuestionOffersItsChoices() throws {
    let requests = try fixture()
    let content = make([requests[6]])
    #expect(content.ask == "Ship it?")
    #expect(
      content.buttons == [
        .choice(requestId: requests[6].id, questionId: "q0", label: "Yes"),
        .choice(requestId: requests[6].id, questionId: "q0", label: "No"),
      ])
  }

  @Test(arguments: [
    "several questions", "four options", "multi-select", "isOther", "isSecret", "free text",
    "labels too long",
  ])
  func anyOtherQuestionOffersAnswer(_ variant: String) {
    var fields: [String: JSONValue] = [:]
    switch variant {
    case "four options": fields["options"] = options(["A", "B", "C", "D"])
    case "multi-select": fields["multiSelect"] = true
    case "isOther": fields["isOther"] = true
    case "isSecret": fields["isSecret"] = true
    case "free text": fields["options"] = options([])
    case "labels too long": fields["options"] = options(["Eleven char", "Eleven char"])
    default: break
    }
    var asked = question(fields)
    if variant == "several questions" {
      let one = asked.payload["request"]?["questions"]?.arrayValue?.first ?? .null
      asked = request(.userQuestion, details: ["questions": [one, one]])
    }
    #expect(make([asked]).buttons == [.answer])
  }

  /// A question's choices are on the card only when the card shows the whole decision: a question of
  /// at most 120 characters with no line break, and options with no descriptions (the card draws
  /// none). Then the ask is drawn whole, with no line limit.
  @Test(arguments: [
    ("short", true), ("120 characters", true), ("121 characters", false), ("a line break", false),
    ("a carriage return", false), ("an empty question", false), ("a described option", false),
    ("every option described", false), ("a blank description", true), ("a label with a line break", false),
  ])
  func aQuestionsChoicesNeedTheWholeDecisionOnTheCard(_ variant: String, _ offered: Bool) {
    var fields: [String: JSONValue] = [:]
    switch variant {
    case "120 characters": fields["question"] = .string(String(repeating: "q", count: 120))
    case "121 characters": fields["question"] = .string(String(repeating: "q", count: 121))
    case "a line break": fields["question"] = "Deploy now?\nThis also drops the old table."
    case "a carriage return": fields["question"] = "Deploy now?\rThis also drops the old table."
    case "an empty question": fields["question"] = ""
    case "a described option":
      fields["options"] = [
        ["label": "Yes", "description": ""], ["label": "No", "description": "Keeps the old table."],
      ]
    case "every option described":
      fields["options"] = [
        ["label": "red", "description": "warm"], ["label": "blue", "description": "cool"],
      ]
    case "a blank description": fields["options"] = [["label": "Yes"], ["label": "No", "description": ""]]
    case "a label with a line break": fields["options"] = options(["Yes", "No\nreally"])
    default: break
    }
    let content = make([question(fields)])
    #expect(CardContent.choiceQuestionLimit == 120)
    #expect((content.buttons != [.answer]) == offered, "\(variant)")
    #expect(content.buttons.count == (offered ? 2 : 1), "\(variant)")
    #expect(content.askWhole == offered, "\(variant)")
  }

  @Test(arguments: [
    ("Ship it?", true), (String(repeating: "q", count: 120), true),
    (String(repeating: "q", count: 121), false),
    ("Ship it?\nIt drops the table.", false),
  ])
  func anAsyncQuestionsChoicesFollowTheSameRule(_ title: String, _ offered: Bool) {
    let asked = request(
      .userQuestion,
      details: AsyncQuestions.requestPayload(
        itemId: "item", questions: [["title": .string(title), "options": ["Yes", "No"]]]))
    let content = make([asked])
    #expect(content.ask == title)
    #expect((content.buttons != [.answer]) == offered)
    #expect(content.askWhole == offered)
  }

  /// Only a question with its choices on the card is drawn whole: every other ask keeps three lines.
  @Test func onlyAQuestionWithChoicesIsDrawnWhole() throws {
    let requests = try fixture()
    for index in 0..<5 { #expect(!make([requests[index]]).askWhole, "\(index)") }
    #expect(make([requests[5]]).askWhole)
    #expect(make([requests[6]]).askWhole)
    #expect(!make([requests[5]], canAnswer: false).askWhole)
    #expect(!make([requests[5]], runtime: .historical).askWhole)
    #expect(!make(nil).askWhole)
    #expect(!make([]).askWhole)
    #expect(!make(requests, state: .failed).askWhole)
  }

  @Test func theLabelBudgetIsTwentyForTwoAndSixteenForThree() {
    let twenty = make([
      question(["options": options([String(repeating: "a", count: 10), String(repeating: "b", count: 10)])])
    ])
    #expect(twenty.buttons.count == 2)
    let sixteen = make([question(["options": options(["aaaaa", "bbbbb", "cccccc"])])])
    #expect(sixteen.buttons.count == 3)
    let seventeen = make([question(["options": options(["aaaaa", "bbbbb", "ccccccc"])])])
    #expect(seventeen.buttons == [.answer])
  }

  @Test func theShownRequestIsTheOldestBlockingOne() throws {
    let requests = try fixture()
    #expect(CardContent.shown(in: []) == nil)
    #expect(CardContent.shown(in: [requests[6], requests[0]])?.id == requests[0].id)
    #expect(CardContent.shown(in: [requests[6]])?.id == requests[6].id)
  }

  @Test func theOldestBlockingRequestIsShownBeforeAnAsyncQuestion() throws {
    let requests = try fixture()
    let content = make([requests[6], requests[0]])
    #expect(content.requestId == requests[0].id)
    #expect(content.more == 1)
  }

  @Test func severalRequestsCountTheRest() throws {
    #expect(make(try fixture()).more == 6)
  }

  @Test func whatCannotBeAnsweredOffersOpen() throws {
    let requests = try fixture()
    for index in [0, 1, 2, 4, 5, 6] {
      #expect(make([requests[index]], canAnswer: false).buttons == [.open])
    }
    let unanswerable: [RuntimeRequest] = [
      request(.commandApproval, answerable: false, details: ["command": "ls"]),
      request(.fileChangeApproval, answerable: false, details: ["path": "a"]),
      request(.toolPermission, answerable: false, details: ["toolName": "X"]),
      question([:]).withAnswerable(false),
    ]
    for item in unanswerable { #expect(make([item]).buttons == [.open]) }
  }

  @Test func aHistoricalThreadOffersOpen() throws {
    let requests = try fixture()
    let content = make([requests[0]], runtime: .historical)
    #expect(content.ask == "Run the unit tests")
    #expect(content.chip == "npm test")
    #expect(content.buttons == [.open])
  }

  @Test func aPromptOffersReviewAndDenyUntilItExpires() {
    func prompt(expiresAt: String) -> RuntimeRequest {
      request(
        .toolPermission, details: [:],
        extra: [
          "detail": "Wants a thing", "allowedDecisions": ["once", "deny"], "expiresAt": .string(expiresAt),
        ])
    }
    let live = prompt(expiresAt: "2099-01-01T00:00:00.000Z")
    let content = make([live], runtime: .prompt(supported: true))
    #expect(content.ask == "Wants a thing")
    #expect(content.buttons == [.review, .deny(requestId: "r")])
    #expect(
      make([prompt(expiresAt: "2000-01-01T00:00:00.000Z")], runtime: .prompt(supported: true)).buttons
        == [.review])
    #expect(make([live], runtime: .prompt(supported: false)).buttons == [.open])
    #expect(make([live], runtime: .prompt(supported: true), canAnswer: false).buttons == [.open])
  }

  /// An elicitation and a request of a kind this app does not know are worded by the request's own
  /// detail and offer Open, whatever else is true of them.
  @Test(arguments: [RuntimeRequestKind.elicitation, .unknown])
  func aRequestTheCardCannotWordOffersOpen(_ kind: RuntimeRequestKind) {
    let plain = make([request(kind, details: ["command": "ls", "questions": []])])
    #expect(plain.ask == "Needs your attention.")
    #expect(plain.buttons == [.open])
    #expect(plain.requestId == "r")
    #expect(plain.chip == nil)
    #expect(!plain.askWhole)
    let detailed = make([request(kind, details: [:], extra: ["detail": "Wants your sign-in"])])
    #expect(detailed.ask == "Wants your sign-in")
    #expect(detailed.buttons == [.open])
    #expect(make([request(kind, details: [:])], canAnswer: false).buttons == [.open])
  }

  /// Under an agent-protocol prompt a question is the prompt's own row: its detail as the ask, never
  /// the question's words or its choices as buttons.
  @Test func aQuestionUnderAPromptIsThePromptsRow() {
    let asked = question([:])
    for runtime in [CardRuntime.prompt(supported: true), .prompt(supported: false)] {
      let content = make([asked], runtime: runtime)
      #expect(content.ask == "Needs your attention.", "\(runtime)")
      #expect(content.buttons == [.open], "\(runtime)")
      #expect(!content.askWhole, "\(runtime)")
    }
    var detailed = asked
    var payload = detailed.payload.objectValue ?? [:]
    payload["detail"] = "The agent has a question"
    payload["allowedDecisions"] = ["once", "deny"]
    detailed.payload = .object(payload)
    let content = make([detailed], runtime: .prompt(supported: true))
    #expect(content.ask == "The agent has a question")
    // Its choices are a tool permission's alone, so a question lists none.
    #expect(content.buttons == [.open])
  }

  @Test func theButtonsTitlesAndWeights() {
    let cases: [(CardButton, String, Bool)] = [
      (.open, "Open", true), (.review, "Review", true), (.answer, "Answer", true),
      (.allowOnce(requestId: "r"), "Allow once", true), (.deny(requestId: "r"), "Deny", false),
      (.choice(requestId: "r", questionId: "q", label: "Yes"), "Yes", false),
    ]
    for (button, title, primary) in cases {
      #expect(button.title == title)
      #expect(button.isPrimary == primary)
    }
  }
}

extension RuntimeRequest {
  fileprivate func withAnswerable(_ value: Bool) -> RuntimeRequest {
    var copy = self
    var payload = copy.payload.objectValue ?? [:]
    payload["answerable"] = .bool(value)
    copy.payload = .object(payload)
    return copy
  }
}
