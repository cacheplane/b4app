## 2026-12-21: The Mac sidebar's brief and answering cards

Checked on 2026-12-21 on a Mac running macOS 26.5, in the worktree for branch `blove/sidebar-brief`, at 9ec33d93, the last code commit (91e3481b, c8d863f5, cc7da342, 0a1cce28, 9bf860f4, 97b4df66, 9ad9575a and 9ec33d93); the commit that adds these records adds the capture test and changes no product code. The decision is D-342. The tests ran against the fixture runtimes and a local PostgreSQL under `.build/postgres`; no live provider, hub or iPhone was involved.

### The gate

| Command | Result |
| --- | --- |
| `./Scripts/generate-project.sh` | Created `B4App.xcodeproj`. |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` | `BUILD SUCCEEDED`. One warning is new on this branch: `WorkspaceModel.swift:536`, "'internal(set)' modifier is redundant for an internal property", on `briefs` (c8d863f5); it is open (below). The others are in files this branch did not touch (unused `try?` results, the deprecated `+` on `Text`, `posix_spawn_file_actions_addchdir_np`, AppIntents metadata extraction skipped). |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` | `BUILD SUCCEEDED`. Three warnings: the deprecated `+` on `Text` in `PaletteView.swift` and `SlashCommands.swift`, and the same `internal(set)` warning in `WorkspaceModel.swift:536`. |
| `git ls-files -z 'Sources/*.swift' 'Tests/*.swift' 'Apps/*.swift' Package.swift \| xargs -0 swift format lint --strict` | Exit 0, no output. |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | Exit 1, six findings, all in `Tests/macOSSmoke/Harness/SmokeScript.swift`, the untracked scratch aid that drove the running app (below), which is not part of the branch. |
| `swift test`, process 1: `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --skip-build --filter '^(WorkspaceStorageTests\|CoordinatorTests)\.' --skip "$discovery"` | 871 tests in 113 suites passed, 130.0 s. |
| `swift test`, process 2: `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 swift test --skip-build --filter "$discovery"` | 57 tests in 7 suites passed, 25.2 s. |
| `swift test`, process 3: `swift test --skip-build --skip "^(WorkspaceStorageTests\|CoordinatorTests)\.\|$discovery"` | 2784 tests in 281 suites passed, 53.9 s. |
| `./Scripts/test-ios-layout.sh` | First run: 36 passed, 1 failed, 0 skipped, on this checkout's own Simulator ("B4App Layout 3801357315", iPhone 17 Pro, iOS 26.5). The failure was `GlassComposerTests.testNewThreadComposerIsAGlassCluster`: "Failed to determine hittability of "composer-plus" Button: Activation point invalid and no suggested hit points based on element frame". Re-run once by name (`./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/GlassComposerTests/testNewThreadComposerIsAGlassCluster`): 1 passed. Nothing under `Tests/iOSLayout` or in the iPhone's composer changed on this branch, so it is taken as a flaky run; it is recorded as such, not as a pass of the first run. |
| `Scripts/docs-index.sh --check` | Passed with these records in the tree. |
| The Mac smoke suite (`./Scripts/test-macos-smoke.sh`) | Not run: UI automation needs an administrator's authentication, the owner's to give. Its targets built (`xcodebuild build-for-testing`, for the look below). CI's "macOS recovery smoke tests" job is its run. |

`$discovery` is CI's pattern from the "Test" step of `.github/workflows/ci.yml`. The processes ran one after another, after `swift build --build-tests`, against one PostgreSQL cluster that `B4APP_TEST_POSTGRES_DIR` kept running (started by `swift test --skip-build --filter 'AccountRegistryTests/aLedgerIsCreatedOnlyWhenMissing'`, stopped afterwards). CI's fourth line (`B4APP_TIMING=1`) was not run.

### The captures

`ListSnapshotTests.theMacSidebarsCardsShowTheirAsks` (in `Tests/WorkspaceUITests/SnapshotTests.swift`, beside `theMacSidebarShowsItsShape`) draws one 240 pt column of six cards, each given its content and a fixed `CalloutEdgeFrame` (the first at the hold, the others at rest), with 6 pt between cards. The test also checks the chip rule's line counts for its commands (`npm run build` 1, `swift test --filter Sidebar` 2, the long one more than 2). The files are `docs/screenshots/sidebar-cards-light.png` and `-dark.png` (`B4APP_SNAPSHOT_DIR=<dir> swift test --filter theMacSidebarsCardsShowTheirAsks`). I looked at both at full size. What I saw, in both appearances:

- *Build the release:* "Wants to run a command.", the chip `npm run build` on one line, "in /Users/brian/repos/b4app", Allow once and Deny. Its edge is visibly stronger than the others'.
- *Lint what still says TO…* (the title cut on one line, as designed): a three-line reason, uncut; the long command in a two-line chip whose second line ends in "…"; the directory cut at its head ("in …os/b4app/Sources/WorkspaceUI"); Review and Deny.
- *Tidy the sidebar card:* "Wants to change Sources/WorkspaceUI/Sidebar/SidebarCard.swift" on three lines, uncut; Review and Deny.
- *Plan the schema mig…:* the question on two lines, uncut; "Keep it" and "Drop it" as secondary capsules.
- *Run the sidebar tests:* the chip on two lines ("swift test --" / "filter Sidebar": the text breaks after the hyphens, not where the greedy rule would, but in two lines as the rule says), the directory, "and 2 more", Allow once and Deny, then "This request was already answered." on one line under them.
- *Rebuild the mirror in…:* "The turn failed." and Open.
- The chip's fill is distinct from the card's in both: light grey on white in light, near-black on the raised grey in dark. Deny and the choices are a light grey fill in light and a lighter fill than the card in dark. No red or other danger colour anywhere. Nothing is cut, overlapping or invisible.

A throwaway probe (not committed) measured the chip unbounded for eight commands: every command the rule counts as two lines drew in two lines, and two that the rule counts as three also drew in two, so the rule never offered Allow once for a command that would be cut in those samples.

### The running Mac app

Looked at on 2026-12-21 as the first plan's look was (`docs/verification/2026-12-20-mac-sidebar-shape.md`): the built `WorkspaceSmokeHost` on a fresh scratch root (`/tmp/b4smk-brief135652`, its data and runtime directories inside it, `B4APP_DATA_DIR` and `B4APP_RUNTIME_DIR` set there too) with the fake Codex, one fake process per connection through wrappers with their own accounts, threads seeded over the socket by a small script client; and `WorkspaceSmokeHarness.app`, the real `WorkspaceRootView`, at 1100 by 820, light and then dark (`SMOKE_DARK`, no system setting changed), driven by the uncommitted script reader (window captures by `cacheDisplay`, the sidebar drawn without its glass; clicks as mouse events the window dispatches; some bursts also drew the sidebar's presentation layers). The fake's approval is always `ls -la` in `/tmp` and its question "Which color?" with red and blue. Everything was stopped and the root removed afterwards; no real Codex thread was made.

What was seen:

- **A card growing from its fallback to its brief.** Four threads blocked before the app launched: the first frames (0.5 to 1.0 s) show each card with the list's phrase ("Waiting for your approval", "Waiting for your input") and Open; by 1.6 s each has its brief: "Wants to run a command.", the `ls -la` chip, "in /tmp", Allow once and Deny, or "Which color?" with red and blue. So a thread blocked before launch and never opened got its brief and answer buttons. An arrival while running ("approve and question" sent to a new thread) slid in at the top as a fallback card with the lap, and grew to its brief about 1.8 to 2.2 s after the send; the neighbours eased down.
- **Allow once from a card.** On "Approve then ask" the pressed button showed a spinner and every card's answer buttons dimmed while it was out; within 0.46 s the card showed the thread's next request, "Which color?" with red and blue (a second request taking the card's place), and then moved to its place among the reply cards. On "Approve deploy" (then the "Dark approval" card in dark) the card left and the thread became a finished row; its transcript says "Command completed."
- **Deny** on "Deny me": the card left, the thread became a finished row, and its transcript says "Command declined."
- **A choice:** "blue" on "Pick a colour": the card left, a finished row, and the reply "You chose blue."
- **Answered in the detail while the card shows:** clicking the "Answer in detail" card opened the thread with the card's selection tint; Allow once in the thread's own request card made the sidebar card leave (Need you 3 to 2) and the transcript read "Command completed."
- **A refused answer.** The fake cannot refuse an answer itself; a refusal was made from the coordinator's own path: the "Async ask" thread asked an async question (POSIX shell or Python on its card), its fake was stopped and its wrapper set to fail to start, and "Python" was pressed on the card. Within 0.4 s the buttons were back and under them, on two lines, "A turn is still reconciling on this thread. Wait for it to finish or stop i…" (cut at the card's two lines). The window's error line stayed empty (no notice in the detail column, which showed another thread). Seen again in dark. Task 4's `aRefusedAnswerIsShownOnTheRequestNotTheWindow` remains the evidence for an approval's refusal; this run saw a question's.
- **Dark:** raised cards with a light edge, the chip near-black on the card, Allow once a white capsule, Deny and the choices filled lighter than the card, the refusal muted under its buttons.

What the look found, both open (product code is not changed in this commit):

- **F1, a card's content overlaps itself while it changes.** When a card grows from its fallback to its brief, the old and new words are drawn on top of each other for about 0.3 to 0.4 s ("Waiting for your approval" through "Wants to run a command."), the Open capsule stretches into Allow once with both labels showing, and a capsule is drawn past the card's bottom edge (at launch the first card's "Allow once" and "Deny" sat under its edge; in the arrival, Deny hung on the edge). The same happens when a card shrinks back to its fallback before leaving (after "Answer in detail" was answered in the thread). Seen in the model captures and in the presentation captures, light. Captures: `script3-light/out/launch-006-01226ms.png`, `b-arrival-013-01974ms-p.png`, `f-detail-003-00467ms.png` (in the look's scratch directory, not kept).
- **F2, after Allow once from a card, the card shows Open for about half a second before it leaves.** From about 0.7 to 1.3 s after the click on "Approve deploy", the card kept its ask and chip with Open in place of its buttons, then left. The request had left the model's routing table while the thread was still drawn as approve. Captures: `i-allow-007-01012ms-p.png` to `i-allow-009-01266ms-p.png`.

### What was not checked

- Reduce Motion, VoiceOver by ear, a second window, keyboard use: not run (no system setting was changed).
- The Mac smoke suite and XCUITest locally (above).
- A refusal of an approval or a choice on a harness question in the running app (the fake cannot refuse one); a stale answer (one answered elsewhere at the same moment); a card with "and N more" in the running app (the fake asks one request at a time; the capture shows it); a file change, a tool permission, an agent-protocol prompt or a historical thread's card in the running app (the fake asks none; `CardContentTests` covers them).
- The phone: nothing it runs changed; the iOS build and its layout tests are what guard it.
- The timing checks (`B4APP_TIMING=1`) and CI itself.
