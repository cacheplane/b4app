import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

/// `thread.import`: a session the runtime already has becomes a thread read from its history alone,
/// with no rows cached before it.
@Suite(.serialized) struct ThreadImportTests {
  private func importing(
    _ h: Harness, _ connection: Connection, session: String, directory: String? = nil
  ) async throws -> ConversationThread {
    try await h.client.request(
      ThreadImport.self,
      ThreadImport.Params(
        connectionId: connection.id, nativeSessionId: session, workingDirectory: directory ?? h.workDir),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30))
    ).thread
  }

  @Test func anExistingSessionBecomesAThreadWithItsHistory() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
    let thread = try await importing(h, codex, session: "thr_elsewhere")
    #expect(thread.nativeThreadId == "thr_elsewhere")
    #expect(thread.connectionId == codex.id)
    #expect(thread.context == h.workDir)
    #expect(thread.title == "Resumed thread")
    let read = try await h.read(thread)
    #expect(read.thread.continuity == .available)
    let texts = read.items.compactMap {
      $0.payload["text"]?.stringValue ?? $0.payload["content"]?.arrayValue?.first?["text"]?.stringValue
    }
    #expect(texts == ["earlier question", "earlier answer"])
    // The imported thread takes a new message like any other.
    let turn = try await h.send(thread, "and now")
    #expect(turn.threadId == thread.id)
    await h.stop()
  }

  @Test func aSessionImportedTwiceIsRefusedTheSecondTime() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
    let first = try await importing(h, codex, session: "thr_twice")
    do {
      _ = try await importing(h, codex, session: "thr_twice")
      Issue.record("a session already imported must be refused")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
      #expect(error.details?["threadId"]?.stringValue == first.id)
    }
    #expect(try h.coordinator.database.listThreads().count == 1)
    await h.stop()
  }

  /// A deleted thread keeps its row, so its session is refused plainly rather than by the database.
  @Test func theSessionOfADeletedThreadIsRefused() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
    let first = try await importing(h, codex, session: "thr_deleted")
    _ = try h.coordinator.database.updateThread(id: first.id) { $0.userDeletedAt = Timestamp.now() }
    do {
      _ = try await importing(h, codex, session: "thr_deleted")
      Issue.record("the session of a deleted thread must be refused")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
      #expect(error.details?["threadId"]?.stringValue == first.id)
      #expect(error.message.contains("deleted"))
    }
    await h.stop()
  }

  @Test func aSessionTheRuntimeDoesNotHaveMakesNoThread() async throws {
    let h = try await Harness.start()
    let codex = try await h.addCodex()
    try FileManager.default.createDirectory(atPath: h.workDir, withIntermediateDirectories: true)
    do {
      _ = try await importing(h, codex, session: "thr_missing")
      Issue.record("a missing session must be refused")
    } catch is WorkspaceError {}
    do {
      _ = try await importing(h, codex, session: "thr_any", directory: h.workDir + "/never-made")
      Issue.record("the folder must exist")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
    }
    #expect(try h.coordinator.database.listThreads().isEmpty)
    await h.stop()
  }
}
