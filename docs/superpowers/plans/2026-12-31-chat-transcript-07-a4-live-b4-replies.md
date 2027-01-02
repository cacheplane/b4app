# Live B4 Replies (Order step 7, A4 first item) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

Amended 2027-01-01 for D-430 and what landed since; Task 4 dropped at the owner's word.

**Goal:** A healthy B4 reply no longer says "Partial reply." while it grows, on the Mac and the iPhone.

**Architecture:** The coordinator already knows whether a message's record is open in the running turn, so it writes `payload.live = true` beside `partial`. One property on `DisplayItem` reads it and `TranscriptRow.note` stays silent for a live partial reply. The flag is stored and synced, so it is taken back when the observer ends for good and at start-up. A run with no local turn needs nothing more: since D-430 its observer rereads the thread when the Run's stream ends and every 30 seconds.

**Tech Stack:** Swift 6 (Swift Testing), PostgreSQL through `WorkspaceStorage`, SwiftUI; the Rust hub's test suite is run, its code is not changed.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`, "A.4 No "Partial reply." while the run is live (now)", plus its head through "Calls made".

**Branch and dependencies:** One branch, one pull request. It depends on no earlier Order step and can merge in any order. D.13 (the paced reveal) is **not** in this plan; it waits on the owner and will need this plan's flag and step 6 (A3).

## Global Constraints

- Payload key, exactly: `live`, a JSON `true`; absent otherwise, never `false`. No migration, no new column.
- `payload.partial` keeps its meaning (record `open` or `interrupted`): `DenseTranscript.replies(in:orLast:)` reads it to keep an unfinished reply out of the fold.
- Live means: the record is `open`, its `turnID` is `recovery.turn.turnID`, and that turn's state is `running` or `waiting`. Never reuse `runningSegment` (nil while an approval is pending) and never infer it from a local turn or a null `turnId`.
- Words, verbatim: "Partial reply.", "External effects are uncertain.", "Partial reply. External effects are uncertain."
- `WorkspaceProtocol` stays Foundation-only. `WorkspaceUI` reads the flag only through the `DisplayItem` property. Only `WorkspaceStorage` runs SQL.
- Tests use fixture peers. No wall-clock assertion; a wait has a deadline only so that a failure ends.
- `Tests/Fixtures/sync/agent-protocol.json` is read by three suites, two Swift and one Rust. Run all three when it changes.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Commits end with the attribution trailer the session gives. Do not push until the last task.
- `Scripts/ci_scope.py` needs no change: it already maps `Tests/Fixtures/` and no suite gains an input. `Scripts/tests` is not touched.
- If another session holds the Mac, leave out the local Swift and hub runs and let CI be the first build. Do not weaken a test to save a run. The verification record then says that nothing was built or run locally and that no test was seen to fail before its change, and it gives the CI run and commit.

## Review Focus

1. The turn is stopped, timed out or failed but the record still says `open`: the note shows. (Task 1, the pure rule's test)
2. A new turn runs while an earlier turn's record was left `open`: the earlier reply is not live. (Task 1, the pure rule's test)
3. A Codex or Claude item whose raw payload happens to hold a `live` field: not a live reply. (Task 1, the property's test)
4. The end of an observer makes the open thread's client read again, which opens a new observer. If that one is refused its first read, there is nothing to take back and nothing is published, so the clear starts no loop of its own. (Task 3)
5. The Mac quits mid-reply and the owner opens the thread again while the run still lives: the flag goes at start-up and comes back with the first image. (Task 3)

## What the code says where the spec is brief

Read at `3dd6359d` and again at `d727690d`, after D-430, D-436 to D-441 and D-444. The spec's line numbers are from the first; find places by name. Points that shaped the tasks:

- Since D-430 the real client is a `ProtocolRunTransport`: `observeStagedProtocolThread` hands it to `observeRuns` (`Sources/Coordinator/ProtocolRunObserver.swift`) and never reaches `peer.observe`, which only fixture peers use. `observeRuns` rereads the thread when the Run's stream ends and every 30 seconds, local turn or not, so the spec's third case ("a run with no local turn is never rechecked") no longer holds. `refreshQuietTurns` stays as it is. Both paths return or throw inside the same observer task, so one clear covers both.
- Ruled: the spec's third case is not built (Task 4). A run started elsewhere whose end goes unannounced is found within about 30 seconds, not 4.
- `RecoveryPeer`'s "recover" thread (`ProtocolPermissionTests.seed`, line 502) has no local turn and a `waiting` turn, so the fixture comparison in `seed` is already the spec's "open record on a thread with no local turn". A second one is not needed; Task 1 asserts there are no turns.
- `installProtocolRecovery` deletes the protocol rows an authorized image no longer shows, so a new generation leaves no old live row behind.
- `refreshQuietTurns` runs in its own `Task`. It must be cancelled before the flag is taken back: a reread waiting on `agent(id:)` does not check the observer again before it installs, but it does check cancellation.
- `threadRead` opens an observer only when `protocolConversations` holds none, and the model rereads the open thread on `thread.updated`. Hence Review Focus 4. A server that serves the thread but keeps refusing or dropping the running Run's stream already makes an open client reread for as long as the run lasts, because `recoverProtocolImage` publishes each image before the observer follows the run. The flag adds to each round one event and two synced writes of the reply's row (set, then taken back), so the note comes and goes. This plan does not fix the loop; Task 5 records it.
- `LocalServerService.events()` hands every caller the one shared stream, and cancelling a reader ends it. A second `SessionService` that calls `start()` in a test therefore gets a context without `servers`.
- Start-up publishes nothing: `AccountScope` calls `start()` before its hub starts and before a client can read the scope, and the phone hears through the synced rows.

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceProtocol/LiveReply.swift` (new) | The key and the one reader |
| `Sources/Coordinator/ProtocolRecovery.swift` | The pure rule, and filling the presentation |
| `Sources/WorkspaceStorage/ProtocolProjection.swift` | Writing the key |
| `Sources/WorkspaceStorage/ProtocolRecovery.swift` | Taking it back (SQL) |
| `Sources/Coordinator/ProtocolConversation.swift` | When an observer's end takes it back |
| `Sources/Coordinator/SessionService.swift` | Taking it back at start-up |
| `Sources/WorkspaceUI/TranscriptView.swift` | The note rule |

---

### Task 1: The coordinator says a reply is live

**Files:**
- Create: `Sources/WorkspaceProtocol/LiveReply.swift`, `Tests/WorkspaceProtocolTests/LiveReplyTests.swift`
- Modify: `Sources/Coordinator/ProtocolRecovery.swift` (`:118`, `recoveryMessages` `:169-219`, beside `runningSegment` `:469`)
- Modify: `Sources/WorkspaceStorage/ProtocolProjection.swift` (`ProtocolProjectionPresentation` `:78-98`, `sameImage` `:626`, `savePresentation` `:678`)
- Modify: `Tests/Fixtures/sync/agent-protocol.json:65-68`
- Test: `Tests/CoordinatorTests/ProtocolPermissionTests.swift` (`showReply` `:73`, `verifyResumedReply` `:326`, `seed` `:502`), `Tests/WorkspaceMirrorTests/MirrorStoreTests.swift:229`, `Tests/CoordinatorTests/ProtocolRuntimeCheck.swift` (`waitForPartialReply` `:182`, `verifyReply` `:214`)

**Interfaces:**
- Consumes: nothing from earlier Order steps.
- Produces, for Tasks 2 and 3 and later for D.13:
  - `extension DisplayItem { public static let liveKey = "live"; public var isLiveReply: Bool { get } }`
  - `ProtocolProjectionPresentation.live: Bool`, an `init` parameter `live: Bool = false` after `partial`
  - `extension AgentProtocol.Activity { func isLive(in turn: AgentProtocol.TurnSummary?) -> Bool }`

- [ ] **Step 1: Write the failing property test**

```swift
import Testing
import WorkspaceProtocol

@Suite struct LiveReplyTests {
  private func item(_ id: String, _ payload: JSONValue) -> DisplayItem {
    DisplayItem(
      id: id, threadId: "thread", role: .assistant, type: "agentMessage", payload: payload, sequence: 1,
      provenance: .live)
  }

  @Test func onlyAProtocolItemThatSaysSoIsLive() {
    #expect(DisplayItem.liveKey == "live")
    #expect(item("protocol.v1.a", ["text": "a", "partial": true, "live": true]).isLiveReply)
    #expect(!item("protocol.v1.a", ["text": "a", "partial": true]).isLiveReply)
    #expect(!item("protocol.v1.a", ["text": "a", "live": false]).isLiveReply)
    // Another runtime's raw payload may use the word for something else.
    #expect(!item("item-1", ["text": "a", "live": true]).isLiveReply)
  }
}
```

- [ ] **Step 2: Write the failing coordinator tests in `ProtocolPermissionTests.swift`**

The pure rule, beside `pendingToolDoesNotImplyUncertainEffects`:

```swift
  @Test static func anOpenRecordIsLiveOnlyWhileItsOwnTurnGoesOn() async throws {
    let image = try await RecoveryPeer().fixture("recovery")
    guard case .array(let records) = image["activity"], let record = records.first,
      let summary = image["turn"]
    else { throw SessionService.recoveryRefusal }
    func live(_ state: String, turn: String?, sameTurn: Bool = true) throws -> Bool {
      var row = record
      row["state"] = .string(state)
      if !sameTurn { row["turnId"] = .string(UUID().uuidString.lowercased()) }
      let activity = try JSONDecoder().decode(AgentProtocol.Activity.self, from: JSONEncoder().encode(row))
      guard let turn else { return activity.isLive(in: nil) }
      var changed = summary
      changed["state"] = .string(turn)
      return activity.isLive(
        in: try JSONDecoder().decode(AgentProtocol.TurnSummary.self, from: JSONEncoder().encode(changed)))
    }
    #expect(try live("open", turn: "running"))
    #expect(try live("open", turn: "waiting"))
    for ended in ["completed", "stopped", "error", "timeout"] { #expect(try !live("open", turn: ended)) }
    for state in ["interrupted", "completed", "failed", "cancelled"] {
      #expect(try !live(state, turn: "running"))
    }
    #expect(try !live("open", turn: "running", sameTurn: false))
    // A page of older history names no turn.
    #expect(try !live("open", turn: nil))
  }
```

Give `RecoveryPeer.showReply` a parameter `state: String = "open"`, used for the draft record's `state` when `draft` is not nil (the run and turn stay running). Then in `verifyResumedReply`:

```swift
    // in the ["rea", "ready"] loop, beside the `partial` check:
      #expect(items.first?.payload["live"] == true)
    // after the ["rea", "other"] and `.stopping` checks, before showReply(nil):
    await peer.showReply("rea", checkpoint: "other", state: "interrupted")
    let interrupted = try #require(try await replies().first { $0.payload["text"] == "rea" })
    #expect(interrupted.payload["partial"] == true)
    #expect(interrupted.payload["live"] == nil)
    // after showReply(nil), beside the final `partial` check:
    #expect(final.first?.payload["live"] == nil)
```

In `seed`, before the fixture comparison: `#expect(try scope.database.turns(threadId: "recover").isEmpty)`.

- [ ] **Step 3: Change the shared fixture and the mirror's literal**

The `displayItems` payload in `agent-protocol.json` gains `"live": true` after `"partial": true`, in the file's one-key-a-line layout, and `MirrorStoreTests.swift:229` expects `["text": "partial 7", "partial": true, "live": true]`.

- [ ] **Step 4: Run the tests to see them fail**

Run: `./Scripts/test-swift.sh --filter 'LiveReplyTests|ProtocolPermissionTests|AccountManagerTests/(protocolApprovalResumesWithOneStreamingReply|stagedProtocolPermissionTestsRecoverAfterRestart)'`
Expected: does not compile, no `liveKey`, `isLiveReply` or `isLive(in:)`. Add the key and the two as stubs returning `false`, and run again: the first `isLiveReply` check, the two `live("open", ...)` checks, `live == true` in `verifyResumedReply` and `seed`'s fixture comparison fail. The checks that `live` is absent pass already; they guard Step 5.

- [ ] **Step 5: Implement**

- `LiveReply.swift`: `isLiveReply` is true for an id with the prefix `protocol.v1.` whose payload's `liveKey` is `true`. Its comment says who writes the key and that a missing key means "not known to be growing".
- `isLive(in:)` beside `runningSegment`, by the rule in Global Constraints, in an extension of its own: the file's `AgentProtocol.Activity` extension (`:533`) is private, and the test calls this. Its comment says why `runningSegment` will not do.
- `recoveryMessages` gains `turn: AgentProtocol.TurnSummary? = nil` and sets `live: fact?.isLive(in: turn) == true`. The call at `:118` passes `recovery?.turn`; the history call at `:298` passes nothing.
- `savePresentation` writes `content[DisplayItem.liveKey] = true` when `item.live`; `sameImage` compares `live`.
- In `ProtocolRuntimeCheck`, `waitForPartialReply` takes the partial text only from an item whose `isLiveReply` is true, and `verifyReply` also requires that no assistant item is live. CI compiles this check and does not run it.

- [ ] **Step 6: Run the Swift suites**

Run: `./Scripts/test-swift.sh --filter 'LiveReplyTests|ProtocolPermissionTests|MirrorStoreTests|AccountManagerTests'`
Expected: PASS.

- [ ] **Step 7: Run the hub's reader of the fixture**

Run: `(cd Hub && source <(./scripts/test-db.sh) && cargo test -p b4hub-db --test protocol_floor --locked)` (`./Scripts/fetch-postgres.sh` first if `.build/postgres` is missing)
Expected: PASS, `public_protocol_payloads_round_trip_through_feed_and_snapshot` among them, with no change under `Hub/`.

- [ ] **Step 8: Lint and commit**

```bash
git add Sources/WorkspaceProtocol/LiveReply.swift Sources/Coordinator/ProtocolRecovery.swift Sources/WorkspaceStorage/ProtocolProjection.swift Tests/WorkspaceProtocolTests/LiveReplyTests.swift Tests/CoordinatorTests/ProtocolPermissionTests.swift Tests/CoordinatorTests/ProtocolRuntimeCheck.swift Tests/WorkspaceMirrorTests/MirrorStoreTests.swift Tests/Fixtures/sync/agent-protocol.json
git commit -m "Say in a B4 reply's payload that it is still growing"
```

---

### Task 2: No "Partial reply." under a live reply

**Files:**
- Modify: `Sources/WorkspaceUI/TranscriptView.swift:944-956` (`TranscriptRow.note(for:)` and its comment)
- Test: `Tests/WorkspaceUITests/ConnectionsModelTests.swift`, after `protocolCardsUseOnlyAuthorizedChoicesAndSeparateUncertainEffects` (`:42`)

**Interfaces:**
- Consumes: `DisplayItem.isLiveReply` (Task 1).
- Produces: nothing new; `TranscriptRow.note(for:) -> String?` keeps its signature. The Mac and the iPhone share the row.

- [ ] **Step 1: Write the failing test**

```swift
  @Test func aGrowingProtocolReplyHasNoPartialNote() {
    func note(live: Bool, uncertain: Bool) -> String? {
      var payload: [String: JSONValue] = ["text": "Growing", "partial": true]
      if live { payload["live"] = true }
      if uncertain { payload["effectsUncertain"] = true }
      let item = DisplayItem(
        id: "protocol.v1.message", threadId: "thread", turnId: nil, role: .assistant, type: "agentMessage",
        payload: .object(payload), sequence: 1, provenance: .live)
      return TranscriptRow.note(for: item)
    }
    #expect(note(live: true, uncertain: false) == nil)
    #expect(note(live: true, uncertain: true) == "External effects are uncertain.")
    #expect(note(live: false, uncertain: false) == "Partial reply.")
    #expect(note(live: false, uncertain: true) == "Partial reply. External effects are uncertain.")
  }
```

- [ ] **Step 2: Run it to see it fail**

Run: `./Scripts/test-swift.sh --filter 'ConnectionsModelTests/aGrowingProtocolReplyHasNoPartialNote'`
Expected: FAIL on the two live cases, with "Partial reply." and "Partial reply. External effects are uncertain."

- [ ] **Step 3: Implement**

In `note(for:)` a reply counts as partial only when it is not `isLiveReply`. Nothing else in the function changes.

- [ ] **Step 4: Run it with the guards of the fold**

Run: `./Scripts/test-swift.sh --filter 'ConnectionsModelTests|DenseTranscriptTests'`
Expected: PASS, `interruptedProtocolReplyStaysVisibleBeforeTheLastMessage` among them, unchanged.

- [ ] **Step 5: Lint and commit**

```bash
git add Sources/WorkspaceUI/TranscriptView.swift Tests/WorkspaceUITests/ConnectionsModelTests.swift
git commit -m "Leave out the partial note while a B4 reply grows"
```

---

### Task 3: The flag goes when nobody watches the run

**Files:**
- Modify: `Sources/WorkspaceStorage/ProtocolRecovery.swift` (after `appendProtocolHistory`, `:238`)
- Modify: `Sources/Coordinator/ProtocolConversation.swift:167-178` (the observer task's body)
- Modify: `Sources/Coordinator/SessionService.swift:154-207` (`start()` and its comment)
- Test: `Tests/CoordinatorTests/ProtocolOperationTests.swift` (`OperationPeer` `:633`), `Tests/CoordinatorTests/ProtocolPermissionTests.swift:545`, `Tests/CoordinatorTests/AccountManagerTests.swift` (beside `:699`)

**Interfaces:**
- Consumes: `DisplayItem.liveKey`, `isLiveReply` (Task 1).
- Produces:
  - `package func clearLiveReplies(threadId: String? = nil) throws -> Int` on `WorkspaceDatabase`: one `UPDATE` in one `write` removes the key from `protocol.v1.` rows that hold it, of one thread or of all, and answers how many it changed.
  - `func endLiveReplies(threadId: String, of conversation: ProtocolConversation) async` on `SessionService` (internal, so that a test can call it).
  - In the tests: `OperationPeer.showReply(_ text: String)`, `OperationPeer.follow()` and `follows`, `RunPeer` and `ProtocolOperationTests.LiveReplyHarness` below.

- [ ] **Step 1: Give `OperationPeer` a message record, and add the peer that is followed by its run**

`showReply(_:)` sets the head to `.running` and the reply in one call, so no read sees half of it. While a reply is set, `thread(id:)` answers `messages` with one message `{"id":"reply","role":"assistant","content":<text>}` and `activity` with one record: `id` "reply", `namespace` `[]`, `runId` `current`, `turnId` `runID`, `type` "message", `payload` `{"messageId":"reply"}`, `state` "open", `sourceSeq` 1, `effectsUncertain` false. With none set it answers as today (`activity` empty, `:885`). `thread(id:)` already has a local named `reply`, so name the stored text something else (`growing`).

Add the peer for the path the app takes. `RunPeer` wraps an `OperationPeer` and passes every call on. Its `submitRun` records an issue and throws, since nothing here sends. Its `followRun` calls the new `OperationPeer.follow()`, which counts the call (`follows`), sets `disconnectStream`, waits until that is called, and then throws `AgentProtocolTransportError.unavailable(code: nil)`. A cancelled wait just returns.

The two blocks below are uncompiled: written from `ProtocolOperationTransport` and `ProtocolRunTransport` (`Sources/Coordinator/ProtocolOperations.swift:16-31`) and `ProtocolRecoveryTransport` (`Sources/Coordinator/ProtocolRecovery.swift:6-9`), whose members they name in full. `OperationPeer` must not become a `ProtocolRunTransport` itself: every test that uses it would leave the thread's stream.

In `OperationPeer`, beside `observe`:

```swift
  /// How often the run's own stream was opened (`RunPeer`).
  private(set) var follows = 0

  /// The run's stream: open until `disconnect`, which loses it.
  func follow() async throws {
    let ended = AsyncStream<Void>.makeStream()
    disconnectStream = { ended.continuation.finish() }
    follows += 1
    for await _ in ended.stream {}
    guard !Task.isCancelled else { return }
    throw AgentProtocolTransportError.unavailable(code: nil)
  }
```

At the end of the file:

```swift
/// The same peer on the path the app takes: its observer follows the run's stream (D-430).
private struct RunPeer: ProtocolRecoveryTransport, ProtocolRunTransport {
  let peer: OperationPeer

  // ProtocolRunTransport
  func submitRun(_ submission: AgentProtocol.RunSubmission) async throws -> AgentProtocol.B4Run {
    Issue.record("Nothing here sends")
    throw AgentProtocolTransportError.invalidResponse
  }
  func followRun(_ run: UUID, changed: @Sendable () -> Void) async throws { try await peer.follow() }

  // ProtocolRecoveryTransport
  func history(thread: UUID, before: String) async throws -> [AgentProtocol.B4ThreadState] {
    try await peer.history(thread: thread, before: before)
  }
  func observe(threadID: String, body: AgentProtocol.Value) async throws -> AgentProtocolClient.Observation {
    try await peer.observe(threadID: threadID, body: body)
  }

  // ProtocolOperationTransport
  func agent(id: String) async throws -> AgentProtocol.Agent { try await peer.agent(id: id) }
  func createThread(_ request: AgentProtocol.ThreadCreateRequest) async throws -> AgentProtocol.Thread {
    try await peer.createThread(request)
  }
  func thread(id: UUID) async throws -> AgentProtocol.Thread { try await peer.thread(id: id) }
  func run(id: UUID) async throws -> AgentProtocol.Run { try await peer.run(id: id) }
  func lookupOperation(_ query: AgentProtocol.OperationLookupRequest) async throws -> [AgentProtocol.B4Run] {
    try await peer.lookupOperation(query)
  }
  func command(threadID: String, command: AgentProtocol.Command) async throws -> AgentProtocolFrame {
    try await peer.command(threadID: threadID, command: command)
  }
  func cancelRun(id: UUID, wait: Bool) async throws { try await peer.cancelRun(id: id, wait: wait) }
}
```

- [ ] **Step 2: Write the harness and the failing tests**

This block is uncompiled too.

```swift
  /// A thread whose run another client started: an open reply and no local turn.
  private struct LiveReplyHarness {
    let peer = OperationPeer()
    let db: WorkspaceDatabase
    let context: SessionService.Context
    let sessions: SessionService
    let thread: ConversationThread
    let runs: Bool

    /// `runs`: the observer follows the run's own stream, as the app does; else the thread's.
    init(_ scope: AccountScope, runs: Bool) async throws {
      self.runs = runs
      let peer = self.peer
      let transport: any ProtocolRecoveryTransport = runs ? RunPeer(peer: peer) : peer
      await peer.allowObservation()
      await peer.showReply("growing")
      var context = await scope.sessions.context
      context.protocolTransport = { _ in transport }
      // The scope's own session reads the servers' one event stream, which a second reader's end would close.
      context.servers = nil
      self.context = context
      db = scope.database
      sessions = SessionService(context: context)
      let profile = ProtocolPermissionTests.profile
      thread = try db.insertThread(
        ConversationThread(
          id: "live", connectionId: profile.id, nativeThreadId: UUID().uuidString.lowercased(),
          nativeScope: try #require(profile.nativeScope)))
    }

    func reply() throws -> DisplayItem {
      try #require(try db.displayItems(threadId: thread.id).last { $0.role == .assistant })
    }

    /// What this thread's clients were told after `sequence`. The scope shares the log for its own events.
    func told(since sequence: Int) async throws -> [EventKind] {
      let log = context.eventLog
      return try #require(await log.replay(epoch: log.epoch, afterSequence: sequence))
        .filter { $0.event.threadId == thread.id }.map(\.event.kind)
    }

    /// An ordinary read opens the observer. `observeRuns` shows its image before its reader has opened the
    /// run's stream, so this waits for that too: a `disconnect` before it would find no stream to end.
    func open(_ service: SessionService? = nil) async throws -> (
      owner: ProtocolConversation, task: Task<Void, Never>
    ) {
      let service = service ?? sessions
      let follows = await peer.follows
      _ = try await service.threadRead(.init(threadId: thread.id))
      let deadline = ContinuousClock.now + .seconds(20)
      while runs, await peer.follows == follows, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      if runs { try #require(await peer.follows > follows) }
      return try #require(await service.protocolConversations[Data(thread.id.utf8)])
    }
  }

  static func verifyEndedObserver(in scope: AccountScope, runs: Bool) async throws {
    let h = try await LiveReplyHarness(scope, runs: runs)
    defer { Task { await h.sessions.shutdown() } }
    let log = h.context.eventLog
    let first = try await h.open()
    #expect(try h.db.turns(threadId: h.thread.id).isEmpty)
    #expect(try h.reply().isLiveReply)

    // The end of an observer that another has replaced says nothing about the run.
    let peer = h.peer
    let replaced = ProtocolConversation { _ in peer }
    await h.sessions.endLiveReplies(threadId: h.thread.id, of: replaced)
    #expect(try h.reply().isLiveReply)

    // A refusal ends the observer for good.
    let before = await log.sequence
    await peer.disconnect(owner: first.owner, refuseRead: .http(status: 403))
    await first.task.value
    let left = try h.reply()
    #expect(!left.isLiveReply)
    #expect(left.payload["partial"] == true)
    #expect(left.payload["text"] == "growing")
    #expect(try await h.told(since: before) == [.threadUpdated])

    // With nothing to take back, nothing is published, so no client reads and reopens for it.
    let quiet = await log.sequence
    await h.sessions.endLiveReplies(threadId: h.thread.id, of: replaced)
    #expect(try await h.told(since: quiet).isEmpty)

    // The next ordinary read finds the run still going; closing the conversation ends it again.
    let second = try await h.open()
    #expect(try h.reply().isLiveReply)
    await h.sessions.closeProtocolConversation(Data(h.thread.id.utf8))
    await second.task.value
    #expect(try !h.reply().isLiveReply)
  }

  static func verifyLiveReplyAtStartUp(in scope: AccountScope) async throws {
    let h = try await LiveReplyHarness(scope, runs: true)
    let observer = try await h.open()
    await h.sessions.shutdown()
    await observer.task.value
    // A closing session writes nothing: its database is about to close.
    #expect(try h.reply().isLiveReply)

    let next = SessionService(context: h.context)
    defer { Task { await next.shutdown() } }
    await next.start()
    #expect(try !h.reply().isLiveReply)
    #expect(try h.reply().payload["partial"] == true)
    _ = try await h.open(next)
    #expect(try h.reply().isLiveReply)
  }
```

In `AccountManagerTests`, beside `aQuietProtocolTurnIsReadAgainAfterAnOutage` and in its form (`protocolRig()`, close in a `defer`): `aProtocolReplyIsNotLiveOnceItsObserverEnds` is `@Test(arguments: [false, true])` with a parameter `runs: Bool`, which it passes to `verifyEndedObserver`, and `aProtocolReplyIsNotLiveAfterARestart` runs `verifyLiveReplyAtStartUp`.

In `ProtocolPermissionTests.verify`, after the `partial` check at `:545`, for the real scope's restart: `#expect(replies.last?.payload["live"] == nil)`.

- [ ] **Step 3: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'AccountManagerTests/(aProtocolReplyIsNotLive|stagedProtocolPermissionTestsRecoverAfterRestart)'`
Expected: does not compile without `endLiveReplies`. With an empty stub: the three `!isLiveReply` checks (two of them on both paths), the event check and `verify`'s new check fail.

- [ ] **Step 4: Implement**

- `clearLiveReplies`: pass `DisplayItem.liveKey` as a parameter. The change log's triggers then sync the rows to the phone as any other update.
- `endLiveReplies`: return at once when `closing`, or when `protocolConversations[Data(threadId.utf8)]` holds a conversation other than `conversation` (none held counts as this one). Clear; when the count is over 0, read the thread again and publish `AdapterEvent.threadUpdated(thread)` through `publishVisibleEvent`, which already leaves out a deleted thread. Log a failed write. No `await` between the check and the write.
- The observer task calls it last in its body, after `try? await observeStagedProtocolThread(...)` (its arguments unchanged, `reconcileOnOpen` among them), and calls `refresh.cancel()` first. A task cancelled before it began opens no observer but still calls it, so today's early `return` becomes a condition around the observing: the conversation it replaced left the flag to it. The `defer`s stay. A reconnect inside `observeStagedProtocolThread` never reaches it.
- `start()`: call `clearLiveReplies()` in a `do`/`catch` of its own that logs like its neighbours, before anything that can open an observer. Amend the comment: historical B4 facts stay unchanged, except that no reply is live until an observer says so again.
- A restored backup needs no sweep of its own: start-up and the next ordinary read cover it. Say so in the decision (Task 5).

- [ ] **Step 5: Run them with their neighbours**

Run: `./Scripts/test-swift.sh --filter 'AccountManagerTests|ProtocolPermissionTests|ProtocolOperationTests'`
Expected: PASS. `verifyCoordinator`'s read counts after `closeProtocolConversation` (`:223`) are unchanged.

- [ ] **Step 6: Lint and commit**

```bash
git add Sources/WorkspaceStorage/ProtocolRecovery.swift Sources/Coordinator/ProtocolConversation.swift Sources/Coordinator/SessionService.swift Tests/CoordinatorTests
git commit -m "Take a B4 reply's live flag back when nobody watches its run"
```

---

### Task 4: Not needed since D-430

`observeRuns` already finds the end of a run with no local turn: when its stream ends, and otherwise at its 30 second refresh. `refreshQuietTurns` is left alone. Reading the whole thread every 4 seconds for a silent run that nobody here started is not worth its cost. This departs from the spec's third case, whose premise no longer holds.

---

### Task 5: The decision, the docs and the pull request

**Files:**
- Create: `docs/decisions/D-NNN-live-b4-replies.md`, `docs/verification/YYYY-MM-DD-live-b4-replies.md` (the day the checks ran)
- Modify: `AGENTS.md` (Layout, the `Sources/Coordinator/SessionService.swift` entry), `docs/milestones.md`

**Interfaces:**
- Consumes: the names of Tasks 1 to 3.
- Produces: the decision number that D.13 would cite.

- [ ] **Step 1: Write the decision**

`D-NNN` is a placeholder until Step 4 takes the number. Its form is in AGENTS.md, "Decisions and gate records". It **extends D-316 and D-430** (the observer whose end takes the flag back) and amends nothing in D-252. It records: what live means and why `turnId` and `runningSegment` cannot say it; that `partial` is unchanged and why; the two ways the flag is taken back (the observer's end and start-up), and that D-430's own rereads find a missed end, so the quiet-turn check is not widened; that a clear publishes only when it changed a row; that start-up publishes nothing and a restored backup has no sweep of its own. Known limits, in its words: the note can show for a moment while an observer is replaced; until the Mac's next start a phone keeps the flag of a coordinator that died; an older phone ignores the key and shows today's note; an open client goes on rereading a thread whose running Run's stream keeps being refused, as before, and there the note comes and goes with each round; a run's end that its stream does not announce is found within about 30 seconds, and until then the reply shows no note; on the phone, after a reconnect, a page of history read while the reply grew can keep the flag until the newest page is read again (D-444); B4 text still arrives in steps (D.13, the owner's decision).

- [ ] **Step 2: Add the rule to AGENTS.md**

One sentence in the `SessionService.swift` entry: a growing B4 reply's `live` (`DisplayItem.liveKey`, read only through `isLiveReply`, `Sources/WorkspaceProtocol/LiveReply.swift`) is written from the recovery image by `AgentProtocol.Activity.isLive(in:)` and taken back by `endLiveReplies` when its observer ends and by `start()` (D-NNN).

- [ ] **Step 3: Run the whole checks**

Where the Mac is free:

```bash
./Scripts/test-swift.sh
(cd Hub && source <(./scripts/test-db.sh) && cargo test --workspace --locked)
swift format lint --strict --recursive Sources Tests Apps Package.swift
```

Otherwise run only the lint, `Scripts/docs-index.sh --check` (after Step 4 has taken the number) and `git diff --check`, and take the rest from the pull request's CI. The shared fixture makes `ci_scope.py` select every job, the hub's among them.

When the Mac is free, also run `node Tests/B4Runtime/check-coordinator.mjs` as `Tests/B4Runtime/README.md` says: a published B4 server with a simulated provider, and no inference. If it was not run, the record says that no real B4 server was seen to write an `open` record for a growing reply.

The record lists which tests fail on the old code and which are guards.

Expected: all pass, and `git diff --stat origin/main...HEAD -- Hub` is empty. Write what ran, and at which commit, in the verification record; say that no live B4 reply was watched unless one was. `docs/milestones.md` gets one row in the table that ends the file, in its form: the behaviour with its decision number, `Fixture-tested`, and `LiveReplyTests`, `AccountManagerTests` and the verification record as evidence.

- [ ] **Step 4: Take the number, commit and open the pull request**

Run `Scripts/docs-index.sh --next`, rename the decision file, and replace `D-NNN` in it, in `AGENTS.md`, `docs/milestones.md` and the verification record. The check refuses a file still named `D-NNN`, so it runs only now.

```bash
Scripts/docs-index.sh --check
git add docs/decisions docs/verification docs/milestones.md AGENTS.md
git commit -m "Record the live flag of B4 replies"
```

Expected: the check says that the records are well formed. Then push and open the pull request. It names Order step 7, says that it depends on no other step, and that the paced reveal is not in it.
