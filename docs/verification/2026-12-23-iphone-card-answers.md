## 2026-12-23: Answering from the iPhone's cards

Checked on a Mac running macOS 26.5 with Xcode 26.6, in this branch's worktree. The gate ran on 2026-12-23 on the code of 7693aeff, the merge of origin/main (f5e6622d, pull requests 402 and 404) into the branch; it was also that merge's first build. The commit that added this record changed only documents; "After the gate" below has what changed since and what was run again. The decision is D-350. The tests ran against the fixture runtimes and a local PostgreSQL; the layout tests ran against the fixture app on this checkout's own Simulator (an iPhone on iOS 26.5), where a fake Mac answers. No live provider, hub or iPhone was involved.

**No real approval has been answered from the owner's phone.** The design asks for one, and nothing below stands in for it.

### The gate

| Command | Result |
| --- | --- |
| `./Scripts/docs-index.sh --check` | passed |
| `swift format lint --strict` over the 752 tracked Swift files of Sources, Tests, Apps and Package.swift | nothing printed |
| `shellcheck Scripts/test-ios-layout.sh` (0.11.0) | nothing printed |
| `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'` | 68 tests passed |
| `swift build` | Build complete |
| `swift test --filter 'AccountRegistryTests/aLedgerIsCreatedOnlyWhenMissing'`, which starts the tests' PostgreSQL | 1 test passed |
| `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --skip-build --filter '^(WorkspaceStorageTests\|CoordinatorTests)\.' --skip "$discovery"` | 885 tests in 114 suites passed |
| `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 swift test --skip-build --filter "$discovery"` | 57 tests in 7 suites passed |
| `swift test --skip-build --skip "^(WorkspaceStorageTests\|CoordinatorTests)\.\|$discovery"` | 3008 tests in 289 suites passed |
| `B4APP_TIMING=1 swift test --skip-build --filter 'ParserTimingTests\|CodeColouringTimingTests'` | 13 tests in 2 suites passed |
| `./Scripts/test-ios-layout.sh`, the whole suite, built with `--build-only` and run with `--without-building` | 75 tests passed, none failed or skipped, in 19 minutes |
| `./Scripts/generate-project.sh` | project written |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` | BUILD SUCCEEDED |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` | BUILD SUCCEEDED |

`$discovery` is CI's pattern from the "Test" step of `.github/workflows/ci.yml`, whose filters and variables these are. The suites that need a variable (live runtimes, captures, and timing outside its own process) skipped themselves, as in CI. Nothing failed on the first run, on a Mac that other sessions kept very busy (load averages of 60 to 560).

The macOS app build and the first batch of Swift tests ran at the same time; the layout suite ran alone. It names a test it could not judge as skipped, and named none.

### After the gate

A final review of the branch found one fault that mattered and five small things. Commit b9df1c4a fixes them.

- **The fault:** after the first of several Agent Protocol prompts was answered, the card stayed on it with "Waiting for your Mac…", while the agent waited for the owner. The next prompt now comes up. Ten unit tests cover it; five of them failed on the old code.
- **The relay** gave a new subscriber the previous link's Macs until the hub spoke, and did not replay an empty presence. Both have a test that failed first.
- **Layout tests:** the checks of the answers' hold allow for a loaded Mac, and `testAGrowthGivenUpHoldsNothing` now gives a card's growth up in the frame in which it is owed, not after a fixed sleep. With the release taken out of the app on purpose it fails.
- The rule that the owner's own change ends the still time after Back has a unit test, which fails without the rule, and one comment was corrected.

The whole layout suite, run on b9df1c4a, then failed in 1 of its 75 tests: `ThreadListLayoutTests.testAPromptLeavesWithItsThread` posts a notification of the fixture app that the commit had removed as unused. Commit 45fb4f64 puts it back and changes nothing else; that test then passed by name, and the whole suite was run again.

Run again. The Swift tests, the app builds and the repeated layout tests ran on the files of b9df1c4a just before it was committed; the last whole layout suite ran on 45fb4f64.

| Command | Result |
| --- | --- |
| `./Scripts/docs-index.sh --check` | passed |
| `swift format lint --strict` over the changed Swift files | nothing printed |
| `swift build` | Build complete |
| The Swift tests, split as above | 1, 885, 57, 3021 and 13 tests passed |
| The seven changed layout tests, ten times each | 70 of 70 passed |
| `./Scripts/test-ios-layout.sh`, the whole suite | 75 tests passed on 45fb4f64, none failed or skipped |
| `./Scripts/generate-project.sh`, then both `xcodebuild build` commands | BUILD SUCCEEDED twice |

The two-prompt case was tested in the shared code and not on the Simulator: no layout screen has an Agent Protocol thread with cards. The other rows of the first table were not run again.

### What was looked at on the Simulator

In the fixture app while the parts were built, so before the gate's commit. The pictures and frame sheets are not in the repository.

- **The card,** light, dark and by project, and at the largest accessibility text size: the ask, the command whole on one line, its directory, and two equal buttons; at the largest size the command is cut and the card offers Review over Deny. Two columns were seen only as the iPhone in landscape with a wide window forced, where the command took two whole lines and the buttons stood one above the other.
- **A pressed answer,** light and dark: both buttons dim, "Waiting for your Mac…" under them, and a spinner in the pressed one. The spinner was at first blue and nearly invisible in light. It now has its label's colour and is still faint.
- **Turning the phone,** by recordings read frame by frame, at a large text size where the command is two lines upright and one on its side. No line was cut beside a live Allow once. Turning onto its side the two lines stay until the hold is over, then become one. This was done with temporary hooks: **no automatic test turns the phone with cards on screen.**
- **A card on its way off the screen in a turn** still looks live. Presses of its accessibility action during the hold reached nothing, before the fix for it as well as after, so the fault itself was not reproduced on the Simulator; a unit test shows it.
- **A card growing and shrinking,** light, dark and under Reduce Motion (set for the fixture app's own views): a brief arriving, a refusal, an answer going out, a card leaving. The card opens from its lower edge and what is under it moves with it; nothing is drawn past its shape. Under Reduce Motion each change is one frame. As an answered card leaves, the `List`'s own motion slides the others over it and two titles cross for a moment.
- **Answers and movement.** With the main thread held up on purpose, buttons went live while cards still moved. That was fixed, and the layout tests now check on every attempt that no card moves under a live answer.
- **After Back,** a card that had grown under the thread was already at its height.

The cards were also drawn on the Mac at the phone's sizes, 390 and 240 pt wide, light and dark, and agree with the approved mockup. The Mac's own cards and popovers were compared pixel by pixel before and after that change to the shared card, and did not differ.

### Not checked

- **A real approval relayed from the owner's phone.** Nothing was run on a real device.
- **VoiceOver by ear.** The tests read what a card speaks and its actions.
- **An iPad by hand,** or on a Simulator.
- **The system's own Reduce Motion switch.** No system setting was changed.
- **The macOS recovery smoke tests,** which CI runs with the app builds. Neither app was launched.
- A second turn of the phone within a second of the first, which can still draw a line too long for its card for a few frames, with the answers off.
- That the app itself tells the cards of a refused link: only the shared code's side has a test.
