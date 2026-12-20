## 2026-12-19: The iPhone tab strip rests while it is not in use

The iPhone 17 Pro simulator runs iOS 26.5. The layout harness draws the shipped thread pager, composer and strip over an in-memory mirror with a fake relay, and uses no account. Checks ran on the `tab-alert` screen in the dark appearance with twelve tabs. Nothing ran on a physical iPhone, and no test reads the strip's brightness: the fades were judged from recordings.

### Results

All 10 tests in `swift test --filter TabStripFocusTests` passed. All 14 layout tests in `TabStripTests`, `TabSwipeTests` and `GlassComposerTests` passed on the final code, including the new step where a tap on the thread puts the keyboard away and the strip returns.

### The fades

Recordings were made with `xcrun simctl io recordVideo` and read by frame timestamps, which the Simulator writes only when the screen changes.

- A tap on a tab brought the strip into focus and slid the glass to it. The screen then stayed still until 2.77 s after the touch, and the rest fade ran for 0.60 s: the glass under the selected tab thinned to nothing and the titles dimmed, the selected one staying the brighter.
- A tap on the transcript about half a second after a tab tap rested the strip at once. It stayed at rest for the remaining five seconds of the recording.
- Scrolling the strip brought it into focus and moved the tabs. A page swipe on the transcript brought it into focus on the tab the pager landed on.
- With the composer in focus the strip was gone. A tap on the transcript ended editing and the strip returned.

### A dropped menu tap

The first build dimmed each tab inside its label. Tapping "Close tab" within the 2.5 s after a long press then failed: the touch on the menu rested the strip, the label under the open menu was re-evaluated, the menu's items drew disabled for a frame and the tap was lost. `testStripExpandsTheSelectedTab` and `testClosingATabToTheLeftKeepsThePage` caught it, and `testNewThreadComposerIsAGlassCluster` failed in the same run. The dimming now sits outside each tab's button and a touch on a menu or sheet is ignored. All three passed in the two runs since.

### Reproduction

Build the harness with `./Scripts/test-ios-layout.sh --build-only`, install `WorkspaceLayoutHarness.app` on an iOS 26 Simulator and launch it with `LAYOUT_SCREEN=tab-alert`, `LAYOUT_NOTICE=healthy` and `LAYOUT_DARK=1`. Open a thread, leave the strip alone for 2.5 s, then touch it, the transcript and the composer in turn.
