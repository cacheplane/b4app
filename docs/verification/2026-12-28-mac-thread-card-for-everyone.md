## 2026-12-28: The Mac thread without a header, for everyone

The gate for D-399, the last stage of the Mac thread's redesign. **The hosted suites, both apps' builds, the pictures and a journey with real Codex and real Claude Code are done. The window journeys compile and could not run on this Mac, where macOS did not allow UI automation; CI is their first run.**

| Check | Result |
|---|---|
| Every test of `WorkspaceUITests`, `ClaudeAdapterTests` and `CodexAdapterTests`, after the review's fixes | 2,536 tests in 216 suites pass. A run beside the iPhone's Simulator tests had one failure, `ImportJourneyTests.recentsAndProjects` waiting 15 s for a preview; alone it passed three times, and the whole run passed on a quiet Mac |
| `CardRoomTests`: the card's height at work and while it asks, in a short and an ordinary column | pass |
| `ThreadCardViewTests.nothingIsOverTheConversation`: no title, menu, badge, banner or docked list | pass |
| `PaletteTests.deleteAsksFirst` | pass |
| A conversation that can only be read, with a turn and a request left open | says so once, offers nothing |
| `SnapshotTests.macThreadInItsWindow`: at work, asking, a question, contact lost and ended, at 740 by 600 and 1200 by 800, light and dark | looked at |
| `ThreadCardLiveTests`, `B4APP_LIVE_CLAUDE=1` outside Claude Code (`env -i`), Claude Code with Sonnet and Ask permissions | pass: sent from the field, three steps of its own plan, the approval inside the second, Allow once pressed, then "3 steps, 4 messages, 22s" under the reply, which opens to the steps |
| `ThreadCardLiveTests`, `B4APP_LIVE_CODEX=1`, Codex with gpt-6.2-sol and Read only | pass: the same journey with no plan. This model has no plan tool, so the card says "Working", then the approval, and the line counts what was run. Its thread was archived |
| `./Scripts/test-swift.sh`, the whole suite, on this stage over D-396 and D-397 | 4,609 tests pass |
| Both `ThreadCardLiveTests` journeys again, after every review's fixes | pass |
| Strict lint, `Scripts/docs-index.sh --check` | clean |
| `B4App-iOS` and `B4App-macOS` | build |
| The iPhone's banner, composer and Background page tests on the Simulator | 36 pass, none skipped, before the review's fixes, which are to the Mac's card and field |
| `./Scripts/test-macos-smoke.sh` | builds; stopped at "Timed out while enabling automation mode", no journey ran |

- A fresh review of the whole series by reading found seven faults, listed in D-399. Each is fixed with a test: `CardProblemTests`, `CardRequestTests`, and in a hosted window `aRefusedMessageIsNotTheAnswer` and `typingAnswersOneOfSeveralAside`. The Stop after Choose has the hold's own tests only.
- The rendered reference of the recovery text left the smoke harness with the banner it measured. The card's words wrap at their own height and are not cut (`CardProblemViewTests`).
- The search's edges are now measured against the card, which stands on the transcript's words.
- The live journeys run the whole window over a coordinator of their own, in a hosted window that is not on a screen. Nobody has used the finished app by hand yet, and VoiceOver was not run.
- Known: Codex says that a turn waits just before it sends what it waits for. Between the two the card can say "Working, needs your reply" before it shows the approval; one of the two live Codex runs did. Nothing can be answered meanwhile. A turn that waits with no request at all needs those words, so they stay.
- CI's first run of the window journeys passed 15 of 16. The sixteenth clicked the stopped turn's line, the first of two, which opens to nothing. It now names the line it means. That line was a button to VoiceOver all the same, and a notice in the card was read as "unfinished"; both are put right and held by `ThreadCardViewTests`, which also holds the rest of that journey's historical conversation.
