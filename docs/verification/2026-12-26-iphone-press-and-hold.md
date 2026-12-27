## 2026-12-26: Press and hold on the iPhone's thread list

Checked on a Mac running macOS 26.5 with Xcode 26.6, in this branch's checkout, with origin/main (86462bfc) merged in. The layout suites ran on fc5d131b; the unit suites and the app builds ran on 6c9e66c4, from which fc5d131b differs only in one layout test's timing. The commit that added this record changed only documents. The unit tests ran against fixtures, and the layout tests against the fixture app on an iPhone 17 Pro Simulator, iOS 26.5. The plan is `docs/superpowers/plans/2026-12-26-iphone-press-and-hold.md`.

**No row has been held on the owner's own phone, and no real approval answered from its menu.** Nothing below stands in for that.

### The gate

| Command | Result |
| --- | --- |
| `./Scripts/docs-index.sh --check` | passed, with this change's decision file left out: it had no number yet |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | nothing printed |
| `./Scripts/test-swift.sh --filter` with the 17 suites this change touches or leans on (the phone's list and cards, the menus, the popover, the briefs, the mirror's reads and relay) | 431 tests passed |
| `./Scripts/test-ios-layout.sh`, `RowPreviewLayoutTests`, `ThreadListLayoutTests` and `CardAnswerLayoutTests` | 54 tests passed, none failed or skipped |
| `./Scripts/generate-project.sh` | project written |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` | BUILD SUCCEEDED |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` | BUILD SUCCEEDED |

CI runs the full suites; only the suites of this change were run here.

An earlier run of the three layout suites, on 6c9e66c4, passed 51, skipped one and failed two: `testAListIsInFrontWheneverItShowsAfterALaunchIntoAThread` and `testAListUnderAThreadOpenedAtLaunchRests`. Their recordings show touches that the tests do not make: the list brought to the front before the test's own Back in one, a scroll, another tab and the "…" menu in the other. Where they came from is not known. The app's code did not change before the run that passed.

### What the tests hold

- A second hold of the same row says and answers what is asked by then (`testASecondHoldSaysAndAnswersWhatIsAskedNow`). It failed first: the row's thread had been renamed and the preview still gave the old title, because the system keeps a closed preview's state. Fixed in the preview.
- A menu left open while its request changes answers nothing, whether the thread asks for another command or gives the same request another reason; nor while a thread is opened over it; nor within the second after another card comes. The last is judged by the times the fixture app writes down, and is skipped, by name, if no finger lifts within that second. Earlier forms of it failed once and were skipped twice, the finger having lifted too late each time.
- A closed menu's thread is no longer read (`testClosingTheMenuEndsItsReads`).
- With the check of the preview's ask and the checks made at the press taken out on purpose, both unit tests that hold them fail.

### What was looked at

Pictures from the Simulator, light and dark: a preview over a row near the top, the middle and the bottom of the list, for an approval, a question, a failed, a working, a finished and a quiet thread; at the largest text size; on its side; and in a 240 pt column.

- **Dark.** The fill is #0D0D0D over a dimmed list of #1A1A1F, and the hairline is drawn #343434. It follows all four corners at the three heights and on its side.
- **Light** is as it was before the line: the preview is the same picture to the pixel, and the menu opens on the same side.

### What was not checked

- A hold and a real answer on the owner's own phone.
- VoiceOver by ear. The row's label and its actions are tested, not listened to.
- An iPad by hand. Its preview has no hairline, since its corners were not measured, and two windows, one with the list covered, were not tried.
- An iOS other than 26.5. The hairline follows the corners this version gives a preview.
- The Mac app was built, not run. Its one change, when "No messages yet" is said, is held by `PopoverContentTests`.
