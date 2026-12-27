## 2026-12-26: One rule for icons

The gate for the icon decision, "One rule for icons" (`docs/decisions/`): every icon's name in `Glyph`, its size and weight from a `GlyphRole`, and one symbol per meaning on the Mac and the iPhone. Colour is the call site's to follow and no test holds it. The spec is `docs/superpowers/specs/2026-12-19-icon-system-design.md`. **The last gate ran on 810dcd7a, which merges main (34b81521) and the error notice's branch (0bf53a11, #450) before it landed, and nothing failed.** Every result below names the commit it is for. Neither app was opened by hand; everything seen is a capture or a Simulator picture on fixture data.

### Commands

This Mac carried other work throughout, with load averages from 30 to over 1,000. The package tests ran two at a time.

| Check | On | Result |
|---|---|---|
| `swift test`, every WorkspaceUITests suite but the three below | 637d86c1 | 1,798 tests in 146 suites passed |
| `swift test`, `ImportJourneyTests`, `SessionBrowserTests` and `MirrorModelTests` | 637d86c1 | 44 in 3 passed |
| `B4APP_SNAPSHOT_DIR=<dir> swift test`, `SnapshotTests` and `ListSnapshotTests` | 637d86c1 | 27 in 2 passed |
| `./Scripts/test-ios-layout.sh`, `GlassComposerTests` and `ThreadListLayoutTests` (iPhone Simulator) | 637d86c1 | 32 passed, none skipped. `GlassComposerTests` opens the screen that checks every symbol exists |
| The same, `TabStripTests`, `BackgroundPageTests` and `BannerLayoutTests` | 637d86c1 | 30 passed, none skipped |
| `./Scripts/test-swift.sh`, `GlyphTests` and `MacTopBarTests` | 1852baf2 | 15 in 2 passed |
| `./Scripts/test-swift.sh`, the icon, palette, thread list, card, popover, preview and row menu suites | 3452b2d6 | 427 in 24 passed |
| **Last gate:** `./Scripts/test-swift.sh --filter '^WorkspaceUITests\.'` | 810dcd7a | 1,922 in 152 passed |
| **Last gate:** `B4APP_SNAPSHOT_DIR=<dir> ./Scripts/test-swift.sh`, `SnapshotTests` and `ListSnapshotTests` | 810dcd7a | 28 in 2 passed, 280 pictures |
| **Last gate:** `./Scripts/test-ios-layout.sh`, `GlassComposerTests` and `ThreadListLayoutTests` | 810dcd7a | 32 passed, none skipped |
| **Last gate:** the same, `TabStripTests`, `BackgroundPageTests` and `BannerLayoutTests` | 810dcd7a | 34 passed, none skipped |
| **Last gate:** the same, `RowPreviewLayoutTests` | 810dcd7a | 11 passed, none skipped |
| `./Scripts/test-swift.sh --filter '^WorkspaceUITests\.'`, again after #450, #453 and #456 landed on main | 68e8987d | 1,922 in 152 passed |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | 637d86c1, 1852baf2, 3452b2d6, 810dcd7a and 68e8987d | Clean |

After 637d86c1 came a merge of main (f52e0f31, up to #447), the folder back on an environment's row in the palette (ec06ea1a), and the review's fixes (1852baf2: the role test also counts `systemImage:`, comments and these records; no drawing changed). 3452b2d6 merges main again, up to #449: the held row's menu and preview (D-380), whose two symbols, Hide card and Delete, now come from `Glyph` and look as they did. 810dcd7a merges main and the error notice's branch, which name no new symbol. 68e8987d merges main as it was once that branch had landed: nothing in `Sources/WorkspaceUI` or `Apps` differs from 810dcd7a, so the snapshots and the Simulator were not run again there.

What the first of the last gate's runs skips by its settings: `SnapshotTests`, which the second runs; the timing suites; `IdealSizeTests` and `renderDeploymentReview`, which only print or draw; and `aRealMenuDimsViewOptions`, which opens a real menu on the Mac.

The full package suite, the `B4App-macOS` and `B4App-iOS` builds and the other layout suites were left to CI.

Each new test was seen failing first: the source tests before the names and sizes moved, `noSymbolIsDrawnOutsideARole` again on "Hide" written as a `Label` with a name and a size, `theVocabularyIsTheSpecs` on the old drawings (10 failures), and `SidebarActionsTests.thePlusStandsOverTheTilesMarks` on the plus in the lead column (2.5 pt right of the tiles' marks, its title 4.5 pt right of where it was).

### Pictures

The symbols that changed were drawn on 637d86c1, the roles on the tree that became 3a6f5471.

Looked at, before and after, light and dark:

- On the Mac: the window, the sidebar, the palette, the panel's tiles, Settings, a question, a heading under the pointer, and each palette and profile menu row whose symbol changed.
- On the iPhone, at the default text size and the largest: the list, the palette and its commands, Settings, the environment sheet, a new thread, the `/` list, a question shown and hidden, the Background page, and sign-in. At the default size only: view options and its menu, the profile menu, a tab's menu, a thread's menu, a known folder in the environment sheet, and the palette's New thread here and Mark as unread. In light only, at both sizes, on 1852baf2: the Connections and B4 projects pages, which look as they did on main; the phone has no add, Start, Stop or ••• there, since those are the Mac's.

What was seen:

- The palette's and pickers' icons are muted, and labels under each other start together.
- "Mark as unread" is the heaviest icon in the palette, a solid disc among line drawings.
- An environment's row in the palette was tried with New thread's pencil. It is titled by the environment ("work, Environment"), and nothing else on it said it was a place, so it keeps the folder.
- At the largest text the palette and the `/` list cut a long title one or two letters sooner.

All 280 pictures of the last gate were looked at on contact sheets, light and dark, and compared by script with those of 637d86c1. No icon is cut, out of line or missing, and no picture changed size. One thing is wrong in one of them and is the capture's: in the dark picture of "Add an agent" the two system pop-ups are drawn for light, so their words cannot be read. On 637d86c1 the light picture had the same fault the other way round and the dark one was right.

**The iPhone's square Back button is not this change's.** In dark the system now and then draws the bar's Back button square instead of round. Main's app (86462bfc) and this branch's (637d86c1) were launched in turn on one Simulator, and a script read the shape from each picture:

| Screen, in dark | main | This change |
|---|---|---|
| New thread at the largest text | 3 of 12 square | 1 of 12 |
| The same, after opening the environment sheet | 1 of 8 | 1 of 8 |
| A thread, at the default size | 2 of 8 | 0 of 8 |

Before this, a few longer walks had shown it 1 time in 4 before the change and 4 in 5 after, which is why it was counted; these 28 launches a side do not bear that out. Why the system draws it is not known.

### Not looked at

- A real iPhone, an iPad, landscape, and a right-to-left language. That GitHub's arrow turns round there rests on Apple's symbol, not on a picture.
- Bold Text, Increase Contrast and Reduce Transparency.
- The Mac app in use: hover and press on the changed buttons, apart from a heading's, and the system's own menus on the Mac.
- The ⓘ button and the passkey button at the largest text.
- Stop turn in the iPhone's palette: the fixtures have no running turn there. Its row was seen on the Mac.
- `CardAnswerLayoutTests` and the other layout suites, on 810dcd7a or 68e8987d.
- The snapshot suite's palette pages ("commands", "actions", "model", "rename", "no matches") all draw the first page, "re", and did so before this work. The rows that changed were drawn in a window of their own instead.

### For the owner

1. In the palette, look at "Mark as unread" and say if it should go back to a hollow circle.
2. On the iPhone, look at the list's view options button, a tab's menu, and a heading's larger chevron.
3. Look at Send and Stop, which are a step lighter.
