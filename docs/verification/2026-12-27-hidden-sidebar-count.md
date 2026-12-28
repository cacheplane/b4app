## 2026-12-27: The count on the hidden sidebar's button

The gate for D-389, the first stage of the Mac thread's redesign. **The focused suites and the pictures are done. No real mouse has pressed the count, and the smoke journeys were not run on this Mac.**

| Check | Result |
|---|---|
| `./Scripts/test-swift.sh --filter 'WaitingThreadsTests\|TopRowTests\|MacShellTests\|SidebarGridTests'` | 61 tests in 5 suites; one failed, `theHiddenSidebarsToggleCountsTheOtherThreadsThatWait`, whose open thread had no scripted read and was closed again. With the read scripted it passed |
| `B4APP_SNAPSHOT_DIR=<dir> ./Scripts/test-swift.sh --filter macWindowAtEachWidth` | Passed; the window at 740 pt with both sides hidden was looked at in light and dark |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | Clean |
| `Scripts/docs-index.sh --check` | Passed |

- In the 740 pt window the question's mark and "2" stand past the traffic lights, and the search is narrower and still centred. The right toggle is unchanged.
- `MacShellTests` holds the count leaving out the open thread and a hidden card, the plain 28 pt button at none, and a pressed tile let go by the click but kept by the plain toggle.
- The shared `SidebarView` changed only under `#if os(macOS)`.
