# Live B4 Replies (Order step 7, A4 first item) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A healthy B4 reply no longer says "Partial reply." while it grows, on the Mac and the iPhone.

**Architecture:** The coordinator already knows whether a message's record is open in the running turn, so it writes `payload.live = true` beside `partial`. One property on `DisplayItem` reads it and `TranscriptRow.note` stays silent for a live partial reply. The flag is stored and synced, so it is taken back when the observer ends for good and at start-up, and a quiet run with no local turn is reread until it ends.

**Tech Stack:** Swift 6 (Swift Testing), PostgreSQL through `WorkspaceStorage`, SwiftUI; the Rust hub's test suite is run, its code is not changed.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`, "A.4 No "Partial reply." while the run is live (now)", plus its head through "Calls made".

**Branch and dependencies:** One branch, one pull request. It depends on no earlier Order step and can merge in any order. D.13 (the paced reveal) is **not** in this plan; it waits on the owner and will need this plan's flag and step 6 (A3).

## Global Constraints

- Payload key, exactly: `live`, a JSON `true`; absent otherwise, never `false`. No migration, no new column.
- `payload.partial` keeps its meaning (record `open` or `interrupted`): `DenseTranscript.replies(in:)` reads it to keep an unfinished reply out of the fold.
- Live means: the record is `open`, its `turnID` is `recovery.turn.turnID`, and that turn's state is `running` or `waiting`. Never reuse `runningSegment` (nil while an approval is pending) and never infer it from a local turn or a null `turnId`.
- Words, verbatim: "Partial reply.", "External effects are uncertain.", "Partial reply. External effects are uncertain."
- `WorkspaceProtocol` stays Foundation-only. `WorkspaceUI` reads the flag only through the `DisplayItem` property. Only `WorkspaceStorage` runs SQL.
- Tests use fixture peers. No wall-clock assertion; a wait has a deadline only so that a failure ends.
- `Tests/Fixtures/sync/agent-protocol.json` is read by three suites, two Swift and one Rust. Run all three when it changes.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Commits end with the attribution trailer the session gives. Do not push until the last task.
- `Scripts/ci_scope.py` needs no change: it already maps `Tests/Fixtures/` and no suite gains an input. `Scripts/tests` is not touched.

## Review Focus

1. The turn is stopped, timed out or failed but the record still says `open`: the note shows. (Task 1, the pure rule's test)
2. A new turn runs while an earlier turn's record was left `open`: the earlier reply is not live. (Task 1, the pure rule's test)
3. A Codex or Claude item whose raw payload happens to hold a `live` field: not a live reply. (Task 1, the property's test)
4. The end of an observer makes the open thread's client read again, which opens a new observer. If that one is refused its first read, there is nothing to take back and nothing is published, so the clear starts no loop of its own. (Task 3)
5. The Mac quits mid-reply and the owner opens the thread again while the run still lives: the flag goes at start-up and comes back with the first image. (Task 3)

## What the code says where the spec is brief

Checked at `3dd6359d`; every anchor in A.4 is right to within a line or two. Points that shaped the tasks:

- `RecoveryPeer`'s "recover" thread (`ProtocolPermissionTests.seed`, line 502) has no local turn and a `waiting` turn, so the fixture comparison in `seed` is already the spec's "open record on a thread with no local turn". A second one is not needed; Task 1 asserts there are no turns.
- `installProtocolRecovery` deletes the protocol rows an authorized image no longer shows, so a new generation leaves no old live row behind.
- `refreshQuietTurns` runs in its own `Task`. It must be cancelled before the flag is taken back: a reread waiting on `agent(id:)` does not check the observer again before it installs, but it does check cancellation.
- `threadRead` opens an observer only when `protocolConversations` holds none, and the model rereads the open thread on `thread.updated`. Hence Review Focus 4. A server that serves the thread but refuses every subscribe already makes an open client reread for ever today, because `recoverProtocolImage` publishes each image before the subscribe. The clear adds one event to each of those rounds. This plan does not fix that; Task 5 records it.
- `LocalServerService.events()` hands every caller the one shared stream, and cancelling a reader ends it. A second `SessionService` that calls `start()` in a test therefore gets a context without `servers`.
- Start-up publishes nothing: `AccountScope` calls `start()` before its hub starts and before a client can read the scope, and the phone hears through the synced rows.

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceProtocol/LiveReply.swift` (new) | The key and the one reader |
| `Sources/Coordinator/ProtocolRecovery.swift` | The pure rule, and filling the presentation |
| `Sources/WorkspaceStorage/ProtocolProjection.swift` | Writing the key |
| `Sources/WorkspaceStorage/ProtocolRecovery.swift` | Taking it back (SQL) |
| `Sources/Coordinator/ProtocolConversation.swift` | When an observer's end takes it back; the quiet reread |
| `Sources/Coordinator/SessionService.swift` | Taking it back at start-up |
| `Sources/WorkspaceUI/TranscriptView.swift` | The note rule |

---

### Task 1: The coordinator says a reply is live

**Files:**
- Create: `Sources/WorkspaceProtocol/LiveReply.swift`, `Tests/WorkspaceProtocolTests/LiveReplyTests.swift`
- Modify: `Sources/Coordinator/ProtocolRecovery.swift` (`:115`, `recoveryMessages` `:166-194`, beside `runningSegment` `:458`)
- Modify: `Sources/WorkspaceStorage/ProtocolProjection.swift` (`ProtocolProjectionPresentation` `:78-98`, `sameImage` `:626`, `savePresentation` `:678`)
- Modify: `Tests/Fixtures/sync/agent-protocol.json:65-68`
- Test: `Tests/CoordinatorTests/ProtocolPermissionTests.swift` (`showReply` `:73`, `verifyResumedReply` `:326`, `seed` `:502`), `Tests/WorkspaceMirrorTests/MirrorStoreTests.swift:229`

**Interfaces:**
- Consumes: nothing from earlier Order steps.
- Produces, for Tasks 2 to 4 and later for D.13:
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
- `isLive(in:)` beside `runningSegment`, by the rule in Global Constraints. Its comment says why `runningSegment` will not do.
- `recoveryMessages` gains `turn: AgentProtocol.TurnSummary? = nil` and sets `live: fact?.isLive(in: turn) == true`. The call at `:115` passes `recovery?.turn`; the history call at `:295` passes nothing.
- `savePresentation` writes `content[DisplayItem.liveKey] = true` when `item.live`; `sameImage` compares `live`.

- [ ] **Step 6: Run the Swift suites**

Run: `./Scripts/test-swift.sh --filter 'LiveReplyTests|ProtocolPermissionTests|MirrorStoreTests|AccountManagerTests'`
Expected: PASS.

- [ ] **Step 7: Run the hub's reader of the fixture**

Run: `(cd Hub && source <(./scripts/test-db.sh) && cargo test -p b4hub-db --test protocol_floor --locked)` (`./Scripts/fetch-postgres.sh` first if `.build/postgres` is missing)
Expected: PASS, `public_protocol_payloads_round_trip_through_feed_and_snapshot` among them, with no change under `Hub/`.

- [ ] **Step 8: Lint and commit**

```bash
git add Sources/WorkspaceProtocol/LiveReply.swift Sources/Coordinator/ProtocolRecovery.swift Sources/WorkspaceStorage/ProtocolProjection.swift Tests/WorkspaceProtocolTests/LiveReplyTests.swift Tests/CoordinatorTests/ProtocolPermissionTests.swift Tests/WorkspaceMirrorTests/MirrorStoreTests.swift Tests/Fixtures/sync/agent-protocol.json
git commit -m "Say in a B4 reply's payload that it is still growing"
```

---

### Task 2: No "Partial reply." under a live reply

**Files:**
- Modify: `Sources/WorkspaceUI/TranscriptView.swift:813-825` (`TranscriptRow.note(for:)` and its comment)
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
- Modify: `Sources/Coordinator/ProtocolConversation.swift:156-167` (the observer task's body)
- Modify: `Sources/Coordinator/SessionService.swift:154-207` (`start()` and its comment)
- Test: `Tests/CoordinatorTests/ProtocolOperationTests.swift` (`OperationPeer` `:630`), `Tests/CoordinatorTests/ProtocolPermissionTests.swift:545`, `Tests/CoordinatorTests/AccountManagerTests.swift` (beside `:699`)

**Interfaces:**
- Consumes: `DisplayItem.liveKey`, `isLiveReply` (Task 1).
- Produces:
  - `package func clearLiveReplies(threadId: String? = nil) throws -> Int` on `WorkspaceDatabase`: one `UPDATE` in one `write` removes the key from `protocol.v1.` rows that hold it, of one thread or of all, and answers how many it changed.
  - `func endLiveReplies(threadId: String, of conversation: ProtocolConversation) async` on `SessionService` (internal, so that a test can call it).
  - In the tests, for Task 4: `OperationPeer.showReply(_ text: String, state: String, head: Head)` and `ProtocolOperationTests.LiveReplyHarness` below.

- [ ] **Step 1: Give `OperationPeer` a message record**

`showReply(_:state:head:)` sets the head and the reply in one call, so no read sees half of it. While a reply is set, `thread(id:)` answers `messages` with one message `{"id":"reply","role":"assistant","content":<text>}` and `activity` with one record: `id` "reply", `namespace` `[]`, `runId` `current`, `turnId` `runID`, `type` "message", `payload` `{"messageId":"reply"}`, `state` as given, `sourceSeq` 1, `effectsUncertain` false. With none set it answers as today (`activity` empty, `:870`).

- [ ] **Step 2: Write the harness and the failing tests**

```swift
  /// A thread whose run another client started: an open reply and no local turn.
  private struct LiveReplyHarness {
    let peer = OperationPeer()
    let db: WorkspaceDatabase
    let context: SessionService.Context
    let sessions: SessionService
    let thread: ConversationThread

    init(_ scope: AccountScope, quiet: Duration = .seconds(4)) async throws {
      let peer = self.peer
      await peer.allowObservation()
      await peer.showReply("growing", state: "open", head: .running)
      var context = await scope.sessions.context
      context.protocolTransport = { _ in peer }
      context.protocolQuietInterval = quiet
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

    /// An ordinary read opens the observer.
    func open(_ service: SessionService? = nil) async throws -> (
      owner: ProtocolConversation, task: Task<Void, Never>
    ) {
      let service = service ?? sessions
      _ = try await service.threadRead(.init(threadId: thread.id))
      return try #require(await service.protocolConversations[Data(thread.id.utf8)])
    }
  }

  static func verifyEndedObserver(in scope: AccountScope) async throws {
    let h = try await LiveReplyHarness(scope)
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
    let h = try await LiveReplyHarness(scope)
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

In `AccountManagerTests`, beside `aQuietProtocolTurnIsReadAgainAfterAnOutage` and in its form (`protocolRig()`, close in a `defer`): `aProtocolReplyIsNotLiveOnceItsObserverEnds` runs `verifyEndedObserver`, and `aProtocolReplyIsNotLiveAfterARestart` runs `verifyLiveReplyAtStartUp`.

In `ProtocolPermissionTests.verify`, after the `partial` check at `:545`, for the real scope's restart: `#expect(replies.last?.payload["live"] == nil)`.

- [ ] **Step 3: Run them to see them fail**

Run: `./Scripts/test-swift.sh --filter 'AccountManagerTests/(aProtocolReplyIsNotLive|stagedProtocolPermissionTestsRecoverAfterRestart)'`
Expected: does not compile without `endLiveReplies`. With an empty stub: the three `!isLiveReply` checks, the event check and `verify`'s new check fail.

- [ ] **Step 4: Implement**

- `clearLiveReplies`: pass `DisplayItem.liveKey` as a parameter. The change log's triggers then sync the rows to the phone as any other update.
- `endLiveReplies`: return at once when `closing`, or when `protocolConversations[Data(threadId.utf8)]` holds a conversation other than `conversation` (none held counts as this one). Clear; when the count is over 0, read the thread again and publish `AdapterEvent.threadUpdated(thread)` through `publishVisibleEvent`, which already leaves out a deleted thread. Log a failed write. No `await` between the check and the write.
- The observer task calls it last in its body, after `try? await observeStagedProtocolThread(...)`, and calls `refresh.cancel()` first. A task cancelled before it began opens no observer but still calls it, so today's early `return` becomes a condition around the observing: the conversation it replaced left the flag to it. The `defer`s stay. A reconnect inside `observeStagedProtocolThread` never reaches it.
- `start()`: call `clearLiveReplies()` in a `do`/`catch` of its own that logs like its neighbours, before anything that can open an observer. Amend the comment: historical B4 facts stay unchanged, except that no reply is live until an observer says so again.
- A restored backup needs no sweep of its own: start-up and the next ordinary read cover it. Say so in the decision (Task 5).

- [ ] **Step 5: Run them with their neighbours**

Run: `./Scripts/test-swift.sh --filter 'AccountManagerTests|ProtocolPermissionTests|ProtocolOperationTests'`
Expected: PASS. `verifyCoordinator`'s read counts after `closeProtocolConversation` (`:220`) are unchanged.

- [ ] **Step 6: Lint and commit**

```bash
git add Sources/WorkspaceStorage/ProtocolRecovery.swift Sources/Coordinator/ProtocolConversation.swift Sources/Coordinator/SessionService.swift Tests/CoordinatorTests
git commit -m "Take a B4 reply's live flag back when nobody watches its run"
```

---

### Task 4: A quiet run with no local turn is reread

**Files:**
- Modify: `Sources/Coordinator/ProtocolConversation.swift:341-385` (`refreshQuietTurns` and its comment)
- Test: `Tests/CoordinatorTests/ProtocolOperationTests.swift`, after `verifyQuietReads` (`:253`); `Tests/CoordinatorTests/AccountManagerTests.swift`

**Interfaces:**
- Consumes: `LiveReplyHarness`, `OperationPeer.showReply(_:state:head:)` (Task 3).
- Produces: no new name.

- [ ] **Step 1: Write the failing test**

```swift
  static func verifyQuietRunWithoutATurn(in scope: AccountScope) async throws {
    let h = try await LiveReplyHarness(scope, quiet: .milliseconds(20))
    defer { Task { await h.sessions.shutdown() } }
    _ = try await h.open()
    #expect(try h.db.turns(threadId: h.thread.id).isEmpty)
    #expect(try h.reply().isLiveReply)
    // The run ends and no event says so.
    await h.peer.showReply("done", state: "completed", head: .completed)
    let deadline = ContinuousClock.now + .seconds(20)
    while try h.reply().isLiveReply && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let settled = try h.reply()
    #expect(settled.payload == ["text": "done"])
    // There is no local turn whose result could be looked up, and nothing is sent.
    #expect(await h.peer.runReads == 0)
    #expect(await h.peer.commands.isEmpty)
    #expect(try h.db.turns(threadId: h.thread.id).isEmpty)
  }
```

`AccountManagerTests.aQuietProtocolRunWithNoLocalTurnIsReadUntilItEnds` runs it through `protocolRig()`.

- [ ] **Step 2: Run it to see it fail**

Run: `./Scripts/test-swift.sh --filter 'AccountManagerTests/aQuietProtocolRunWithNoLocalTurnIsReadUntilItEnds'`
Expected: FAIL after the deadline, the payload is still `{"text": "growing", "partial": true, "live": true}`.

- [ ] **Step 3: Implement**

The check after the quiet interval goes on in two cases: a local active turn that is not `.waitingForUser` (as today), or no local active turn and `current.recovery?.turn?.state == .running`. A database read that throws still skips, so keep an error apart from "no turn". The settled branch, which counts lookups by `active.id` and calls `reconcileProtocolReceipts`, runs only with a local turn. Say in the comment that a run nobody here started costs one thread read per quiet interval while it is silent.

- [ ] **Step 4: Run it with the quiet reads**

Run: `./Scripts/test-swift.sh --filter 'AccountManagerTests/(aQuietProtocol|protocolCoordinator|protocolApproval)'`
Expected: PASS, every `QuietRefusal` case among them.

- [ ] **Step 5: Lint and commit**

```bash
git add Sources/Coordinator/ProtocolConversation.swift Tests/CoordinatorTests
git commit -m "Reread a quiet B4 run that has no local turn"
```

---

### Task 5: The decision, the docs and the pull request

**Files:**
- Create: `docs/decisions/D-NNN-live-b4-replies.md`, `docs/verification/YYYY-MM-DD-live-b4-replies.md` (the day the checks ran)
- Modify: `AGENTS.md` (Layout, the `Sources/Coordinator/SessionService.swift` entry), `docs/milestones.md`

**Interfaces:**
- Consumes: the names of Tasks 1 to 4.
- Produces: the decision number that D.13 would cite.

- [ ] **Step 1: Write the decision**

`D-NNN` is a placeholder until Step 4 takes the number. Its form is in AGENTS.md, "Decisions and gate records". It **extends D-316** and amends nothing in D-252. It records: what live means and why `turnId` and `runningSegment` cannot say it; that `partial` is unchanged and why; the three ways the flag is taken back or refreshed; that a clear publishes only when it changed a row; that start-up publishes nothing and a restored backup has no sweep of its own. Known limits, in its words: the note can show for a moment while an observer is replaced; until the Mac's next start a phone keeps the flag of a coordinator that died; an older phone ignores the key and shows today's note; an open client goes on rereading a thread whose server refuses every subscribe, as before; B4 text still arrives in steps (D.13, the owner's decision).

- [ ] **Step 2: Add the rule to AGENTS.md**

One sentence in the `SessionService.swift` entry: a growing B4 reply's `live` (`DisplayItem.liveKey`, read only through `isLiveReply`, `Sources/WorkspaceProtocol/LiveReply.swift`) is written from the recovery image by `AgentProtocol.Activity.isLive(in:)` and taken back by `endLiveReplies` when its observer ends and by `start()` (D-NNN).

- [ ] **Step 3: Run the whole checks**

```bash
./Scripts/test-swift.sh
(cd Hub && source <(./scripts/test-db.sh) && cargo test --workspace --locked)
swift format lint --strict --recursive Sources Tests Apps Package.swift
```

Expected: all pass, and `git diff --stat origin/main...HEAD -- Hub` is empty. Write what ran, and at which commit, in the verification record; say that no live B4 reply was watched unless one was. `docs/milestones.md` gets one row in the table that ends the file, in its form: the behaviour with its decision number, `Fixture-tested`, and `LiveReplyTests`, `AccountManagerTests` and the verification record as evidence.

- [ ] **Step 4: Take the number, commit and open the pull request**

Run `Scripts/docs-index.sh --next`, rename the decision file, and replace `D-NNN` in it, in `AGENTS.md`, `docs/milestones.md` and the verification record. The check refuses a file still named `D-NNN`, so it runs only now.

```bash
Scripts/docs-index.sh --check
git add docs/decisions docs/verification docs/milestones.md AGENTS.md
git commit -m "Record the live flag of B4 replies"
```

Expected: the check says that the records are well formed. Then push and open the pull request. It names Order step 7, says that it depends on no other step, and that the paced reveal is not in it.
