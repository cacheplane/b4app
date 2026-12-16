import CodexTestSupport
import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

/// Opt-in live check of a message sent during a running turn against the installed `codex app-server`
/// (D-277): `turn/steer` while a shell command runs joins the turn, Codex echoes the message with the item
/// id as its `clientId`, and the turn's answer follows it. Needs `codex login`. Enabled only with
/// `B4APP_LIVE_CODEX=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX"] == "1"))
struct CodexSteerLiveTests {
  private static let banana = "Also say the word BANANA at the end of your reply."

  @Test func aSendWhileACommandRunsJoinsTheTurn() async throws {
    let adapter = CodexAdapter(connectionId: "live", executablePath: nil, clientVersion: "live-test")
    let events = EventCollector(adapter.events())
    let inspection = try await adapter.inspectConnection()
    try #require(inspection.status == .ready, "Codex must be installed and compatible")
    try #require(inspection.authStatus == .authenticated, "Run `codex login` before the live test")
    let cwd = NSTemporaryDirectory() + "b4app-codex-steer-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    let ref = try await adapter.createSession(NewSessionInput(workingDirectory: cwd))
    try await withCodexTestThread(ref.nativeSessionId, tearDown: { await adapter.dispose() }) {

      let receipt = try await adapter.sendTurn(
        ref,
        input: TurnInput(
          operationId: UUID().uuidString,
          text: "Run the shell command `sleep 10`, then reply with one short sentence naming a colour.",
          workingDirectory: cwd))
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

      try await Task.sleep(for: .seconds(5))
      let all = await events.events
      let acknowledged = all.filter { $0.kind == .turnAcknowledged }.compactMap { $0.nativeIds["turnId"] }
      #expect(Set(acknowledged).isSubset(of: [first]), "acknowledged: \(acknowledged)")
      #expect(all.filter { $0.kind == .turnFinished }.count == 1)
      // Every reply that started was completed, the abandoned one included.
      let started = Set(all.filter { $0.kind == .messageStarted }.compactMap { $0.nativeIds["itemId"] })
      let completed = Set(all.filter { $0.kind == .messageCompleted }.compactMap { $0.nativeIds["itemId"] })
      #expect(started.isSubset(of: completed), "left streaming: \(started.subtracting(completed))")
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
          event.payload["role"]?.stringValue ?? "", event.payload["item"]?["clientId"]?.stringValue ?? "",
          event.payload["abandoned"]?.boolValue == true ? "abandoned" : "")
      }
    }
  }
}
