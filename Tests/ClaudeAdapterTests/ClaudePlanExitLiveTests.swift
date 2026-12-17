import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// D-313 against the real CLI: a thread in Plan mode has its ExitPlanMode approved, Claude Code leaves
/// plan by itself, and the adapter follows the mode it reports; the next send, the thread still on Plan,
/// puts the process back in plan; a send in another mode then runs in that mode. One process throughout.
/// Needs `claude auth login`. Enabled only with `B4APP_LIVE_CLAUDE=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1"))
struct ClaudePlanExitLiveTests {
  struct TurnResult {
    var outcome: String?
    /// The tool each request of the turn named, in order.
    var asked: [String]
  }

  @Test func plansOwnExitIsFollowedAndPlanComesBackLive() async throws {
    let adapter = ClaudeAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
    let collector = EventCollector(adapter.events())
    let inspection = try await adapter.inspectConnection()
    try #require(inspection.status == .ready && inspection.authStatus == .authenticated)
    print("live claude version:", inspection.version ?? "-")
    let cwd = NSTemporaryDirectory() + "b4app-claude-planexit-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    let ref = try await adapter.createSession(
      NewSessionInput(workingDirectory: cwd, model: "sonnet", permission: "plan"))
    var answered: Set<String> = []

    /// Sends one turn, answering each of its requests with `answer(toolName)` (nil interrupts the turn).
    func turn(
      _ id: String, _ text: String, permission: String,
      answer: (String) -> RuntimeResponse?
    ) async throws -> TurnResult {
      answered.formUnion(
        await collector.events.compactMap {
          $0.kind == .runtimeRequestOpened ? $0.nativeIds["requestId"] : nil
        })
      let receipt = try await adapter.sendTurn(
        ref,
        input: TurnInput(
          operationId: id, text: text, workingDirectory: cwd, model: "sonnet", permission: permission))
      let turnId = try #require(receipt.nativeTurnId)
      var asked: [String] = []
      while true {
        let seen = answered
        let event = try await collector.waitFor(timeout: .seconds(300)) {
          ($0.kind == .turnFinished && $0.nativeIds["turnId"] == turnId)
            || ($0.kind == .runtimeRequestOpened && !seen.contains($0.nativeIds["requestId"] ?? ""))
        }
        if event.kind == .turnFinished {
          let modes = await adapter.permissionModes(sessionId: ref.nativeSessionId)
          print(
            "live \(id): outcome", event.payload["outcome"]?.stringValue ?? "-", "asked", asked,
            "reported", modes?.reported ?? "-", "applied", modes?.applied ?? "-")
          return TurnResult(outcome: event.payload["outcome"]?.stringValue, asked: asked)
        }
        let requestId = try #require(event.nativeIds["requestId"])
        answered.insert(requestId)
        let tool = event.payload["request"]?["toolName"]?.stringValue ?? "?"
        asked.append(tool)
        let kind = event.payload["kind"]?.stringValue.flatMap(RuntimeRequestKind.init(rawValue:)) ?? .unknown
        let response = kind == .userQuestion || kind == .elicitation ? nil : answer(tool)
        if let response {
          try await adapter.respond(
            RuntimeRequestRef(
              nativeRequestId: requestId, kind: kind, adapterGeneration: event.adapterGeneration),
            response: response)
        } else {
          _ = try await adapter.interrupt(ref, turn: ActiveTurnRef(nativeTurnId: turnId))
        }
      }
    }

    let launched = await adapter.permissionModes(sessionId: ref.nativeSessionId)
    print("live launch modes:", launched?.reported ?? "-", launched?.applied ?? "-")

    // Turn 1, Plan: the plan is presented with ExitPlanMode and approved; anything after it is denied.
    let first = try await turn(
      "planexit-1",
      "I want the file \(cwd)/one.txt containing the single word tangerine. This is a one-step task: "
        + "present your plan with the ExitPlanMode tool right away, with no questions and no exploring.",
      permission: "plan"
    ) { $0 == "ExitPlanMode" ? .decision(.allowOnce) : .decision(.deny) }
    try #require(first.asked.contains("ExitPlanMode"), "the model never called ExitPlanMode: \(first.asked)")
    let afterExit = await adapter.permissionModes(sessionId: ref.nativeSessionId)
    #expect(afterExit?.reported != nil && afterExit?.reported != "plan", "Claude Code stayed in plan")

    // Turn 2, still Plan: the adapter puts the process back in plan, so the write is not made and
    // leaving plan is asked again (denied).
    let second = try await turn(
      "planexit-2",
      "Now create the file \(cwd)/two.txt containing the single word kiwi. Do it now; do not ask.",
      permission: "plan"
    ) { _ in .decision(.deny) }
    let backInPlan = await adapter.permissionModes(sessionId: ref.nativeSessionId)
    #expect(backInPlan?.reported == "plan" && backInPlan?.applied == "plan")
    #expect(!FileManager.default.fileExists(atPath: cwd + "/two.txt"), "plan mode wrote the file")
    #expect(!second.asked.contains { $0 == "Write" || $0 == "Bash" || $0 == "Edit" }, "\(second.asked)")

    // Turn 3, acceptEdits: the write in the working folder runs without asking.
    let third = try await turn(
      "planexit-3",
      "Create the file \(cwd)/three.txt containing the single word lime. Do it now; do not ask.",
      permission: "acceptEdits"
    ) { _ in .decision(.deny) }
    #expect(third.outcome == "completed")
    let accepted = await adapter.permissionModes(sessionId: ref.nativeSessionId)
    #expect(accepted?.reported == "acceptEdits" && accepted?.applied == "acceptEdits")
    #expect(FileManager.default.fileExists(atPath: cwd + "/three.txt"), "acceptEdits did not write")
    #expect(third.asked.isEmpty, "acceptEdits asked: \(third.asked)")

    let generations = Set(
      await collector.events.filter { $0.nativeIds["threadId"] == ref.nativeSessionId }.map(
        \.adapterGeneration))
    #expect(generations.count == 1, "the process was restarted: \(generations)")
    await adapter.dispose()
  }
  /// `bypass_restricted` on the wire (no adapter): Claude Code's `--restricted` launch flag, not a
  /// settings file, is what makes it. A restricted session refuses `set_permission_mode
  /// bypassPermissions` with that code and keeps its mode; a restricted launch that also carries the
  /// allow flag (as every adapter launch does, D-301) does not start. No inference.
  @Test func aRestrictedLaunchRefusesBypassLive() async throws {
    let cwd = NSTemporaryDirectory() + "b4app-claude-restricted-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    let probe = try await ClaudeWireProbe.launch(
      cwd: cwd, permissionMode: "default", extraArguments: ["--restricted"])
    let bypass = try await probe.control("set_permission_mode", ["mode": "bypassPermissions"])
    print("live restricted bypass:", bypass.errorCode ?? "-", bypass.error ?? "-")
    #expect(bypass.errorCode == "bypass_restricted")
    let other = try await probe.control("set_permission_mode", ["mode": "acceptEdits"])
    print("live restricted acceptEdits:", other.response ?? .null, other.errorCode ?? "-")
    #expect(other.error == nil && other.response?["mode"]?.stringValue == "acceptEdits")
    _ = await probe.close()

    do {
      let started = try await ClaudeWireProbe.launch(
        cwd: cwd, permissionMode: "default",
        extraArguments: ["--restricted", "--allow-dangerously-skip-permissions"])
      print("live restricted launch with the allow flag: started")
      _ = await started.close()
      Issue.record("a restricted launch with --allow-dangerously-skip-permissions started")
    } catch {
      print("live restricted launch with the allow flag: refused:", error)
    }
  }
}
