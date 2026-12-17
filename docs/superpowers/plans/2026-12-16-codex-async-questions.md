# Codex Async Questions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Codex 0.178.0's async questions become pending `user_question` requests. The owner answers or dismisses them on a floating card, through the iPhone's tab-strip alert, or by swiping the notification. They need the owner until the owner acts, and the app requires Codex 0.178.0.

**Architecture:**
- **Adapter.** It opens a request when an async `agentMessage` completes.
- **Coordinator.** It answers by sending a message (a steer or a new turn), resolves on answer, dismiss or any owner message, and never expires these on its own.
- **What's unchanged.** Attention, push and sync reuse pending requests.
- **Phone dismissal.** The phone records a swipe in a local queue and flushes it through the relay.

**Tech Stack:** Swift 6 (SwiftPM, SwiftUI, Swift Testing), PostgreSQL (coordinator), SQLite (mirror), Rust (hub push payload), Python fixture runtime.

**Spec:** `docs/superpowers/specs/2026-12-16-codex-async-questions-design.md`

## Global Constraints

- **Codex minimum:** `CodexInspector.minimumVersion = "0.178.0"`. The fake Codex prints `codex-cli 0.178.0`.
- **Layering:**
  - `WorkspaceProtocol` stays Foundation-only.
  - `WorkspaceUI` never imports `WorkspaceMirror`, `WorkspaceSync` or `WorkspaceStorage`.
  - `SessionService` is the only writer of requests and turns.
- **What doesn't change:**
  - no coordinator or hub migration;
  - no synced column;
  - no relay method.
- **What does change:**
  - `push.json` `payloads` gains `"category": "question"` inside `aps` for reason `question` only;
  - mirror schema version 14 adds the local `questionDismissals` table.
- **The async payload:** `request: { async: true, itemId, questions: [{ id: "q<n>", title, options }] }`, kind `user_question`, method `request_user_input_async`.
- **Copy:**
  - card header: "Codex is asking" (open) and "Codex asked, then went on" (moved on);
  - buttons: "Send answer", "Dismiss", "Hide";
  - free-text placeholder: "Or type your own answer…";
  - moved-on note: "Codex carried on without an answer. Your answer still reaches it.";
  - Mac chip: "Codex asked a question" or "Codex asked N questions";
  - strip alert: "Question" or "N Questions".
- **Resolve sources:** `user` (answered), `dismissed`, `message` (any owner message).
- **Composed answer:** one line per answered question, `"<title> <answer>"`, in question order, joined by `\n`. Several answers to one question are joined by `", "`.
- **Commits:** `swift format lint --strict` must pass before each commit. Every commit message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **A coordinator restart with an open async question:** the question must still be pending afterwards, and answering it must work once the turn reconciles. Task 3 has `anAsyncQuestionSurvivesARestart`.
2. **A swipe while the Mac is offline, then a later answer on the Mac:** the queued decline must be dropped (stale), not shown as an error. Task 8 has `aStaleDismissalIsDropped`.
3. **Two async questions in one turn, one answered:** only that one resolves, and the card keeps the other. Task 3 has `answeringOneQuestionLeavesTheOther`.
4. **A free-text answer typed over a preselected option:** the text wins for that question. Task 4 has `typedTextReplacesTheChoice`.
5. **A non-question notification swiped:** nothing happens, and nothing is queued. Task 8 has `onlyAPendingAsyncQuestionIsQueued`.

---

### Task 1: Require Codex 0.178.0

**Files:**
- Modify: `Sources/CodexAdapter/CodexInspector.swift`
- Modify: `Sources/CodexAdapter/CodexProtocol.swift` (header comment)
- Modify: `Tests/CodexAdapterTests/Fixtures/fake-codex.py` (version lines 38, 122 and 342: print and report 0.178.0)
- Modify: `Tests/CodexAdapterTests/CodexAdapterTests.swift:112-115`
- Test: `Tests/CodexAdapterTests/CodexAdapterTests.swift`

**Interfaces:**
- Produces: `CodexInspector.minimumVersion == "0.178.0"`.

- [ ] **Step 1: Write the failing tests.** `anOlderCodexIsIncompatible`: a fake executable printing `codex-cli 0.166.0` → `status == .incompatible`, `error?.code == .incompatibleVersion`, and the message contains "older than the tested minimum 0.178.0". Then change the existing ready case to `codex-cli 0.178.0`, expecting `version == "0.178.0"`.
- [ ] **Step 2: Run** `swift test --filter CodexAdapterTests`. Expected: the new test fails.
- [ ] **Step 3: Set** `minimumVersion = "0.178.0"` and update the doc comment ("the 0.178.0 app-server surface, 2026-12-16"). Update the fake's three version strings and `CodexProtocol`'s header to codex-cli 0.178.0.
- [ ] **Step 4: Run** `swift test --filter CodexAdapterTests` and `swift test --filter CoordinatorTests`. Expected: pass. Any test that still names 0.166 behaviour as current gets its comment updated, not its assertion.
- [ ] **Step 5: Commit** "feat(codex): require Codex 0.178.0".

### Task 2: The adapter opens a request for an async question

**Files:**
- Create: `Sources/WorkspaceProtocol/AsyncQuestions.swift`
- Modify: `Sources/CodexAdapter/CodexEvents.swift` (the `item/completed` branch)
- Modify: `Sources/CodexAdapter/CodexAdapter.swift` (`respond`, and `pendingRequests` must not hold async ones)
- Modify: `Tests/CodexAdapterTests/Fixtures/fake-codex.py` (scenes below)
- Test: `Tests/CodexAdapterTests/CodexAsyncQuestionTests.swift`, `Tests/WorkspaceProtocolTests/AsyncQuestionsTests.swift`

**Interfaces:**
- Produces (in `WorkspaceProtocol`):
  - `public struct AsyncQuestion: Sendable, Equatable { public var id: String; public var title: String; public var options: [String] }`
  - `public enum AsyncQuestions`, with:
    - `static func isAsync(_ requestPayload: JSONValue) -> Bool` (reads `request.async`);
    - `static func questions(_ requestPayload: JSONValue) -> [AsyncQuestion]` (empty when not async);
    - `static func requestPayload(itemId: String, questions: [JSONValue]) -> JSONValue` (the `request` object, ids `q0`, `q1`…);
    - `static func answerText(_ questions: [AsyncQuestion], answers: [String: [String]]) -> String?` (nil when nothing is answered; format in Global Constraints).
- Produces (in `CodexEvents`): on `item/completed` of an `agentMessage` with `delivery == "async"` and non-empty `questions`, a second event after the message event, `.runtimeRequestOpened`:
  - `nativeIds` `requestId` = item id, plus `threadId`, `turnId` and `itemId`;
  - payload `["kind": "user_question", "method": "request_user_input_async", "answerable": true, "request": AsyncQuestions.requestPayload(...)]`.
- **Fake scenes.** In `fake-codex.py`, a prompt containing:
  - "async ask" emits one async question (two options);
  - "async free" emits one with `options: null`;
  - "async two" emits two `agentMessage` items with a question each;
  - "async moveon" emits the question, then a `commandExecution`, then a final message and `turn/completed`.
  - In every scene, a following `turn/steer` echoes a `userMessage` with its `clientUserMessageId` and ends the turn with "Thanks".

- [ ] **Step 1: Write the failing tests.**
  - `AsyncQuestionsTests`:
    - `payloadRoundTrips`: `requestPayload` → `questions` gives ids `q0` and `q1` with titles and options;
    - `answerTextComposesLines`: answers `{q0: ["POSIX shell"], q1: ["Hello, world!"]}` give `"Which language…? POSIX shell\nWhat should it print? Hello, world!"`;
    - `unansweredQuestionsAreLeftOut`;
    - `severalAnswersJoinWithComma`;
    - `isAsyncFalseForABlockingPayload`.
  - `CodexAsyncQuestionTests` (fake Codex, "async ask"):
    - `anAsyncQuestionOpensOneRequest`: one `.runtimeRequestOpened` whose `requestId` is the item id, kind `user_question`, and `isAsync` is true;
    - `itemStartedOpensNone`;
    - `aPlainMessageOpensNone`;
    - `historyOpensNone`: snapshot items from `thread/turns/list` containing an async item yield no request event;
    - `respondToAnAsyncRequestThrows`: `adapter.respond(ref, .answers(...))` throws `unsupportedCapability`.
- [ ] **Step 2: Run** `swift test --filter AsyncQuestions` and `swift test --filter CodexAsyncQuestion`. Expected: fail.
- [ ] **Step 3: Implement** `AsyncQuestions`, the `CodexEvents` branch and the fake scenes. In `CodexAdapter.respond`, a `nativeRequestId` that isn't in `pendingRequests` and that the adapter saw as an async item throws `WorkspaceError(.unsupportedCapability, "An async question is answered with a message.")`. Keep a `Set<String>` of async item ids per generation.
- [ ] **Step 4: Run** the same filters. Expected: pass.
- [ ] **Step 5: Commit** "feat(codex): open a question request for Codex's async questions".

### Task 3: The coordinator answers, dismisses and keeps async questions

**Files:**
- Modify: `Sources/Coordinator/SessionService.swift`:
  - `runtimeRequestOpened` (~1906);
  - `requestRespond` (1590);
  - `turnSend` (1022) and `steer` (1180);
  - `start()` (~135);
  - the `runtime_exited` loops (~2201, ~2233);
  - abandon (~1390).
- Modify: `Sources/WorkspaceStorage/WorkspaceDatabase.swift` (`expireRuntimeRequests(connectionId:)` at 1048, and the pending-request queries used by the loops)
- Test: `Tests/CoordinatorTests/AsyncQuestionTests.swift`

**Interfaces:**
- Consumes: `AsyncQuestions.isAsync`, `.questions` and `.answerText` (Task 2); the fake scenes (Task 2).
- Produces:
  - `RequestRespond` on an async request: with `answers`, a send, then resolve with source `user`; with `decline: true`, resolve with source `dismissed`; with a `decision`, `protocolInvalid`.
  - The result's `request` is the resolved row.
  - `runtimeRequestResolved` payloads carry `"source"`.
  - `WorkspaceDatabase.expireRuntimeRequests(connectionId:)` skips rows where `payload->'request'->>'async' = 'true'`.
  - A new `WorkspaceDatabase.pendingRuntimeRequests(threadId:includeAsync: Bool = true)`: the expiry loops pass `false`.

- [ ] **Step 1: Write the failing tests** (`Harness` and the fake Codex, as the other coordinator tests).
  - `openingLeavesTheTurnRunning`: after "async ask", the turn status is `.running` and the request is `pending`.
  - `answeringWhileRunningSteers`: `request.respond(answers: [q0: ["POSIX shell"]])` checks:
    - exactly one new user display item, with text `"Which language…? POSIX shell"` and the turn's id;
    - the request is `resolved`;
    - the published `runtimeRequestResolved` has `source == "user"`.
  - `answeringAfterTheTurnStartsANewTurn` ("async moveon").
  - `aRefusedAnswerLeavesItPending`: with the thread's folder deleted, respond throws `folder_gone` and the request stays `pending`.
  - `dismissResolvesWithoutAMessage`: no new user item, and the source is `dismissed`.
  - `anyMessageResolvesTheThreadsQuestions`: a `turn.send` "hi" resolves with source `message`.
  - `aFailedMessageResolvesNothing`.
  - `answeringOneQuestionLeavesTheOther` ("async two").
  - `theTurnEndingKeepsItPending`.
  - `aRuntimeExitKeepsItPending`.
  - `anAsyncQuestionSurvivesARestart`: restart the harness's coordinator; the request is `pending`; after reconciliation, an answer starts a new turn.
  - `abandonKeepsItPending`.
  - `deletingTheThreadClearsIt`.
  - `aBlockingQuestionBehavesAsBefore`: a fake `item/tool/requestUserInput` still sets `waitingForUser` and answers through the adapter.
- [ ] **Step 2: Run:**
  ```bash
  swift test --filter CoordinatorTests.AsyncQuestionTests
  ```
  Expected: fail.
- [ ] **Step 3: Implement:**
  - Skip the `waitingForUser` update when `AsyncQuestions.isAsync(raw.payload["request"])`.
  - In `requestRespond`, before the adapter call, branch for async:
    - answers → `turnSend(TurnSend.Params(threadId:, text: answerText), operationId: UUID)`. It is the same path as a composer send, so a steer happens when running.
    - Then `transitionRuntimeRequest(…, .resolved)` and publish with `source`.
  - Give `turnSend` an internal `resolvingQuestions: Bool = true`. After a successful steer or turn creation, it calls `resolveAsyncQuestions(threadId:source:"message")`, except when called from `requestRespond`, which resolves its own request as `user`. It then still resolves the thread's others as `message`.
  - Exempt async rows in `expireRuntimeRequests(connectionId:)`, the two `runtime_exited` loops and abandon. `ThreadDeleteService` is unchanged.
- [ ] **Step 4: Run** the filter, then `swift test --filter CoordinatorTests`. Expected: pass.
- [ ] **Step 5: Commit** "feat(coordinator): answer, dismiss and keep Codex's async questions".

### Task 4: The model's question state (both platforms)

**Files:**
- Create: `Sources/WorkspaceUI/Questions/WorkspaceModel+Questions.swift`
- Test: `Tests/WorkspaceUITests/AsyncQuestionModelTests.swift`

**Interfaces:**
- Consumes: `ThreadDetail.requests`, `AsyncQuestions`, and the existing `answer(requestId:answers:)` and `relayRespond`.
- Produces, on `WorkspaceModel`:
  - `func asyncQuestions(threadId: String) -> [RuntimeRequest]`: pending, async, oldest first.
  - `func questionCount(threadId: String) -> Int`: questions inside them.
  - `func isQuestionCardHidden(threadId: String) -> Bool`.
  - `func hideQuestionCard(threadId: String)` and `func showQuestionCard(threadId: String)`.
  - `func dismissQuestion(requestId: String) async`: `request.respond` with `decline: true`, relayed on the phone.
  - `func movedOn(_ request: RuntimeRequest) -> Bool`: true when the request's turn has a display item created after the question's item, or the turn is terminal.
  - `static func questionChipText(count: Int) -> String`: "Codex asked a question" or "Codex asked N questions".
  - `static func stripAlertText(count: Int) -> String`: "Question" or "N Questions".
  - Hidden state is an in-memory `Set<String>` of thread ids. It's cleared for a thread when:
    - a new async request id appears for it;
    - the selection moves to another thread and back (cleared on selection change away).
- Produces (card state, testable without views): `struct QuestionDraft { var choice: [String: String]; var typed: [String: String]; func answers(for: [AsyncQuestion]) -> [String: [String]] }`.
  - `choice` starts at each question's first option.
  - Non-empty `typed` replaces `choice`.

- [ ] **Step 1: Write the failing tests:**
  - `firstOptionIsPreselected`;
  - `typedTextReplacesTheChoice`;
  - `aFreeTextQuestionWithNoTextIsUnanswered`;
  - `chipAndAlertWords` (1 and 3);
  - `hideThenANewQuestionShowsAgain`;
  - `hiddenClearsWhenTheThreadIsLeft`;
  - `dismissSendsDecline` (a fake client records `RequestRespond.Params(decline: true)`);
  - `movedOnAfterALaterItem`;
  - `movedOnWhenTheTurnEnded`.
- [ ] **Step 2: Run** `swift test --filter AsyncQuestionModelTests`. Expected: fail.
- [ ] **Step 3: Implement** in the new file. Add a `decline` path to the existing respond code if needed (`respond(requestId:decision:)` has none: add `func decline(requestId: String) async`, mirroring `answer`).
- [ ] **Step 4: Run** the filter. Expected: pass.
- [ ] **Step 5: Commit** "feat(ui): question state for Codex's async questions".

### Task 5: The floating card and the Mac chip

**Files:**
- Create: `Sources/WorkspaceUI/Questions/AsyncQuestionCard.swift` (one card holding every async request of the thread, each with its questions, "Send answer" and "Dismiss")
- Create: `Sources/WorkspaceUI/Questions/QuestionChip.swift`
- Modify: `Sources/WorkspaceUI/ThreadsView.swift:~177`:
  - `RuntimeRequestList` gets only non-async requests;
  - the card is overlaid at the bottom of the transcript, above the composer, unless hidden.
- Modify: `Sources/WorkspaceUI/ComposerView.swift` (the Mac's summary line leads with `QuestionChip` when the card is hidden)
- Test: `Tests/WorkspaceUITests/AsyncQuestionCardTests.swift` (view-model level, plus the project's Mac snapshot pattern if one exists for `RuntimeRequestCard`)

**Interfaces:**
- Consumes: Task 4's API and `QuestionDraft`.
- Produces: `AsyncQuestionCard(model:threadId:)` and `QuestionChip(model:threadId:)`. Task 6 reuses the chip's tap action (`showQuestionCard`).

- [ ] **Step 1: Write the failing tests:**
  - `requestListExcludesAsync`: the filter used by `ThreadsView` keeps approvals and blocking questions and drops async ones;
  - `cardHeaderWords`: open "Codex is asking", moved on "Codex asked, then went on".
- [ ] **Step 2: Run.** Expected: fail.
- [ ] **Step 3: Implement the views with the `LLA` theme:**
  - The card is an `LLACard`, raised with a shadow, `maxWidth: LLA.Metrics.column`.
  - The options are single-choice rows (the selected one has an ink border and a filled radio).
  - An `LLAField` for the free text.
  - `.buttonStyle(.llaPrimary)` for "Send answer"; "Dismiss" is plain.
  - "Hide ⌄" is in the header.
  - The existing `answerState` line is reused for the phone's relay state.
  - Accessibility: the chip is "Codex asked a question, show". The card is identified as `async-question-card`.
- [ ] **Step 4: Run** the tests, then build both apps:
  ```bash
  xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'
  ```
  ```bash
  xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'
  ```
  Expected: `BUILD SUCCEEDED` for both.
- [ ] **Step 5: Commit** "feat(ui): floating question card, hide and the Mac chip".

### Task 6: The iPhone tab strip shows the current tab and leads with alerts

**Files:**
- Modify: `Sources/WorkspaceUI/Tabs/ThreadTabStrip.swift`, `Sources/WorkspaceUI/Tabs/ThreadTabs.swift`, `Sources/WorkspaceUI/WorkspaceModel+Tabs.swift`
- Test: `Tests/WorkspaceUITests/ThreadTabsTests.swift`; iOS layout tests via `./Scripts/test-ios-layout.sh` (`WorkspaceLayoutTests`)

**Interfaces:**
- Produces:
  - `WorkspaceModel.stripTabs` (the open tabs including the current one, in order, with `isCurrent`);
  - `WorkspaceModel.stripAlerts(threadId:) -> [StripAlert]`, where `StripAlert` is `{ id: String; text: String; action: () -> Void }` (`text`/`action` from Task 4 when hidden questions exist);
  - `WorkspaceModel.showsTabStrip: Bool`.
- **When the strip shows:**
  - a thread is on screen, the keyboard is down, and it isn't under the Background page; or
  - the new-thread composer is up and there are other tabs (today's rule).

- [ ] **Step 1: Write the failing tests:**
  - `stripIncludesTheCurrentTabInOrder`;
  - `stripShowsWithASingleTab`;
  - `newThreadComposerKeepsTodaysRule`;
  - `aHiddenQuestionLeadsTheStrip`;
  - `noAlertWhenTheCardShows`.
  - A layout test, `TabStripLayoutTests.currentTabIsDrawn`: identifier `tab-current` present, `tab-alert-question` present after Hide.
- [ ] **Step 2: Run** `swift test --filter ThreadTabsTests`. Expected: fail.
- [ ] **Step 3: Implement:**
  - The current tab is an ink-filled pill (white mark and title) in place of the hairline. The track scrolls to it as it does the hairline.
  - Alerts are accent-filled capsules before the tabs.
  - Tapping the current tab does nothing; long-press menus are unchanged.
  - Update the doc comment on `ThreadTabStrip` (it amends D-288: no longer "no counts, badges").
- [ ] **Step 4: Run** the unit filter and `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/TabStripLayoutTests`. Expected: pass.
- [ ] **Step 5: Commit** "feat(ios): the tab strip shows the current tab and leads with alerts".

### Task 7: The hub tags question pushes

**Files:**
- Modify: `Hub/crates/b4hub-core/src/push.rs` (`payload`)
- Modify: `Tests/Fixtures/sync/push.json` (`payloads`: add `"category": "question"` inside `aps` of the reason-`question` case only)
- Test: `push.rs` `fixture_cases`/payload tests, and the Swift side that decodes `push.json` (find it with `grep -rn '"push"' Tests`)

- [ ] **Step 1: Edit the fixture first.** In the reason-`question` case's `expected.aps`, add `"category": "question"`.
- [ ] **Step 2: Run:**
  ```bash
  cd Hub && source <(./scripts/test-db.sh) && cargo test -p b4hub-core push
  ```
  Expected: the payload fixture test fails.
- [ ] **Step 3: Implement.** In `payload`, insert `aps.category = "question"` when `reason == Reason::Question`.
- [ ] **Step 4: Run:**
  ```bash
  cargo test --workspace --locked
  ```
  ```bash
  cargo fmt --all -- --check
  ```
  ```bash
  cargo clippy --workspace --all-targets --locked -- -D warnings
  ```
  Then `swift test --filter Push` for the Swift side. Expected: pass.
- [ ] **Step 5: Commit** "feat(hub): tag question pushes so the phone can dismiss them".

### Task 8: Swiping away the notification dismisses the question

**Files:**
- Create: `Sources/WorkspaceMirror/QuestionDismissals.swift` (the store API and the flusher)
- Modify: `Sources/WorkspaceMirror/MirrorSchema.swift` (`version14`: `CREATE TABLE "questionDismissals" ("requestId" TEXT PRIMARY KEY, "threadId" TEXT NOT NULL, "createdAt" TEXT NOT NULL)`, appended to `migrations`, bumping `version`)
- Modify: `Sources/WorkspaceMirror/MirrorStore.swift`:
  - the pending-requests count (~264): `AND r."id" NOT IN (SELECT "requestId" FROM "questionDismissals")`;
  - the thread detail's requests read, likewise.
- Modify: `Sources/WorkspaceMirror/MirrorNotifications.swift` (`requestIsOutstanding`: false when queued)
- Modify: `Sources/WorkspaceMirror/MirrorApply.swift` (a pulled `runtimeRequests` row no longer `pending` deletes its queue entry)
- Modify: `Sources/WorkspaceMirror/MirrorLogOut.swift`, if the mirror isn't simply deleted there
- Modify: `Apps/iOS/B4App/MirrorHost.swift`:
  - register the category with `.customDismissAction`;
  - add `dismissQuestion(notificationKey:)`;
  - run the flush on relay connect, foreground and background refresh.
- Modify: `Apps/iOS/B4App/AppDelegate.swift` (in `didReceive`, branch on `UNNotificationDismissActionIdentifier`)
- Test: `Tests/WorkspaceMirrorTests/QuestionDismissalsTests.swift`

**Interfaces:**
- Produces (on `MirrorStore`):
  - `func queueQuestionDismissal(notificationKey: String) throws -> Bool`: true only when the key is `request:<id>` and the row is a pending async `user_question` (`json_extract(payload,'$.request.async') = 1`). It inserts and returns true; otherwise it does nothing.
  - `func queuedQuestionDismissals() throws -> [(requestId: String, threadId: String)]`.
  - `func removeQuestionDismissal(requestId: String) throws`.
- Produces:
  - `public struct QuestionDismissalFlusher`, with `init(store: MirrorStore, send: @Sendable (RequestRespond.Params) async throws -> Void)` and `func flush() async`.
  - `flush` sends `decline: true` per entry. It removes the entry on success, `.staleRuntimeRequest` or `.notFound`, and keeps it on any other error.

- [ ] **Step 1: Write the failing tests:**
  - `onlyAPendingAsyncQuestionIsQueued`: the cases are a `turn:` key, a `task:` key, an approval, a blocking question, a resolved async one and an unknown id. All return false and queue nothing. A pending async one returns true.
  - `aQueuedQuestionNoLongerNeedsYou`: `needsYouCount` drops, the thread's state isn't `reply` (from that request), and `stillOutstanding` leaves the key out.
  - `theQueueSurvivesReopening`.
  - `flushRemovesOnSuccess`.
  - `aStaleDismissalIsDropped`.
  - `flushKeepsOnHostOffline`: a thrown `.endpointUnavailable` keeps the entry; a second flush with success removes it.
  - `aSyncedResolveRemovesTheEntry`.
  - `logOutClearsTheQueue`.
  - `schemaMigratesFrom13`.
- [ ] **Step 2: Run** `swift test --filter QuestionDismissalsTests`. Expected: fail.
- [ ] **Step 3: Implement the store, the flusher and the SQL exclusions.**
  - **`MirrorHost`.**
    - Register `UNNotificationCategory(identifier: "question", actions: [], intentIdentifiers: [], options: [.customDismissAction])` next to `requestAuthorization`.
    - `dismissQuestion(notificationKey:)` queues the dismissal, then flushes inside `UIApplication.beginBackgroundTask`.
    - The flusher's `send` is the relay's `request.respond`, the same client call `relayRespond` makes.
  - **`AppDelegate.didReceive`.** When `response.actionIdentifier == UNNotificationDismissActionIdentifier`, call `MirrorHost.shared.dismissQuestion(notificationKey: userInfo["key"])` and don't open the thread.
- [ ] **Step 4: Run** the filter, `swift test --filter WorkspaceMirrorTests`, and the iOS build command from Task 5. Expected: pass and `BUILD SUCCEEDED`.
- [ ] **Step 5: Commit** "feat(ios): swiping away a question's notification dismisses it, queued until the Mac takes it".

### Task 9: Live checks, docs, decision and the PR

**Files:**
- Modify: `Tests/CodexAdapterTests/CodexRequestsLiveTests.swift`:
  - remove the Plan-mode and flag-shim question test (dead on 0.178);
  - add `anAsyncQuestionIsAnsweredBySteer` and `anUnansweredAsyncQuestionStaysPending`.
  - The coordinator-level live check goes in `Tests/CoordinatorTests/NoFolderLiveTests.swift`'s harness pattern, as `AsyncQuestionLiveTests`.
- Modify: `docs/compatibility.md` (the Codex row: 0.178.0, adapter minimum 0.178.0, the live-tested async question, the probes' findings)
- Modify: `docs/milestones.md`, if it tracks runtime requests
- Modify: `AGENTS.md`'s Layout notes for `Sources/WorkspaceUI/Questions/` and the mirror's `questionDismissals`
- Create: `docs/verification/2026-12-16-codex-async-questions-live.md`
- Create: `docs/decisions/D-NNN-codex-async-questions-need-the-owner.md`, the number from `Scripts/docs-index.sh --next`. It amends D-288 (tab strip) and D-010 (Codex protocol baseline 0.166.0).
- Delete: `docs/proposals/2026-12-16-codex-questions-to-the-owner.md`'s options (a)–(c), or replace the proposal with a pointer to the decision.

- [ ] **Step 1: Ask the owner** in the session before upgrading the Mac's system `codex` to 0.178.0. Without a yes, run the live tests with `PATH` pointing at the scratch install and say so in the gate record.
- [ ] **Step 2: Run:**
  ```bash
  B4APP_LIVE_CODEX=1 B4APP_LIVE_CODEX_MODEL=gpt-6.3-astra swift test --filter 'CodexRequestsLive|AsyncQuestionLive|CodexLive|CodexBackgroundTaskLive'
  ```
  Expected: pass. Record each result in the gate record. If a 0.166-only quirk in `CodexTerminals` or `CodexAdapter` is shown gone on 0.178.0, drop its code and test in this task with a line in the decision.
- [ ] **Step 3: Run the full local gates:**
  - `swift build --build-tests`;
  - `swift test` (with `B4APP_TEST_POSTGRES_DIR` set);
  - `swift format lint --strict --recursive Sources Tests Apps Package.swift`;
  - `Scripts/docs-index.sh --check`;
  - the hub gates (Task 7);
  - both `xcodebuild` builds.

  Expected: all pass.
- [ ] **Step 4: Take screenshots** of the card, hidden chip, and strip on the Mac and the iPhone Simulator, light and dark, into `docs/screenshots/`.
- [ ] **Step 5: Commit, push, and turn PR #339 into the build PR:** retitle it, rewrite the body, and mark it ready for review. Report the PR number and head sha.
