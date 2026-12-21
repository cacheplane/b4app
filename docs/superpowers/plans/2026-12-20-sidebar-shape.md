# The Mac Sidebar's Shape Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Redraw the Mac's thread list as count tiles that filter, cards for threads that need the owner, plain one-line rows, collapsible projects and the hairline, using only what the list already knows.

**Architecture:** A pure `SidebarLayout` turns the threads, the arrangement, the pressed tile, the dismissed cards and the collapsed projects into one flat list of items (cards, gaps, headings, rows, an empty line) plus the three counts; the Mac's views only draw it, each item easing in and out. A card's edge is a pure function of time (`CalloutEdgeFrame`), as the arrival trace is. The iPhone keeps `ListLayout`, `ThreadRow` and its list untouched.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing. The package compiles with default MainActor isolation, so tests that call `WorkspaceUI` code are `@MainActor`.

**Spec:** `docs/superpowers/specs/2026-12-20-sidebar-callouts-design.md`

This is the first of three plans for that design. It builds everything that needs no new data: a card here shows its header, the words the list already has (today's status phrase) and an Open button, which the design calls the form a card has "until the thread's brief has arrived". The second plan adds the brief, the real ask and the answer buttons; the third adds the popover. Each is written after the one before it lands, from the names that one produced.

## Global Constraints

- **The Mac only.** The iPhone's list, `ListLayout`, `ThreadRow`, `ThreadRowContent`, the widget and every iOS layout test behave exactly as before. New views are used only on the Mac but must compile for iOS (`WorkspaceUI` builds for both); wrap in `#if os(macOS)` only what cannot compile there.
- **The views only draw.** Which threads are cards, the order, the gaps, the counts, the roll-ups and the empty line are `SidebarLayout`'s; no view decides any of them.
- **A thread needs the owner** when its state is approve or reply, or failed with its latest turn not the turn the owner last read. That one rule (`Attention.needsOwner`) decides the "Need you" count, cards, medium titles and ink times.
- **States, their order, the badge and notifications are unchanged.** Nothing in `Attention.state(of:)`, `Attention.ordered`, `Attention.countsTowardBadge`, the hub or `Tests/Fixtures/sync/attention.json` changes.
- **Numbers, exactly:** sidebar 240 pt, rows and cards fill x 8 to 232. Row 30 pt, radius 8, 1 pt apart. Card radius 10 (continuous), padding 11, 6 pt apart. Gaps: 8 pt after the cards, 14 pt between sections, 24 pt before the archived block, 6 pt above a project heading. Heading 28 pt. Tiles: 6 pt apart, 12 pt from the sides, 12 pt above the list, radius 10. Row and card titles 13 pt; times mono 10.5 pt; card ask 11.5 pt on a 16 pt line; tile count 18 pt semibold, tile label 10.5 pt.
- **Easing:** height over 0.32 s and opacity over 0.24 s, ease-out; under Reduce Motion a 0.2 s cross-fade with no height animation; the first drawing of a window is not animated.
- **The hairline:** attention line ink at 32% in light and 37% in dark, one device pixel, inset; two laps in 3.5 s; the breath starts 8 s after the card appeared, eases in over 6 s, is 18% deep on a 6 s cycle, in phase for every card; release over 0.45 s; under Reduce Motion no slide, lap or breath.
- **Only one moving thing.** In the Mac's list the approval mark does not pulse (`ThreadMark(..., acknowledged: true)`) and working titles do not shimmer. The working mark still turns.
- **No danger colour** in a mark, a card or a tile. `LLA.Color` values only; no new colour constants except the shadow's black and white.
- `WorkspaceUI` talks only to `WorkspaceClient` and imports nothing new. Secrets never enter UI state.
- Commit only on the current branch, one commit per task, staging files by name. Do not push or open a pull request. Trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift` exits 0.
- Do not download anything; PostgreSQL for the tests is already under `.build/postgres`.

## Review Focus

1. **A dismissed card whose thread gets a new request.** The owner hid a card and the thread asks again: the card must come back. Pinned in Task 3 (`aDismissedCardReturnsOnNewActivity`).
2. **A failed thread the owner opens.** Its card must not vanish under the click, and must become a row when the selection moves away. Pinned in Task 3 (`aFailedCardIsHeldWhileSelectedThenBecomesARow`).
3. **A filter that hides everything, or the selected thread.** The list says "Nothing is working." and the open thread stays open. Pinned in Task 2 (`aFilterWithNothingToShowSaysSo`) and Task 3 (`aFilterNeverChangesTheSelection`).
4. **A project whose every thread is a card, or is filtered out.** It has no heading, and a collapsed project never rolls up a card. Pinned in Task 2 (`aProjectOfOnlyCardsHasNoHeading`, `aCollapsedProjectRollsUpItsMostUrgentRowNotACard`).
5. **A connection filter with a tile.** The counts and the list both respect the view options' connection filter. Pinned in Task 3 (`theCountsRespectTheConnectionFilter`).

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceProtocol/Attention.swift` (modify) | `Attention.needsOwner(_:)` |
| `Sources/WorkspaceUI/Sidebar/CompactAge.swift` (new) | "now", "4m", "2h", "3d", "5w", and which time a row shows |
| `Sources/WorkspaceUI/Sidebar/SidebarLayout.swift` (new) | `SidebarFilter`, `SidebarLayout`: the pure list |
| `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift` (new) | dismissed cards, the held failed card, `sidebarLayout(filter:collapsed:)` |
| `Sources/WorkspaceUI/Sidebar/SidebarMotion.swift` (new) | the easing's numbers, animation and transition |
| `Sources/WorkspaceUI/Sidebar/SidebarTiles.swift` (new) | the three tiles |
| `Sources/WorkspaceUI/Sidebar/SidebarRow.swift` (new) | the 30 pt row |
| `Sources/WorkspaceUI/Sidebar/SidebarCard.swift` (new) | `CardContent`, `CardButton`, the card |
| `Sources/WorkspaceUI/Sidebar/SidebarList.swift` (new) | draws `SidebarLayout.items` |
| `Sources/WorkspaceUI/Theme/CalloutEdge.swift` (new) | `CalloutEdgeFrame`, `CalloutEdge.cadence`, the `.calloutEdge` modifier |
| `Sources/WorkspaceUI/ThreadRowActions.swift` (new) | the row's context menu, rename and delete, shared by `ThreadRow`, `SidebarRow` and `SidebarCard` |
| `Sources/WorkspaceUI/SidebarView.swift`, `ThreadListView.swift`, `WorkspaceModel.swift`, `ListLayout.swift` (modify) | wiring; the Mac's old list code removed |

---

### Task 1: Who needs the owner, and compact times

**Files:**
- Modify: `Sources/WorkspaceProtocol/Attention.swift`
- Create: `Sources/WorkspaceUI/Sidebar/CompactAge.swift`
- Test: `Tests/WorkspaceProtocolTests/AttentionTests.swift` (add), `Tests/WorkspaceUITests/CompactAgeTests.swift` (new)

**Interfaces:**
- Produces:
  - `extension Attention { public static func needsOwner(_ thread: ConversationThread) -> Bool }`
  - `enum CompactAge { static func text(since: Date, now: Date) -> String }`
  - `enum SidebarTime { static func text(for thread: ConversationThread, now: Date) -> String? }`

- [ ] **Step 1: Write the failing tests**

In `AttentionTests`, build threads the way that file already does:

```swift
@Test func approveAndReplyNeedTheOwner()          // state .approve → true; .reply with and without a pending request → true
@Test func anUnreadFailureNeedsTheOwner()         // failed, readTurnId != latestTurnId → true
@Test func aReadFailureDoesNot()                  // failed, readTurnId == latestTurnId → false, and its state is still .failed
@Test func finishedWorkingAndQuietDoNot()         // each → false
@Test func aThreadWithoutActivityDoesNot()        // activity nil → false
```

`CompactAgeTests` (`@Suite struct`, not `@MainActor`-dependent beyond the default):

```swift
@Test func underAMinuteIsNow() {
  #expect(CompactAge.text(since: t0, now: t0.addingTimeInterval(59)) == "now")
  #expect(CompactAge.text(since: t0, now: t0.addingTimeInterval(-30)) == "now")   // a clock a little ahead
}
@Test func minutesHoursDaysWeeks() {
  // 60 s → "1m", 59 min 59 s → "59m", 1 h → "1h", 23 h 59 min → "23h", 24 h → "1d", 6 d 23 h → "6d",
  // 7 d → "1w", 20 d → "2w", 400 d → "57w". Always rounded down.
}
@Test func aWorkingRowShowsNoTime()               // SidebarTime.text(for: working thread, now:) == nil
@Test func everyOtherRowShowsTheAgeOfItsLastActivity()   // approve/reply/failed/finished/quiet → CompactAge of lastActivityAt
@Test func aThreadWithoutActivityUsesItsCreation()       // activity nil → CompactAge of createdAt
```

- [ ] **Step 2: Run them and see them fail to compile**

Run: `swift test --filter "AttentionTests|CompactAgeTests"`
Expected: compile errors naming `needsOwner`, `CompactAge` and `SidebarTime`. Record the output.

- [ ] **Step 3: Implement**

`needsOwner` beside `countsTowardBadge`, with a doc comment saying how it differs from the badge (it counts a reply with no request; it does not count finished). `CompactAge` and `SidebarTime` in the new file; `SidebarTime` reads `Timestamp.date(from:)` as `ThreadRow.quietOpacity` does, and returns nil when the date cannot be read.

- [ ] **Step 4: Run the tests and see them pass**

Run: `swift test --filter "AttentionTests|CompactAgeTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

`feat(sidebar): who needs the owner, and compact times`

---

### Task 2: The pure list

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/SidebarLayout.swift`
- Modify: `Sources/WorkspaceUI/ListLayout.swift` (make `groups(_:environments:)` and `newestFirst(_:)` internal, not private; nothing else)
- Test: `Tests/WorkspaceUITests/SidebarLayoutTests.swift` (new)

**Interfaces:**
- Consumes: `Attention.needsOwner`, `Attention.ordered(_:by:)`, `ListLayout.rank(_:selection:)`, `ListLayout.Selection`, `ListLayout.Group`, `ListLayout.groups(_:environments:)`.
- Produces:

```swift
enum SidebarFilter: String, CaseIterable, Sendable {
  case needYou, working, finished
  var title: String        // "Need you", "Working", "Finished"
  var emptyText: String    // "Nothing needs you.", "Nothing is working.", "Nothing has finished."
  var mark: ThreadState    // .approve, .working, .finished
  /// `.needYou`: the thread needs the owner, or is the held failed card. `.working`, `.finished`: by state.
  func shows(_ thread: ConversationThread, heldCard: String?) -> Bool
}

struct SidebarLayout: Equatable {
  struct Counts: Equatable {
    var needYou = 0, working = 0, finished = 0
    subscript(filter: SidebarFilter) -> Int { get }
  }
  /// A collapsed project's mark: its most urgent thread that is not quiet and not a card.
  struct Rollup: Equatable { var thread: ConversationThread; var state: ThreadState; var needsOwner: Bool }
  enum Item: Equatable, Identifiable {
    case card(ConversationThread, project: String?)   // project named only under "By environment"
    case gap(id: String, height: CGFloat)
    case heading(ListLayout.Group, collapsed: Bool, rollup: Rollup?)
    case row(ConversationThread, rank: ThreadState)   // the state it is ordered by
    case empty(String)
    var id: String        // "card-<id>", "row-<id>", "heading-<group id>", the gap's id, "empty"
    /// What the list keys its views by: `id`, and for a row its rank too, so a row whose state changes
    /// leaves its old place and enters its new one instead of sliding between them.
    var identity: String  // a row: "row-<id>-<rank>"; everything else: `id`
  }
  struct Input {
    var threads: [ConversationThread]          // already filtered by connection; archived ones included
    var environments: [WorkEnvironment]
    var arrangement: ViewSettings.Arrangement
    var showArchived: Bool
    var filter: SidebarFilter?
    var dismissed: Set<String>                 // thread ids whose card the owner hid
    var heldCard: String?                      // the selected thread, if it was a card when selected
    var selection: ListLayout.Selection?
    var collapsed: Set<String>                 // group ids
  }
  var counts: Counts
  var items: [Item]

  static let cardsGap: CGFloat = 8, sectionGap: CGFloat = 14, archivedGap: CGFloat = 24
  static func isCard(_ thread: ConversationThread, dismissed: Set<String>, heldCard: String?) -> Bool
  static func build(_ input: Input) -> SidebarLayout
}
```

The rules, which the tests pin:

- In the layout a thread **needs the owner** when `Attention.needsOwner`, or it is `heldCard` and its state is `.failed` (a failure the owner is reading). `SidebarFilter.needYou.shows`, the `needYou` count and `isCard` all use that.
- `isCard`: not archived, not dismissed, and needs the owner as just defined.
- `counts` count non-archived threads by `SidebarFilter.shows`, whatever `filter` is.
- A thread is **shown** when it is not archived and (`filter` is nil or `filter.shows(thread, heldCard:)`).
- Cards come first: the shown threads that are cards, in `Attention.ordered` order by their real state. Under `.byEnvironment` each carries its project's name (the environment's display name, or "No folder").
- Then `.gap(id: "gap-cards", height: 8)` when there is a card and at least one item after it. It is the only gap between the cards and whatever follows, except that a quiet or working section that comes straight after the cards still gets its own section gap (so cards then quiet rows are 8 + 14 apart).
- **Needs you first:** the shown threads that are not cards, ordered by `Attention.ordered(_:by:)` with `ListLayout.rank` (so the selected row keeps today's hold), in three sections by rank: top-list states, `.working`, `.quiet`. `.gap(id: "gap-working", …14)` before the working section and `.gap(id: "gap-quiet", …14)` before the quiet one, each only when that section and something above it (a card or a row) are both present.
- **By environment:** `ListLayout.groups` of the shown threads that are not cards; a group with no thread has no heading. Each is `.heading(group, collapsed:, rollup:)` then, unless collapsed, its rows. `rollup` is set only when collapsed: the group's first thread, by real state, whose state is not `.quiet`; nil when all are quiet.
- **Archived:** when `showArchived` and `filter` is nil, `.gap(id: "gap-archived", …24)` (only if something is above) and the archived threads as rows, newest first.
- **Empty:** when nothing else is in `items`: `.empty(filter.emptyText)` under a filter, else `.empty("No threads yet.")`.

- [ ] **Step 1: Write the failing tests**

Copy the `stamp` and `thread(_:_:at:…)` helpers from `ListLayoutTests` into the new suite, adding a `read: Bool` argument for a failed thread that has been read. Tests, each asserting on `items.map(\.id)` or on the named values:

```swift
@Test func cardsComeFirstMostUrgentFirst()
  // approve a, reply r, failed f (unread), finished d, working w, quiet q →
  // ["card-a","card-r","card-f","gap-cards","row-d","gap-working","row-w","gap-quiet","row-q"]
@Test func aReadFailureIsARowInTheTopSection()          // failed+read x, finished d → ["row-x","row-d"], counts.needYou == 0
@Test func aDismissedCardIsARowWhereItsStatePutsIt()    // dismissed: ["a"] → "row-a" first among rows, still counted in needYou
@Test func theHeldFailedCardStaysACard()                // failed+read x, heldCard "x" → "card-x"; heldCard nil → "row-x"
@Test func theHeldCardCountsAndShowsUnderNeedYou()      // failed+read x, heldCard "x": counts.needYou == 1, and filter .needYou → ["card-x"]
@Test func onlyAFailedThreadCanBeHeld()                 // working w, heldCard "w" → "row-w"
@Test func gapsAppearOnlyBetweenTwoPresentSections()
  // only working rows → ["row-w"]; a card and a quiet row → ["card-a","gap-cards","gap-quiet","row-q"];
  // a finished and a quiet row → ["row-d","gap-quiet","row-q"]
@Test func theCountsIgnoreTheFilterAndArchivedThreads()
@Test func aFilterShowsOnlyItsThreads()                 // .working → ["row-w"]; .needYou → cards and dismissed rows; .finished → ["row-d"]
@Test func aFilterWithNothingToShowSaysSo()             // .working with none → [.empty("Nothing is working.")]
@Test func noThreadsAtAllSaysSo()                       // [] → [.empty("No threads yet.")]
@Test func archivedRowsFollowA24PointGapAndHideUnderAFilter()
@Test func byProjectDrawsCardsThenHeadingsInNameOrder() // card names its project; headings by name, "No folder" last
@Test func aProjectOfOnlyCardsHasNoHeading()
@Test func aProjectHiddenByTheFilterHasNoHeading()
@Test func aCollapsedProjectHasNoRows()
@Test func aCollapsedProjectRollsUpItsMostUrgentRowNotACard()
  // group with card a, dismissed reply r, working w → rollup.thread.id == "r", needsOwner true
@Test func anAllQuietCollapsedProjectHasNoRollup()
@Test func theSelectedRowKeepsItsHold()                 // selection held .finished on a now-quiet thread → it stays in the top section
@Test func pinnedThreadsLeadTheirState()
@Test func aRowThatChangesStateHasANewIdentity()
  // the same thread as .working then .quiet: id "row-w" both times; identity "row-w-working" then "row-w-quiet"
```

Write out the full expected arrays in each test; the comments above are the cases, not the assertions.

- [ ] **Step 2: Run and see them fail**

Run: `swift test --filter SidebarLayoutTests`
Expected: compile error naming `SidebarLayout`. Record it.

- [ ] **Step 3: Implement `SidebarLayout` and `SidebarFilter`**

One pass over the threads for the counts; the rest as the rules above read. No view code, no `WorkspaceModel`.

- [ ] **Step 4: Run and see them pass, with the old layout's tests**

Run: `swift test --filter "SidebarLayoutTests|ListLayoutTests"`
Expected: all pass; `ListLayoutTests` unchanged.

- [ ] **Step 5: Commit**

`feat(sidebar): the Mac list as one pure layout`

---

### Task 3: The model's side

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (two stored properties beside `acknowledgedActivity`; one line in `selectedThreadId`'s `didSet`)
- Create: `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift`
- Test: `Tests/WorkspaceUITests/SidebarModelTests.swift` (new; build the model the way `AttentionModelTests` does)

**Interfaces:**
- Consumes: `SidebarLayout`, `SidebarFilter` (Task 2).
- Produces, on `WorkspaceModel`:

```swift
/// Thread id → the last activity time its card was hidden at; in memory only.
var dismissedCards: [String: String]
/// The selected thread, when it was a card at the moment it was selected.
private(set) var heldCardThreadId: String?

func dismissCard(_ thread: ConversationThread)
func isCardDismissed(_ thread: ConversationThread) -> Bool     // stored time == the thread's lastActivityAt
func sidebarLayout(filter: SidebarFilter?, collapsed: Set<String>) -> SidebarLayout
func cardAsksForAttention(_ thread: ConversationThread) -> Bool   // !isAcknowledged(thread)
```

- `sidebarLayout` passes the connection-filtered threads (as `listLayout` does), `viewSettings.arrangement` and `.showArchived`, `listSelection`, `heldCardThreadId`, and the ids of threads for which `isCardDismissed` is true. It never reads `viewSettings.quietThreads`.
- `heldCardThreadId` is set where `selectedThreadId` changes: to the new id when that thread is a card just then (`SidebarLayout.isCard` with no held card), else nil.
- The pressed tile is not the model's: it is the sidebar view's own state (Task 4), so it is per window.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aDismissedCardBecomesARow()
@Test func aDismissedCardReturnsOnNewActivity()
  // dismiss; then the list delivers the same thread with a later lastActivityAt → isCardDismissed false, "card-<id>" again
@Test func aFailedCardIsHeldWhileSelectedThenBecomesARow()
  // unread failed thread; select it; deliver it as read → still "card-<id>"; select another thread → "row-<id>"
@Test func selectingARowHoldsNoCard()
@Test func aFilterNeverChangesTheSelection()
  // selected quiet thread; sidebarLayout(filter: .working, …) leaves it out, selectedThreadId unchanged
@Test func theCountsRespectTheConnectionFilter()
@Test func theLayoutIgnoresTheQuietThreadsSetting()   // .collapsed and .hidden give the same items as .shown
@Test func aCardAsksForAttentionUntilItsThreadIsOpened()
```

- [ ] **Step 2: Run and see them fail**

Run: `swift test --filter SidebarModelTests`
Expected: compile errors naming the new members. Record them.

- [ ] **Step 3: Implement**

- [ ] **Step 4: Run and see them pass**

Run: `swift test --filter "SidebarModelTests|AttentionModelTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

`feat(sidebar): dismissed cards and the held failed card`

---

### Task 4: Tiles, rows and the list, drawn on the Mac

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/SidebarMotion.swift`, `SidebarTiles.swift`, `SidebarRow.swift`, `SidebarList.swift`, `Sources/WorkspaceUI/ThreadRowActions.swift`
- Modify: `Sources/WorkspaceUI/SidebarView.swift`, `Sources/WorkspaceUI/ThreadListView.swift`
- Test: `Tests/WorkspaceUITests/SidebarViewsTests.swift` (new); existing suites as listed in Step 5

**Interfaces:**
- Consumes: `SidebarLayout`, `SidebarFilter`, `WorkspaceModel.sidebarLayout(filter:collapsed:)`, `SidebarTime`, `ThreadMark`, `EnvironmentHeading`, `CollapsedEnvironments`.
- Produces:

```swift
enum SidebarMotion {
  static let height: TimeInterval = 0.32, opacity: TimeInterval = 0.24, reduced: TimeInterval = 0.2
  static func animation(reduceMotion: Bool) -> Animation
  static func transition(reduceMotion: Bool) -> AnyTransition
}
struct SidebarTiles: View {
  init(counts: SidebarLayout.Counts, filter: Binding<SidebarFilter?>)
  static func next(current: SidebarFilter?, pressed: SidebarFilter) -> SidebarFilter?
  static func accessibilityLabel(_ filter: SidebarFilter, count: Int) -> String   // "Need you, 3"
}
struct SidebarRow: View {
  init(model: WorkspaceModel, thread: ConversationThread)
  static let height: CGFloat = 30
  static func titleWeight(needsOwner: Bool) -> Font.Weight   // .medium, else .regular
  static func timeIsInk(needsOwner: Bool) -> Bool
}
extension ViewOptions { static var showsQuietThreads: Bool { get } }   // false on macOS, true on iOS
struct SidebarList: View { init(model: WorkspaceModel, layout: SidebarLayout, collapsed: Binding<Set<String>>) }
extension View { func threadRowActions(model: WorkspaceModel, thread: ConversationThread) -> some View }
```

- `SidebarList` draws `.card` items with a placeholder this task supplies: `SidebarRow` (Task 5 replaces it with `SidebarCard`).

What each draws (numbers in Global Constraints):

- **`threadRowActions`:** `ThreadRow`'s context menu, rename alert and delete alert, moved out of `ThreadRow` unchanged and applied there, so `ThreadRow` behaves exactly as before.
- **`SidebarTiles`:** three equal buttons. Each: its `filter.mark` as a `ThreadMark` and the count on one line, the title under it. Fill `surfaceRaised`; a zero count in `subtle`. The pressed tile's fill is `ink` and its count, label and mark are `surface`. Pressing sets the binding to that filter, or to nil when it is already on. The working tile's mark turns only while its count is above zero. Accessibility: label "Need you, 3", trait toggle (selected when on), hint "Shows only these threads".
- **`SidebarRow`:** `mark slot (12) · 8 · title · 8 · task marker · time`, 30 pt, inside a radius-8 fill with `ThreadRow.fillOpacity` for hover and selection. The mark is `ThreadMark(state:, acknowledged: true)`. Title weight `.medium` when `Attention.needsOwner`, else `.regular`; ink; no shimmer, no fade. Time from `SidebarTime` inside the 60 s `TimelineView` rows use today, in ink when the thread needs the owner, else `subtle`. The task marker is `model.accessories(for:)` drawn as the row draws them today. Clicking selects and opens exactly as `ThreadRow` does. `.threadRowActions`. Accessibility label, value and identifier exactly as `ThreadRow`'s. The arrival trace (`.arrivalTrace(model.arrival(for:), …)`) on the fill, as today.
- **`SidebarList`:** a `VStack(spacing: 0)` of the items keyed by `Item.identity`, each with `SidebarMotion.transition`, the whole animated by `SidebarMotion.animation` on the items' identities, with no animation on the first appearance. Rows are 1 pt apart, a heading has 6 pt above it. `.heading` draws `EnvironmentHeading` with a new optional roll-up: when collapsed and `rollup` is set, the roll-up thread's time (only when `needsOwner`) then its mark replace the mark `EnvironmentHeading` draws today; the iPhone's use of `EnvironmentHeading` is unchanged. `.empty` is 12 pt, `subtle`, centred, with 22 pt above.
- **`SidebarView` (macOS branch only):** `listNotice`, then `SidebarTiles`, then the scroll view holding `SidebarErrorBanner` and `SidebarList`. The pressed tile is `@State private var filter: SidebarFilter?`. The collapsed set stays `@SceneStorage("collapsedEnvironments")`. The Mac no longer uses `showsStowed`, `HiddenWorkingRow`, or the scroll-to-opened-rows code.
- **View options:** the "Threads that don't need you" picker is not in the Mac's `MoreMenu`. The iPhone's is unchanged.
- **Removed:** the Mac-only code nothing calls any more (`ThreadListView.macList`, `macLower`, `ThreadRows`, `HiddenWorkingRow`, `EnvironmentGroupsView`, and `ThreadRow.quietIsTiny` if the iPhone never sets it). Before deleting each, grep `Sources` and `Apps` for other callers; keep anything still called.

- [ ] **Step 1: Write the failing tests** (render with the helpers `ThreadRowTests` and `MarkPixels` already use)

```swift
@Test func aRowIsThirtyPointsTall()
@Test func aRowThatNeedsTheOwnerHasAMediumTitleAndAnInkTime()   // via static helpers: SidebarRow.titleWeight(needsOwner:), SidebarRow.timeIsInk(needsOwner:)
@Test func aWorkingRowDrawsNoTime()
@Test func theRowSpeaksAsTheOldRowDid()                 // SidebarRow's accessibility label == ThreadRow.accessibilityLabel(model:thread:)
@Test func pressingATileTurnsItOnAndPressingItAgainTurnsItOff()   // SidebarTiles.next(current:pressed:) -> SidebarFilter?
@Test func pressingAnotherTileSwitchesToIt()
@Test func aTileSpeaksItsCount()                        // SidebarTiles.accessibilityLabel(.needYou, count: 3) == "Need you, 3"
@Test func thePressedTileIsInk()                        // pixel at the tile's centre-left edge equals LLA.Color.ink in light and dark
@Test func theMotionNumbers()                           // 0.32, 0.24, 0.2
@Test func theMacMenuHasNoQuietThreadsPicker()          // a static ViewOptions.showsQuietThreads: false on macOS
```

- [ ] **Step 2: Run and see them fail**

Run: `swift test --filter SidebarViewsTests`
Expected: compile errors. Record them.

- [ ] **Step 3: Implement, in this order:** `threadRowActions` (then run `ThreadRowTests` and `ThreadListTests`: unchanged and passing), `SidebarMotion`, `SidebarRow`, `SidebarTiles`, `SidebarList`, the `SidebarView` wiring, the menu, the removals.

- [ ] **Step 4: Run and see them pass**

Run: `swift test --filter SidebarViewsTests`
Expected: all pass.

- [ ] **Step 5: Bring the existing suites into step**

Run: `swift test --filter WorkspaceUITests`
Tests that pinned Mac-only behaviour this task removed (tiny rows, the Mac's stowed rows, the Mac's list height by arrangement, snapshot cases of the old Mac sidebar) are updated to the new drawing or deleted; tests of the iPhone's list, of `ListLayout`, and of `ThreadRow` on the phone's metrics must pass unchanged. List every test changed or deleted, with the reason, in the report. Then `swift build` for the package.
Expected: all pass.

- [ ] **Step 6: Commit**

`feat(sidebar): tiles that filter, plain rows and the eased list on the Mac`

---

### Task 5: Cards

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/SidebarCard.swift`
- Modify: `Sources/WorkspaceUI/Sidebar/SidebarList.swift` (draw `.card` with `SidebarCard`)
- Test: `Tests/WorkspaceUITests/SidebarCardTests.swift` (new)

**Interfaces:**
- Consumes: `WorkspaceModel.dismissCard`, `reasonLine(for:)`, `SidebarTime`, `threadRowActions`, `ThreadRow.accessibilityLabel(model:thread:)`.
- Produces:

```swift
/// What a card says and offers. The second plan builds it from a thread's brief; until then, `fallback`.
struct CardContent: Equatable {
  var ask: String
  var chip: String?         // a command, later
  var directory: String?    // later
  var more: Int             // "and N more", later
  var buttons: [CardButton]
  static func fallback(reason: String) -> CardContent   // ask: reason, buttons: [.open]
}
enum CardButton: Equatable {
  case open
  var title: String         // "Open"
  var isPrimary: Bool       // true
}
struct SidebarCard: View {
  init(model: WorkspaceModel, thread: ConversationThread, project: String?)
  static let radius: CGFloat = 10, padding: CGFloat = 11, gap: CGFloat = 6
}
```

What it draws:

- Fill: `bg` in light; in dark one step brighter than `surface` (`surfaceRaised`). Shape: a continuous rounded rectangle, radius 10, filling x 8 to 232.
- Edge at rest: an inset line one device pixel wide (`@Environment(\.pixelLength)`) at 10% black in light, 10% white in dark. In light, two shadows on the shape, never on the text: black 6%, radius 0.5, y 0.5, and black 4%, radius 4, y 2. None in dark.
- `project`, when not nil: 10.5 pt, `subtle`, indented with the ask.
- Header: the mark (`ThreadMark(state:, acknowledged: true)`), the title (13 pt medium, one line), the time (`SidebarTime`, ink), and a 14 pt × button that calls `model.dismissCard`.
- Ask: `CardContent.fallback(reason: model.reasonLine(for: thread)).ask`, 11.5 pt on a 16 pt line, muted, up to three lines, indented 20 pt (under the title).
- Buttons: a capsule 24 pt high, 11.5 pt medium; primary is `ink` fill with `bg` text. `.open` selects and opens the thread.
- A click anywhere else on the card selects and opens the thread, as a row does. The selected thread's card must read as selected in both appearances and stay distinct from a card that asks for attention (Task 6): start with `ThreadRow`'s selection fill behind the header line, and say in the report what you settled on and why.
- `.threadRowActions`. Cards are 6 pt apart.
- Accessibility: one element; label `ThreadRow.accessibilityLabel(model:thread:)` then the ask; actions "Open" and "Hide card"; the × is not a separate element; identifier `thread-card`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func theFallbackSaysTheListsOwnWordsAndOffersOpen()
  // CardContent.fallback(reason: "Waiting for your approval") == CardContent(ask: "Waiting for your approval", chip: nil, directory: nil, more: 0, buttons: [.open])
@Test func aCardFillsTheSidebarsColumn()            // rendered at width 240: the fill spans x 8...232
@Test func aLongTitleStaysOnOneLine()               // an 80-character title: the card is no taller than with a short one
@Test func aLongAskStopsAtThreeLines()              // a 400-character reason: height == header + 3 × 16 + buttons + paddings
@Test func aProjectLineAddsOneLine()                // project "hub" → taller by the project line only
@Test func hidingACardCallsTheModel()               // the "Hide card" action → model.isCardDismissed(thread)
@Test func theCardSpeaksItsLabelThenItsAsk()
@Test func theCardHasNoDangerColour()               // a failed thread's card: no pixel within tolerance of LLA.Color.danger, light and dark
```

- [ ] **Step 2: Run and see them fail**

Run: `swift test --filter SidebarCardTests`
Expected: compile errors. Record them.

- [ ] **Step 3: Implement `CardContent`, `CardButton`, `SidebarCard`; draw it from `SidebarList`**

- [ ] **Step 4: Run and see them pass**

Run: `swift test --filter "SidebarCardTests|SidebarViewsTests|SidebarLayoutTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

`feat(sidebar): cards for threads that need the owner`

---

### Task 6: The hairline

**Files:**
- Create: `Sources/WorkspaceUI/Theme/CalloutEdge.swift`
- Modify: `Sources/WorkspaceUI/Theme/ArrivalTrace.swift` (share the drawing of the travelling light; its behaviour on rows unchanged), `Sources/WorkspaceUI/Sidebar/SidebarCard.swift`
- Test: `Tests/WorkspaceUITests/CalloutEdgeTests.swift` (new)

**Interfaces:**
- Consumes: `Arrival`, `ArrivalTraceFrame`, `WorkspaceModel.arrival(for:)`, `WorkspaceModel.cardAsksForAttention(_:)`.
- Produces:

```swift
/// A card's edge at one moment: a pure function of time.
struct CalloutEdgeFrame: Equatable {
  var offset: CGFloat    // the arrival's slide, points below its place
  var line: Double       // the attention line's opacity, 0 ... lineStrength
  var shadow: Double     // the attention shadow's strength, 0 ... 1
  var light: Double      // the travelling light's strength, 0 ... 1
  var head: Double       // laps travelled, 0 ... 2

  static let lineLight = 0.32, lineDark = 0.37
  static let breathStart: TimeInterval = 8, breathEase: TimeInterval = 6
  static let breathPeriod: TimeInterval = 6, breathDepth = 0.18
  static let release: TimeInterval = 0.45, lineIn: TimeInterval = 0.5
  static let settleFrom: TimeInterval = 2.9, settleOver: TimeInterval = 0.8

  /// - sinceShown: seconds since this card came on screen.
  /// - arrivalElapsed: seconds since the thread's arrival, nil when it did not arrive (first load, a
  ///   filter change, a card brought back) or its arrival is over.
  /// - laps: whether this arrival's light laps (only one does at a time).
  /// - sinceAcknowledged: nil while the card asks for attention; else seconds since it stopped.
  /// - clock: seconds on the one clock every card breathes on.
  init(sinceShown: TimeInterval, arrivalElapsed: TimeInterval?, laps: Bool,
       sinceAcknowledged: TimeInterval?, clock: TimeInterval, dark: Bool, reduceMotion: Bool)
}
enum CalloutEdge {
  enum Cadence: Equatable { case everyFrame, twelveASecond, still }
  static func cadence(arrivalElapsed: TimeInterval?, laps: Bool, asksForAttention: Bool,
                      sinceAcknowledged: TimeInterval?, reduceMotion: Bool, visible: Bool) -> Cadence
}
extension View {
  func calloutEdge(arrival: Arrival?, asksForAttention: Bool, radius: CGFloat) -> some View
}
```

The function, in full, since the signature does not determine it:

- `strength` = 1 while `sinceAcknowledged` is nil, else `max(0, 1 − sinceAcknowledged / 0.45)`.
- `breath` = 1 under Reduce Motion; else `1 − 0.18 × ease × wave`, where `ease = clamp((sinceShown − 8) / 6, 0, 1)` and `wave = 0.5 − 0.5 × cos(2π × clock / 6)`.
- `line` = `(dark ? 0.37 : 0.32) × min(sinceShown / 0.5, 1) × breath × strength`.
- `shadow`: with a lapping arrival (and not Reduce Motion), `clamp((arrivalElapsed − 2.9) / 0.8, 0, 1)`; otherwise `min(sinceShown / 0.5, 1)`. Then `× breath × strength`.
- `offset`, `light`, `head`: from `ArrivalTraceFrame(elapsed: arrivalElapsed, laps:, reduceMotion:)` when `arrivalElapsed` is not nil, else 0; `light` also `× strength`.
- `cadence`: `.still` when not visible; `.everyFrame` while an arrival is under 3.7 s old, or a release is under 0.45 s old; `.twelveASecond` while it asks for attention and Reduce Motion is off; else `.still`.

The modifier draws, on the card's own shape: the attention line (inset, one device pixel, ink at `line`), the attention shadow (light: black 10%, radius 5, y 2; dark: white 8%, radius 4.5) at `shadow`, and the travelling light with the drawing `ArrivalTrace` uses, at `light` and `head`; and offsets the card by `offset`. It keeps the moment the card appeared and the moment it stopped asking in its own state, reads the time from a `TimelineView` whose schedule follows `cadence`, and takes `clock` from the reference date so every card is in phase. It is `.still` while the window is not visible (minimised, hidden or fully covered); say in the report how you detect that.

`SidebarCard` applies `.calloutEdge(arrival: model.arrival(for: thread), asksForAttention: model.cardAsksForAttention(thread), radius: 10)` and no longer applies anything else for arrival.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aCardThatDidNotArriveGoesStraightToTheHold()
  // sinceShown 2, arrivalElapsed nil → offset 0, light 0, line 0.32, shadow 1
@Test func theLineFadesUpOverHalfASecond()            // sinceShown 0.25 → line 0.16
@Test func anArrivalLapsTwiceThenHolds()
  // arrivalElapsed 1.75, laps true → head 1, light 1; at 3.5 → head 2, light 0; at 5 → light 0, line 0.32, shadow 1
@Test func theShadowSettlesAsTheLapEnds()             // arrivalElapsed 2.9 → 0; 3.3 → 0.5; 3.7 → 1
@Test func aSecondArrivalSlidesInWithoutALap()        // laps false, arrivalElapsed 0.1 → offset > 0, light 0, shadow = min(sinceShown/0.5, 1)
@Test func nothingBreathesBeforeEightSeconds()        // sinceShown 7.9, any clock → line 0.32
@Test func theBreathIsEighteenPercentDeepEverySixSeconds()
  // sinceShown 20: clock 3 → line 0.32 × 0.82; clock 0 and clock 6 → 0.32; clock 9 → 0.32 × 0.82
@Test func theBreathEasesInOverSixSeconds()           // sinceShown 11, clock 3 → line 0.32 × (1 − 0.18 × 0.5)
@Test func everyCardBreathesOnOneClock()              // sinceShown 20 and 300, same clock → equal line and shadow
@Test func theDarkLineIsThirtySevenPercent()
@Test func openingTheThreadReleasesInUnderHalfASecond()   // sinceAcknowledged 0.225 → line 0.16, shadow 0.5; 0.45 → 0, 0
@Test func underReduceMotionNothingMoves()
  // reduceMotion: offset 0, light 0 at every arrivalElapsed; line 0.32 and shadow 1 at every clock once shown 0.5 s
@Test func theCadenceIsEveryFrameOnlyWhileSomethingTravels()
  // arrival 1 s → .everyFrame; arrival nil, asking → .twelveASecond; asking + reduceMotion → .still;
  // acknowledged 0.2 s ago → .everyFrame; acknowledged 1 s ago → .still; not visible → .still whatever else
@Test func aRowsArrivalTraceIsUnchanged()             // ArrivalTraceFrame at 0, 1.75, 3.5, 9, 10 equals the values ArrivalTrackerTests already pins
```

Compare `Double`s within 1e-9.

- [ ] **Step 2: Run and see them fail**

Run: `swift test --filter CalloutEdgeTests`
Expected: compile errors. Record them.

- [ ] **Step 3: Implement**

- [ ] **Step 4: Run and see them pass, with the arrival trace's own tests**

Run: `swift test --filter "CalloutEdgeTests|ArrivalTrackerTests|SidebarCardTests"`
Expected: all pass; `ArrivalTrackerTests` unchanged.

- [ ] **Step 5: Commit**

`feat(sidebar): the hairline that laps, holds and breathes`

---

### Task 7: The gate, and the records

**Files:**
- Modify: `Tests/WorkspaceUITests/SnapshotTests.swift` (captures), `docs/milestones.md`, `AGENTS.md`
- Create: `docs/decisions/D-NNN-mac-sidebar-shape.md`, `docs/verification/2026-12-20-mac-sidebar-shape.md`, `docs/screenshots/sidebar-shape-light.png`, `-dark.png`

**Interfaces:**
- Consumes: everything above.

- [ ] **Step 1: Add the captures**

In `SnapshotTests`, one test `theMacSidebarShowsItsShape` that renders, in light and dark, side by side at 240 pt each: "Needs you first" with three cards (approve, reply, unread failed), a dismissed card's row, a finished row, two working rows and four quiet rows; the same under "By environment" with one project collapsed; and the first again with the Working tile pressed. Cards drawn at rest and one asking for attention at the hold (a fixed `CalloutEdgeFrame`, not the clock).

Run: `B4APP_SNAPSHOT_DIR="$TMPDIR/b4app-sidebar" swift test --filter SnapshotTests`
Expected: passes; copy `theMacSidebarShowsItsShape-light.png` and `-dark.png` to `docs/screenshots/sidebar-shape-light.png` and `-dark.png`.

- [ ] **Step 2: Run the whole gate and record every result with its numbers**

```
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'
swift format lint --strict --recursive Sources Tests Apps Package.swift
./Scripts/test-ios-layout.sh
```

and `swift test` in CI's three processes (the commands are in `.github/workflows/`; a single process times out the session-discovery tests on this machine).
Expected: every command succeeds; the iOS layout tests pass with no test changed.

- [ ] **Step 3: Look at the running Mac app** (the controller's step, not a subagent's)

Build the Mac app and run it with `B4APP_DATA_DIR` and `B4APP_RUNTIME_DIR` pointing at scratch folders under `$TMPDIR` and the fake runtimes from `Tests/*/Fixtures`, so the owner's data is never opened. Look at, in light and dark: an arrival's lap, the hold and the breath; a second arrival sliding in without a lap; opening a card's thread (the edge eases to rest); dismissing; a failed card opened and left; each tile; collapsing a project and its roll-up; easing on every one of those; Reduce Motion. Archive any Codex thread created (`Scripts/archive-test-threads.py --created-id`). Record what was seen and what could not be, plainly; a capture is not a substitute.

- [ ] **Step 4: Write the records**

- The decision file, numbered with `Scripts/docs-index.sh --next` (it may be renumbered when the pull request opens): what changed on the Mac, that it amends D-204, D-208, D-218, D-298, D-303 and D-307, that the card's neutral shadow is an exception to D-036, the calls from the design's "Calls made here that the owner has not seen" that this plan built, and what the next two plans add. Read a recent decision file for the style first.
- The gate record: every command with its result, what was looked at in the running app, and what was not checked.
- `docs/milestones.md`: a bullet under "Remaining gaps" in that section's style. `AGENTS.md`'s Layout section: one bullet naming `Sources/WorkspaceUI/Sidebar/` and `Theme/CalloutEdge.swift`, what each file is, and that the Mac no longer reads `quietThreads`.

Run: `Scripts/docs-index.sh --check`
Expected: passes.

- [ ] **Step 5: Commit**

`docs: record the Mac sidebar's shape, with captures`
