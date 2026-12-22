# The Sidebar's Popover Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every plain row in the Mac's sidebar has a popover that says what its thread is asking, doing or last said, with the card's buttons or Archive, opened by resting the pointer on the row for half a second.

**Architecture:** `thread.brief` gains optional details (the thread's latest turn, the items its activity line needs, an excerpt of the last reply), returned only when asked for. The model reads a detailed brief for a thread while a popover shows it ("peeked") and keeps it in the brief store beside the blocked threads' briefs. A pure function turns a thread, its state and its brief into `PopoverContent`; a pure state machine, `PopoverHover`, decides which row's popover is open from pointer events and time. One view draws the content, and one drawn popover per window is laid over the window beside the hovered row, with the approved mockup's own fill, arrow and shadow.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing. The package compiles with default MainActor isolation, so tests that call `WorkspaceUI` code are `@MainActor`. Coordinator tests run against the fake Codex and a local PostgreSQL under `.build/postgres`.

**Spec:** `docs/superpowers/specs/2026-12-20-sidebar-callouts-design.md` ("The popover", "Times", "A thread's brief", "Accessibility", "What changes in tests and records"). The first two plans are merged (D-341, D-342).

This is the last of three plans. The branch also carries a fix to two of the cards' answer guards (a decision file that amends D-342), made before this plan's tasks; Task 6's records cover both.

## Global Constraints

- **The Mac only.** The iPhone's list, the mirror and every iOS layout test behave exactly as before. `thread.brief` is never sent while `relaysThroughHub` is true and is not a relayed method.
- **Nothing new is exposed.** A brief holds only what `thread.read` already returns for the thread. The excerpt is cleaned and screened as session import's previews are (`PreviewText`); a reply that fails the screen is never returned.
- **`thread.brief` stays a plain read:** it reconciles nothing, loads no history, marks nothing read, and never reads every display item of a thread.
- **The views only draw.** What the popover says and offers is decided by `PopoverContent.of`; whether it is open is decided by `PopoverHover`. No view decides either.
- **The popover answers only what it shows in full**, by the card's own rule: its ask, chip, directory, "and N more" and buttons are a `CardContent`, drawn as the card draws them.
- **A press is guarded as on a card.** The popover's answer buttons (Allow once, Deny, a choice) are held disabled for `AnswerHold.interval` after the popover opens, moves to another row or changes what it says, and whenever the list's own hold is on. Archive, Open, Review and Answer are never held.
- **It never opens by itself**, never for the selected thread, never for a card, and never covers the list.
- **Numbers, exactly** (from the approved mockup): content 256 pt wide, padding 12 top and bottom, 14 at the sides. Line 1: the state's mark and the status line, 11 pt on a 14 pt line, `subtle`, 6 pt apart. A quiet thread has no mark, and its status line starts at the leading edge. Title: 13 pt semibold on a 17 pt line, up to two lines, 3 pt under line 1. Body: 12 pt on a 17 pt line, `muted`, up to four lines, 4 pt under the title. Chip and directory as on the card, 8 pt under the body. Footer: 11 pt on a 14 pt line, `subtle`, 8 pt above it. Buttons: the card's capsules, 6 pt apart, 10 pt above them. The popover's arrow points at the row's vertical centre.
- **Chrome, exactly** (the mockup's; the owner chose it over the system popover): fill `LLA.Color.bg`, continuous radius 12, its leading edge 10 pt from the sidebar's trailing edge, its top 7 pt above the row's top, so the arrow (a 10 pt square turned 45 degrees, half outside the leading edge, the popover's fill) sits at the row's vertical centre. Light: a 0.5 pt line of black 12%, a shadow of black 6% (blur 2, y 1) and one of black 14% (blur 28, y 10). Dark: a 0.5 pt line of white 16% and a shadow of black 55% (blur 28, y 10). Blur is CSS's; SwiftUI's shadow radius is half of it. The arrow carries the line on its two outer sides. The popover is kept 8 pt inside the window: where it would pass the bottom it moves up and the arrow stays at the row's centre. Moving to another row eases its top over 0.16 s; under Reduce Motion it moves at once. Its top never moves when its height changes.
- **Timing, exactly:** opens after the pointer has rested on one row for 0.5 s; closes 0.15 s after the pointer has left both the row and the popover.
- **Easing:** line 3 fades in over the list's opacity time (`SidebarMotion`); under Reduce Motion it appears at once.
- `LLA.Color` values only; no danger colour.
- `WorkspaceUI` talks only to `WorkspaceClient` and imports no new module.
- Commit only on the current branch, staging files by name. Never stage `Tests/macOSSmoke/Harness/SmokeScript.swift`, `Tests/macOSSmoke/UITests/SidebarLookSmokeTests.swift` or the uncommitted line in `Tests/macOSSmoke/Harness/SmokeApp.swift` (scratch aids). Do not push or open a pull request.
- Before each commit: `git ls-files -z 'Sources/*.swift' 'Tests/*.swift' 'Apps/*.swift' Package.swift | xargs -0 swift format lint --strict` prints nothing.
- Do not download anything; PostgreSQL for the tests is already under `.build/postgres`.

## Calls made here that the owner has not seen

1. **The long ages.** The spec gives examples ("Waiting 4 min", "Replied 1 hr ago", "Last active 2 days ago"). The full rule here: under a minute is "under a minute" after "Waiting" and "Working for", and "just now" in place of "N ago"; then "N min", "N hr", "1 day" / "N days", "1 week" / "N weeks".
2. **The excerpt is 280 characters at most**, cleaned and screened by `PreviewText`'s rule (which today clips at 240 for import; the brief's limit is its own).
3. **A reply that fails the screen reads as "No messages yet"**, as a thread with no reply does: the coordinator returns no excerpt for it and says nothing more.
4. **An archived thread's popover offers Unarchive** where another offers Archive.
5. **The pointer may cross the gap** between the row and the popover: the popover closes 0.15 s after the pointer left both, not at once.
6. **The mechanism is a drawn overlay**, one per window, laid over the window's content from `WorkspaceRootView`, so it can stand over the detail column without a second window and never takes key status. (The owner chose the mockup's drawn chrome over the system popover.) Task 5 first proves in the running app that the overlay draws above the detail column; if it cannot, it becomes a borderless, non-activating child panel hosting the same view.
7. **VoiceOver's "Show details"** opens the popover without the pointer; it stays until the action is used again, the row is clicked, the list scrolls or the window stops being key.
8. **The mockup's "↩ Open" hint is not drawn**: the sidebar takes no keyboard focus (the spec's non-goal).

## Review Focus

1. **A read that comes back late.** The pointer moved on, or the popover closed, before its brief arrived. The reply must not be kept for a thread that is neither blocked nor peeked, and must not show under another row. Pinned in Task 3 (`aPeeksReplyAfterThePeekEndedIsDropped`).
2. **The pointer crossing from the row into the popover.** It must stay open across the gap, and close when the pointer has left both. Pinned in Task 4 (`thePointerMayCrossToThePopover`).
3. **Content changing under the pointer.** The popover opens with the fallback and Open, then its brief arrives and Allow once takes that place; or the next request takes the answered one's. The answer must be held for a second each time. Pinned in Task 5 (`thePopoversAnswersAreHeldWhenItOpensAndWhenItChanges`).
4. **The hovered thread becomes the selected thread, or becomes a card.** The popover must close and not reopen for it. Pinned in Task 4 (`aSelectedThreadNeverHasAPopover`) and Task 5 (`aRowThatLeftTheListClosesItsPopover`).
5. **Two windows peek the same thread.** One closing must not drop the brief the other is showing. Pinned in Task 3 (`peeksAreCounted`).

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceProtocol/Commands.swift`, `PreviewText.swift` (modify) | `ThreadBrief`'s `details` parameter and result fields; the reply excerpt |
| `Sources/WorkspaceStorage/WorkspaceDatabase.swift` (modify) | the three narrow reads the details need |
| `Sources/Coordinator/SessionService.swift` (modify) | `threadBrief` fills the details when asked |
| `Tests/Fixtures/sidebar/brief-details.json` (new) | one detailed `thread.brief` result |
| `Sources/WorkspaceUI/Sidebar/PopoverContent.swift` (new) | `PopoverContent`, `LongAge`: the popover's words and buttons as pure functions |
| `Sources/WorkspaceUI/DenseTranscript.swift` (modify) | `doing(turn:items:)`: the activity line's words for one turn |
| `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Briefs.swift`, `WorkspaceModel+Sidebar.swift`, `WorkspaceModel.swift` (modify) | peeks, detailed briefs, `popoverContent(for:)` |
| `Sources/WorkspaceUI/Sidebar/PopoverHover.swift` (new) | which row's popover is open, from events and time |
| `Sources/WorkspaceUI/Sidebar/SidebarPopover.swift` (new) | the popover's content view and its chrome |
| `Sources/WorkspaceUI/Sidebar/SidebarPeek.swift` (new) | one window's popover state (`SidebarPeek`), where it stands (`PopoverPlacement`) and the layer that draws it (`SidebarPopoverLayer`) |
| `Sources/WorkspaceUI/Sidebar/SidebarRow.swift`, `SidebarList.swift`, `Sources/WorkspaceUI/SidebarView.swift`, `Sources/WorkspaceUI/WorkspaceRootView.swift` (modify) | hover reporting, the one popover's layer, the row's accessibility actions |

---

### Task 1: The brief's details

**Files:**
- Modify: `Sources/WorkspaceProtocol/Commands.swift`, `Sources/WorkspaceProtocol/PreviewText.swift`, `Sources/WorkspaceStorage/WorkspaceDatabase.swift`, `Sources/Coordinator/SessionService.swift`
- Create: `Tests/Fixtures/sidebar/brief-details.json`
- Test: `Tests/CoordinatorTests/ThreadBriefTests.swift`, `Tests/WorkspaceProtocolTests/ConversationCommandTests.swift` (`ThreadBriefCommandTests`), the storage tests' file for display items, and `PreviewText`'s tests

**Interfaces:**
- Produces:
  ```swift
  // ThreadBrief.Params gains (absent decodes as nil, which means false):
  public var details: Bool?
  public init(threadId: String, details: Bool? = nil)

  // ThreadBrief.Result gains, all nil unless details were asked for:
  /// The thread's latest turn.
  public var turn: Turn?
  /// While that turn is running or has open work: its items whose status is "inProgress", every item
  /// under one of them and every item above one of them (by `parentNativeItemId`), in sequence order.
  public var steps: [DisplayItem]?
  /// The latest reply's text, cleaned, screened and cut to `PreviewText.replyLimit` characters.
  public var excerpt: String?
  public init(threadId: String, requests: [RuntimeRequest], turn: Turn? = nil,
              steps: [DisplayItem]? = nil, excerpt: String? = nil)

  // PreviewText
  public static let replyLimit = 280
  /// `excerpt`'s cleaning and screening with the brief's own limit; nil when nothing readable is left
  /// or the text fails the screen. A cut excerpt ends with "…" within the limit.
  public static func replyExcerpt(_ text: String) -> String?
  ```
- "The latest reply" is the thread's last display item, by sequence, with role assistant, type `agentMessage`, no `parentNativeItemId` in its payload and non-blank `payload.text`.
- "Running or has open work" is `DenseTranscript`'s own rule for a line that runs: the turn's status is submitting, running, waiting for the owner or stopping, or it is terminal with `openWork > 0`. `steps` is an empty array, not nil, for a detailed brief whose turn has ended.

- [ ] **Step 1: Write the failing tests**
  - `PreviewText`: `replyExcerpt` of 280 characters is returned whole; of 281 is 280 characters ending "…"; whitespace runs and line breaks become single spaces; `"token: abc123defgh"`, `"{\"a\":1}"` and `"   "` return nil.
  - Storage: the three reads below, each against a thread with two turns, a sub-agent call with a child, and two replies.
  - `ThreadBriefTests`: without `details`, `turn`, `steps` and `excerpt` are nil and `requests` is as before. With `details`, for a thread whose fake-Codex turn is running a command: `turn?.id` is the latest turn's, `steps` holds the in-progress command item; for an in-progress agent with a child, the agent and its child are both there, and a finished sibling step is not; after the turn ends, `steps == []` and `excerpt` is the reply's text; a reply that fails the screen gives `excerpt == nil`. A detailed read changes no row (the thread's `lastReadTurnId`, its turns' and requests' `updatedAt`).
  - `ThreadBriefCommandTests`: `brief-details.json` decodes into `ThreadBrief.Result` with a turn, three steps (a command, an agent, the agent's child) and an excerpt; the existing `brief.json` still decodes, with the three new fields nil; `Params(threadId: "t")` encodes with no `details` key.

- [ ] **Step 2: Run them and see them fail**

  Run: `swift test --filter 'ThreadBriefTests|ThreadBriefCommandTests|PreviewText'`
  Expected: compile failures naming `details`, `replyExcerpt`.

- [ ] **Step 3: Implement**
  - `WorkspaceDatabase`: `latestTurn(threadId:) -> Turn?`, `displayItems(turnId:) -> [DisplayItem]` (sequence order) and `latestReplyText(threadId:) -> String?` (the rule above, in SQL, one row). None reads the thread's other items.
  - `SessionService.threadBrief`: when `params.details == true`, fill the three fields from those reads; choose `steps` in Swift from the turn's items.
  - `PreviewText.replyExcerpt`: share `excerpt`'s cleaning and screening (one implementation with a limit), leaving `excerpt`'s own results unchanged.

- [ ] **Step 4: Run the tests and see them pass**

  Run: `swift test --filter 'ThreadBriefTests|ThreadBriefCommandTests|ConversationCommandTests|PreviewText'` and the storage suite that holds the new tests.
  Expected: all pass.

- [ ] **Step 5: Commit** (`feat(coordinator): thread.brief returns a working turn's steps and the last reply's excerpt when asked`)

---

### Task 2: What a popover says

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/PopoverContent.swift`
- Modify: `Sources/WorkspaceUI/DenseTranscript.swift`
- Test: `Tests/WorkspaceUITests/PopoverContentTests.swift` (new), the `DenseTranscript` tests' file

**Interfaces:**
- Consumes: `CardContent`, `CardButton` (Plan 2); `ThreadBrief.Result`'s `turn`, `steps`, `excerpt` (Task 1); `ThreadState`; `Timestamp.date(from:)`.
- Produces:
  ```swift
  /// The details of a brief that the popover reads.
  struct BriefDetails: Equatable {
    var turn: Turn?
    var steps: [DisplayItem]
    var excerpt: String?
  }

  enum LongAge {
    /// "under a minute", "4 min", "2 hr", "1 day", "3 days", "1 week", "5 weeks"; each rounded down.
    static func text(since: Date, now: Date) -> String
    /// `text` and " ago", or "just now" under a minute.
    static func ago(since: Date, now: Date) -> String
  }

  struct PopoverContent: Equatable {
    enum Body: Equatable {
      /// A thread that needs the owner: the card's own ask, chip, directory and "and N more".
      case ask(CardContent)
      case words(String)
      /// Not read yet, or the read failed: line 3 is not drawn.
      case none
    }
    enum Actions: Equatable {
      case card([CardButton])
      case archive
      case unarchive
      case none
    }
    var state: ThreadState
    var statusLine: String
    var title: String
    var body: Body
    /// "hub · Codex"; a part that is missing is left out, and nil when both are.
    var footer: String?
    var actions: Actions

    struct Input {
      var thread: ConversationThread
      var state: ThreadState
      var needsOwner: Bool
      /// The card's content for a thread that needs the owner.
      var card: CardContent?
      /// Nil until a detailed brief is stored.
      var details: BriefDetails?
      var project: String?
      var agent: String?
      var now: Date
    }
    static func of(_ input: Input) -> PopoverContent
  }

  extension DenseTranscript {
    /// What the turn's activity line says the turn is doing ("Working", a step's name, "Waiting for
    /// you", "Stopping"), from the same code that draws the line; nil for a turn whose line has ended.
    static func doing(turn: Turn, items: [DisplayItem]) -> String?
  }
  ```

- [ ] **Step 1: Write the failing tests**, a table per rule:
  - `LongAge`: 0 s and 59 s "under a minute" / "just now"; 60 s "1 min"; 59 min "59 min"; 60 min "1 hr"; 23 hr "23 hr"; 24 hr "1 day"; 6 days "6 days"; 7 days "1 week"; 35 days "5 weeks"; a `since` after `now` reads as under a minute.
  - Status line, by state, with the thread's last activity 4 minutes before `now` (its `createdAt` when it has none): approve and reply "Waiting 4 min"; failed "Failed 4 min ago"; finished "Replied 4 min ago"; quiet "Last active 4 min ago"; working with `details.turn.createdAt` 6 minutes before `now` "Working for 6 min", and with no details "Working"; a time that cannot be read gives the state's word alone ("Waiting", "Failed", "Replied", "Working", "Last active").
  - Title: the thread's title, "Untitled" when empty.
  - Body: needs the owner gives `.ask(card)`, and `.none` when `card` is nil; working with details gives `.words(DenseTranscript.doing(...) ?? "Working")`, without details `.none`; failed and read gives `.words("The turn failed.")` with or without details; finished and quiet with an excerpt give `.words(excerpt)`, with details and no excerpt `.words("No messages yet")`, without details `.none`.
  - Footer: "hub · Codex"; "Codex" with no project; "hub" with no agent; nil with neither.
  - Actions: needs the owner gives `.card(card.buttons)`; working `.none`; an archived thread `.unarchive`; every other `.archive`.
  - `DenseTranscript.doing`: a running turn with an in-progress command names it as the transcript's line does (compare with `entries(items:turns:open:)`'s `.line` text for the same input); a running turn with no items "Working"; a turn waiting for the owner "Waiting for you"; a stopping turn "Stopping"; a terminal turn with `openWork == 1` and an in-progress agent names the agent; a completed turn nil.

- [ ] **Step 2: Run them and see them fail**

  Run: `swift test --filter 'PopoverContentTests|DenseTranscript'`
  Expected: compile failures naming `PopoverContent`, `LongAge`, `doing`.

- [ ] **Step 3: Implement** `PopoverContent.swift` and `DenseTranscript.doing`. `doing` calls the existing private `activityLine` (or `entries` and takes the turn's `.line`): it adds no second wording.

- [ ] **Step 4: Run the tests and see them pass** (same filter). Expected: all pass.

- [ ] **Step 5: Commit** (`feat(sidebar): a popover's words and buttons as a pure function`)

---

### Task 3: The model reads a brief for a peeked thread

**Files:**
- Modify: `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Briefs.swift`, `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift`, `Sources/WorkspaceUI/WorkspaceModel.swift`
- Test: `Tests/WorkspaceUITests/SidebarBriefTests.swift`, `Tests/WorkspaceUITests/SidebarModelTests.swift`

**Interfaces:**
- Consumes: `BriefDetails`, `PopoverContent` (Task 2); `ThreadBrief.Params.details` (Task 1).
- Produces:
  ```swift
  // StoredBrief gains:
  /// What a detailed read returned; nil for a brief read without details.
  var details: BriefDetails?

  extension WorkspaceModel {
    /// A popover began showing the thread: counts it, and reads its brief with details unless a
    /// current detailed one is stored. Does nothing while relaying through the hub.
    func beginPeek(_ threadId: String)
    /// The popover stopped showing it. At a count of zero the thread's brief is dropped unless the
    /// thread is blocked.
    func endPeek(_ threadId: String)
    func isPeeked(_ threadId: String) -> Bool
    /// What the thread's popover says and offers now.
    func popoverContent(for thread: ConversationThread) -> PopoverContent
    /// The popover's Archive and Unarchive.
    func archiveFromList(_ thread: ConversationThread, archived: Bool) async
  }
  ```
- Rules:
  - A thread wants a brief when it is blocked (as now) **or** peeked. A peeked thread may be in any state and may be archived; a deleted one never wants one.
  - Every read of a peeked thread asks for details. A stored brief without details is not current for a peeked thread.
  - A reply is kept only if the thread still wants a brief when it arrives. A blocked thread whose peek ended keeps the reply's requests. Plan 2's guards on a reply (the key, the request-target revision, the account generation, the client) all stay, in their order.
  - `beginPeek` clears the thread's remembered failed read, so a popover opened again reads again.
  - `forgetBriefs` clears the peeks; an `endPeek` with no count does nothing.
  - `popoverContent(for:)` builds `PopoverContent.Input`: `card` is `cardContent(for:)` when `Attention.needsOwner(thread)`, else nil; `project` is the thread's environment's `displayName` (nil with none); `agent` is its connection's `label`.
  - `archiveFromList` calls `updateThread(id:archived:)`.

- [ ] **Step 1: Write the failing tests** (against the fake client the brief tests already use):
  - `aPeekReadsADetailedBrief`: a finished thread has no brief; `beginPeek` sends one `thread.brief` with `details: true`; the reply's turn, steps and excerpt are stored; `popoverContent(for:).body == .words(excerpt)`.
  - `aPeekOfABlockedThreadReadsItsDetails`: a blocked thread with a current plain brief is read again with details on `beginPeek`, and its requests and their routing identities are as before.
  - `aPeeksReplyAfterThePeekEndedIsDropped`: `beginPeek`, then `endPeek` before the reply; the reply stores nothing for a thread that is not blocked, and `briefs` has no entry for it.
  - `peeksAreCounted`: two `beginPeek`s and one `endPeek` keep the brief; the second `endPeek` drops it.
  - `endingAPeekKeepsABlockedThreadsBrief`.
  - `aFailedPeekIsReadAgainOnTheNextPeek`.
  - `aPeekSendsNothingWhileRelaying`.
  - `refreshBriefsKeepsAPeekedThreadsBrief`: a refresh while a quiet thread is peeked does not drop its brief, and drops it once the peek ended.
  - `thePopoverOfAThreadThatNeedsTheOwnerCarriesItsCard`: `popoverContent(for:)` for a dismissed card's row is `.ask(cardContent(for:))` with `.card(buttons)`.
  - `archivingFromThePopoverArchivesTheThread`.

- [ ] **Step 2: Run them and see them fail**

  Run: `swift test --filter 'SidebarBriefTests|SidebarModelTests'`
  Expected: compile failures naming `beginPeek`, `popoverContent`.

- [ ] **Step 3: Implement.** The peeks are a counted dictionary on the model, not observed. Keep `readBrief`'s existing guards in their order; the only new decisions are "wants a brief" and "asks for details".

- [ ] **Step 4: Run the tests and see them pass**

  Run: `swift test --filter 'SidebarBriefTests|SidebarModelTests|SidebarAnswerTests'`
  Expected: all pass, the Plan 2 tests unchanged.

- [ ] **Step 5: Commit** (`feat(sidebar): the model reads a detailed brief while a popover shows a thread`)

---

### Task 4: When a popover is open

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/PopoverHover.swift`
- Test: `Tests/WorkspaceUITests/PopoverHoverTests.swift` (new)

**Interfaces:**
- Produces:
  ```swift
  /// Which row's popover is open in one window, from the pointer's events and the time. A value type:
  /// every event returns nothing and changes `shown`; `deadline` says when to call `tick` next.
  struct PopoverHover: Equatable {
    static let openDelay: TimeInterval = 0.5
    static let closeDelay: TimeInterval = 0.15

    /// The thread whose popover is open.
    private(set) var shown: String?
    /// When `tick` next has something to do, if it does.
    var deadline: Date? { get }

    /// The pointer entered or left a row. `selected` is the window's selected thread.
    mutating func rowHover(_ threadId: String, inside: Bool, selected: String?, now: Date)
    /// The pointer entered or left the popover.
    mutating func popoverHover(inside: Bool, now: Date)
    /// A row was clicked, the list scrolled, or the window stopped being key.
    mutating func dismiss()
    /// VoiceOver's "Show details": opens the row's popover, or closes it if it is the one open.
    mutating func toggle(_ threadId: String, selected: String?)
    /// The rows the list draws now, and the selection: closes a popover whose row is gone or selected.
    mutating func rowsChanged(_ threadIds: Set<String>, selected: String?)
    /// Time passed: opens a rested row's popover, closes one the pointer has left.
    mutating func tick(now: Date)
  }
  ```

- [ ] **Step 1: Write the failing tests**
  - `restingOnARowForHalfASecondOpensItsPopover`: enter at t; `tick(t + 0.49)` shows nothing; `tick(t + 0.5)` shows the row; `deadline` was `t + 0.5`.
  - `leavingBeforeHalfASecondOpensNothing`.
  - `movingToAnotherRowWhileOpenMovesItAtOnce`: with A shown, entering B shows B in that call, with no tick.
  - `movingToAnotherRowBeforeOpeningStartsTheRestAgain`.
  - `thePointerMayCrossToThePopover`: A shown; leave A at t; enter the popover at t + 0.1; `tick(t + 1)` still shows A. Then leave the popover at u; `tick(u + 0.14)` shows A; `tick(u + 0.15)` shows nothing.
  - `leavingBothClosesAfterTheDelay`, and re-entering the row within the delay keeps it open.
  - `aClickAScrollOrLosingKeyClosesAtOnce`: `dismiss()` clears `shown` and any pending open; the pointer still resting on the row does not reopen it until it leaves and enters again.
  - `aSelectedThreadNeverHasAPopover`: entering the selected thread's row never opens; `rowsChanged` with the shown thread now selected closes it; `toggle` on the selected thread does nothing.
  - `aRowThatIsGoneClosesItsPopover`: `rowsChanged` without the shown id closes it.
  - `showDetailsOpensWithoutThePointer`: `toggle(A)` shows A with no rest; a tick long after keeps it (no pointer ever entered); `toggle(A)` again closes it; `toggle(B)` while A is shown shows B; after `toggle(A)`, the pointer entering and leaving A closes it by the usual delay.

- [ ] **Step 2: Run them and see them fail** (`swift test --filter PopoverHoverTests`; compile failure naming `PopoverHover`).

- [ ] **Step 3: Implement** `PopoverHover`. It holds only values (ids, dates, flags) and reads no clock of its own.

- [ ] **Step 4: Run the tests and see them pass.**

- [ ] **Step 5: Commit** (`feat(sidebar): when a row's popover opens and closes, as a pure rule`)

---

### Task 5: The popover on screen

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/SidebarPopover.swift`, `Sources/WorkspaceUI/Sidebar/SidebarPeek.swift`
- Modify: `Sources/WorkspaceUI/Sidebar/SidebarRow.swift`, `Sources/WorkspaceUI/Sidebar/SidebarList.swift`, `Sources/WorkspaceUI/SidebarView.swift`, `Sources/WorkspaceUI/WorkspaceRootView.swift`, `Sources/WorkspaceUI/Sidebar/SidebarCard.swift` (only to share the chip, the directory line, "and N more", the capsules and the refusal with the popover)
- Test: `Tests/WorkspaceUITests/SidebarPopoverTests.swift` (new), `Tests/WorkspaceUITests/SidebarViewsTests.swift`

**Interfaces:**
- Consumes: `PopoverContent`, `WorkspaceModel.popoverContent(for:)`, `beginPeek`, `endPeek`, `archiveFromList`, `answerFromList`, `openFromSidebar` (Tasks 2, 3, Plan 2); `PopoverHover` (Task 4); `AnswerHold`; `SidebarCard`'s drawing of a `CardContent`'s chip, directory, "and N more", buttons, progress and refusal.
- Produces:
  ```swift
  /// A row's popover: the mark and status line, the title, what the thread asks, does or last said,
  /// the project and agent, and the buttons. Draws a `PopoverContent`; decides nothing.
  struct SidebarPopover: View {
    init(model: WorkspaceModel, thread: ConversationThread, answersHeld: Bool, close: @escaping () -> Void)
    static let width: CGFloat = 256
  }

  /// One window's popover: which row's is open, and where that row is.
  @MainActor @Observable final class SidebarPeek {
    var hover = PopoverHover()
    /// The rows' fills in the window's (global) space, by thread id, as the rows report them.
    var rowFrames: [String: CGRect] = [:]
  }

  enum PopoverPlacement {
    static let gap: CGFloat = 18        // from the row's fill (x 232) to the popover (x 250)
    static let rise: CGFloat = 7        // the popover's top above the row's top
    static let margin: CGFloat = 8      // kept inside the window
    /// The popover's top-left corner and the arrow's centre below its top, in the layer's space.
    static func place(row: CGRect, height: CGFloat, bounds: CGRect) -> (origin: CGPoint, arrow: CGFloat)
  }

  /// Draws the window's one popover over its content. Applied once, in `WorkspaceRootView`.
  struct SidebarPopoverLayer: View { init(model: WorkspaceModel, peek: SidebarPeek) }
  ```
  `WorkspaceRootView` owns one `SidebarPeek` per window (`@State`) and puts it in the environment; on iOS no layer is added and no row reports to it.
  `SidebarRow` gains `onHover: (Bool) -> Void` and `onDetails: () -> Void` parameters (defaults that do nothing), and reports its click to the list.

- [ ] **Step 1: Prove the mechanism in the running app, before writing the rest.** Build the smoke harness app as the earlier looks did (scratch `B4APP_DATA_DIR` and `B4APP_RUNTIME_DIR` under `$TMPDIR`, the fake Codex; never the owner's data). Add an `.overlay(alignment: .topLeading)` to the split view in `WorkspaceRootView` that draws a 256 by 120 pt placeholder with a shadow at the position of a hovered sidebar row (the row reports its frame in the global space into an object in the environment), and check all of:
  1. the placeholder and its shadow are drawn above the detail column's content (a thread's transcript, the empty state and the right panel), in light and dark;
  2. it stands at x 250, beside the row, and follows the row when the list scrolls or the window resizes;
  3. the pointer over the placeholder is reported to it (`onHover`), and a button in it can be pressed;
  4. clicks beside it reach the detail column as before.

  If the overlay cannot draw above the detail column, host `SidebarPopoverLayer`'s popover in a borderless, non-activating child panel of the window instead, placed by the same `PopoverPlacement`. Say in the report which stands and what was seen for each of the four.

- [ ] **Step 2: Write the failing tests** (hosted as `SidebarCardTests` hosts a card):
  - `thePopoverIs256Wide`, and its paddings and the gaps between its lines are the constraint's numbers (measure the hosted view as `SidebarCardTests` measures a card).
  - `PopoverPlacement`: a row at y 100 to 130 with its fill ending at x 232 gives an origin of (250, 93) and an arrow at 22; a row near the bottom of the bounds moves the popover up to end 8 pt above the bottom, with the arrow still at the row's centre; a taller popover with the same row has the same origin (its top never moves); a row above the bounds' top keeps the popover 8 pt below it.
  - `thePopoversChromeIsTheMockups`: fill, radius 12 and, per appearance, the line's and each shadow's colour, opacity, radius and offset are the constraint's numbers (as constants the view draws from).
  - `thePopoverDrawsItsContent`: for a finished thread with an excerpt, the status line, the title, the excerpt, "hub · Codex" and Archive are there; for a working thread there is no button; for an archived thread the button reads Unarchive.
  - `aThreadThatNeedsTheOwnerDrawsItsCardsAskAndButtons`: a dismissed card's row: the chip's lines are the card's (`CardContent.chipLines`), the directory and "and 2 more" are drawn, and the buttons are the card's.
  - `lineThreeIsAbsentUntilTheBriefArrives`: with `.none` the popover is shorter by the body's height and gap, and lines 1, 2 and 4 are in the same places.
  - `thePopoversAnswersAreHeldWhenItOpensAndWhenItChanges`: a popover whose content turns from the fallback's Open to Allow once keeps Allow once disabled until `AnswerHold.interval` has passed (use the injectable interval the list's tests use), its accessibility action sends nothing while held, and Archive and Open are never disabled; `answersHeld: true` from the list holds them too.
  - `aRefusalIsDrawnInThePopover`: as on the card, up to four lines, with the full words in its help and label.
  - `archiveFromThePopoverClosesIt`: pressing Archive calls `close` and archives the thread.
  - `SidebarViewsTests`: `aRowReportsItsHover`; `aRowThatLeftTheListClosesItsPopover` (the list calls `rowsChanged` with its rows and the selection whenever its items change); `aRowSpeaksItsPopoversActions` (the row's accessibility actions are "Show details" and then Archive, or the card's buttons for a thread that needs the owner, and an answer through the row's action passes the same hold).

- [ ] **Step 3: Run them and see them fail** (`swift test --filter 'SidebarPopoverTests|SidebarViewsTests'`).

- [ ] **Step 4: Implement**
  - `SidebarPopover` draws `model.popoverContent(for: thread)`. It shares the card's drawing of a `CardContent` by moving those pieces of `SidebarCard` into views both use; the card must draw exactly as before (`SidebarCardTests` and the two captures unchanged).
  - The window's `SidebarPeek` holds the one `PopoverHover`. `SidebarList` passes each row's hover, click and "Show details" to it, calls `rowsChanged` when its items or the selection change, and `dismiss()` when the list scrolls (`onScrollGeometryChange` on the sidebar's scroll view) and when the window stops being key (`controlActiveState`). Each row reports its fill's frame in the global space. A task keyed on `hover.deadline` sleeps until it and calls `tick`.
  - `SidebarPopoverLayer` draws `hover.shown`'s thread at `PopoverPlacement.place`, reports the pointer over the popover to `hover`, and is hit-tested only where the popover is.
  - The one popover shows `hover.shown`'s thread. Showing a thread calls `model.beginPeek`, and ceasing to show it `model.endPeek`, exactly once each, including when the window closes.
  - The popover's own hold: an `AnswerHold` that notes the pair (thread id, `PopoverContent`); its answers are disabled while it holds or while the list's hold is on.
  - A click on the row dismisses the popover and opens the thread as before. Open, Review and Answer in the popover open the thread and dismiss it.

- [ ] **Step 5: Run the tests and see them pass**

  Run: `swift test --filter 'Sidebar|CardContent|PopoverContent|PopoverHover|SnapshotTests'`
  Expected: all pass; `docs/screenshots/sidebar-cards-light.png` and `-dark.png` byte for byte unchanged.

- [ ] **Step 6: Commit** (`feat(sidebar): every row has a popover`)

---

### Task 6: Captures, the look, the gate and the records

**Files:**
- Modify: `Tests/WorkspaceUITests/SnapshotTests.swift`, `docs/milestones.md`, `AGENTS.md`
- Create: `docs/screenshots/sidebar-popover-light.png`, `docs/screenshots/sidebar-popover-dark.png`, `docs/decisions/D-NNN-sidebar-popover.md`, `docs/verification/2026-12-22-sidebar-popover.md`

- [ ] **Step 1: The captures.** A capture test, `theMacSidebarsPopoversShowTheirThreads`, beside `theMacSidebarsCardsShowTheirAsks`, draws five popovers in one image, light and dark: a dismissed card's row with a command (chip, directory, Allow once and Deny); a working thread naming its step, with no button; a failed thread already read; a finished thread with a four-line excerpt and Archive; a quiet thread with "No messages yet". No fixture in it names a person: paths are under `/Users/dev/app`. Open both files and check them by eye.

- [ ] **Step 2: The look, in the running app** (scratch data, the fake Codex, as Task 5's first step), in light and dark, saying for each what was seen:
  - resting on a row opens its popover after half a second, and a pass across the list without resting opens none;
  - moving from row to row with one open; crossing into the popover; leaving both;
  - a click on the row, a scroll, and another app taking key each close it;
  - the selected thread's row opens none;
  - a working thread names its step and "Working for N min"; a finished one shows its reply's excerpt, fading in;
  - Archive from the popover closes it and the row eases out;
  - a dismissed card's row: its popover answers with Allow once, the buttons held for the first second; the answered row leaves and the popover closes;
  - the two answer guards fixed before this plan: a command with a word longer than 24 characters offers Review; an error banner appearing above the list holds the cards' answers;
  - whether a notice in the sidebar's footer, below the list, coming or going while the list is scrolled to its end moves the cards (the answers' hold does not watch the footer): say what was seen, and do not change it here;
  - Reduce Motion (if the harness can set it without changing a system setting; otherwise say it was not seen).

- [ ] **Step 3: The gate.** `./Scripts/generate-project.sh`; both `xcodebuild` builds from AGENTS.md; the tracked-files lint; CI's three `swift test` processes exactly as `.github/workflows/ci.yml`'s Test step runs them (with `B4APP_TEST_POSTGRES_DIR` under `$TMPDIR`, and the cluster stopped afterwards); `./Scripts/test-ios-layout.sh`; `Scripts/docs-index.sh --check`. Keep each command's last result line.

- [ ] **Step 4: The records.**
  - `docs/decisions/D-NNN-sidebar-popover.md` (`Scripts/docs-index.sh --next` for the number, which may change when the pull request opens): the popover, the brief's details, the calls in "Calls made here that the owner has not seen", the owner's choice of the mockup's drawn chrome over the system popover, the mechanism that stands, and the popover's shadow as the exception to D-036 the design names. It amends D-342 (never edit D-342's file).
  - `docs/verification/2026-12-22-sidebar-popover.md`: the gate's result lines, the look's findings, and what was not seen. It also covers the answer-guard fix on this branch.
  - `docs/milestones.md`: one line for the popover, with implemented and fixture-tested as they stand.
  - `AGENTS.md`'s "The Mac's list" paragraph: the popover's files and rules; drop the sentence that says the popover is the design's third plan.

- [ ] **Step 5: Commit** (`test(sidebar): the popover's captures`, then `docs(sidebar): the popover's decision and gate record`)
