import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

/// The model and the permission a turn was sent with, on the message that made it: from the send, through
/// every later write of that message.
@Suite struct SentWithTests {
  private func choose(_ rig: SteerTests.Rig, model: String?, permission: String?) async throws {
    _ = try await rig.h.client.request(
      ThreadUpdate.self,
      ThreadUpdate.Params(threadId: rig.thread.id, model: model, permission: permission),
      options: RequestOptions(operationId: "choose", timeout: .seconds(30)))
  }

  @Test func aSendKeepsWhatTheThreadHadThen() async throws {
    let (rig, first) = try await SteerTests.Rig.make()
    // Nothing was chosen: that is a record too.
    #expect(try rig.userItems().map(\.sentWith) == [SentWith(model: nil, permission: nil)])
    await rig.finish("n-1")
    try await choose(rig, model: "gpt-fake", permission: "read-only")
    let second = try await rig.send("second", operationId: "op-2").turn
    #expect(second.id != first.id)
    let sent = SentWith(model: "gpt-fake", permission: "read-only")
    #expect(try rig.userItems().map(\.sentWith) == [SentWith(model: nil, permission: nil), sent])

    // A change while it runs touches nothing already sent.
    try await choose(rig, model: "gpt-fake", permission: "full-access")
    #expect(try rig.userItems().last?.sentWith == sent)
    await rig.h.stop()
  }

  @Test func theEchoKeepsTheRecordAndTheText() async throws {
    let (rig, first) = try await SteerTests.Rig.make()
    await rig.settle(
      rig.event(
        .messageCompleted, turn: "n-1", item: "echo-1",
        payload: ["role": "user", "type": "userMessage", "item": ["text": "first"]]))
    let item = try #require(try rig.userItems().first)
    #expect(item.turnId == first.id)
    #expect(item.nativeItemId == "echo-1")
    #expect(item.payload["text"]?.stringValue == "first")
    #expect(item.sentWith != nil)
    await rig.h.stop()
  }

  /// The turn keeps what it was made with, so a message that joins it has no record.
  @Test func aMessageThatJoinsATurnRecordsNothing() async throws {
    let (rig, _) = try await SteerTests.Rig.make()
    let itemId = try #require(try await rig.send("also this", operationId: "op-2").itemId)
    #expect(try rig.db.displayItem(id: itemId)?.sentWith == nil)
    #expect(try rig.userItems().compactMap(\.sentWith).count == 1)
    await rig.h.stop()
  }

  @Test func aFailedSendAndARestartKeepIt() async throws {
    let h = try await Harness.start()
    let thread = try await h.newThread(try await h.addCodex())
    let turn = try await h.send(thread, "fail please")
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turn.id }
    let paths = h.coordinator.paths
    await h.stop()
    let again = try await Harness.start(paths: paths)
    let item = try #require(try await again.read(thread).items.first)
    #expect(item.payload["text"]?.stringValue == "fail please")
    #expect(item.sentWith == SentWith(model: thread.model, permission: thread.permission))
    await again.stop()
  }
}
