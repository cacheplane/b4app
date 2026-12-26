# Mac Sidebar Grid and New Thread Button Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Put every edge of the Mac's three columns on one margin, move New thread and view options into the sidebar as buttons above the tiles, and redraw rows and cards without times, with the row's mark on the right and no mark on a card.

**Architecture:** The list's geometry stays in `SidebarMetrics` (a number or switch that differs between the Mac and the phone is a field there, never a second rule); `SidebarRow`, `SidebarCard` and `EnvironmentHeading` only read it. The two buttons are one new Mac-only view above `SidebarTiles`. The top rows lose their buttons and `TopRow` keeps the arithmetic.

**Tech Stack:** Swift 6, SwiftUI and AppKit on macOS 26, Swift Testing, the rendered-pixel helpers in `Tests/WorkspaceUITests/SidebarPixels.swift`.

**Spec:** `docs/superpowers/specs/2026-12-25-mac-sidebar-grid-design.md` (binding). The mockups the owner chose from are in `.superpowers/brainstorm/50174-1798240415/content/` (`cards-no-mark.html`, right-hand option, is the final look).

## Global Constraints

- Mac only, except the task marker's word. Nothing else under `#if os(iOS)` or in `SidebarMetrics.phone` changes what the phone draws, and `./Scripts/test-ios-layout.sh` passes.
- The side columns' margin is 12 pt from each edge of the column. The middle's is 24 pt.
- A top-row button's target stays 28 pt square; its visible glyph's outer edge is on the margin.
- New thread and view options: 32 pt high, the tiles' fill (`LLA.Color.surfaceRaised`) and corner radius (`SidebarMetrics.mac.tileRadius`), 6 pt between them, 8 pt above the tiles.
- Identifiers stay: `new-thread-toolbar`, `view-options`, `thread-card`, `sidebar-column`, `thread-column`, `inspector-panel`. New: `card-hide`.
- A selected or hovered row's fill reaches 8 pt past each margin.
- No view decides a width or which side shows; only `WindowColumns.resolve`. No literal colours, radii or fonts outside `Theme/`.
- What VoiceOver says for a row, a card and a task marker is unchanged.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Commit messages end with a `Co-Authored-By:` line.
- One new decision file, `docs/decisions/D-NNN-mac-sidebar-grid.md`, number from `Scripts/docs-index.sh --next` when the pull request opens.

## Review Focus

1. A Mac set to always show scroll bars: the list is narrower by the bar. Titles still start on the left margin, and marks end 12 pt from the list's own right edge, never under the bar. Test in Task 1.
2. A long title beside a task marker and a mark: the title is cut, the marker and the mark are whole and on the margin. Test in Task 1.
3. A card whose question has three choices: Hide goes on a line of its own, right-aligned, and no choice is cut. Test in Task 2.
4. The sidebar at 220 pt and at 400 pt: New thread fills, view options stays 32 pt, ⌘N is never cut before the label. Test in Task 3.
5. An answered card (buttons disabled) and a card under the one-second answer hold: Hide is enabled in both. Test in Task 2.

## File Structure

- Changed: `Sources/WorkspaceUI/Sidebar/SidebarMetrics.swift`, `SidebarRow.swift`, `SidebarCard.swift`, `EnvironmentHeading.swift`, `SidebarMotion.swift` (the clip's reach), `Sources/WorkspaceUI/SidebarView.swift`, `Sources/WorkspaceUI/ThreadAccessory.swift`, `Sources/WorkspaceUI/TopBar.swift`, `Sources/WorkspaceUI/Chrome/TopRow.swift`, `MacShell.swift`, `ColumnDivider.swift`, `Sources/WorkspaceUI/Inspector/InspectorPanel.swift`, `Sources/WorkspaceUI/Palette/CommandCenter.swift` (and wherever `MacPalette.width` lives).
- New: `Sources/WorkspaceUI/Sidebar/SidebarActions.swift` (macOS): the New thread and view options row.
- Tests changed or added in `Tests/WorkspaceUITests/`: `SidebarMetricsTests`, `SidebarViewsTests`, `SidebarCardTests`, `ThreadAccessoryTests`, `MacTopBarTests`, `TopRowTests`, `MacShellTests`, `ColumnDividerTests`, `SnapshotTests`; new `SidebarGridTests.swift` (rendered margins) and `SidebarActionsTests.swift`.

---

### Task 1: Rows, headings and the task marker on the grid

**Files:**
- Modify: `Sources/WorkspaceUI/Sidebar/SidebarMetrics.swift`, `SidebarRow.swift`, `EnvironmentHeading.swift`, `SidebarMotion.swift`, `Sources/WorkspaceUI/SidebarView.swift`, `Sources/WorkspaceUI/ThreadAccessory.swift`
- Test: `Tests/WorkspaceUITests/SidebarGridTests.swift` (new), `SidebarMetricsTests.swift`, `SidebarViewsTests.swift`, `ThreadAccessoryTests.swift`

**Interfaces:**
- Produces, on `SidebarMetrics` (Task 2 and 3 rely on these names):
  - `var showsTime: Bool` — `mac` false, `phone` true.
  - `var markTrails: Bool` — the row's mark after the title and accessories; `mac` true, `phone` false.
  - `var cardInset: CGFloat` — from the list's content edge to a card's box; `mac` 0, `phone` 16 (the phone's value of `fillPadding` today). `fillPadding` from now on is the rows' and headings' only; `mac` becomes -8.
  - `SidebarRow.sidebarPadding` (macOS) becomes 12. `mac.contentInset` stays 8, so a row's title starts at 12 − 8 + 8 = 12 pt.
- `WorkspaceModel.accessories(for:)`: the failed marker's `text` is `""`; everything else in it is unchanged.

- [ ] **Step 1: Write the failing rendered tests** in `SidebarGridTests.swift`, using the helpers `SidebarViewsTests` and `SidebarPixels` already use to host the Mac's sidebar at 240 pt and find ink. Each asserts within 0.5 pt:
  - `aRowsTitleStartsOnTheLeftMargin`: the first ink of a row's title is 12 pt from the column's left edge.
  - `aRowsMarkEndsOnTheRightMargin`: for a working, a finished and a needs-owner thread drawn as rows, the mark's ink ends 12 pt from the list's right edge.
  - `aQuietRowDrawsNothingAtTheRight`: no ink right of the title's end.
  - `aRowDrawsNoTime`: a thread updated five minutes ago draws no "5m" (compare against the same row with `showsTime` true metrics, which does).
  - `theSelectedRowsFillReachesEightPointsPastEachMargin`: the fill spans x 4 to 236.
  - `aTaskMarkerSitsBeforeTheMark`: a row with running tasks draws ▶ and its count ending 8 pt before the mark; a quiet row's marker ends on the margin.
  - `aLongTitleIsCutBeforeTheMarker`: with a 60-character title, the marker and mark are whole and the mark still ends on the margin.
  - `aScrollBarKeepsTheMargins`: with the list 15 pt narrower (as `aScrollBarNarrowsTheChip` in `SidebarCardTests` makes it), the title still starts at 12 and the mark ends 12 pt from the list's own right edge.
  - `aHeadingSitsOnBothMargins`: a project heading's name starts at 12 and its trailing glyph ends at 12 from the right; a collapsed heading's roll-up draws no time.
- [ ] **Step 2: Write the failing unit tests.** In `ThreadAccessoryTests`: the failed marker's `text` is empty, its symbol `play.fill`, tint `.danger`, spoken label "a background task failed", and its width is the glyph alone; the running marker is unchanged. In `SidebarMetricsTests`: the new fields' values on `mac` and `phone` as listed above, and `phone` otherwise equal to what it was.
- [ ] **Step 3: Run them and see them fail.** `swift test --filter SidebarGridTests`, `--filter ThreadAccessoryTests`, `--filter SidebarMetricsTests`.
- [ ] **Step 4: Implement.** Add the three fields; set `mac.fillPadding` to -8 and `sidebarPadding` to 12; the row's `HStack` puts `MarkSlot` last when `markTrails` (trailing-aligned in its slot, and absent for a state that draws no mark) and omits `ListTime` unless `showsTime`; the heading follows the same two switches; `SidebarMotion`'s clip reach follows the new gutter; the failed accessory's text is empty. Cards keep drawing as they do today until Task 2, except that their box must not move with the rows' `fillPadding`: switch the card's two `fillPadding` uses and `chipColumns` to `cardInset`, with `mac.cardInset` set to 0 so the card's box is on the margin.
- [ ] **Step 5: Run the focused suites, then every sidebar suite.** `swift test --filter Sidebar`, `--filter ThreadAccessoryTests`, `--filter MacShellTests`. Update assertions in existing tests that pinned the old x 8–232 fill, the old gutter, the row's time or the word "failed"; do not delete a test whose behaviour still exists.
- [ ] **Step 6: Lint and commit.** "Put the Mac's rows on the margins, mark last and no time".

### Task 2: Cards without mark, time or ×, with Hide

**Files:**
- Modify: `Sources/WorkspaceUI/Sidebar/SidebarCard.swift`, `SidebarMetrics.swift`
- Test: `Tests/WorkspaceUITests/SidebarCardTests.swift`, `SidebarGridTests.swift`, `SidebarAnswerTests.swift`

**Interfaces:**
- Consumes: `showsTime`, `cardInset` from Task 1.
- Produces, on `SidebarMetrics`: `var cardShowsMark: Bool` (`mac` false, `phone` true). `hidesByButton` keeps its name and now means "the card draws a Hide button in its button row" (`mac` true, `phone` false). `mac.cardPadding` becomes 10.

- [ ] **Step 1: Write the failing tests.**
  - `SidebarGridTests`: `aCardsBoxSitsOnBothMargins` (box x 12 to 228 at 240 pt); `aCardsTextStartsAtItsPadding` (title, ask, chip and first button all start at x 22); `aCardDrawsNoMarkTimeOrCross` (no ink in the title line right of the title for a thread with no tasks); `aCardWithATaskKeepsItsMarker` (▶ at the right of the title line, ending at the card's padding).
  - `SidebarCardTests`: `hideSitsAtTheButtonRowsEnd` (one line: buttons leading, "Hide" trailing, its ink ending at the card's padding); `hideTakesItsOwnLineUnderThreeChoices` (a question with three choices: no choice cut, Hide on the next line, right-aligned); `hideHidesTheCard` (pressing it calls `dismissCard`; the thread is untouched); `hideIsNeverHeld` (enabled while `answersHeld` is true and for an answered card whose answer buttons are disabled); `theChipIsNeverCutAtTheNewWidth` (the existing chip-width cases at the card's new inner width, 196 pt at 240).
  - `SidebarAnswerTests`: the card's accessibility actions are still the buttons, then "Hide card".
- [ ] **Step 2: Run them and see them fail.**
- [ ] **Step 3: Implement.** The header omits `MarkSlot` unless `cardShowsMark`, omits the time unless `showsTime`, draws the accessories run at its trailing end when the thread has one, and no longer draws the ×; `indent` is 0 when `cardShowsMark` is false. The button row, where `hidesByButton`: the answer buttons and a trailing `Hide` (plain style, `LLAFont.sans(metrics.buttonSize, weight: .medium)`, `LLA.Color.muted`, `.help("Hide card")`, identifier `card-hide`) on one line when they fit, else Hide on its own line trailing (`ViewThatFits` or a `Layout`; the choice is yours). Hide calls `Self.hide(thread, model:)` and reads neither the hold nor `pressed`. Remove `dismissSide` and anything else only the × used.
- [ ] **Step 4: Run** `swift test --filter SidebarCardTests`, `--filter SidebarGridTests`, `--filter SidebarAnswerTests`, `--filter SidebarViewsTests`, `--filter SidebarPopoverTests` (the popover draws `CardDetails` too; it must be unchanged).
- [ ] **Step 5: Lint and commit.** "Draw the Mac's cards without mark, time or ×, with Hide".

### Task 3: New thread and view options in the sidebar; the top rows on the grid

**Files:**
- Create: `Sources/WorkspaceUI/Sidebar/SidebarActions.swift`
- Modify: `Sources/WorkspaceUI/TopBar.swift`, `Sources/WorkspaceUI/SidebarView.swift`, `Sources/WorkspaceUI/Chrome/TopRow.swift`, `MacShell.swift`, `Sources/WorkspaceUI/Inspector/InspectorPanel.swift`, `Sources/WorkspaceUI/Palette/CommandCenter.swift` and the file that holds `MacPalette.width`
- Test: `Tests/WorkspaceUITests/SidebarActionsTests.swift` (new), `TopRowTests.swift`, `MacTopBarTests.swift`, `MacShellTests.swift`, `SidebarGridTests.swift`

**Interfaces:**
- Produces:
  - `struct SidebarActions: View { init(model: WorkspaceModel) }` (macOS), drawn by `SidebarView` between the notices and `SidebarTiles`, with `.padding(.horizontal, metrics.tilesSide)` and 8 pt under it. `SidebarMetrics.mac` gains `actionHeight: 32` and `actionsGap: 8` (the phone's values are 0 and unused).
  - `TopRow.leading(leftShown:fullScreen:)`: with the left hidden it is `(fullScreen ? edge : lights) + button + edge` (one button, the toggle). `TopRow.searchMax` is `LLA.Metrics.column` (720); the group with no button takes 24, not 16. `MacPalette.width` stays equal to `TopRow.searchMax`.
  - `TopBarButton` keeps its titles, help, shortcut, enabled rule, identifiers and `face(filtered:)`. `TopBarButton.sidebar` and `TopBarButtonView` go if nothing uses them.

- [ ] **Step 1: Write the failing tests.**
  - `SidebarActionsTests` (rendered, sidebar at 220, 240 and 400 pt): New thread starts at x 12 and view options ends 12 from the right; both 32 pt high; 6 pt between; view options 32 pt wide at every width; the tiles' top is 8 pt under them; "New thread" and "⌘N" are both whole at 220. Hit-testing: a point on each reaches its control (`new-thread-toolbar`, `view-options`). Pressing New thread calls `openNewThread`; with `newThreadEntryReason` set it is disabled and its help is the reason. With a connection filter on, view options draws the filled symbol in ink.
  - `SidebarGridTests`: `theSidebarTogglesGlyphEndsOnTheMargin` and `thePanelTogglesGlyphEndsOnTheMargin` (the glyph's ink, not its 28 pt square, ends 12 pt from the column's outer edge; also in full screen for the sidebar's); `theSearchSitsOnTheTranscriptsEdges` (middle 660: search x 24 to 636; middle 1000: search 720 wide and centred; left hidden at middle 900: centred, never under the toggle).
  - `TopRowTests`: `leading` with the left hidden is 88 + 28 + 12 and in full screen 12 + 28 + 12; `searchWidth(middle: 660, leading: 24, trailing: 24)` is 612; `searchWidth(middle: 1200, ...)` is 720.
  - `MacShellTests`: the sidebar's top row holds only the toggle; with the sidebar hidden the middle's top row holds the toggle and the search and no `new-thread-toolbar`; ⌘N's File menu command is untouched (assert the catalog's shortcut is still declared).
- [ ] **Step 2: Run them and see them fail.**
- [ ] **Step 3: Implement.** `SidebarActions`: New thread is a `Button` whose label is a plus (`plus`), "New thread" in `LLAFont.sans(13, weight: .medium)` ink, a spacer, and the shortcut in muted mono (`LLAFont.mono(metrics.timeSize)`), padded 10 pt at the sides, filled `surfaceRaised` in a `tileRadius` shape, dimmed when disabled; view options is `MoreMenu` with a 32 pt square label in the same fill. Remove both buttons from `MacShell`'s sidebar top row and New thread from the middle's. Set each toggle's trailing (or leading) padding so its glyph's ink meets the margin, as a named number in `TopRow` derived from the glyph's drawn width, not a literal at the call site. Change `TopRow`'s numbers as listed.
- [ ] **Step 4: Run** `swift test --filter SidebarActionsTests`, `--filter TopRowTests`, `--filter MacTopBarTests`, `--filter MacShellTests`, `--filter SidebarGridTests`, `--filter Palette`.
- [ ] **Step 5: Lint and commit.** "Move New thread and view options into the sidebar".

### Task 4: The divider's double click, and the records

**Files:**
- Modify: `Sources/WorkspaceUI/Chrome/ColumnDivider.swift`, `docs/decisions/D-364-mac-window-columns.md`, `docs/verification/2026-12-25-mac-window-columns.md`, `docs/milestones.md`
- Test: `Tests/WorkspaceUITests/ColumnDividerTests.swift`

- [ ] **Step 1: Failing tests.** Extend `aDoubleClickResets` with a second click that travels 3 pt and 4.5 pt (the width ends at the default both times); in `aClickWithALittleTravelMovesAndCommitsNothing`, cases at ±5 pt commit nothing and the closing drag is 8 pt.
- [ ] **Step 2: See them fail, set `deadZone` to 5, see them pass.** `swift test --filter ColumnDividerTests`.
- [ ] **Step 3: Records.** Where D-364 and the gate record say "2 pt", say 5. Where they say no real mouse has touched the window, say: the owner tried the harness window by hand on 2026-12-25 (the build before the tab and divider fixes) and reported that it works; the smoke journeys still have not run. `docs/milestones.md` follows. `Scripts/docs-index.sh --check`.
- [ ] **Step 4: Lint and commit.** "A divider ignores 5 pt of travel; record the owner's hand check".

### Task 5: Pictures, suites and records

**Files:**
- Modify: `Tests/WorkspaceUITests/SnapshotTests.swift` if a picture's name or cases change, `Tests/macOSSmoke/UITests/*.swift` and `Tests/macOSSmoke/README.md` where a journey clicks New thread, view options, a card's × or reads a row's time, `AGENTS.md`, `docs/screenshots/mac-window-{light,dark}.png`
- Create: `docs/decisions/D-NNN-mac-sidebar-grid.md`, `docs/verification/2026-12-25-mac-sidebar-grid.md`

- [ ] **Step 1: Pictures.** `B4APP_SNAPSHOT_DIR=<scratch> swift test --filter macWindowAtEachWidth` and the sidebar's own snapshot tests; read every picture and check it against the spec's sections (grid, buttons, rows, cards, marker) in light and dark; replace the two screenshots in `docs/screenshots/`.
- [ ] **Step 2: Smoke journeys.** Update any step that used the removed controls (`grep -rn "new-thread-toolbar\|view-options\|Hide card\|xmark" Tests/macOSSmoke`); add to `WindowChromeSmokeTests.testTheTopRowAnswersARealHand` a click on New thread in the sidebar and on a card's Hide. `xcodebuild build-for-testing` for the smoke project with `SDK_STAT_CACHE_ENABLE=NO`; the journeys themselves need the owner's password and are not run here: say so in the record.
- [ ] **Step 3: Suites.** `swift test` (the two processes as AGENTS.md describes), `./Scripts/test-ios-layout.sh`, both app schemes' `xcodebuild build` one after the other, the strict lint.
- [ ] **Step 4: Records.** The decision file (the design's choices and the calls marked as the builder's in the spec), the gate record (what ran, what was read in the pictures, what was not seen on a real screen), and AGENTS.md's sidebar and Mac-window paragraphs: the Mac's row has no time and a trailing mark, cards draw no mark and hide by a button, `SidebarActions`, the top rows' contents, `TopRow`'s numbers, the task marker's glyph. `Scripts/docs-index.sh --check`.
- [ ] **Step 5: Commit.** "Record the Mac sidebar's grid".
