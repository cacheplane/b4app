import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

@Suite struct ThreadBriefTests {
  private func brief(_ h: Harness, _ threadId: String) async throws -> ThreadBrief.Result {
    try await h.client.request(
      ThreadBrief.self, ThreadBrief.Params(threadId: threadId), options: RequestOptions(timeout: .seconds(30))
    )
  }

  /// A Codex thread with one pending command approval.
  private func blocked(_ h: Harness) async throws -> (ConversationThread, RuntimeRequest) {
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    _ = try await h.send(thread, "please approve this")
    let opened = try await h.events.waitFor { $0.kind == .runtimeRequestOpened && $0.threadId == thread.id }
    return (thread, try #require(try opened.payload["runtimeRequest"]?.decode(RuntimeRequest.self)))
  }

  @Test func aBriefListsTheThreadsPendingRequestsOldestFirst() async throws {
    let h = try await Harness.start()
    let (thread, opened) = try await blocked(h)
    let result = try await brief(h, thread.id)
    let read = try await h.read(thread)
    #expect(result.threadId == thread.id)
    #expect(result.requests.count == 1)
    let request = try #require(result.requests.first)
    #expect(request.id == opened.id)
    #expect(request.kind == .commandApproval)
    #expect(request.state == .pending)
    #expect(request.payload["request"]?["command"]?.stringValue == "ls -la")
    #expect(request.payload["request"]?["cwd"]?.stringValue == "/tmp")
    let listed = try #require(read.requests.first)
    #expect(request.nativeRequestId == listed.nativeRequestId)
    #expect(request.adapterGeneration == listed.adapterGeneration)
    #expect(result.requests.map(\.createdAt) == result.requests.map(\.createdAt).sorted())
    await h.stop()
  }

  @Test func anAnsweredRequestLeavesTheBrief() async throws {
    let h = try await Harness.start()
    let (thread, request) = try await blocked(h)
    _ = try await h.client.request(
      RequestRespond.self, RequestRespond.Params(requestId: request.id, decision: .allowOnce),
      options: RequestOptions(operationId: UUID().uuidString))
    let result = try await brief(h, thread.id)
    #expect(result.requests.isEmpty)
    await h.stop()
  }

  @Test func aBriefChangesNothing() async throws {
    let h = try await Harness.start()
    let (thread, _) = try await blocked(h)
    let before = try await h.read(thread)
    _ = try await brief(h, thread.id)
    _ = try await brief(h, thread.id)
    let after = try await h.read(thread)
    #expect(after.thread.readTurnId == before.thread.readTurnId)
    #expect(after.thread.activity == before.thread.activity)
    #expect(after.turns == before.turns)
    #expect(after.items == before.items)
    await h.stop()
  }

  @Test func aMissingOrDeletedThreadIsNotFound() async throws {
    let h = try await Harness.start()
    let connection = try await h.addCodex()
    let thread = try await h.newThread(connection)
    do {
      _ = try await brief(h, "no-such-thread")
      Issue.record("an unknown thread must be not found")
    } catch let error as WorkspaceError {
      #expect(error.code == .notFound)
    }
    _ = try await h.client.request(
      ThreadDelete.self, ThreadDelete.Params(threadId: thread.id),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(30)))
    do {
      _ = try await brief(h, thread.id)
      Issue.record("a deleted thread must be not found")
    } catch let error as WorkspaceError {
      #expect(error.code == .notFound)
    }
    await h.stop()
  }
}
