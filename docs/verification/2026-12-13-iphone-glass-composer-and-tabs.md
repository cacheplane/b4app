## 2026-12-13: the iPhone's glass composer and tabs, looked over on the Simulator

D-288's composer cluster, tab strip and tab swipes, looked at in screenshots of the iOS layout harness (`Tests/iOSLayout`, the shipped `WorkspaceRootView` over an in-memory mirror and fake relay) on this checkout's Simulator, an iPhone 17 Pro on iOS 26.5 (23F77). The states were walked by a throwaway UI test (not committed; it asserted only that each state appeared) that attached a screenshot of each; the mid-swipe states were captured with `xcrun simctl io screenshot` while that test held a drag for eight seconds. Light and dark come from the harness's `LAYOUT_DARK`, the largest text from `-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityXXXL`, Reduce Motion from the harness's `LAYOUT_REDUCE_MOTION`, and Reduce Transparency from `simctl spawn <udid> defaults write com.apple.Accessibility EnhancedBackgroundContrastEnabled -bool true` (and `ReduceTransparencyEnabled`), which the app read as on: a probe reading `accessibilityReduceTransparency` appeared. The settings were removed afterwards.

### What was seen

| State | Light | Dark |
| --- | --- | --- |
| Composer at rest with the strip | Pass after the fix below. The placeholder "Message Codex" and the strip's muted titles read clearly on the glass; the disabled Send circle is a pale grey | Pass. Placeholder and titles legible; the glass edges are visible as a faint rim |
| ＋ menu | Pass. Model, Permissions (each with its value) and the fixed "No folder" grow from the ＋ over the composer | Pass |
| Strip with the hairline | Pass. On the middle tab the 1 pt hairline sits between "Fix the login bug" and "Layout thread 03", faint but visible | Pass, fainter still |
| Long-press tab menu | Pass. Open, Close tab and Close other tabs | Pass; the lifted preview is the tab's title alone, drawn above the strip without a platter (finding 2) |
| New thread with the strip | Pass. All three tabs, no hairline; the third scrolls off the strip's end | Pass |
| A draft (keyboard up, strip hidden) | Pass. Send is the ink circle | Pass. Send is the ink circle (light in dark) with a dark arrow, clear against the glass |
| Mid-swipe (held drag) | Pass. Thread 02's transcript slides left as thread 03's comes in; the title, header, composer and strip stay | Pass |
| Mid-swipe under Reduce Motion | Pass (light only). The pages stay put and cross-fade: both transcripts show, superimposed, partway | Not captured |
| Largest accessibility size | Pass with finding 3. The ＋ and capsule grow (1.5 times cap), nothing overlaps or clips outside the cluster; the placeholder truncates to "Message…" | The same |
| Reduce Transparency | Pass. The glass turns an opaque light grey; text legible | Pass. Opaque dark glass, much as before |

The strip is quiet in every capture: titles in the muted colour, no counts, badges or close buttons. The fixture's threads are all quiet, which `ThreadMark` draws as nothing, so the state mark in a tab was not seen in any other state.

### Fixed here

1. The ＋ was 58 pt, not 44: `.buttonStyle(.glass)` padded the 44 pt label, so the ＋ stood taller than the capsule beside it (bottoms aligned, its top 14 pt above the capsule's) and its left edge sat 5 pt in from the strip's. The ＋ is now a plain-style menu with `.glassEffect(.regular.interactive(), in: .circle)` on the 44 pt label (`GlassComposer.swift`; D-288's text updated, as it is not yet on `main`). Re-captured: the ＋ and capsule are one height and the ＋ lines up with the strip.
2. `ThreadPager`: one page takes touches, the one the pager rests on, or the current tab's when the pager's position is not (or no longer) a tab (`allowsHitTesting(id == resting)`); a closed or deleted tab that the pager rested on moves it back to the current tab without a slide. Under Reduce Motion the other pages are held over it at opacity 0, and the live page could be one of them between a page settling and its thread being read. A review follow-up, not seen in a capture.

### After the final review

The harness's "tabs" fixture now gives thread 03 a long transcript (24 paragraphs). Captured with the composer and strip over scrolled text, light and dark (`LAYOUT_DARK`), by a throwaway UI test attaching a screenshot after a short drag up the transcript:

- Light: the placeholder "Message Codex", the ＋ and the strip's titles ("Fix the login bug", "Layout thread 02") stay readable. The glass refracts the text behind it: lines of the transcript show through the capsule and the strip mirrored and smeared, in a grey close to the muted titles, so the titles read but compete with it.
- Dark: the same; the refracted text is fainter, and the muted titles read a little better than in light.
- No token change was made: the titles' contrast against the glass is the system's lensing, and a stronger title colour would break the strip's muted rule in the design. Left open (below).

The other two were worked on. At the largest size the strip's text stops at `accessibility1` (about where the cluster stops at 1.5 times), `titleMax` grows with Dynamic Type (`@ScaledMetric`), the track's ends grow with it and clip to the capsule, and the strip scrolls a trailing hairline to its end: in the capture the titles are whole ("Layout thread 02"), and `TabStripTests.testStripAtTheLargestText` checks that a tab is over 150 pt wide, inside the strip, and can be tapped. Two tabs at that size are wider than the strip, so with the hairline at the end the first tab is scrolled partly under the strip's leading end ("x the login bug"); that is the track's scroll position, and a scroll shows it whole. The long-press tab now has `contentShape(.contextMenuPreview, Capsule())` and side padding, but in the suite's capture of the open menu the lifted tab still reads as its bare title; a pill platter was not seen.

### After the pull request opened

Three changes, the first two from findings on the pull request and the third from open finding 3.

- **The fade under the glass (open finding 1, fixed).** The cause: the composer and strip are the pager's bottom bar, so the system's soft scroll edge belongs to the pager's sideways scroll view and never reaches the transcript's own. Two system routes were tried and seen not to draw an edge: a clear bottom bar of the same height on each page's transcript, and that with `scrollEdgeEffectStyle(.soft, for: .bottom)`. The fix is `BarScrim` (`Sources/WorkspaceUI/ThreadsView.swift`), drawn behind the bar: a thin material and the page's colour, fading in from 28 pt above the bar and running to the bottom of the screen. In `phone-glass-long-light.png` and `phone-glass-long-dark.png` the transcript fades out as it reaches the composer, and the placeholder, the ＋ and the strip's title sit on a plain ground with nothing legible behind them. The cost, as seen: the glass shows little of the transcript through it now, less than the system's own edge would. `TabStripTests.testGlassOverALongTranscript` takes both captures and checks that the composer does not move when the transcript scrolls and that the strip's tab can be tapped over it.
- **A closed tab stays closed.** Closing a tab whose thread still needed the owner, or Close other tabs, was undone by the next sync. `ThreadTabs` keeps the closed ids until the thread stops needing the owner (`ThreadTabsTests.aClosedTabThatStillNeedsTheOwnerStaysClosed`, `closeOthersKeepsTheOthersClosedAndOpeningBringsOneBack`, `ThreadTabsModelTests.closingTabsThatNeedTheOwnerKeepsThemClosed`). Not seen on screen.
- **The strip at the largest text (open finding 3, eased).** The strip capped its text at `accessibility1` inside its own body, so its two scaled measurements (`titleMax`, the width a title truncates at, and `endInset`, the track's room at each end) read the system's size and grew to about three times while the text stopped: a title never truncated, and the ends took room from the tabs. The cap is now set above the strip (`ThreadTabStrip` wraps `CappedTabStrip`), so both follow the capped size. An end of the track with tabs scrolled under it now fades over 32 pt (a mask from the track's scroll geometry), so a tab cut by an end reads as scrolled, not clipped. Seen in `TabStripTests.testStripAtTheLargestText`'s two captures: with the hairline last, "Fix the login bug" fades out under the leading end and "Layout thread 02" is whole; with the hairline between them the trailing end fades; at the default size both tabs fit and nothing fades. The two fixture titles are shorter than the capped `titleMax`, so a truncated title at that size was not seen.

### Open findings

1. Fixed after the pull request opened (above). As first recorded: over a scrolled transcript the glass's refraction of the text behind the composer and strip sits in a grey near the strip's muted titles; they read, but less easily than over the plain background (light more than dark). Not fixed: no small token change does it.
2. The long-press tab's lifted preview: the capsule preview shape is set, but no pill platter was seen in a capture (above).
3. Eased after the pull request opened (above): the end fades. As first recorded: at the largest size two tabs are wider than the strip, so one of them is always partly scrolled under an end of the strip. That still holds for two long titles.

### Not verified

- A real iPhone: everything here is the Simulator.
- A quick Back flick from the content area on the first tab: XCTest's fast and default drags begin the system's Back and do not finish it, with tabs off too (D-288), so only slow drags were checked.
- Real APNs and the relay: the harness's relay is fake.
- Dark mid-swipe under Reduce Motion, and Reduce Transparency mid-swipe or with the menus open.
- VoiceOver. The strip's tabs now carry the hint "Switches to this tab" and the actions "Close tab" and "Close other tabs"; they were not heard.
- The ＋'s press feedback (the interactive glass's response to a touch).
- The live page's own scrolling and links after a swipe settles: the tests check the title, the transcript text being on screen and further swipes, not a scroll or a link tap on the page that settled.
- Streaming through a real relay with neighbours shown: that a neighbour's read leaves the watch on the open thread is unit-tested at the transport level only (`MirrorTransportTests.aPeekReadKeepsTheWatchAndTheOverlayOnTheOpenThread`, `NeighbourDetailsTests`).

### Commands

- `./Scripts/test-ios-layout.sh`, the whole suite after both fixes: 9 tests passed.
- After the final review's fixes: `./Scripts/test-ios-layout.sh`, the whole suite: 12 tests passed (adding `TabStripTests.testClosingATabToTheLeftKeepsThePage`, `TabStripTests.testStripAtTheLargestText` and `TabSwipeTests.testEdgeAndCapsuleSwipesRight`); `swift test --filter` `WorkspaceUITests` (989), `WorkspaceMirrorTests` (254) and `WorkspaceProtocolTests` (123) passed.
- `swift test --filter WorkspaceUITests`; `swift format lint --strict --recursive Sources Tests Apps Package.swift`; `Scripts/docs-index.sh --check`; `xcodebuild build` of `B4App-iOS` (generic iOS Simulator) and `B4App-macOS`.

Captures: `docs/screenshots/phone-glass-composer-light.png`, `phone-glass-composer-dark.png`, `phone-glass-mid-swipe.png`, `phone-glass-largest-text.png`, `phone-glass-long-light.png`, `phone-glass-long-dark.png`.
