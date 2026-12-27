## 2026-12-26: What stands over the iPhone's message field in a small room

Checked on a Mac running macOS 26.5, against the layout harness on one Simulator, an iPhone 17 Pro on iOS 26.5. No iPhone, live provider or hub was involved, and neither app was launched. A 667 pt phone is an estimate: `LAYOUT_SHORTER=82` and `LAYOUT_WIDTH=375` (D-363). A phone on its side is one too, `LAYOUT_SHORTER=280`: the Simulator did not turn.

### Before

Main at c0a19875:

- At the largest text size, with a pick from the `/` list that fails, the bar over the keyboard was offered 257 pt and took 317. The notice was offered 155 of it and could not be shorter than 215. The field went partly under the keyboard.
- On a new thread whose Mac is offline, the notice went under the navigation bar and the last choice under the keyboard (616 pt against 583).

A first version (a9547612) let the notice alone scroll. An independent review found cases it did not cover, and each was run on that version, merged with main, before anything was changed:

- **A running turn, largest size:** the field was under the keyboard before there was any error, and stayed there.
- **A pending approval, default size, keyboard up:** the notice was given no height. No error was seen at all.
- **The headline, medium accessibility size, a phone with room:** it went away though it fitted.
- **A refused start, largest size:** the reason was one cut line, half under the keyboard. The test's first form passed on this and was tightened.

### Tests

| Command | Result |
| --- | --- |
| `ErrorNoticeTests`' running turn, approval and headline cases, first version's sources merged with main | each failed, as above |
| Its refused start, offline line at the least room, and thread error cases, those sources, the final tests | the first two failed: one cut line of 50 pt, and the headline drawn where the offline line should be, with none of the line in the picture; the third passed, as it should |
| `./Scripts/test-ios-layout.sh --without-building` with `ErrorNoticeTests` and `GlassComposerTests`, a38c1623 | 21 of 21 passed |
| `./Scripts/test-swift.sh --filter 'RecoveryNoticeTests\|RecoveryCompressionTests\|RecoveryModelTests\|DetailMinimumSizeTests\|NewThread\|SlashListTests\|ComposerTests\|RequestsHeight\|AsyncQuestion'`, on 302833e0 (a38c1623 changes one Simulator test and two documents) | 154 tests in 25 suites passed |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | nothing printed |

Where there is room nothing moves: at the default size the thread's notice has the same frame before and after (y 319.5, 160 pt tall), 8 pt over the ＋.

- **Failures on the way.** The first version of the shared rule still failed the running turn: the page of a tab far from the one on screen had a least height that made the pager taller than its room. That is fixed in `ThreadPager`. The headline did not come back with the keyboard down, since main drew it there on one cut line; it now has a one-line form. The rest were the tests': two exact comparisons of frames, a drag count too small for the largest size, and the offline line's room measured from a frame that goes on under the navigation bar, which now reads the picture.
- **Not shown by a test: that opened details scroll into view.** The test opens Details once it is at the top of the room, where its text is in view on the first version's sources too. The code that scrolls to it was read, not proved.
- **Not checked.** A real iPhone, a phone 667 pt tall or on its side, an iPad, VoiceOver by ear, the time a tab switch takes, and the Mac's pictures. The full suites, the apps and the Simulator's other layout suites were left to CI; the docked cards and the pager, which those suites cover, did change.
