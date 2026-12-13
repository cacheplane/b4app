## 2026-12-13: the iPhone's glass composer and tabs, looked over on the Simulator

D-287's composer cluster, tab strip and tab swipes, looked at in screenshots of the iOS layout harness (`Tests/iOSLayout`, the shipped `WorkspaceRootView` over an in-memory mirror and fake relay) on this checkout's Simulator, an iPhone 17 Pro on iOS 26.5 (23F77). The states were walked by a throwaway UI test (not committed; it asserted only that each state appeared) that attached a screenshot of each; the mid-swipe states were captured with `xcrun simctl io screenshot` while that test held a drag for eight seconds. Light and dark come from the harness's `LAYOUT_DARK`, the largest text from `-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityXXXL`, Reduce Motion from the harness's `LAYOUT_REDUCE_MOTION`, and Reduce Transparency from `simctl spawn <udid> defaults write com.apple.Accessibility EnhancedBackgroundContrastEnabled -bool true` (and `ReduceTransparencyEnabled`), which the app read as on: a probe reading `accessibilityReduceTransparency` appeared. The settings were removed afterwards.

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

1. The ＋ was 58 pt, not 44: `.buttonStyle(.glass)` padded the 44 pt label, so the ＋ stood taller than the capsule beside it (bottoms aligned, its top 14 pt above the capsule's) and its left edge sat 5 pt in from the strip's. The ＋ is now a plain-style menu with `.glassEffect(.regular.interactive(), in: .circle)` on the 44 pt label (`GlassComposer.swift`; D-287's text updated, as it is not yet on `main`). Re-captured: the ＋ and capsule are one height and the ＋ lines up with the strip.
2. `ThreadPager`: only the page the pager rests on takes touches (`allowsHitTesting(id == position ?? current)`). Under Reduce Motion the other pages are held over it at opacity 0, and the live page could be one of them between a page settling and its thread being read. A review follow-up, not seen in a capture.

### Open findings

1. Glass over transcript content was not seen. The fixture's transcripts are short, so nothing sat behind the composer or strip in any capture; legibility was judged over the plain background only.
2. The long-press tab menu's lifted preview is the bare title text, drawn just above the strip with no platter. Readable, but it looks loose; a `contentShape(.contextMenuPreview, …)` or a preview would tidy it.
3. At the largest size each tab title truncates to a few letters ("Fix th…", "Layou…") because `ThreadTabStrip.titleMax` (160 pt) does not grow with Dynamic Type, and the strip scrolled to keep the hairline in view, clipping the first tab at its leading edge.

### Not verified

- A real iPhone: everything here is the Simulator.
- A quick Back flick from the content area on the first tab: XCTest's fast and default drags begin the system's Back and do not finish it, with tabs off too (D-287), so only slow drags were checked.
- Real APNs and the relay: the harness's relay is fake.
- Dark mid-swipe under Reduce Motion, and Reduce Transparency mid-swipe or with the menus open.
- VoiceOver.

### Commands

- `./Scripts/test-ios-layout.sh`, the whole suite after both fixes: 9 tests passed.
- `swift test --filter WorkspaceUITests`; `swift format lint --strict --recursive Sources Tests Apps Package.swift`; `Scripts/docs-index.sh --check`; `xcodebuild build` of `B4App-iOS` (generic iOS Simulator) and `B4App-macOS`.

Captures: `docs/screenshots/phone-glass-composer-light.png`, `phone-glass-composer-dark.png`, `phone-glass-mid-swipe.png`, `phone-glass-largest-text.png`.
