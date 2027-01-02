import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

/// Where the time of a thread's opening and of a turn goes, by a clock moved by hand.
@Suite(.serialized) @MainActor struct InUseSpanTests {
  private let clock = TestClock()

  private func thread(_ id: String) -> ConversationThread {
    var thread = PhoneFixture.thread(id, owner: nil)
    thread.connectionId = "codex-1"
    return thread
  }

  /// A Mac model with `t1` and `t2`, `t1` open and settled, its spans on the test clock.
  private func model(
    _ transport: ScriptedTransport, streams: MessageStreamStore = MessageStreamStore()
  ) async throws -> WorkspaceModel {
    let threads = [thread("t1"), thread("t2")]
    for thread in threads {
      transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
    }
    let model = try await Phone.macModel(transport, threads: threads, streams: streams)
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
    // Its detail was never shown, so the next open is the first still.
    await model.openThread(id: "t2")
    settle(model)
    #expect(opens(model).suffix(2).map(\.outcome) == [.failed, .settled])
    #expect(opens(model).suffix(2).map(\.first) == [true, true])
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

  // MARK: Turns

  private func turns(_ model: WorkspaceModel) -> [TurnRecord] {
    model.inUse.report().builds.last?.turns ?? []
  }

  private func event(
    _ kind: EventKind, _ id: String, role: DisplayItemRole = .assistant, of turnId: String = "u1"
  ) throws -> AdapterEvent {
    let item = DisplayItem(
      id: id, threadId: "t1", turnId: turnId, nativeItemId: "n-\(id)", role: role, type: "agentMessage",
      payload: ["text": ""], sequence: 1, provenance: .live)
    return AdapterEvent(
      kind: kind, connectionId: "codex-1", threadId: "t1", turnId: turnId, nativeIds: ["itemId": "n-\(id)"],
      payload: ["displayItem": try JSONValue(encoding: item), "delta": "Twelve words of text to show"])
  }

  private func end(_ outcome: TurnOutcome) -> AdapterEvent {
    var turn = PhoneFixture.turn("u1", operationId: "op", status: .terminal)
    turn.outcome = outcome
    return PhoneFixture.turnEvent(.turnFinished, turn)
  }

  /// Sends in `t1`; the reply comes after 40 ms and names the turn `u1`.
  private func sendGo(
    _ model: WorkspaceModel, _ transport: ScriptedTransport, itemId: String? = nil
  ) async throws {
    transport.script(.turnSend, [.hold])
    model.composerText = "Go"
    let sending = Task { await model.send() }
    try await waitUntil("the send is out") { transport.heldCount(.turnSend) == 1 }
    clock.advance(by: .milliseconds(40))
    let result = TurnSend.Result(turn: PhoneFixture.turn("u1", operationId: "op"), itemId: itemId)
    transport.release(.turnSend, with: try reply(result))
    await sending.value
  }

  /// A stopped turn keeps its outcome.
  @Test func eachStageOfATurnIsSinceTheSend() async throws {
    let transport = ScriptedTransport()
    let ticker = ManualTicker()
    let model = try await self.model(
      transport, streams: MessageStreamStore(pacing: .paced, makeTicker: { ticker }))
    try await sendGo(model, transport)
    model.apply(try event(.messageCompleted, "mine", role: .user))  // the owner's own message
    model.apply(
      PhoneFixture.turnEvent(.turnStateChanged, PhoneFixture.turn("u1", operationId: "op")))
    clock.advance(by: .milliseconds(300))
    model.apply(try event(.messageStarted, "a"))
    clock.advance(by: .milliseconds(20))
    model.apply(try event(.messageDelta, "a"))
    clock.advance(by: .milliseconds(16))
    ticker.fire()
    clock.advance(by: .milliseconds(100))
    model.apply(try event(.messageDelta, "a"))
    clock.advance(by: .milliseconds(24))
    model.apply(end(.cancelled))
    #expect(
      turns(model) == [
        TurnRecord(
          kind: .codex, outcome: .cancelled, text: .delta, paced: true, accepted: 40_000,
          firstEvent: 340_000, firstDelta: 360_000, firstShown: 376_000, lastDelta: 476_000,
          ended: 500_000)
      ])
    await model.disconnect()
  }

  @Test func aTurnLeftMidwayHasNoLaterDeltas() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    try await sendGo(model, transport)
    await model.openThread(id: "t2")
    model.apply(try event(.messageStarted, "a"))
    model.apply(try event(.messageDelta, "a"))
    model.apply(end(.completed))
    let turn = try #require(turns(model).first)
    #expect(turn.firstEvent != nil && turn.ended != nil)
    #expect(turn.firstDelta == nil && turn.lastDelta == nil && turn.text == TurnRecord.Text.none)
    await model.disconnect()
  }

  /// The reply began out of sight: its first text here is not its first.
  @Test func aTurnComeBackToHasNoFirstDelta() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    try await sendGo(model, transport)
    await model.openThread(id: "t2")
    model.apply(try event(.messageDelta, "a"))
    await model.openThread(id: "t1")
    clock.advance(by: .milliseconds(60))
    model.apply(try event(.messageDelta, "a"))
    model.apply(end(.completed))
    let turn = try #require(turns(model).first)
    #expect(turn.firstDelta == nil && turn.firstShown == nil && !turn.paced)
    #expect(turn.lastDelta == 100_000 && turn.text == .delta)
    await model.disconnect()
  }

  /// Under Reduce Motion, say: the text is on screen within the event.
  @Test func textThatIsNotPacedIsShownAsItIsHeard() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(
      transport, streams: MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() }))
    try await sendGo(model, transport)
    clock.advance(by: .milliseconds(10))
    model.apply(try event(.messageDelta, "a"))
    clock.advance(by: .milliseconds(10))
    model.apply(end(.completed))
    let turn = try #require(turns(model).first)
    #expect(turn.firstDelta == 50_000 && turn.firstShown == 50_000 && !turn.paced)
    await model.disconnect()
  }

  @Test func aDeletedThreadsTurnIsForgotten() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    try await sendGo(model, transport)
    try #require(model.inUse.runningTurns.count == 1)
    model.forget(threadId: "t1")
    #expect(model.inUse.runningTurns.isEmpty)
    await model.disconnect()
  }

  @Test func anAccountThatLeftTakesItsTurnsAlong() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    try await sendGo(model, transport)
    try #require(model.inUse.runningTurns.count == 1 && !model.inUse.threadsShown.isEmpty)
    model.forgetWorkspace()
    #expect(model.inUse.runningTurns.isEmpty && model.inUse.threadsShown.isEmpty)
    await model.disconnect()
  }

  /// Deleted while its event could not be heard: the snapshot only lacks it.
  @Test func aThreadMissingFromASnapshotIsForgotten() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    try await sendGo(model, transport)
    await model.openThread(id: "t2")
    settle(model)
    try await model.refreshSnapshot()
    try #require(model.inUse.runningTurns.count == 1 && model.inUse.threadsShown == ["t1", "t2"])
    transport.set(threads: [thread("t2")])
    try await model.refreshSnapshot()
    #expect(model.inUse.runningTurns.isEmpty && model.inUse.threadsShown == ["t2"])
    await model.disconnect()
  }

  /// The agents of a turn that ended work on while the next one runs, and their text is not its reply.
  @Test func anotherTurnsWorkIsNotThisOnes() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    try await sendGo(model, transport)  // named `u1` after 40 ms
    clock.advance(by: .milliseconds(10))
    model.apply(try event(.toolCompleted, "old", role: .tool, of: "u0"))
    model.apply(try event(.messageDelta, "older", of: "u0"))
    #expect(model.inUse.runningTurns.first?.record.text == TurnRecord.Text.none)
    clock.advance(by: .milliseconds(10))
    model.apply(try event(.messageStarted, "a"))
    clock.advance(by: .milliseconds(10))
    model.apply(try event(.messageDelta, "a"))
    clock.advance(by: .milliseconds(10))
    model.apply(try event(.messageDelta, "older", of: "u0"))
    model.apply(end(.completed))
    let turn = try #require(turns(model).first)
    #expect(turn.firstEvent == 60_000 && turn.firstDelta == 70_000 && turn.lastDelta == 70_000)
    #expect(turn.ended == 80_000)
    await model.disconnect()
  }

  // MARK: What a stall is filed under

  /// The phase and the size are the open thread's, whatever another one does.
  @Test func aStallIsFiledUnderWhatTheOpenThreadDoes() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    #expect(model.stallContext == StallContext(phase: .other, size: .upTo12))
    transport.script(.threadRead, [.hold])
    let opening = Task { await model.openThread(id: "t2") }
    try await waitUntil("the read is out") { transport.heldCount(.threadRead) == 1 }
    #expect(model.stallContext.phase == .opening)
    let items = (1...13).map {
      DisplayItem(
        id: "i\($0)", threadId: "t2", turnId: "u9", role: .assistant, type: "agentMessage",
        payload: ["text": "Some"], sequence: $0, provenance: .live)
    }
    transport.release(
      .threadRead,
      with: try reply(ThreadRead.Result(thread: thread("t2"), turns: [], items: items, requests: [])))
    await opening.value
    #expect(model.stallContext == StallContext(phase: .opening, size: .upTo50))  // drawn, not settled
    settle(model)
    let started = PhoneFixture.turnEvent(.turnStateChanged, PhoneFixture.turn("u1", operationId: "op"))
    model.apply(started)  // in `t1`
    #expect(model.stallContext == StallContext(phase: .other, size: .upTo50))

    await model.openThread(id: "t1")
    settle(model)
    try await sendGo(model, transport)
    model.apply(started)
    #expect(model.stallContext == StallContext(phase: .streaming, size: .upTo12))
    model.apply(end(.completed))
    #expect(model.stallContext.phase == .settling)
    clock.advance(by: .milliseconds(1_499))
    #expect(model.stallContext.phase == .settling)
    clock.advance(by: .milliseconds(1))
    #expect(model.stallContext.phase == .other)
    await model.disconnect()
  }

  /// A quick runtime can end the turn before the answer to the send.
  @Test func anEndBeforeTheAcceptanceCounts() async throws {
    let recorder = InUseRecorder(preferences: InMemoryPreferences(), clock: clock)
    recorder.sendPressed("s1", threadId: "t1", kind: .agentProtocol)
    recorder.heard(end(.completed))
    clock.advance(by: .milliseconds(5))
    recorder.sendAccepted("s1", turnId: "u1", joined: false)
    let turn = try #require(recorder.report().builds.last?.turns.first)
    #expect(turn.accepted == 5_000 && turn.ended == 0)
    #expect(turn.text == .reread)  // B4 text comes by rereading
  }

  @Test func aSendThatJoinedIsTaggedAndARefusedOneIsNoTurn() async throws {
    let transport = ScriptedTransport()
    let model = try await self.model(transport)
    try await sendGo(model, transport, itemId: "i-steer")
    model.apply(end(.completed))
    #expect(turns(model).map(\.joined) == [true])
    transport.script(.turnSend, [.failure(WorkspaceError(.internalError, "No."))])
    model.composerText = "Again"
    await model.send()
    model.apply(end(.completed))
    #expect(turns(model).count == 1)
    await model.disconnect()
  }

  /// Sends "Go" from the phone; the link loses the answer, and the lookup 30 s after the tap says `found`.
  private func sendUnanswered(
    _ transport: ScriptedTransport, lookup: (PendingSend) -> ScriptedTransport.Reply
  ) async throws -> (model: WorkspaceModel, sent: PendingSend) {
    transport.script(.turnSend, [PhoneFixture.notConfirmed("timeout")])
    let model = try await PhoneFixture.model(transport, clock: clock)
    model.inUse.clock = clock
    model.composerText = "Go"
    await model.send()
    let sent = try #require(model.pendingSends["t1"])
    try #require(sent.state == .notConfirmed)
    transport.script(.turnLookup, [lookup(sent)])
    clock.advance(by: .seconds(30))
    return (model, sent)
  }

  /// The wait is the owner's: from the tap to the lookup that found the turn.
  @Test func aRelayedSendIsTimedThroughItsLookup() async throws {
    let (model, sent) = try await sendUnanswered(PhoneFixture.transport()) {
      PhoneFixture.lookup(.found, PhoneFixture.turn("turn-9", operationId: $0.id))
    }
    try await waitUntil("found") { model.pendingSends["t1"]?.state == .accepted(turnId: "turn-9") }
    model.apply(
      PhoneFixture.turnEvent(
        .turnFinished, PhoneFixture.turn("turn-9", operationId: sent.id, status: .terminal)))
    #expect(
      turns(model) == [
        TurnRecord(kind: .codex, outcome: .completed, accepted: 30_000_000, ended: 30_000_000)
      ])
    await model.disconnect()
  }

  /// The send that made the turn may have ended, and then only the turn itself says that this one joined it.
  /// An `ended` here beside that send's own would say how long after it the owner sent this one.
  @Test func aRelayedSendFoundInAnothersTurnHasJoinedIt() async throws {
    let (model, _) = try await sendUnanswered(PhoneFixture.transport()) { _ in
      PhoneFixture.lookup(.found, PhoneFixture.turn("turn-9", operationId: "another send"))
    }
    try await waitUntil("found") { model.pendingSends["t1"]?.state == .accepted(turnId: "turn-9") }
    model.apply(
      PhoneFixture.turnEvent(
        .turnFinished, PhoneFixture.turn("turn-9", operationId: "another send", status: .terminal)))
    let turn = try #require(turns(model).first)
    #expect(turns(model).count == 1 && turn.joined && turn.ended == nil)
    #expect(turn.accepted == 30_000_000 && turn.outcome == .completed)
    await model.disconnect()
  }

  @Test func aSendThatDidNotReachIsNoTurn() async throws {
    let (model, sent) = try await sendUnanswered(PhoneFixture.transport()) { _ in PhoneFixture.lookup(.none) }
    try await waitUntil("did not reach") { model.pendingSends["t1"]?.state == .didNotReach }
    model.apply(
      PhoneFixture.turnEvent(
        .turnFinished, PhoneFixture.turn("turn-9", operationId: sent.id, status: .terminal)))
    #expect(turns(model).isEmpty && model.inUse.runningTurns.isEmpty)
    await model.disconnect()
  }

  @Test func aStartedThreadsTurnIsTimed() async throws {
    let transport = PhoneFixture.transport()
    transport.set(environments: [PhoneFixture.environment])
    let model = try await PhoneFixture.model(transport, clock: clock, open: nil)
    model.inUse.clock = clock
    transport.script(.threadStart, [.hold])
    let starting = Task {
      await model.startThread(environmentId: "p1", connectionId: "c1", folder: nil, text: "Go")
    }
    try await waitUntil("starting") { transport.heldCount(.threadStart) == 1 }
    let sent = try #require(model.pendingSends.values.first)
    let thread = PhoneFixture.thread(sent.threadId)
    transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
    // No snapshot lists it yet, and it is not gone for that.
    try await model.refreshSnapshot()
    #expect(model.inUse.runningTurns.count == 1)
    clock.advance(by: .milliseconds(40))
    transport.release(.threadStart, with: Phone.started(thread, sent.id))  // names the turn `turn-1`
    _ = await starting.value
    model.apply(
      PhoneFixture.turnEvent(
        .turnFinished,
        PhoneFixture.turn("turn-1", in: thread.id, operationId: sent.id, status: .terminal)))
    #expect(
      turns(model) == [TurnRecord(kind: .codex, outcome: .completed, accepted: 40_000, ended: 40_000)])
    await model.disconnect()
  }

  @Test func aRelayedSendRefusedIsNotTimed() async throws {
    let transport = PhoneFixture.transport()
    transport.script(.turnSend, [.failure(WorkspaceError(.rateLimited, "Too many messages."))])
    let model = try await PhoneFixture.model(transport, clock: clock)
    model.composerText = "Go"
    await model.send()
    try #require(model.pendingSends["t1"]?.state.isUnsettled == false)
    #expect(model.inUse.runningTurns.isEmpty)
    await model.disconnect()
  }

  /// The link goes with the send unanswered, and the model drops it.
  @Test func aSendDroppedWithItsLinkIsNoTurn() async throws {
    let transport = PhoneFixture.transport()
    transport.script(.turnSend, [PhoneFixture.notConfirmed("timeout")])
    let model = try await PhoneFixture.model(transport, clock: clock)
    model.composerText = "Go"
    await model.send()
    try #require(model.pendingSends["t1"]?.state == .notConfirmed)
    try #require(model.inUse.runningTurns.count == 1)
    await model.disconnect()
    #expect(model.inUse.runningTurns.isEmpty)
  }

  // MARK: The recorder alone

  private func bareRecorder() -> InUseRecorder {
    InUseRecorder(preferences: InMemoryPreferences(), clock: clock)
  }

  /// The end of turn `u<n>` of thread `t<n>`.
  private func end(of number: Int) -> AdapterEvent {
    PhoneFixture.turnEvent(
      .turnFinished,
      PhoneFixture.turn("u\(number)", in: "t\(number)", operationId: "op", status: .terminal))
  }

  @Test func atMostTwentyTurnsRun() {
    let recorder = bareRecorder()
    for number in 1...21 {
      recorder.sendPressed("s\(number)", threadId: "t\(number)", kind: .codex)
      recorder.sendAccepted("s\(number)", turnId: "u\(number)", joined: false)
      clock.advance(by: .milliseconds(1))
    }
    for number in 1...21 { recorder.heard(end(of: number)) }
    // The first would have ended after 21 ms: it was dropped.
    let ended = (recorder.report().builds.last?.turns ?? []).compactMap(\.ended)
    #expect(ended == (1...20).reversed().map { $0 * 1_000 })
  }

  @Test func anOpenPressedOutOfSightIsInterrupted() {
    let recorder = bareRecorder()
    recorder.isSeen = false
    let mark = recorder.openPressed(threadId: "t1")
    recorder.isSeen = true
    recorder.openPublished(mark, items: 0, prepared: false)
    while recorder.loopWaited() {}
    #expect(recorder.report().builds.last?.opens.map(\.interrupted) == [true])
  }

  @Test func aPreparedOpenSaysSoAndHowLargeItsThreadIs() throws {
    let recorder = bareRecorder()
    let mark = recorder.openPressed(threadId: "t1")
    recorder.openPublished(mark, items: 13, prepared: true)
    while recorder.loopWaited() {}
    let open = try #require(recorder.report().builds.last?.opens.last)
    #expect(open.prepared && open.size == .upTo50 && open.outcome == .settled)
  }

  /// One shown from a notification had no press, and the next open of it is still no first.
  @Test func aThreadShownWithNoPressHasBeenShown() {
    let recorder = bareRecorder()
    recorder.readLanded(recorder.readAsked(threadId: "t1"))
    for id in ["t1", "t2"] {
      let mark = recorder.openPressed(threadId: id)
      recorder.openPublished(mark, items: 0, prepared: false)
      while recorder.loopWaited() {}
    }
    #expect(recorder.report().builds.last?.opens.map(\.first) == [false, true])
  }

  /// A B4 turn says how its text comes while it runs too, and a delta says otherwise.
  @Test func aRunningB4TurnRereadsItsText() {
    let recorder = bareRecorder()
    recorder.sendPressed("s1", threadId: "t1", kind: .b4)
    recorder.sendPressed("s2", threadId: "t2", kind: .agentProtocol)
    recorder.sendAccepted("s2", turnId: "u2", joined: false)
    recorder.deltaHeard(threadId: "t2", turnId: "u2", paced: true)
    recorder.keepMoment()
    #expect(recorder.report().felt.last?.entries.compactMap(\.turn?.text) == [.reread, .delta])
  }

  @Test func forgottenTurnsAreAThreadsOrAll() {
    let recorder = bareRecorder()
    for number in 1...3 { recorder.sendPressed("s\(number)", threadId: "t\(number)", kind: .codex) }
    recorder.turnsForgotten(of: "t2")
    #expect(recorder.runningTurns.count == 2)
    recorder.turnsKept(of: ["t3", "t4"])
    #expect(recorder.runningTurns.count == 1)
    recorder.turnsForgotten()
    #expect(recorder.runningTurns.isEmpty)
  }

  /// A send that joined shares its turn with the one that made it, and has none of its times: two of one
  /// event would say how long after the first the owner sent the second. Of the third the recorder is not told
  /// that it joined.
  @Test func sendsOfOneTurnAllEnd() throws {
    let recorder = bareRecorder()
    for (key, joined) in [("s1", false), ("s2", true), ("s3", false)] {
      recorder.sendPressed(key, threadId: "t1", kind: .codex)
      clock.advance(by: .milliseconds(3))
      recorder.sendAccepted(key, turnId: "u1", joined: joined)
      clock.advance(by: .milliseconds(200))
    }
    recorder.heard(try event(.messageDelta, "a"))
    recorder.deltaHeard(threadId: "t1", turnId: "u1", paced: true)
    recorder.textShown(threadId: "t1")
    recorder.keepMoment()
    recorder.heard(end(of: 1))
    let turns = recorder.report().builds.last?.turns ?? []
    #expect(turns.map(\.joined) == [false, true, true] && turns.allSatisfy { $0.outcome == .completed })
    #expect(turns.first?.firstEvent == 609_000 && turns.first?.ended == 609_000)
    let joined = TurnRecord(
      kind: .codex, outcome: .completed, text: .delta, paced: true, joined: true, accepted: 3_000)
    #expect(turns.dropFirst().allSatisfy { $0 == joined })
    // Nor while they run.
    var running = joined
    running.outcome = nil
    #expect(recorder.report().felt.last?.entries.compactMap(\.turn).dropFirst() == [running, running])
  }

  /// What came before the send was accepted is sorted out once its turn is known.
  @Test func anEarlierTurnsWorkBeforeTheAcceptanceIsNotTheNewOnes() throws {
    let recorder = bareRecorder()
    func delta(of turnId: String) throws {
      recorder.heard(try event(.messageDelta, "text-\(turnId)", of: turnId))
      recorder.deltaHeard(threadId: "t1", turnId: turnId, paced: true)
    }
    recorder.sendPressed("s1", threadId: "t1", kind: .codex)
    clock.advance(by: .milliseconds(10))
    recorder.heard(try event(.toolCompleted, "old", role: .tool, of: "u1"))
    try delta(of: "u1")
    clock.advance(by: .milliseconds(10))
    recorder.heard(try event(.messageStarted, "new", of: "u2"))
    clock.advance(by: .milliseconds(10))
    recorder.sendAccepted("s1", turnId: "u2", joined: false)
    clock.advance(by: .milliseconds(10))
    try delta(of: "u1")
    recorder.textShown(threadId: "t1")  // the old turn's
    clock.advance(by: .milliseconds(10))
    try delta(of: "u2")
    clock.advance(by: .milliseconds(10))
    recorder.textShown(threadId: "t1")
    clock.advance(by: .milliseconds(10))
    recorder.heard(
      PhoneFixture.turnEvent(.turnFinished, PhoneFixture.turn("u2", operationId: "op", status: .terminal)))
    #expect(
      recorder.report().builds.last?.turns == [
        TurnRecord(
          kind: .codex, outcome: .completed, text: .delta, paced: true, accepted: 30_000,
          firstEvent: 20_000, firstDelta: 50_000, firstShown: 60_000, lastDelta: 50_000, ended: 70_000)
      ])
  }

  @Test func anotherClientInterruptsTheRunningTurns() {
    let recorder = bareRecorder()
    recorder.sendPressed("s1", threadId: "t1", kind: .codex)
    recorder.sendAccepted("s1", turnId: "u1", joined: false)
    recorder.watch(WorkspaceClient(transport: ScriptedTransport()))
    recorder.heard(end(of: 1))
    #expect(recorder.report().builds.last?.turns.map(\.interrupted) == [true])
  }

  /// A turn's times are not the wire's after a gap. An open's are its own read's.
  @Test func aRepairInterruptsTheRunningTurn() {
    let recorder = bareRecorder()
    recorder.sendPressed("s1", threadId: "t1", kind: .codex)
    recorder.sendAccepted("s1", turnId: "u1", joined: false)
    let mark = recorder.openPressed(threadId: "t2")
    recorder.repairTaken()
    recorder.heard(end(of: 1))
    recorder.openPublished(mark, items: 0, prepared: false)
    while recorder.loopWaited() {}
    let build = recorder.report().builds.last
    #expect(build?.turns.map(\.interrupted) == [true])
    #expect(build?.opens.map(\.interrupted) == [false])
  }

  @Test func aTurnLeftBehindIsInterrupted() {
    let recorder = bareRecorder()
    recorder.sendPressed("s1", threadId: "t1", kind: .codex)
    recorder.sendAccepted("s1", turnId: "u1", joined: false)
    recorder.isSeen = false
    recorder.isSeen = true
    recorder.heard(end(of: 1))
    #expect(recorder.report().builds.last?.turns.map(\.interrupted) == [true])
  }
}
