## 2026-12-30: The iPhone layout tests without Xcode's copy of the app's log

Where the tests' time went before the change, from the runner's session log in the result bundle of [main's passing run of 7662455c](https://github.com/cacheplane/b4app/actions/runs/52840160219) (135 tests, 76.7 minutes; the job 88.9):

| Minutes | What |
| ---: | --- |
| 31.5 | Answering looks (5,736 at 0.330 s) |
| 12.0 | Waiting for the app to be idle |
| 11.4 | Outside XCTest: the tests' own code, pauses and pixels |
| 10.2 | Launching (automation session, start and terminate, launch progress) |
| 5.2 | Touches and keys |
| 6.4 | Everything else |

The app wrote 597 MB, 4.7 million lines, to stderr in that run.

With `launchQuietly()` (D-423), on one Mac with other work on it, iOS 26.5 Simulator:

- `BannerLayoutTests` and `RowPreviewLayoutTests`: 14 passed, none failed or skipped. The app wrote 14 KB to stderr.
- `Scripts/collect_layout_trace.py` still collected the `LAYOUT-TRACE` lines from the Simulator's log: touches, stalls, menus and their stacks.
- The new check in `test_ios_layout_simulator.py` failed with the 18 plain `launch()` calls and passes without them.

An investigation earlier the same day compared one class with and without the copy on the same Mac: 0.120 s a look with it, 0.067 s without. The time of a whole run there hardly changed, since looks are a quarter of it. How much a hosted run gains is recorded on the pull request, from its own run.
