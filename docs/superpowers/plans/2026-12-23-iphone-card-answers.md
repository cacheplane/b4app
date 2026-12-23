# Answering From the iPhone's Cards Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A card in the iPhone's and iPad's thread list says what its thread asks and answers it in place, through the relay, as a card on the Mac does.

**Architecture:** The phone's mirror answers `thread.brief` from its own copy, so the model's brief store and the pure `CardContent` rule run on the phone unchanged. Answers go through the existing `respond` and `answer`, which already relay. New on the phone: a rule for its own link, a mark that keeps an accepted answer's request closed until the synced row moves, the chip's columns from the card's real width, the one-second hold, and a card whose height eases inside the `List`.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing (Mac unit tests), XCUITest (`Tests/iOSLayout`, on this checkout's own Simulator), SQLite (the mirror), PostgreSQL (the coordinator's tests).

**Spec:** `docs/superpowers/specs/2026-12-22-iphone-thread-list-design.md`; "as on the Mac" in it means `docs/superpowers/specs/2026-12-20-sidebar-callouts-design.md` as built (D-341 to D-344).

This is the second of three plans for that design, its "Suggested order" 2. The first (D-347) gave the phone the list; its cards only offer Open. The third adds press and hold: the preview, the answers in a hidden card's menu, and those answers as a hidden card's row's accessibility actions. Nothing here reads a brief with details on the phone except the mirror itself, which already answers them for the third plan.

## Global Constraints

- **The Mac does not change.** Every Mac number, picture, request sent and test stays as it is.
- **One set of rules.** What a card says and offers comes from `CardContent.of`. A number that differs is a parameter or a `SidebarMetrics` value, never a second rule.
- **No hub change, no migration, no new relayed method.** `thread.brief` is served by the mirror and never relayed.
- **A press answers only what was under the thumb.** Allow once only for a command the chip draws whole; answers held for 1 s after any change to the list or to what is above or below it; Open, Review and Answer never held or disabled.
- **An accepted answer is never sent twice.** Its request stays closed until the synced row moves on.
- **Words, exactly:** "Waiting for your Mac…" (`RelayCopy.waiting`), "Connecting to the hub…" (`RelayCopy.connecting`). Refusals and timeouts keep `SendRules.control`'s words.
- **Times:** the hold 1 s, "Connecting to the hub…" after 5 s, Open after 10 s, a card's growth 0.32 s ease-out. Timers in the model run on its `clock` (`sleeper(_:)`).
- The chip: at most 2 lines; 24 columns on the Mac; on the phone what the card's width holds at the current text size, never more than 32. Buttons 44 pt high; a label is never cut.
- Reading a brief marks nothing read and never moves the relay's watch off the open thread.
- `WorkspaceUI` talks only to `WorkspaceClient`; `WorkspaceProtocol` imports Foundation only. No danger colour in a card. `LLA.Color` only.
- Secrets, prompts and commands never reach a log.
- Never launch the app or a coordinator against the owner's data; never touch the "B4 Tab Preview" Simulator, `/Applications/Agent Workspace*.app` or its processes. Use `./Scripts/test-ios-layout.sh`, which uses "B4App Layout 3801357315". Download nothing. Nothing about this project or its owner goes to an outside service.
- Before Task 1: `git fetch origin && git merge origin/main`. Another session is changing `WorkspaceModel.swift` and `WorkspaceModel+Sidebar.swift` (the connection filter), so check again before Task 5.
- Commit only on `blove/iphone-card-answers`, one commit per task, staging files by name. Never stage `Tests/macOSSmoke/Harness/SmokeApp.swift`, `Tests/macOSSmoke/Harness/SmokeScript.swift` or `Tests/macOSSmoke/UITests/SidebarLookSmokeTests.swift`. Never push, stash or rebase. Trailer: `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.
- Before each commit: `swift format lint --strict` passes on every tracked Swift file, and both `swift build` and `./Scripts/test-ios-layout.sh --build-only` build.

## Review Focus

1. **The app goes to the background with an answer out.** Its link stops. Back in the app the card says the answer was not confirmed and its buttons are there again; it never sends by itself. Task 3 (`anAnswerCutOffByTheLinkSaysSoAndIsNotResent`).
2. **The Mac answered first.** The phone's press is refused as stale: no words, no live buttons, and the card leaves when the row syncs. Task 3 (`aRequestSettledElsewhereSaysNothingAndStaysClosed`).
3. **The same request is asked again** (same id, new native id or generation) after an accepted answer. Its card can be answered. Task 3 (`aRequestAskedAgainCanBeAnswered`).
4. **A second ask lands on a thread while the owner is inside another.** Back shows the current ask, never the old one's live buttons. Task 2 (`theListCatchesUpWhenItReturns`).
5. **The phone rotates or an iPad's column narrows** under a card that offers Allow once. It becomes Review with its answers held; the command is never cut beside Allow once. Task 5 (`testANarrowerCardOffersReview`).

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceProtocol/BriefRules.swift` (new) | which turn is working and which of its steps are in progress, for both sides |
| `Sources/WorkspaceMirror/MirrorStore.swift`, `MirrorTransport.swift` | `thread.brief` from the mirror |
| `Tests/Fixtures/sidebar/brief-rows.json` (new) | rows and the briefs they must give, read by the coordinator's and the mirror's tests |
| `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Briefs.swift` | the brief store on the phone |
| `Sources/WorkspaceUI/Sidebar/WorkspaceModel+CardAnswers.swift` (new) | `AnswerLink`, settled answers, the list's rule for a live button |
| `Sources/WorkspaceUI/HostNotice.swift` | `LinkWait`, the list's "Connecting to the hub…" |
| `Sources/WorkspaceUI/Sidebar/{CardContent,SidebarMetrics,SidebarCard}.swift` | columns as a parameter, the card's details at the phone's sizes |
| `Sources/WorkspaceUI/Sidebar/CardButtonRow.swift` (new) | the buttons' row or stack |
| `Sources/WorkspaceUI/Sidebar/{PhoneThreadList,SidebarList}.swift`, `SidebarView.swift` | columns, hold and notices in the phone's list |
| `Sources/WorkspaceUI/Sidebar/EasedHeight.swift` (new, iOS) | a card's height easing inside a `List` |
| `Apps/iOS/B4App/{MirrorHost,B4AppiOS}.swift` | the banner's words and a refused link, given to the shared code |
| `Tests/iOSLayout/Harness/LayoutApp.swift`, `UITests/CardAnswerLayoutTests.swift` (new) | a fake Mac that answers, and the cards on a Simulator |

---

### Task 1: The mirror answers `thread.brief`

**Files:**
- Create: `Sources/WorkspaceProtocol/BriefRules.swift`, `Tests/Fixtures/sidebar/brief-rows.json`, `Tests/WorkspaceMirrorTests/MirrorBriefTests.swift`
- Modify: `Sources/Coordinator/SessionService.swift` (`threadBrief`; its private `isWorking` and `stepsInProgress` move out), `Sources/WorkspaceMirror/MirrorStore.swift`, `Sources/WorkspaceMirror/MirrorTransport.swift` (`served`, `handle`)
- Test: `Tests/CoordinatorTests/ThreadBriefTests.swift`

**Interfaces:**
- Produces:
  - `public enum BriefRules { public static func isWorking(_ turn: Turn) -> Bool; public static func stepsInProgress(_ items: [DisplayItem]) -> [DisplayItem] }`, the two functions' bodies moved unchanged
  - `MirrorStore.briefDetails(threadId: String) throws -> (turn: Turn?, items: [DisplayItem], reply: String?)`: the latest turn (greatest `createdAt`, then `id`), its items by `sequence`, and the last assistant `agentMessage` with no `parentNativeItemId` and text that is not blank
  - `MirrorTransport` serves `Method.threadBrief`

Decisions:

- The requests are `read(_:overlay:peek:)`'s with an item limit of 0, so the open thread's held events and `queuedDismissal` count exactly as they do for a thread read. The details merge the held turns and items the same way; the reply is the last by `sequence` of stored and held.
- A thread that is missing or has `userDeletedAt` is `.notFound`, as for a read. A thread started here whose row has not synced is served as `peekThread` serves it.
- The brief changes no state: not `lastReadThreadId`, a placeholder's `read`, the watch, or a row.
- The fixture is `{ "threads": [], "turns": [], "displayItems": [], "runtimeRequests": [], "cases": [{ "name", "threadId", "details", "result" }] }`, rows in wire form. Its cases: two pending requests stored newest first, beside a resolved one; a running turn with a step under an open agent and a finished step (only the open one, what is under it and what is above it); a terminal turn with `openWork` 1; a terminal turn with none (`steps` is `[]`); a last message that is blank and one from a sub-agent (the reply before them is quoted); a reply of 400 characters (cut at `PreviewText.replyLimit`); a reply holding `api_key=` (no excerpt); a thread with no turn; and one without `details` (no `turn`, `steps` or `excerpt`).

- [ ] **Step 1: Write the fixture and the failing tests**

```swift
// ThreadBriefTests
@Test func theSharedRowsGiveTheSharedBriefs()    // insert the fixture's rows; every case's threadBrief == result
// MirrorBriefTests
@Test func theSharedRowsGiveTheSharedBriefs()    // the same rows applied as synced changes; every case, sent as a
                                                 // thread.brief command through MirrorTransport, == result
@Test func aBriefLeavesOutASwipedQuestion()      // queueQuestionDismissal(notificationKey: "request:<id>"): not in requests
@Test func aBriefHasTheOpenThreadsHeldEvents()   // a relayed resolution not yet synced: gone; a relayed opened one: there
@Test func aBriefMovesNothing()                  // thread A read and watched; brief of B with details: no frame sent, A still
                                                 // watched, B's readTurnId and every row unchanged
@Test func aDeletedThreadHasNoBrief()            // .notFound, and for an unknown id
@Test func anUnpairedPhoneReadsBriefsToo()       // relay nil: answered, not refused
```

- [ ] **Step 2: Run** `swift test --filter "ThreadBriefTests|MirrorBriefTests"`. Expected: the mirror's fail with the "is done on the Mac" refusal; the coordinator's passes, which holds the fixture to today's behaviour. If it does not pass, the fixture is wrong, not the coordinator.
- [ ] **Step 3: Implement.** "Not blank" is `trim(x, char(9,10,11,12,13,32)) <> ''` in SQLite, the characters PostgreSQL's `[:space:]` has.
- [ ] **Step 4: Run them again,** then `swift test --filter "WorkspaceMirrorTests|WorkspaceProtocolTests|CoordinatorTests"`. Expected: PASS.
- [ ] **Step 5: Commit** — `The phone's mirror answers thread.brief`

---

### Task 2: The brief store on the phone

**Files:**
- Modify: `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Briefs.swift`, `Sources/WorkspaceUI/WorkspaceModel.swift` (the store's new property), `Sources/WorkspaceUI/SidebarView.swift` (iOS: where `presence` is updated)
- Test: `Tests/WorkspaceUITests/SidebarBriefTests.swift`

**Interfaces:**
- Consumes: Task 1.
- Produces:
  - `BriefKey.pendingRequests: Int?`: the row's count on the phone, nil on the Mac, so the Mac's reads are the ones it makes today
  - `WorkspaceModel.isBriefCurrent(_ threadId: String) -> Bool`: the stored brief was read at the row's key now
  - `WorkspaceModel.listCovered: Bool` (default false): while true `refreshBriefs()` starts no read; setting it false calls `refreshBriefs()`

Decisions:

- `refreshBriefs` and `readBrief` lose their `relaysThroughHub` guards. `beginPeek` keeps its own: the preview is the third plan's.
- `SidebarView` sets `listCovered` from `presence.covered` wherever it updates `presence`.
- A swiped question needs no path of its own: the mirror's count leaves it out, `dismissQuestion` refreshes the snapshot, and the count is in the key.

- [ ] **Step 1: Replace `thePhoneNeverReadsBriefs` with the failing tests**, each with `accountSource: .host`:

```swift
@Test func thePhoneReadsABriefForEachCard()          // one approve, one quiet thread: one thread.brief, for the first, without
                                                     // details; its card's ask is the request's own
@Test func aChangedCountMakesAPhonesBriefOld()       // same lastActivityAt, pendingRequests 2 → 1: read again
@Test func theMacsKeyHasNoCount()                    // accountSource default, the same change: no second read
@Test func aSwipedQuestionLeavesTheCard()            // brief [question, approval], count 2; threads replaced with count 1, same
                                                     // activity, brief now [approval]: the card shows the approval
@Test func nothingIsReadUnderAThread()               // listCovered true; a thread becomes blocked: no thread.brief
@Test func theListCatchesUpWhenItReturns()           // stored brief r1; covered; the row moves to r2; listCovered false: one read,
                                                     // and until it lands isBriefCurrent is false; then r2 is shown
```

- [ ] **Step 2: Run** `swift test --filter SidebarBriefTests`. Expected: the new tests do not compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test --filter WorkspaceUITests`. Expected: PASS, every Mac brief test and `aPeekSendsNothingWhileRelaying` unedited.
- [ ] **Step 5: Commit** — `The phone's list reads what its cards ask`

---

### Task 3: When a card's answer can be pressed

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/WorkspaceModel+CardAnswers.swift`, `Tests/WorkspaceUITests/PhoneCardAnswerTests.swift`
- Modify: `Sources/WorkspaceUI/SendState.swift` (`relayRespond`, `shownAnswerState`, `canRespond`, `canAnswerFromList`, `endRelayState`), `Sources/WorkspaceUI/WorkspaceModel.swift` (stored properties; `PendingRequestTarget: Equatable`), `Sources/WorkspaceUI/Sidebar/SidebarCard.swift` (`disables`), `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift` (`answerFromList`), `Sources/WorkspaceUI/HostNotice.swift`
- Test: also `Tests/WorkspaceUITests/SendStateTests.swift`, `HostPresenceTests.swift`

**Interfaces:**
- Produces:
  - `enum AnswerLink { case up, comingUp, none }` and `func answerLink(for thread: ConversationThread) -> AnswerLink`
  - `public var hubLinkRefused: Bool` (default false; the app sets it)
  - `struct SettledAnswer { let target: PendingRequestTarget; let quiet: Bool; var late = false }`, `var settledAnswers: [String: SettledAnswer]` by request id, `static let settledWait: Duration = .seconds(10)`, `func isSettled(_ requestId: String) -> Bool`
  - `func canPressInList(requestId: String) -> Bool`: `canRespond`, and on the phone also an `answerLink` of `.up` and a current brief (`isBriefCurrent`), so an ask the row has moved past is never pressed in the moment before its next read lands; `SidebarCard.disables` goes by it
  - `struct LinkWait: Equatable { mutating func update(down: Bool, active: Bool, now: Date); var until: Date?; func shows(now: Date) -> Bool }` with `static let wait: TimeInterval = 5`
  - `func connectingNotice(_ wait: LinkWait) -> HostNoticeMessage?`

The link's rule, in order:

| Phone | `answerLink` | The card |
|---|---|---|
| the Mac's model (not `relaysThroughHub`) | `.up` | as today |
| left the hub, `hubLinkRefused`, or `hubLinkPhase` nil (not paired) | `.none` | Open |
| `hubLinkPhase` not `.connected` | `.comingUp` | its real buttons, disabled |
| the thread's Mac `.disconnected` | `.none` | Open |
| anything else (connected, reconnecting, presence not in yet) | `.up` | its real buttons |

`canAnswerFromList` is false for `.none`. The thread's own request card keeps today's link rule. The phone forgets its Macs' presence with its link, so on each return to the app a card whose Mac is away shows its real buttons, disabled, until presence says so again; that is accepted, and never a live button.

A settled answer:

- `relayRespond` takes the request's target before sending. On success it records `SettledAnswer(target:quiet: false)`; on `staleRuntimeRequest`, `quiet: true`. Both clear `answerStates[id]` as today.
- `isSettled`: there is an entry, and the request's current target is nil or equals the entry's. A request asked again under its id has another target, so it is open.
- `canRespond` is false for a settled request, in the thread's card as well: the same second press was possible there.
- `shownAnswerState` is `.waiting` for a settled request that is not quiet, so the card's words and height stay until it leaves.
- `settledWait` after it is recorded the entry turns `late`, which is an observed write; `canAnswerFromList` is then false, so the card's buttons give way to Open. The line under them stays.
- `endRelayState` empties the store and its timers.
- `answerFromList` drops the question's draft after a settled answer too, not only when the target has gone.

"Connecting to the hub…": `LinkWait` counts from when the link is down **and** the app is not in the background, so hours away never count. `connectingNotice` is a `.reconnecting` notice (the quiet line) with `RelayCopy.connecting`, and nil while `hubLinkNotice` is nil, `hubLinkRefused` (the banner says to sign in), or a list notice shows. It is not part of `listNotice`, which also disables New thread.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func anAcceptedAnswerKeepsItsCardClosed()      // respond held, then accepted, the row unmoved: canRespond false, a second
                                                     // answerFromList sends nothing, the buttons are the same ones, disabled,
                                                     // the pressed one in progress, "Waiting for your Mac…" shown
@Test func theCardGoesWhenItsRowMoves()              // then thread.updated with no pending request: not a card; brief dropped
@Test func aRowThatMovesWithTheRequestStillPendingKeepsItClosed() // new activity, brief still lists it: still disabled
@Test func tenSecondsAfterAnAcceptedAnswerTheCardOffersOpen()     // 9.9 s: the answers; 10 s: [.open], still "Waiting for your Mac…"
@Test func aRefusedAnswerCanBeGivenAgain()           // failure: its words, live buttons, a second press sends
@Test func aRequestSettledElsewhereSaysNothingAndStaysClosed()    // staleRuntimeRequest: no words, disabled; 10 s later Open
@Test func aRequestAskedAgainCanBeAnswered()         // same id, adapterGeneration + 1 in the next brief: live
@Test func anAnswerCutOffByTheLinkSaysSoAndIsNotResent() // the link drops with the answer out, the request fails: "Not
                                                     // confirmed…", disabled while down, live when up; one request sent
@Test func signingOutForgetsSettledAnswers()
@Test func buttonsWaitForTheLink()                   // offline, connecting: real buttons, disabled, content == the connected one's
@Test func aMacThatIsAwayLeavesOpen()                // disconnected, left the hub, refused, unpaired: [.open]; reconnecting: live
@Test func anAskTheRowMovedPastCannotBePressed()     // the row moves, its brief read held: disabled; the read lands: live
@Test func aChoiceSentFromAPhonesCardDropsItsDraft()
// HostPresenceTests
@Test func theListSaysItIsConnectingAfterFiveSeconds()   // 4.9 s nothing, 5 s the notice; connected: gone; newThreadDisabledReason nil
@Test func timeInTheBackgroundDoesNotCount()
@Test func aRefusedLinkIsNotConnecting()
```

- [ ] **Step 2: Run** `swift test --filter "PhoneCardAnswerTests|HostPresenceTests"`. Expected: does not compile.
- [ ] **Step 3: Implement.** In `SendStateTests`, the test that answers `r1` twice after an accepted reply asserts the gap this closes: it now expects the second press to send nothing, and gets its stale reply from a second request.
- [ ] **Step 4: Run** `swift test --filter WorkspaceUITests`. Expected: PASS, `SidebarAnswerTests` and `RequestAnswerTests` unedited.
- [ ] **Step 5: Commit** — `An answer from the phone's list is pressed once, when it can arrive`

---

### Task 4: The card's ask, chip and buttons at the phone's sizes

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/CardButtonRow.swift`
- Modify: `CardContent.swift`, `SidebarMetrics.swift`, `SidebarCard.swift`, `SidebarPopover.swift`, `SidebarRow.swift`, `SidebarList.swift`, `WorkspaceModel+Sidebar.swift` (all in `Sources/WorkspaceUI/Sidebar/`), `Sources/WorkspaceUI/Theme/LLAFonts.swift`
- Test: `Tests/WorkspaceUITests/CardContentTests.swift`, `SidebarMetricsTests.swift`, `PhoneListViewsTests.swift`, `SnapshotTests.swift`

**Interfaces:**
- Produces:
  - `CardContent.chipWrap(_ command: String, columns: Int = chipColumns) -> [String]?`; `CardContent.columns: Int` (default `chipColumns`), which `chipLines` wraps at; `CardContent.of(…, columns: Int = chipColumns)`
  - `WorkspaceModel.cardContent(for:columns:)` and `SidebarList.contents(model:items:columns:)`, both defaulting to `CardContent.chipColumns`
  - `static let phoneChipColumns = 32` on `CardContent`
  - `SidebarMetrics.chipColumns(rowWidth: CGFloat, scale: CGFloat) -> Int`: the whole characters that fit `rowWidth` less both `fillPadding`s, both `cardPadding`s, `markSlot * scale + markGap` and both of the chip's paddings, between 0 and 32
  - `LLAFont.monoAdvance(_ size: CGFloat) -> CGFloat`: one column's width in the face `mono(_:)` uses, from Core Text
  - `struct CardButtonRow: Layout { var gap: CGFloat; var fills: Bool; var stacked: Bool }` with `static func stacks(_ ideals: [CGFloat], width: CGFloat, gap: CGFloat) -> Bool`

New `SidebarMetrics` fields (`mac` values are `SidebarCard`'s constants, moved, not changed):

| Field | mac | phone | | Field | mac | phone |
|---|---|---|---|---|---|---|
| `chipSize` / `chipLine` | 10.5 / 14 | 13 / 18 | | `directorySpacing` | 3 | 4 |
| `chipSpacing` | 4 | 8 | | `moreSpacing` | 2 | 3 |
| `chipPadding` (sides, top and bottom) | 6, 4 | 8, 6 | | `buttonGap` | 4 | 8 |
| `chipRadius` | 6 | 8 | | `refusalSpacing` | 6 | 8 |
| `detailSize` / `detailLine` | 10.5 / 14 | 12.5 / 16 | | | | |

Decisions:

- Detail text grows by the body style's factor, like the rest of the phone's list (`relativeTo: .body`, line heights by `scale`); on the Mac the factor is 1.
- **Buttons:** where `buttonsFill`, a row of equal shares; stacked, `buttonGap` apart, when any label's capsule is wider than its share, and always at accessibility sizes. An answer's capsule is measured with its spinner's room (the spinner and `LLA.Space.xs`) whether or not it shows, so pressing never changes the arrangement. The Mac's row is today's `HStack`.
- **"Waiting for your Mac…"** is drawn where a refusal is, in its style, and spoken in the label. `shownAnswerState` alone decides what is drawn (it gives the Mac no `.waiting`), so `SidebarCard.refusal(_:)` goes and its callers read the state itself.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func theChipsColumnsAreAParameter()       // a 25-character word: nil at 24, one line at 32; 32 + " " + 32 at 32: two
                                                // lines; at 0 columns every command is nil; the default is 24
@Test func aNarrowChipOffersReview()            // of(…, columns: 20) for "/usr/bin/swift-format lint": [.review, .deny]; at 32:
                                                // [.allowOnce, .deny], chipLines joined by one space == the command
@Test func thePhonesColumns()                   // chipColumns(rowWidth: 390, scale: 1) == 32; 240 → fewer than 24 and more than
                                                // 12; 390 at scale 2 → fewer than 24; 0 → 0
@Test func aFullPhoneChipLineFitsItsCard()      // at 240, 320, 375, 390 and 430: a line of chipColumns "W" and of "@" is no
                                                // wider than the chip's text width
@Test func theMacsNumbersAreTodays()            // gains the new fields
@Test func aPhoneCardWithACommandAddsUp()       // one-line ask, one-line chip, directory, two buttons:
                                                // 126 + (8 + 18 + 12) + (4 + 16) == 184
@Test func twoButtonsShareAPhoneCardsWidth()    // at 390: equal widths, 8 apart, spanning x 51 to 362, 44 tall
@Test func aLabelThatWouldBeCutStacksTheButtons() // three 16-character-total choices at 240: three rows, each the full width
@Test func pressingNeverRearrangesTheButtons()  // for every width from 240 to 430: same arrangement with and without progress
@Test func aPhoneCardsAnswersAreActions()       // "Allow once", "Deny", "Hide card" and the menu's; none answers while held
@Test func theWaitingLineIsDrawnOnThePhoneOnly() // accountSource .host: + 8 + 16 pt; the Mac's card: the same height
```

- [ ] **Step 2: Run** `swift test --filter "CardContentTests|SidebarMetricsTests|PhoneListViewsTests"`. Expected: does not compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Add the picture** `phone-card-answers` to `SnapshotTests`: a command with a directory and "and 2 more", a command that gives Review, a two-choice question, a three-choice question that stacks, a waiting card with its pressed button, a refused one; light and dark, 390 and 240 pt wide.
- [ ] **Step 5: Run** `swift test --filter WorkspaceUITests`. Expected: PASS, with every Mac layout test unedited. Look at the pictures against `.superpowers/brainstorm/iphone-list/iphone-list-full-light.jpg` and `-dark.jpg`.
- [ ] **Step 6: Commit** — `A phone's card draws the command, its directory and its answers`

---

### Task 5: The phone's list answers

**Files:**
- Modify: `Sources/WorkspaceUI/SidebarView.swift` (the iOS half), `Sources/WorkspaceUI/Sidebar/PhoneThreadList.swift`, `SidebarList.swift` (`Around`), `Sources/WorkspaceUI/WorkspaceRootView.swift` (environment values), `Apps/iOS/B4App/MirrorHost.swift`, `Apps/iOS/B4App/B4AppiOS.swift`, `Tests/iOSLayout/Harness/LayoutApp.swift`, `Tests/iOSLayout/README.md`
- Create: `Tests/iOSLayout/UITests/CardAnswerLayoutTests.swift`
- Test: `Tests/WorkspaceUITests/SidebarViewsTests.swift`

**Interfaces:**
- Consumes: Tasks 2 to 4.
- Produces:
  - `PhoneThreadList.Shown(model:layout:columns:held:)` with `refusals` and `held`
  - `SidebarList.Around.connecting: String?` and `.banner: String?` (both nil on the Mac)
  - `@Entry public var workspaceStatusText: String?`: the words of `workspaceStatusBanner`, nil when it draws nothing
  - `@Entry public var cardButtonFrames: (@MainActor (_ threadId: String, _ title: String, _ frame: CGRect) -> Void)?`: nil in the app; the harness's probe

Decisions:

- **Columns:** `SidebarView` keeps the list's width less its leading and trailing safe areas (`onGeometryChange` on the `List`), and a body-style scale. Until the width is known the columns are 0, so a card can only offer Review; the width arrives with the first layout, before any thread is loaded.
- **The hold:** one `AnswerHoldBox` per window in `SidebarView`, noted while a list that is not covered is drawn, with `SidebarList.Motion` (refusals included) and `Around`: the account notice, list notice, connecting notice, error, and the banner's words. The footer has nothing on the phone that changes height. `redraws(atEndOf:ended:)` brings the buttons back. The list's animation watches the refusals too.
- **The connecting notice** is drawn in the section header after `listNotice`, with the identifier `host-connecting`. `LinkWait` is updated from `hubLinkNotice` and `scenePhase != .background`.
- **The app:** `workspaceStatusText` is `SyncBannerContent(…).text` from the banner's own inputs; `MirrorHost` sets `model.hubLinkRefused` wherever `relayRefused` changes and when it makes the model.
- **The harness, on `states`:** thread-1's approval gets the payload `{"answerable": true, "request": {"command": "swift test --filter LoginTests", "cwd": "/Users/dev/app", "reason": "Run the login tests."}}`. The fake Mac answers `request.respond` by `LAYOUT_ANSWER`: `accept` (default: replies, then syncs the resolved request and a running turn after 1 s), `accept-only` (never syncs), `refuse` (`The agent is not running.`), `hold` (never replies). `LAYOUT_NOTICE=connecting` already leaves the link down; a Darwin notification `com.cacheplane.b4app.layout.link-up` lets it greet, and `com.cacheplane.b4app.layout.narrow` frames the shell 240 pt wide. The probe puts a clear accessibility element that takes no touches over each reported frame, identified `fixture.card-button`, labelled "`<title>`, `<thread title>`", valued "enabled" or "disabled".

- [ ] **Step 1: Write the failing tests**

```swift
// SidebarViewsTests
@Test func aBannerChangingItsWordsHoldsTheAnswers()  // Around differing only in banner, or only in connecting: held for 1 s
// CardAnswerLayoutTests, LAYOUT_SCREEN=states
testACardSaysWhatIsAsked             // the approval's label has "Run the login tests." and the command; Allow once and Deny
                                     // are 44 tall, equal widths, inside the card
testAllowingFromACard                // tap Allow once: "Waiting for your Mac…" in the label, both disabled; the card then leaves
                                     // and its title is a thread-row; the thread was never opened
testAnAcceptedAnswerStaysClosed      // accept-only: 3 s later still disabled, a tap opens nothing; after 10 s one button, Open,
                                     // which opens the thread
testARefusalGivesTheButtonsBack      // refuse: the words in the label, both enabled after the hold
testButtonsWaitForTheLink            // connecting: both present, disabled; host-connecting absent at 3 s, there by 7 s; link up:
                                     // enabled, notice gone, the card's height the same throughout
testAnOfflineMacLeavesOpen           // host-offline: one button, Open
testAChangeHoldsTheAnswers           // raise the second approval (raise-approval): thread-1's answers disabled in the first
                                     // reading, enabled within 2 s
testANarrowerCardOffersReview        // Allow once at full width; the narrow notification: Review and Deny, Deny disabled in the
                                     // first reading and enabled within 2 s, no Allow once in any reading after the first
testStackedButtonsAtTheLargestText   // XXXL: Review above Deny, equal minX, neither overlapping the next item
```

- [ ] **Step 2: Run** `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/CardAnswerLayoutTests`. Expected: FAIL (cards offer Open).
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run it again,** then `./Scripts/test-ios-layout.sh` whole and `swift test --filter WorkspaceUITests`. Expected: PASS; an existing layout test changes only where it named the approval card's Open.
- [ ] **Step 5: Look at** `states` in light, dark, "By environment", the largest text and an iPad's two columns, and at a rotation with a card on screen: the chip is never cut beside Allow once in any frame of a recording.
- [ ] **Step 6: Commit** — `Answer from the iPhone's thread list`

---

### Task 6: A card grows without a jump

A `List` cell takes a new height in one frame, so everything under a card whose brief arrives jumps. The first plan's throwaway check found what works and wrote it out: `.superpowers/sdd/2026-12-22-iphone-list-shape/task-1-report.md`, section 3 (`EasedHeight`, `HeightFrame`, `ListMotion`). Copy that code; do not rediscover it.

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/EasedHeight.swift` (`#if os(iOS)`)
- Modify: `SidebarCard.swift`, `PhoneThreadList.swift`
- Test: `Tests/iOSLayout/UITests/CardAnswerLayoutTests.swift`

**Interfaces:**
- Produces: `struct EasedHeight: ViewModifier`; `@Observable final class ListMotion { func note(_ identities: [String], animated: Bool); func moved() }`; `@Entry var listMotion: ListMotion?`

Decisions:

- It goes on the card's padded content, before `geometryGroup`, the clip, the fill and the edge; on iOS only, so the Mac's layout is untouched.
- 0.32 s ease-out (`SidebarMotion.height`). A growth waits out the `List`'s own 0.5 s insert or remove. Under Reduce Motion there is no animation and no wait.
- A width or text-size change sets the height at once, as does a card's first drawing.
- What a card gains in one step is given in one model update: the accepted answer's mark and `answerStates` are written together.

- [ ] **Step 1: Write the failing test** `testACardGrowsSmoothly`: a Darwin notification `com.cacheplane.b4app.layout.grow-ask` syncs thread-1's request with a reason three lines long; the harness samples the approval card's bottom and the next card's top every frame from then until 1.5 s after, and exposes the largest single-frame step of the next card's top and the smallest gap between the two. Expected: a step of at most 14 pt for a growth of 40 pt, and a gap within 1 pt of 10 throughout.
- [ ] **Step 2: Run it.** Expected: FAIL, one step as large as the growth.
- [ ] **Step 3: Implement,** and run it again. Expected: PASS. Then `./Scripts/test-ios-layout.sh`. Expected: PASS.
- [ ] **Step 4: Record** a brief arriving, an answer going out, a refusal, and an answered card leaving, in light, dark and Reduce Motion; look at the frames for a jump or overlapping content. If a jump remains that the report's code does not cure, let the new content fade in at the final height (the design's first concession) and say so in the report.
- [ ] **Step 5: Commit** — `A phone's card grows and shrinks smoothly`

---

### Task 7: Two loose ends from the first plan

**Files:**
- Modify: `Sources/WorkspaceUI/SidebarView.swift` (iOS), `Sources/WorkspaceUI/ThreadRowActions.swift` (`ThreadAlerts`), `Sources/WorkspaceUI/Theme/CalloutEdge.swift` (`ListPresence`)
- Test: `Tests/WorkspaceUITests/CalloutEdgeTests.swift`, `SidebarModelTests.swift`

**Interfaces:**
- Produces: `ListPresence.update(onScreen: Bool? = nil, compact: Bool? = nil, active: Bool? = nil, now: Date)`, where `covered` is `compact && !onScreen`; `ThreadAlerts.drop(missingFrom threads: [ConversationThread])`

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aListHiddenBeforeTheWindowNarrowsIsCovered()  // onScreen false while wide: not covered; then compact true: covered;
                                                         // then onScreen true: in front, since set
@Test func aWideListIsNeverCovered()
@Test func aPromptGoesWithItsThread()     // renaming and deleting set for t1; drop with t1 absent: both nil; with t1 present but
                                          // archived or in another state: kept
```

- [ ] **Step 2: Run** `swift test --filter "CalloutEdgeTests|SidebarModelTests"`. Expected: does not compile.
- [ ] **Step 3: Implement.** `onAppear` and `onDisappear` report only `onScreen`; `tabsEnabled` reports `compact`. `SidebarView` calls `drop` when the model's thread ids change.
- [ ] **Step 4: Run them, then** `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/ThreadListLayoutTests`. Expected: PASS.
- [ ] **Step 5: Commit** — `A covered list rests in a narrowed window, and a prompt leaves with its thread`

---

### Task 8: Records and the whole check

**Files:**
- Create: `docs/decisions/D-NNN-iphone-card-answers.md` (number from `Scripts/docs-index.sh --next`), `docs/verification/2026-12-23-iphone-card-answers.md`
- Modify: `AGENTS.md` (the list paragraph's "The phone reads no brief…" sentence; `thread.brief`'s "never sent by the phone"; the fixture), `docs/milestones.md`, `README.md` where it describes the phone's cards

- [ ] **Step 1: The decision:** what a phone's card says and offers; the mirror's brief and the shared fixture; the link's rule; a settled answer and its 10 s; the columns; the hold's extra inputs; what the design left open and this plan chose (the thread's own card closing after an accepted answer too, no "Connecting…" beside a refused link, Open in place of the answers after 10 s); what waits for the third plan. It amends D-347's "nothing is answered from its list" and extends D-342, D-343.
- [ ] **Step 2: The gate record:** commands and results, what was looked at on the Simulator, and what was not (a real approval relayed from the owner's phone, VoiceOver by ear, an iPad by hand).
- [ ] **Step 3: Run,** the independent ones at the same time: `./Scripts/docs-index.sh --check`; the lint; `swift test` in CI's split; `./Scripts/test-ios-layout.sh`; the macOS and iOS `xcodebuild build` commands in `AGENTS.md`. Expected: all pass.
- [ ] **Step 4: Commit** — `Record answering from the iPhone's cards`

After the merge, with the owner: one real approval answered from the list on their own phone, which the design asks for and no test here can stand in for.
