# Connection: Event Gaps and Repairs (A2) Implementation Plan

Amended 2027-01-01 for D-439 (pull request 554).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Live events never stop after a gap in the event stream, and one gap costs one repair.

**Architecture:** The coordinator subscribes a viewer and reads the sequence in one actor turn, so the hello and the first event always meet. The client moves on over a gap: it signals once, takes the event's place as its own, and delivers the event. The model repairs with one fresh snapshot (one running, at most one waiting, retried on failure) and leaves later events in their existing stream while that snapshot is out.

**Tech Stack:** Swift 6, Swift Testing, SwiftNIO (coordinator socket only), `AsyncStream`.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`: section A2 in full, "Order" (step 5), and "Where the sections disagree, this holds", which overrides A2's text.

**Branch and dependencies:** one branch, one pull request. It follows step 1 (B1) and step 3 (F1) and does not need step 4 (A1). It lands **before** step 6 (A3); both edit `observe`. F1 leaves `WorkspaceClient.faults`, `inUse` calls in `observe` and `refreshSnapshot`, `ScriptedTransport.lose` and the suite `InUseCountTests`; Tasks 2 to 4 say what to keep. If F1 is not on main, stop: the baseline would be lost. Pull request 554 (D-439) must be on main before Task 4. Tasks 1 to 3 do not need it.

## Global Constraints

- `WorkspaceClient` and `WorkspaceProtocol` import Foundation only. `WorkspaceUI` talks only to `WorkspaceClient`. No view changes. No wire, hub or `Tests/Fixtures/sync` changes.
- Replace `EventLog.subscribe()`; do not keep both forms. The new method must not suspend.
- `EventCursor` does not change: it reports, and the client decides. `.epochChanged` handling does not change.
- A gap still requires a fresh snapshot (roadmap spec, line 308). There is no replay, second buffer or buffer bound. Once D-439 is merged, `heardForSnapshots` remembers rows heard while a snapshot is out. It delays no event. Leave it.
- A gap never sends `workspace.reconcile`. Wake still does.
- Only the repair holds events. Every other caller of `refreshSnapshot` still applies events while its request is out.
- Held events are applied in order. One at or before the snapshot's sequence changes none of the lists the snapshot gave (rows, connections, running turns; not on the phone), and does everything else it does. *Amended after review on pull request 555: the plan applied all of them in full, as the code and Task 4's `anEventTheSnapshotOvertookIsStillApplied` below still show; see D-441.*
- Do not add a counter here. Gap and repair reasons belong to F1.
- Tests use `FakeTransport`, `ScriptedTransport` and `TestClock`, assert counts and state, and never assert time. No test may depend on a real runtime.
- Run focused tests with `./Scripts/test-swift.sh --filter '...'`, one run at a time. Before each commit run `swift format lint --strict --recursive Sources Tests Apps Package.swift`.
- End each commit message with the session's `Co-Authored-By` line. Do not push from a task.
- Everything in A2 was traced, not reproduced. If a test marked "fails today" passes before the fix, stop and report it.

**Anchors, checked at `3dd6359d`.** The spec's line numbers for `SocketServer`, `EventLog`, `WorkspaceClient`, `WorkspaceModel`, `Router` and the named tests are right. Earlier steps will have moved them: find each place by its symbol. `EventGapTests` does not exist yet; `ScriptedTransport.lose(_:)` is not at `3dd6359d` either, and step 3 (F1) adds it. `ConversationCommands.swift` is in `Sources/AgentWorkspaceCLI/`.

## Review Focus

1. The connection is replaced (`reconnect()`) while a repair is held: the new connection's events show, and nothing from the old one is applied. (Task 4)
2. The owner signs out while a repair is held: no thread comes back once the hold ends. (Task 4)
3. The coordinator refuses the repair's snapshot: events go on during the wait, and the retry brings what was missed. (Tasks 3 and 4)
4. The Mac wakes: `workspace.reconcile` is still sent, now that a gap does not send it. (Task 3)
5. A recording crosses a gap, now that the client delivers the event after it: the recording is refused, not silently incomplete. (Task 2)

## Files

| File | Change |
|---|---|
| `Sources/Coordinator/EventLog.swift` | `EventSubscription`; `subscribe()` returns it |
| `Sources/Coordinator/SocketServer.swift` | `serve` subscribes before the hello |
| `Sources/Coordinator/HubSync/HubLink.swift`, `HubSync.swift` | take `.events` |
| `Sources/WorkspaceClient/WorkspaceClient.swift` | the gap rule; the coalesced desync stream |
| `Sources/WorkspaceUI/EventHold.swift` (new) | the hold: a gate one reader waits at |
| `Sources/WorkspaceUI/WorkspaceModel.swift` | early registration, `repairAfterGap`, the hold's use, the cursor rule |
| `Tests/CoordinatorTests/SocketServerHelloTests.swift` (new) | the hello and first event over a real socket |
| `Tests/WorkspaceUITests/EventGapTests.swift` (new) | the model's gaps and repairs |

`Scripts/ci_scope.py` needs no change: it matches these paths by prefix, and the new tests join existing suites' folders. Neither new suite needs a batch of its own in `Scripts/test-swift.sh`.

---

### Task 1: Subscribe and sequence in one actor turn

**Files:**
- Modify: `Sources/Coordinator/EventLog.swift` (`subscribe()`, line 40)
- Modify: `Sources/Coordinator/SocketServer.swift` (`serve`, lines 152-158)
- Modify: `Sources/Coordinator/HubSync/HubLink.swift:190`, `Sources/Coordinator/HubSync/HubSync.swift:377`
- Modify: `Tests/CoordinatorTests/HubPullTests.swift:137`, `Tests/CoordinatorTests/HubLinkRelayTests.swift:316, 378, 387, 389`
- Test: `Tests/CoordinatorTests/CoordinatorTests.swift` (`EventLogTests`), new `Tests/CoordinatorTests/SocketServerHelloTests.swift`

**Interfaces:**
- Consumes: nothing from earlier Order steps.
- Produces, in `EventLog.swift` (D-439 adds `position` to the same actor: if it is there already, keep it, and keep `publish` setting it before it yields; if it is not, do not add it):

```swift
public struct EventSubscription: Sendable {
  public let sequence: Int                       // the last event published before `events` began
  public let events: AsyncStream<EventEnvelope>  // begins at sequence + 1
}
public func subscribe() -> EventSubscription
```

- [ ] **Step 1: Write the failing `EventLogTests` case**

```swift
/// The sequence and the stream are one moment: nothing published between them can be missed.
@Test func aSubscriptionBeginsRightAfterItsSequence() async {
  let log = EventLog(epoch: "e")
  let event = AdapterEvent(kind: .sessionCreated, connectionId: "c", payload: ["nativeSessionId": "s"])
  let publishing = Task {
    while !Task.isCancelled {
      await log.publish(event)
      await Task.yield()
    }
  }
  defer { publishing.cancel() }
  for _ in 0..<200 {
    let subscription = await log.subscribe()
    var events = subscription.events.makeAsyncIterator()
    #expect(await events.next()?.sequence == subscription.sequence + 1)
  }
}
```

- [ ] **Step 2: Write the socket test**

`SocketServerHelloTests` is `@Suite(.serialized, .timeLimit(.minutes(2)))`. Copy `directory()` from `SocketServerShutdownTests`, which is private there (a short path, since a socket's is limited to 104 bytes).

```swift
@Test func theFirstEventFollowsTheHello() async throws {
  let root = try directory()
  defer { try? FileManager.default.removeItem(at: root) }
  let log = EventLog()
  let server = try await SocketServer.start(
    socketPath: root.appendingPathComponent("s").path, eventLog: log,
    plainDispatch: { _ in ResponseEnvelope.success("unexpected", result: .object([:])) },
    lifecycleObserver: nil)
  let event = AdapterEvent(kind: .sessionCreated, connectionId: "c", payload: ["nativeSessionId": "s"])
  let publishing = Task {
    while !Task.isCancelled {
      await log.publish(event)
      await Task.yield()
    }
  }
  defer { publishing.cancel() }  // also when a connect throws, or it would spin for the rest of the run
  for _ in 0..<50 {
    let peer = try await UnixSocketTransport.connect(path: server.socketPath)
    var lines = peer.incoming.makeAsyncIterator()
    let first = await lines.next().flatMap(ServerEnvelope.decode)
    let second = await lines.next().flatMap(ServerEnvelope.decode)
    if case .hello(let hello)? = first, case .event(let next)? = second {
      #expect(next.sequence == hello.sequence + 1)
    } else {
      Issue.record("expected a hello and then an event")
    }
    await peer.close()
  }
  await server.close()
}
```

- [ ] **Step 3: Run them**

Run: `./Scripts/test-swift.sh --filter 'EventLogTests|SocketServerHelloTests'`
Expected: does not compile (`AsyncStream` has no `events` or `sequence`). To see the socket fault itself, comment out the first test and run the second alone. It is a race, so note which way it went in the commit message; a pass there proves nothing and does not block.

- [ ] **Step 4: Implement `EventSubscription` and `subscribe() -> EventSubscription`**

Read `sequence` and register the continuation in the one call, with no `await` in it. Keep `onTermination`. In `serve`, make `let subscription = await eventLog.subscribe()` the first statement of the `executeThenClose` body. Build the hello from `subscription.sequence`, write it, then start the task group over `subscription.events`. The two hub callers and the five test lines take `.events`.

- [ ] **Step 5: Run the tests and the guards**

Run: `./Scripts/test-swift.sh --filter 'EventLogTests|SocketServerHelloTests|SocketServerShutdownTests|HubPullTests|HubLinkRelayTests|HubSyncTests'`
Expected: PASS.

- [ ] **Step 6: Lint and commit** as `Subscribe a viewer and read its sequence in one step`.

---

### Task 2: A gap moves the client on, and signals become one

**Files:**
- Modify: `Sources/WorkspaceClient/WorkspaceClient.swift` (`handle(line:)`, line 232; `desync()`, line 175; the comments on `events()` and `desync()`)
- Test: `Tests/WorkspaceClientTests/ClientTests.swift`, `Tests/WorkspaceClientTests/RecordingSessionTests.swift` (`RecordingLifecycleTests`)

**Interfaces:**
- Consumes: from F1, the counting into `faults` (`ClientFaults`: `gaps`, `eventsMissed`, `epochChanges`) in `handle(line:)`. Keep that code first in its case, **before** the signal and before the cursor moves, or the gap is not counted.
- Produces: `events()` delivers the event that revealed a gap; `desync()` holds at most one signal nobody has taken. Both signatures are unchanged.

- [ ] **Step 1: Write the failing client tests**, beside `deliversOrderedEventsAndSignalsDesyncOnGap`

```swift
/// Sends `sequences`, ends the transport, and gives what each stream held.
private func streams(sending sequences: [Int]) async throws -> (events: [Int], desyncs: [DesyncReason]) {
  let transport = FakeTransport()
  let client = WorkspaceClient(transport: transport)
  try transport.receive(.hello(hello))
  _ = try await client.ready()
  let events = await client.events()
  let desync = await client.desync()
  let event = AdapterEvent.connectionChanged(
    connectionId: "c", status: .ready, authStatus: .unknown, transport: .connected)
  for sequence in sequences {
    try transport.receive(.event(EventEnvelope(epoch: "e1", sequence: sequence, event: event)))
  }
  // Not `client.close()`, which can end the streams before the lines are read.
  await transport.close()
  var seen: [Int] = []
  for await envelope in events { seen.append(envelope.sequence) }
  var reasons: [DesyncReason] = []
  for await reason in desync { reasons.append(reason) }
  return (seen, reasons)
}

@Test func eventsAfterAGapAreDelivered() async throws {
  let got = try await streams(sending: [1, 3, 4, 5])
  #expect(got.events == [1, 3, 4, 5])
  #expect(got.desyncs == [.gap])
}

@Test func signalsNobodyHasTakenBecomeOne() async throws {
  let got = try await streams(sending: [1, 3, 5, 7])
  #expect(got.events == [1, 3, 5, 7])
  #expect(got.desyncs == [.gap])
}
```

- [ ] **Step 2: Write the recording guard** in `RecordingLifecycleTests`. It passes today and must keep passing.

```swift
/// The client delivers the event after a gap; a recording with a hole in it is still refused.
@Test func aGapEndsTheRecording() async throws {
  let (transport, client) = try await makeClient()
  let session = RecordingSession(client: client, threadId: "thread")
  let starting = Task { try await session.start() }
  try await prepare(transport)
  try await starting.value
  try transport.receive(
    .event(
      EventEnvelope(
        epoch: "epoch", sequence: 2, event: AdapterEvent(kind: .environmentChanged, connectionId: ""))))
  for _ in 0..<100 where await session.failure == nil {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(await session.failure == .gap)
  await #expect(throws: RecordingFailure.gap) { _ = try await session.finish() }
  await client.close()
}
```

- [ ] **Step 3: Run them**

Run: `./Scripts/test-swift.sh --filter 'WorkspaceClientTests'` (the module's name, so every client suite runs)
Expected: `eventsAfterAGapAreDelivered` FAILS with events `[1]` and three signals; `signalsNobodyHasTakenBecomeOne` FAILS with events `[1]` and three signals; the rest pass.

- [ ] **Step 4: Implement**

In `handle(line:)` on `.gap`, after F1's counting and in this order: yield `.gap` to the desync streams, `cursor.reset(epoch: event.epoch, sequence: event.sequence)`, yield the event to the event streams. In `desync()`, create the stream with `bufferingPolicy: .bufferingNewest(1)`. Correct the two doc comments: a gap is signalled and its event delivered; signals nobody has taken become one.

- [ ] **Step 5: Run the client suites**

Run: `./Scripts/test-swift.sh --filter 'WorkspaceClientTests'`
Expected: PASS, including `aSnapshotOlderThanDeliveredEventsKeepsTheCursor` and F1's `aHoleIsCountedOnce` and `aHoleAfterTheCursorMovedIsAnotherGap`, unchanged.

- [ ] **Step 6: Lint and commit** as `Go on past a gap in the event stream`.

---

### Task 3: One repair, registered early and tried again

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`connect()`, line 937, whose `client.events()` is at 959; `observe`, line 2618; `reconcileAfter`'s comment, line 2382)
- Modify: `Tests/WorkspaceUITests/AttentionModelTests.swift` (the comment on F1's `aGapNobodyHeardIsStillCounted`)
- Test: new `Tests/WorkspaceUITests/EventGapTests.swift`

**Interfaces:**
- Consumes: Task 2's `desync()`. From F1, `ScriptedTransport.lose(_ count: Int = 1)`, which raises `sequence` and sends nothing, and `inUse.repairTaken()`: it stays the first line of the desync loop, once per signal taken, before `repairAfterGap` and never inside its retry. F1's other calls in `observe` and `refreshSnapshot` stay.
- Consumes: `WorkspaceModel.reconnectDelays`, `clock`, `showsStore`, `briefFailures`, `refreshBriefs()` as they are.
- Produces:
  - `private func observe(_ client: WorkspaceClient, events: AsyncStream<EventEnvelope>, desync: AsyncStream<DesyncReason>, covered: (epoch: String, sequence: Int)) async` (A3 edits this next). Its loop calls `apply(envelope.event)` today and `apply(envelope.event, at: envelope.sequence)` once D-439 is merged; whichever lands second keeps `at:`.
  - `private func repairAfterGap(_ client: WorkspaceClient) async` (Task 4 adds a parameter)
  - A repair now shows in `ScriptedTransport.recorded` as `events.snapshot`, no longer as `workspace.reconcile`.

- [ ] **Step 1: Check that `ScriptedTransport.lose(_ count: Int = 1)` is there** (`grep -n 'func lose' Tests/WorkspaceUITests/AttentionModelTests.swift`, one match). F1 added it; do not add a second.

- [ ] **Step 2: Write the fixture and failing tests** in `EventGapTests.swift`

```swift
private func thread(_ id: String, _ title: String) -> ConversationThread {
  ConversationThread(
    id: id, connectionId: "c1", nativeThreadId: "n-\(id)", title: title,
    createdAt: "2026-12-31T10:00:00Z", updatedAt: "2026-12-31T10:00:00Z")
}

private func snapshot(
  at sequence: Int, _ threads: [ConversationThread], active: [Turn] = [], connections: [Connection] = []
) throws -> ScriptedTransport.Reply {
  .result(
    try JSONValue(
      encoding: EventsSnapshot.Result(
        epoch: "scripted-epoch", sequence: sequence, connections: connections, threads: threads,
        activeTurns: active)))
}

/// A connected model whose store holds `t1`, with one snapshot asked for so far.
@MainActor private func connected(
  _ transport: ScriptedTransport, clock: TestClock = TestClock()
) async throws -> WorkspaceModel {
  transport.set(threads: [thread("t1", "start")])
  let model = WorkspaceModel(transportProvider: { transport })
  model.clock = clock
  model.connect()
  try #require(await model.settledLink() == .ready)
  return model
}

@MainActor private func title(_ model: WorkspaceModel, _ id: String = "t1") -> String? {
  model.threads.first { $0.id == id }?.title
}

/// A hole in the event stream: one fresh snapshot, and live events go on. (A `usage.read` is the last
/// thing a refresh asks for, so its count says how many refreshes have run to their end.)
@Suite(.serialized, .timeLimit(.minutes(5))) @MainActor struct EventGapTests {
  @Test func aGapBeforeTheFirstSnapshotIsRepaired() async throws {
    let transport = ScriptedTransport()
    transport.set(threads: [thread("t1", "stored")])
    transport.script(.eventsSnapshot, [.hold])
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try await waitUntil("connect asks") { transport.heldCount(.eventsSnapshot) == 1 }
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "stored")))
    transport.release(.eventsSnapshot, with: try snapshot(at: 0, [thread("t1", "old")]))
    try #require(await model.settledLink() == .ready)
    try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
    #expect(transport.calls(.eventsSnapshot).count == 2)
    #expect(title(model) == "stored")
    await model.disconnect()
  }

  @Test func gapsDuringARepairMakeOneMore() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(transport)
    transport.script(.eventsSnapshot, [.hold])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))
    try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
    for title in ["two", "three"] {
      transport.lose()
      transport.emit(try .threadUpdated(thread("t1", title)))
    }
    transport.set(threads: [thread("t1", "three")])
    transport.release(.eventsSnapshot, with: try snapshot(at: 2, [thread("t1", "one")]))
    try await waitUntil("both repairs ran") { transport.calls(.usageRead).count >= 3 }
    transport.emit(try .threadUpdated(thread("t1", "after")))
    try await waitUntil("events go on") { title(model) == "after" }
    #expect(transport.calls(.eventsSnapshot).count == 3)
    await model.disconnect()
  }

  @Test func aRepairThatFailsIsTriedAgain() async throws {
    let transport = ScriptedTransport()
    let clock = TestClock()
    let model = try await connected(transport, clock: clock)
    try #require(clock.sleepingCount == 0)
    transport.script(
      .eventsSnapshot,
      [
        .failure(WorkspaceError(.endpointUnavailable, "busy")),
        .failure(WorkspaceError(.endpointUnavailable, "busy")),
      ])
    transport.lose()
    transport.emit(try .threadUpdated(thread("t1", "one")))
    try await waitUntil("the first retry waits") { clock.sleepingCount == 1 }
    // Nothing is held while it waits.
    transport.emit(try .threadUpdated(thread("t1", "meanwhile")))
    try await waitUntil("events go on") { title(model) == "meanwhile" }
    #expect(transport.calls(.eventsSnapshot).count == 2)
    clock.advance(by: WorkspaceModel.reconnectDelays[0])
    try await waitUntil("the second retry waits") {
      transport.calls(.eventsSnapshot).count == 3 && clock.sleepingCount == 1
    }
    transport.set(threads: [thread("t1", "meanwhile"), thread("t2", "missed")])
    clock.advance(by: WorkspaceModel.reconnectDelays[1])
    try await waitUntil("repaired") { title(model, "t2") == "missed" }
    #expect(transport.calls(.eventsSnapshot).count == 4)
    #expect(clock.sleepingCount == 0)
    await model.disconnect()
  }

  @Test func aGapAsksForNoReconcile() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(transport)
    // Two gaps, one after the other: the second repair starts only when the first has sent all it sends.
    for (repairs, title) in [(1, "one"), (2, "two")] {
      transport.lose()
      transport.emit(try .threadUpdated(thread("t1", title)))
      try await waitUntil("repair \(repairs)") { transport.calls(.eventsSnapshot).count == 1 + repairs }
    }
    #expect(transport.calls(.workspaceReconcile).isEmpty)
    await model.disconnect()
  }

  /// A guard: wake keeps what a gap no longer does (D-034).
  @Test func aWakeStillReconciles() async throws {
    let transport = ScriptedTransport()
    let model = try await connected(transport)
    await model.reconcileAfter("wake")
    #expect(transport.calls(.workspaceReconcile).map { $0["reason"] } == ["wake"])
    await model.disconnect()
  }
}
```

- [ ] **Step 3: Run them**

Run: `./Scripts/test-swift.sh --filter EventGapTests`
Expected: three FAIL. `aGapBeforeTheFirstSnapshotIsRepaired` times out on "the repair ran" (nobody was registered), `aRepairThatFailsIsTriedAgain` on "the first retry waits" (nothing sleeps on the clock), and `aGapAsksForNoReconcile` records a `workspace.reconcile`. A failed wait takes 60 seconds. Two pass and are guards: `aWakeStillReconciles`, and `gapsDuringARepairMakeOneMore`, which Task 2 already mended (four snapshots before it, three after).

- [ ] **Step 4: Implement**

  - `connect()`: `let desync = await client.desync()` directly after `client.events()`, passed to `observe`, which no longer calls `desync()`.
  - `observe`'s desync loop awaits `repairAfterGap(client)` for each signal, so signals during a repair wait in the stream's one place.
  - `repairAfterGap` runs one loop:
    1. Return unless `!Task.isCancelled`, `self.client === client` and `showsStore`.
    2. Clear `briefFailures` and `try await refreshSnapshot()`. On success call `refreshBriefs()` and return. `refreshSnapshot` already rereads the open thread. Any return without an error is success: today that is a full refresh, and once D-439 is merged `refreshSnapshot` may also return early because a later snapshot was already shown.
    3. If it threw, `try await clock.sleep(for: reconnectDelays[min(attempt, reconnectDelays.count - 1)])` on the model's `clock`, return if the sleep is cancelled, raise `attempt`, and start again at 1.

    `attempt` starts at 0 for each signal.
  - `reconcileAfter`: its comment names the wake only. Its body does not change.
  - The comment on `aGapNobodyHeardIsStillCounted` in F1's `InUseCountTests` says nobody hears that gap: say that it is now heard and repaired, and still counted once. Its assertions do not change.

- [ ] **Step 5: Move tests that counted repairs as reconciles**

Run: `grep -rn 'workspaceReconcile' Tests/WorkspaceUITests`. At `3dd6359d` nothing matched. B1 may have added a count of repairs by `workspace.reconcile`: count `events.snapshot` there instead.

- [ ] **Step 6: Run the tests and the guards**

Run: `./Scripts/test-swift.sh --filter 'EventGapTests|LinkReconnectTests|HostPresenceTests|OwnSendTests|AttentionModelTests|InUseCountTests'`
Expected: PASS.

- [ ] **Step 7: Lint and commit** as `Repair a gap with one snapshot, and try again if it fails`.

---

### Task 4: Hold events while the repair's snapshot is out

**D-439 (pull request 554) must be on main, and in this branch, before this task starts.** If `WorkspaceModel` has no `heardForSnapshots`, stop.

**Files:**
- Create: `Sources/WorkspaceUI/EventHold.swift`
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`refreshSnapshot`, lines 1212-1292; `connect()`; `observe`; `repairAfterGap`)
- Modify: `Tests/WorkspaceUITests/LinkReconnectTests.swift` (`TransportQueue` is no longer private)
- Test: `Tests/WorkspaceUITests/EventGapTests.swift`, `Tests/WorkspaceUITests/SignInTests.swift` (beside `readsSentForTheOldAccountAreDropped`, line 318)

**Interfaces:**
- Consumes: Task 3's `observe`, `repairAfterGap` and `lose(_:)`, and `EventGapTests`' `thread`, `snapshot`, `connected` and `title`.
- Produces (A3's builder meets all three in `observe`):

```swift
/// Keeps one reader of an event stream waiting; the events stay where they are. One per `observe`.
@MainActor final class EventHold {
  private(set) var isHeld: Bool
  func hold()             // does nothing when already held
  func release()          // does nothing when not held
  func wait() async       // returns when nothing is held, or when the waiting task is cancelled
}
```

  - `public func refreshSnapshot(settingsFirst: Bool = false, listsIn: () -> Void = {}) async throws`: `listsIn` is called once the snapshot's lists and presence are applied, before `server.list` is awaited.
  - `private func repairAfterGap(_ client: WorkspaceClient, hold: EventHold) async`
  - The cursor rule: on a ready link a snapshot of the cursor's own epoch does not move the cursor.

- [ ] **Step 1: Write the failing tests**: the two helpers at file scope in `EventGapTests.swift`, the tests in its suite

```swift
private func turn(_ status: TurnStatus) -> Turn {
  Turn(
    id: "u1", threadId: "t1", operationId: "op-u1", status: status, submission: .acknowledged,
    outcome: status == .terminal ? .completed : nil, createdAt: "2026-12-31T10:00:00Z",
    updatedAt: "2026-12-31T10:00:00Z")
}

private func turnEvent(_ kind: EventKind, _ status: TurnStatus) throws -> AdapterEvent {
  AdapterEvent(
    kind: kind, connectionId: "c1", threadId: "t1", turnId: "u1",
    payload: ["turn": try JSONValue(encoding: turn(status))])
}

@Test func aGapWhileEventsKeepComingIsRepairedOnce() async throws {
  let transport = ScriptedTransport()
  let model = try await connected(transport)
  transport.script(.eventsSnapshot, [.hold])
  transport.lose()
  transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
  try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
  transport.emit(try .threadUpdated(thread("t1", "two")))  // 3
  transport.release(
    .eventsSnapshot, with: try snapshot(at: 2, [thread("t1", "one"), thread("t2", "missed")]))
  try await waitUntil("repaired") { title(model, "t2") == "missed" && title(model) == "two" }
  try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
  transport.emit(try .threadUpdated(thread("t1", "three")))
  try await waitUntil("events go on") { title(model) == "three" }
  #expect(transport.calls(.eventsSnapshot).count == 2)
  await model.disconnect()
}

@Test func aTurnsEndDuringTheRepairStands() async throws {
  let transport = ScriptedTransport()
  transport.script(.eventsSnapshot, [try snapshot(at: 0, [thread("t1", "start")], active: [turn(.running)])])
  let model = try await connected(transport)
  try #require(model.activeTurns["t1"]?.id == "u1")
  transport.script(.eventsSnapshot, [.hold])
  transport.lose()
  transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
  try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
  transport.emit(try turnEvent(.turnFinished, .terminal))  // 3
  transport.release(
    .eventsSnapshot, with: try snapshot(at: 2, [thread("t1", "one")], active: [turn(.running)]))
  try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
  transport.emit(try .threadUpdated(thread("t1", "after")))
  try await waitUntil("events go on") { title(model) == "after" }
  #expect(model.activeTurns["t1"] == nil)
  await model.disconnect()
}

/// The coordinator writes answers and events from two tasks, so an answer can overtake events its
/// snapshot already counts. The cursor follows the stream, never the snapshot.
@Test func anEventTheSnapshotOvertookIsStillApplied() async throws {
  let transport = ScriptedTransport()
  let model = try await connected(transport)
  transport.script(.eventsSnapshot, [.hold])
  transport.lose()
  transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
  try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
  transport.emit(try turnEvent(.turnStateChanged, .running))  // 3
  transport.release(.eventsSnapshot, with: try snapshot(at: 4, [thread("t1", "one")]))
  try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
  try await waitUntil("the held event") { model.activeTurns["t1"]?.id == "u1" }
  transport.emit(try turnEvent(.turnFinished, .terminal))  // 4
  try await waitUntil("the turn ends") { model.activeTurns["t1"] == nil }
  await model.disconnect()
}

/// A repair held on a connection that was replaced holds nothing on the new one.
@Test func aNewConnectionDoesNotWaitForTheOldRepair() async throws {
  let first = ScriptedTransport()
  let second = ScriptedTransport()
  second.set(threads: [thread("t1", "second")])
  let transports = TransportQueue([first, second])
  first.set(threads: [thread("t1", "first")])
  let model = WorkspaceModel(transportProvider: { try transports.next() })
  model.connect()
  try #require(await model.settledLink() == .ready)
  first.script(.eventsSnapshot, [.hold])
  first.lose()
  first.emit(try .threadUpdated(thread("t1", "one")))
  try await waitUntil("the repair asks") { first.heldCount(.eventsSnapshot) == 1 }
  first.emit(try .threadUpdated(thread("t9", "from the old connection")))
  model.reconnect()
  try #require(await model.settledLink() == .ready)
  second.emit(try .threadUpdated(thread("t1", "live")))
  try await waitUntil("the new events show") { title(model) == "live" }
  #expect(model.threads.map(\.id) == ["t1"])
  #expect(second.calls(.eventsSnapshot).count == 1)
  await model.disconnect()
}

@Test func aCancelledWaitReturns() async {
  let hold = EventHold()
  hold.hold()
  let waiting = Task { await hold.wait() }
  await Task.yield()  // so that it is waiting, not only about to
  waiting.cancel()
  await waiting.value
  #expect(hold.isHeld)
}

/// A snapshot assigns the connections outright, so only the hold keeps what was heard of one.
@Test func aConnectionHeardDuringTheRepairStands() async throws {
  let ready = Connection(id: "c1", kind: .codex, label: "Codex", target: "", status: .ready)
  let transport = ScriptedTransport()
  transport.set(connections: [ready])
  let model = try await connected(transport)
  transport.script(.eventsSnapshot, [.hold])
  transport.lose()
  transport.emit(try .threadUpdated(thread("t1", "one")))  // 2
  try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
  transport.emit(
    .connectionChanged(
      connectionId: "c1", status: .offline, authStatus: .unknown, transport: .disconnected))  // 3
  transport.release(
    .eventsSnapshot, with: try snapshot(at: 2, [thread("t1", "one")], connections: [ready]))
  try await waitUntil("the repair ran") { transport.calls(.usageRead).count == 2 }
  transport.emit(try .threadUpdated(thread("t1", "after")))
  try await waitUntil("events go on") { title(model) == "after" }
  #expect(model.connections.first?.status == .offline)
  await model.disconnect()
}
```

`TransportQueue` is in `LinkReconnectTests.swift`, private to that file: drop `private` there and use it here.

`aConnectionHeardDuringTheRepairStands` was added for D-439 and has not been compiled: if it does not build, mend it and keep what it checks.

And in `SignInTests`:

```swift
@Test func signingOutDuringAHeldRepairLeavesNoThreads() async throws {
  let transport = ScriptedTransport()
  let old = thread("t1", environment: "p1")
  transport.set(threads: [old])
  let model = try await connected(signedIn, transport: transport)
  transport.script(.eventsSnapshot, [.hold])
  transport.lose()
  transport.emit(try .threadUpdated(old))
  try await waitUntil("the repair asks") { transport.heldCount(.eventsSnapshot) == 1 }
  transport.emit(try .accountChanged(signedOut))
  #expect(
    transport.release(
      .eventsSnapshot,
      with: .result(
        try JSONValue(
          encoding: EventsSnapshot.Result(
            epoch: "scripted-epoch", sequence: 2, connections: [], threads: [old])))))
  try await waitUntil("sign-in") { model.rootScreen == .signIn }
  #expect(model.threads.isEmpty)
  #expect(transport.calls(.eventsSnapshot).count == 2)
}
```

- [ ] **Step 2: Run them**

Run: `./Scripts/test-swift.sh --filter 'EventGapTests|SignInTests'`
Expected: does not compile without `EventHold`. Add the type with empty methods (`isHeld` false) and run again. A failed wait takes 60 seconds. `aConnectionHeardDuringTheRepairStands` FAILS (the snapshot puts "ready" back), `anEventTheSnapshotOvertookIsStillApplied` FAILS at "the held event" (the snapshot clears the running turn), and `aCancelledWaitReturns` FAILS (`isHeld` is false). `aGapWhileEventsKeepComingIsRepairedOnce` and `aTurnsEndDuringTheRepairStands` are guards and pass: D-439 already puts heard rows and turns over a late snapshot. The sign-out and new-connection tests are guards and pass. After Step 4's hold but before its cursor rule, `anEventTheSnapshotOvertookIsStillApplied` must still fail, now at "the turn ends" (the reset to 4 drops event 4): run it once there.

- [ ] **Step 3: Implement `EventHold`**

`hold()` makes an `AsyncStream<Void>` that never yields, `release()` finishes it, and `wait()` reads the current one to its end, again while `isHeld` and the task is not cancelled. Ending on cancellation is what an `AsyncStream` read does, so no continuation is kept by hand.

- [ ] **Step 4: Wire it**

  - `observe` makes one `EventHold` for its client. For each envelope, first `await hold.wait()`, then leave the loop if `Task.isCancelled` or `self.client !== client`, then the `covered` check and `apply(envelope.event, at: envelope.sequence)`, with no `await` between the wait and `apply`.
  - `repairAfterGap` calls `hold.hold()` before `refreshSnapshot`, passes `listsIn: { hold.release() }`, and releases as each attempt ends, by `defer`, so an early return, an error and the retry's wait all release it.
  - `refreshSnapshot` calls `listsIn()` between applying presence and asking for `server.list`.
  - `refreshSnapshot`'s generation guard right after the snapshot's answer also returns when `self.client !== client` (ahead of F1's `snapshotAnswered`, so a dropped answer is not counted): an old connection's answer must not replace the new one's lists. It goes after `beginSnapshot()` and its `defer`. In `connect()`, where `self.client = client` is set, also set `heardForSnapshots = []`: numbers of the old stream say nothing of the new one.
  - `refreshSnapshot` calls `client.resetCursor` only while `link != .ready` or when the snapshot's epoch differs from `client.currentCursor.epoch`. Leave `snapshotPosition` where D-439 sets it, before the lists, and leave the early return above it.
  - Say in `refreshSnapshot`'s comment that only the repair holds events.

- [ ] **Step 5: Run the tests and the guards**

Run: `./Scripts/test-swift.sh --filter 'EventGapTests|SignInTests|LinkReconnectTests|HostPresenceTests|AttentionModelTests|InUseCountTests|ThreadOpenRequestTests|SidebarModelTests|MirrorModelTests'`
Expected: PASS. `aSnapshotDoesNotUndoLaterPresence` and `aRepairThatFailsIsTriedAgain` matter most: the first shows that a plain refresh holds nothing, the second that a failed one lets go.

- [ ] **Step 6: Lint and commit** as `Hold live events while a repair's snapshot is out`.

---

### Task 5: Records, whole suite and pull request

**D-439 (pull request 554) must be on main first**, as for Task 4: the known limits below count on it.

**Files:**
- Create: `docs/decisions/D-NNN-event-gaps-and-repairs.md`, `docs/verification/YYYY-MM-DD-event-gaps-and-repairs.md` (the day it is run)
- Modify: `AGENTS.md` (Layout), `docs/milestones.md`

**Interfaces:**
- Consumes: everything above.
- Produces: the decision A3's own record refers to.

- [ ] **Step 1: Run the whole ordinary suite and both app builds**

Run: `./Scripts/test-swift.sh`, then `./Scripts/generate-project.sh` and the two `xcodebuild build` commands in AGENTS.md.
Expected: PASS and two builds. The iOS build matters: the client and model are shared.

- [ ] **Step 2: Write the decision.** Take the number with `Scripts/docs-index.sh --next` when the pull request opens. It says:
  - **Extends D-080:** desync is registered before the first snapshot, as events are; a gap signals once, moves the client on and delivers its event; a snapshot on a ready link leaves the cursor alone.
  - **Amends D-269:** a gap no longer runs `reconcileAll`, because it no longer sends `workspace.reconcile`.
  - **D-034 is untouched:** wake still reconciles.
  - Why there is no buffer and no replay gate (the spec's four reasons).
  - Known limits:
    - Text lost in a gap leaves a hole in the streaming reply until `message.completed`.
    - An `events.snapshot` asked for outside the repair no longer undoes newer rows or turns (D-439). It can still put back an old connection status. The repair does not, since it holds events. `snapshotsOvertaken` still counts every snapshot an event overtook, harmful or not.
    - An item event that arrives after a read already covering it is A3's.
    - While connecting, the first snapshot's reset can still mark an event on its way as a duplicate. The snapshot covers its rows.
    - `agent-workspace send` now goes on past a gap without a word, where it used to stop printing.
    - If the coordinator does not answer, events wait for up to the 15-second request timeout.

- [ ] **Step 3: Write the gate record:** which tests failed before each fix and how, what was run, and that no gap has been counted in real use.

- [ ] **Step 4: Update AGENTS.md's Layout** with one bullet: `EventLog.subscribe()` gives the sequence and stream of one moment; `WorkspaceClient` goes on past a gap; `WorkspaceModel.repairAfterGap` is the only repair and the only user of `EventHold`; a wake goes through `reconcileAfter`. Add a line at the end of `docs/milestones.md`'s "M8c: relay" section (D-080's) marked `implemented` and `fixture-tested`, not live-tested.

- [ ] **Step 5: Check and commit**

Run: `Scripts/docs-index.sh --check` and `swift format lint --strict --recursive Sources Tests Apps Package.swift`
Expected: both exit 0. Commit as `Record how event gaps are repaired`.
