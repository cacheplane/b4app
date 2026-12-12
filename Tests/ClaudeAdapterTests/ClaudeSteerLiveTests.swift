import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// Opt-in live check of a message sent during a running turn against the installed `claude` CLI (D-277):
/// written while a shell command runs, it is replayed under its item id as a user item of that turn, and
/// the turn's answer follows it. Needs `claude auth login`. Enabled only with `B4APP_LIVE_CLAUDE=1`; never
/// in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1"))
struct ClaudeSteerLiveTests {
  private static let banana = "Also say the word BANANA at the end of your reply."

  @Test func aSendWhileACommandRunsJoinsTheTurn() async throws {
    let adapter = ClaudeAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
    let events = EventCollector(adapter.events())
    let inspection = try await adapter.inspectConnection()
    try #require(inspection.authStatus == .authenticated, "Run `claude auth login` before the live test")
    let cwd = NSTemporaryDirectory() + "b4app-claude-steer-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    let ref = try await adapter.createSession(
      NewSessionInput(workingDirectory: cwd, model: "sonnet", permission: "bypassPermissions"))

    let receipt = try await adapter.sendTurn(
      ref,
      input: TurnInput(
        operationId: UUID().uuidString,
        text: "Run the shell command `sleep 10`, then reply with one short sentence naming a colour.",
        workingDirectory: cwd, model: "sonnet", permission: "bypassPermissions"))
    let first = try #require(receipt.nativeTurnId)
    try await events.waitFor(timeout: .seconds(120)) {
      $0.kind == .toolStarted && $0.nativeIds["turnId"] == first
    }

    let itemId = UUID().uuidString.lowercased()
    try await adapter.steer(
      ref, turn: ActiveTurnRef(nativeTurnId: first), text: Self.banana, itemId: itemId)
    let echo = try await events.waitFor(timeout: .seconds(120)) {
      $0.kind == .messageCompleted && $0.payload["role"]?.stringValue == "user"
        && $0.payload["item"]?["clientId"]?.stringValue == itemId
    }
    #expect(echo.nativeIds["turnId"] == first, "the message joined the running turn")
    let finished = try await events.waitFor(timeout: .seconds(240)) {
      $0.kind == .turnFinished && $0.nativeIds["turnId"] == first
    }
    #expect(finished.payload["outcome"]?.stringValue == "completed", "\(finished.payload)")

    // Nothing else is started for it: a few seconds on, every acknowledged turn has finished, and only one.
    try await Task.sleep(for: .seconds(5))
    let all = await events.events
    let acknowledged = all.filter { $0.kind == .turnAcknowledged }.compactMap { $0.nativeIds["turnId"] }
    #expect(Set(acknowledged) == [first], "acknowledged: \(acknowledged)")
    #expect(all.filter { $0.kind == .turnFinished }.count == 1)
    let answer = all.last {
      $0.kind == .messageCompleted && $0.payload["role"]?.stringValue == "assistant"
        && $0.nativeIds["turnId"] == first && !($0.payload["item"]?["text"]?.stringValue ?? "").isEmpty
    }
    let said = answer?.payload["item"]?["text"]?.stringValue ?? ""
    print("live steer answer:", said)
    #expect(said.lowercased().contains("banana"), "the answer follows the steered message")
    for event in all {
      print(
        "live steer:", event.kind.rawValue, event.nativeIds["turnId"] ?? "-",
        event.payload["role"]?.stringValue ?? "", event.payload["item"]?["clientId"]?.stringValue ?? "")
    }
    await adapter.dispose()
  }
}
