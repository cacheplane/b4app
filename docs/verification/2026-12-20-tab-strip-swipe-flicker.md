## 2026-12-20: A swipe between tabs no longer dims the strip first

The iPhone 17 Pro simulator runs iOS 26.5. The layout harness ran the `tab-alert` screen in the dark appearance with twelve tabs, over an in-memory mirror with a fake relay. Nothing ran on a physical iPhone, and no test reads the strip's brightness: the strip was judged from recordings made with `xcrun simctl io recordVideo`, read by frame timestamps and at five frames a second.

### Before

A touch off the strip rested it the moment the finger came down. A swipe between tabs on the transcript therefore dimmed a strip that was in focus, and the landing brought it back about a second later.

### Results

All 13 tests in `swift test --filter TabStripFocusTests` passed, four of them new for `OffStripTouch`. All 14 layout tests in `TabStripTests`, `TabSwipeTests` and `GlassComposerTests` passed.

- A tab tap, then a 0.8 s swipe on the transcript to the next tab about half a second later: the strip stayed in focus, glass under the selected tab, through every frame of the drag, and the glass slid to the new tab on landing. It rested 2.5 s later.
- The same swipe back with the strip at rest: it stayed at rest through the drag and came into focus on the tab the pager landed on.
- A tab tap, then a drag up the transcript about half a second later: the strip was at rest about a second after the tap and stayed there for the three seconds the recording ran on.
- A drag up the transcript begun before a swipe's landing had been read rested nothing: the landing came after it and the strip rested 2.5 s later. A landing always brings the strip into focus.
- A tab tap, then a tap on the transcript about half a second later: the strip was at rest within a second of the tab tap, now from the finger's lift, and stayed there for the three seconds the recording ran on.

The earlier checks of the fades are in [the first record](2026-12-19-iphone-tab-strip-rests.md).
