## 2026-12-26: The iPhone's error notice in a small room

Checked on a Mac running macOS 26.5, against the layout harness on one Simulator, an iPhone 17 Pro on iOS 26.5. No iPhone, live provider or hub was involved, and neither app was launched. A 667 pt phone is an estimate: `LAYOUT_SHORTER=82` and `LAYOUT_WIDTH=375` (D-363).

### Before

On main at c0a19875, at the largest text size, with a pick from the `/` list that fails:

- The bar over the keyboard was offered 257 pt and took 317. The notice was offered 155 of it and could not be shorter than 215: one cut line of its message, Details and Dismiss. The bottom of the message's words went from 522 pt to 539, and the field partly under the keyboard.
- On a new thread whose Mac is offline, three lines of notice went under the navigation bar, and the last choice ended at 616 pt, under a keyboard that starts at 583.

### Tests

| Command | Result |
| --- | --- |
| `./Scripts/test-ios-layout.sh --without-building -only-testing:WorkspaceLayoutTests/ErrorNoticeTests`, the four changed source files as on main | both failed: "the field stays" (539 against 522), "The choices are over the keyboard" (616 against 583) |
| The same with `GlassComposerTests`, on the change | 14 of 14 passed |
| `ErrorNoticeTests` again, with a step added that opens Details | 2 of 2 passed |
| `./Scripts/test-swift.sh --filter 'RecoveryNoticeTests\|RecoveryCompressionTests\|RecoveryModelTests\|DetailMinimumSizeTests\|NewThread\|SlashListTests\|ComposerTests'` | 95 tests in 14 suites passed |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | nothing printed |

`RecoveryNoticeTests.theNoticeGivesWayInASmallRoom` holds the rule: as tall as before in every room that holds it, exactly as tall as the room in a smaller one, with details closed and open. It needed a new parameter, so it was not seen failing on the old code; it also asserts that the old card does not fit in 44 pt.

- **Failures on the way.** With a first version of the change a draft of three lines left the notice 35 pt, less than a button, so the draft now shares the room. A version of the new-thread screen passed its test while its picture showed the notice, the draft and the choices drawn over each other. It was replaced, and the test now checks that each is clear of the next. One run failed because the test typed "/perm" in one go: the list opens on a "/" alone. It now waits for the list first. One failed on comparing two frames exactly that differ in the fourteenth decimal.
- **Not checked.** A real iPhone, a phone 667 pt tall, a phone on its side, an iPad, the text sizes between the default and the largest, and VoiceOver by ear. The full suites were left to CI. The Mac's pictures were not compared: its notice is drawn by the same code as before.
