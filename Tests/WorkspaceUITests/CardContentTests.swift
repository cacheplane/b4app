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
    canAnswer: Bool = true
  ) -> CardContent {
    CardContent.of(
      state: state, reason: "Waiting for your approval", requests: requests, runtime: runtime,
      canAnswer: canAnswer, now: now)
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

  @Test func chipLinesWrapsAtTwentyFourColumns() {
    #expect(CardContent.chipLines("") == 1)
    #expect(CardContent.chipLines(String(repeating: "a", count: 24)) == 1)
    #expect(CardContent.chipLines(String(repeating: "a", count: 25)) == 2)
    #expect(CardContent.chipLines(String(repeating: "a", count: 48)) == 2)
    #expect(CardContent.chipLines(String(repeating: "a", count: 49)) == 3)
    #expect(
      CardContent.chipLines(String(repeating: "a", count: 23) + " " + String(repeating: "b", count: 24)) == 2)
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
