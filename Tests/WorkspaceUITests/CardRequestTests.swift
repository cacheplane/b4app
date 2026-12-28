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
    // Codex may ask for the network alone.
    let network = made(
      F.request(
        kind: .commandApproval, ["networkApprovalContext": ["host": "example.com"], "reason": "Why."]))
    #expect(network.title == "Connect to example.com" && network.saysTitle && network.reason == "Why.")
  }

  /// Claude says what a command is for, and beside that why it has to ask.
  @Test func bothOfClaudesReasonsAreSaid() {
    func bash(_ why: String, _ input: [String: JSONValue] = [:]) -> CardRequest {
      made(
        F.request(
          kind: .toolPermission,
          [
            "toolName": "Bash", "command": "make", "reason": "Build it", "decisionReason": .string(why),
            "input": .object(input),
          ]))
    }
    let alone = made(
      F.request(
        kind: .toolPermission,
        ["toolName": "Bash", "command": "make", "decisionReason": "This command requires approval"]))
    #expect(alone.reason == nil && alone.notes == [])
    let plain = bash("This command requires approval")
    #expect(plain.reason == "Build it" && plain.notes == [])
    let out = bash("It writes outside the folder.", ["dangerouslyDisableSandbox": true])
    #expect(out.reason == "Build it")
    #expect(out.notes == ["It writes outside the folder.", "Runs outside the sandbox."])
  }

  @Test func inputForARunningCommandIsNotACommand() {
    for command: [String: JSONValue] in [["command": "y"], [:]] {
      let card = made(
        F.request(kind: .commandApproval, command.merging(["kind": "writeStdin"]) { $1 }))
      #expect(card.title == "Type into a running terminal" && card.saysTitle)
    }
    // Its folder may be another by now.
    let elsewhere = made(
      F.request(kind: .commandApproval, ["command": "ls", "kind": "writeStdin", "cwd": "/tmp"]))
    #expect(elsewhere.notes == ["The terminal was started in /tmp"])
  }

  /// Another tool's "command" is not run here, and where it goes is in the rest of its input.
  @Test func anotherToolsCommandIsNotAShells() {
    let ssh = made(
      F.request(
        kind: .toolPermission,
        [
          "toolName": "mcp__ssh__exec", "command": "rm -rf build",
          "input": ["host": "prod", "command": "rm -rf build"],
        ]))
    #expect(ssh.title == "Use exec from ssh" && ssh.saysTitle)
    guard case .tool(let input?) = ssh.ask else {
      Issue.record("not a tool: \(ssh.ask)")
      return
    }
    #expect(input.contains("prod") && input.contains("rm -rf build"))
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
    #expect(files.map(\.isDeleted) == [false, false, true])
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
            "y.txt": ["type": "delete", "content": "gone\n"],
            "z.txt": ["type": "update", "unified_diff": "@@ -1 +1 @@\n-a\n+b\n"],
          ],
        ]))
    guard case .files(let list) = older.ask else { Issue.record("no files"); return }
    #expect(list.map(\.path) == ["n.txt", "y.txt", "z.txt"] && list.map(\.counts) == ["+2", "−1", "+1 −1"])
    #expect(list.map(\.isDeleted) == [false, true, false])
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

  /// What an edit does that its lines do not show.
  @Test func anEditSaysWhatItsLinesDoNot() {
    func notes(_ tool: String, _ input: JSONValue) -> [String] {
      made(F.request(kind: .toolPermission, ["toolName": .string(tool), "input": input])).notes
    }
    #expect(notes("Edit", ["file_path": "a", "old_string": "a", "new_string": "b"]) == [])
    #expect(
      notes("Edit", ["file_path": "a", "old_string": "a", "new_string": "b", "replace_all": true])
        == ["Replaces every occurrence in the file."])
    #expect(
      notes("MultiEdit", ["file_path": "a", "edits": [["old_string": "a"], ["replace_all": true]]])
        == ["Some of it replaces every occurrence in the file."])
    #expect(
      notes("Write", ["file_path": "a", "content": "b"]) == [
        "Replaces the whole file if there already is one."
      ])
    func cell(_ input: [String: JSONValue]) -> [String] {
      notes("NotebookEdit", .object(input.merging(["notebook_path": "a.ipynb", "new_source": ""]) { $1 }))
    }
    #expect(cell(["edit_mode": "delete", "cell_id": "c1"]) == ["Deletes cell c1."])
    #expect(cell(["edit_mode": "insert", "cell_id": "c1"]) == ["Adds a cell after c1."])
    #expect(cell(["edit_mode": "insert"]) == ["Adds a cell at the start."])
    #expect(cell(["cell_id": "c1"]) == ["Replaces cell c1."])
  }

  @Test func aMovedFileSaysWhereItGoes() {
    var item = F.item("c3", type: "fileChange")
    item.payload = [
      "changes": [
        [
          "path": "/work/app/a.txt", "kind": ["type": "update", "move_path": "/work/app/old/a.txt"],
          "diff": "",
        ]
      ]
    ]
    let card = made(F.request(kind: .fileChangeApproval, ["itemId": "n-c3"]), item: item)
    guard case .files(let files) = card.ask else { Issue.record("no files"); return }
    #expect(files.map(\.path) == ["a.txt"] && files.map(\.movedTo) == ["old/a.txt"])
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
    // One of several is answered as pressing does it: a message would end them all. An approval that comes
    // meanwhile changes nothing of that.
    let several = made(
      F.request(
        "r9", kind: .userQuestion,
        [
          "async": true,
          "questions": [
            ["id": "q0", "title": "Which?", "options": ["A", "B"]], ["id": "q1", "title": "Why?"],
          ],
        ]))
    let target = FieldAsk.Target(requestId: "r9", questionId: "q0")
    for asked in [nil, approval] {
      #expect(ask(asked, several) == FieldAsk(target: target, placeholder: "Or type your answer"))
      #expect(FieldAsk.of(asked: asked, aside: aside, asides: 2, takesMessages: true).target == target)
    }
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
    // Text that came back from a refused send is still the message it was.
    role.note(first, hasText: false)
    role.putBack()
    role.note(first, hasText: true)
    #expect(!role.answers(first) && role.passesBy == first)
    role.note(first, hasText: false)
    role.note(first, hasText: true)
    #expect(role.answers(first))
    // Text left when the next question comes is not that one's answer.
    role.note(second, hasText: true)
    #expect(!role.answers(second) && !role.answers(first))
    role.note(nil, hasText: true)
    #expect(role.passesBy == nil && !role.answers(nil))
  }

  /// The wait begins when a question comes, not with each key.
  @Test func theFieldKnowsSinceWhenAQuestionIsInView() {
    let first = FieldAsk.Target(requestId: "r1", questionId: "q0")
    let second = FieldAsk.Target(requestId: "r1", questionId: "q1")
    let start = Date(timeIntervalSince1970: 100)
    var role = DraftRole()
    role.note(first, hasText: false, now: start)
    role.note(first, hasText: true, now: start + 5)
    #expect(role.since == start)
    role.note(second, hasText: false, now: start + 9)
    #expect(role.since == start + 9)
    role.note(nil, hasText: false, now: start + 12)
    #expect(role.since == nil)
  }
}
