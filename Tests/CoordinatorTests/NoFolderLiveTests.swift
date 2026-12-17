import CodexTestSupport
import Foundation
import Testing
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol

@testable import Coordinator

/// Opt-in live check of a Codex thread started with no folder (D-203) against the installed `codex`:
/// the coordinator makes the thread's folder, the real app-server starts the thread there, a turn runs
/// in it, and the thread has no environment. The model is passed on the start (`B4APP_LIVE_CODEX_MODEL`,
/// default `gpt-6.2-sol`): the owner's configured default is refused for a ChatGPT account. Needs
/// `codex login`. Enabled only with `B4APP_LIVE_CODEX=1`; never in CI.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX"] == "1"))
struct NoFolderLiveTests {
  static let model = ProcessInfo.processInfo.environment["B4APP_LIVE_CODEX_MODEL"] ?? "gpt-6.2-sol"

  @Test func aCodexThreadWithNoFolderRunsInTheFolderTheAppMade() async throws {
    let h = try await Harness.start()
    let connection: Connection
    let started: ThreadStart.Result
    do {
      connection = try await h.client.request(
        ConnectionAdd.self, ConnectionAdd.Params(kind: .codex, label: "Live Codex"),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(60))
      ).connection
      print("live connection:", connection.target)
      started = try await h.client.request(
        ThreadStart.self,
        ThreadStart.Params(
          threadId: UUID().uuidString.lowercased(), connectionId: connection.id,
          text:
            "Run the shell command `pwd` and reply with only its output, the absolute path, and nothing else.",
          model: Self.model),
        options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(120)))
    } catch {
      await h.stop()
      throw error
    }
    try await withCodexTestThread(
      started.thread.nativeThreadId, executablePath: connection.target, tearDown: { await h.stop() }
    ) {
      let thread = started.thread
      let folder = try #require(thread.context)
      print("live no-folder thread:", thread.id, "native:", thread.nativeThreadId, "folder:", folder)
      #expect(thread.environmentId == nil)
      #expect(try h.coordinator.database.appFolder(threadId: thread.id)?.path == folder)
      #expect(
        (folder as NSString).deletingLastPathComponent.hasSuffix(
          (h.coordinator.paths.threadFoldersDir as NSString).lastPathComponent))

      let finished = try await h.events.waitFor(timeout: .seconds(300)) {
        $0.kind == .turnFinished && $0.turnId == started.turn.id
      }
      print("live no-folder finished:", finished.payload)
      let read = try await h.read(thread)
      let turn = try #require(read.turns.first { $0.id == started.turn.id })
      print("live no-folder outcome:", turn.outcome.map { "\($0)" } ?? "-")
      #expect(turn.outcome == .completed)
      let answer =
        read.items.last { $0.type == "agentMessage" }?.payload["text"]?.stringValue ?? ""
      print("live no-folder answer:", answer)
      #expect(
        answer.contains((folder as NSString).lastPathComponent), "Codex did not run in the app's folder")
      #expect(try h.coordinator.database.listEnvironments().isEmpty)
    }
  }
}
