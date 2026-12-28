## 2026-12-28: The card's motion, behind the switch

The gate for D-397, the seventh stage of the Mac thread's redesign. **Followed frame by frame in hosted threads. Not yet seen on a real screen with a real runtime, and VoiceOver itself was not run.**

| Check | Result |
|---|---|
| A turn's end: the card stands still, then the reply goes one way, once, and the field never moves | pass, within 1 pt |
| An approval: the conversation keeps its distance from the card, and the step under the gap and the buttons do not move | pass, within 1 pt in every frame |
| Resolved while it still opens: it turns round without a jump | pass |
| A reader who has scrolled back is not moved, and finds the line on return | pass, within 1 pt |
| A request in a plan of 30 steps comes into view | pass |
| Reduce Motion: each change is one step | pass |
| After an answer the keyboard is in the field; a problem is announced once; the reading order is transcript, card, field | pass |
| Pictures along the way of an approval and of a turn's end | looked at; a step drawn twice as it was ticked was found there and fixed |
| Every test of `WorkspaceUITests`, `ClaudeAdapterTests` and `CodexAdapterTests` | 2,539 tests in 216 suites pass |
| iOS app build | builds |
| The iPhone's banner, composer and Background page tests on the Simulator | 36 pass, none skipped |
| After review (2026-12-28): a reader who has scrolled back keeps a turn's messages when the next turn begins, and "Show in Transcript" opens it (`aReaderElsewhereKeepsATurnWhenTheNextBegins`) | pass |
| "Show in Transcript" brings a late command of the running turn, and an early one of a long turn that has just ended, into view | pass |
- CI's first run of the motion tests failed three. Two had seen a movement in two frames on a crowded machine; they now judge only what was drawn, and pass with the main thread stalled for 60, 120 and 250 ms at a time. They also pass on the efficiency cores alone (`taskpolicy -c background`), where the suite takes two to six times as long. The third had found a fault: a reader who had scrolled back less than the card's height was taken for one at the end when the card closed, and what they read folded. `aReaderElsewhereIsNotMoved` and `aReaderJustOverTheCardKeepsWhatTheyRead` fail without the fix; with nothing animated the other three fail.
- Known: on GitHub's machine a reader near the end was moved by up to the height of the new reply as the card closed. The numbers fit a view that was taken to the end it had before the reply, when nothing was drawn between the two. It was not seen on this Mac, nor with its main thread stalled for a second.
