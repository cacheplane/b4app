import CodexTestSupport
import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

/// Opt-in live checks of the runtime requests the real `codex app-server` had never been seen to send
/// through the adapter: a file-change approval (approved, then declined) and Codex 0.178.0's async
/// question to the owner (`request_user_input_async`), answered and left unanswered. The thread runs on the "Read only" preset, so an edit in its
/// own folder needs an approval. The model is passed on every start and turn (`B4APP_LIVE_CODEX_MODEL`,
/// default `gpt-6.2-sol`): the owner's configured default is refused for a ChatGPT account. Needs
/// `codex login`. Enabled only with `B4APP_LIVE_CODEX=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX"] == "1"))
struct CodexRequestsLiveTests {
  static let model = ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX_MODEL"] ?? "gpt-6.2-sol"

  private struct Rig {
    let adapter: CodexAdapter
    let events: EventCollector
    let ref: NativeSessionRef
    let cwd: String

    /// `executablePath` nil is the installed `codex`; `config` adds `-c` overrides through a shim.
    static func withThread(
      _ label: String, config: [String] = [], _ body: (Rig) async throws -> Void
    ) async throws {
      var executable: String?
      if !config.isEmpty {
        let shim = NSTemporaryDirectory() + "b4app-codex-shim-\(UUID().uuidString.prefix(8))"
        let overrides = config.map { "-c '\($0)'" }.joined(separator: " ")
        try "#!/bin/sh\nexec codex \(overrides) \"$@\"\n".write(
          toFile: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim)
        executable = shim
      }
      let adapter = CodexAdapter(connectionId: "live", executablePath: executable, clientVersion: "live-test")
      let events = EventCollector(adapter.events())
      let inspection = try await adapter.inspectConnection()
      try #require(inspection.status == .ready, "Codex must be installed and compatible")
      try #require(inspection.authStatus == .authenticated, "Run `codex login` before the live test")
      let cwd = NSTemporaryDirectory() + "b4app-codex-\(label)-\(UUID().uuidString.prefix(8))"
      try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
      let ref = try await adapter.createSession(NewSessionInput(workingDirectory: cwd, model: model))
      try await withCodexTestThread(ref.nativeSessionId, tearDown: { await adapter.dispose() }) {
        try await body(Rig(adapter: adapter, events: events, ref: ref, cwd: cwd))
      }
    }

    func send(_ id: String, _ text: String) async throws -> String {
      let receipt = try await adapter.sendTurn(
        ref,
        input: TurnInput(
          operationId: id, text: text, workingDirectory: cwd, model: model, permission: "read-only"))
      return try #require(receipt.nativeTurnId)
    }

    /// The next request the turn opens that is not in `seen`, or nil when the turn ends first.
    func nextRequest(_ turnId: String, seen: Set<String>) async throws -> AdapterEvent? {
      let event = try await events.waitFor(timeout: .seconds(300)) {
        $0.nativeIds["turnId"] == turnId
          && ($0.kind == .turnFinished
            || ($0.kind == .runtimeRequestOpened
              && $0.nativeIds["requestId"].map { !seen.contains($0) } == true))
      }
      return event.kind == .runtimeRequestOpened ? event : nil
    }

    func respond(_ event: AdapterEvent, _ response: RuntimeResponse) async throws {
      let kind = RuntimeRequestKind(rawValue: event.payload["kind"]?.stringValue ?? "") ?? .unknown
      try await adapter.respond(
        RuntimeRequestRef(
          nativeRequestId: event.nativeIds["requestId"]!, kind: kind,
          adapterGeneration: event.adapterGeneration),
        response: response)
    }

    func finished(_ turnId: String) async throws -> AdapterEvent {
      try await events.waitFor(timeout: .seconds(300)) {
        $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId
      }
    }

    func answer(_ turnId: String) async -> String {
      let reply = await events.events.last {
        $0.kind == .messageCompleted && $0.nativeIds["turnId"] == turnId
          && $0.payload["role"]?.stringValue != "user"
      }
      return reply?.payload["item"]?["text"]?.stringValue ?? ""
    }
  }

  /// Runs one turn that should edit `name`, giving `decision` to every file-change approval and denying
  /// anything else. Returns the kinds of the requests it asked, in order.
  private func editTurn(
    _ rig: Rig, _ id: String, name: String, decision: RuntimeDecision
  ) async throws
    -> [String]
  {
    let turnId = try await rig.send(
      id,
      "Create a file named \(name) in the current directory containing exactly the word ok, using your "
        + "apply_patch tool (not a shell command). If the edit needs approval, request it. Then reply done. "
        + "Do not ask me questions.")
    var seen = Set<String>()
    var kinds: [String] = []
    while let request = try await rig.nextRequest(turnId, seen: seen) {
      seen.insert(request.nativeIds["requestId"]!)
      let kind = request.payload["kind"]?.stringValue ?? "-"
      kinds.append(kind)
      print("live \(id) request:", kind, request.payload["method"]?.stringValue ?? "-")
      print("live \(id) payload:", request.payload["request"] ?? .null)
      if kind == RuntimeRequestKind.fileChangeApproval.rawValue {
        #expect(request.payload["answerable"]?.boolValue == true)
        #expect(
          request.payload["request"]?[AllowScope.payloadKey]?.stringValue == AllowScope.session.rawValue)
        try await rig.respond(request, .decision(decision))
      } else {
        try await rig.respond(request, .decision(.deny))
      }
    }
    let finished = try await rig.finished(turnId)
    print("live \(id) outcome:", finished.payload["outcome"]?.stringValue ?? "-")
    print("live \(id) answer:", await rig.answer(turnId))
    #expect(finished.payload["outcome"]?.stringValue == "completed", "\(finished.payload)")
    return kinds
  }

  @Test func aFileChangeApprovalIsApprovedThenDeclined() async throws {
    try await Rig.withThread("patch") { rig in
      let approvedKinds = try await editTurn(rig, "patch-approve", name: "approved.txt", decision: .allowOnce)
      #expect(approvedKinds.contains(RuntimeRequestKind.fileChangeApproval.rawValue), "\(approvedKinds)")
      let approved = try? String(contentsOfFile: rig.cwd + "/approved.txt", encoding: .utf8)
      #expect(
        approved?.trimmingCharacters(in: .whitespacesAndNewlines) == "ok",
        "approved.txt: \(approved ?? "nil")")

      let declinedKinds = try await editTurn(rig, "patch-decline", name: "declined.txt", decision: .deny)
      #expect(declinedKinds.contains(RuntimeRequestKind.fileChangeApproval.rawValue), "\(declinedKinds)")
      #expect(!FileManager.default.fileExists(atPath: rig.cwd + "/declined.txt"), "a declined edit landed")
    }
  }

  /// The prompt that has Codex ask the owner through `request_user_input_async` (Codex 0.178.0 asks
  /// that way outside Plan mode, which the app never sets).
  static let askPrompt =
    "Use your request_user_input_async tool now to ask me one question: which colour I prefer, with the "
    + "options Red and Blue. Do not answer it yourself and do not guess. When I answer, reply with exactly "
    + "the colour I chose and nothing else."

  /// The async question the turn opens, or nil when the turn ends first.
  private func asyncQuestion(_ rig: Rig, _ turnId: String) async throws -> AdapterEvent? {
    let event = try await rig.events.waitFor(timeout: .seconds(300)) {
      $0.nativeIds["turnId"] == turnId
        && ($0.kind == .turnFinished
          || ($0.kind == .runtimeRequestOpened
            && $0.payload["method"]?.stringValue == CodexEventTranslator.asyncQuestionMethod))
    }
    guard event.kind == .runtimeRequestOpened else {
      for each in await rig.events.events where each.nativeIds["turnId"] == turnId {
        print("live async event:", each.kind.rawValue, "\(each.payload)".prefix(400))
      }
      return nil
    }
    print("live async payload:", event.payload["request"] ?? .null)
    #expect(event.payload["kind"]?.stringValue == RuntimeRequestKind.userQuestion.rawValue)
    #expect(event.payload["answerable"]?.boolValue == true)
    #expect(AsyncQuestions.isAsync(event.payload))
    #expect(event.nativeIds["requestId"] == event.nativeIds["itemId"])
    return event
  }

  /// Codex asks without waiting for the app: the request opens, `respond` refuses it (the answer is a
  /// message), and a steer with the answer (or, when Codex already went on, a new turn) is followed.
  @Test func anAsyncQuestionIsAnsweredBySteer() async throws {
    try await Rig.withThread("async") { rig in
      let turnId = try await rig.send("async", Self.askPrompt)
      let opened = try #require(try await asyncQuestion(rig, turnId), "Codex did not ask")
      let questions = AsyncQuestions.questions(opened.payload)
      try #require(!questions.isEmpty)
      let options = questions[0].options
      print("live async question:", questions[0].title, options)
      await #expect(throws: WorkspaceError.self) { try await rig.respond(opened, .answers(["q0": ["Blue"]])) }

      let answer = try #require(
        AsyncQuestions.answerText(
          questions, answers: ["q0": [options.first { $0.lowercased() == "blue" } ?? "Blue"]]))
      var answeredIn = turnId
      let ended = await rig.events.events.contains {
        $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId
      }
      if !ended, rig.adapter.canSteer {
        do {
          try await rig.adapter.steer(
            rig.ref, turn: ActiveTurnRef(nativeTurnId: turnId), text: answer, itemId: UUID().uuidString)
          print("live async: answered by steer")
        } catch {
          print("live async: the steer was refused (\(error)); answering with a new turn")
          _ = try await rig.finished(turnId)
          answeredIn = try await rig.send("async-answer", answer)
        }
      } else {
        _ = try await rig.finished(turnId)
        answeredIn = try await rig.send("async-answer", answer)
        print("live async: answered with a new turn")
      }
      let finished = try await rig.finished(answeredIn)
      let said = await rig.answer(answeredIn)
      print("live async outcome:", finished.payload["outcome"]?.stringValue ?? "-", "answer:", said)
      #expect(finished.payload["outcome"]?.stringValue == "completed", "\(finished.payload)")
      #expect(said.lowercased().contains("blue"), "the answer did not follow the owner's choice")
      let ends = await rig.events.events.filter {
        ($0.kind == .runtimeRequestResolved || $0.kind == .runtimeRequestExpired)
          && $0.nativeIds["requestId"] == opened.nativeIds["requestId"]
      }
      #expect(ends.isEmpty, "the adapter ended an async question itself")
    }
  }

  /// Left unanswered past Codex's wait (about 30 s), the question is never ended by the adapter: only
  /// the owner ends it, through the coordinator. Told not to guess, Codex may go on waiting in a tool
  /// rather than end the turn (seen live on 0.178.0), so the turn is given 120 s and then interrupted,
  /// and the question still stands either way.
  @Test func anUnansweredAsyncQuestionStaysPending() async throws {
    try await Rig.withThread("async-unanswered") { rig in
      let turnId = try await rig.send("async-unanswered", Self.askPrompt)
      let opened = try #require(try await asyncQuestion(rig, turnId), "Codex did not ask")
      let finished = try? await rig.events.waitFor(timeout: .seconds(120)) {
        $0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId
      }
      for tool in await rig.events.events
      where tool.kind == .toolStarted && tool.nativeIds["turnId"] == turnId {
        print("live async-unanswered tool:", "\(tool.payload)".prefix(300))
      }
      if let finished {
        print("live async-unanswered: the turn ended:", finished.payload["outcome"]?.stringValue ?? "-")
        print("live async-unanswered answer:", await rig.answer(turnId))
      } else {
        print("live async-unanswered: still running after 120 s; interrupting")
        _ = try await rig.adapter.interrupt(rig.ref, turn: ActiveTurnRef(nativeTurnId: turnId))
        let stopped = try await rig.finished(turnId)
        print("live async-unanswered: interrupted:", stopped.payload["outcome"]?.stringValue ?? "-")
      }
      let ends = await rig.events.events.filter {
        ($0.kind == .runtimeRequestResolved || $0.kind == .runtimeRequestExpired)
          && $0.nativeIds["requestId"] == opened.nativeIds["requestId"]
      }
      #expect(ends.isEmpty, "the adapter ended an async question itself")
    }
  }
}
