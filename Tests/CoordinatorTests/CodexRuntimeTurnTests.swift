import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

/// The Codex adapter's recordings, replayed by the fake runtime, through the coordinator's store.
@Suite struct CodexRuntimeTurnTests {
  struct Run {
    let h: Harness
    let thread: ConversationThread
    let turn: Turn

    static func start(_ text: String) async throws -> Run {
      let h = try await Harness.start()
      let connection = try await h.addCodex()
      let thread = try await h.newThread(connection)
      let turn = try await h.send(thread, text)
      return Run(h: h, thread: thread, turn: turn)
    }

    /// The successive distinct counts after the turn's own start (which publishes 0).
    func openWorkSeries() async -> [Int] {
      var series: [Int] = []
      for envelope in await h.events.events where envelope.event.kind == .turnStateChanged {
        guard envelope.event.turnId == turn.id,
          let count = envelope.event.payload["turn"]?["openWork"]?.numberValue.map(Int.init)
        else { continue }
        if series.last != count { series.append(count) }
      }
      return Array(series.drop { $0 == 0 })
    }

    /// The indices, in `kinds`, of the turn's first event with open work 1 and of the first with 0 after it.
    func agentSpan(_ kinds: [AdapterEvent]) -> (opened: Int, closed: Int)? {
      func count(_ event: AdapterEvent) -> Int? {
        guard event.kind == .turnStateChanged, event.turnId == turn.id else { return nil }
        return event.payload["turn"]?["openWork"]?.numberValue.map(Int.init)
      }
      guard let opened = kinds.firstIndex(where: { count($0) == 1 }),
        let closed = kinds[opened...].firstIndex(where: { count($0) == 0 })
      else { return nil }
      return (opened, closed)
    }

    /// Waits until the turn's open work has gone to one and back to zero.
    func untilAgentClosed() async {
      _ = await h.events.until { events in
        let counts = events.filter { $0.kind == .turnStateChanged && $0.turnId == turn.id }
          .compactMap { $0.payload["turn"]?["openWork"]?.numberValue }
        guard let opened = counts.firstIndex(of: 1) else { return false }
        return counts[opened...].contains(0)
      }
    }
  }

  @Test func notAwaitedRecordingThroughTheStore() async throws {
    let run = try await Run.start("replay subagent-not-awaited")
    _ = try await run.h.events.waitFor { $0.kind == .turnFinished && $0.turnId == run.turn.id }
    await run.untilAgentClosed()
    let read = try await run.h.read(run.thread)
    #expect(read.turns.count == 1)
    let turn = try #require(read.turns.first)
    #expect(turn.id == run.turn.id)
    #expect(turn.origin == nil)
    #expect(turn.status == .terminal)
    #expect(turn.openWork == 0)

    let agents = read.items.filter { $0.type == "subAgent" }
    #expect(agents.count == 1)
    let agent = try #require(agents.first)
    let child = try #require(agent.payload["agentThreadId"]?.stringValue)
    #expect(agent.nativeItemId == "agent:\(child)")
    #expect(agent.payload["title"]?.stringValue == "read_swift")
    #expect(agent.payload["status"]?.stringValue == "completed")
    #expect(agent.turnId == turn.id)

    let children = read.items.filter {
      $0.payload["parentNativeItemId"]?.stringValue == agent.nativeItemId
    }
    #expect(children.map(\.type) == ["agentMessage", "commandExecution", "agentMessage"])
    #expect(children.allSatisfy { $0.turnId == turn.id })

    let series = await run.openWorkSeries()
    #expect(series == [1, 0], "\(series)")
    // The turn finished while the agent was open.
    let kinds = await run.h.events.events.map(\.event)
    let finished = try #require(kinds.firstIndex { $0.kind == .turnFinished && $0.turnId == turn.id })
    let span = try #require(run.agentSpan(kinds))
    #expect(span.opened < finished)
    // The turn finished after the count went to 1 and before it went back to 0.
    #expect(finished < span.closed)
    await run.h.stop()
  }

  @Test func awaitedRecordingThroughTheStore() async throws {
    let run = try await Run.start("replay subagent-run")
    _ = try await run.h.events.waitFor { $0.kind == .turnFinished && $0.turnId == run.turn.id }
    await run.untilAgentClosed()
    let series = await run.openWorkSeries()
    #expect(series == [1, 0], "\(series)")
    let kinds = await run.h.events.events.map(\.event)
    let finished = try #require(kinds.firstIndex { $0.kind == .turnFinished && $0.turnId == run.turn.id })
    let span = try #require(run.agentSpan(kinds))
    #expect(span.opened < span.closed)
    #expect(span.closed < finished)
    let read = try await run.h.read(run.thread)
    let wait = try #require(read.items.first { $0.type == "collabAgentToolCall" })
    #expect(wait.payload["agent"] == nil)
    #expect(read.items.filter { $0.type == "subAgent" }.count == 1)
    await run.h.stop()
  }

  @Test func stopWithAgentOpenAndNoTurn() async throws {
    let run = try await Run.start("subagent")
    _ = try await run.h.events.waitFor { $0.kind == .turnFinished && $0.turnId == run.turn.id }
    let before = try await run.h.read(run.thread)
    #expect(before.turns.first?.openWork == 1)
    let listed = try await run.h.client.request(ThreadList.self, ThreadList.Params()).threads
    let summary = try #require(listed.first { $0.id == run.thread.id })
    #expect(Attention.state(of: summary) == .working)
    _ = try await run.h.coordinator.sessions.turnInterrupt(TurnInterrupt.Params(threadId: run.thread.id))
    await run.untilAgentClosed()
    let read = try await run.h.read(run.thread)
    let agent = try #require(read.items.first { $0.type == "subAgent" })
    #expect(agent.payload["status"]?.stringValue == "stopped")
    #expect(read.turns.first?.openWork == 0)
    #expect(read.turns.allSatisfy { $0.status == .terminal })
    await run.h.stop()
  }

  // MARK: Sends during a turn, from the 2026-12-10 recordings

  /// The second owner message of the steer recordings (`docs/verification/2026-12-10-mid-turn-send-recordings.md`).
  private static let banana = "Also say the word banana at the end."

  private static func send(
    _ h: Harness, _ thread: ConversationThread, _ text: String
  ) async throws
    -> TurnSend.Result
  {
    try await h.client.request(
      TurnSend.self, TurnSend.Params(threadId: thread.id, text: text),
      options: RequestOptions(operationId: UUID().uuidString, timeout: .seconds(60)))
  }

  private static func finishes(_ turnId: String, in events: [AdapterEvent]) -> Int {
    events.filter { $0.kind == .turnFinished && $0.turnId == turnId }.count
  }

  private static func text(_ item: DisplayItem) -> String { item.payload["text"]?.stringValue ?? "" }

  /// `steer-mid-turn.jsonl`: the second message sent through `turnSend` as `sleep 6` starts. Codex takes it
  /// into the running turn: one turn, both messages on it in order, one finish.
  @Test func aSendWhileACommandRunsJoinsTheTurn() async throws {
    let run = try await Run.start("replay steer-mid-turn")
    let turnId = run.turn.id
    try await run.h.events.waitFor { $0.kind == .toolStarted && $0.turnId == turnId }
    let steered = try await Self.send(run.h, run.thread, Self.banana)
    #expect(steered.turn.id == turnId)
    let itemId = try #require(steered.itemId)
    try await run.h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turnId }
    let read = try await run.h.read(run.thread)
    #expect(read.turns.map(\.id) == [turnId])
    #expect(read.turns.allSatisfy { $0.origin == nil && $0.status == .terminal && $0.outcome == .completed })
    let users = read.items.filter { $0.role == .user }
    #expect(users.map(\.turnId) == [turnId, turnId])
    #expect(users.last?.id == itemId)
    #expect(users.last.map(Self.text) == Self.banana)
    #expect(users.last?.nativeItemId == "01a2635c-19d4-7233-9c9a-6d65c6e1fddc")
    #expect(users.last?.payload["notSent"] == nil)
    let events = await run.h.events.events.map(\.event)
    #expect(Self.finishes(turnId, in: events) == 1)
    #expect(ClaudeRuntimeTurnTests.mostUnfinishedAtOnce(run.thread.id, in: events) == 1)
    await run.h.stop()
  }

  /// `steer-first-delta.jsonl`: the second message sent at the reply's first deltas. Codex abandons that
  /// reply (started, never completed); the adapter completes it before the turn's end, so the store keeps
  /// its text and no item is left streaming.
  @Test func aSendAtTheFirstDeltaLeavesNothingStreaming() async throws {
    let run = try await Run.start("replay steer-first-delta")
    let turnId = run.turn.id
    let abandoned = "msg_088d2c0927136d2f016b1b7c4e3fa487d18a8ed2f063ea1fd8"
    try await run.h.events.waitFor {
      $0.kind == .messageDelta && $0.turnId == turnId && $0.payload["delta"]?.stringValue == " the"
    }
    let steered = try await Self.send(run.h, run.thread, Self.banana)
    #expect(steered.turn.id == turnId)
    try await run.h.events.waitFor { $0.kind == .turnFinished && $0.turnId == turnId }
    let events = await run.h.events.events.map(\.event).filter { $0.threadId == run.thread.id }
    let finish = try #require(events.firstIndex { $0.kind == .turnFinished && $0.turnId == turnId })
    // Every message that started was completed before the finish.
    let started = Set(events.filter { $0.kind == .messageStarted }.compactMap { $0.nativeIds["itemId"] })
    #expect(started.contains(abandoned))
    for native in started {
      #expect(
        events[..<finish].contains { $0.kind == .messageCompleted && $0.nativeIds["itemId"] == native },
        "\(native)")
    }
    let read = try await run.h.read(run.thread)
    #expect(read.turns.map(\.id) == [turnId])
    let replies = read.items.filter { $0.type == "agentMessage" }
    let cut = try #require(replies.first { $0.nativeItemId == abandoned })
    #expect(Self.text(cut) == "Blue is the")
    #expect(replies.last.map(Self.text)?.hasSuffix("for a banana.") == true)
    #expect(read.items.filter { $0.role == .user }.map(\.turnId) == [turnId, turnId])
    #expect(Self.finishes(turnId, in: events) == 1)
    await run.h.stop()
  }

  /// `steer-after-turn.jsonl`: the second message sent after Codex completed the turn but before the store
  /// saw it (the turn's finish is held back until the send returns). The steer finds no active turn, the
  /// adapter starts one, and the store makes it a sent turn holding the message: two sent turns, never two
  /// unfinished. The recording's later wrong-turn refusal is staged: the fake answers the next steer with
  /// the recorded error whichever turn it names (here the second, which is right), and the store marks
  /// its item not sent.
  @Test func aSendAfterCodexEndedTheTurnOpensASentTurn() async throws {
    let gate = FinishGate()
    let h = try await Harness.start(adapterFactory: { connection, environment, version, secrets in
      FinishGatedAdapter(
        inner: try SessionService.defaultAdapterFactory(connection, environment, version, secrets), gate: gate
      )
    })
    let thread = try await h.newThread(try await h.addCodex())
    let first = try await h.send(thread, "replay steer-after-turn")
    await gate.untilHolding()
    #expect(try await h.read(thread).turns.first?.status != .terminal)
    let late = try await Self.send(h, thread, "Reply with the single word LATE.")
    let lateItem = try #require(late.itemId)
    await gate.open()
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == first.id }
    let second = try await h.events.waitFor {
      $0.kind == .toolStarted && $0.threadId == thread.id && $0.turnId != first.id
    }
    let secondId = try #require(second.turnId)
    // Line 17, staged: the recording's steer named the first turn and Codex refused it. This one names
    // the second turn, but the fake answers as recorded, so the refusal is the recording's, not Codex's.
    let refused = await #expect(throws: WorkspaceError.self) {
      _ = try await Self.send(h, thread, Self.banana)
    }
    let refusedItem = try #require(refused?.details?["itemId"]?.stringValue)
    try await h.events.waitFor { $0.kind == .turnFinished && $0.turnId == secondId }

    let read = try await h.read(thread)
    #expect(read.turns.map(\.id) == [first.id, secondId])
    #expect(read.turns.allSatisfy { $0.origin == nil && $0.status == .terminal && $0.outcome == .completed })
    let users = read.items.filter { $0.role == .user }
    #expect(users.map(\.turnId) == [first.id, secondId, secondId])
    let moved = try #require(users.first { $0.id == lateItem })
    #expect(moved.turnId == secondId)
    #expect(moved.payload["notSent"] == nil)
    let unsent = try #require(users.first { $0.id == refusedItem })
    #expect(unsent.payload["notSent"]?.boolValue == true)
    let events = await h.events.events.map(\.event)
    #expect(Self.finishes(first.id, in: events) == 1)
    #expect(Self.finishes(secondId, in: events) == 1)
    #expect(ClaudeRuntimeTurnTests.mostUnfinishedAtOnce(thread.id, in: events) == 1)
    await h.stop()
  }
}

/// Holds an adapter's events back from its first turn finish on, until opened: the store sees the turn
/// still running after the runtime has ended it.
private actor FinishGate {
  private var shut = false
  private var opened = false
  private var held: [CheckedContinuation<Void, Never>] = []
  private var watchers: [CheckedContinuation<Void, Never>] = []

  /// Returns once `event` may go on to the store.
  func pass(_ event: AdapterEvent) async {
    if !opened && event.kind == .turnFinished { shut = true }
    guard shut && !opened else { return }
    for watcher in watchers { watcher.resume() }
    watchers = []
    await withCheckedContinuation { held.append($0) }
  }

  /// Returns once an event is held.
  func untilHolding() async {
    if shut { return }
    await withCheckedContinuation { watchers.append($0) }
  }

  func open() {
    opened = true
    for waiter in held { waiter.resume() }
    held = []
  }
}

/// A real adapter whose events pass through a `FinishGate`, in order.
private struct FinishGatedAdapter: AgentAdapter {
  let inner: any AgentAdapter
  let gate: FinishGate
  var kind: ConnectionKind { inner.kind }
  var canSteer: Bool { inner.canSteer }
  func inspectConnection() async throws -> ConnectionInspection { try await inner.inspectConnection() }
  func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef {
    try await inner.createSession(input)
  }
  func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot {
    try await inner.loadSession(ref)
  }
  func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt {
    try await inner.sendTurn(ref, input: input)
  }
  func steer(_ ref: NativeSessionRef, turn: ActiveTurnRef, text: String, itemId: String) async throws {
    try await inner.steer(ref, turn: turn, text: text, itemId: itemId)
  }
  func admitSend(_ ref: NativeSessionRef, input: TurnInput) async throws {
    try await inner.admitSend(ref, input: input)
  }
  func interrupt(_ ref: NativeSessionRef, turn: ActiveTurnRef) async throws -> StopReceipt {
    try await inner.interrupt(ref, turn: turn)
  }
  func stopOpenWork(_ ref: NativeSessionRef) async throws { try await inner.stopOpenWork(ref) }
  func respond(_ ref: RuntimeRequestRef, response: RuntimeResponse) async throws {
    try await inner.respond(ref, response: response)
  }
  func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult {
    try await inner.reconcile(ref, turn: turn)
  }
  func events() -> AsyncStream<AdapterEvent> {
    let (gated, continuation) = AsyncStream<AdapterEvent>.makeStream()
    let source = inner.events()
    let gate = gate
    let pump = Task {
      for await event in source {
        await gate.pass(event)
        continuation.yield(event)
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in pump.cancel() }
    return gated
  }
  func dispose() async { await inner.dispose() }
}
