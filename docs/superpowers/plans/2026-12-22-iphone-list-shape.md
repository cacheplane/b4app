# The iPhone List's Shape Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the iPhone and iPad the Mac's thread list: count tiles that filter, cards for the threads that need the owner, plain one-line rows, collapsible projects and the hairline, with no drawn "Threads" title.

**Architecture:** The phone draws the same pure `SidebarLayout` the Mac draws. The numbers that differ become one value, `SidebarMetrics` (`.mac`, `.phone`), read from the environment, so the Mac's unit tests can draw the phone's card and row. `PhoneThreadList` puts the layout's items in the system's `List`, which the swipe actions need. The old phone list, its layout and its setting are then deleted.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing (Mac unit tests), XCUITest (`Tests/iOSLayout`, on this checkout's own Simulator). The package compiles with default MainActor isolation.

**Spec:** `docs/superpowers/specs/2026-12-22-iphone-thread-list-design.md`; "as on the Mac" in it means `docs/superpowers/specs/2026-12-20-sidebar-callouts-design.md` as built (D-341 to D-344).

This is the first of three plans for that design, its "Suggested order" 1. A card here says the list's own words ("Waiting for your approval") and offers Open. The second plan adds the brief, the real ask, the chip's columns and answering through the relay; the third adds the press-and-hold preview.

## Global Constraints

- **The Mac does not change.** Every Mac number, test and picture stays as it is, except tests of code this plan deletes.
- **The views only draw.** Cards, order, gaps, counts, roll-ups and the empty line come from `SidebarLayout`. No phone copy of a rule; a different number is a `SidebarMetrics` value.
- **No answering on the phone in this plan.** No card, row or menu there offers Allow once, Deny or a choice.
- **No hub change, no migration, no new relayed method.** An applied migration is never edited.
- **Phone numbers, exactly** (default text size, 390 pt wide): tiles and cards 16 pt from each side; marks in a 14 pt slot whose leading edge is at x 28; titles start 9 pt after the slot (x 51); times end 28 pt from the trailing edge. The other numbers are in Task 2's table.
- **The hairline and easing are the Mac's:** two laps in 3.5 s, breath from 8 s, 18% deep on a 6 s cycle, release 0.45 s; height 0.32 s and opacity 0.24 s ease-out. Under Reduce Motion nothing slides, laps or breathes.
- **One light.** In the phone's list the approval mark does not pulse, no title shimmers or fades with age.
- The list stays a `List`. What gives way, in this order: a card's eased growth, then its shadow. **If the edge cannot breathe inside it, stop: that goes to the owner.**
- No danger colour in a mark, card or tile. `LLA.Color` only.
- `WorkspaceUI` talks only to `WorkspaceClient` and imports nothing new.
- Never launch the app or a coordinator against the owner's data; never touch the "B4 Tab Preview" Simulator, `/Applications/Agent Workspace*.app` or its processes. Use `./Scripts/test-ios-layout.sh`, which uses "B4App Layout 3801357315". Download nothing. Nothing about this project or its owner goes to an outside service.
- Commit only on `blove/iphone-list-design`, one commit per task, staging files by name. Never stage `Tests/macOSSmoke/Harness/SmokeApp.swift`, `Tests/macOSSmoke/Harness/SmokeScript.swift` or `Tests/macOSSmoke/UITests/SidebarLookSmokeTests.swift`. Never push, stash or rebase. Trailer: `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift` exits 0, and both `swift build` and the layout harness (`./Scripts/test-ios-layout.sh --build-only`) build.

## Review Focus

1. **A request that lands while a thread covers the list.** Back shows its card at the hold, with no late laps. Task 4 (`anArrivalWhileAwayDoesNotLap`).
2. **A failed thread the owner opens on the iPhone.** Back shows a row, not the held card; on an iPad with both columns the card is held. Task 2 (`aCompactWidthHoldsNoCard`).
3. **The owner filters, opens a thread, comes back.** The filter is still on and the list has not jumped. Task 5 (`testAFilterStaysOnThroughAThread`).
4. **The largest text size.** Tiles stack, titles wrap, no button or time is cut or overlaps. Task 5 (`testLargestText`).
5. **An iPad's 240 pt column.** "Finished" is still whole in its tile and the card's title keeps room beside its time. Task 3 (`theTilesLabelsFitTheNarrowestColumn`).

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceUI/Sidebar/SidebarMetrics.swift` (new) | the list's numbers per platform, and the environment value |
| `Sources/WorkspaceUI/Sidebar/SidebarLayout.swift` | gap heights from the metrics |
| `Sources/WorkspaceUI/Sidebar/{SidebarTiles,SidebarCard,SidebarRow,SidebarList}.swift` | draw by the metrics |
| `Sources/WorkspaceUI/Sidebar/EnvironmentHeading.swift` (new, moved) | the project heading and `CollapsedEnvironments` |
| `Sources/WorkspaceUI/Sidebar/SidebarErrorBanner.swift` (new, moved) | the error line and `sidebarError` |
| `Sources/WorkspaceUI/Sidebar/PhoneThreadList.swift` (new, iOS) | the layout's items as `List` rows, with swipes |
| `Sources/WorkspaceUI/Theme/CalloutEdge.swift` | when the edge is drawn on iOS; arrivals while away |
| `Sources/WorkspaceUI/SidebarView.swift`, `ThreadRowActions.swift`, `WorkspaceModel.swift` | wiring, Hide in the menu, the compact hold |
| `Sources/WorkspaceUI/ThreadListView.swift`, `ThreadRowContent.swift`, `Theme/RowEffects.swift` (deleted) | the old list |
| `Tests/iOSLayout/UITests/ThreadListLayoutTests.swift` (new; replaces `ThreadRowLayoutTests.swift`) | the list on a Simulator |

---

### Task 1: Throwaway check of the system's `List`

Nothing from this task is committed. Work in a scratch copy of `Tests/iOSLayout/Harness` under the scratchpad directory the dispatch names, with its own bundle id (`com.cacheplane.b4app.list-check`), run on "B4App Layout 3801357315".

**Produces:** a report with a yes or no, a picture or recording, and the exact working modifiers for each question. Later tasks follow the report.

- [ ] **Step 1: Build a one-screen app** with a plain `List`: a row of three tiles, two radius-18 cards 10 pt apart with the Mac card's shadows and `CalloutEdge`'s drawing copied in, twenty 44 pt rows, zero `listRowInsets`, hidden separators and clear row backgrounds, margins as padding inside each row. Give it buttons that insert and remove a card, move a row between places, and swap one card's text for text three lines longer.
- [ ] **Step 2: Answer each question** from screenshots (light) and `xcrun simctl io <udid> recordVideo` frames:
  1. Is a card's shadow clipped by its row? If so, does putting the 10 pt between cards inside the rows (5 above, 5 below) leave it whole?
  2. Does the edge breathe at 12 frames a second for 60 s without the list's or other rows' bodies running again (count them)?
  3. Does a card's height change ease, with no jump and no overlapping content, under `.animation(_, value:)` on the `List`, under `withAnimation`, or by neither?
  4. Do insert, remove and move ease, and does Reduce Motion (a nil animation) make them immediate?
  5. Does a full left swipe on a card with one non-destructive button run it once, with the row leaving cleanly when the data then changes?
  6. With `.navigationTitle("Threads")`, inline display and a `ToolbarItem(placement: .principal)` holding a clear 1 pt accessibility element labelled "Threads" with the header trait: is nothing drawn at any scroll position, does VoiceOver's tree have the heading, and does the pushed screen's Back button menu say "Threads"?
- [ ] **Step 3: Report**, with the scratch project's path. If question 2 is no, report BLOCKED.

---

### Task 2: One set of numbers, and no held card at a compact width

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/SidebarMetrics.swift`
- Modify: `Sources/WorkspaceUI/Sidebar/SidebarLayout.swift` (`Input`, the three gap constants), `Sources/WorkspaceUI/Sidebar/WorkspaceModel+Sidebar.swift` (`sidebarLayout`), `Sources/WorkspaceUI/WorkspaceModel.swift` (`tabsEnabled`, `holdSelectedCard`)
- Test: `Tests/WorkspaceUITests/SidebarMetricsTests.swift` (new), `SidebarLayoutTests.swift`, `SidebarModelTests.swift`

**Interfaces:**
- Produces:
  - `struct SidebarMetrics: Equatable, Sendable` with `static let mac`, `static let phone`, `static var current`
  - `extension EnvironmentValues { @Entry var sidebarMetrics: SidebarMetrics = .current }`
  - `SidebarLayout.Input.metrics: SidebarMetrics` (default `.current`)

The fields and values (`mac` values are today's constants, moved, not changed):

| Field | mac | phone | | Field | mac | phone |
|---|---|---|---|---|---|---|
| `cardsGap` | 8 | 16 | | `cardRadius` | 10 | 18 |
| `sectionGap` | 14 | 16 | | `cardPadding` | 11 | 12 |
| `archivedGap` | 24 | 24 | | `cardGap` | 6 | 10 |
| `rowGap` | 1 | 0 | | `headerLine` | 18 | 22 |
| `headingSpace` | 6 | 0 | | `askSize` / `askLine` | 11.5 / 16 | 15 / 20 |
| `emptySpace` / `emptySize` | 22 / 12 | 44 / 14 | | `askSpacing` | 2 | 4 |
| `tilesSide` | 12 | 16 | | `projectSize` / `projectLine` | 10.5 / 14 | 12.5 / 16 |
| `tilesSpacing` | 6 | 8 | | `projectSpacing` | 2 | 3 |
| `tilesGap` | 12 | 14 | | `buttonsSpacing` | 8 | 12 |
| `tileRadius` | 10 | 14 | | `buttonHeight` / `buttonSize` | 24 / 11.5 | 44 / 15 |
| `tilePadding` (top, sides, bottom) | 8, 10, 8 | 10, 12, 9 | | `buttonsFill` | false | true |
| `tileCount` / `tileLabel` | 18 / 10.5 | 22 / 12.5 | | `hidesByButton` (the ×) | true | false |
| `fillPadding` | -2 | 16 | | `rowHeight` | 30 | 44 |
| `contentInset` | 8 | 12 | | `titleSize` / `timeSize` | 13 / 10.5 | 17 / 12.5 |
| `markSlot` / `markGap` | 12 / 8 | 14 / 9 | | `headingHeight` / `headingSize` | 28 / 12 | 44 / 14 |

`fillPadding` is the space from the list's content edge to a card's or a row's fill (the Mac's is `ThreadRow.fillInset - ThreadRow.sidebarPadding`; the phone's list has no padding of its own).

- [ ] **Step 1: Write the failing tests**

```swift
@Test func theMacsNumbersAreTodays()      // every mac value in the table, and SidebarMetrics.current == .mac here
@Test func thePhonesColumnsLineUp() {
  let m = SidebarMetrics.phone
  #expect(m.fillPadding + m.cardPadding == 28 && m.fillPadding + m.contentInset == 28)
  #expect(m.tilesSide + m.tilePadding.leading == 28)
  #expect(28 + m.markSlot + m.markGap == 51)
}
// SidebarLayoutTests
@Test func thePhonesGapsAreItsOwn()       // metrics .phone: a card, a finished, a working, a quiet and an archived
                                          // thread give gaps [16, 16, 16, 24] in order
// SidebarModelTests
@Test func aCompactWidthHoldsNoCard()     // tabsEnabled true; select an unread failed thread, mark it read:
                                          // heldCardThreadId == nil and sidebarLayout has it as .row
@Test func leavingACompactWidthHoldsAgain() // same thread still unread and selected; tabsEnabled false → held
```

- [ ] **Step 2: Run them** — `swift test --filter "SidebarMetricsTests|SidebarLayoutTests|SidebarModelTests"`. Expected: they do not compile (`SidebarMetrics` is unknown).
- [ ] **Step 3: Implement.** `holdSelectedCard` holds nothing while `tabsEnabled`; `tabsEnabled`'s `didSet` calls `holdSelectedCard(restart: true)`. Replace `SidebarLayout`'s three static gaps with the input's metrics.
- [ ] **Step 4: Run them again.** Expected: PASS, and `swift test --filter WorkspaceUITests` passes.
- [ ] **Step 5: Commit** — `One set of numbers for the thread list on each platform`

---

### Task 3: Tiles, card, row and heading draw by the metrics

**Files:**
- Modify: `SidebarTiles.swift`, `SidebarCard.swift`, `SidebarRow.swift`, `SidebarList.swift` (all in `Sources/WorkspaceUI/Sidebar/`)
- Create: `Sources/WorkspaceUI/Sidebar/EnvironmentHeading.swift` (moved from `ThreadListView.swift` with `CollapsedEnvironments`)
- Test: `Tests/WorkspaceUITests/PhoneListViewsTests.swift` (new), `SnapshotTests.swift`

**Interfaces:**
- Consumes: `SidebarMetrics`, `\.sidebarMetrics`.
- Produces:
  - `SidebarList.space(above:after:metrics:) -> CGFloat`
  - `SidebarTiles`, `SidebarCard`, `SidebarRow`, `EnvironmentHeading`: same initialisers, drawn by `\.sidebarMetrics`
  - `struct MarkSlot<Mark: View>: View` in `SidebarRow.swift`: its content centred in `markSlot`, scaled with the text

What the phone's metrics change in the drawing, beyond the table:

- **Tile:** the mark leads and the count trails on one 26 pt line; the label is under them and may shrink to 0.8 of its size before it is cut. At accessibility text sizes the tiles stack, each one full-width line: mark, label, count at the trailing edge.
- **Card:** no ×. The one button fills the width from the title's edge to the card's padding. Line heights grow with the text; at accessibility sizes the title wraps to three lines.
- **Row:** the button's target is the whole width; the fill starts at `fillPadding`. "Show details" and the popover's actions stay the Mac's (`#if os(macOS)`). At accessibility sizes the title wraps to three lines.
- **Heading:** the name at x 28, a 9 pt chevron 6 pt after it (always drawn; right when collapsed, down when open), the roll-up at the trailing edge as on the Mac, 28 pt in. The Mac keeps its hover chevron and buttons.
- `chipColumns`, the chip's and the directory's phone sizes wait for the second plan.

- [ ] **Step 1: Write the failing tests**, drawing on the Mac with `.environment(\.sidebarMetrics, .phone)` at 390 pt wide and measuring as `SidebarCardTests` and `SidebarViewsTests` do (hosted size, and ink columns in a rendered image):

```swift
@Test func aPhoneRowIsFortyFourPointsTall()           // 44, with and without a task marker and a time
@Test func aPhoneCardAddsUp()                         // one-line ask: 12 + 22 + 4 + 20 + 12 + 44 + 12 == 126;
                                                      // with a project line: + 19
@Test func aPhoneCardAndRowShareTheirEdges()          // same state and title: the mark's first ink column, the
                                                      // title's first ink column and the time's last ink column
                                                      // are equal within 0.5 pt between card and row;
                                                      // a tile's mark starts in the same column too
@Test func aPhoneCardHasNoCloseButton()               // no ink between the time's end and the card's padding,
                                                      // and "Hide card" is still among its actions
@Test func theOpenButtonFillsTheCardsTextWidth()      // its fill spans x 51 to 362
@Test func theTilesLabelsFitTheNarrowestColumn()      // 240 pt wide: "Finished" is drawn whole (its ideal width at
                                                      // 0.8 scale is within the tile's text width)
@Test func aPhoneHeadingAlwaysShowsItsChevron()       // ink after the name, open and collapsed, no hover
@Test func theSpacesBetweenPhoneItems()               // card/card 10, row/row 0, heading 0, empty 44
```

- [ ] **Step 2: Run** `swift test --filter PhoneListViewsTests`. Expected: FAIL (the Mac's numbers are drawn).
- [ ] **Step 3: Implement.** Replace each view's constants with the environment's metrics; keep a static constant only where a Mac test names it and it equals `SidebarMetrics.mac`'s. Scale the phone's exact line heights with one `@ScaledMetric(relativeTo: .body)` factor, which is 1 on the Mac.
- [ ] **Step 4: Add the picture** `phone-list-shape` to `SnapshotTests`: tiles, two cards, a finished, a working and two quiet rows, then the same "By environment" with one project collapsed; light and dark, 390 pt wide.
- [ ] **Step 5: Run** `swift test --filter WorkspaceUITests`. Expected: PASS, with every Mac layout test unedited. Look at the pictures against `.superpowers/brainstorm/iphone-list/iphone-list-full-light.jpg` and `-dark.jpg`.
- [ ] **Step 6: Commit** — `The list's tiles, cards, rows and headings draw at the phone's sizes`

---

### Task 4: The hairline while the list is covered or away

**Files:**
- Modify: `Sources/WorkspaceUI/Theme/CalloutEdge.swift`, `Sources/WorkspaceUI/Sidebar/SidebarCard.swift`, `Sources/WorkspaceUI/Sidebar/SidebarRow.swift`
- Test: `Tests/WorkspaceUITests/CalloutEdgeTests.swift`

**Interfaces:**
- Produces:
  - `struct ListPresence: Equatable { var covered = false; var active = true; var since: Date? = nil; var inFront: Bool { active && !covered } }` in `CalloutEdge.swift`, where `since` is when the list last came back in front (nil until it has been away)
  - `extension EnvironmentValues { @Entry var listPresence = ListPresence() }`
  - `extension Arrival { func shown(by presence: ListPresence) -> Arrival? }`: nil when it happened before `presence.since`, or the list is not in front
  - `static func releasedAt(_ now: Date, presence: ListPresence, wasInFront: Bool) -> Date` on `CalloutEdge`: `now`, or `.distantPast` when the list was not in front

Rules: while the list is not in front the edge's cadence is `still`, whatever else is true. A card whose thread was opened from somewhere else while the list was away is at rest when it returns, with no release drawn. The Mac leaves `listPresence` at its default and keeps `WindowVisibility`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func anArrivalWhileAwayDoesNotLap()     // arrival.at < since → nil; at >= since → itself; covered or inactive → nil
@Test func aReleaseWhileAwayIsNotDrawn()      // wasInFront false → .distantPast, whose frame is .rest; true → now
@Test func nothingIsRedrawnWhileTheListIsAway() // cadence with visible: presence.inFront == .still for a lapping,
                                              // a breathing and a releasing card
@Test func theMacsPresenceIsAlwaysInFront()   // ListPresence().inFront, and shown(by:) returns the arrival
```

- [ ] **Step 2: Run** `swift test --filter CalloutEdgeTests`. Expected: does not compile.
- [ ] **Step 3: Implement.** The modifier watches `asksForAttention` and `presence.inFront` in one `onChange` of a small `Equatable` pair, so a card that stops asking in the same update the list returns is known to have been away. The card and the row pass `model.arrival(for:)?.shown(by:)`. While `covered` neither reads the selection, `reasonLine`, `arrival` or `popoverContent` from the model (the pager's frames depend on it, as `ThreadRow`'s comment says); the card keeps its last face.
- [ ] **Step 4: Run** `swift test --filter "CalloutEdgeTests|SidebarCardTests|SidebarViewsTests"`. Expected: PASS.
- [ ] **Step 5: Commit** — `The hairline rests while a thread covers the list or the app is away`

---

### Task 5: The phone draws the new list

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/PhoneThreadList.swift` (`#if os(iOS)`), `Tests/iOSLayout/UITests/ThreadListLayoutTests.swift`
- Modify: `Sources/WorkspaceUI/SidebarView.swift` (the iOS half), `Sources/WorkspaceUI/ThreadRowActions.swift`, `Tests/iOSLayout/Harness/LayoutApp.swift`, `Tests/iOSLayout/UITests/BannerLayoutTests.swift` and `BannerJourneys.swift`
- Delete: `Tests/iOSLayout/UITests/ThreadRowLayoutTests.swift`

**Interfaces:**
- Consumes: Tasks 2 to 4, and Task 1's report for the `List`'s modifiers, the title and the animation.
- Produces:
  - `struct PhoneThreadList: View { init(model: WorkspaceModel, layout: SidebarLayout, filter: Binding<SidebarFilter?>, collapsed: Binding<Set<String>>) }`: rows for a `List` section: the error line, the tiles, then the items
  - `threadRowActions(model:thread:hide: (() -> Void)? = nil, swipes: Bool = false)`

Decisions:

- `SidebarView` keeps one `filter`, one `collapsed` and one top-level layout for both platforms. On iOS the frozen `hiddenLayout` becomes a `SidebarLayout?` with the same `onAppear` and `onDisappear` rule, and the list gets `listPresence` from it and `scenePhase`, `since` being set each time it comes back in front.
- The notices stay the section's pinned header, in today's order. The tiles are the first row after the error line, 8 pt under it, so they scroll with the list. `ConnectMac` still takes the whole list's place.
- The title as Task 1 found. `accessibilityLabel` "Threads".
- An item's space above (`SidebarList.space`) is inside its row; zero row insets.
- **Card swipes:** trailing only, full swipe allowed, one button: "Hide", symbol `eye.slash`, tint `LLA.Color.muted`, identifier `swipe-hide`, calling `SidebarCard.hide`. **Row swipes:** today's, moved unchanged, with the delete confirmation.
- **Menus:** a card's menu starts with "Hide card" and a divider, then today's items; its lifted shape is the card's radius-18 rectangle. A row's is today's. On iOS every menu item is also an accessibility action, leaving out those a row's swipes already give VoiceOver (`swipes: true` leaves only Rename; a card gives them all).
- Changes to the list ease with `SidebarMotion.animation` keyed on `SidebarList.Motion`, off until the connected model's threads have been drawn once, as in `SidebarList`.
- A new harness screen, `states`: `thread-1` with a pending approval, one thread each that asks, failed unread, finished, is working and is quiet, in "Layout environment" and with no folder; `LAYOUT_ARRANGEMENT=byEnvironment` sets the arrangement. Titles: "Fix the login bug", "Plan the schema migration", "Restore the backup job", "Tidy the settings page", "Draft the release notes", "Audit the notification flow".

- [ ] **Step 1: Write the failing UI tests** in `ThreadListLayoutTests`, on `states` with `LAYOUT_NOTICE=healthy`; screenshots attached under the test's name:

```swift
testNoTitleIsDrawn            // the "Threads" heading exists in the bar; a screenshot of the bar between the
                              // profile button and the trailing buttons has foregroundFraction < 0.001, at rest and after swipeUp
testTheListLinesUp            // tiles: minX 16, last maxX width-16, 8 apart; cards: minX 16, maxX width-16;
                              // first card 14 below the tiles; cards 10 apart; a row's height 44, its frame the full width
testCardsAreTheThreadsThatNeedYou  // three thread-card elements, in the order approve, ask, failed; no title of theirs among thread-row
testACountFilters             // "Working, 1" → only that row and no cards; pressed: isSelected; again → everything
testAFilterStaysOnThroughAThread   // Finished on, open its thread, Back: still on, same single row
testSwipingACardLeftHidesIt   // drag left, tap Hide: the card goes, a thread-row with its title exists, the count is unchanged
testAFullSwipeHidesACard
testHoldingACardOffersHideFirst    // press(forDuration: 1): "Hide card" is the menu's first button; tapping hides it
testFoldingAProject           // byEnvironment: tapping "Layout environment" removes its rows, leaves the cards, value starts "collapsed"
testOpeningACardAndComingBack // the approval's card opens its thread; Back shows the card, still a card
testAFailedCardIsARowAfterItIsRead // open the failed card, Back: a thread-row, count one less
testLargestText               // accessibility XXXL: tiles stacked (equal minX, increasing minY), card and row frames
                              // do not intersect their neighbours, Open thread works by tapping a card
```

In `checkLayout`, the list screens settle on `sidebar-tile-needYou` (after scrolling, on `new-thread-dock`) instead of a drawn title, and a banner's content must end above the first tile; "detail" and "new-thread" keep the drawn-title check.

- [ ] **Step 2: Run** `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/ThreadListLayoutTests`. Expected: FAIL (no tiles).
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run it again.** Expected: PASS. Then the whole suite, `./Scripts/test-ios-layout.sh`. Expected: PASS, the tab tests with no edit beyond finding a thread that is now a card.
- [ ] **Step 5: Look at** `states` in light, dark, Reduce Motion, both arrangements and the largest text, against the mockup's pictures; and record 20 s of a card arriving, holding and breathing.
- [ ] **Step 6: Commit** — `The iPhone's list is the Mac's: counts, cards and plain rows, with no title`

---

### Task 6: Delete the old list

**Files:**
- Delete: `Sources/WorkspaceUI/ThreadListView.swift`, `ThreadRowContent.swift`, `Theme/RowEffects.swift`
- Create: `Sources/WorkspaceUI/Sidebar/SidebarErrorBanner.swift`
- Modify: `ListLayout.swift`, `ThreadAccessory.swift`, `Theme/ThreadRowMetrics.swift` (renamed `Theme/ThreadAccessoryMetrics.swift`), `Theme/LLAFonts.swift`, `SidebarView.swift`, `WorkspaceModel.swift`, `Sidebar/WorkspaceModel+Sidebar.swift`, `Sidebar/SidebarRow.swift`
- Test: `ListLayoutTests`, `ThreadListTests`, `ThreadRowTests`, `ThreadAccessoryTests`, `QuietRowsTests`, `AttentionModelTests`, `SnapshotTests`, `SidebarViewsTests`

**Interfaces:**
- Produces: `struct ThreadAccessoryMetrics { glyph, text, style, innerGap, spacing; static let mac, phone; static var current }` with today's accessory values; `ListLayout` as a namespace of `Selection`, `Group` (without `mostUrgent`), `rank`, `groups`, `newestFirst`.

- [ ] **Step 1: Move what lives on.** The error line and `sidebarError` to their new file; `environmentName`, `canMarkUnread` and `filterEnvironments` to `WorkspaceModel+Sidebar.swift`; `ThreadRow`'s `accessibilityLabel`, `fillOpacity` and Mac insets to `SidebarRow`.
- [ ] **Step 2: Delete** `ThreadRow`, `StowedThreadsRow`, `ThreadListView`, `FlatThreadRows`, `FlatThreadList`, `ThreadRowContent`, `ThreadRowSize`, `rowSize`, `ThreadAccessoryLayout.kept`, `QuietFade`, `workingShimmer`, `ListLayout.Body`, `Lower`, `build`, `stowing`, `keepsStowedOpen`, the two labels, `hasTasks`, `WorkspaceModel.listLayout`, `sidebarCovered`, the view options' quiet-threads picker and `ViewOptions`' three quiet-threads members, `EnvironmentHeading`'s fallback mark, and any font or metric then unused.
- [ ] **Step 3: Tests.** Delete a test whose subject is gone. Where a test used `listLayout` to check something that lives on (order, holds, groups, archived order, a filter), keep it against `sidebarLayout(filter:collapsed:)`. List every deleted test and why in the report.
- [ ] **Step 4: Check nothing is left:** `grep -rnE "ThreadRowContent|StowedThreadsRow|FlatThread|ThreadRowSize|QuietFade|workingShimmer|listLayout\b|sidebarCovered" Sources Tests Apps` prints nothing.
- [ ] **Step 5: Run** `swift test --filter WorkspaceUITests` and `./Scripts/test-ios-layout.sh`. Expected: PASS.
- [ ] **Step 6: Commit** — `Delete the phone's old list and what only it used`

---

### Task 7: The Shown, Collapsed and Hidden setting goes

As D-298 did for `density`: the code stops reading and writing it; the column stays, unused.

**Files:**
- Modify: `Sources/WorkspaceProtocol/ViewSettings.swift`, `Commands.swift` (`ViewSettingsSet.Params`), `Sources/Coordinator/Router.swift`, `Sources/WorkspaceStorage/ViewSettingsStore.swift`, `Sources/WorkspaceMirror/MirrorTransport.swift`, `MirrorWrites.swift`, `Sources/WorkspaceUI/WorkspaceModel.swift` (`setQuietThreads`)
- Unchanged: every migration, `ArchiveCodec`, `HybridClock`'s `SyncColumns` (a comment says nothing reads or sets the column, as for `density`), the hub, `Tests/Fixtures/sync/changes.json`
- Test: `ViewSettingsTests`, `ViewSettingsStoreTests`, `MirrorViewSettingsTests`, `ViewSettingsModelTests`, `CoordinatorTests`, `HubPullTests`, `SidebarModelTests`

**Interfaces:**
- Produces: `ViewSettings { arrangement, showArchived }`; `ViewSettingsSet.Params(arrangement:showArchived:)`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func anOlderBuildsQuietThreadsIsIgnored()   // decoding {"arrangement":"byEnvironment","quietThreads":"hidden",
                                                  // "showArchived":true} gives ViewSettings(.byEnvironment, true), and
                                                  // encoding it writes no quietThreads key
@Test func settingAnotherFieldLeavesTheStoredColumn() // coordinator store and mirror store: a row synced with
                                                  // quietThreads "hidden", then set(showArchived: true): the column still
                                                  // holds "hidden" and no change for it is logged
```

- [ ] **Step 2: Run** `swift test --filter "ViewSettings"`. Expected: FAIL.
- [ ] **Step 3: Implement;** rewrite the remaining tests that used `quietThreads` as the example field to use `showArchived` or `arrangement`, keeping what each one checks.
- [ ] **Step 4: Run** `swift test`. Expected: PASS. `grep -rn "quietThreads\|QuietThreads" Sources` prints only the migrations, `ArchiveCodec`, `HybridClock` and `MirrorSchema`.
- [ ] **Step 5: Commit** — `Remove the setting for threads that do not need you`

---

### Task 8: Records

**Files:**
- Create: `docs/decisions/D-NNN-iphone-list-shape.md` (number from `Scripts/docs-index.sh --next`), `docs/verification/2026-12-22-iphone-list-shape.md`
- Modify: `AGENTS.md` (the list, `viewSettings` and row paragraphs), `docs/milestones.md`, `README.md` and `Hub/API.md` where they describe the phone's list or `quietThreads`

- [ ] **Step 1: The decision:** what the phone draws and that it is the Mac's layout; what the owner decided and what were the design's calls; which of D-204, D-208, D-218, D-303, D-307 and D-036 it amends and how; the setting's removal and the unused column; what gave way inside `List`, if anything; what waits for the next two plans.
- [ ] **Step 2: The gate record:** commands run and their results, the throwaway check's answers, what was looked at on the Simulator, and what was not (the owner's own phone, VoiceOver by ear, an iPad by hand).
- [ ] **Step 3: Run** `./Scripts/docs-index.sh --check`, `swift format lint --strict --recursive Sources Tests Apps Package.swift`, `swift test`, `./Scripts/test-ios-layout.sh`, and the macOS and iOS `xcodebuild build` commands in `AGENTS.md`. Expected: all pass.
- [ ] **Step 4: Commit** — `Record the iPhone list's shape`
