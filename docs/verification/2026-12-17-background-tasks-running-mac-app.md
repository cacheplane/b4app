## 2026-12-17: Background tasks in the running Mac app, and the live checks again

The first look at background tasks (D-306, D-307, D-309) in a running app rather than in renders, and a re-run of the opt-in live suites on main.

### Builds

- Mac: the beta flavour packaged from main `e14aaaf7` (`B4APP_FLAVOR=beta B4APP_SKIP_NOTARIZE=1 ./Scripts/package.sh`, Developer ID signed, not notarized), installed as `/Applications/Agent Workspace (Beta).app` against `hub.test.b4.run`.
- iPhone: beta 0.1.0 (2612180218) uploaded to TestFlight from main `1c6912f3`; not yet installed, so nothing on the phone is recorded here.

### Live suites

Run at `e14aaaf7` with `env -i HOME PATH USER TMPDIR LANG` and the gate variable.

| Suite | Runtime | Result |
|---|---|---|
| `ClaudeBackgroundTaskLiveTests` (checks 1 to 6) | Claude Code 2.1.282 | 6 of 6 |
| `ClaudeOpenWorkLiveTests` | Claude Code 2.1.282 | 4 of 4 |
| `ClaudeLiveSettingsTests` | Claude Code 2.1.282 | 6 of 6 |
| `CodexBackgroundTaskLiveTests` (checks 7 to 9) | codex-cli 0.178.0, `gpt-6.2-sol` | 3 of 3 |
| `CodexOpenWorkLiveTests` | codex-cli 0.178.0, `gpt-6.2-sol` | 2 of 2 |

Run from inside a Claude Code session the Claude suites do not count: the settings suite refused (its guard), and check 2 failed twice, the background agent never reporting `stopped` within 30 s after `interrupt`. Removing the session's variables with `env -u` still left `CLAUDECODE` in the test process; `env -i` did not. PR #345 put the same guard on `ClaudeBackgroundTaskLiveTests`.

### The running Mac app

Driven by Claude through the accessibility interface with the app in the background (not frontmost), on two new threads with no folder.

| # | Check | Observation | Result |
|---|---|---|---|
| 1 | A Claude Code shell outlives its turn | `python3 -m http.server 8765` with `run_in_background`: the turn ended ("started"), the row read "Replied" with the running marker `▸ 1`, the toolbar button showed `1`. The thread did not read as working. | pass |
| 2 | The panel's tile | "Background · 1 running", Stop all, one tile with a spinner, a ticking clock and the command. No link: Python buffers its output with no terminal, so "Serving HTTP" was never written. | pass |
| 3 | The URL on a tile | `python3 -u -m http.server 8766` drew `localh…t:8766` with a copy button. | pass |
| 4 | Stop | Stop all asked "Stop 1 background task?"; on Stop all the server was gone (no answer on 8765), the tile moved under "Ended" as "Stopped · just now", and the marker and count cleared. | pass |
| 5 | A failed task | `sleep 20; exit 3` beside the 8766 server: the row's marker read "failed" while the server still ran (a failure first), the toolbar button carried the red dot, and the tile read "Failed" under Ended. Claude Code woke by itself and reported the exit code in a turn of its own. | pass |
| 6 | The failure counts as seen | The marker and red dot stayed with the panel open on the thread: the panel marks seen only while the window `appearsActive`, and it was never frontmost. | not checked |
| 7 | A Codex command outlives its turn | Sent with `agent-workspace turn send` (the composer's runtime picker cannot be opened in the background): Codex reported the command item completed at its turn's end, yet the server stayed up, the row read `▸ 1` and the panel showed its tile with `localh…t:8767`. | pass |
| 8 | Codex Stop | Stop all, confirmed: the server was gone and the tile read "Stopped", keeping its link. | pass |
| 9 | Collapsed and Hidden keep the thread | The View options menu cannot be opened in the background and full-screen control was not granted. | not checked |

### Findings

- The host in a tile's link was cut in the middle (`localh…t:8766`) at the panel's default width; PR #354 lets the link shrink to 80% first.
- Twice the app did not answer accessibility queries for about a minute while the panel was open; a sample showed the main thread in layout passes, and CPU was 0% when measured afterwards. Not reproduced on purpose.
- Not a finding: the tile's own Stop looked absent from the accessibility tree, but the tile is one element by design with Stop as an accessibility action (`TileActions`). The background driver lists no `AXGroup` elements, so it never showed the tile, and its failed press there was the same intermittent "did not answer" error that hit Stop all and the toolbar button.

### Not checked

The failure clearing once seen, Collapsed and Hidden, relaunch restore, a second window, VoiceOver, Reduce Motion, and everything on the iPhone (D-308, D-310).
