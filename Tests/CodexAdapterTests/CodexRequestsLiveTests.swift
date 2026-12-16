import CodexTestSupport
import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

/// Opt-in live checks of the runtime requests the real `codex app-server` had never been seen to send
/// through the adapter: a file-change approval (approved, then declined) and a question to the owner
/// (`item/tool/requestUserInput`), answered. The thread runs on the "Read only" preset, so an edit in its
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

  /// Codex 0.166.0 offers `request_user_input` only in Plan mode, which the app never sets, unless the
  /// under-development feature `default_mode_request_user_input` is on. This turns it on for this
  /// app-server alone (a `-c` override through a shim; the owner's configuration is not touched), so the
  /// adapter's question path runs against the real runtime.
  @Test func aQuestionToTheOwnerIsAnswered() async throws {
    try await Rig.withThread("question", config: ["features.default_mode_request_user_input=true"]) { rig in
      let turnId = try await rig.send(
        "question",
        "Use your request_user_input tool to ask me one multiple-choice question: which colour I prefer, "
          + "with the options Red and Blue. Do not answer it yourself and do not guess. After I answer, reply "
          + "with exactly the colour I chose and nothing else.")
      var seen = Set<String>()
      var answered = false
      while let request = try await rig.nextRequest(turnId, seen: seen) {
        seen.insert(request.nativeIds["requestId"]!)
        let kind = request.payload["kind"]?.stringValue ?? "-"
        print("live question request:", kind, request.payload["method"]?.stringValue ?? "-")
        print("live question payload:", request.payload["request"] ?? .null)
        guard kind == RuntimeRequestKind.userQuestion.rawValue, !answered else {
          try await rig.respond(request, .decision(.deny))
          continue
        }
        #expect(request.payload["answerable"]?.boolValue == true)
        let questions = request.payload["request"]?["questions"]?.arrayValue ?? []
        try #require(!questions.isEmpty, "a question with no questions")
        var answers: [String: [String]] = [:]
        for question in questions {
          let id = try #require(question["id"]?.stringValue, "a question with no id: \(question)")
          let labels = (question["options"]?.arrayValue ?? []).compactMap { $0["label"]?.stringValue }
          answers[id] = [labels.first { $0.lowercased().contains("blue") } ?? "Blue"]
        }
        try await rig.respond(request, .answers(answers))
        answered = true
      }
      let finished = try await rig.finished(turnId)
      let said = await rig.answer(turnId)
      print("live question outcome:", finished.payload["outcome"]?.stringValue ?? "-", "answer:", said)
      if !answered {
        for event in await rig.events.events where event.nativeIds["turnId"] == turnId {
          print("live question event:", event.kind.rawValue, "\(event.payload)".prefix(400))
        }
      }
      #expect(answered, "Codex did not ask a question")
      #expect(finished.payload["outcome"]?.stringValue == "completed", "\(finished.payload)")
      #expect(said.lowercased().contains("blue"), "the answer did not follow the owner's choice")
    }
  }
}
