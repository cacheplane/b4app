## 2026-12-23: The iPhone list's shape

Checked on a Mac running macOS 26.5 with Xcode 26.6, in this branch's worktree. The gate ran on 2026-12-23 at 38491be9, the last commit that changes code; the commit that adds these records changes only documents. The decision is D-347. origin/main had been merged in at 71237e20. The tests ran against the fixture runtimes and a local PostgreSQL; the layout tests ran against the fixture app on this checkout's own Simulator (an iPhone on iOS 26.5). No live provider, hub or iPhone was involved.

**Nothing can be answered from the phone's list yet.** Its cards offer Open only. Nothing below says otherwise.

### The gate

| Command | Result |
| --- | --- |
| `./Scripts/docs-index.sh --check` | passed |
| `swift format lint --strict` over Sources, Apps, Package.swift and every tracked Swift file of Tests | nothing printed |
| `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --filter 'WorkspaceStorageTests\|CoordinatorTests'` | 891 tests in 116 suites passed |
| `swift test --skip 'WorkspaceStorageTests\|CoordinatorTests'`, everything else in one process | **failed twice**, each time 1 of 2981 tests, on time alone (below) |
| the same tests as CI divides them: `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 swift test --filter "$discovery"` | 57 tests in 7 suites passed |
| `swift test --skip "^(WorkspaceStorageTests\|CoordinatorTests)\.\|$discovery"` | 2931 tests in 287 suites passed |
| `B4APP_TIMING=1 swift test --filter 'ParserTimingTests\|CodeColouringTimingTests'` | 13 tests in 2 suites passed |
| `./Scripts/test-ios-layout.sh`, the whole suite | 51 tests passed, none failed or skipped |
| `./Scripts/generate-project.sh` | project written |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` | BUILD SUCCEEDED |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` | BUILD SUCCEEDED |

`$discovery` is CI's pattern from the "Test" step of `.github/workflows/ci.yml`. The test processes used one PostgreSQL cluster in `B4APP_TEST_POSTGRES_DIR`, stopped afterwards.

**The failure.** Both runs of everything else in one process ended with "Session discovery timed out" in `CodexSessionPreviewTests.noResume`. That test gives a fake Codex a real deadline, and CI keeps it and the other discovery and preview tests in a process of their own because the user interface's tests hold the main actor meanwhile. There it passed. Nothing on this branch changes the Codex adapter or its tests, and no check was loosened. So every test passed at the gate's commit, but not in one run of that process.

**Three checks corrected first (38491be9).** Each was shown to matter by breaking the code on purpose and restoring it.

- `aStopStillListedAfterTheFallbackGoesBackToRunning` read the error event as soon as the task's row was back, but the row is written before the event is published. With a delay put between the two, the old test failed as it had in an earlier run under load, and the new one passed.
- `aSetLeftOutByAnEndedAccountDoesNotHoldTheNextRead` passed without the guard it is there for. With the guard removed the old test still passed and the new one failed.
- Two comments now name D-347.

### What a throwaway app showed about `List`

Before any of this was built, a scratch app on the same Simulator answered what the design asked.

| Question | Answer |
| --- | --- |
| Is a card's shadow cut by its row? | No, with the space between two cards divided between their rows. |
| Can the hairline breathe without the list being drawn again? | Yes. Two breathing cards for 60 s were redrawn 12.8 times a second each, and no list, tile, row or card body ran again. |
| Does a card's height ease? | Not by itself: everything under it jumps. A height that is itself animated does ease. That is proven in the scratch app and not built. |
| Do changes ease? | Yes, by the system's own motion, 0.45 to 0.48 s whatever duration is given. With no animation they land at once; with one of zero length the rows still slide. |
| Does a full left swipe hide once, and cleanly? | Yes, with a destructive role on the button. Without it the card slides back in first. |
| Can the title be named and not drawn? | Yes. The bar's heading and Back's menu both say "Threads". |

### What was looked at on the Simulator

These were looked at while the list was built, before the gate's commit, in the fixture app: pictures and screen recordings of light and dark, both arrangements, the largest ordinary and the largest accessibility text sizes, and the list in a 290 pt and a 240 pt column. The pictures are not in the repository.

- The tiles, cards and rows share their edges as in the approved mockup. Nothing overlapped at any text size looked at.
- A card that arrived lapped, held and then breathed.
- The hairline's drawing was counted once a second by a temporary log. A waiting card was drawn 12 to 13 times a second, and not at all while a thread covered the list, after Home, under Notification Centre or while scrolled away; it went on when the list came back.
- Under Reduce Motion, set for the fixture app's own views, a filter, a swipe's Hide and an arrival each landed in one frame. Before a fix, that Hide had slid the rows for 0.4 s.

### Not checked

- **The owner's phone.** Nothing was run on a real device.
- **VoiceOver by ear.** The tests read the accessibility tree. Whether VoiceOver offers both "Hide card" and the swipe's "Hide" on one card is not known.
- **An iPad, real or simulated.** The two-column layout, with its held failed card and its selected row's place, rests on tests of the shared code and on the iPhone's app in narrow frames.
- **The system's own Reduce Motion switch.** No system setting was changed, so what `List` itself does with the switch on was not seen.
- **Hide from a card's hold menu under Reduce Motion.**
- **A wait after a full swipe.** The card stays off the side for about 0.8 s before the list closes over it, and the wait is before the app's own code is called. It was seen only under the test runner, so whether a finger meets it is not known.
- **Count labels in a 240 pt column at large text.** "Need you" is cut there from the first size above the default, and at the largest ordinary size and above all three labels are. At 290 pt, the width an iPad's column opens at, all three were whole at the largest ordinary size.
- **The deletion of the old list was not compared picture by picture, before and after.** That it changed nothing drawn rests on the tests and on three pictures looked at.
- The macOS smoke suite was not run here, and neither app was launched.
