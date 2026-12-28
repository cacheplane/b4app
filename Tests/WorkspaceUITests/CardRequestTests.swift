import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// What the Mac's card says a request asks, and what answers it.
@Suite struct CardRequestTests {
  typealias F = CardFixture

  private func made(
    _ request: RuntimeRequest, item: DisplayItem? = nil, runtime: CardRuntime = .harness,
    folder: String? = "/work/app", progress: QuestionProgress = QuestionProgress(),
    now: Date = Timestamp.date(from: F.began)!
  ) -> CardRequest {
    CardRequest.of(
      request, item: item, in: .init(runtime: runtime, folder: folder, progress: progress, now: now))
  }

  private func labels(_ card: CardRequest) -> [String] { card.buttons.map(\.label) }

  @Test func aCommandIsWholeWithTheRuntimesOwnButtons() {
    let command = "git commit -m \"\(String(repeating: "long words ", count: 40))\"\n  && git push"
    let codex = made(
      F.request(
        kind: .commandApproval,
        [
          "command": .string(command), "cwd": "/work/app/", "reason": "It needs the network.",
          "allowScope": "session",
        ]))
    #expect(codex.ask == .command(command) && codex.reason == "It needs the network.")
    #expect(labels(codex) == ["Allow once", "Allow for session", "Deny"])
    #expect(codex.buttons.map(\.weight) == [.primary, .quiet, .words])
    #expect(codex.buttons.map(\.id) == ["allow-once", "allow-wider", "deny"])
    // The folder is said only when it is not the thread's.
    #expect(codex.notes == [] && codex.reach == nil && !codex.saysTitle)
    let elsewhere = made(
      F.request(
        kind: .commandApproval,
        ["command": "ls", "cwd": "/etc", "networkApprovalContext": ["host": "example.com"]]))
    #expect(elsewhere.notes == ["Runs in /etc", "It wants to reach example.com."])
    #expect(labels(elsewhere) == ["Allow once", "Deny"])
  }

  @Test func aWiderYesSaysWhatItCoversWhenThatIsMore() {
    func reach(_ command: String, _ rule: String) -> String? {
      made(
        F.request(
          kind: .toolPermission,
          [
            "toolName": "Bash", "command": .string(command), "allowScope": "session",
            "allowRule": .string(rule),
          ])
      ).reach
    }
    #expect(reach("npm test", "Bash(npm test:*)") == "Allow for session covers Bash(npm test:*)")
    #expect(reach("npm test", "Bash(npm test)") == nil)
  }

  @Test func aPlanIsReadWhole() {
    let card = made(
      F.request(kind: .toolPermission, ["toolName": "ExitPlanMode", "input": ["plan": "1. Write it."]]))
    #expect(card.title == "Go ahead with this plan?" && card.ask == .plan("1. Write it."))
    #expect(labels(card) == ["Go ahead", "Keep planning"])
    #expect(card.buttons.map(\.decision) == [.allowOnce, .deny])
    #expect(card.state == .approve)
  }

  @Test func filesAreCountedFromTheItem() {
    let item = F.item(
      "f1", type: "fileChange",
      payload: [
        "changes": [
          [
            "path": "/work/app/Sources/a.swift", "kind": ["type": "update"],
            "diff": "--- a\n+++ b\n@@ -1,2 +1,3 @@\n same\n-old\n+new\n+-- more\n",
          ],
          ["path": "/tmp/b.sql", "kind": ["type": "add"], "diff": "create\nindex\n-- note\n"],
          ["path": "c.txt", "kind": ["type": "delete"], "diff": "gone\n"],
        ]
      ])
    let card = made(
      F.request(kind: .fileChangeApproval, ["itemId": "n-f1", "grantRoot": "/tmp"]), item: item)
    guard case .files(let files) = card.ask else { Issue.record("no files"); return }
    #expect(card.title == "Change 3 files")
    #expect(files.map(\.path) == ["Sources/a.swift", "/tmp/b.sql", "c.txt"])
    #expect(files.map(\.counts) == ["+2 −1", "+3", "−1"])
    #expect(card.notes == ["It may then change anything in /tmp until this session ends."])
    // Neither the item nor the request has them.
    let bare = made(F.request(kind: .fileChangeApproval, ["itemId": "n-f1"]))
    #expect(bare.title == "Change files" && bare.ask == .files([]))
    // An older Codex has them on the request.
    let older = made(
      F.request(
        kind: .fileChangeApproval,
        [
          "callId": "x",
          "fileChanges": [
            "/work/app/n.txt": ["type": "add", "content": "one\ntwo\n"],
            "z.txt": ["type": "update", "unified_diff": "@@ -1 +1 @@\n-a\n+b\n"],
          ],
        ]))
    guard case .files(let list) = older.ask else { Issue.record("no files"); return }
    #expect(list.map(\.path) == ["n.txt", "z.txt"] && list.map(\.counts) == ["+2", "+1 −1"])
  }

  @Test func claudesEditsAreFilesToo() {
    func file(_ tool: String, _ input: JSONValue) -> FileChange? {
      let card = made(F.request(kind: .toolPermission, ["toolName": .string(tool), "input": input]))
      guard case .files(let files) = card.ask, card.title == "Change 1 file" else { return nil }
      return files.first
    }
    let edit = file(
      "Edit",
      ["file_path": "/work/app/a.swift", "old_string": "let a = 1\n", "new_string": "let a = 2\nlet b = 3"])
    #expect(edit?.path == "a.swift" && edit?.counts == "+2 −1")
    #expect(edit?.diff == "-let a = 1\n+let a = 2\n+let b = 3")
    let write = file("Write", ["file_path": "/work/app/b.txt", "content": "one\n- two\n"])
    #expect(write?.counts == "+2" && write?.diff == "one\n- two\n")
    let many = file(
      "MultiEdit",
      [
        "file_path": "c",
        "edits": [["old_string": "a", "new_string": "b"], ["old_string": "c", "new_string": ""]],
      ])
    #expect(many?.counts == "+1 −2")
  }

  @Test func aToolIsToldInWords() {
    func told(_ tool: String, _ input: JSONValue) -> (String, CardRequest.Ask) {
      let card = made(F.request(kind: .toolPermission, ["toolName": .string(tool), "input": input]))
      return (card.title, card.ask)
    }
    #expect(
      told("WebFetch", ["url": "https://example.com/a", "prompt": "Read it"]) == (
        "Read a page", .tool("https://example.com/a")
      ))
    #expect(told("WebSearch", ["query": "swift"]) == ("Search the web", .tool("swift")))
    // Nothing of an input is left out.
    #expect(
      told("mcp__github__create_issue", ["title": "A", "body": "B"]) == (
        "Use create_issue from github", .tool("{\n  \"body\" : \"B\",\n  \"title\" : \"A\"\n}")
      ))
    #expect(told("Sleep", [:]) == ("Use Sleep", .tool(nil)))
  }

  @Test func whatCannotBeAnsweredHereSaysSo() {
    var request = F.request(kind: .elicitation, ["message": "Your name?"])
    request.payload = F.payload(request.payload, with: ["answerable": false])
    let card = made(request)
    #expect(card.ask == .note("Your name?") && card.buttons.isEmpty && !card.isBlocking)
    let old = made(F.request(kind: .commandApproval, ["command": "ls"]), runtime: .historical)
    #expect(old.buttons.isEmpty && !old.isBlocking)
    #expect(old.ask == .note("Historical request. No response will be sent."))
  }

  @Test func anAgentProtocolPromptKeepsItsRules() {
    func prompt(_ more: [String: JSONValue] = [:]) -> RuntimeRequest {
      RuntimeRequest(
        id: "protocol.prompt.1", nativeRequestId: "n", threadId: "t1", turnId: "t1", adapterGeneration: 1,
        kind: .toolPermission,
        payload: .object(
          [
            "kind": "Send an email", "detail": "To the team", "allowedDecisions": ["once", "deny"],
            "expiresAt": .string(F.time(60)),
          ].merging(more) { $1 }), createdAt: F.began)
    }
    let live = made(prompt(), runtime: .prompt(supported: true))
    #expect(live.title == "Send an email" && live.ask == .tool("To the team"))
    #expect(labels(live) == ["Allow once", "Deny"] && live.isBlocking)
    let expired = made(
      prompt(), runtime: .prompt(supported: true), now: Timestamp.date(from: F.time(61))!)
    #expect(labels(expired) == ["Abandon request"])
    let kept = made(prompt([RuntimeRequest.answerKeptKey: true]), runtime: .prompt(supported: true))
    #expect(kept.buttons.isEmpty && !kept.isBlocking && kept.notes.isEmpty)
    let unknown = made(prompt(), runtime: .prompt(supported: false))
    #expect(unknown.buttons.isEmpty && !unknown.isBlocking && unknown.notes.count == 1)
  }

  @Test func questionsComeOneAtATime() {
    let request = F.question(more: [
      ["id": "q1", "question": "Which one?", "options": [["label": "A"], ["label": "B"]]]
    ])
    var progress = QuestionProgress()
    let first = made(request, progress: progress)
    #expect(first.question?.text == "Keep the old index?" && first.question?.hasRows == true)
    #expect(first.question?.hasBack == false && first.state == .reply && first.isBlocking)
    #expect(progress.give(["Remove it"], to: "q0", of: 2) == nil)
    let second = made(request, progress: progress).question
    #expect(second?.id == "q1" && second?.hasRows == false && second?.hasBack == true)
    #expect(second?.isLast == true)
    progress.back()
    #expect(made(request, progress: progress).question?.id == "q0")
    _ = progress.give(["Keep it for one release"], to: "q0", of: 2)
    #expect(
      progress.give(["B"], to: "q1", of: 2) == ["q0": ["Keep it for one release"], "q1": ["B"]])
    // They stay on the last one until they have arrived.
    #expect(progress.at == 1)
  }

  @Test func theFieldAnswersAQuestionAndNothingElse() {
    let question = made(F.question())
    let approval = made(F.request(kind: .commandApproval, ["command": "ls"]))
    let aside = made(F.aside())
    func ask(_ asked: CardRequest?, _ aside: CardRequest? = nil, steers: Bool = true) -> FieldAsk {
      FieldAsk.of(asked: asked, aside: aside, takesMessages: steers)
    }
    #expect(ask(nil) == FieldAsk(placeholder: "Message"))
    #expect(ask(question).target == .init(requestId: "r1", questionId: "q0"))
    #expect(ask(question).placeholder == "Or type your answer")
    #expect(ask(approval) == FieldAsk(placeholder: "Message without answering"))
    #expect(ask(approval, steers: false) == FieldAsk(placeholder: "Message"))
    // A message answers the question the agent does not wait on, by itself.
    #expect(ask(nil, aside) == FieldAsk(placeholder: "Or type your answer"))
    #expect(ask(approval, aside) == FieldAsk(placeholder: "Message"))
    #expect(ask(question, aside).target?.requestId == "r1")
    let secret = made(
      F.request(kind: .userQuestion, ["questions": [["id": "q0", "question": "Key?", "isSecret": true]]]))
    #expect(ask(secret).target == nil && ask(secret).placeholder == "Message without answering")
    let open = made(F.request(kind: .userQuestion, ["questions": [["id": "q0", "question": "Why?"]]]))
    #expect(ask(open).placeholder == "Type your answer")
  }

  @Test func aDraftBegunBeforeTheQuestionStaysAMessage() {
    let first = FieldAsk.Target(requestId: "r1", questionId: "q0")
    let second = FieldAsk.Target(requestId: "r1", questionId: "q1")
    var role = DraftRole()
    #expect(!role.answers(first))
    role.note(nil, hasText: true)
    role.note(first, hasText: true)
    #expect(!role.answers(first) && role.passesBy == first)
    // Emptied, the next text is an answer.
    role.note(first, hasText: false)
    role.note(first, hasText: true)
    #expect(role.answers(first) && role.passesBy == nil)
    // Text left when the next question comes is not that one's answer.
    role.note(second, hasText: true)
    #expect(!role.answers(second) && !role.answers(first))
    role.note(nil, hasText: true)
    #expect(role.passesBy == nil && !role.answers(nil))
  }
}
