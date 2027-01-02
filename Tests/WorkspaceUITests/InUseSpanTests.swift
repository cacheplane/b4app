import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// Where the time of a thread's opening goes, by a clock moved by hand.
@Suite(.serialized) @MainActor struct InUseSpanTests {
  private let clock = TestClock()

  private func thread(_ id: String) -> ConversationThread {
    var thread = PhoneFixture.thread(id, owner: nil)
    thread.connectionId = "codex-1"
    return thread
  }

  /// A Mac model with `t1` and `t2`, `t1` open and settled, its spans on the test clock.
  private func model(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
    let threads = [thread("t1"), thread("t2")]
    for thread in threads {
      transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
    }
    let model = try await Phone.macModel(transport, threads: threads)
    model.inUse.clock = clock
    model.draftSaveDelay = .seconds(600)
    model.refetchDelay = .seconds(600)
    await model.openThread(id: "t1")
    settle(model)
    return model
  }

  private func settle(_ model: WorkspaceModel) { while model.inUse.loopWaited() {} }

  private func opens(_ model: WorkspaceModel) -> [OpenRecord] {
    model.inUse.report().builds.last?.opens ?? []
  }

  private func reply(_ value: some Encodable) throws -> ScriptedTransport.Reply {
    .result(try JSONValue(encoding: value))
  }

  @Test func eachWaitOfAnOpenLandsInItsOwnStage() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    model.composerText = "unsaved"
    for method: WorkspaceProtocol.Method in [.draftSave, .threadRead, .draftRead] {
      transport.script(method, [.hold])
    }
    let opening = Task { await model.openThread(id: "t2") }
    try await waitUntil("the draft is being saved") { transport.heldCount(.draftSave) == 1 }
    clock.advance(by: .milliseconds(10))
    transport.release(
      .draftSave, with: try reply(DraftSave.Result(draft: Draft(threadId: "t1", text: "unsaved"))))
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    clock.advance(by: .milliseconds(200))
    transport.release(
      .threadRead,
      with: try reply(ThreadRead.Result(thread: thread("t2"), turns: [], items: [], requests: [])))
    try await waitUntil("the draft is being read") { transport.heldCount(.draftRead) == 1 }
    clock.advance(by: .milliseconds(30))
    transport.release(.draftRead, with: try reply(DraftRead.Result(draft: nil)))
    await opening.value

    #expect(model.inUse.isOpening)
    #expect(model.inUse.loopWaited())  // the wait of the turn that published
    clock.advance(by: .milliseconds(5))
    #expect(!model.inUse.loopWaited())
    #expect(!model.inUse.isOpening)
    #expect(
      opens(model).last
        == OpenRecord(
          size: .upTo12, first: true, outcome: .settled, draftSaved: 10_000, read: 210_000,
          draftRead: 240_000, published: 240_000, settled: 245_000))
    await model.disconnect()
  }

  @Test func anotherOpenEndsTheOneBeforeIt() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    transport.script(.threadRead, [.hold])
    let first = Task { await model.openThread(id: "t2") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    await model.openThread(id: "t1")
    settle(model)
    transport.release(
      .threadRead,
      with: try reply(ThreadRead.Result(thread: thread("t2"), turns: [], items: [], requests: [])))
    await first.value
    #expect(opens(model).map(\.outcome) == [.settled, .superseded, .settled])
    #expect(opens(model)[1].read == nil && opens(model)[1].size == nil)
    #expect(opens(model).map(\.first) == [true, true, false])
    await model.disconnect()
  }

  @Test func aReadThatFailsIsAFailedOpen() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    transport.script(.threadRead, [.failure(WorkspaceError(.internalError, "No."))])
    await model.openThread(id: "t2")
    #expect(opens(model).last?.outcome == .failed && opens(model).last?.published == nil)
    #expect(!model.inUse.isOpening)
    await model.disconnect()
  }

  @Test func anOpenLeftBehindIsInterrupted() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    transport.script(.threadRead, [.hold])
    let opening = Task { await model.openThread(id: "t2") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    model.inUse.isSeen = false
    clock.advance(by: .seconds(20))
    model.inUse.isSeen = true
    transport.release(
      .threadRead,
      with: try reply(ThreadRead.Result(thread: thread("t2"), turns: [], items: [], requests: [])))
    await opening.value
    settle(model)
    #expect(opens(model).map(\.interrupted) == [false, true])
    await model.disconnect()
  }

  /// `loadDetail` also refreshes the open thread: that is no open.
  @Test func aRefreshIsNoOpen() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    let reads = transport.recorded(.threadRead).count
    await model.reconcileAfter("wake")
    #expect(transport.recorded(.threadRead).count > reads)
    #expect(opens(model).count == 1 && !model.inUse.isOpening)
    await model.disconnect()
  }
}
