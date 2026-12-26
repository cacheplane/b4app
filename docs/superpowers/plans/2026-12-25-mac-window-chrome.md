# Mac Window Chrome Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the Mac workspace window's `NavigationSplitView` and system toolbar with three full-height columns of our own, both sides toggled and resized, the search centred in the middle column.

**Architecture:** One pure rule (`WindowColumns.resolve`) turns the window's width and what the owner wants into every column's width; a second (`TopRow`) places the search. A Mac-only shell (`MacShell`) draws the columns by those numbers under a window with a hidden title bar, and the views that lived in the system toolbar become ordinary views in each column's 52 pt top row. iOS keeps `WorkspaceShell` as it is.

**Tech Stack:** Swift 6, SwiftUI and AppKit on macOS 26, Swift Testing, XCUITest (`Tests/macOSSmoke`).

**Spec:** `docs/superpowers/specs/2026-12-25-mac-window-chrome-design.md`

## Global Constraints

- Mac only. Nothing under `#if os(iOS)` changes, and `./Scripts/test-ios-layout.sh` passes unchanged.
- Left 240 default, 220 to 400. Right 300 default, 260 to 420. Middle never under 480. Window minimum 740 by 600; default 1200 by 800. Opening a side never resizes the window.
- Top row 52 pt in every column, in the column's own background (`LLA.Color.surface` sides, `LLA.Color.bg` middle), no line under it. Each side's 1 pt `LLA.Color.rule` is on its inner edge, inside its width. No gap between columns.
- Motion 0.22 s ease in and out for a side opening, closing, giving way or coming back; none under Reduce Motion; never while a divider is dragged or the window is resized.
- No view decides a width or which side shows; only `WindowColumns.resolve` does. No literal colours, radii or fonts outside `Theme/`.
- `WorkspaceUI` imports only what it imports today. The UI never touches processes, sockets, files or secrets.
- Existing accessibility identifiers stay, except `sidebar-search` (removed); the thread's menu is `thread-actions`.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Commit messages end with `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.
- Record the decision as `docs/decisions/D-NNN-mac-window-columns.md`; take NNN from `Scripts/docs-index.sh --next` when the pull request opens, not before.

## Review Focus

1. A window narrower than 740 pt (a frame restored from an older build): no negative or sub-zero width, sides hide, the thread stays usable. Test in Task 1.
2. Stored widths that are out of range, not a number, or missing: clamped to the range or the default. Test in Task 2.
3. The right panel gave way while one of its tasks failed: the failure is not marked seen until the panel shows again. Test in Task 5.
4. A very long thread title in a 480 pt middle: the ••• menu stays whole and hittable, the title is cut. Test in Task 7.
5. Two windows: toggling or resizing a side in one never moves the other while both are open. Test in Task 5.

## Precondition (the owner, by hand)

The spec's title bar findings came from synthetic clicks. Before Task 4, the owner runs
`/private/tmp/claude-501/s/500849063896/scratchpad/chrome-spike/TitleBarTest.app` (source beside it,
`main.swift`; `SPIKE_MODE=swap` is the chosen setup) and reports: buttons take clicks; the top row drags
the window; a double click zooms. Buttons failing stops the plan and goes back to the owner. Dragging or
double click failing changes only Task 4 Step 3 (the AppKit alternative named there).

## File Structure

New, all in `Sources/WorkspaceUI/Chrome/`:

- `WindowColumns.swift`: the pure rule and the numbers. Foundation and CoreGraphics only.
- `TopRow.swift`: the top row's numbers and the search's width.
- `ChromeState.swift`: one window's wanted sides, widths and narrow pick; `SidebarState` storage.
- `WindowChrome.swift` (macOS): the AppKit bridge: title bar setup, the full-screen toolbar swap, `ChromeDragStrip`.
- `ColumnDivider.swift` (macOS): the drag area on a side's inner edge, generalised from `InspectorResizeHandle`.
- `MacShell.swift` (macOS): the three columns and their top rows.

Changed: `WorkspaceRootView.swift`, `TopBar.swift`, `SidebarView.swift`, `ThreadsView.swift`, `Inspector/InspectorPanel.swift`, `Inspector/InspectorState.swift`, `Palette/CommandCenter.swift`, `Theme/FloatingPanel.swift`, `Theme/LLATheme.swift`, `Sidebar/SidebarList.swift`, `Apps/macOS/B4App/B4AppMac.swift`.

---

### Task 1: The column rule

**Files:**
- Create: `Sources/WorkspaceUI/Chrome/WindowColumns.swift`
- Test: `Tests/WorkspaceUITests/WindowColumnsTests.swift`

**Interfaces:**
- Produces:

```swift
nonisolated struct WindowColumns: Equatable, Sendable {
  enum Side: String, Codable, Sendable { case left, right }
  struct Input: Equatable, Sendable {
    var width: CGFloat
    var wantsLeft = true, wantsRight = false
    var leftWidth: CGFloat = 240, rightWidth: CGFloat = 300
    /// Which side shows when both are wanted and do not fit.
    var narrowPick: Side = .left
  }
  /// Nil when the side is not shown.
  var left: CGFloat?
  var right: CGFloat?
  var middle: CGFloat

  static let leftRange: ClosedRange<CGFloat> = 220...400
  static let rightRange: ClosedRange<CGFloat> = 260...420
  static let leftDefault: CGFloat = 240
  static let rightDefault: CGFloat = 300
  static let middleFloor: CGFloat = 480
  static let minimumWindow = CGSize(width: 740, height: 600)

  static func resolve(_ input: Input) -> WindowColumns
  static func clamp(_ width: CGFloat, _ side: Side) -> CGFloat   // NaN gives the default
  /// The widths a drag of `side` may reach: its range, cut so the middle keeps 480 beside the
  /// other side as `resolve(input)` draws it now. Nil when `side` is not shown.
  static func dragRange(_ side: Side, in input: Input) -> ClosedRange<CGFloat>?
  static func fitsBoth(_ width: CGFloat) -> Bool   // width >= 480 + 220 + 260
}
```

- [ ] **Step 1: Write the failing tests** (`WindowColumnsTests`, Swift Testing)

```swift
@Test func bothShowAtTheirChosenWidthsWhenThereIsRoom()      // 1300, both → 240 / 760 / 300
@Test func theRightShrinksFirstThenTheLeft()                 // 1000 → 240 / 480 / 280; 960 → 220... see below
@Test func theRightGivesWayFirst()                           // 900, both → left 240, right nil, middle 660
@Test func theRightShowsWhenItWasPickedWhileNarrow()         // 900, both, narrowPick .right → left nil, right 300
@Test func eitherSideFitsAloneAtTheMinimum()                 // 740: left only → 240/500; right only → 480/260
@Test func aWindowUnderTheMinimumHidesItsSides()             // 600, both → nil / 600 / nil; 0 → middle 0, never negative
@Test func widthsOutOfRangeAreClamped()                      // leftWidth 900 → 400; .nan → 240
@Test func aDragStopsAtTheMiddlesFloorAndNeverMovesTheOtherSide()
@Test func everyWidthAddsUp()                                // sweep below
```

Exact values for the shrink test: at 960 both show as 220 / 480 / 260; at 1000, chosen 240 and 300, the
result is 240 / 480 / 280. For the drag test: at 1000 with the columns 240 / 480 / 280,
`dragRange(.left)` is `220...240` and `dragRange(.right)` is `260...280`.

The sweep: for every width from 740 through 1800 in steps of 1, each of the four wanted combinations, both
picks, and chosen widths at each range's ends and defaults: `(left ?? 0) + middle + (right ?? 0) == width`,
`middle >= 480`, a shown side is inside its range, and a wanted side is shown whenever `fitsBoth(width)`.

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter WindowColumnsTests`
Expected: FAIL to compile, `WindowColumns` not found.

- [ ] **Step 3: Implement `WindowColumns`**

The order `resolve` decides in, which the tests do not fully determine:

1. Clamp both chosen widths.
2. Show = wanted. If both and `!fitsBoth(width)`, hide the side that is not `narrowPick`.
3. Hide a remaining side when `width < 480 + its range's lower bound`.
4. If the shown widths leave the middle under 480, take the shortfall from the right down to 260, then the left down to 220.
5. `middle = max(0, width - shown widths)`.

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter WindowColumnsTests`
Expected: PASS.

- [ ] **Step 5: Commit** (`git add` the two files; message "Add the Mac window's column rule")

---

### Task 2: One window's state

**Files:**
- Create: `Sources/WorkspaceUI/Chrome/ChromeState.swift`
- Modify: `Sources/WorkspaceUI/Inspector/InspectorState.swift` (remove `detailFloor` and `minimumWindowWidth`; `widthRange`, `defaultWidth` and `clamp` forward to `WindowColumns`; delete `MinimumWindowWidthKey`)
- Modify: `Sources/WorkspaceUI/Theme/LLATheme.swift` (`minimumWindow` becomes `WindowColumns.minimumWindow`'s value, 740 by 600; delete `sidebarGap`; `sidebarWidth` stays 240 as the default, for the tests that size a lone sidebar)
- Test: `Tests/WorkspaceUITests/ChromeStateTests.swift`; update `InspectorTests.swift`, `DetailMinimumSizeTests.swift` (detail width is `WindowColumns.middleFloor`), `IdealSizeTests.swift`

**Interfaces:**
- Consumes: `WindowColumns` (Task 1).
- Produces:

```swift
/// The left sidebar's stored state: key "sidebar" in `LocalPreferences`, never synced.
struct SidebarState: Codable, Equatable {
  var isOpen = true
  var width: Double = 240
  static let key = "sidebar"
  static func load(from preferences: any LocalPreferences) -> SidebarState   // clamped; default when unreadable
  func save(to preferences: any LocalPreferences)
}

#if os(macOS)
@MainActor @Observable final class ChromeState {
  var sidebar: SidebarState
  var inspector: InspectorState          // key "inspector", read as stored today
  private(set) var narrowPick: WindowColumns.Side = .left   // never stored
  init(preferences: any LocalPreferences)
  func input(width: CGFloat) -> WindowColumns.Input
  /// Flips what is wanted for `side`. Opening a side while `!fitsBoth(width)` makes it the narrow pick.
  func toggle(_ side: WindowColumns.Side, windowWidth: CGFloat)
  /// Opens `side` if it is not shown (the palette's "Show Background Tasks").
  func open(_ side: WindowColumns.Side, windowWidth: CGFloat)
  /// Called with each resolved layout: both shown puts the pick back to `.left`.
  func resolved(_ columns: WindowColumns)
  func setWidth(_ width: CGFloat, of side: WindowColumns.Side)
  func resetWidth(of side: WindowColumns.Side)
}
#endif
```

`toggle` on a side that is wanted but gave way (not shown) opens it, it does not close it: pass the shown
state by resolving inside `toggle`.

- [ ] **Step 1: Write the failing tests** (`ChromeStateTests`)

```swift
@Test func aNewWindowStartsWithTheSidebarOpenAt240AndThePanelAsStored()
@Test func storedWidthsOutOfRangeOrNotANumberAreClamped()      // sidebar 900 → 400; NaN → 240; panel 100 → 260
@Test func unreadableStoredStateFallsBackToTheDefault()
@Test func openingTheRightInANarrowWindowDisplacesTheLeft()    // 800: toggle(.right) → resolve shows right only
@Test func closingTheRightThenBringsTheLeftBack()
@Test func wideningPutsThePickBackToTheLeft()                  // after the above, resolved at 1300, then 800 → left shows
@Test func togglingASideThatGaveWayOpensIt()                   // 800, both wanted, left shown: toggle(.right) shows right, still wanted
@Test func everyChangeIsStoredAndANewStateReadsIt()            // narrowPick is not
```

- [ ] **Step 2: Run to verify they fail** — `swift test --filter ChromeStateTests`; expect a compile failure.
- [ ] **Step 3: Implement** `SidebarState` and `ChromeState`; make the `InspectorState` and `LLATheme` edits; fix the three existing test files to the new numbers (delete the assertions on `minimumWindowWidth`).
- [ ] **Step 4: Run** `swift test --filter "ChromeStateTests|InspectorTests|DetailMinimumSizeTests|IdealSizeTests"`; expect PASS. `swift build` will fail in `WorkspaceRootView.swift` on the removed names until Task 5: stub them there with the old values in a `// Task 5 removes` extension so the build is green.
- [ ] **Step 5: Commit** ("Add the window's side state")

---

### Task 3: The top row's numbers

**Files:**
- Create: `Sources/WorkspaceUI/Chrome/TopRow.swift`
- Test: `Tests/WorkspaceUITests/TopRowTests.swift`; update the tests of `CommandCenterButton.width(inWindow:)` (find them with `grep -rn "width(inWindow" Tests`) to call `TopRow.searchWidth`, then delete that function and `CommandCenterButton.reserved` in Task 5.

**Interfaces:**
- Produces:

```swift
nonisolated enum TopRow {
  static let height: CGFloat = 52
  static let edge: CGFloat = 12          // padding at a row's ends
  static let gap: CGFloat = 4            // between buttons (LLA.Space.xs)
  /// From the window's edge to past the traffic lights (the spike measured their end at 79 pt).
  static let lights: CGFloat = 88
  static let searchMax: CGFloat = 600    // MacPalette.width

  /// What the middle row's leading group takes: nothing but padding while the left shows; else the
  /// lights (not in full screen), the left toggle and New thread.
  static func leading(leftShown: Bool, fullScreen: Bool) -> CGFloat
  /// The trailing group: padding while the right shows; else the right toggle, `toggle` wide (28 at least).
  static func trailing(rightShown: Bool, toggle: CGFloat) -> CGFloat
  /// min(600, middle - 2 * max(leading, trailing)), never under 0.
  static func searchWidth(middle: CGFloat, leading: CGFloat, trailing: CGFloat) -> CGFloat
}
```

`leading`: shown → 16; hidden → `(fullScreen ? edge : lights) + 28 + gap + 28 + edge`.
`trailing`: shown → 16; hidden → `edge + max(28, toggle) + edge`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func theSearchIsThePalettesWidthWhenTheMiddleHasRoom()   // middle 760, both shown → 600
@Test func theSearchKeepsClearOfTheWiderGroupOnBothSides()     // middle 480, left hidden, windowed → 480 - 2*160 = 160
@Test func fullScreenGivesBackTheLightsRoom()                  // same, fullScreen → 480 - 2*84 = 312
@Test func theSearchNeverOverlapsAButtonAtAnyLayout()          // sweep Task 1's layouts: (middle - width)/2 >= max(leading, trailing)
```

- [ ] **Step 2: Run** `swift test --filter TopRowTests`; expect compile failure.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** again; expect PASS.
- [ ] **Step 5: Commit** ("Add the top row's numbers")

---

### Task 4: The window

**Files:**
- Create: `Sources/WorkspaceUI/Chrome/WindowChrome.swift` (macOS)
- Modify: `Apps/macOS/B4App/B4AppMac.swift` (`.windowStyle(.hiddenTitleBar)` on the `WindowGroup`; the comment about the minimum)
- Modify: `Sources/WorkspaceUI/WorkspaceRootView.swift` (`WorkspaceRootView.body`: drop `MinimumWindowWidthKey`, frame minimum is `WindowColumns.minimumWindow`, add `.modifier(WindowChromeHost())`; in `RootScreenView`, the loading, sign-in and onboarding cases get a `ChromeDragStrip().frame(height: TopRow.height)` overlaid at the top)
- Test: `Tests/WorkspaceUITests/WindowChromeTests.swift`

**Interfaces:**
- Consumes: `TopRow.height`.
- Produces:

```swift
/// Applied once to the window's root. Sets the window up and publishes `\.windowIsFullScreen`.
struct WindowChromeHost: ViewModifier
/// An empty stretch of a top row: drags the window; a double click follows the system's setting.
struct ChromeDragStrip: View
extension EnvironmentValues { @Entry var windowIsFullScreen = false }
enum TitleBarDoubleClick { case zoom, minimize, none
  static func read(_ defaults: UserDefaults = .standard) -> TitleBarDoubleClick }
```

- [ ] **Step 1: Write the failing tests**

```swift
@Test func theDoubleClickFollowsTheSystemsSetting()   // "AppleActionOnDoubleClick": "Maximize"→.zoom, "Minimize"→.minimize, "None"→.none, absent→.zoom
@Test func aHostedWindowHasAnEmptyUnifiedToolbarAndFullSizeContent()
// Host `Color.clear.modifier(WindowChromeHost())` in an NSWindow([.titled, .closable, .resizable]); after one
// runloop turn: styleMask contains .fullSizeContentView, titlebarAppearsTransparent, titleVisibility == .hidden,
// toolbar != nil && toolbar!.items.isEmpty, toolbarStyle == .unified, titlebarSeparatorStyle == .none.
@Test func theToolbarLeavesForFullScreenAndReturns()
// Post NSWindow.willEnterFullScreenNotification for the window → toolbar == nil;
// NSWindow.willExitFullScreenNotification → toolbar != nil, style .unified.
```

- [ ] **Step 2: Run** `swift test --filter WindowChromeTests`; expect compile failure.
- [ ] **Step 3: Implement.** `WindowChromeHost` puts an `NSViewRepresentable` in a `background` whose view configures its window in `viewDidMoveToWindow` (as the spike's `swap` mode does: empty `NSToolbar`, `.unified`, no separator; removed on will-enter, restored on will-exit) and sets `windowIsFullScreen` from `didEnterFullScreen` and `didExitFullScreen`; the content gets `.ignoresSafeArea(.container, edges: .top)`. `ChromeDragStrip` is `Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()).allowsWindowActivationEvents(true)` with a simultaneous double tap that calls `performZoom` or `performMiniaturize` on the view's window by `TitleBarDoubleClick.read()`. If the owner's hand check found dragging or the double click failing, make it an `NSView` whose `mouseDown` calls `window.performDrag(with:)` and reads `event.clickCount == 2` instead.
- [ ] **Step 4: Run** the tests (PASS), then `swift build`.
- [ ] **Step 5: Commit** ("Give the Mac window a hidden title bar of our own")

---

### Task 5: The three columns

**Files:**
- Create: `Sources/WorkspaceUI/Chrome/MacShell.swift` (macOS)
- Modify: `Sources/WorkspaceUI/WorkspaceRootView.swift` (`RootScreenView` uses `MacShell` on macOS; `WorkspaceShell` becomes iOS-only: delete every `#if os(macOS)` branch in it and the Task 2 stub)
- Modify: `Sources/WorkspaceUI/TopBar.swift` (`TopBarButton` loses `.search`, `sidebar(_:)`, `mainView(_:)`, `TopBarItems` and `\.sidebarVisibility`; gains `static let sidebar: [TopBarButton] = [.viewOptions, .newThread]`)
- Modify: `Sources/WorkspaceUI/SidebarView.swift` (macOS: delete the `.toolbar`; nothing else)
- Modify: `Sources/WorkspaceUI/Inspector/InspectorPanel.swift` (the header becomes `InspectorTopRow`, drawn by the shell; the panel's body starts under it; `InspectorButton` takes `isOpen: Bool` and `action:`; `InspectorResizeHandle` is deleted in Task 6)
- Modify: `Sources/WorkspaceUI/Palette/CommandCenter.swift` (delete `CommandCenterPresenter`, `reserved`, `width(inWindow:)`; `CommandCenterAnchor` holds a weak `NSView` set by a reader behind the button and returns its frame on screen)
- Modify: `Sources/WorkspaceUI/Theme/FloatingPanel.swift:590-596` (`lines.centre` is `home.x`, not the parent window's middle)
- Test: `Tests/WorkspaceUITests/MacShellTests.swift`; rewrite `MacTopBarTests.swift`'s two order tests; update `FloatingPanelTests.swift` for the centre line

**Interfaces:**
- Consumes: `WindowColumns`, `ChromeState`, `TopRow`, `ChromeDragStrip`, `\.windowIsFullScreen`.
- Produces:

```swift
struct MacShell: View { init(model: WorkspaceModel) }
struct InspectorTopRow: View   // title · detail, actions, then the toggle; identifiers inspector-header, inspector-toggle
struct SidebarToggle: View     // glyph "sidebar.leading"; identifier "sidebar-toggle"; label "Hide Sidebar" / "Show Sidebar"
extension EnvironmentValues { @Entry var sidebarShown = true }
```

How `MacShell` is built (the decisions the tests do not make):

- A `GeometryReader` gives the width; `columns = WindowColumns.resolve(chrome.input(width:))`; `.onChange(of: columns) { chrome.resolved($1) }`.
- The three columns are siblings in a `ZStack(alignment: .topLeading)`, each framed and offset from `columns`. The **left stays mounted** when not shown: offset left by its width, `.accessibilityHidden(true)`, `.disabled(true)`, `\.sidebarShown` false. The right is mounted while wanted and placed the same way when it gave way, with `isOnScreen: false`.
- `InspectorPanel`'s `isOnScreen` is `columns.right != nil && appearsActive`.
- `.animation(reduceMotion || dragging || resizing ? nil : .easeInOut(duration: 0.22), value: [columns.left != nil, columns.right != nil])`. Only a change of which sides show animates; a change of width alone never does.
- Left top row: `ChromeDragStrip` behind; lights' room (`TopRow.lights`, none in full screen), spacer, `TopBarButton.sidebar`, `SidebarToggle`.
- Middle top row: `ChromeDragStrip` behind; `CommandCenterButton` framed to `TopRow.searchWidth` and centred; leading group (lights' room, `SidebarToggle`, New thread) only when `columns.left == nil`; trailing `InspectorButton` only when `columns.right == nil`. Below it `ThreadsView` with the status banner's `safeAreaInset` as today.
- Right top row: `ChromeDragStrip` behind `InspectorTopRow`.
- Carried over from `WorkspaceShell`'s Mac branches unchanged: `SidebarPopoverLayer` overlay, `HostWindowReader` and the `backgroundRequest` handler (now `chrome.open(.right, windowWidth:)` with pane "tasks"), the palette's `FloatingPanel` (its `over:` is the anchor's frame; no full-screen special case), `AddPhoneView` sheet, `\.floatsPalettes`, `settingsRequest`, `appearsActive` refresh, `pendingLoginURL`, `DetailVisibility` with `detailColumnShown: true`.
- `peek?.hover.dismiss()` on any change of `columns`.
- `CalloutEdge` and `ArrivalTrace` treat `\.sidebarShown == false` as they treat a window that is not visible (find that condition in `Theme/CalloutEdge.swift`; add the environment value to it).

- [ ] **Step 1: Write the failing tests** (`MacShellTests`; host `MacShell` in an `NSWindow` as `SidebarViewsTests` hosts `SidebarView`, with `ModelHarness`)

```swift
@Test func theColumnsFillTheWindowWithNoGap()            // 1300 wide, both open: frames of identifiers "sidebar-column", "thread-column", "inspector-panel" are 0..240, 240..1000, 1000..1300, all from y 0
@Test func theSearchIsCentredOnTheMiddleColumn()         // command-center midX == thread-column midX, within 0.5, at 1300/both, 1300/left only, 900/both, 740/right only
@Test func closingTheSidebarMovesItsButtonsToTheMiddleRow()   // sidebar-toggle and new-thread-toolbar inside thread-column's frame; view-options not hittable
@Test func theHiddenSidebarKeepsItsPressedTile()         // press "Working" tile, toggle closed, toggle open: still pressed
@Test func aPanelThatGaveWayDoesNotMarkFailuresSeen()    // thread with a failed task, both wanted at 800: tasksSeenAt unchanged; widen to 1300: stamped
@Test func twoWindowsKeepTheirOwnSides()                 // two MacShells on one model: toggle left in one; the other's sidebar-column frame is unchanged
@Test func thePaletteOpensOverTheSearch()                // FloatingPanel home x-centre == command-center's screen midX
```

Rewrite in `MacTopBarTests`: `sidebarBarIsViewOptionsThenNewThread`, and delete `hiddenSidebarPutsSearchAndNewThreadInTheMainView` (covered above).

- [ ] **Step 2: Run** `swift test --filter "MacShellTests|MacTopBarTests"`; expect compile failure.
- [ ] **Step 3: Implement** as above. Dividers are not in yet: draw only each side's 1 pt rule.
- [ ] **Step 4: Run** `swift test --filter "MacShellTests|MacTopBarTests|FloatingPanelTests|InspectorTests|SidebarViewsTests|PaletteTests"`; expect PASS. Then `swift build` and `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` (after `./Scripts/generate-project.sh`), both clean.
- [ ] **Step 5: Commit** ("Draw the Mac window as three columns of our own")

---

### Task 6: Dividers

**Files:**
- Create: `Sources/WorkspaceUI/Chrome/ColumnDivider.swift` (macOS)
- Modify: `Sources/WorkspaceUI/Inspector/InspectorPanel.swift` (delete `InspectorResizeHandle`), `Chrome/MacShell.swift`
- Test: `Tests/WorkspaceUITests/ColumnDividerTests.swift`; move `InspectorTests`' handle tests there

**Interfaces:**
- Consumes: `WindowColumns.dragRange`, `ChromeState.setWidth`, `.resetWidth`.
- Produces:

```swift
struct ColumnDivider: View {
  let side: WindowColumns.Side
  let width: CGFloat                       // as drawn now
  let range: ClosedRange<CGFloat>          // WindowColumns.dragRange
  @Binding var liveWidth: CGFloat?         // while dragging; MacShell resolves with it in place of the chosen width
  let commit: (CGFloat) -> Void
  let reset: () -> Void
}
```

`InspectorResizeHandle`'s body moves here unchanged in behaviour (8 pt area, `LLA.Metrics.panelHandle`, over the rule; global drag; gesture state so a cancelled drag resets; cursor push and pop), with the translation's sign by `side`. New: a double click calls `reset`; accessibility is `.accessibilityAdjustableAction` moving 20 pt a step inside `range` and committing, label "Sidebar width" or "Background panel width", value "\(Int(width)) points", identifiers `sidebar-resize` and `inspector-resize`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aDragMovesOnlyTheLiveWidthAndCommitsOnceAtItsEnd()
@Test func aDragStopsAtTheRange()                       // range 220...240: drag +200 → 240
@Test func aCancelledDragCommitsNothing()
@Test func aDoubleClickResets()
@Test func theAdjustableActionStepsTwentyPointsInsideTheRange()
@Test func draggingNeverAnimatesAndNeverChangesWhichSidesShow()   // MacShell at 1000, drag left divider to its end: right still shown at 280
```

- [ ] **Step 2: Run** `swift test --filter ColumnDividerTests`; expect compile failure.
- [ ] **Step 3: Implement**; place one divider over each shown side's inner edge in `MacShell`.
- [ ] **Step 4: Run** `swift test --filter "ColumnDividerTests|MacShellTests|InspectorTests"`; expect PASS.
- [ ] **Step 5: Commit** ("Resize both sides by their inner edges")

---

### Task 7: The thread's actions menu

**Files:**
- Modify: `Sources/WorkspaceUI/ThreadsView.swift:101-118` (delete the macOS `.toolbar` branch) and the macOS `header` at `:219-232`
- Test: `Tests/WorkspaceUITests/ThreadHeaderTests.swift` (new)

**Interfaces:** none new. The macOS header's first row becomes: title (`lineLimit(1)`, lowest layout priority), `Menu { threadActions } label: { Image(systemName: "ellipsis") }` as a borderless 28 pt button with `.menuIndicator(.hidden)`, label "Thread actions", identifier `thread-actions`, `.fixedSize()`; then the Archived badge, spacer, `turnBadge`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func theMenuFollowsTheTitle()                 // thread-actions.minX within 12 pt of the title's maxX
@Test func aLongTitleIsCutBeforeTheMenu()           // 200-character title in a 480 pt column: thread-actions is 28 wide and inside the column; title truncated
@Test func theMenuOffersRenamePinArchiveDelete()    // identifiers rename, pin, archive, delete, in that order
```

- [ ] **Step 2: Run** `swift test --filter ThreadHeaderTests`; expect FAIL (no `thread-actions` on macOS).
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test --filter "ThreadHeaderTests|DetailMinimumSizeTests"`; expect PASS.
- [ ] **Step 5: Commit** ("Move the thread's actions beside its title on the Mac")

---

### Task 8: The list at any width

**Files:**
- Modify: `Sources/WorkspaceUI/SidebarView.swift` (macOS `content` and `aroundTheList`), `Sources/WorkspaceUI/Sidebar/SidebarList.swift` (`Around`)
- Test: add to `Tests/WorkspaceUITests/SidebarViewsTests.swift` and `SidebarCardTests.swift`

**Interfaces:**
- Consumes: `\.sidebarShown`; `SidebarMetrics.mac.chipColumns(rowWidth:scale:)`, `ChipWidth`, `ListRoom` (all exist).
- Produces: `SidebarList.Around` gains `var hidden = false`. On the Mac, `Around.room` is `ListRoom(width: the sidebar's width, scale: 1)` and `hidden` is `!sidebarShown`.

The Mac's `content` reads its width with `onGeometryChange`, keeps a `ChipWidth` as the phone does, and passes `columns: SidebarMetrics.mac.chipColumns(rowWidth: chipWidth.note(width, held: held), scale: 1)` to `SidebarList`. `CardContent.chipColumns` (24) stays as the popover's.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aWiderSidebarShowsALongerCommandWhole()        // a 30-character one-word-per-line-safe command: no Allow once at 240, Allow once at 400
@Test func theChipNeverHasMoreThan32Columns()             // at 400
@Test func noChipLineIsCutAtAnyWidth()                    // widths 220...400 step 10: each drawn chip line's text width <= the chip's inner width
@Test func resizingTheSidebarHoldsTheAnswers()            // change width: Allow once disabled; 1 s after the last change: enabled
@Test func aListBackInViewIsHeldForASecond()              // sidebarShown false → true
@Test func aWidthChangeClosesThePopover()
```

- [ ] **Step 2: Run** `swift test --filter "SidebarViewsTests|SidebarCardTests"`; expect the new tests to FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the same filter plus `CardContentTests`; expect PASS.
- [ ] **Step 5: Commit** ("Wrap the Mac cards' commands to the sidebar's width")

---

### Task 9: Menu commands and focus

**Files:**
- Modify: `Apps/macOS/B4App/B4AppMac.swift`, `Sources/WorkspaceUI/Chrome/MacShell.swift`
- Test: add to `MacShellTests.swift`

**Interfaces:**
- Produces (public, in `MacShell.swift`):

```swift
public struct ChromeActions {
  public let sidebarShown: Bool, backgroundShown: Bool
  public let toggleSidebar: @MainActor () -> Void, toggleBackground: @MainActor () -> Void
}
extension FocusedValues { @Entry public var chromeActions: ChromeActions? }
```

`MacShell` sets `.focusedSceneValue(\.chromeActions, ...)`. The app adds, in `.commands`,
`CommandGroup(replacing: .sidebar)` with "Hide Sidebar" / "Show Sidebar" (⌃⌘S) and "Hide Background" /
"Show Background" (⌃⌘I), disabled while the value is nil. When a toggle hides a side that holds the
keyboard, `MacShell` moves focus to the composer, or opens nothing and leaves focus on the window when
there is none (the search is a button, not a field).

- [ ] **Step 1: Write the failing tests**

```swift
@Test func theActionsToggleThisWindowsSides()
@Test func hidingTheSidebarWithFocusInItMovesFocusToTheComposer()
```

- [ ] **Step 2: Run** `swift test --filter MacShellTests`; expect FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** again (PASS); `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'`.
- [ ] **Step 5: Commit** ("Add Show Sidebar and Show Background to the View menu")

---

### Task 10: Pictures, the real window, and the records

**Files:**
- Modify: `Tests/WorkspaceUITests/SnapshotTests.swift` (add `macWindowAtEachWidth`), `Tests/macOSSmoke/UITests/BackgroundPanelSmokeTests.swift`, `PaletteSmokeTests.swift`
- Create: `Tests/macOSSmoke/UITests/WindowChromeSmokeTests.swift`
- Create: `docs/decisions/D-NNN-mac-window-columns.md`, `docs/verification/2026-12-25-mac-window-columns.md`
- Modify: `AGENTS.md` (Layout: the `TopBar.swift` sentence, the right-panel paragraph's `InspectorState` and "minimum width" sentences, and a new sentence for `Sources/WorkspaceUI/Chrome/`), `docs/milestones.md`, `docs/screenshots/` (one light and one dark window)

- [ ] **Step 1: Snapshots.** `macWindowAtEachWidth` renders `MacShell` at 740, 900, 960, 1200 and 1800 by 760, with each wanted combination that differs at that width, light and dark, through the existing `render`. Run `B4APP_SNAPSHOT_DIR=$TMPDIR/chrome swift test --filter SnapshotTests`; read every picture; the columns reach the top edge and the search is centred over the thread in each.
- [ ] **Step 2: Smoke tests.** `WindowChromeSmokeTests.testTheTopRowAnswersARealHand`: launch at 1200 by 800; click `sidebar-toggle` (the sidebar leaves; `thread-row` not hittable), again (back); click `command-center` (palette opens; escape); open the fixture thread, click `inspector-toggle`, `thread-actions`; drag `sidebar-resize` 100 pt right (the sidebar is 340 wide); drag an empty point of the top row 80 pt (the window's origin moved 80 pt); enter full screen from the Window menu and repeat the toggles and the search click; leave it and assert the close button's frame is where it was. In `BackgroundPanelSmokeTests`: the window stays 900 wide when the panel opens and the sidebar gives way (replace the "window widens" block). In `PaletteSmokeTests`: the resting control is found in the window, not in a child panel.
- [ ] **Step 3: Run** `Scripts/test-macos-smoke.sh`; expect PASS. A step that cannot run here (UI automation needs the owner's password) is named in the verification record, not skipped silently.
- [ ] **Step 4: Run everything.** In one call, in parallel: `swift test` (with `B4APP_TEST_POSTGRES_DIR` set as AGENTS.md describes), `swift format lint --strict --recursive Sources Tests Apps Package.swift`, and `./Scripts/test-ios-layout.sh`. All pass. Then `B4APP_TIMING=1 swift test --filter StreamingTickTimingTests` to confirm a hosted transcript still ticks in time, and drag the sidebar's divider by hand with a long thread open.
- [ ] **Step 5: Write the records.** The decision in the log's style (read `D-341` first): what changed, what it amends (D-053, D-216, D-307), the spike's table, the tests. The gate record lists what was seen on a real screen and what was not. Update AGENTS.md and milestones. `Scripts/docs-index.sh --check` passes.
- [ ] **Step 6: Commit** ("Record the Mac window's columns"), then delete the scratchpad spike.
