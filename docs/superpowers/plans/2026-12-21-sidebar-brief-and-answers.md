# The Sidebar's Brief and Answering Cards Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A card in the Mac's sidebar says what its thread is really asking (the command, the file, the tool, the question) and answers it in place where the whole decision is on the card.

**Architecture:** A new read, `thread.brief`, returns one thread's pending requests from the coordinator's store with no side effects. The Mac's model keeps a brief per blocked thread in its own store, reads it when the thread becomes blocked or a request opens or resolves, and records the routing identities the read carries so the requests can be answered. A pure function turns a thread's state and brief into `CardContent` (the ask, the chip, the directory, "and N more", the buttons); the card only draws it. Answers go through the model's existing `respond` and `answer`, which now keep their own progress and refusal per request on the Mac as they already do on the phone.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing. The package compiles with default MainActor isolation, so tests that call `WorkspaceUI` code are `@MainActor`. Coordinator tests run against the fake Codex and a local PostgreSQL under `.build/postgres`.

**Spec:** `docs/superpowers/specs/2026-12-20-sidebar-callouts-design.md` ("Callouts", "A thread's brief", "Accessibility", "What changes in tests and records"). The first plan, `docs/superpowers/plans/2026-12-20-sidebar-shape.md`, is merged (D-341).

This is the second of three plans. It builds the brief's pending requests, the card's real ask and its buttons. The third plan adds the popover and, with it, the two parts of the brief only the popover reads: a working thread's unfinished steps and the last reply's excerpt.

## Global Constraints

- **The Mac only.** The iPhone's list, the thread's detail on the phone, the mirror and every iOS layout test behave exactly as before. `thread.brief` is never sent while `relaysThroughHub` is true, and it is not a relayed method (`RelayMethod` is unchanged).
- **Nothing new is exposed.** A brief holds only what `thread.read` already returns for the thread's pending requests. No answer, grant or secret enters UI state.
- **`pendingRequestTargets` holds no payloads.** Briefs live in their own store beside it.
- **The views only draw.** The ask, the chip, the directory, "and N more" and the buttons are decided by `CardContent.of`; no view decides any of them.
- **The list answers only what it shows in full.** "Allow for session" and "Always allow" are never on a card. The × hides and never declines.
- **Answers use the same model methods and the same command** as the thread's own request card (`WorkspaceModel.respond`, `.answer`; `request.respond`), naming the request's own thread, and are refused the same ways.
- **Numbers, exactly:** ask 11.5 pt on a 16 pt line, muted, at most three lines. Chip: the command in the mono face at 10.5 pt on `LLA.Color.surface`, radius 6, one or two lines. Directory: one line, `subtle`, "in " and the path, cut at its head. "and N more": one line, `subtle`. Buttons: 24 pt capsules, 11.5 pt medium, as the first plan's Open.
- **No danger colour** in a card: Deny is a secondary capsule (`surfaceRaised` fill, ink text). `LLA.Color` values only.
- **Easing:** a card growing or shrinking eases with the list's own motion (`SidebarMotion`: height 0.32 s, opacity 0.24 s, ease-out); under Reduce Motion it changes at once.
- **The card stays one accessibility element.** Its buttons are its named actions; none carries the identifiers `allow-once`, `allow-wider` or `deny`, which the thread's own card and the Mac smoke tests use.
- `WorkspaceUI` talks only to `WorkspaceClient` and imports nothing new.
- Commit only on the current branch, one commit per task, staging files by name. Never stage `Tests/macOSSmoke/Harness/SmokeScript.swift`, `Tests/macOSSmoke/UITests/SidebarLookSmokeTests.swift` or the uncommitted line in `Tests/macOSSmoke/Harness/SmokeApp.swift`: they are scratch aids from the first plan's look. Do not push or open a pull request. Trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.
- Before each commit: `swift format lint --strict` over the tracked Swift files exits 0 (`git ls-files -z 'Sources/*.swift' 'Tests/*.swift' 'Apps/*.swift' Package.swift | xargs -0 swift format lint --strict`).
- Do not download anything; PostgreSQL for the tests is already under `.build/postgres`.

## Review Focus

1. **A thread that was blocked before the app launched and was never opened.** The model has no routing identity for its request, so `canAnswer` is false. After the brief arrives the card must offer Allow once and the answer must be sent. Pinned in Task 2 (`aBriefMakesItsRequestsAnswerable`).
2. **A request answered somewhere else while its card shows it** (in the thread, on the phone). The card must drop it, and a brief read that was out when the request's event arrived must not put its buttons back. Pinned in Task 2 (`aBriefReadOvertakenByARequestEventIsDropped`).
3. **Two pending requests, the first answered from the card.** The card shows the second and "and 1 more" goes. Pinned in Task 2 (`answeringTheFirstRequestShowsTheNext`).
4. **A refused answer.** The buttons come back, the refusal's words are under them, and the window's error line stays empty. Pinned in Task 4 (`aRefusedAnswerIsShownOnTheRequestNotTheWindow`).
5. **A decision that is not wholly on the card.** A command with a line break or too long for two chip lines, a secret or free-text question, an expired prompt: none offers Allow once or a choice. Pinned in Task 3's table tests.

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceProtocol/Commands.swift` (modify) | `Method.threadBrief`, `ThreadBrief` |
| `Sources/Coordinator/SessionService.swift`, `Router.swift` (modify) | `threadBrief(_:)` and its route |
| `Tests/Fixtures/sidebar/brief.json` (new) | one `thread.brief` result with every kind of request the card words |
| `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Briefs.swift` (new) | `StoredBrief`, `BriefKey`, which threads want a brief, the read, the store |
| `Sources/WorkspaceUI/Sidebar/CardContent.swift` (new; `CardContent` and `CardButton` move here from `SidebarCard.swift`) | the pure rules for a card's words and buttons |
| `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift` (modify) | `cardContent(for:)`, `answerFromList(_:)` |
| `Sources/WorkspaceUI/WorkspaceModel.swift`, `SendState.swift` (modify) | the stored properties; the Mac's own answers record `answerStates` |
| `Sources/WorkspaceUI/Sidebar/SidebarCard.swift`, `SidebarList.swift` (modify) | the chip, the directory, "and N more", the buttons, progress, refusal; a card's growth eases |

---

### Task 1: The `thread.brief` read

**Files:**
- Modify: `Sources/WorkspaceProtocol/Commands.swift`, `Sources/Coordinator/SessionService.swift`, `Sources/Coordinator/Router.swift`
- Create: `Tests/Fixtures/sidebar/brief.json`
- Test: `Tests/WorkspaceProtocolTests/ConversationCommandTests.swift` (add), `Tests/CoordinatorTests/ThreadBriefTests.swift` (new)

**Interfaces:**
- Produces:
  - `Method.threadBrief = "thread.brief"` (not a mutation)
  - ```swift
    public enum ThreadBrief: WorkspaceCommand {
      public struct Params: Codable, Sendable, Equatable { public var threadId: String }
      public struct Result: Codable, Sendable, Equatable {
        public var threadId: String
        /// The thread's pending requests, oldest first, Codex's async questions included.
        public var requests: [RuntimeRequest]
      }
      public static let method = Method.threadBrief
    }
    ```
  - `SessionService.threadBrief(_ params: ThreadBrief.Params) throws -> ThreadBrief.Result`

- [ ] **Step 1: Write the failing tests**

`ThreadBriefTests`, built the way `SessionTests.answersAnApprovalExactlyOnce` builds its rig and reaches a pending command approval with the fake Codex:

```swift
@Test func aBriefListsTheThreadsPendingRequestsOldestFirst()
// one pending approval → result.threadId == thread.id; requests.count == 1; kind == .commandApproval;
// payload["request"]["command"] == "ls -la"; payload["request"]["cwd"] == "/tmp"; state == .pending;
// nativeRequestId and adapterGeneration equal those of thread.read's request
@Test func anAnsweredRequestLeavesTheBrief()            // after request.respond(.allowOnce) → requests.isEmpty
@Test func aBriefChangesNothing()
// thread.read before and after two thread.brief calls: thread (readTurnId, activity), turns and items equal
@Test func aMissingOrDeletedThreadIsNotFound()           // unknown id, and a thread after thread.delete → .notFound
```

In `ConversationCommandTests`: `ThreadBrief.Params` and `.Result` round-trip through JSON, and `Tests/Fixtures/sidebar/brief.json` decodes as `ThreadBrief.Result` with seven pending requests in this order (the fixture is written in this step, with payloads shaped as the adapters store them; read `CodexEvents.requestOpened`, `ClaudeEvents`' request payload and `AsyncQuestions.requestPayload` for the shapes):

1. `command_approval`, answerable, `request: { command: "npm test", cwd: "/Users/dev/app", reason: "Run the unit tests" }`
2. `command_approval`, answerable, a 120-character command, no reason
3. `file_change_approval`, answerable, `request: { path: "Sources/App/Main.swift" }`
4. `file_change_approval`, answerable, `request: { fileChanges: { "a.swift": {}, "b.swift": {}, "c.swift": {} } }`
5. `tool_permission`, answerable, `request: { toolName: "WebFetch" }`
6. `user_question`, answerable, one question "Which environment?" with options "Staging" and "Production"
7. `user_question`, an async question (`AsyncQuestions.requestPayload`) titled "Ship it?" with options "Yes" and "No"

The existing test that walks `Method.allCases` for `isMutation` must still pass with `thread.brief` not a mutation.

- [ ] **Step 2: Run them and see them fail to compile**

Run: `swift test --filter "ThreadBriefTests|ConversationCommandTests"`
Expected: compile errors naming `ThreadBrief` and `threadBrief`.

- [ ] **Step 3: Implement**

`threadBrief` reads the thread (`db.thread(id:)`, `.notFound` when missing or `userDeletedAt != nil`, in `threadRead`'s words) and returns `db.pendingRuntimeRequests(threadId:)`. It reconciles nothing, loads no history and marks nothing read. Route it in `Router` beside `.threadRead` and add `.threadBrief` to `Router.needsAccount` (`AccountManagerTests`' walk of every method expects `signed_out` from it). `RelayExecutor` and `MirrorTransport` are not touched: the phone's transport answers an unknown method `unsupported_capability` by its `default`.

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test --filter "ThreadBriefTests|ConversationCommandTests|AccountManagerTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/WorkspaceProtocol/Commands.swift Sources/Coordinator/SessionService.swift Sources/Coordinator/Router.swift Tests/Fixtures/sidebar/brief.json Tests/WorkspaceProtocolTests/ConversationCommandTests.swift Tests/CoordinatorTests/ThreadBriefTests.swift
git commit -m "feat(coordinator): thread.brief, a thread's pending requests with no side effects"
```

---

### Task 2: The model's briefs

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Briefs.swift`
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift`
- Test: `Tests/WorkspaceUITests/SidebarBriefTests.swift` (new)

**Interfaces:**
- Consumes: `ThreadBrief` (Task 1); `pendingRequestTargets`, `requestTargetRevision(of:)`, `projectRequests`, `applyRequestTarget`, `settle`, `forgetWorkspace`, `reconcileAfter` (existing).
- Produces:
  - ```swift
    struct BriefKey: Equatable { var lastActivityAt: String?; var epoch: Int }
    struct StoredBrief: Equatable { var requests: [RuntimeRequest]; var key: BriefKey }
    extension WorkspaceModel {
      /// A thread whose state is approve or reply, not archived and not deleted.
      static func wantsBrief(_ thread: ConversationThread, state: ThreadState) -> Bool
      func brief(for threadId: String) -> StoredBrief?
      /// Drops briefs no thread wants and starts a read for each wanted thread whose key changed.
      func refreshBriefs()
      func readBrief(threadId: String) async
    }
    ```
  - Stored on `WorkspaceModel`: `internal(set) var briefs: [String: StoredBrief]` (observed), and, `@ObservationIgnored`, `briefEpochs: [String: Int]`, `briefReads: [String: BriefKey]` (in flight) and `briefFailures: [String: BriefKey]`.

**The rules:**
- A thread's key is its `activity?.lastActivityAt` and its epoch. The epoch is bumped where a request of the thread opens, resolves or expires (`applyRequestTarget` returning true) and where `settle` retires one. A detail read does not bump it.
- `refreshBriefs` does nothing while `relaysThroughHub` or while `link != .ready`. It is called from `threads.didSet` (after `holdSelectedCard`), after a request event is applied, after `settle`, and at the end of `reconcileAfter`, which first clears `briefFailures`.
- `readBrief` sends `thread.brief` straight through the client: it never sets `busy`, `lastError` or `lastFailure`. It notes the thread's `requestTargetRevision` and key before the await. After it: a reply for another account generation or client, or for a thread that no longer wants a brief, is dropped; a reply whose key has changed is dropped and `refreshBriefs` runs again; a reply taken at an older `requestTargetRevision` is dropped the same way. Otherwise the reply's pending requests of that thread replace the thread's entries in `pendingRequestTargets` (the same recording `projectRequests` does when its revision is current; share one helper) and the brief is stored. It never touches `detail` and never bumps `requestTargetRevisions`.
- A failed read is remembered against its key in `briefFailures` and not retried until the key changes or the model reconciles. The card then stays in its fallback form.
- `forgetWorkspace` empties all four stores.

- [ ] **Step 1: Write the failing tests**

`SidebarBriefTests` (`@Suite(.serialized) @MainActor`), with `ScriptedTransport` and the `connected` helper as `SidebarModelTests` uses them; script `thread.brief` replies per thread:

```swift
@Test func aBlockedThreadGetsABrief()
// a thread in approve arrives in the list → one thread.brief for it; brief(for:)?.requests == the reply's
@Test func onlyBlockedThreadsAreRead()
// working, finished, quiet, failed and archived threads → no thread.brief; a deleted blocked thread → none
@Test func aBriefMakesItsRequestsAnswerable()
// no thread.read ever sent for the thread; before the brief canAnswer(request) == false; after it true,
// and respond(requestId:decision:.allowOnce) sends request.respond with that id
@Test func aRequestEventReadsTheBriefAgain()
// runtimeRequestOpened for the thread → a second thread.brief; the stored brief has both requests
@Test func aBriefReadOvertakenByARequestEventIsDropped()
// hold the reply; deliver runtimeRequestResolved for its request; release the reply → not stored, the
// resolved request is not in pendingRequestTargets, and one more thread.brief was sent
@Test func answeringTheFirstRequestShowsTheNext()
// brief with two requests; respond to the first, reply resolved → a new read; brief.requests == [second]
@Test func aThreadThatStopsBeingBlockedDropsItsBrief()
@Test func newActivityInABlockedThreadReadsAgain()         // lastActivityAt changes, state still approve
@Test func aFailedReadIsNotRepeatedUntilSomethingChanges()
// the reply is an error → no brief, lastError == nil, busy == false; a further threads update with the
// same key sends nothing; a request event sends one more
@Test func aBriefReadNeverRestoresTheOpenThreadsSettledCard()
// the thread is open; its request is answered and settled; a brief reply taken before the answer arrives
// late → detail.requests stays empty and the request stays unanswerable
@Test func thePhoneNeverReadsBriefs()                      // relaysThroughHub → no thread.brief
@Test func signingOutForgetsBriefs()
```

- [ ] **Step 2: Run them and see them fail to compile**

Run: `swift test --filter SidebarBriefTests`
Expected: compile errors naming `brief(for:)` and `refreshBriefs`.

- [ ] **Step 3: Implement** the interfaces and rules above.

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test --filter "SidebarBriefTests|SidebarModelTests|RequestAnswerTests"`
Expected: all pass (the last two prove the existing request identity rules are unchanged).

- [ ] **Step 5: Commit**

```bash
git add Sources/WorkspaceUI/Sidebar/WorkspaceModel+Briefs.swift Sources/WorkspaceUI/WorkspaceModel.swift Tests/WorkspaceUITests/SidebarBriefTests.swift
git commit -m "feat(sidebar): the model keeps a brief for each blocked thread"
```

---

### Task 3: A card's words and buttons, as a pure function

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/CardContent.swift` (move `CardContent` and `CardButton` out of `SidebarCard.swift`)
- Modify: `Sources/WorkspaceUI/Sidebar/SidebarCard.swift` (only what the move and the new cases need to compile: the new buttons call `open()` for now)
- Test: `Tests/WorkspaceUITests/CardContentTests.swift` (new)

**Interfaces:**
- Consumes: `RequestChoices.protocolChoices(_:now:)`, `RequestChoices.isMultiSelect`, `AsyncQuestions` (existing); `Tests/Fixtures/sidebar/brief.json` (Task 1).
- Produces:
  - ```swift
    enum CardButton: Equatable {
      case open, review, answer                       // each opens the thread
      case allowOnce(requestId: String)
      case deny(requestId: String)
      case choice(requestId: String, questionId: String, label: String)
      var title: String      // "Open", "Review", "Answer", "Allow once", "Deny", the choice's label
      var isPrimary: Bool    // open, review, answer, allowOnce
    }
    struct CardContent: Equatable {
      var ask: String; var chip: String?; var directory: String?; var more: Int
      var buttons: [CardButton]
      /// The request the card shows, whose progress and refusal it draws.
      var requestId: String?
      static func fallback(reason: String) -> CardContent
    }
    /// How the request's connection takes an answer.
    enum CardRuntime: Equatable {
      case harness                          // Codex, Claude
      case prompt(supported: Bool)          // an agent-protocol prompt; supported: a B4 peer's `protocol.prompt.` request
      case historical                       // B4: read-only
    }
    extension CardContent {
      static let chipColumns = 24
      static func chipLines(_ command: String) -> Int      // greedy wrap at chipColumns, a longer word broken
      static func of(
        state: ThreadState, reason: String, requests: [RuntimeRequest]?, runtime: CardRuntime,
        canAnswer: Bool, now: Date
      ) -> CardContent
    }
    ```

**The rules `of` follows, in order:**

1. `state == .failed` → "The turn failed.", Open. (No brief is needed.)
2. `requests == nil` (no brief yet, or it could not be read) → `fallback(reason:)`.
3. `requests` empty → "Waiting for your reply.", Open.
4. The request shown is the oldest that is not an async question, else the oldest async question. `more` is the count of the others. `requestId` is its id.
5. `runtime == .historical` → the ask by the table below, Open.
6. By kind, where *deniable* means `payload.answerable == true && canAnswer`:

| The request | Ask | Chip, directory | Buttons |
|---|---|---|---|
| `commandApproval`, harness | `request.reason` when not empty, else "Wants to run a command." | `request.command`; `request.cwd` | deniable and the command has no line break and `chipLines(command) <= 2` → Allow once, Deny; deniable otherwise → Review, Deny; not deniable → Open |
| `fileChangeApproval`, harness | "Wants to change " + `request.path`; else "Wants to change N files" from the count of `request.fileChanges`; else "Wants to change files." | none | deniable → Review, Deny; else Open |
| `toolPermission`, harness | "Wants to use " + `request.toolName`, else "Wants to use a tool." | none | deniable → Review, Deny; else Open |
| any kind, `.prompt` | `payload.detail` when not empty, else "Needs your attention." | none | `supported` and `canAnswer`: `protocolChoices(request, now:)` holds a deny labelled "Deny" → Review, Deny; holds any other choice → Review; otherwise Open |
| `userQuestion` (async or not) | the first question's text (`title` for async, `question` otherwise), else "Has a question for you." | none | exactly one question, `canAnswer`, not multi-select, not `isOther`, not `isSecret`, two or three options with no empty label, and the labels' characters total at most 20 for two and 16 for three → a `choice` per option; any other question with `canAnswer` → Answer; else Open |
| `elicitation`, `unknown` | `payload.detail` when not empty, else "Needs your attention." | none | Open |

The design's table lists "one the app cannot answer" under Review and Deny; a Deny that cannot be sent is not offered, so such a request offers Open, by the design's later rule for a thread that cannot be answered right now.

- [ ] **Step 1: Write the failing tests**

`CardContentTests` (`@Suite @MainActor`), reading the fixture's seven requests by position:

```swift
@Test func aFailedThreadSaysSoAndOffersOpen()
@Test func noBriefIsTheFallback()                          // == .fallback(reason: "Waiting for your approval")
@Test func noRequestIsWaitingForYourReply()
@Test func aShortCommandOffersAllowOnceAndDeny()
// fixture 1 → ask "Run the unit tests", chip "npm test", directory "/Users/dev/app",
// buttons [.allowOnce(id), .deny(id)], requestId == id, more == 0
@Test func aCommandWithNoReasonSaysWantsToRunACommand()
@Test func aLongCommandOffersReview()                      // fixture 2 → [.review, .deny(id)], chip still set
@Test func aCommandWithALineBreakOffersReview()
@Test func chipLinesWrapsAtTwentyFourColumns()
// "" → 1; 24 characters → 1; 25 with no space → 2; 48 with no space → 2; 49 → 3;
// "aaaaaaaaaaaaaaaaaaaaaaa bbbbbbbbbbbbbbbbbbbbbbbb" (23 + space + 24) → 2
@Test func aFileChangeNamesThePathOrCountsTheFiles()       // fixtures 3 and 4; neither key → "Wants to change files."
@Test func aToolPermissionNamesTheTool()                   // fixture 5 → "Wants to use WebFetch", [.review, .deny(id)]
@Test func aQuestionWithTwoShortChoicesOffersThem()        // fixture 6 → ask "Which environment?", two .choice
@Test func anAsyncQuestionOffersItsChoices()               // fixture 7 alone → ask "Ship it?", choices Yes and No
@Test(arguments: ["several questions", "four options", "multi-select", "isOther", "isSecret",
                  "free text", "labels too long"])
func anyOtherQuestionOffersAnswer(_ variant: String)       // → [.answer]
@Test func theOldestBlockingRequestIsShownBeforeAnAsyncQuestion()
// [async question (older), command approval] → the approval is shown; more == 1
@Test func severalRequestsCountTheRest()                   // the seven → more == 6
@Test func whatCannotBeAnsweredOffersOpen()
// canAnswer false, and answerable false, for a command, a file change, a tool and a question → [.open]
@Test func aHistoricalThreadOffersOpen()
@Test func aPromptOffersReviewAndDenyUntilItExpires()
// supported, allowedDecisions [once, deny], expiresAt in the future → [.review, .deny(id)], ask == detail;
// expiresAt in the past → [.review]; supported false → [.open]
@Test func theButtonsTitlesAndWeights()                    // titles and isPrimary for all six cases
```

- [ ] **Step 2: Run them and see them fail to compile**

Run: `swift test --filter CardContentTests`
Expected: compile errors naming `CardContent.of` and the new `CardButton` cases.

- [ ] **Step 3: Implement** `CardContent.of`, `chipLines` and the buttons. Keep `SidebarCard` compiling by sending every new button to `open()`; Task 5 wires them.

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test --filter "CardContentTests|SidebarCardTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/WorkspaceUI/Sidebar/CardContent.swift Sources/WorkspaceUI/Sidebar/SidebarCard.swift Tests/WorkspaceUITests/CardContentTests.swift
git commit -m "feat(sidebar): a card's ask and buttons as a pure function of the thread's brief"
```

---

### Task 4: Answers with their own progress and refusal

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`respond`, `answer`, `decline`), `Sources/WorkspaceUI/SendState.swift`, `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift`
- Test: `Tests/WorkspaceUITests/SidebarAnswerTests.swift` (new); `Tests/WorkspaceUITests/RequestAnswerTests.swift` (update where it asserts `lastError` after a refused answer)

**Interfaces:**
- Consumes: `brief(for:)` (Task 2); `CardContent.of`, `CardRuntime`, `CardButton` (Task 3); `answerStates`, `ControlState`, `settle`, `requestReplyContext`, `canRespond` (existing).
- Produces:
  - ```swift
    extension WorkspaceModel {
      /// As `canAnswer`, but true while the model is busy or this request's answer is on its way: what
      /// decides which buttons a card has, so they do not change while they are disabled.
      func canAnswerFromList(_ request: RuntimeRequest) -> Bool
      /// What the thread's card says and offers now.
      func cardContent(for thread: ConversationThread) -> CardContent
      /// Sends a card's answer. `.open`, `.review` and `.answer` do nothing here.
      func answerFromList(_ button: CardButton) async
    }
    ```

**The rules:**
- On the Mac (`!relaysThroughHub`), `respond`, `answer` and `decline` share one local path. It sets `answerStates[id] = .waiting` and `busy`, sends `request.respond` with `Self.mutation()`, and then: on a reply clears the state and `lastError` and calls `settle`; on `staleRuntimeRequest` clears the state and says nothing; on any other error sets `answerStates[id] = .failed(Self.describe(error))` and `lastFailure`, and leaves `lastError` as it was. The thread's own request card already draws `answerStates` (`answerState`), so it shows the same words. The relay path is unchanged.
- `cardContent(for:)` gathers `state(of:)`, `reasonLine(for:)`, `brief(for:)?.requests`, the runtime from the thread's connection (`.b4` → `.historical`; `.agentProtocol`, or a request id with the prefix `protocol.prompt.`, → `.prompt(supported:)` as `RuntimeRequestCard.protocolPrompt` decides it; else `.harness`), `canAnswerFromList` of the request that will be shown, and `now()`.
- `answerFromList`: `.allowOnce` → `respond(requestId:decision: .allowOnce)`; `.deny` → `respond(requestId:decision: .deny)`; `.choice` → `answer(requestId:answers: [questionId: [label]])`, which for an async question is sent as a message by the coordinator, as from the thread's card.
- An answer from a card is the owner's own action: it starts no arrival for that thread.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func allowOnceFromACardSendsTheThreadsOwnAnswer()
// request.respond with the request's id and decision allow_once, once; after the reply the card's
// content no longer shows that request
@Test func aChoiceAnswersTheQuestion()                     // answers == [questionId: [label]]
@Test func aChoiceAnswersAnAsyncQuestionTheSameWay()
@Test func whileAnAnswerIsOnItsWayTheButtonsStayAndTheStateIsWaiting()
// hold the reply: answerStates[id] == .waiting; cardContent(for:).buttons unchanged; canAnswer false
@Test func aSecondPressWhileWaitingSendsNothing()
@Test func aRefusedAnswerIsShownOnTheRequestNotTheWindow()
// the reply is an error (not stale) → answerStates[id] == .failed(words); lastError == nil;
// cardContent(for:).buttons are back
@Test func aStaleAnswerSaysNothing()                       // staleRuntimeRequest → answerStates[id] == nil, lastError == nil
@Test func theThreadsOwnCardRecordsTheSameState()          // respond(requestId:decision:) from the open thread, refused
@Test func answeringFromACardStartsNoArrival()
@Test func aThreadWithNoRuntimeOffersOpen()                // runtimeUnavailableReason != nil → buttons == [.open]
@Test func openReviewAndAnswerSendNothing()
```

- [ ] **Step 2: Run them and see them fail**

Run: `swift test --filter SidebarAnswerTests`
Expected: compile errors naming `answerFromList` and `cardContent(for:)`.

- [ ] **Step 3: Implement.** Update `RequestAnswerTests` where a refused local answer was expected in `lastError`.

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test --filter "SidebarAnswerTests|RequestAnswerTests|AsyncQuestionCardTests|SidebarBriefTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/WorkspaceUI/WorkspaceModel.swift Sources/WorkspaceUI/SendState.swift Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift Tests/WorkspaceUITests/SidebarAnswerTests.swift Tests/WorkspaceUITests/RequestAnswerTests.swift
git commit -m "feat(sidebar): answers from the list, with their own progress and refusal"
```

---

### Task 5: The card draws its brief

**Files:**
- Modify: `Sources/WorkspaceUI/Sidebar/SidebarCard.swift`, `Sources/WorkspaceUI/Sidebar/SidebarList.swift`
- Test: `Tests/WorkspaceUITests/SidebarCardTests.swift` (add), `Tests/WorkspaceUITests/SidebarViewsTests.swift` (add)

**Interfaces:**
- Consumes: `cardContent(for:)`, `answerFromList(_:)`, `answerStates` (Task 4); `SidebarMotion.animation(reduceMotion:)` (existing).
- Produces: `SidebarCard` drawing all of `CardContent`. `SidebarList` computes each card's content once (`model.cardContent(for:)`), passes it to the card, and includes the contents in the value its `.animation` watches, so a card that grows or shrinks moves its neighbours with the list's easing.

**What the card draws, under the header, each indented as the ask is:**
1. The ask, as now.
2. The chip, when `chip != nil`: 4 pt under the ask, the command at mono 10.5 pt in ink with `lineLimit(2)`, padding 6 pt horizontal and 4 pt vertical, on `LLA.Color.surface` at radius 6.
3. The directory, when set: 3 pt under the chip, "in " and the path, 10.5 pt, `subtle`, one line, `truncationMode(.head)`.
4. "and N more", when `more > 0`: 2 pt under what is above it, 10.5 pt, `subtle`.
5. The buttons, 8 pt under, 4 pt apart. Open, Review and Answer call `open()`. The others call `model.answerFromList`. While `answerStates[requestId] == .waiting` or `model.busy`, the answer buttons are disabled; the one that was pressed (card `@State`) shows a `ProgressView().controlSize(.mini)` before its title.
6. The refusal, when `answerStates[requestId]` is `.failed` or `.notConfirmed`: its `label`, 6 pt under the buttons, 10.5 pt, `muted`, up to two lines.

**Accessibility:** the card stays one element. Its label is the thread's label, then the ask, then the command and "in" the directory when there is a chip, then "and N more", then the refusal. Each button is a named action with the button's title; "Hide card" stays; the default action still opens the thread.

- [ ] **Step 1: Write the failing tests**

In `SidebarCardTests`, with the file's own hosting and pixel helpers:

```swift
@Test func aCommandCardDrawsTheChipAndTheDirectory() async throws
// content with chip and directory → taller than the same card without by the chip's and the line's heights
@Test func aCommandThatFitsTheRuleIsDrawnUncut() async throws
// for 48 characters with no space, and for "aaaaaaaaaaaaaaaaaaaaaaa bbbbbbbbbbbbbbbbbbbbbbbb": the chip's
// height with lineLimit(2) equals its height with no limit. If either fails, lower
// CardContent.chipColumns until both pass and correct chipLinesWrapsAtTwentyFourColumns to the new number.
@Test func theDirectoryIsCutAtItsHead() async throws
@Test func andNMoreAddsOneLine() async throws
@Test func twoAndThreeChoicesFitOnOneRow() async throws
// ["Staging", "Production"] and ["Yes", "No", "Maybe later"] → every button on one row, inside the card
@Test func denyIsNotDrawnInTheDangerColour() async throws
@Test func aWaitingAnswerDisablesTheButtonsAndShowsProgress() async throws
@Test func aRefusalIsDrawnUnderTheButtons() async throws
@Test func theCardSpeaksItsCommandAndOffersItsButtonsAsActions() async throws
// label contains the ask, "npm test" and "in /Users/dev/app"; actions are Allow once, Deny, Hide card
@Test func noCardButtonUsesTheThreadCardsIdentifiers() async throws
```

In `SidebarViewsTests`:

```swift
@Test func theListEasesWhenACardsContentChanges() async throws
// the value the list's animation watches differs between a card's fallback and its brief's content
@Test func theListGivesEachCardItsModelsContent() async throws
```

- [ ] **Step 2: Run them and see them fail**

Run: `swift test --filter "SidebarCardTests|SidebarViewsTests"`
Expected: the new tests fail.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test --filter "SidebarCardTests|SidebarViewsTests|ListSnapshotTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/WorkspaceUI/Sidebar/SidebarCard.swift Sources/WorkspaceUI/Sidebar/SidebarList.swift Tests/WorkspaceUITests/SidebarCardTests.swift Tests/WorkspaceUITests/SidebarViewsTests.swift
git commit -m "feat(sidebar): the card draws its command, its buttons, and an answer's progress and refusal"
```

---

### Task 6: Captures, the running app, and the records

**Files:**
- Modify: `Tests/WorkspaceUITests/ListSnapshotTests.swift` (the capture test), `docs/milestones.md`, `AGENTS.md` (the Layout section's sidebar paragraph)
- Create: `docs/screenshots/sidebar-cards-light.png`, `docs/screenshots/sidebar-cards-dark.png`, `docs/verification/2026-12-21-sidebar-brief-and-answers.md`, `docs/decisions/D-NNN-sidebar-brief-and-answers.md`

- [ ] **Step 1: Captures.** Add `ListSnapshotTests.theMacSidebarsCardsShowTheirAsks`: one 240 pt column, light and dark, with six cards given their content directly (a short command with Allow once and Deny; a long command with Review and Deny; a file change; a question with two choices; a card with a refusal under its buttons and "and 2 more"; a failed card), each with a fixed `CalloutEdgeFrame`. Render with `B4APP_SNAPSHOT_DIR=<dir> swift test --filter theMacSidebarsCardsShowTheirAsks`, copy the two files to `docs/screenshots/`, and look at both enlarged: every text uncut where the rules say it fits, the chip's fill distinct from the card's in both appearances, no danger colour.

- [ ] **Step 2: The gate.** Run and record the result of each:

```bash
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'
git ls-files -z 'Sources/*.swift' 'Tests/*.swift' 'Apps/*.swift' Package.swift | xargs -0 swift format lint --strict
./Scripts/test-ios-layout.sh
Scripts/docs-index.sh --check
```

and CI's three `swift test` processes, one after another (the pattern is the "Test" step of `.github/workflows/ci.yml`). Never the whole `swift test` in one process.

- [ ] **Step 3: The running Mac app.** On a scratch root (`B4APP_DATA_DIR` and `B4APP_RUNTIME_DIR` under `$TMPDIR`, never the owner's data) with the fake Codex, as the first plan's gate record describes (`docs/verification/2026-12-20-mac-sidebar-shape.md`, "The running Mac app"), look at and record: a card growing from its fallback to its brief; Allow once from a card, with the card leaving; Deny; a choice answering a question; a second request taking the card's place; a refused answer, if the fake can produce one (if it cannot, say so: Task 4's test is then the only evidence); a thread answered in the detail while its card shows; both appearances. Changing a system setting, approving a permission prompt and running XCUITest locally are the owner's: say what was not seen.

- [ ] **Step 4: The records.** The decision's number is taken when the pull request opens (`Scripts/docs-index.sh --next`); until then name the file with the next free number and say so in it. It amends D-341 (a card's content and controls) and records: `thread.brief` and that it is not relayed; the brief store and when it is read; that the Mac's own answers now keep per-request progress and refusal and no longer write a refusal to the window's error line (the thread's card included); the rule for which request a card shows; the chip's fit rule and the choices' budget; that a request that cannot be answered offers Open where the design's table said Review and Deny; and that the brief's working turn and excerpt are the third plan's. The gate record follows the first plan's shape. Update `docs/milestones.md` and the sentence in `AGENTS.md` that says cards show the list's status phrase and Open until the brief lands.

- [ ] **Step 5: Commit**

```bash
git add Tests/WorkspaceUITests/ListSnapshotTests.swift docs/screenshots/sidebar-cards-light.png docs/screenshots/sidebar-cards-dark.png docs/verification/2026-12-21-sidebar-brief-and-answers.md docs/decisions/ docs/milestones.md AGENTS.md
git commit -m "docs: record the sidebar's brief and answering cards"
```
