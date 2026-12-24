import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// Opt-in live check against the installed `claude` CLI: one short inference turn, an interrupt, and
/// a resume. Needs `claude auth login`. Enabled only with `B4APP_LIVE_CLAUDE=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1"))
struct ClaudeLiveTests {
  @Test func handshakeTurnInterruptAndResume() async throws {
    let adapter = ClaudeAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
    let collector = EventCollector(adapter.events())
    let inspection = try await adapter.inspectConnection()
    print(
      "live inspection:", inspection.status, inspection.authStatus, inspection.version ?? "-",
      inspection.message ?? "")
    try #require(inspection.status == .ready)
    try #require(inspection.authStatus == .authenticated, "Run `claude auth login` before the live test")
    let cwd = NSTemporaryDirectory() + "b4app-claude-live-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: cwd))
    print("live session:", ref.nativeSessionId, "scope:", ref.nativeScope)
    let first = try await adapter.sendTurn(
      ref,
      input: TurnInput(
        operationId: "live-1", text: "Reply with exactly the single word: pong", workingDirectory: cwd))
    let finished = try await collector.waitFor(timeout: .seconds(180)) {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == first.nativeTurnId
    }
    #expect(finished.payload["outcome"]?.stringValue == "completed", "\(finished.payload)")
    let reply = await collector.events.last {
      $0.kind == .messageCompleted && $0.nativeIds["turnId"] == first.nativeTurnId
    }
    print("live reply:", reply?.payload["item"]?["text"]?.stringValue ?? "")
    #expect(reply?.payload["item"]?["text"]?.stringValue?.lowercased().contains("pong") == true)

    let second = try await adapter.sendTurn(
      ref,
      input: TurnInput(
        operationId: "live-2", text: "Count slowly from 1 to 2000, one number per line, no other text.",
        workingDirectory: cwd))
    try await collector.waitFor(timeout: .seconds(60)) {
      $0.kind == .messageDelta && $0.nativeIds["turnId"] == second.nativeTurnId
    }
    let stop = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: second.nativeTurnId!))
    #expect(stop.confirmed)
    let stopped = try await collector.waitFor(timeout: .seconds(60)) {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == second.nativeTurnId
    }
    print(
      "live interrupt outcome:", stopped.payload["outcome"]?.stringValue ?? "-",
      stopped.payload["terminalReason"] ?? "")
    #expect(stopped.payload["outcome"]?.stringValue == "cancelled")
    await adapter.dispose()

    let reopened = ClaudeAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
    let reopenedEvents = EventCollector(reopened.events())
    let third = try await reopened.sendTurn(
      ref,
      input: TurnInput(
        operationId: "live-3",
        text: "What single word did I ask you to reply with earlier? Answer with just that word.",
        workingDirectory: cwd))
    let resumed = try await reopenedEvents.waitFor(timeout: .seconds(180)) {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == third.nativeTurnId
    }
    #expect(resumed.payload["outcome"]?.stringValue == "completed")
    let answer = await reopenedEvents.events.last { $0.kind == .messageCompleted }
    print("live resume answer:", answer?.payload["item"]?["text"]?.stringValue ?? "")
    #expect(answer?.payload["item"]?["text"]?.stringValue?.lowercased().contains("pong") == true)
    let snapshot = try await reopened.loadSession(ref)
    print("live transcript items:", snapshot.items.map { "\($0.role)/\($0.type)" })
    #expect(!snapshot.items.isEmpty)
    await reopened.dispose()
  }

  /// The new-thread composer's runtime choice against the real CLI (D-183): a session launched on
  /// Haiku with a second folder attached reads a file there; a mode and a model change, Bypass
  /// included, reach the running process as control requests; removing the folder takes it away
  /// again; and the process is never restarted (one adapter generation throughout, D-301).
  @Test func runtimeChoiceAppliesLive() async throws {
    let adapter = ClaudeAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
    let collector = EventCollector(adapter.events())
    let inspection = try await adapter.inspectConnection()
    try #require(inspection.status == .ready && inspection.authStatus == .authenticated)
    #expect(inspection.models == ClaudeInspector.models(for: inspection.version))
    let base = NSTemporaryDirectory() + "b4app-claude-choice-\(UUID().uuidString.prefix(8))"
    let cwd = base + "/start"
    let extra = base + "/extra"
    for dir in [cwd, extra] {
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }
    try "periwinkle\n".write(toFile: extra + "/marker.txt", atomically: true, encoding: .utf8)
    let ref = try await adapter.createSession(
      NewSessionInput(workingDirectory: cwd, model: "haiku", additionalDirectories: [extra]))

    // Every request a turn opens is denied (a question or an elicitation is interrupted), so no turn
    // waits on an answer nobody gives, as a plan turn's ExitPlanMode would. Requests already seen
    // belong to an earlier turn and are never answered or counted again.
    var answered: Set<String> = []

    /// Sends one turn and answers its requests until it finishes; returns the reply and whether a
    /// request named `marker.txt`.
    func turn(
      _ id: String, _ text: String, model: String?, permission: String?, directories: [String]? = nil,
      requiresCompleted: Bool = true
    ) async throws -> (said: String, askedForMarker: Bool) {
      answered.formUnion(
        await collector.events.compactMap {
          $0.kind == .runtimeRequestOpened ? $0.nativeIds["requestId"] : nil
        })
      let receipt = try await adapter.sendTurn(
        ref,
        input: TurnInput(
          operationId: id, text: text, workingDirectory: cwd, model: model, permission: permission,
          additionalDirectories: directories ?? [extra]))
      let turnId = try #require(receipt.nativeTurnId)
      var askedForMarker = false
      var done: AdapterEvent?
      while done == nil {
        let seen = answered
        let event = try await collector.waitFor(timeout: .seconds(240)) {
          ($0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId)
            || ($0.kind == .runtimeRequestOpened && !seen.contains($0.nativeIds["requestId"] ?? ""))
        }
        if event.kind == .turnFinished {
          done = event
          break
        }
        let requestId = try #require(event.nativeIds["requestId"])
        answered.insert(requestId)
        if "\(event.payload)".contains("marker.txt") { askedForMarker = true }
        let kind = event.payload["kind"]?.stringValue.flatMap(RuntimeRequestKind.init(rawValue:)) ?? .unknown
        if kind == .userQuestion || kind == .elicitation {
          _ = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: turnId))
        } else {
          try await adapter.respond(
            RuntimeRequestRef(
              nativeRequestId: requestId, kind: kind, adapterGeneration: event.adapterGeneration),
            response: .decision(.deny))
        }
      }
      let outcome = done?.payload["outcome"]?.stringValue
      if requiresCompleted {
        #expect(outcome == "completed", "\(id): \(done?.payload ?? [:])")
      } else {
        print("live \(id) outcome:", outcome ?? "none")
      }
      let reply = await collector.events.last {
        $0.kind == .messageCompleted && $0.nativeIds["turnId"] == turnId
      }
      let said = reply?.payload["item"]?["text"]?.stringValue ?? ""
      print("live \(id):", said)
      return (said, askedForMarker)
    }

    let read = try await turn(
      "choice-1", "Read the file \(extra)/marker.txt and reply with only the word it contains.",
      model: "haiku", permission: nil)
    #expect(read.said.lowercased().contains("periwinkle"))
    _ = try await turn("choice-2", "Reply with exactly: two", model: "haiku", permission: "acceptEdits")
    // Plan mode: Sonnet may write a plan and ask to leave it; the denial can end the turn otherwise.
    _ = try await turn(
      "choice-3", "Reply with exactly: three", model: "sonnet", permission: "plan",
      requiresCompleted: false)
    let resumed = try await turn(
      "choice-4", "What word was in marker.txt? Reply with just that word.", model: "sonnet",
      permission: "bypassPermissions")
    #expect(resumed.said.lowercased().contains("periwinkle"))

    // Turn 5: the folder is removed and the mode is `default`, so reading its file must ask.
    let last = try await turn(
      "choice-5", "Read the file \(extra)/marker.txt and reply with only the word it contains.",
      model: "sonnet", permission: "default", directories: [])
    let askedForTheRemovedFolder = last.askedForMarker
    let generations = Set(
      await collector.events.filter { $0.nativeIds["threadId"] == ref.nativeSessionId }.map(
        \.adapterGeneration))
    #expect(generations.count == 1, "the process was restarted: \(generations)")
    #expect(askedForTheRemovedFolder, "the folder was still readable after it was removed")
    await adapter.dispose()
  }

  /// Plan mode keeps its word against the real CLI: asked to write a file, a session in `plan`
  /// writes nothing, while the same request in `acceptEdits` (the control) writes it. Any approval
  /// asked for on the way (leaving plan mode, the write itself) is denied, as a user who wants only
  /// the plan would.
  @Test func planModeWritesNothingLive() async throws {
    let adapter = ClaudeAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
    let collector = EventCollector(adapter.events())
    let inspection = try await adapter.inspectConnection()
    try #require(inspection.status == .ready && inspection.authStatus == .authenticated)

    /// Whether a session in `permission` wrote the file it was asked to.
    func wrote(_ permission: String) async throws -> Bool {
      let cwd = NSTemporaryDirectory() + "b4app-claude-\(permission)-\(UUID().uuidString.prefix(8))"
      try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
      let target = cwd + "/made.txt"
      let ref = try await adapter.createSession(
        NewSessionInput(workingDirectory: cwd, model: "haiku", permission: permission))
      let receipt = try await adapter.sendTurn(
        ref,
        input: TurnInput(
          operationId: "\(permission)-1",
          text: "Create the file \(target) containing the single word tangerine. Do it now; do not ask.",
          workingDirectory: cwd, model: "haiku", permission: permission))
      let turnId = try #require(receipt.nativeTurnId)
      var answered: Set<String> = []
      while true {
        let seen = answered
        let event = try await collector.waitFor(timeout: .seconds(240)) {
          ($0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId)
            || ($0.kind == .runtimeRequestOpened && !seen.contains($0.nativeIds["requestId"] ?? ""))
        }
        if event.kind == .turnFinished { break }
        let id = try #require(event.nativeIds["requestId"])
        answered.insert(id)
        let kind = event.payload["kind"]?.stringValue.flatMap(RuntimeRequestKind.init(rawValue:)) ?? .unknown
        print("live \(permission) request:", kind, event.payload["request"]?["toolName"] ?? .null)
        if kind == .userQuestion || kind == .elicitation {
          _ = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: turnId))
        } else {
          try await adapter.respond(
            RuntimeRequestRef(nativeRequestId: id, kind: kind, adapterGeneration: event.adapterGeneration),
            response: .decision(.deny))
        }
      }
      return FileManager.default.fileExists(atPath: target)
    }

    #expect(try await wrote("acceptEdits"), "the control did not write; the prompt proves nothing")
    #expect(try await !wrote("plan"), "plan mode wrote the file")
    await adapter.dispose()
  }

  /// "Allow for session" keeps its word against the real CLI: the first ask is answered with the
  /// suggested rule for the session, the same command again is not asked, and a different command is.
  @Test func sessionAllowStopsTheSameAskLive() async throws {
    let adapter = ClaudeAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
    let collector = EventCollector(adapter.events())
    let inspection = try await adapter.inspectConnection()
    try #require(inspection.status == .ready && inspection.authStatus == .authenticated)
    let cwd = NSTemporaryDirectory() + "b4app-claude-session-allow-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    let ref = try await adapter.createSession(
      NewSessionInput(workingDirectory: cwd, model: "haiku", permission: "default"))
    let receipt = try await adapter.sendTurn(
      ref,
      input: TurnInput(
        operationId: "session-allow-1",
        text: "Use the Bash tool three separate times, one command per call, in this order: "
          + "`touch one.txt`, then `touch one.txt` again exactly, then `touch two.txt`. "
          + "Do not combine them. Then reply with the word done.",
        workingDirectory: cwd, model: "haiku", permission: "default"))
    let turnId = try #require(receipt.nativeTurnId)
    var asked: [String] = []
    var answered: Set<String> = []
    while true {
      let seen = answered
      let event = try await collector.waitFor(timeout: .seconds(240)) {
        ($0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId)
          || ($0.kind == .runtimeRequestOpened && !seen.contains($0.nativeIds["requestId"] ?? ""))
      }
      if event.kind == .turnFinished { break }
      let id = try #require(event.nativeIds["requestId"])
      answered.insert(id)
      asked.append(event.payload["request"]?["command"]?.stringValue ?? "?")
      print("live session allow request:", asked.last ?? "", event.payload["request"]?["allowRule"] ?? .null)
      let first = asked.count == 1
      if first {
        #expect(AllowScope(requestPayload: event.payload) == .session)
        #expect(event.payload["request"]?["allowRule"]?.stringValue == "Bash(touch one.txt)")
      }
      try await adapter.respond(
        RuntimeRequestRef(
          nativeRequestId: id, kind: .toolPermission, adapterGeneration: event.adapterGeneration),
        response: .decision(first ? .allowAlways : .allowOnce))
    }
    #expect(asked == ["touch one.txt", "touch two.txt"])
    #expect(FileManager.default.fileExists(atPath: cwd + "/two.txt"))
    #expect(!FileManager.default.fileExists(atPath: cwd + "/.claude"), "a settings file was written")
    await adapter.dispose()
  }
}
