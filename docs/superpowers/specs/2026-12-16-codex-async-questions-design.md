# Codex's async questions as cards that need the owner — design

Date: 2026-12-16. Owner-approved choices are marked **(owner)**; calls made in the design are marked **(call)**. Background and probes: `docs/proposals/2026-12-16-codex-questions-to-the-owner.md` (PR #339). The mockups are in `.superpowers/brainstorm/` (local, not committed): `placement.html`, `attention.html`, `floating-dismiss.html`, `tab-strip.html`.

## Intent

Current Codex (0.178.0) asks the owner through `request_user_input_async`. The question arrives as an `agentMessage` with `delivery: "async"`, a `questions` list and the questions in `text`. Codex doesn't wait for a reply: it waits about 30 seconds, then carries on with a stated assumption. The answer is an ordinary user message.

Today the app draws that question as plain text, and nothing marks the thread as needing the owner.

The owner's view: "your input is necessary" is how b4app decides priority and attention. So a Codex question must:
- draw as a card the owner can answer from either device;
- put the thread in the "needs your reply" state;
- count toward the badge;
- send a push;
- stay that way until the owner deals with it.

The app stays opinionated: Codex's async questions, as the latest release does them, are the way forward **(owner)**.

## Goals

- **A card.** Codex's async question shows as a card with the options, the first one preselected, and free text always available. One Send answers every question in the card.
- **Attention.** While the question is open, the thread reads "Needs your reply" (`ThreadState.reply`), counts toward the badge, and sends the "Has a question for you" push. All three already exist for pending questions.
- **What ends it** **(owner, option A)**. Only the owner ends a question, by Send or Dismiss (or by sending any message); nothing closes it on its own **(owner)**:
  - sending its answer;
  - sending any message to the thread;
  - **Dismiss**, which ends it without sending anything **(owner)**. Always on the card, beside Send.
  - **Swiping away its iPhone notification**, which counts as Dismiss for that question **(owner)**. See [Swiping away the notification](#swiping-away-the-notification).

  Codex moving on doesn't end it, the turn ending doesn't, and hiding the card doesn't.
- **Placement** **(owner, option B)**. The card floats over the transcript just above the composer. "Hide" tucks it into a chip in the bar under the composer, and tapping the chip brings it back.
- **The iPhone's tab strip** **(owner, option A)**:
  - The strip shows the tab you're on, as a filled pill in its place among the others.
  - This thread's alerts lead the strip, starting with the hidden question.
  - The strip shows even with a single tab.
- **The upgrade.** Move the app to Codex 0.178.0:
  - regenerate the schema;
  - update the `docs/compatibility.md` row;
  - add `fake-codex.py` scenes;
  - add opt-in live tests and a gate record.
  - Record the decision with a number taken at PR time.

## Non-goals

- Plan mode for Codex threads, and the `default_mode_request_user_input` flag **(owner: "historical")**.
- A second notification while a question is open, or a reminder.
- Changing approval cards: they stay docked as today and can't be hidden **(call)**.
- Moving the Background capsule (D-310) or background-task alerts into the strip **(call)**. The strip's alert slot is built general, but this change fills it only with the hidden question; the rest is a follow-up.
- Answering a Codex question from the CLI beyond what `request respond` already offers.

## Anti-goals

- A question that silently stops needing the owner because Codex moved on.
- A second, parallel attention path (new synced counts, new push keys) beside pending requests.
- A card that sends a message the owner didn't see: Send always shows what will be sent, as the card's own selections.

## Constraints

- **Layering:**
  - `WorkspaceProtocol` and `WorkspaceClient` stay Foundation-only.
  - The UI touches only `WorkspaceClient`.
  - `SessionService` is the only writer of runtime requests and turns.
- **No changes to synced data:**
  - no coordinator or hub migration, and no new synced column;
  - no relay change.

  Two contained exceptions:
  - The hub's push payload for a question gains `aps.category: "question"`, so `Tests/Fixtures/sync/push.json` changes in both suites.
  - The mirror gains one local, never-synced table for queued dismissals (a mirror schema bump).

  Verified: the row state (`Attention.state(of:)`), the badge (`countsTowardBadge` and the hub's badge SQL), the push (`request_reason("user_question", "pending")` → "Has a question for you"), its withdrawal (`request:<id>` when the request leaves `pending`), the mirror's `stillOutstanding`, and the relayed `request.respond` all key on a pending `runtimeRequests` row of kind `user_question`.
- **Version.** Codex 0.178.0 is the target. The owner's system `codex` is upgraded only with their go-ahead. The desktop app and `~/.codex/config.toml` are never touched.

## Approaches

1. **Record the async question as a pending runtime request (chosen, owner).** The adapter opens a `user_question` request when an async question arrives. The coordinator answers it by sending a message and resolves it. All attention behaviour is reused unchanged; the new parts stay in the adapter, `SessionService` and the card. Cost: this "request" has no native reply, so a few code paths treat it as its own variant.
2. **Keep it a message, and teach attention about it.** A new synced count of open questions, new hub badge and push rules and a new key, migrations in three stores, and new contract fixtures. Truer to the wire, but much larger, and a second attention path (an anti-goal).
3. **Put the async question through the adapter as if it were a blocking request.** Rejected: Codex expects no reply to the item, so a reply has nowhere to go. It's approach 1 with a misleading shape.

## The design

### The wire (Codex 0.178.0)

An `agentMessage` `ThreadItem` with `delivery: "async"` and `questions: [{ title: String, options: [String] | null }]` (`AsyncUserInputQuestion`, `additionalProperties: false`). Its `text` repeats the questions as markdown, and its `phase` was `final_answer` in every probe. The tool's contract:
- the first option is the recommended one and is preselected;
- the UI always allows free text;
- there's no "Other" in the list;
- any reply arrives "as a new user message".

### Adapter (`CodexAdapter`, `CodexEvents`)

- **Opening.** On a live `item/completed` for an `agentMessage` with `delivery == "async"` and a non-empty `questions`, emit the message events as today, then a `runtimeRequestOpened`:
  - kind `user_question`, method `request_user_input_async`, `answerable: true`;
  - `nativeIds`: `requestId` = the item id, plus `threadId`, `turnId` and `itemId`;
  - `request: { async: true, itemId, questions: [{ id: "q<n>", title, options }] }`. The ids are synthetic and positional, as Claude Code's `q0` (D-250-era).
  - Not on `item/started`: the questions are only certain when the item completes **(call)**.
- **History.** Snapshot and history items (`thread/turns/list`, `snapshotItems`) never open requests, so a question read back after a restart is history, not pending.
- **No native reply.** `respond` for an async request throws `unsupportedCapability`: the coordinator never calls it (below), and a stray call is a bug.
- **Sub-agents.** A sub-agent's async question (one with `parentNativeItemId`) is re-addressed to its parent as items are today. Whether it opens a request is left to the builder: open one only if Codex delivers it to the root thread. No probe saw one.

### Coordinator (`SessionService`)

- **Opening.** `runtimeRequestOpened` inserts the row as today, but an async request leaves the turn's status alone: no `running` → `waitingForUser`. The turn keeps running.
- **Answering** (`requestRespond`, for a pending request whose payload has `request.async == true`):
  - **With answers.** Compose the owner's message from the answers: one line per question, "<title> <answer>", in order. Questions with no answer are left out.
  - The message goes through the same path as `turnSend`: a steer while the thread's turn runs (D-277), a new turn otherwise. The thread's stored model and permission apply.
  - The request is resolved, and `runtimeRequestResolved` published, only once the send succeeds (the turn send or steer returns) **(call)**:
    - **The send throws** (a refusal, or a timeout whose outcome is unknown): the request stays pending and the error goes back to the caller. Whatever the existing send path already does with the stored message (a steer marks it `notSent` and publishes it) is unchanged, so the owner sees the failed message, as for a composer send, and the card stays open to try again. No send path is added that writes nothing first.
  - **Decline** (Dismiss): resolve without sending, with `source: "dismissed"`.
  - The phone uses the relayed `request.respond`, so its answers reach the Mac unchanged.
- **Any owner message.** A `turnSend` on a thread that succeeds resolves every pending async request of that thread **(owner, option A)**, with `source: "message"`. A send that throws resolves nothing **(call)**.
- **What doesn't end it:**
  - **The turn ending, stopping or failing.** The paths that expire requests for a turn's end leave async requests pending.
  - **The runtime exiting.** The two `runtime_exited` loops and abandon (`turn.abandon`) skip async requests: the answer is a message, which a new turn can carry.
  - **A coordinator restart.** `SessionService.start()`'s `expireRuntimeRequests(connectionId:)` skips async requests (rule A: only the owner ends a question). After a restart the question is answered like any message; if the thread's turn is still `reconciling`, the send is refused as a composer send would be, and the request stays pending.
  - **Signing out.** The rows stay in the account's database, as every other row does; the question is pending again when the account signs back in.
  - **Deleting the thread** (`ThreadDeleteService`) still clears them, as today.
- **Older payloads.** A request whose payload lacks `async` is a blocking request and behaves as today.

### Attention, sync and notifications

These are unchanged by construction:
- **Row state.** A pending question gives `pendingRequests > 0` → `ThreadState.reply` ("Needs your reply"), ranked above working and finished.
- **Badge.** It counts toward the badge (`countsTowardBadge`, the hub's SQL).
- **Push.** The hub's push detection sends "Has a question for you", keyed `request:<id>`, once.
- **Withdrawal.** The push is withdrawn when the request resolves.
- **Phone backstop.** The phone's `MirrorNotifications.stillOutstanding` keeps the notification while the row is pending.

The list row's words don't change: a thread with an open question reads "Needs your reply", as for any pending question **(call)**. The list only holds per-thread counts (`ThreadActivity`), not request payloads, so it can't tell an async question apart without a new field. The words "Codex asked a question" appear only in the open thread's card, chip and strip alert, which read the thread's request rows (`ThreadDetail.requests`). "N questions" counts the questions inside the thread's pending async requests.

### The card (`WorkspaceUI`)

- **What it holds.** A question card (`AsyncQuestionCard`, or an async branch of `RuntimeRequestCard`'s question view **(builder's choice)**) draws every pending async request of the thread, in one card:
  - each question's `title`;
  - its `options` as single-choice rows, the first preselected;
  - an "Or type your own answer…" field that, once typed in, replaces the choice for that question;
  - **Send answer** (primary);
  - **Dismiss**, plain, always shown **(owner)**: it ends the question without sending anything. (Hide, in the header, only tucks the card away; the question stays open.)
  - Several requests in one thread stack inside the one card, each with its own Send.
- **Placement** **(owner)**. Mac and phone: the card floats over the transcript just above the composer, as a raised surface with a shadow. Approval cards keep their docked place. Both can show at once, the approval below the question card.
- **"Codex moved on".** When the request's turn has an item after the question's item, or the turn has ended, the header reads "Codex asked, then went on". A line under the buttons says Codex carried on without an answer and that an answer still reaches it. The words are from `attention.html`, state 2.
- **Hide.** "Hide ⌄" in the card's header tucks it away. It shows again when:
  - the owner taps the chip;
  - a new async request opens in the thread;
  - the owner opens the thread again after leaving it.

  Hidden is per device and per thread, kept in memory, never synced **(call)**.
- **The chip on the Mac.** In the bar under the composer (`ComposerSummaryLine`'s line), leading: a black capsule "Codex asked a question ⌃" (or "N questions"). Tapping it shows the card.
- **The chip on the iPhone.** In the tab strip (below).
- **Answered.** The card goes away when the request resolves. The question stays in the transcript as Codex's message, drawn as today, and the owner's answer follows it as an ordinary user message. The folded one-line question in `attention.html` state 3 is the builder's to decide: today's message drawing is acceptable **(call)**.
- **Sending.**
  - While a send is in flight the card shows the existing `answerStates` line ("Waiting for your Mac…" on the phone).
  - A refusal keeps the card and shows the error the same way.
  - A `restart_required` refusal on a Claude Code thread can't arise here: this is Codex only.

### The iPhone's tab strip (`ThreadTabStrip`, `ThreadTabs`)

This amends D-288 **(owner, option A)**.
- **The current tab.** It's drawn in the strip, in its place among the open tabs, as a filled ink pill with its state mark and title. That replaces the 1 pt hairline. The track keeps it in view as it does the hairline today.
- **Single tab.** The strip shows when there's only the current tab, or when there's an alert, so the owner always sees where they are. It still hides while the keyboard is up.
  - The new-thread composer, with no current tab, keeps today's rule: other tabs only, shown when there are any.
- **Alerts lead the strip.** Before the tabs, accent-filled capsules for the thread on screen. This change has one kind: the hidden question ("? Question", or "? 2 Questions"). Tapping it shows the card.
  - The slot is a small list, so a later change can add background-task alerts. Other tabs' needs show as their state marks, as today.
- **Gestures.** Unchanged: tap a tab to move to it, long-press for Open, Close tab and Close other tabs. Tapping the current tab does nothing.
- **Under the Background page** (D-310). The strip isn't shown there, as today.

### Swiping away the notification

**The rule (owner).** Swiping away the "Has a question for you" notification on the iPhone dismisses that question, exactly as Dismiss on the card does.

**Clear All (owner, accepted).** iOS reports "Clear All" in Notification Centre as a dismissal of each notification it clears, so clearing them in one sweep dismisses every open Codex question among them. Those threads stop needing the owner, their badge count drops, and Codex is sent nothing. The owner chose this knowing it.

**Only the question's own notification.**
- **The hub.** It puts `aps.category: "question"` on question pushes (`Reason::Question`) and on nothing else, so the other kinds of push get no custom dismiss action: approval, reply, turn failed, task.
  - This change is in `b4hub-core/src/push.rs` `payload`, with the `payloads` cases in `Tests/Fixtures/sync/push.json` and both suites.
- **The phone.** It registers a `UNNotificationCategory` "question" with `.customDismissAction` (at launch, beside the authorisation request in `MirrorHost`).
- **The dismiss handler.** In `AppDelegate`, on `UNNotificationDismissActionIdentifier`, the handler acts only when all of these hold; otherwise it does nothing:
  - the notification's `key` is `request:<id>`;
  - the mirror has that request;
  - it is `pending`;
  - its kind is `user_question`;
  - its payload is an async question (`request.async == true`).
- **What isn't dismissed (call).** A Claude Code or other blocking question isn't dismissed by a swipe. Its answer reaches a waiting runtime, and the owner's rule was about Codex's questions.
- **Withdrawals.** A notification the app removes itself (withdrawal, the backstop) never triggers the action, since iOS reports only the owner's own dismissal.

**Durable, even offline (call).** The phone answers through the relay, which needs the hub and the Mac. A swipe may come with the app in the background, offline, or with the Mac asleep. So:
- **Recording.** The handler records the dismissal in the mirror's local `questionDismissals` table (`requestId` primary key, `threadId`, `createdAt`; never synced, cleared with the mirror at log-out) before anything else. It then completes the notification callback.
- **Effect on the phone.** From that moment the phone treats the question as dismissed:
  - the card and the strip alert don't show it;
  - the backstop badge (`needsYouCount`) and `stillOutstanding` leave it out.
  - That lasts until the synced row leaves `pending`, at which point the queue entry is removed.
- **Flushing.** A flusher (in `WorkspaceMirror`, beside `MirrorRelay`) sends each queued entry as a relayed `request.respond` with `decline: true`. It runs:
  - right after recording, inside a background task if the app was woken for the dismissal;
  - whenever the relay link connects and reports the Mac online;
  - at every foreground and background refresh.
- **Outcomes:**
  - **Success, `staleRuntimeRequest` or `notFound`:** the entry is removed. Already answered or gone on the Mac counts as done.
  - **Host offline, link down, timeout or any other error:** the entry stays, and is retried on the next trigger. There's no retry count limit: the queue holds only pending questions, and the synced row leaving `pending` removes the entry anyway.
- **Signing in as another account:** the queue is the mirror's, so it goes with the mirror.

**What the Mac does.** The coordinator treats a relayed decline as Dismiss: it resolves with `source: "dismissed"` and sends Codex nothing. The hub then withdraws the push from the owner's other devices.

### Upgrade to Codex 0.178.0

- **Schema and docs.** Regenerate the schema (`codex app-server generate-json-schema --experimental`) and update `CodexProtocol`'s header and `docs/compatibility.md`: version, live-tested methods, the async question.
- **Minimum version (owner).** The adapter's minimum becomes 0.178.0 (`CodexInspector.minimumVersion`). An older `codex` is reported `incompatible` ("older than the tested minimum"), as an old Claude Code is. The fake Codex reports 0.178.0. Code and tests that exist only for pre-0.178 behaviour are dropped where 0.178.0 is shown not to need them; a 0.166 quirk the adapter handles stays until a live check on 0.178.0 shows it gone.
- **The owner's `codex`.** The upgrade itself is the owner's go-ahead, asked in the session before any live test against it.
- **Fixtures.** `fake-codex.py` scenes:
  - an async question with options;
  - a free-text one;
  - two in one turn;
  - Codex moving on after the question (more items, then the turn completes);
  - a steered answer echoed as a `userMessage`.

## Testing

- **Adapter.** An async item opens exactly one `user_question` request with the payload above. `item/started` and history items open none. A plain `agentMessage` opens none. `respond` on an async request throws.
- **Coordinator.** Against the fake and the test PostgreSQL:
  - opening leaves the turn `running`;
  - answering while running steers, stores the message, resolves with `source: "user"` and publishes;
  - answering after the turn starts a new turn;
  - a refused send leaves the request pending;
  - Dismiss resolves without a message;
  - any `turnSend` resolves the thread's async requests;
  - the turn ending, a runtime exit and abandon leave them pending;
  - thread delete clears them;
  - a blocking `user_question` still behaves as before.
- **Attention.** A thread with a pending async request reads `reply` and counts toward the badge. The existing fixtures already cover the kind; one `Attention` unit case is added naming the async payload.
- **UI.**
  - `WorkspaceModel` tests: the composed answer text, the hidden state and its re-show rules, and the chip's words.
  - Layout tests on iOS (`./Scripts/test-ios-layout.sh`): the strip shows the current tab and leads with the alert; single-tab visibility.
  - Mac snapshot coverage as the project does today.
- **Notification dismissal:**
  - **Hub:** question payloads carry the category, others don't (`push.json` both suites).
  - **Phone (`WorkspaceMirrorTests` and a unit-tested handler function, not `AppDelegate` itself):**
    - the filter acts only for a pending async `user_question` whose key matches;
    - recording is durable across a reopened store;
    - the effect on the phone hides the card and leaves it out of `needsYouCount` and `stillOutstanding`;
    - flush outcomes: success and stale remove the entry, host offline and timeout keep it, and the next trigger retries;
    - a synced resolve removes the entry;
    - log-out clears the queue.
  - **Fake relay:** the existing `WorkspaceSyncTests` fake hub, with the Mac offline then online.
- **Live, opt-in** (`B4APP_LIVE_CODEX=1`, Codex 0.178.0, `B4APP_LIVE_CODEX_MODEL`). In `CodexRequestsLiveTests`:
  - a Plan-free async question opens a request (prompted to ask), answered by steer within the turn, then resolved;
  - and one left unanswered stays pending after the turn ends.
  - A gate record follows.
- **By hand.** The card, Hide and the chip, and the strip on the Mac and the iPhone Simulator. Light and dark screenshots for `docs/screenshots/`.

## Left to the builder

- Whether the card is a new view or a branch of `RuntimeRequestCard`.
- Exact spacing, shadow and animation of the floating card and chip, within the existing `LLA` theme. No new colours: ink for the chip and current tab, accent for strip alerts, as in the mockups.
- How the projection tells "Codex moved on" (a later item in the turn, or the turn ended).
- The sub-agent case (above).
- Accessibility labels:
  - the chip: "Codex asked a question, show";
  - the strip alert;
  - the current tab: "Current tab".
