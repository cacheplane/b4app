## 2026-12-28: Problems in the card, behind the switch

The gate for D-396, the sixth stage of the Mac thread's redesign. **Fixture-tested and looked at in pictures. No real sign-out, lost runtime or retry has been seen in it yet.**

| Check | Result |
|---|---|
| `CardProblemTests`: each problem's words, place, buttons and outline; the order; a held turn; retries | pass |
| `CardProblemViewTests`: pressed in a hosted thread: check again, move on, sign in, new thread with the message, restart and send, details, dismiss | pass |
| The adapters' retry events say why (`CodexEventsTests`, `ClaudeRecordingTests`) | pass, from written frames |
| 8 states in light and dark at 480 and 720 pt (`ThreadCardViewTests/capturesOfProblems`) | drawn; 8 of 32 pictures looked at |
| Every test of `WorkspaceUITests`, `ClaudeAdapterTests` and `CodexAdapterTests` | 2,526 tests in 215 suites pass |
| After review (2026-12-28): the five faults below, each with a test | pass |

**After review.** A turn that failed while its agents worked said nothing; an error beside a standing problem was said nowhere; "Check again" on an archived session erased what to do about it, and on a missing one said "Still unknown"; and a signed-out turn held under another problem read "Working".

A second review, of those fixes, found five more: an error unsaid while the thread list is hidden, an older error taken for what "Open Connections" did, a deleted file not called deleted, a terminal's folder said as where its input runs, and a card left at a plan's end once its question was answered. Each has a test.
