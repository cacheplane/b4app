## 2026-12-31: A finger on a tab's menu is no longer dropped

`TabStripTests.testATabsMenuKeepsATouchAsTheStripWouldRest` failed here, with and without other changes: it holds a tab, presses "Close tab" for 2.5 s, and the menu stays. It was no fault of the test. Decision: [D-429](../decisions/D-429-a-tabs-menu-is-uikits.md). One Mac, iPhone 17 Pro Simulator, iOS 26.5.

### What dropped the touch

Touches were played at exact times and UIKit's calls traced, with code that was taken out again. SwiftUI updated the open menu about 1.0 s after it took the finger, about 1.75 s after the press began, in 10 of 10 presses of a bare SwiftUI app, whatever the menu was on. UIKit then put a new menu in the old one's place and cancelled the finger.

| On the old menu | Result |
|---|---|
| The test above, on a quiet Mac | 15 of 15 failed |
| A 0.1 s tap that was down at the update | 4 of 4 lost |
| The same tap, lifted before the update or as it came | 4 of 4 taken |
| A slide from the tab to "Close tab" on the first menu after a launch (`testSlidingToATabsMenuItemTakesIt`, new) | 3 of 3 failed |
| With only the update blocked | 5 of 5 taken; with it back, 3 of 3 lost |

A slide on a second menu in the same launch was taken in both tries, which is not explained. The thread list's rows, whose menu is SwiftUI's in a `List`, kept the touch 3 of 3 times. A menu made with UIKit alone was never updated.

### The new menu

`TabStripTests` and `TabSwipeTests` passed, 15 of 15, on the final code. The two touch tests passed 10 of 10 each, one after the other. `GlyphTests`, `ThreadTabsTests` and `TabStripFocusTests` passed on the Mac (52 tests).

**Look.** Pictures of the open menu, on a resting tab and on the current one, in light and dark, differ from the old menu's by at most 2 levels of 255. After it closes the strip now stays bright until its 2.5 s have run again; the old one began to dim within a second.

**Movement**, in recordings read frame by frame beside the old menu's. Three faults were found this way and fixed: the title was blank for some frames as the menu opened, as a press turned into a scroll and as a short press opened the tab; and it jumped to its resting grey when the strip dimmed before UIKit had put it back. Pictures alone had shown none of them.

**Presses.** 0.2 s and 0.3 s open the tab and 0.4 s the menu, as before. With a finger resting on the thread UIKit offers no menu (0 of 6). A press on the same tab while its menu still closes is taken (3 of 3), and the first menu's end leaves the second's picture alone. The title shows double for about half a second then, as it does with the old menu.

**Not checked:** a physical iPhone, a pointer's click on an iPad at a compact width, VoiceOver by hand, and the Background page's task tiles, which have a SwiftUI menu of the same kind.
