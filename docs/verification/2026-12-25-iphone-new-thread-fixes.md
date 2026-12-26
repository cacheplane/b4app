## 2026-12-25: The iPhone's new-thread keyboard and the `/` list at large text

Checked on a Mac running macOS 26.5, in this branch's worktree, on 2026-12-25. The decision is D-363. The layout tests ran against the fixture app on this checkout's own Simulator (an iPhone 17 Pro on iOS 26.5). No iPhone, live provider or hub was involved, and neither app was launched. The Mac was shared with other work, at a load average between 20 and 180 on 10 cores.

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
- **A 667 pt phone at the largest size** was estimated in the harness with `LAYOUT_SHORTER=82`, not measured on one. D-363 says what gives way there.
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

The gate, on adc8da12:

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

### The layout tests made cheaper and firmer

CI's layout job was near its limit of 60 minutes before this branch. With main's 86 tests nine hosted runs took 47 to 58 minutes and one was cancelled at 61, and the queue's one Mac took 84 of its 90. The nine tests this branch had added took 611 s here in one run of 95 tests, 248 of them in one test. They are now three, and took 128 s together:

| Test | Seconds | In place of (seconds before) |
| --- | --- | --- |
| `testTheSlashListAtTheLargestText` | 41 | `testTheSlashListFitsAccessibilityText` (248), `testTheSlashListLeavesTheFieldAtAccessibilityText` (66), half of `testAFailedPickIsReadable` (75) |
| `testTheSlashListAtTheLargestStandardText` | 29 | `testALongValueStaysInTheSlashList` (32), `testTheSlashListKeepsItsTouchesFromTheKeyboard` (56), the other half of `testAFailedPickIsReadable` |
| `testATapOrADragDownPutsTheNewThreadsKeyboardAway` | 58 | `testATapPutsTheNewThreadsKeyboardAway` (40), `testADragDownPutsTheNewThreadsKeyboardAway` (39), `testAMenuLeavesTheNewThreadsKeyboardAsItWas` (40), `testVoiceOverCanHideTheNewThreadsKeyboard` (15) |

Unchanged tests in the same two runs, before and now: `testModelPickerSwitchesBetweenMirroredRuntimes` 40 and 40, `testALongSlashListScrollsInTheRoomOverTheField` 58 and 60, `testNewThreadComposerShowsItsChoices` 31 and 25, `testLongNamesPutTheFolderOnItsOwnLine` 29 and 26. That run was `GlassComposerTests` and `CardAnswerLayoutTests` whole, on the final tests: 36 of 36 passed in 771 s, the load falling from 120 to 24. A run just before it, the same but for one step and with the load reaching 295, also passed 36 of 36, and the three took 175 s there.

- **What went.** The first and third accessibility sizes: the list, the choices stepping aside, and at the first the failed pick. `SlashListTests` checks how the heights add up, with line heights of its own, so of the accessibility sizes only the largest is now drawn on iOS. Scrolling through every command in a thread at the largest size, a menu left with the keyboard down, and a choice made under the open list. The long value and the failed pick at the default size: both are now at the largest standard size, which has less room. Ten more commands than the room needs. A second launch in the dark, which only took pictures. Picking the last command at an accessibility size is now only that it can be hit.
- **Failing first, again.** Behaviours taken out in five scratch builds, then put back:

| Taken out | What failed |
| --- | --- |
| The tap | all three: "The empty space: the keyboard goes", and "Beside the list: the keyboard goes" in both list tests |
| The drag down | the keyboard test: "Down from the headline: the keyboard goes" |
| The choices stepping aside | the largest text: the card reached y 0, over the bar's 116 |
| A failure having the footer to itself | the largest standard text: its words 187 pt wide where 257 were needed |
| The VoiceOver action | the keyboard test: the actions read "2: " |
| Words cut inside the card | both list tests: the card's side at -133 and -143, where 29.5 was due |
| Another list starting at its top | the largest text: the first row at 132, where 189 was due |

Two checks passed at first without what they guard, and were made stricter: a drag of 40 pt down from the headline, which the tap also takes (now 100), and a new list's top after one scrolled to its end (now after one scrolled a little).
- **The VoiceOver steps** now wait for an answer with a new count, and fail when the harness finds no field.
- **Short drags.** Up or to the left on the empty space and the headline, 15 and 30 pt closed the keyboard and 45 and 60 did not, at two speeds. It is the tap's own tolerance, a thread's too, and D-363 says so. 30 pt to the right did not close it. The test holds 15 pt up and 15 pt to the left as closing it, and that 60 pt or more does nothing.
- **A hardware Return at the largest text size.** XCTest's `typeKey("\n")` reaches the field; `typeKey(.return)` does not (D-220). In a scratch run with the field's position read at every frame, a Return that submits picked "/model", the values stayed, the choices never came back meanwhile and the field never went above its place. It did go down and up once with the keyboard on screen, which leaves and returns for a hardware key in the Simulator (D-220). Nothing was changed.
- **Found and left alone.** That same test key also came as a key press before the submit, against what D-220 saw with the Simulator panel's Return, so one press picked "/model" and then its first value, and the list closed. The code is older than this branch and no real keyboard was tried. The values staying, above, was seen with that key press ignored in scratch code.
- **CI's limit** for the layout job is now 75 minutes. The queue's is unchanged.

### The final gate

On 55643738, with main at 7ede9c4e merged in. Every command passed the first time.

| Command | Result |
| --- | --- |
| `swift format lint --strict` on every tracked Swift file, `Scripts/docs-index.sh --check`, `python3 -m unittest discover -s Scripts/tests` | passed |
| `swift build --build-tests` | built |
| `WorkspaceStorageTests` and `CoordinatorTests` | 895 tests passed |
| The discovery and preview suites | 58 tests passed |
| The other Swift tests | 3087 tests passed |
| `B4APP_TIMING=1`, the parser's and the colouring's timing | 13 tests passed |
| `xcodebuild build`, schemes `B4App-macOS` and `B4App-iOS` | both succeeded |
| `./Scripts/test-ios-layout.sh`, the whole suite | 89 passed, none failed or skipped, in 27 minutes |

After that run a review led to four corrections in `GlassComposerTests`, and none in the app. With them `GlassComposerTests` passed whole, 12 of 12 in 310 s; the rest of the suite was not run again.

- The notice check tapped and dragged at the middle of the notice's frame, which goes on up under the navigation bar, so it touched the title. Aimed 12 pt over the notice's lower edge it failed: the keyboard closed. A scratch run then tapped every 4 pt up the notice. Up to 14 pt over the edge the keyboard closed and from 18 pt it stayed, and drags went the same way. SwiftUI gives the empty space the touches just outside it. D-363 says so, the app is unchanged, and the test touches the notice's upper half.
- Send is pressed again with the keyboard down, at the largest text size. That check had gone with the shorter tests.
- The short sideways drag is 15 pt, where 30 was near what the system still takes as a tap.
- Two unused constants went.

Two more scratch builds failed as they should. With "Hide keyboard" offered without the cursor: the actions read "1: Hide keyboard". With a tap on the notice closing the keyboard: "A tap on the notice: the keyboard stays". One scratch run ended before it started any test, and ran the second time.

### Not checked

- A real iPhone.
- VoiceOver by ear. "Hide keyboard" was read from the app's accessibility tree and run through it.
- An iPad. Its regular width keeps its old code path.
- The Mac app was built and not opened. Its new-thread screen draws the same views in the same order.
- VoiceOver's double tap on the footer's action while a failure has the footer to itself and the action is not drawn.
- A phone on its side. The largest iPhones then have a regular width, which has no way to close the keyboard; the others keep this screen with little empty space.
- The headline under Full Keyboard Access or Voice Control: whether its tap makes it look like something to press.
- A real hardware keyboard.
