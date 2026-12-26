## 2026-12-25: The iPhone's new-thread keyboard and the `/` list at large text

Checked on a Mac running macOS 26.5, in this branch's worktree, on 2026-12-25. The decision is D-359. The layout tests ran against the fixture app on this checkout's own Simulator (an iPhone 17 Pro on iOS 26.5). No iPhone, live provider or hub was involved, and neither app was launched. The Mac was shared with other work, at a load average between 20 and 180 on 10 cores.

### The `/` list at the accessibility sizes (9149176e, 0d779707, e795ec67, 4b2909db)

At 4b2909db:

| Command | Result |
| --- | --- |
| `swift format lint --strict` on the changed files, `Scripts/docs-index.sh --check`, `swift build` | clean, passed |
| `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --filter WorkspaceUITests` | 1691 tests passed |
| `./Scripts/test-ios-layout.sh --without-building -only-testing:WorkspaceLayoutTests/GlassComposerTests`, after `--build-only` | 13 of 13 passed |
| `xcodebuild build`, schemes `B4App-macOS` and `B4App-iOS` | both succeeded |

- **Failing first.** On main's code `testALongValueStaysInTheSlashList` and `testTheSlashListFitsAccessibilityText` failed with 29 messages: rows 44 pt tall where more than 80 were needed, a card wider than the field, words over a row's edge. `testTheSlashListLeavesTheFieldAtAccessibilityText` and `testAFailedPickIsReadable` failed on the code before the changes they check.
- **Failures on the way.** On 9149176e two uncapped runs of `WorkspaceUITests` under heavy load failed with 30 and 32 issues, and a capped one with 1 of 1687 (`ImportJourneyTests.recentsAndProjects`), all waits that ran out. Capped runs of the later commits passed whole. `testAFailedPickIsReadable` failed twice in four runs because of itself: an arrow key counts as a hardware keyboard, which lowers the one on screen. It taps instead.
- **What did not move.** Pictures at the seven standard sizes, on both screens, were the same as before but for the caret. The Mac's pictures were identical wherever the open list stopped at the same scroll offset, which varies by up to 3 px from run to run on the old code too.
- **A 667 pt phone at the largest size** was estimated in the harness with `LAYOUT_SHORTER=82`, not measured on one. D-359 says what gives way there.
- **Found and left alone.** In a thread that short, at the largest size, a failed pick also raises the thread's own error notice, which pushes the field about 30 pt down, partly under the keyboard. This branch does not touch that notice.

### The new thread's keyboard

Failing first: the five new layout tests, run on the sources of 4b2909db, each failed at the first step the change is for. Everything before that step passed there, which are the touches that must not close the keyboard.

| Test | On 4b2909db |
| --- | --- |
| `testATapPutsTheNewThreadsKeyboardAway` | "The empty space: the keyboard goes" |
| `testADragDownPutsTheNewThreadsKeyboardAway` | "Down from the headline: the keyboard goes" |
| `testAMenuLeavesTheNewThreadsKeyboardAsItWas` | "The empty space: the keyboard goes" |
| `testTheSlashListKeepsItsTouchesFromTheKeyboard` | "default: beside the list: the keyboard goes" |
| `testVoiceOverCanHideTheNewThreadsKeyboard` | the field had no actions |

The gate, on the code of this commit:

| Command | Result |
| --- | --- |
| `swift format lint --strict` on the changed Swift files | nothing printed |
| `swift build` | built |
| `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --filter WorkspaceUITests` | 1692 tests in 138 suites passed, first run |
| `./Scripts/generate-project.sh`, then `xcodebuild build` for `B4App-macOS` (`platform=macOS`) and `B4App-iOS` (`generic/platform=iOS Simulator`), `-derivedDataPath .build/AppBuilds` | both succeeded |
| `./Scripts/test-ios-layout.sh --build-only`, then `--without-building`, the whole suite | 95 passed, none failed or skipped, in 38 minutes |
| `Scripts/docs-index.sh --check` | passed |

- **The "Start in" sheet, before and after:** closed by a choice or swiped away, the keyboard comes back if it was up and stays down if it was down. The same on both.
- **The `/` list and a tap beside it:** in a thread, on the code before this change, the keyboard went, the tabs came and the list stayed. The new-thread screen now does the same.
- **Pictures** of the new-thread screen with the keyboard up are the same as before at the default size, and at the largest but for the caret. With it down the headline, field, choices and tabs are all on screen, light, dark and at the largest size.
- **One failure on the way was the tests' own.** After `tap()` on the field's element XCTest leaves the cursor before the draft ("!Hello"). It does so on the old code too, in both screens. A tap at the field's middle by position leaves it after the draft, on both. The tests tap by position.
- **One run hung** for ten minutes in a scratch test, with the app idle and the runner waiting, and was stopped. It is not counted; its cause is not known.

### Not checked

- A real iPhone.
- VoiceOver by ear. "Hide keyboard" was read from the app's accessibility tree and run through it.
- An iPad. Its regular width keeps its old code path.
- The Mac app was built and not opened. Its new-thread screen draws the same views in the same order.
