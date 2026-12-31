## 2026-12-31: A finger on a background task's menu is no longer dropped

The Background page's tiles had the kind of menu that dropped a finger on the iPhone's tabs ([the tab's record](2026-12-31-tab-menu-on-uikit.md)). Decision: [D-430](../decisions/D-430-a-task-tiles-menu-is-uikits-too.md). One Mac, iPhone 17 Pro Simulator, iOS 26.5.

### Touches

| | SwiftUI's menu | UIKit's menu |
|---|---|---|
| Hold a running tile, slide to "Stop", let go there | 0 of 3 taken | 3 of 3 |
| Hold an ended tile, slide to "Copy Command" | 0 of 3 taken | 3 of 3 |
| Open a running tile's menu, lift, then hold "Stop" for 2.5 s | 3 of 3 taken | 3 of 3 |
| The same on an ended tile, "Copy Command" | 3 of 3 taken | 3 of 3 |

`BackgroundPageTests.testSlidingToATilesMenuItemTakesIt` keeps the first row.

### The same as before

- **Look.** The page at rest and after a menu closes is the same pixel for pixel round the ended tile. The ended tile with its menu open differs from the old menu's by at most 2 levels of 255, shadow included; it was compared in light only.
- **Movement.** In recordings read frame by frame, the ended tile's words are never fainter than with the old menu as it opens and closes, so nothing blinks.
- **Presses.** 0.1 s and 0.3 s open no menu, 0.4 s and longer do. A long press on the tile's round Stop opens the menu and stops nothing; a tap on it stops the task. A press that turns into a drag opens no menu.
- **A task that ends under its open menu.** Its tile moves to "Ended", the menu keeps its three items, "Stop" then does nothing, and the tile's next menu opens as usual, on both menus.
- **A tap just after a menu.** The round Stop tapped 0.3, 0.5, 0.7 and 0.9 s after the tap that closes the menu stops the task, on both menus. An earlier version of the new one lost the first three, which a review of the code found.
- **VoiceOver's actions.** Read from the app's accessibility elements: "Copy URL" and "Stop" on a running tile with a link, "Stop" on one without, none on the ended one, on both menus.

### The final code

`BackgroundPageTests`, `TabStripTests` and `TabSwipeTests`: 43 of 43 passed. On the Mac, the background task, tab, tab strip and `GlyphTests` suites: 315 tests passed. The table's twelve runs of UIKit's menu were made before two later changes (no outline for the lifted tile, and opacity 0.001); the slide to "Stop" and the pictures and recordings were run again after them.

**Not checked:** a physical iPhone, a pointer or the wide layout on an iPad, and VoiceOver by hand.
