## 2026-12-15: Mac session review and private previews

[D-312](../decisions/D-312-mac-session-review.md) builds on [D-305](../decisions/D-305-session-discovery.md). This record distinguishes live provider traffic from real application components driven with synthetic data.

### Live native continuity

Run `B4APP_LIVE_PREVIEW=1 B4APP_LIVE_DISCOVERY=1 B4APP_LIVE_CODEX=1 B4APP_LIVE_CLAUDE=1 swift test --filter ThreadImportLiveTests` on a signed-in Mac. Each journey uses two real inference calls and disposable conversations. The tests ran twice with both providers. The last run passed both cases in 95.65 seconds with the stricter source and stream checks.

| Provider | Evidence |
| --- | --- |
| Codex CLI 0.166.0 | Discovered an external session before any resume and matched its user message and final reply. An independent process could attach. Verified writer refusal, guarded import after release, restart, same native identity and exact random-word recall. |
| Claude Code 2.1.282 | Found the new local transcript before resume. Verified the matching message pair, registration contention, import after release, same native identity after restart and exact random-word recall. |

Both journeys checked empty workspace threads and an unchanged change log after preview. A cold read after clearing the disposable cache restored the original and continued exchanges. A second isolated workspace discovered the same session and previewed its **newest** exchange without adopting it. These live tests drive the coordinator over the local socket. They do not automate the desktop.

### Mac interaction

`ImportJourneyTests` drives the real SwiftUI import sheet in an AppKit hosting window through its accessibility controls. The command catalog uses a signed-in fixture account, separate Unix sockets, a real coordinator and private PostgreSQL. Both executables are fakes. Recents used the first provider at 1040 × 680 in light appearance. Projects used the second provider at 620 × 520 in dark appearance. Both paths checked the displayed pair, no adoption while browsing, Review, editing the proposed name, Back, a second review, warning visibility, explicit confirmation, correct selected thread and zero new turns. The test reproduced a blocked confirmation caused by scrolling to the last line while requiring visibility of the padding below it. The fixed sheet scrolls to the bottom.

A local focused run measured 0.47 and 0.43 seconds from Show Sessions to the first available row and 0.60 and 0.57 seconds from provider selection to the expected excerpt. These timings describe two local fixtures. The focused suite passed 54 tests, including uncertain status after an unreadable success, recovery from a local owner while discovery is offline, profile changes during submission and folder changes before replay.

### Paired-device boundary

`python3 Scripts/test-import-sync.py` passed with a disposable hub, Mac coordinator, PostgreSQL and an iOS 26.5 Simulator. The synthetic history included a message larger than 1 MiB. The Mac read the final pair. A sync barrier before adoption left the phone without the thread. After import the phone received 1,202 unique ordered items, no historical turns or attention badge, and two appended messages without changing the earlier identities. This is a simulator test with a fixture transcript.

### Regression checks

- SwiftPM built the libraries, coordinator, CLI and test bundle. Strict Swift formatting passed. Xcode built both app targets and compiled the Mac smoke harness and its tests. All three Swift batches passed with 709 storage and coordinator tests, 22 discovery, preview and hosted interaction tests, and 2,244 remaining tests reported by Swift Testing. The standard runs include opt-in skips. The separate timing run passed 13 tests.
- The first broad UI run exposed three timing-dependent expectations. The tab tests now distinguish a background neighbour peek from opening the tab. The import test isolates the explicit draft flush from the typing debounce. All three passed in the repeated broad run.
- `./Scripts/test-ios-layout.sh` passed all 13 tests on an iPhone 17 Pro Simulator.
- The reviewed-folder regression replaced the selected directory with a symlink between discovery and confirmation. The request was rejected without storing a thread, environment or change. Another fixture kept the server alive into the read deadline and retained its authoritative busy rejection.

### Remaining release checks

Two local XCUITest attempts timed out while enabling macOS automation before executing the desktop journeys. This does not count as successful File-menu, keyboard or composer-focus coverage. Run `./Scripts/test-macos-smoke.sh -only-testing:WorkspaceSmokeTests/ImportSmokeTests` on an automation-enabled Mac. Verify VoiceOver speech, IME composition and keyboard-only confirmation in a packaged build. No global Mac automation settings were changed.
