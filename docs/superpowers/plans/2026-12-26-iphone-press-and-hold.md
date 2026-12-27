# Press and Hold on the iPhone's Thread List Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Holding a row in the iPhone's and iPad's thread list shows a preview of what its thread asks, does or last said, and the row's menu; a hidden card's row answers its request from that menu, and the card comes back to say how it went.

**Architecture:** The system's `contextMenu(menuItems:preview:)` on the row that is there today. The preview draws `PopoverContent`, the Mac popover's own rule, from the mirror's detailed brief, which the model's brief store reads for a counted peek as it does for a popover. The answers are the hidden card's own (`CardContent`), frozen with the request they were drawn for (`MenuAnswers`) and sent through `answerFromList`. An open menu cannot be changed, so what makes an answer safe is checked when it is pressed, not when it is drawn.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing (Mac unit tests), XCUITest (`Tests/iOSLayout`), SQLite (the mirror).

**Spec:** `docs/superpowers/specs/2026-12-22-iphone-thread-list-design.md`: "Press and hold", "Accessibility", "The thread's brief on the phone". It is approved and binding.

This is the third of three plans for that design. The first (D-347) gave the phone the list, the second (D-350) its cards' asks and answers.

## What the probe showed

The design left one thing to check first. A throwaway screen in the layout harness (never committed) held rows of a `List` on the iPhone 17 Pro Simulator, iOS 26.5:

1. **A preview does fill in after it has appeared, and it grows to fit.** It opens at the size its content has when first drawn (95.7 pt with no words), went to 188 pt when four lines arrived, and pushed the menu down about 83 pt, under the owner's finger.
2. **With its lines reserved** (`lineLimit(4, reservesSpace: true)`) it opened at 188 pt and neither it nor the menu moved when the words came.
3. **An open menu never changes.** Its labels, its disabled items and its closures stay as they were when it opened, though the row under it was drawn again: an item drawn for request 1 still said so, and ran request 1's closure, when the model had moved to request 2.
4. **The menu outlives its row.** After the row left the list the menu stayed open and its item still ran. An item that turned the row into a card at the top closed the menu and moved the list without a visible jump.
5. **There is time to read ahead.** A row's button is pressed from touch-down, and the preview is first drawn about 0.6 s later. A read started at the touch was in before that.
6. The preview gets the system's environment (text size, light or dark) but none of the list's own values.
7. **On its side the phone cut it.** In the one run that turned, a 370 by 188 pt preview got a 281 by 143 pt container, both 0.76 of what it asked for, and its content was not scaled with it: the ends of every line and the first and last lines were cut off. In three later runs, meant to try a cure, the Simulator would not turn, so none has been tried. At the largest text upright, 370 by 468 pt was drawn whole.

So the preview opens at a size that already has room for the details, as the design says, and never changes size; and the details are read from the touch, so that room is seldom seen empty.

## Global Constraints

- **The Mac changes in one place only:** "No messages yet" is no longer said of a thread whose first turn is known and not read yet (Task 2). Every other Mac number, picture, request sent and test stays.
- **One set of rules.** What the preview says is `PopoverContent.of`; what the menu offers is `CardContent.of`'s buttons that answer (`CardButton.answers`); whether one can be pressed is `SidebarCard.disables`; an answer goes through `answerFromList`. No second rule.
- **No hub change, no migration, no new relayed method, no new synced field.** `thread.brief` is served by the mirror, marks nothing read and never moves the relay's watch off the open thread.
- **An answer from the menu is sent only if**, when it is pressed: no thread covers the list; neither the list's hold nor the row's own is on; the thread still asks the same request (thread, native id, generation) in the same words, with the same command and buttons; and `canPressInList` says so. Otherwise nothing is sent, and the answer is never kept or tried again. If the thread still asks the very same thing, the card comes back all the same, so the owner sees it is unanswered; only when the request has gone or changed is nothing said and the card left as it was.
- **An open preview never changes size and an open menu never moves.** The preview fills in at most once, into room it already has.
- **Numbers:** the preview is as wide as a card (`listRoom` width less 2 × 16) and never wider than 400 pt; its padding is 16 on every side; status line, project and connection 12.5/16 in `subtle`; title 17 semibold, at most 2 lines (3 at accessibility sizes); body 15/20 in `muted`, at most 4 lines, a question the card draws whole not cut; spaces above title 3, body 4, chip 8, last line 8. The sizes are `SidebarMetrics.phone`'s and the spaces and line counts the Mac popover's; only the 400 and the 16 are new.
- **Times:** a hold 1 s (`AnswerHold.interval`); a read ahead lasts 2 s, on the model's `clock` (`sleeper(_:)`).
- **Words:** none are new. "Allow once", "Deny" and a question's own choices, "Waiting for your Mac…", the refusals of `SendRules.control`, "No messages yet", "Working", "The turn failed.".
- **Menu order:** the answers in a section of their own, then Rename…, Pin, Mark as Unread, Archive, then Delete…. A card's menu stays as it is: Hide card first, no preview.
- `WorkspaceUI` talks only to `WorkspaceClient`. `LLA.Color` only; no danger colour but Delete's. Prompts, commands and replies never reach a log.
- **Before Task 1:** `git fetch origin && git merge origin/main`. Pull request 433 (the Mac's polish) changes `SidebarRow`, `SidebarCard`, `SidebarMetrics` and `SidebarView`; if it is on main the row's spoken label goes through its `SpokenLabel`. Check again before Task 4.
- **This Mac is shared.** Work only in this checkout, on `blove/phone-press-and-hold`. Unit tests: `lockf -k ../locks/swift-2.lock ./Scripts/test-swift.sh --filter '<Suites>'`. Simulator: `B4APP_LAYOUT_DESTINATION='platform=iOS Simulator,id=001FB859-3099-469E-91D1-397BD93FC149' lockf -k ../locks/sim.lock ./Scripts/test-ios-layout.sh`, with `--build-only` first and then `--without-building -only-testing:WorkspaceLayoutTests/<Suite>`. No other Simulator, never the owner's app or data, no download, nothing about the project to an outside service.
- One commit per task, files staged by name, never pushed, stashed, rebased or amended. Trailer: `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. Before each: `swift format lint --strict --recursive Sources Tests Apps Package.swift` is clean.

## Review Focus

1. **The request changes while its menu is open.** The menu still shows the old answers, and pressing one sends nothing, to the new request or the old. Task 3 (`anAnswerDrawnForAnotherRequestAnswersNothing`), Task 4 (`testAMenuOpenWhenItsRequestChangesAnswersNothing`).
2. **The answer is refused, and the row had nowhere to say so.** The card is back, with the refusal and live buttons. Task 3 (`aRefusalShowsOnTheCardThatCameBack`), Task 4 (`testARefusalFromTheMenuShowsOnTheCard`).
3. **The details come late** and move Delete under a finger. Task 4 (`testLateDetailsMoveNothing`).
4. **A menu is still open when the list is covered, held, or its link is down,** and its items look live. Nothing is sent, and the card comes back, unanswered. Task 3 (`aHeldOrCoveredMenuAnswersNothing`, `anAnswerThatCannotArriveIsNotSent`).
5. **A peek outlives its menu or its account:** a brief read for ever, or the next account's peek ended by the last one's timer. Task 2 (`aReadAheadLetsGoByItself`, `aReadAheadOfAnotherAccountEndsNothing`).

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceMirror/{MirrorStore,MirrorTransport}.swift` | a detailed brief that reads only what it says |
| `Sources/WorkspaceUI/Sidebar/PopoverContent.swift` | when a thread is said to have no messages |
| `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Briefs.swift`, `+Sidebar.swift` | peeks on the phone, the read ahead, the content for a width |
| `Sources/WorkspaceUI/Sidebar/WorkspaceModel+MenuAnswers.swift` (new) | what a hidden card's row offers, and answering it |
| `Sources/WorkspaceUI/Sidebar/SidebarPreview.swift` (new) | the preview's view |
| `Sources/WorkspaceUI/Sidebar/{SidebarRow,PhoneThreadList,SidebarMetrics}.swift`, `ThreadRowActions.swift`, `Theme/LLAControls.swift` | the row's menu, press, spoken label and actions |
| `Tests/iOSLayout/UITests/RowPreviewLayoutTests.swift` (new), `Tests/iOSLayout/Harness/` | the hold, on a Simulator |

---

### Task 1: A detailed brief reads only what it says

The open thread's detailed brief reads that thread whole, and its requests twice. Nothing on the phone asked for details until now; holding the row of the thread just left will, since its relayed rows are kept until another thread is opened. (T5 of the triage: read in the code, not reproduced.)

**Files:**
- Modify: `Sources/WorkspaceMirror/MirrorStore.swift` (`briefDetails`), `Sources/WorkspaceMirror/MirrorTransport.swift` (`brief`; its `replyText` moves beside the SQL that says the same)
- Test: `Tests/WorkspaceMirrorTests/MirrorBriefTests.swift`

**Interfaces:**

```swift
/// Rows a relayed event brought that the mirror's own may not have yet.
struct HeldRows {
  var turns: [Turn] = []
  var items: [(item: DisplayItem, completed: Bool)] = []
}
func briefDetails(threadId: String, held: HeldRows = HeldRows()) throws
  -> (turn: Turn?, items: [DisplayItem], reply: String?)
```

Decisions:

- `brief(_:overlay:details:)` reads the requests once, with the empty peek, and the details with one `briefDetails`, under one lock. It never calls the whole `read(_:overlay:)`.
- The merge is the thread read's rule, on fewer rows. The turn: the greatest `(createdAt, id)` of the stored latest and the held ones, the newer `updatedAt` when both have it. An item: a held one that is not stored is added; one that is stored replaces it only if it completed and the stored row's turn is not terminal (nor nil). Order is `(sequence, id)`.
- The reply: the SQL's last reply, leaving out the ids that a held item replaces, against the last held one that counts. Only the held ids' rows are looked up for this.

- [ ] **Step 1: Write the tests**

```swift
@Test func aHeldThreadsBriefReadsOnlyWhatItSays()
  // thread-1 opened, a completed reply and a running step held. store.recordStatements(), a detailed brief:
  // exactly one statement names "runtimeRequests"; none is `turns(threadId:)`'s or `items(threadId:)`'s,
  // so no thread is read whole; the turn, step and excerpt are the ones
  // aBriefsDetailsHaveTheOpenThreadsHeldRows expects
@Test func aHeldRowNeverReplacesAFinalOne()
  // an item of a terminal turn, held with other text, completed: the excerpt is the stored text.
  // An item of a running turn, held but not completed: the stored text. Completed: the held text
@Test func aHeldSubAgentsMessageIsNotTheReply()
  // a held, completed agentMessage with parentNativeItemId, after the reply: the excerpt is the reply
```

- [ ] **Step 2: Run** `lockf -k ../locks/swift-2.lock ./Scripts/test-swift.sh --filter MirrorBriefTests`. Expected: the first fails with two statements on `runtimeRequests` and a whole read. The other two are expected to pass already: they hold today's rule, which no test covered, through the change. Say so in the report if they do not.
- [ ] **Step 3: Implement,** and run `--filter 'MirrorBriefTests|MirrorRelayTests|MirrorTransportTests|RelayLifecycleTests'`. Expected: PASS, the shared fixture's and every held-row test unedited.
- [ ] **Step 4: Commit** — `A brief with details no longer reads the whole thread on the phone`

---

### Task 2: What a preview says, and when it is read

**Files:**
- Modify: `Sources/WorkspaceUI/Sidebar/{PopoverContent,WorkspaceModel+Briefs,WorkspaceModel+Sidebar}.swift`
- Test: `Tests/WorkspaceUITests/{PopoverContentTests,SidebarBriefTests,PhoneCardAnswerTests}.swift`

**Interfaces:**

```swift
extension WorkspaceModel {
  func beginPeek(_ threadId: String)              // no longer refuses while relaying
  static let readAhead: Duration = .seconds(2)
  /// Peeks for `readAhead`: a finger is on the thread's row, and its preview may follow.
  func peekAhead(_ threadId: String)
  func popoverContent(for thread: ConversationThread, columns: Int = CardContent.chipColumns) -> PopoverContent
}
```

Decisions:

- **"No messages yet" also needs `activity?.latestTurnId == nil`.** Details with no turn, read before the thread's first one, were taken for an empty thread while the row already names a turn. The details are not dropped: the last line of `detailsOfAnEarlierTurnAreIgnored` says they stand, and stays. (T4 of the triage: read, not reproduced.)
- **Two counted peeks and no state between them.** The touch takes one that ends by itself after 2 s; the preview takes its own while it is on screen (Task 4). Whichever is left keeps the brief. A tap costs one local read, which nothing sends over the relay.
- `peekAhead` ends nothing once `accountGeneration` has moved, as `SidebarPeek.show` does: `forgetBriefs` has already dropped its count.
- While a thread covers the list a peek still reads nothing (`refreshBriefs`), and the read is made when the list returns if the peek is still held.
- A read that fails leaves the preview's room empty. It is local, and there is nothing useful to say.

- [ ] **Step 1: Write the failing tests.** `aPeekReadsTheMirrorWhileRelaying` takes the place of `aPeekSendsNothingWhileRelaying`, whose promise ends here.

```swift
// PopoverContentTests
@Test func aFirstTurnNotReadYetIsNotNoMessages()
  // activity.latestTurnId "t2", details with no turn and no excerpt, quiet and finished: body == .none.
  // The same with latestTurnId nil: .words("No messages yet")
// SidebarBriefTests, accountSource: .host, on a TestClock
@Test func aPeekReadsTheMirrorWhileRelaying()
  // beginPeek("fi"): one thread.brief with details true; brief(for:)?.details?.excerpt == "Done.";
  // endPeek: brief(for:) == nil
@Test func aReadAheadLetsGoByItself()       // peekAhead: peeked and read; 2 s on: not peeked, no brief
@Test func aPreviewOutlivesItsReadAhead()   // peekAhead, beginPeek, 2 s: still peeked, one read in all
@Test func aReadAheadOfAnotherAccountEndsNothing()
  // peekAhead, forgetBriefs() with the account's generation moved, beginPeek, 2 s: still peeked
@Test func aPeekUnderAThreadWaitsForTheList()
  // listCovered = true, beginPeek: nothing sent; listCovered = false: one read
// PhoneCardAnswerTests
@Test func aHiddenCardsPreviewSaysItsCardsWords()
  // card hidden: popoverContent(for:columns: 32).body == .ask(cardContent(for:columns: 32))
```

- [ ] **Step 2: Run** `--filter 'PopoverContentTests|SidebarBriefTests|PhoneCardAnswerTests'`. Expected: does not compile (`peekAhead`, `columns`). Add the two empty declarations: the new tests fail, `aFirstTurnNotReadYetIsNotNoMessages` with "No messages yet".
- [ ] **Step 3: Implement,** and run again with `SidebarPopoverTests|PopoverHoverTests` added to the filter. Expected: PASS, every other Mac peek test unedited.
- [ ] **Step 4: Commit** — `The phone reads a thread's details for a held row`

---

### Task 3: An answer from the menu

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/WorkspaceModel+MenuAnswers.swift`
- Modify: `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift`
- Test: `Tests/WorkspaceUITests/PhoneCardAnswerTests.swift`

**Interfaces:**

```swift
/// The answers a hidden card's row offers, and the request they were drawn for. A menu keeps the one it
/// opened with, whatever happens under it.
struct MenuAnswers: Equatable {
  let threadId: String
  /// The card's content, without its "and N more": another ask behind this one changes no answer to it.
  let content: CardContent
  let ask: WorkspaceModel.PendingRequestTarget
  var buttons: [CardButton]                       // content.buttons.filter(\.answers)
}
extension WorkspaceModel {
  func menuAnswers(for thread: ConversationThread, columns: Int) -> MenuAnswers?
  /// `held` is whether the list or the row holds its answers now.
  func answerFromMenu(_ button: CardButton, drawn: MenuAnswers, held: Bool) async
  /// Undoes `dismissCard`. Starts no arrival: the owner did it.
  func showCard(_ threadId: String)
}
```

Decisions:

- **Which rows offer answers:** one whose card is hidden (`isCardDismissed`), that needs the owner, is not archived, and whose content has a button that answers. An archived thread has no card to come back to, and a hidden failed one has only Open; both get the menu as it is today. Review, Answer and Open are not menu items, since a tap on the row opens the thread.
- **When pressed,** the thread's answers are worked out again at `drawn.content.columns`, without asking whether the card is still hidden, and must be the same ask (`isSameAsk(as:)`) and the same content. So a card that newer activity brought back meanwhile can still be answered by the menu if it still asks the very same thing.
- **Then, in one update,** `showCard` and `answerFromList`. The card is drawn already saying "Waiting for your Mac…", by the `answerStates` a card reads today; it leaves, or shows the refusal, with no code of its own. It does not show which button was pressed: that is the card's own `@State`, and the words are enough.
- `showCard` comes once the ask is known to be the same, before what only stops the sending is asked (`held`, `listCovered`, `canPressInList`): a press that could not be sent shows its card, unanswered. A press for a request that has gone or changed leaves the card as it was, which is how it "says nothing". While no answer can reach the Mac the card offers Open in place of the same answers; that is the same ask.
- `listCovered` is asked here, on the model, so a menu left open under a notification's thread answers nothing whatever its row last drew.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aHiddenCardsRowOffersItsAnswers()
  // hidden: buttons == [allow, deny]; a question: its choices; a command too long for the chip: [deny]
  // nil when the card is shown, the thread is archived, or the hidden thread failed
@Test func anAnswerFromTheMenuBringsTheCardBack()
  // reply held: before it comes the layout has "card-t1", words == "Waiting for your Mac…", no arrival;
  // one request.respond, for r1, accept once
@Test func aRefusalShowsOnTheCardThatCameBack()
  // refused with "The agent is not running.": "card-t1" is there, words are the refusal's, isLive
@Test func anAnswerDrawnForAnotherRequestAnswersNothing()
  // drawn for r1, then in turn: r2 in its place; r1 with a new native id; r1 at the next generation;
  // r1 with another command; r1 resolved. Nothing recorded for .requestRespond, no words, and the card
  // is as hidden as it was
@Test func anotherAskBehindItDoesNotStopTheAnswer()     // r1, then r1 and r2: allow is sent, for r1
@Test func aHeldOrCoveredMenuAnswersNothing()
  // held: true; listCovered = true: nothing sent, then or later, and "card-t1" is there, live
@Test func anAnswerThatCannotArriveIsNotSent()
  // link coming up: SidebarCard.disables(allow), nothing sent, "card-t1" is there; its Mac gone, its brief
  // being read again, settled: the same
```

- [ ] **Step 2: Run** `--filter PhoneCardAnswerTests`. Expected: does not compile.
- [ ] **Step 3: Implement,** and run `--filter 'PhoneCardAnswerTests|SidebarModelTests|SidebarAnswerTests'`. Expected: PASS.
- [ ] **Step 4: Commit** — `A hidden card's request can be answered without opening its thread`

---

### Task 4: The preview, the menu and the actions

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/SidebarPreview.swift`, `Tests/iOSLayout/UITests/RowPreviewLayoutTests.swift`
- Modify: `Sources/WorkspaceUI/Sidebar/{SidebarRow,PhoneThreadList,SidebarMetrics}.swift`, `Sources/WorkspaceUI/ThreadRowActions.swift`, `Sources/WorkspaceUI/Theme/LLAControls.swift`
- Modify: `Tests/iOSLayout/Harness/{LayoutApp,CardFixture,FieldActions}.swift`, `Tests/iOSLayout/README.md`
- Test: `Tests/WorkspaceUITests/{SidebarMetricsTests,PhoneListViewsTests,SnapshotTests}.swift`

**Interfaces:**

```swift
extension SidebarMetrics {
  /// 400 at most: a card on a phone held sideways is far wider than its words need.
  func previewWidth(listWidth: CGFloat) -> CGFloat      // min(listWidth - 2 * cardInset, 400)
}
/// What a held row shows above its menu. It opens at the size it keeps.
struct SidebarPreview: View {
  /// `drawn` is what the row's own pass says, nil under a thread; `reserves` that its details are not read.
  init(model: WorkspaceModel, thread: ConversationThread, drawn: PopoverContent?, reserves: Bool,
       width: CGFloat, columns: Int)
}
// ThreadRowActions
func threadRowActions(model: WorkspaceModel, thread: ConversationThread, hide: (() -> Void)? = nil,
  swipes: Bool = false, answers: [RowAnswer] = [], preview: SidebarPreview? = nil) -> some View
struct RowAnswer { let button: CardButton; let disabled: Bool; let press: () -> Void }
// SidebarRow
init(…, answersHeld: Bool = false, listHold: AnswerHoldBox? = nil, …)
// LLARowButtonStyle
init(inset: CGFloat = 0, onPress: (() -> Void)? = nil)  // called as isPressed turns true
```

Decisions:

- **One pass draws both.** The row works out the content and the `MenuAnswers` once and gives them to the menu, the preview and its accessibility actions, so the preview never says one command above another's Allow once. Under a thread (`presence.covered`) it works out neither, as today, but still gives a preview, with `drawn` nil: taking the modifier away would make it another row.
- **Size.** `reserves` is kept in the preview's `@State` from its first drawing. If the words were in, it is as tall as they are. If not, it holds four body lines and fills them once from the model; later changes are ignored, so nothing moves and nothing under the owner's eyes turns into something else. A reply that cannot be quoted leaves them empty. A new hold starts afresh.
- **Width and columns.** `previewWidth` from `\.listRoom`, and `chipColumns(rowWidth: previewWidth + 2 * cardInset, scale:)` for the preview and `MenuAnswers` alike, so Allow once is offered only for a command the preview draws whole, at every text size. Everything the preview needs is given to it: it sets `\.sidebarMetrics` itself.
- **Never cut (probe, 7).** Where the system gives the preview less than it asks for, its content is scaled down whole to the room it gets, by the smaller of the two ratios, from `onGeometryChange` on a frame that accepts any smaller size. This is untried, so write `testThePreviewIsWholeWhenItIsLarge` first and look at it. If it cannot be done, stop and tell the coordinator: a hidden card must not offer Allow once under a command whose ends are cut.
- It draws like the Mac's popover without its buttons: mark (none when quiet) and status line, title, body, project and connection; `CardDetails` for the chip, directory and "and N more"; `LLA.Color.bg` behind. The system gives the shape and shadow. Its time is not redrawn while it is open.
- **Peeks.** `onPress` calls `model.peekAhead`; the preview's `onAppear` and `onDisappear` begin and end its own peek, ending only one begun in the same `accountGeneration`.
- **The menu's items** are drawn disabled by `SidebarCard.disables(_:model:held: answersHeld)`, and stay so until the menu is opened again, since an open menu cannot change. The press asks both holds afresh: `held: listHold.holds || hold.holds`. The row notes its own content in `hold` as the Mac's row does, because the list's hold watches cards and a hidden card's change is in no card.
- **The row's voice.** When the content's body is an ask it speaks `SidebarCard.accessibilityLabel` with the refusal, as on the Mac. A hidden card's buttons, Review, Answer and Open included, are its actions, listed before the menu's; an answer goes through `answerFromMenu` with the same holds. Every other menu item is an action or a swipe already; `hide` stays the card's alone. A preview is not something VoiceOver can be sent to: for a thread at rest the row says what it said before.
- A card passes neither `answers` nor `preview`.
- **The harness gains:** a reply on thread-4 ("Tidy the settings page"); `LAYOUT_BRIEF_DELAY=<s>`, which `CountedTransport` waits before passing on `thread.brief`; `fixture.answers`, the count of relayed `request.respond`; the Darwin notification `replace-ask` (thread-1's request resolved and another in its place); and `read-row-actions`, `FieldActions` for thread-1's row.

- [ ] **Step 1: Write the failing tests**

```swift
// SidebarMetricsTests
@Test func aPreviewIsAsWideAsACardUpToItsMost()   // 402 → 370; 240 → 208; 874 → 400
@Test func aPreviewsColumnsFitItsWidth()
  // at 240, 402 and 874 wide and scales 1, 1.35 and 3.1: columns * monoAdvance fits in the preview's chip
// PhoneListViewsTests, hosted with .phone metrics
@Test func aPreviewKeepsTheHeightItOpensWith()
  // reserves, no words: height h; words of one line and of six stored: h, and the words are drawn.
  // Words in from the start, one line: less than h
@Test func aPreviewIgnoresWhatComesAfterItsWords()  // a second excerpt stored: the first still drawn
// RowPreviewLayoutTests (XCUITest, screen `states`)
testHoldingARowShowsWhatItsThreadSaid
  // thread-4: "Replied", its title and reply above "Rename…"; no "Allow once", no "Hide card"; closing it
  // opens nothing; a tap on the row then opens the thread
testAHiddenCardsMenuAnswersAndTheCardComesBack
  // hide thread-1, hold its row: "swift test --filter LoginTests" in the preview; Allow once, Deny,
  // Rename… from top to bottom; Allow once: the card is there saying "Waiting for your Mac…", then leaves;
  // fixture.answers == 1
testARefusalFromTheMenuShowsOnTheCard              // LAYOUT_ANSWER=refuse: the card, its refusal, live buttons
testAMenuOpenWhenItsRequestChangesAnswersNothing
  // hold, post replace-ask, tap Allow once: fixture.answers == 0; the next ask is unanswered and shown
testLateDetailsMoveNothing
  // LAYOUT_BRIEF_DELAY=2: "Rename…" has the same frame (within 0.5 pt) before and after the reply shows
testThePreviewIsWholeWhenItIsLarge
  // a hidden approval at the largest text, and with the phone on its side: the first and last words of the
  // command, and the first and last lines, are inside the preview's shape. It asserts first that the
  // window is wider than tall: the probe's Simulator did not always turn
testAHiddenCardsRowHasItsAnswersAsActions          // read-row-actions: Allow once, Deny, then Rename…
```

- [ ] **Step 2: Run** the unit suites, then the harness build and `RowPreviewLayoutTests`. Expected: the units do not compile; with empty declarations every new test fails.
- [ ] **Step 3: Implement.** Order: metrics, preview, row, menu, list, harness.
- [ ] **Step 4: Run** `--filter 'SidebarMetricsTests|PhoneListViewsTests|PhoneCardAnswerTests|SidebarViewsTests|SnapshotTests'`, then on the Simulator `RowPreviewLayoutTests`, `ThreadListLayoutTests` (`testHoldingACardOffersHideFirst` unedited) and `CardAnswerLayoutTests`. Expected: PASS. A layout test that fails once is looked into, not run again until it passes.
- [ ] **Step 5: Add the picture** `phone-row-preview` to `SnapshotTests`: a hidden approval, a question, a working thread, a reply, reserved and empty, "No messages yet"; at 370 and 208 pt.
- [ ] **Step 6: Look at** a hold on a row at the top, the middle and the bottom of the list, in light and dark, at the largest text, on its side, and in an iPad's column; record one hold with the details in time and one with them late, and an answer from the menu until its card leaves. No jump, no cut line, no words over words. Whether four empty lines ever show for long enough to notice is worth a sentence in the record.
- [ ] **Step 7: Commit** — `Hold a row on the iPhone to see what its thread says, and answer a hidden card`

---

### Task 5: Records and the whole check

**Files:**
- Create: `docs/decisions/D-NNN-iphone-press-and-hold.md`, `docs/verification/2026-12-26-iphone-press-and-hold.md`
- Modify: `docs/milestones.md`, `AGENTS.md`, `README.md` where it describes the phone's list

- [ ] **Step 1: The decision,** with the letters NNN in its name and text, **left uncommitted**: the coordinator numbers it. It says what the preview says and when it is read, that it opens at the size it keeps and why (the probe), which rows offer answers, what an answer is checked against when pressed, that the card comes back, what an open menu cannot do (change, or come alive), and what a press that is not sent does: while the thread still asks the very same thing its card comes back, unanswered, and only when the request has gone or changed is nothing said. It carries out what D-347 and D-350 left to a third plan, extends D-344 and D-350, and names the Mac's one change ("No messages yet") as an amendment of D-344.
- [ ] **Step 2: The gate record:** commands and their results, what was looked at, and what was not: VoiceOver by ear, an iPad by hand, a hold and a real answer on the owner's own phone.
- [ ] **Step 3: `docs/milestones.md`** (a line beside D-350's, and its row in the table) and **`AGENTS.md`**: in the thread list's paragraph, `SidebarPreview.swift`, `WorkspaceModel+MenuAnswers.swift`, `peekAhead`, and the rule that an open menu is frozen, so an answer is checked when pressed; "On the Mac every plain row has a popover" gains the phone's preview. The D-number there is NNN too, so leave that line's edit uncommitted with the decision and say so in the report.
- [ ] **Step 4: Run** `./Scripts/docs-index.sh --check` (it can refuse the NNN name: say which line it printed), the lint, the unit suites of Tasks 1 to 4, the three layout suites, and under `sim.lock` the macOS and iOS `xcodebuild build` commands of `AGENTS.md`. The full suites are CI's. Expected: all pass.
- [ ] **Step 5: Commit** the gate record and what names no number — `Record press and hold on the iPhone's thread list`

After the merge, with the owner: one hold on a real thread and one hidden approval answered from the menu, on their own phone.
